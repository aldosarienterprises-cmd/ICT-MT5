// P2 unit tests for the pure SMC rule functions in Include/*.mqh (the exact files the EA compiles).
// Build & run: tests/run_tests.sh
#include <cstdio>
#include <cstdlib>
#include <vector>
#include "mql5_shim.h"
#include "../../Include/ICT_KillZones.mqh"
#include "../../Include/ICT_OrderBlocks.mqh"
#include "../../Include/ICT_LiquidityPools.mqh"

static int g_pass=0, g_fail=0;
#define CHECK(cond,msg) do{ if(cond){g_pass++;} else {g_fail++; std::printf("  FAIL: %s (line %d)\n",msg,__LINE__);} }while(0)

// ---- bar builders ----
typedef std::vector<MqlRates> Bars;
static MqlRates B(double o,double h,double l,double c){ MqlRates r; r.time=0; r.open=o; r.high=h; r.low=l; r.close=c; r.tick_volume=1; r.spread=0; r.real_volume=0; return r; }
static Bars Mirror(const Bars &in){ Bars out=in; for(auto &r:out){ double h=r.high,l=r.low; r.open=-r.open; r.close=-r.close; r.high=-l; r.low=-h; } return out; }

static long UTC(int y,int mo,int d,int h,int mi){ return ICT_DaysFromCivil(y,mo,d)*86400L+h*3600L+mi*60L; }
static int  HourOf(long t){ return ICT_MinuteOfDay(t)/60; }

static void TestCalendar(){
  std::printf("[calendar]\n");
  CHECK(ICT_DaysFromCivil(1970,1,1)==0,"epoch");
  CHECK(ICT_DaysFromCivil(2024,1,1)==19723,"2024-01-01 days");
  CHECK(ICT_WeekdayFromDays(ICT_DaysFromCivil(2026,11,30))==1,"2026-11-30 is Monday");
  CHECK(ICT_YearFromTime(UTC(2024,12,31,23,59))==2024 && ICT_YearFromTime(UTC(2025,1,1,0,0))==2025,"year boundary");
  // exhaustive round-trip of the year function for every day 1990..2060
  bool ok=true; for(int y=1990;y<=2060;y++){ if(ICT_YearFromTime(ICT_DaysFromCivil(y,1,1)*86400L)!=y || ICT_YearFromTime(ICT_DaysFromCivil(y,12,31)*86400L+86399)!=y) ok=false; }
  CHECK(ok,"year round-trip 1990..2060");
}

static void TestDST(){
  std::printf("[US DST]\n");
  // Known transitions (2nd Sun Mar 07:00 UTC, 1st Sun Nov 06:00 UTC)
  struct { int y,ms,ns; } tr[]={{2024,10,3},{2025,9,2},{2026,8,1},{2027,14,7}};
  for(auto &t:tr){
    CHECK(ICT_NthSunday(t.y,3,2)==ICT_DaysFromCivil(t.y,3,t.ms),"2nd Sunday March");
    CHECK(ICT_NthSunday(t.y,11,1)==ICT_DaysFromCivil(t.y,11,t.ns),"1st Sunday November");
    CHECK(!ICT_IsUSDST(UTC(t.y,3,t.ms,6,59)) &&  ICT_IsUSDST(UTC(t.y,3,t.ms,7,0)),"DST starts 07:00 UTC");
    CHECK( ICT_IsUSDST(UTC(t.y,11,t.ns,5,59)) && !ICT_IsUSDST(UTC(t.y,11,t.ns,6,0)),"DST ends 06:00 UTC");
  }
  CHECK(ICT_NYOffsetSeconds(UTC(2025,7,1,12,0))==-4*3600,"July = EDT");
  CHECK(ICT_NYOffsetSeconds(UTC(2025,1,15,12,0))==-5*3600,"January = EST");
}

