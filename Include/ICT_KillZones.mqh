/*
Project: ICT-MT5
Module: ICT_KillZones
Description: Tracks London and New York kill zones, session state, and one-trade-per-session
              control. Includes XAUUSD-specific session weights (gold is most volatile
              during NY AM and NY PM sessions).
Author: Malibongwe Ndhlovu
Supervisor: Malibongwe Ndhlovu
Date: 2026-05-23
Changes:
  - v1.02: Added XAUUSD session weights — gold moves 2-3x more during NY PM than London AM
  - v1.05 (P2): DST-aware New York time.
      * Old code: NY = TimeGMT() - 5h, always. Wrong by 1h from the 2nd Sunday of March to the
        1st Sunday of November, and in the Strategy Tester TimeGMT() returns simulated SERVER
        time, so the windows were shifted by the full server offset (7h on IC Markets).
      * New: NY time is derived from the bar/server time with an explicit server time-zone model:
          SERVER_TZ_NY_PLUS7  server clock = New York + 7h all year (IC Markets: GMT+2 winter /
                              GMT+3 summer on US DST dates). NY = server - 7h. Works in the tester.
          SERVER_TZ_FIXED_UTC server clock = UTC + fixed hours (no DST). NY = UTC + US-DST offset.
        Live (not tester) the EA cross-checks TimeTradeServer()-TimeGMT() against the model.
      * Pure functions below compile in MQL5 and C++ (unit-tested in tests/cpp/test_smc.cpp).
      * ResolveSession: London Close (8-10 NY) was unreachable behind NY Open (7-10); kept for
        reporting, never selected (unchanged behaviour, now documented).
Dependencies: ICT_Compat.mqh.
*/
#ifndef ICT_KILL_ZONES_MQH
#define ICT_KILL_ZONES_MQH

#include "ICT_Compat.mqh"

// =====================================================================
// PURE TIME FUNCTIONS (MQL5 + C++). Times are seconds since 1970-01-01.
// =====================================================================
enum ENUM_SERVER_TZ
  {
   SERVER_TZ_NY_PLUS7=0,      // IC Markets / most "NY close" brokers
   SERVER_TZ_FIXED_UTC=1      // server = UTC + InpServerUtcOffset, no DST
  };

// Howard Hinnant's days_from_civil: proleptic Gregorian date -> days since 1970-01-01.
long ICT_DaysFromCivil(const int year,const int month,const int day)
  {
   const long y=(long)year-(month<=2 ? 1 : 0);
   const long era=(y>=0 ? y : y-399)/400;
   const long yoe=y-era*400;
   const long mp=(month>2 ? month-3 : month+9);
   const long doy=(153*mp+2)/5+day-1;
   const long doe=yoe*365+yoe/4-yoe/100+doy;
   return era*146097+doe-719468;
  }

// 0=Sunday .. 6=Saturday
int ICT_WeekdayFromDays(const long days)
  {
   long w=(days+4)%7;
   if(w<0) w+=7;
   return (int)w;
  }

long ICT_FloorDiv(const long a,const long b)
  {
   long q=a/b;
   if((a%b!=0) && ((a<0)!=(b<0))) q--;
   return q;
  }

int ICT_YearFromTime(const long t)
  {
   // civil_from_days, year only
   const long z=ICT_FloorDiv(t,86400)+719468;
   const long era=(z>=0 ? z : z-146096)/146097;
   const long doe=z-era*146097;
   const long yoe=(doe-doe/1460+doe/36524-doe/146096)/365;
   const long doy=doe-(365*yoe+yoe/4-yoe/100);
   const long mp=(5*doy+2)/153;
   const long month=(mp<10 ? mp+3 : mp-9);
   return (int)(yoe+era*400+(month<=2 ? 1 : 0));
  }

// Days (since epoch) of the n-th Sunday of a month.
long ICT_NthSunday(const int year,const int month,const int n)
  {
   const long first=ICT_DaysFromCivil(year,month,1);
   const int wd=ICT_WeekdayFromDays(first);
   const long firstSunday=first+((7-wd)%7);
   return firstSunday+7*(n-1);
  }

// US DST (since 2007): from 2nd Sunday of March 02:00 EST (=07:00 UTC)
// to 1st Sunday of November 02:00 EDT (=06:00 UTC).
bool ICT_IsUSDST(const long utc)
  {
   const int y=ICT_YearFromTime(utc);
   const long start=ICT_NthSunday(y,3,2)*86400+7*3600;
   const long end=ICT_NthSunday(y,11,1)*86400+6*3600;
   return (utc>=start && utc<end);
  }

