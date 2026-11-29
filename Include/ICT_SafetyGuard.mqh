/*
Project: ICT-MT5
Module: ICT_SafetyGuard
Description: P0 execution safety layer. Independent of the strategy modules.
             - Demo-only execution: refuses to initialise on REAL or CONTEST accounts.
               The Strategy Tester is allowed (simulated, never reaches a broker).
             - Trading disabled by default: signal-only mode unless explicitly enabled.
             - Emergency kill switch: input flag OR terminal global variable "ICT_EA_KILL" > 0.
               Closes this EA's positions and blocks new orders.
             - Daily loss cap computed from broker deal history (profit + commission + swap + fee)
               plus floating P&L of this EA's open positions, against start-of-day balance.
               On breach: closes this EA's positions and halts until the next server day.
               Halt state persists across restarts via a terminal global variable.
             - Trades-per-day counted from deal history (survives restarts).
Dependencies: Trade/Trade.mqh (MetaQuotes standard library).
*/
#ifndef ICT_SAFETY_GUARD_MQH
#define ICT_SAFETY_GUARD_MQH

#include <Trade/Trade.mqh>

#define ICT_KILL_GV "ICT_EA_KILL"

class CSafetyGuard
  {
private:
   string   m_symbol;
   long     m_magic;
   double   m_maxDailyLossPct;
   int      m_maxTradesPerDay;
   bool     m_tradingEnabled;
   bool     m_emergencyInput;
   bool     m_isTester;

   bool     m_killActive;
   bool     m_dailyHalted;
   double   m_realizedToday;
   double   m_floatingNow;
   double   m_startBalance;
   double   m_dayStartEquity;   // P1: equity at the first observation of the server day (persisted)
   double   m_dailyLimit;       // P1: money value of the daily cap
   double   m_dayLoss;          // P1: max(equity drawdown since day start, EA realized+floating loss)
   int      m_tradesToday;
   datetime m_lastUpdate;
   string   m_haltGv;
   string   m_dayEqGv;
   string   m_dayEqDayGv;
   CTrade   m_trade;

   datetime ServerDayStart() const
     {
      const datetime now=TimeCurrent();
      return now-(now%86400);
     }

   void ScanHistory()
     {
      m_realizedToday=0.0;
      m_tradesToday=0;
      const datetime from=ServerDayStart();
      if(!HistorySelect(from,TimeCurrent()+60))
         return;
      const int total=HistoryDealsTotal();
      for(int i=0;i<total;i++)
        {
         const ulong deal=HistoryDealGetTicket(i);
         if(deal==0) continue;
         if(HistoryDealGetInteger(deal,DEAL_MAGIC)!=m_magic) continue;
         if(HistoryDealGetString(deal,DEAL_SYMBOL)!=m_symbol) continue;
         m_realizedToday+=HistoryDealGetDouble(deal,DEAL_PROFIT)
                         +HistoryDealGetDouble(deal,DEAL_COMMISSION)
                         +HistoryDealGetDouble(deal,DEAL_SWAP)
                         +HistoryDealGetDouble(deal,DEAL_FEE);
         if(HistoryDealGetInteger(deal,DEAL_ENTRY)==DEAL_ENTRY_IN)
            m_tradesToday++;
        }
     }

   void ScanFloating()
     {
      m_floatingNow=0.0;
      for(int i=PositionsTotal()-1;i>=0;i--)
        {
         const ulong ticket=PositionGetTicket(i);
         if(ticket==0) continue;
         if(PositionGetInteger(POSITION_MAGIC)!=m_magic) continue;
         if(PositionGetString(POSITION_SYMBOL)!=m_symbol) continue;
         m_floatingNow+=PositionGetDouble(POSITION_PROFIT)+PositionGetDouble(POSITION_SWAP);
        }
     }

   bool HaltPersistedForToday() const
     {
      if(!GlobalVariableCheck(m_haltGv)) return false;
      return (datetime)GlobalVariableGet(m_haltGv)==ServerDayStart();
     }

   void PersistHalt()
     {
      GlobalVariableSet(m_haltGv,(double)ServerDayStart());
     }

   // P1: start-of-day equity, persisted so restarts keep the same reference.
   // If the EA first starts mid-day, the reference is current equity minus today's
   // EA realized + floating P&L (i.e. equity before the EA's trades today).
   void UpdateDayStartEquity()
     {
      const double today=(double)ServerDayStart();
      if(GlobalVariableCheck(m_dayEqDayGv) && GlobalVariableGet(m_dayEqDayGv)==today && GlobalVariableCheck(m_dayEqGv))
        {
         m_dayStartEquity=GlobalVariableGet(m_dayEqGv);
         return;
        }
      m_dayStartEquity=AccountInfoDouble(ACCOUNT_EQUITY)-(m_realizedToday+m_floatingNow);
      GlobalVariableSet(m_dayEqGv,m_dayStartEquity);
      GlobalVariableSet(m_dayEqDayGv,today);
      Print("[ICT_SAFETY] day-start equity set to ",DoubleToString(m_dayStartEquity,2));
     }

public:
            CSafetyGuard()
     {
      m_symbol="";
      m_magic=0;
      m_maxDailyLossPct=2.0;
      m_maxTradesPerDay=3;
      m_tradingEnabled=false;
      m_emergencyInput=false;
      m_isTester=false;
      m_killActive=false;
      m_dailyHalted=false;
      m_realizedToday=0.0;
      m_floatingNow=0.0;
      m_startBalance=0.0;
      m_dayStartEquity=0.0;
      m_dailyLimit=0.0;
      m_dayLoss=0.0;
      m_tradesToday=0;
      m_lastUpdate=0;
      m_haltGv="";
      m_dayEqGv="";
      m_dayEqDayGv="";
     }

   // Returns false if the EA must not run at all (wrong account type / symbol).
   bool Init(const string symbol,const long magic,const double maxDailyLossPct,const int maxTradesPerDay,
             const bool tradingEnabled,const bool emergencyStop)
     {
      m_symbol=symbol;
      m_magic=magic;
      m_maxDailyLossPct=maxDailyLossPct;
      m_maxTradesPerDay=maxTradesPerDay;
      m_tradingEnabled=tradingEnabled;
      m_emergencyInput=emergencyStop;
      m_isTester=(MQLInfoInteger(MQL_TESTER)!=0);
      m_haltGv="ICT_EA_HALT_"+IntegerToString(m_magic);
      m_dayEqGv="ICT_EA_DAYEQ_"+IntegerToString(m_magic);
      m_dayEqDayGv="ICT_EA_DAYEQD_"+IntegerToString(m_magic);
      m_trade.SetExpertMagicNumber((ulong)m_magic);
      m_trade.SetTypeFillingBySymbol(m_symbol);

      if(!IsDemoOrTester())
        {
         Print("[ICT_SAFETY] REFUSED: account trade mode is not DEMO (mode=",
               EnumToString((ENUM_ACCOUNT_TRADE_MODE)AccountInfoInteger(ACCOUNT_TRADE_MODE)),
               "). This EA is demo-only. Removing EA.");
         return false;
        }
      if(!SymbolSelect(m_symbol,true) || SymbolInfoDouble(m_symbol,SYMBOL_TRADE_CONTRACT_SIZE)<=0.0)
        {
         Print("[ICT_SAFETY] REFUSED: symbol '",m_symbol,"' not available on this server.");
         return false;
        }
      if(m_symbol!=_Symbol)
        {
         Print("[ICT_SAFETY] REFUSED: EA symbol '",m_symbol,"' must match the chart symbol '",_Symbol,
               "' (modules use chart _Point/_Digits).");
         return false;
        }

      Print("[ICT_SAFETY] account mode=",(m_isTester?"STRATEGY_TESTER":"DEMO"),
            " | trading=",(m_tradingEnabled?"ENABLED (demo)":"DISABLED (signal-only)"),
            " | magic=",m_magic," | maxDailyLoss=",DoubleToString(m_maxDailyLossPct,2),"%",
            " | maxTrades/day=",m_maxTradesPerDay);
      Print("[ICT_SAFETY] ",m_symbol," spec: digits=",SymbolInfoInteger(m_symbol,SYMBOL_DIGITS),
            " point=",DoubleToString(SymbolInfoDouble(m_symbol,SYMBOL_POINT),_Digits),
            " contract=",DoubleToString(SymbolInfoDouble(m_symbol,SYMBOL_TRADE_CONTRACT_SIZE),2),
            " tickSize=",DoubleToString(SymbolInfoDouble(m_symbol,SYMBOL_TRADE_TICK_SIZE),_Digits),
            " tickValue=",DoubleToString(SymbolInfoDouble(m_symbol,SYMBOL_TRADE_TICK_VALUE),4),
            " minLot=",DoubleToString(SymbolInfoDouble(m_symbol,SYMBOL_VOLUME_MIN),2),
            " lotStep=",DoubleToString(SymbolInfoDouble(m_symbol,SYMBOL_VOLUME_STEP),2),
            " stopsLevel=",SymbolInfoInteger(m_symbol,SYMBOL_TRADE_STOPS_LEVEL));

      Update(true);
      return true;
     }

   bool IsDemoOrTester() const
     {
      if(MQLInfoInteger(MQL_TESTER)!=0) return true;
      return (AccountInfoInteger(ACCOUNT_TRADE_MODE)==ACCOUNT_TRADE_MODE_DEMO);
     }

   // Recomputes kill switch, daily P&L and trade count. Throttled to once per second unless forced.
   void Update(const bool force=false)
     {
      const datetime now=TimeCurrent();
      if(!force && now==m_lastUpdate) return;
      m_lastUpdate=now;

      const bool gvKill=(GlobalVariableCheck(ICT_KILL_GV) && GlobalVariableGet(ICT_KILL_GV)>0.0);
      const bool killNow=(m_emergencyInput || gvKill);
      if(killNow && !m_killActive)
         Print("[ICT_SAFETY] EMERGENCY STOP active (input=",m_emergencyInput,", GV ",ICT_KILL_GV,"=",gvKill,"). Closing EA positions, blocking new orders.");
      m_killActive=killNow;

      ScanHistory();
      ScanFloating();
      m_startBalance=AccountInfoDouble(ACCOUNT_BALANCE)-m_realizedToday;
      UpdateDayStartEquity();

      // P1: 2% of START-OF-DAY EQUITY. Loss is the worse of (a) account equity drawdown since
      // day start and (b) this EA's realized + floating P&L today.
      m_dailyLimit=m_dayStartEquity*(m_maxDailyLossPct/100.0);
      const double equityLoss=m_dayStartEquity-AccountInfoDouble(ACCOUNT_EQUITY);
      const double eaLoss=-(m_realizedToday+m_floatingNow);
      m_dayLoss=MathMax(0.0,MathMax(equityLoss,eaLoss));

      m_dailyHalted=HaltPersistedForToday();
      if(!m_dailyHalted && m_dailyLimit>0.0 && m_dayLoss>=m_dailyLimit)
        {
         m_dailyHalted=true;
         PersistHalt();
         Print("[ICT_SAFETY] DAILY LOSS CAP HIT: dayStartEquity=",DoubleToString(m_dayStartEquity,2),
               " equityLoss=",DoubleToString(equityLoss,2)," eaRealized=",DoubleToString(m_realizedToday,2),
               " eaFloating=",DoubleToString(m_floatingNow,2)," limit=-",DoubleToString(m_dailyLimit,2),
               ". Closing EA positions, halted until next server day.");
        }

      if(m_killActive || m_dailyHalted)
         CloseAllEAPositions();
     }

   void CloseAllEAPositions()
     {
      if(!IsDemoOrTester()) return;            // never send anything on a non-demo account
      for(int i=PositionsTotal()-1;i>=0;i--)
        {
         const ulong ticket=PositionGetTicket(i);
         if(ticket==0) continue;
         if(PositionGetInteger(POSITION_MAGIC)!=m_magic) continue;
         if(PositionGetString(POSITION_SYMBOL)!=m_symbol) continue;
         if(!m_trade.PositionClose(ticket))
            Print("[ICT_SAFETY] close failed ticket=",ticket," retcode=",m_trade.ResultRetcode()," ",m_trade.ResultRetcodeDescription());
        }
     }

   // Final gate immediately before OrderSend. Every condition is re-checked live.
   bool CanSendOrder(string &why)
     {
      Update(true);
      if(!IsDemoOrTester())      { why="account is not DEMO"; return false; }
      if(!m_tradingEnabled)      { why="trading disabled (signal-only mode)"; return false; }
      if(m_killActive)           { why="emergency stop active"; return false; }
      if(m_dailyHalted)          { why="daily loss cap reached"; return false; }
      if(m_tradesToday>=m_maxTradesPerDay) { why="max trades per day reached"; return false; }
      why="";
      return true;
     }

   // P1: money that can still be lost today before the cap. The sizer rejects any trade
   // whose 1% worst-case risk exceeds this, so a new trade can never push the day past -2%.
   double RemainingDailyBudget() const
     {
      if(m_dailyHalted || m_killActive) return 0.0;
      return MathMax(0.0,m_dailyLimit-m_dayLoss);
     }
   double DayStartEquity() const { return m_dayStartEquity; }
   double DayLoss() const { return m_dayLoss; }
   double DailyLimit() const { return m_dailyLimit; }

   bool   IsTradingEnabled() const { return m_tradingEnabled; }
   bool   IsKillActive() const { return m_killActive; }
   bool   IsDailyHalted() const { return m_dailyHalted; }
   int    TradesToday() const { return m_tradesToday; }
   double RealizedToday() const { return m_realizedToday; }
   double FloatingNow() const { return m_floatingNow; }
   long   Magic() const { return m_magic; }
  };

#endif