static void TestServerModels(){
  std::printf("[server time models]\n");
  // IC Markets NY+7: 14:30 server = 07:30 NY, winter and summer.
  long sW=UTC(2025,1,15,14,30), sS=UTC(2025,7,15,14,30);  // used as server clock values
  CHECK(HourOf(ICT_ServerToNY(sW,SERVER_TZ_NY_PLUS7,0))==7,"NY+7 winter");
  CHECK(HourOf(ICT_ServerToNY(sS,SERVER_TZ_NY_PLUS7,0))==7,"NY+7 summer");
  // NY+7 -> UTC: winter server = UTC+2, summer server = UTC+3
  CHECK(ICT_ServerToUTC(sW,SERVER_TZ_NY_PLUS7,0)==sW-2*3600,"NY+7 winter = UTC+2");
  CHECK(ICT_ServerToUTC(sS,SERVER_TZ_NY_PLUS7,0)==sS-3*3600,"NY+7 summer = UTC+3");
  CHECK(ICT_ExpectedServerOffset(UTC(2025,1,15,12,0),SERVER_TZ_NY_PLUS7,0)==2*3600,"expected offset winter");
  CHECK(ICT_ExpectedServerOffset(UTC(2025,7,15,12,0),SERVER_TZ_NY_PLUS7,0)==3*3600,"expected offset summer");
  // Fixed UTC+0 server (e.g. Exness): 12:30 server = 12:30 UTC = 07:30 EST (winter) / 08:30 EDT (summer)
  CHECK(HourOf(ICT_ServerToNY(UTC(2025,1,15,12,30),SERVER_TZ_FIXED_UTC,0))==7,"UTC+0 winter");
  CHECK(HourOf(ICT_ServerToNY(UTC(2025,7,15,12,30),SERVER_TZ_FIXED_UTC,0))==8,"UTC+0 summer (DST)");
  // Round trip NY+7 for every hour of 2024-2026 except the Sunday 02:00 NY transition hours
  int bad=0; for(long u=UTC(2024,1,1,0,0); u<UTC(2027,1,1,0,0); u+=3600){
    long server=u+ICT_ExpectedServerOffset(u,SERVER_TZ_NY_PLUS7,0);
    if(ICT_ServerToUTC(server,SERVER_TZ_NY_PLUS7,0)!=u) bad++;
    if(ICT_ServerToNY(server,SERVER_TZ_NY_PLUS7,0)!=ICT_NYFromUTC(u)) bad++;
  }
  CHECK(bad<=6,"NY+7 round trip (<=1 ambiguous hour per transition)");
  std::printf("  NY+7 round-trip mismatches over 3 years: %d (transition hours only)\n",bad);
}

static void TestSessions(){
  std::printf("[sessions]\n");
  long ny=ICT_DaysFromCivil(2025,7,15)*86400L;
  CHECK(KZ_SessionAtNY(ny+2*3600+59*60)==SESSION_NONE,"02:59 none");
  CHECK(KZ_SessionAtNY(ny+3*3600)==SESSION_LONDON,"03:00 London");
  CHECK(KZ_SessionAtNY(ny+5*3600)==SESSION_NONE,"05:00 none (end exclusive)");
  CHECK(KZ_SessionAtNY(ny+7*3600)==SESSION_NY_OPEN,"07:00 NY open");
  CHECK(KZ_SessionAtNY(ny+9*3600+59*60)==SESSION_NY_OPEN,"09:59 NY open");
  CHECK(KZ_SessionAtNY(ny+10*3600)==SESSION_NONE,"10:00 none");
  CHECK(KZ_SessionAtNY(ny+15*3600)==SESSION_NY_CLOSE,"15:00 NY close");
  CHECK(KZ_SessionAtNY(ny+17*3600)==SESSION_NONE,"17:00 none");
  int def=KZ_MASK_NY_OPEN|KZ_MASK_NY_CLOSE;
  CHECK(!KZ_SessionAllowed(SESSION_LONDON,def) && KZ_SessionAllowed(SESSION_NY_OPEN,def) && KZ_SessionAllowed(SESSION_NY_CLOSE,def),"default gold mask");
  CHECK(KZ_SessionAllowed(SESSION_LONDON,def|KZ_MASK_LONDON),"London enabled by mask");
  // Regression of the v1.02 defect: in July the old code (UTC-5) put 07:00 EDT (11:00 UTC) at 06:00 -> outside NY open.
  long u=UTC(2025,7,15,11,0);
  CHECK(KZ_SessionAtNY(ICT_NYFromUTC(u))==SESSION_NY_OPEN,"11:00 UTC July = 07:00 NY open (DST-aware)");
  CHECK(KZ_SessionAtNY(u-5*3600)==SESSION_NONE,"old fixed UTC-5 logic would miss it");
}