int ICT_NYOffsetSeconds(const long utc) { return ICT_IsUSDST(utc) ? -4*3600 : -5*3600; }

long ICT_NYFromUTC(const long utc) { return utc+ICT_NYOffsetSeconds(utc); }

// Server clock -> UTC under the chosen model.
long ICT_ServerToUTC(const long server,const int tzMode,const int fixedOffsetHours)
  {
   if(tzMode==SERVER_TZ_FIXED_UTC)
      return server-(long)fixedOffsetHours*3600;
   // NY+7: NY = server-7h; UTC = NY - nyOffset(UTC). Guess with EST, then correct.
   const long ny=server-7*3600;
   const long guess=ny+5*3600;
   return ny-ICT_NYOffsetSeconds(guess);
  }

long ICT_ServerToNY(const long server,const int tzMode,const int fixedOffsetHours)
  {
   if(tzMode==SERVER_TZ_NY_PLUS7)
      return server-7*3600;
   return ICT_NYFromUTC(ICT_ServerToUTC(server,tzMode,fixedOffsetHours));
  }

// Expected server-minus-UTC offset (seconds) at a given UTC instant under the model.
long ICT_ExpectedServerOffset(const long utc,const int tzMode,const int fixedOffsetHours)
  {
   if(tzMode==SERVER_TZ_FIXED_UTC) return (long)fixedOffsetHours*3600;
   return 7*3600+ICT_NYOffsetSeconds(utc);
  }

int ICT_MinuteOfDay(const long t)
  {
   long s=t%86400;
   if(s<0) s+=86400;
   return (int)(s/60);
  }

// ---------------------------------------------------------------------
// Session windows in New York local time (hour windows unchanged from v1.02).
// ---------------------------------------------------------------------
enum ENUM_SESSION
  {
   SESSION_NONE=0,
   SESSION_LONDON=1,      // 03:00-05:00 NY
   SESSION_NY_OPEN=2,     // 07:00-10:00 NY — highest volume for gold
   SESSION_LONDON_CLOSE=3,// 08:00-10:00 NY — overlaps NY_OPEN, never selected
   SESSION_NY_CLOSE=4     // 15:00-17:00 NY — peak gold volatility
  };

// Session mask bits for KZ_SessionAllowed.
#define KZ_MASK_LONDON   1
#define KZ_MASK_NY_OPEN  2
#define KZ_MASK_NY_CLOSE 4

int KZ_SessionAtNY(const long nyTime)
  {
   const int hour=ICT_MinuteOfDay(nyTime)/60;
   if(hour>=3 && hour<5)   return SESSION_LONDON;
   if(hour>=7 && hour<10)  return SESSION_NY_OPEN;
   if(hour>=15 && hour<17) return SESSION_NY_CLOSE;
   return SESSION_NONE;
  }

bool KZ_SessionAllowed(const int session,const int mask)
  {
   if(session==SESSION_LONDON)   return (mask & KZ_MASK_LONDON)!=0;
   if(session==SESSION_NY_OPEN)  return (mask & KZ_MASK_NY_OPEN)!=0;
   if(session==SESSION_NY_CLOSE) return (mask & KZ_MASK_NY_CLOSE)!=0;
   return false;
  }

#ifdef __MQL5__
// =====================================================================
// MQL5 class (terminal-facing). Public API kept from v1.02.
// =====================================================================
enum ENUM_KZ_STATE
  {
   KZ_INACTIVE=0,
   KZ_ACTIVE=1,
   KZ_FADE=2,
   KZ_CLOSING=3
  };

struct SSessionWindow
  {
   ENUM_SESSION session;
   int          startHourNY;
   int          endHourNY;
   bool         isActive;
   double       probability;
   double       xauusdWeight;  // volatility multiplier for gold
   int          tradesInSession;
   int          winsInSession;
   double       totalPipsWon;
   double       totalPipsLost;
  };