static void TestOrderBlocks(){
  std::printf("[order blocks]\n");
  // idx: 0 up,1 up,2 DOWN (OB 100-102 range: h=102,l=99),3 displacement up (close 104>102),4 up,5 up away
  Bars b={B(98,99,97.5,99),B(99,100,98.5,100),B(101,102,99,99.5),B(99.5,104.5,99.4,104),B(104,106,103.8,105.5),B(105.5,108,105,107.5)};
  int n=(int)b.size();
  CHECK(OB_FindLastOpposingCandle(b.data(),0,2,+1)==2,"bull OB = last down candle before displacement");
  CHECK(OB_DisplacementBar(b.data(),2,n-1,3,+1)==3,"displacement close above OB high");
  // REGRESSION (v1.02 defect): price far ABOVE a bullish OB must NOT invalidate it.
  CHECK(!OB_IsInvalidated(b.data(),2,n-1,+1),"bull OB stays valid while price moves up/away");
  CHECK(OB_FirstTouch(b.data(),2,4,n-1,+1)==-1,"no retest yet");
  // retest: wick into zone down to 99.2 (below OB high 102, above low 99), closes 101 -> touch, still valid
  b.push_back(B(107,107.2,99.2,101)); n=(int)b.size();
  CHECK(OB_FirstTouch(b.data(),2,4,n-1,+1)==n-1,"retest bar detected");
  CHECK(!OB_IsInvalidated(b.data(),2,n-1,+1),"close inside zone keeps OB valid");
  // wick BELOW OB low without closing below: still valid
  b.push_back(B(101,101.5,98.0,100.2)); n=(int)b.size();
  CHECK(!OB_IsInvalidated(b.data(),2,n-1,+1),"wick below low, close above: valid");
  // close below OB low -> invalid
  b.push_back(B(100.2,100.4,98.3,98.9)); n=(int)b.size();
  CHECK(OB_IsInvalidated(b.data(),2,n-1,+1),"close below OB low invalidates bull OB");
  // Mirror: identical sequence reflected = bearish OB, same answers
  Bars m=Mirror(b); int k=(int)m.size();
  CHECK(OB_FindLastOpposingCandle(m.data(),0,2,-1)==2,"bear OB mirrored");
  CHECK(!OB_IsInvalidated(m.data(),2,5,-1),"bear OB stays valid while price moves down/away");
  CHECK(!OB_IsInvalidated(m.data(),2,k-2,-1),"bear: wick above high, close below: valid");
  CHECK(OB_IsInvalidated(m.data(),2,k-1,-1),"bear: close above OB high invalidates");
  // Mirrored accessors agree with explicit bearish reading
  CHECK(ICT_H(m.data(),2,-1)==b[2].high && ICT_L(m.data(),2,-1)==b[2].low,"mirror accessor identity");
}

// V-shaped swing low at index 3 (low 95), strength k=2, then flat bars above it.
static Bars SwingLowSeries(){
  return {B(100,100.5,99,99.5),B(99.5,99.8,97,97.5),B(97.5,97.8,96,96.2),B(96.2,96.5,95,96),
          B(96,97.5,95.8,97.2),B(97.2,98.6,97,98.4),B(98.4,99,97.8,98.6),B(98.6,99.2,98,98.8)};
}
static void TestLiquidity(){
  std::printf("[liquidity sweep]\n");
  Bars b=SwingLowSeries(); int n=(int)b.size(); double lvl=0;
  CHECK(LIQ_IsSwingLow(b.data(),3,2,n-1,+1),"swing low confirmed");
  CHECK(!LIQ_IsSwingLow(b.data(),3,2,4,+1),"not confirmed with only 1 bar on the right (no lookahead)");
  // sweep: wick to 94.6 (< 95) and close 96.4 (> 95)
  Bars s1=b; s1.push_back(B(98.8,99,94.6,96.4)); int e=(int)s1.size()-1;
  CHECK(LIQ_SweepAt(s1.data(),e,2,50,+1,lvl) && lvl==95.0,"wick through + close back = SWEEP of SSL 95");
  CHECK(!LIQ_PoolTakenAt(s1.data(),e,2,50,+1),"sweep is not a breakout");
  // breakout: close 94.8 (< 95) -> not a sweep, pool taken
  Bars s2=b; s2.push_back(B(98.8,99,94.5,94.8)); e=(int)s2.size()-1;
  CHECK(!LIQ_SweepAt(s2.data(),e,2,50,+1,lvl),"close beyond pool is NOT a sweep");
  CHECK(LIQ_PoolTakenAt(s2.data(),e,2,50,+1),"close beyond pool = taken");
  // already-taken pool cannot be swept later
  Bars s3=s2; s3.push_back(B(94.8,96,94.4,95.5)); e=(int)s3.size()-1;
  CHECK(!LIQ_SweepAt(s3.data(),e,2,50,+1,lvl),"pool broken earlier is not intact -> no sweep");
  // sweep of a pool that is outside lookback is ignored
  CHECK(!LIQ_SweepAt(s1.data(),(int)s1.size()-1,2,3,+1,lvl),"pool beyond lookback ignored");
  // touching exactly the level (no penetration) is not a sweep
  Bars s4=b; s4.push_back(B(98.8,99,95.0,96.4)); e=(int)s4.size()-1;
  CHECK(!LIQ_SweepAt(s4.data(),e,2,50,+1,lvl),"equal low touch without penetration is not a sweep");
  // Mirror -> buy-side sweep before a short, level reported as a real price (+95 mirrored = -95 -> 95 high)
  Bars m=Mirror(s1); e=(int)m.size()-1;
  CHECK(LIQ_SweepAt(m.data(),e,2,50,-1,lvl) && lvl==-95.0,"BSL sweep mirrored (level as real price)");
}

int main(){
  TestCalendar(); TestDST(); TestServerModels(); TestSessions(); TestOrderBlocks(); TestLiquidity();
  std::printf("\nSMC RESULT: %d passed, %d failed\n",g_pass,g_fail);
  return g_fail==0?0:1;
}