class CKillZones
  {
private:
   SSessionWindow m_sessions[];
   int            m_tzMode;
   int            m_fixedOffsetHours;
   int            m_sessionMask;
   bool           m_tradeTakenInSession;
   ENUM_SESSION   m_activeSession;
   ENUM_KZ_STATE  m_state;
   long           m_lastNYDay;
   bool           m_isXAUUSD;
   long           m_nyNow;

   int SessionIndex(const ENUM_SESSION session) const
     {
      for(int i=0;i<ArraySize(m_sessions);i++)
         if(m_sessions[i].session==session) return i;
      return -1;
     }

   double SessionWinRate(const ENUM_SESSION session) const
     {
      const int idx=SessionIndex(session);
      if(idx<0) return 0.5;
      if(m_sessions[idx].tradesInSession<=0) return m_sessions[idx].probability;
      return (double)m_sessions[idx].winsInSession/(double)m_sessions[idx].tradesInSession;
     }

   double GetSessionWeight(const ENUM_SESSION session) const
     {
      const int idx=SessionIndex(session);
      if(idx<0) return 1.0;
      if(!m_isXAUUSD) return 1.0;
      return m_sessions[idx].xauusdWeight;
     }

public:
               CKillZones()
     {
      m_tzMode=SERVER_TZ_NY_PLUS7;
      m_fixedOffsetHours=0;
      m_sessionMask=KZ_MASK_NY_OPEN|KZ_MASK_NY_CLOSE;
      m_tradeTakenInSession=false;
      m_activeSession=SESSION_NONE;
      m_state=KZ_INACTIVE;
      m_lastNYDay=0;
      m_isXAUUSD=false;
      m_nyNow=0;
      ArrayResize(m_sessions,4);
      m_sessions[0].session=SESSION_LONDON;       m_sessions[0].startHourNY=3;  m_sessions[0].endHourNY=5;  m_sessions[0].probability=0.55; m_sessions[0].xauusdWeight=0.8;
      m_sessions[1].session=SESSION_NY_OPEN;      m_sessions[1].startHourNY=7;  m_sessions[1].endHourNY=10; m_sessions[1].probability=0.60; m_sessions[1].xauusdWeight=1.3;
      m_sessions[2].session=SESSION_LONDON_CLOSE; m_sessions[2].startHourNY=8;  m_sessions[2].endHourNY=10; m_sessions[2].probability=0.50; m_sessions[2].xauusdWeight=0.6;
      m_sessions[3].session=SESSION_NY_CLOSE;     m_sessions[3].startHourNY=15; m_sessions[3].endHourNY=17; m_sessions[3].probability=0.52; m_sessions[3].xauusdWeight=1.5;
      for(int i=0;i<ArraySize(m_sessions);i++)
        {
         m_sessions[i].isActive=false;
         m_sessions[i].tradesInSession=0;
         m_sessions[i].winsInSession=0;
         m_sessions[i].totalPipsWon=0.0;
         m_sessions[i].totalPipsLost=0.0;
        }
     }

   // P2: explicit server time-zone model + allowed session mask.
   void Init(const int tzMode=SERVER_TZ_NY_PLUS7,const int fixedOffsetHours=0,const int sessionMask=KZ_MASK_NY_OPEN|KZ_MASK_NY_CLOSE)
     {
      m_tzMode=tzMode;
      m_fixedOffsetHours=fixedOffsetHours;
      m_sessionMask=sessionMask;
     }

   void SetSymbol(const string symbol) { m_isXAUUSD=(StringFind(symbol,"XAU")>=0); }

   int  TzMode() const { return m_tzMode; }
   int  FixedOffsetHours() const { return m_fixedOffsetHours; }
   int  SessionMask() const { return m_sessionMask; }
   long ServerToNY(const datetime server) const { return ICT_ServerToNY((long)server,m_tzMode,m_fixedOffsetHours); }

   // Live only: verify the broker clock matches the model. Returns false on mismatch > 15 min.
   bool CheckServerClock(string &msg) const
     {
      if(MQLInfoInteger(MQL_TESTER)!=0) { msg="tester: server clock model not checkable, assumed correct"; return true; }
      const long gmt=(long)TimeGMT();
      const long actual=(long)TimeTradeServer()-gmt;
      const long expected=ICT_ExpectedServerOffset(gmt,m_tzMode,m_fixedOffsetHours);
      msg=StringFormat("server-UTC actual=%+.2fh expected=%+.2fh (model=%s)",actual/3600.0,expected/3600.0,
                       (m_tzMode==SERVER_TZ_NY_PLUS7 ? "NY+7" : "UTC"+IntegerToString(m_fixedOffsetHours)));
      return (MathAbs((double)(actual-expected))<=15*60);
     }

   void Refresh()
     {
      m_nyNow=ServerToNY(TimeCurrent());
      const ENUM_SESSION session=(ENUM_SESSION)KZ_SessionAtNY(m_nyNow);
      m_activeSession=session;
      m_state=KZ_INACTIVE;
      for(int i=0;i<ArraySize(m_sessions);i++)
         m_sessions[i].isActive=(m_sessions[i].session==session);

      if(session!=SESSION_NONE)
        {
         const int idx=SessionIndex(session);
         const int mod=ICT_MinuteOfDay(m_nyNow);
         if(idx>=0 && mod>=m_sessions[idx].endHourNY*60-15)
            m_state=KZ_CLOSING;
         else
            m_state=KZ_ACTIVE;
        }
      else
         m_tradeTakenInSession=false;

      const long nyDay=ICT_FloorDiv(m_nyNow,86400);
      if(nyDay!=m_lastNYDay)
        {
         m_lastNYDay=nyDay;
         m_tradeTakenInSession=false;
        }
     }

   bool IsKillZoneActive() const { return m_activeSession!=SESSION_NONE; }
   bool IsKillZoneTrue() const { return m_state==KZ_ACTIVE || m_state==KZ_CLOSING; }
   // P2: session allowed by the configured mask (London/NY inputs are now honoured).
   bool IsAllowedSession() const { return IsKillZoneTrue() && KZ_SessionAllowed(m_activeSession,m_sessionMask); }

   bool IsGoldHighConvictionSession() const
     {
      if(!m_isXAUUSD) return IsKillZoneTrue();
      return IsKillZoneTrue() && GetSessionWeight(m_activeSession)>=1.3;
     }

   ENUM_SESSION GetActiveSession() const { return m_activeSession; }
   ENUM_KZ_STATE GetState() const { return m_state; }
   long GetNYTime() const { return m_nyNow; }

   double GetWeightedSessionProbability() const
     {
      const double base=SessionWinRate(m_activeSession);
      if(!m_isXAUUSD) return base;
      return MathMin(base*GetSessionWeight(m_activeSession),0.85);
     }

   double GetSessionProbability() const { return SessionWinRate(m_activeSession); }

   bool CanTradeInSession() const { return IsAllowedSession() && !m_tradeTakenInSession; }

   void MarkTradeTaken() { m_tradeTakenInSession=true; }

   void RecordSessionResult(const bool isWin,const double pipsWon=0.0,const double pipsLost=0.0)
     {
      const int idx=SessionIndex(m_activeSession);
      if(idx>=0)
        {
         m_sessions[idx].tradesInSession++;
         if(isWin) m_sessions[idx].winsInSession++;
         if(pipsWon>0.0) m_sessions[idx].totalPipsWon+=pipsWon;
         if(pipsLost>0.0) m_sessions[idx].totalPipsLost+=pipsLost;
        }
      m_tradeTakenInSession=false;
     }

   int SecondsUntilNextKillZone() const
     {
      const int mod=ICT_MinuteOfDay(m_nyNow);
      const int starts[3]={3*60,7*60,15*60};
      int best=24*3600;
      for(int i=0;i<3;i++)
        {
         int target=(starts[i]-mod)*60;
         if(target<0) target+=24*3600;
         if(target<best) best=target;
        }
      return best;
     }

   void ResetDailySessionTracking()
     {
      for(int i=0;i<ArraySize(m_sessions);i++)
        {
         m_sessions[i].tradesInSession=0;
         m_sessions[i].winsInSession=0;
         m_sessions[i].totalPipsWon=0.0;
         m_sessions[i].totalPipsLost=0.0;
         m_sessions[i].isActive=false;
        }
      m_tradeTakenInSession=false;
      m_activeSession=SESSION_NONE;
      m_state=KZ_INACTIVE;
     }

   string GetSessionName() const
     {
      switch(m_activeSession)
        {
         case SESSION_LONDON:        return "LONDON";
         case SESSION_NY_OPEN:       return "NY_OPEN";
         case SESSION_LONDON_CLOSE:  return "LONDON_CLOSE";
         case SESSION_NY_CLOSE:      return "NY_CLOSE";
         default:                    return "NONE";
        }
     }
  };
#endif // __MQL5__

#endif
