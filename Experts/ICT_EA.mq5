#property copyright "Malibongwe Ndhlovu"
#property link      "https://github.com/MB-Ndhlovu/ICT-MT5"
#property version   "1.06"
// v1.03 (P0): compile fixes + demo-only safety layer (ICT_SafetyGuard). Strategy logic unchanged.
// v1.04 (P1): spec-based position sizing incl. costs (ICT_PositionSizer), validated SL/TP,
//             equity-based daily cap with pre-trade budget, duplicate-order prevention.
//             SMC entry logic unchanged.
// v1.05 (P2): SMC logic rebuilt on closed bars: mandatory liquidity sweep, M5 MSS + order block
//             (fixed invalidation), H1/M15 structure alignment, DST-aware kill zones, structural
//             stop. Decision = SMC_Evaluate() (same code as tests/cpp unit tests + real-data
//             backtest). All P0/P1 safety, sizing and execution controls unchanged.
// v1.06 (P3): demo-validation tooling only — signal journal CSV, IC Markets server/account check,
//             bar export script. Strategy logic and defaults identical to v1.05. Signal-only default.

#include <Trade/Trade.mqh>
#include <ICT_SafetyGuard.mqh>
#include <ICT_PositionSizer.mqh>
#include <ICT_RiskManager.mqh>
#include <ICT_SignalGenerator.mqh>     // pulls in KillZones, OrderBlocks, LiquidityPools, MarketStructure, FVG

input group "=== SAFETY (P0) ==="
input bool           InpEnableDemoTrading   = false;     // Allow order sending (DEMO accounts only). false = signal-only
input bool           InpEmergencyStop       = false;     // Kill switch: close EA positions + block orders
input long           InpMagic               = 20261129;  // Magic number identifying this EA's trades

input group "=== SYMBOL & TIMEFRAME ==="
input string         ICT_Symbol            = "XAUUSD";
input ENUM_TIMEFRAMES ICT_ExecTf           = PERIOD_M5;

input group "=== RISK MANAGEMENT ==="
input double         ICT_RiskPercent       = 1.0;        // % of equity per trade (0 < x <= 1.0)
input double         ICT_MaxDailyLoss       = 2.0;        // % of start-of-day equity (0 < x <= 2.0)
input int            ICT_MaxTrades          = 3;          // max new trades per server day (1..3)

input group "=== EXECUTION COSTS (P1) ==="
input double         InpCommissionPerLotSide = 3.50;      // account ccy per 1.0 lot per side (IC Raw; set 0 for Standard)
input int            InpSlippagePoints      = 30;         // estimated adverse slippage per fill, points (30 = $0.30 on 2-digit gold)
input int            InpMaxSpreadPoints     = 50;         // reject trade if spread wider than this, points

input group "=== SESSIONS (P2: DST-aware) ==="
input ENUM_SERVER_TZ InpServerTZ            = SERVER_TZ_NY_PLUS7; // IC Markets: server = New York + 7h (GMT+2/+3)
input int            InpServerUtcOffset     = 0;          // only for SERVER_TZ_FIXED_UTC
input bool           ICT_UseLondonKZ        = false;      // London 03-05 NY (off: v1.02 gold filter excluded it)
input bool           ICT_UseNYKZ            = true;       // NY open 07-10 + NY close 15-17 NY time
input bool           ICT_UseKillZoneOnly     = true;      // false = ignore kill zones (testing only)

input group "=== SMC MODEL (P2) ==="
input int            ICT_Lookback           = 5;          // M5 fractal strength for liquidity pools
input int            InpMSSLookback         = 2;          // M5 fractal strength of the swing broken by the MSS
input int            InpM15Lookback         = 3;          // M15 structure fractal strength
input int            InpH1Lookback          = 3;          // H1 structure fractal strength
input bool           InpRequireM15Align     = true;       // M15 structure must match too (H1 always required)
input int            InpPoolLookbackBars    = 288;        // M5 bars searched for intact pools (288 = 24h)
input int            InpMSSWindowBars       = 12;         // max M5 bars sweep -> MSS
input int            InpEntryExpiryBars     = 24;         // max M5 bars MSS -> OB retest
input bool           InpRequireFVG          = true;       // displacement must leave an FVG
input double         InpSLBufferATR         = 0.10;       // SL beyond sweep extreme, x ATR14(M5)
input double         InpMinStopATR          = 0.5;        // reject stop < x ATR
input double         InpMaxStopATR          = 4.0;        // reject stop > x ATR
// P2: ICT_MinConfidence and ICT_UseHigherTFFilter removed. Every rule is mandatory (no partial
// score) and H1/M15 alignment is always required.

input group "=== DIAGNOSTICS ==="
// P1: ICT_FixedLot removed — every order is sized by ICT_PositionSizer; no bypass exists.
input bool           ICT_DebugMode          = true;
input bool           InpSignalJournal       = true;       // P3: write every setup / block / reject to MQL5/Files CSV

CKillZones       g_kz;
CRiskManager     g_rm;
CSignalGenerator g_sig;
CSafetyGuard     g_guard;
datetime         g_lastSignalOnlyLogBar=0;
datetime         g_lastOrderBar=0;          // P1: at most one order per execution bar
datetime         g_lastRejectLogBar=0;
int              g_tradesToday=0;
datetime         g_lastTradeDay=0;
datetime         g_lastEvalBar=0;           // P2: evaluate once per closed M5 bar
long             g_lastSetupTraded=0;       // P2: one order per setup
bool             g_clockOk=true;            // P2: server clock matches the time-zone model
int              g_journal=INVALID_HANDLE;  // P3: signal journal
SSignal          g_curSig;                  // P3: signal being processed (journal context)
bool             g_haveCurSig=false;
datetime         g_lastClockCheck=0;

int CurrentDayKey()
  {
   MqlDateTime dt;
   TimeToStruct(TimeCurrent(),dt);
   return dt.year*10000+dt.mon*100+dt.day;
  }

void ResetDailyCountersIfNeeded()
  {
   const int day=CurrentDayKey();
   if(day!=g_lastTradeDay)
     {
      g_lastTradeDay=day;
      g_tradesToday=0;
     }
  }

int OnInit()
  {
   // P0 safety gate runs first: non-demo account or wrong symbol => EA refuses to load.
   // P1: hard input limits (1% per trade, 2% per day, 3 trades per day).
   if(!(ICT_RiskPercent>0.0) || ICT_RiskPercent>1.0)
     { Print("[ICT_EA] REFUSED: ICT_RiskPercent must be in (0, 1.0]"); return(INIT_PARAMETERS_INCORRECT); }
   if(!(ICT_MaxDailyLoss>0.0) || ICT_MaxDailyLoss>2.0)
     { Print("[ICT_EA] REFUSED: ICT_MaxDailyLoss must be in (0, 2.0]"); return(INIT_PARAMETERS_INCORRECT); }
   if(ICT_MaxTrades<1 || ICT_MaxTrades>3)
     { Print("[ICT_EA] REFUSED: ICT_MaxTrades must be 1..3"); return(INIT_PARAMETERS_INCORRECT); }
   if(InpCommissionPerLotSide<0.0 || InpSlippagePoints<0 || InpMaxSpreadPoints<=0)
     { Print("[ICT_EA] REFUSED: invalid execution cost inputs"); return(INIT_PARAMETERS_INCORRECT); }
   if(ICT_ExecTf!=PERIOD_M5)
     { Print("[ICT_EA] REFUSED: P2 model executes on M5 (ICT_ExecTf must be M5)"); return(INIT_PARAMETERS_INCORRECT); }
   if(ICT_Lookback<2 || InpMSSLookback<1 || InpM15Lookback<1 || InpH1Lookback<1 || InpPoolLookbackBars<20 ||
      InpMSSWindowBars<1 || InpEntryExpiryBars<1 || InpSLBufferATR<0.0 || !(InpMinStopATR>0.0) || InpMaxStopATR<=InpMinStopATR)
     { Print("[ICT_EA] REFUSED: invalid SMC model inputs"); return(INIT_PARAMETERS_INCORRECT); }
   if(InpServerTZ==SERVER_TZ_FIXED_UTC && (InpServerUtcOffset<-12 || InpServerUtcOffset>14))
     { Print("[ICT_EA] REFUSED: InpServerUtcOffset out of range"); return(INIT_PARAMETERS_INCORRECT); }

   if(!g_guard.Init(ICT_Symbol,InpMagic,ICT_MaxDailyLoss,ICT_MaxTrades,InpEnableDemoTrading,InpEmergencyStop))
      return(INIT_FAILED);

   const int mask=(ICT_UseLondonKZ ? KZ_MASK_LONDON : 0)|(ICT_UseNYKZ ? (KZ_MASK_NY_OPEN|KZ_MASK_NY_CLOSE) : 0);
   if(ICT_UseKillZoneOnly && mask==0)
     { Print("[ICT_EA] REFUSED: no kill zone enabled"); return(INIT_PARAMETERS_INCORRECT); }
   g_kz.Init(InpServerTZ,InpServerUtcOffset,mask);
   g_kz.SetSymbol(ICT_Symbol);
   g_rm.Init(ICT_Symbol,ICT_RiskPercent,ICT_MaxDailyLoss);

   SSMCParams p;
   SMC_DefaultParams(p);
   p.kPool=ICT_Lookback; p.kMSS=InpMSSLookback; p.kM15=InpM15Lookback; p.kH1=InpH1Lookback;
   p.poolLookback=InpPoolLookbackBars; p.mssWindow=InpMSSWindowBars; p.entryExpiry=InpEntryExpiryBars;
   p.requireFVG=InpRequireFVG; p.requireSession=ICT_UseKillZoneOnly; p.requireM15=InpRequireM15Align;
   p.slBufferATR=InpSLBufferATR; p.minStopATR=InpMinStopATR; p.maxStopATR=InpMaxStopATR;
   p.rr=g_rm.GetRRRatio(); p.sessionMask=mask; p.tzMode=InpServerTZ; p.fixedOffsetHours=InpServerUtcOffset;
   g_sig.Init(ICT_Symbol,&g_rm,p);
   g_lastTradeDay=CurrentDayKey();

   CheckClock(true);
   // P3: IC Markets SC demo validation context (informational; the P0 demo-only gate still applies).
   const string server=AccountInfoString(ACCOUNT_SERVER);
   Print("[ICT_EA] account: server=",server," company=",AccountInfoString(ACCOUNT_COMPANY),
         " login=",AccountInfoInteger(ACCOUNT_LOGIN)," currency=",AccountInfoString(ACCOUNT_CURRENCY),
         " leverage=1:",AccountInfoInteger(ACCOUNT_LEVERAGE)," equity=",DoubleToString(AccountInfoDouble(ACCOUNT_EQUITY),2));
   if(MQLInfoInteger(MQL_TESTER)==0 && StringFind(server,"ICMarkets")<0)
      Print("[ICT_EA] WARNING: server '",server,"' is not IC Markets. Time-zone model NY+7 and cost inputs were set for IC Markets.");
   if(InpEnableDemoTrading)
      Print("[ICT_EA] WARNING: InpEnableDemoTrading=true. P3 validation is SIGNAL-ONLY; set it to false.");
   JournalOpen();
   Print("[ICT_EA] P2 model: sweep(k=",ICT_Lookback,",",InpPoolLookbackBars," bars) -> MSS(k=",InpMSSLookback,
         ",<=",InpMSSWindowBars," bars",(InpRequireFVG?",FVG":""),") -> OB retest(<=",InpEntryExpiryBars,
         " bars, discount) | align H1(k=",InpH1Lookback,")+M15(k=",InpM15Lookback,") | sessions mask=",mask,
         (ICT_UseKillZoneOnly?"":" (IGNORED)")," | RR=",DoubleToString(p.rr,1));
   return(INIT_SUCCEEDED);
  }

void OnDeinit(const int reason)
  {
   g_rm.Deinit();
   if(g_journal!=INVALID_HANDLE) { FileClose(g_journal); g_journal=INVALID_HANDLE; }
   Print("[ICT_EA] Deinit reason=",reason);
  }

// =====================================================================
// P1 helpers
// =====================================================================
// ---------------------------------------------------------------------
// P3: signal journal (MQL5/Files/ICT_signals_<server>_<magic>.csv, or the tester agent's Files folder).
// One row per completed setup (with the filter verdict) and per execution-stage block/reject.
// Lets demo signals be compared one-to-one with tests/cpp/backtest_research.cpp on exported bars.
// ---------------------------------------------------------------------
void JournalOpen()
  {
   if(!InpSignalJournal) return;
   string server=AccountInfoString(ACCOUNT_SERVER);
   StringReplace(server," ","_");
   const string name="ICT_signals_"+server+"_"+IntegerToString(InpMagic)+".csv";
   g_journal=FileOpen(name,FILE_READ|FILE_WRITE|FILE_CSV|FILE_ANSI|FILE_SHARE_READ,',');
   if(g_journal==INVALID_HANDLE) { Print("[ICT_EA] journal: cannot open ",name," err=",GetLastError()); return; }
   if(FileSize(g_journal)==0)
      FileWrite(g_journal,"server_time","ny_time","stage","status","dir","reason","sweep_time","pool","ob_low","ob_high",
                "equilibrium","stop","atr","bid","ask","spread_pts","lots","entry","sl","tp","risk_pct");
   FileSeek(g_journal,0,SEEK_END);
   Print("[ICT_EA] journal: ",name," (",(MQLInfoInteger(MQL_TESTER)!=0?"tester agent Files folder":"MQL5/Files"),")");
  }

void JournalRow(const string stage,const string status,const int dir,const string reason,const SSMCSetup &st,
                const double lots,const double entry,const double sl,const double tp,const double riskPct)
  {
   if(g_journal==INVALID_HANDLE) return;
   MqlTick tk; SymbolInfoTick(ICT_Symbol,tk);
   const datetime now=TimeCurrent();
   FileWrite(g_journal,TimeToString(now,TIME_DATE|TIME_SECONDS),
             TimeToString((datetime)g_kz.ServerToNY(now),TIME_DATE|TIME_MINUTES),stage,status,
             (dir>0?"BUY":(dir<0?"SELL":"-")),reason,
             (st.setupId!=0?TimeToString((datetime)st.setupId,TIME_DATE|TIME_MINUTES):""),
             DoubleToString(st.poolLevel,_Digits),DoubleToString(st.obLow,_Digits),DoubleToString(st.obHigh,_Digits),
             DoubleToString(st.equilibrium,_Digits),DoubleToString(st.stopLoss,_Digits),DoubleToString(st.atr,_Digits),
             DoubleToString(tk.bid,_Digits),DoubleToString(tk.ask,_Digits),
             IntegerToString((long)SymbolInfoInteger(ICT_Symbol,SYMBOL_SPREAD)),
             DoubleToString(lots,2),DoubleToString(entry,_Digits),DoubleToString(sl,_Digits),DoubleToString(tp,_Digits),
             DoubleToString(riskPct,3));
   FileFlush(g_journal);
  }

void LogRejectOncePerBar(const string why)
  {
   const datetime bar=iTime(ICT_Symbol,ICT_ExecTf,0);
   if(bar==g_lastRejectLogBar) return;
   g_lastRejectLogBar=bar;
   Print("[ICT_EA] TRADE REJECTED: ",why);
   if(g_haveCurSig)
      JournalRow("execution","REJECTED",(g_curSig.direction==SIGNAL_BUY?1:-1),why,g_sig.LastSetup(),0,0,0,0,0);
  }

// Any open position on the symbol (EA or manual) or any EA pending order blocks a new entry.
bool HasExposureOrPending()
  {
   for(int i=PositionsTotal()-1;i>=0;i--)
     {
      const ulong t=PositionGetTicket(i);
      if(t!=0 && PositionGetString(POSITION_SYMBOL)==ICT_Symbol) return true;
     }
   for(int i=OrdersTotal()-1;i>=0;i--)
     {
      const ulong t=OrderGetTicket(i);
      if(t!=0 && OrderGetString(ORDER_SYMBOL)==ICT_Symbol && OrderGetInteger(ORDER_MAGIC)==InpMagic) return true;
     }
   return false;
  }

double SymbolVolumeOpen()
  {
   double v=0.0;
   for(int i=PositionsTotal()-1;i>=0;i--)
     {
      const ulong t=PositionGetTicket(i);
      if(t!=0 && PositionGetString(POSITION_SYMBOL)==ICT_Symbol) v+=PositionGetDouble(POSITION_VOLUME);
     }
   return v;
  }

// Reads the live broker specification. Returns false if anything is missing.
bool ReadSymbolSpec(SSizerSpec &s)
  {
   s.tickSize=SymbolInfoDouble(ICT_Symbol,SYMBOL_TRADE_TICK_SIZE);
   s.tickValueLoss=SymbolInfoDouble(ICT_Symbol,SYMBOL_TRADE_TICK_VALUE_LOSS);
   if(!(s.tickValueLoss>0.0))
      s.tickValueLoss=SymbolInfoDouble(ICT_Symbol,SYMBOL_TRADE_TICK_VALUE);
   s.contractSize=SymbolInfoDouble(ICT_Symbol,SYMBOL_TRADE_CONTRACT_SIZE);
   s.point=SymbolInfoDouble(ICT_Symbol,SYMBOL_POINT);
   s.volMin=SymbolInfoDouble(ICT_Symbol,SYMBOL_VOLUME_MIN);
   s.volMax=SymbolInfoDouble(ICT_Symbol,SYMBOL_VOLUME_MAX);
   s.volStep=SymbolInfoDouble(ICT_Symbol,SYMBOL_VOLUME_STEP);
   s.volLimit=SymbolInfoDouble(ICT_Symbol,SYMBOL_VOLUME_LIMIT);
   s.stopsLevelPoints=(double)SymbolInfoInteger(ICT_Symbol,SYMBOL_TRADE_STOPS_LEVEL);
   s.sameCurrency=(AccountInfoString(ACCOUNT_CURRENCY)==SymbolInfoString(ICT_Symbol,SYMBOL_CURRENCY_PROFIT));
   return (s.point>0.0);
  }

ENUM_ORDER_TYPE_FILLING ResolveFilling()
  {
   const long modes=SymbolInfoInteger(ICT_Symbol,SYMBOL_FILLING_MODE);
   if((modes & SYMBOL_FILLING_FOK)!=0) return ORDER_FILLING_FOK;
   if((modes & SYMBOL_FILLING_IOC)!=0) return ORDER_FILLING_IOC;
   return ORDER_FILLING_RETURN;
  }

// P2: live terminals verify the broker clock against the session time-zone model.
// A mismatch blocks NEW signals (sessions would be evaluated at the wrong NY time).
void CheckClock(const bool force)
  {
   const datetime now=TimeCurrent();
   if(!force && now-g_lastClockCheck<3600) return;
   g_lastClockCheck=now;
   string msg="";
   const bool ok=g_kz.CheckServerClock(msg);
   if(ok!=g_clockOk || force)
      Print("[ICT_EA] CLOCK ",(ok?"OK":"MISMATCH - new signals blocked"),": ",msg);
   g_clockOk=ok;
  }

bool TradeCanProceed()
  {
   ResetDailyCountersIfNeeded();
   if(g_tradesToday>=ICT_MaxTrades)
      return false;
   return g_rm.CanOpenTrade();
  }

bool PlaceTrade(const SSignal &sig)
  {
   if(!TradeCanProceed())
      return false;

   // ---- P1: duplicate prevention ----
   const datetime bar=iTime(ICT_Symbol,ICT_ExecTf,0);
   if(bar==g_lastOrderBar)
      return false;                                   // one order per execution bar
   if(HasExposureOrPending())
      return false;                                   // never stack positions / orders

   // ---- P1: live executable price + spread filter ----
   MqlTick tick;
   if(!SymbolInfoTick(ICT_Symbol,tick) || tick.ask<=0.0 || tick.bid<=0.0 || tick.ask<tick.bid)
     { LogRejectOncePerBar("invalid tick"); return false; }
   const bool isBuy=(sig.direction==SIGNAL_BUY);
   const double point=SymbolInfoDouble(ICT_Symbol,SYMBOL_POINT);
   const double spread=tick.ask-tick.bid;
   if(spread>InpMaxSpreadPoints*point)
     { LogRejectOncePerBar("spread "+DoubleToString(spread/point,0)+" pts > max "+IntegerToString(InpMaxSpreadPoints)); return false; }
   const double entry=(isBuy ? tick.ask : tick.bid);

   // ---- P2: structural stop stays at its ABSOLUTE price (beyond the sweep); TP = RR x the
   //      real stop distance from the executable price. Entry must still be on the discount
   //      (buy) / premium (sell) side and the stop inside the ATR cap.
   if(sig.setupId!=0 && sig.setupId==g_lastSetupTraded)
      return false;                                   // one order per setup
   if(isBuy ? !(entry<=sig.equilibrium) : !(entry>=sig.equilibrium))
     { LogRejectOncePerBar("executable price "+DoubleToString(entry,_Digits)+" beyond equilibrium "+DoubleToString(sig.equilibrium,_Digits)); return false; }
   const double slDist=(isBuy ? entry-sig.stopLoss : sig.stopLoss-entry);
   if(!(slDist>0.0))
     { LogRejectOncePerBar("structural stop on wrong side of executable price"); return false; }
   if(sig.atr>0.0 && slDist>sig.maxStopATR*sig.atr)
     { LogRejectOncePerBar("stop "+DoubleToString(slDist,_Digits)+" > max "+DoubleToString(sig.maxStopATR,1)+"x ATR"); return false; }
   const double tpDist=slDist*sig.rrRatio;

   SSizerSpec spec;
   if(!ReadSymbolSpec(spec))
     { LogRejectOncePerBar("symbol specification unavailable"); return false; }

   SSizerRequest q;
   q.isBuy=isBuy;
   q.entryPrice=entry;
   q.slPrice=sig.stopLoss;
   q.tpPrice=(isBuy ? entry+tpDist : entry-tpDist);
   q.equity=AccountInfoDouble(ACCOUNT_EQUITY);
   q.riskPercent=ICT_RiskPercent;
   q.maxRiskPercent=1.0;
   q.commissionPerLotPerSide=InpCommissionPerLotSide;
   q.slippagePrice=InpSlippagePoints*point;
   q.spreadPrice=spread;
   g_guard.Update(true);
   q.dailyBudget=g_guard.RemainingDailyBudget();
   q.existingVolume=SymbolVolumeOpen();

   SSizerResult r;
   if(!SizerCalculate(spec,q,r))
     {
      LogRejectOncePerBar("sizer: "+SizerReasonText(r.reason)+
                          " | equity="+DoubleToString(q.equity,2)+" stop="+DoubleToString(slDist,_Digits)+
                          " lossPerLot="+DoubleToString(r.lossPerLot,2)+" target="+DoubleToString(r.riskTarget,2)+
                          " dailyBudget="+DoubleToString(q.dailyBudget,2));
      return false;
     }
   const double volume=r.lots;
   const double sl=r.slPrice;
   const double tp=r.tpPrice;

   // ---- P1: margin check (local calculation, nothing is sent) ----
   double margin=0.0;
   const ENUM_ORDER_TYPE otype=(isBuy ? ORDER_TYPE_BUY : ORDER_TYPE_SELL);
   if(!OrderCalcMargin(otype,ICT_Symbol,volume,entry,margin) || margin<=0.0 || margin>AccountInfoDouble(ACCOUNT_MARGIN_FREE))
     { LogRejectOncePerBar("insufficient or unknown margin ("+DoubleToString(margin,2)+")"); return false; }

   if(ICT_DebugMode)
      Print("[ICT_EA] SIZING ",(isBuy?"BUY":"SELL")," entry=",DoubleToString(entry,_Digits),
            " sl=",DoubleToString(sl,_Digits)," tp=",DoubleToString(tp,_Digits),
            " stopDist=",DoubleToString(r.stopDist,_Digits)," spread=",DoubleToString(spread,_Digits),
            " | lossPerLot=",DoubleToString(r.lossPerLot,2)," (price ",DoubleToString(r.priceLossPerLot,2),
            " + slip ",DoubleToString(r.slipCostPerLot,2)," + comm ",DoubleToString(r.commPerLot,2),")",
            " | lots=",DoubleToString(volume,2)," worstCase=",DoubleToString(r.worstCaseLoss,2),
            " (",DoubleToString(r.worstCasePct,3),"% of equity, target ",DoubleToString(r.riskTarget,2),")",
            " margin=",DoubleToString(margin,2));

   // P0 final gate: demo account + trading enabled + no kill switch + daily cap + trades/day.
   string blockReason="";
   if(!g_guard.CanSendOrder(blockReason))
     {
      if(bar!=g_lastSignalOnlyLogBar)
        {
         g_lastSignalOnlyLogBar=bar;
         JournalRow("execution","BLOCKED",(isBuy?1:-1),blockReason,g_sig.LastSetup(),volume,entry,sl,tp,r.worstCasePct);
         Print("[ICT_EA] ORDER BLOCKED (",blockReason,") | would ",EnumToString(sig.direction),
               " conf=",sig.confidence," vol=",DoubleToString(volume,2),
               " entry=",DoubleToString(entry,_Digits)," sl=",DoubleToString(sl,_Digits)," tp=",DoubleToString(tp,_Digits));
        }
      return false;
     }

   MqlTradeRequest request={};
   MqlTradeResult result={};
   request.action=TRADE_ACTION_DEAL;
   request.symbol=ICT_Symbol;
   request.magic=(ulong)InpMagic;
   request.volume=volume;
   request.price=entry;
   request.sl=sl;
   request.tp=tp;
   request.deviation=(ulong)InpSlippagePoints;      // P1: same tolerance as the slippage estimate
   request.type=otype;
   request.type_time=ORDER_TIME_GTC;
   request.type_filling=ResolveFilling();            // P1: from SYMBOL_FILLING_MODE, not hardcoded FOK
   request.comment="ICT P2";

   // P1: local pre-validation (does not send anything to the server).
   MqlTradeCheckResult check={};
   if(!OrderCheck(request,check) || check.retcode!=0)
     { LogRejectOncePerBar("OrderCheck retcode="+IntegerToString(check.retcode)+" "+check.comment); return false; }

   g_lastOrderBar=bar;   // P1: mark before sending so a retry in the same bar is impossible
   g_lastSetupTraded=sig.setupId;
   if(!OrderSend(request,result))
     {
      Print("[ICT_EA] OrderSend failed: retcode=",result.retcode," ",result.comment);
      return false;
     }

   if(result.retcode==TRADE_RETCODE_DONE || result.retcode==TRADE_RETCODE_DONE_PARTIAL || result.retcode==TRADE_RETCODE_PLACED)
     {
      g_tradesToday++;
      g_kz.MarkTradeTaken();
      // P1: post-fill verification of real money at risk using the actual fill price/volume.
      const double fill=(result.price>0.0 ? result.price : entry);
      const double fillVol=(result.volume>0.0 ? result.volume : volume);
      const double vpp=spec.tickValueLoss/spec.tickSize;
      const double actualRisk=fillVol*(MathAbs(fill-sl)*vpp+q.slippagePrice*vpp+2.0*InpCommissionPerLotSide);
      Print("[ICT_EA] Trade opened: ",EnumToString(sig.direction)," conf=",sig.confidence,
            " vol=",DoubleToString(fillVol,2)," fill=",DoubleToString(fill,_Digits),
            " sl=",DoubleToString(sl,_Digits)," tp=",DoubleToString(tp,_Digits),
            " | risk at SL incl. costs=",DoubleToString(actualRisk,2),
            " (",DoubleToString(actualRisk/q.equity*100.0,3),"%)");
      JournalRow("execution","SENT",(isBuy?1:-1),"retcode="+IntegerToString(result.retcode),g_sig.LastSetup(),fillVol,fill,sl,tp,actualRisk/q.equity*100.0);
      if(actualRisk>r.riskTarget)
         Print("[ICT_EA] WARNING: fill slippage exceeded estimate; risk ",DoubleToString(actualRisk,2),
               " > target ",DoubleToString(r.riskTarget,2),". Increase InpSlippagePoints.");
      return true;
     }

   Print("[ICT_EA] Order rejected: ",result.retcode," / ",result.comment);
   return false;
  }

void PrintDebugStatus(const SSignal &sig)
  {
   Print("[ICT_EA] bar=",TimeToString(iTime(ICT_Symbol,ICT_ExecTf,1)),
         " NY=",TimeToString((datetime)g_kz.ServerToNY(TimeCurrent()),TIME_DATE|TIME_MINUTES),
         " kz=",g_kz.GetSessionName(),(g_kz.IsAllowedSession()?"(allowed)":""),
         " signal=",EnumToString(sig.direction)," | ",sig.reason,
         " | tradesToday=",g_tradesToday,
         " dayLoss=",DoubleToString(g_guard.DayLoss(),2),"/",DoubleToString(g_guard.DailyLimit(),2),
         " clock=",(g_clockOk?"ok":"MISMATCH"));
  }

void OnTick()
  {
   // P0: kill switch + daily loss cap are evaluated every tick (throttled to 1/s),
   // independently of whether a signal exists.
   g_guard.Update();
   if(g_guard.IsKillActive() || g_guard.IsDailyHalted())
      return;

   g_kz.Refresh();
   g_rm.Refresh();
   CheckClock(false);

   // P2: the model is evaluated once, on the close of each M5 bar.
   const datetime bar=iTime(ICT_Symbol,ICT_ExecTf,0);
   if(bar==0 || bar==g_lastEvalBar)
      return;
   g_lastEvalBar=bar;

   SSignal sig=g_sig.CheckSignals();
   if(ICT_DebugMode && (sig.direction!=SIGNAL_NONE || g_sig.LastSetup().rawDir!=0 || g_kz.IsAllowedSession()))
      PrintDebugStatus(sig);
   const SSMCSetup st=g_sig.LastSetup();
   if(st.rawDir!=0)
      JournalRow("setup",(st.reason==SMC_OK?"SIGNAL":"FILTERED"),st.rawDir,SMC_ReasonText(st.reason),st,0,st.entryRef,st.stopLoss,st.takeProfit,0);
   g_curSig=sig;
   g_haveCurSig=(sig.direction!=SIGNAL_NONE);
   if(sig.direction==SIGNAL_NONE)
      return;
   if(!g_clockOk)
     { LogRejectOncePerBar("server clock does not match time-zone model ("+EnumToString(InpServerTZ)+")"); return; }
   PlaceTrade(sig);
  }

void OnTradeTransaction(const MqlTradeTransaction &trans,const MqlTradeRequest &request,const MqlTradeResult &result)
  {
   if(trans.type!=TRADE_TRANSACTION_DEAL_ADD)
      return;
   g_guard.Update(true);   // P0: refresh daily P&L / trade count from deal history immediately
   if(!HistoryDealSelect(trans.deal))
      return;
   // P1: only this EA's deals on this symbol count (manual trades no longer pollute stats).
   if(HistoryDealGetInteger(trans.deal,DEAL_MAGIC)!=InpMagic) return;
   if(HistoryDealGetString(trans.deal,DEAL_SYMBOL)!=ICT_Symbol) return;
   const long entryType=HistoryDealGetInteger(trans.deal,DEAL_ENTRY);
   if(entryType!=DEAL_ENTRY_OUT && entryType!=DEAL_ENTRY_OUT_BY)
      return;
   const double net=HistoryDealGetDouble(trans.deal,DEAL_PROFIT)
                   +HistoryDealGetDouble(trans.deal,DEAL_COMMISSION)
                   +HistoryDealGetDouble(trans.deal,DEAL_SWAP)
                   +HistoryDealGetDouble(trans.deal,DEAL_FEE);
   const double price=HistoryDealGetDouble(trans.deal,DEAL_PRICE);
   const double volume=HistoryDealGetDouble(trans.deal,DEAL_VOLUME);
   // A closing SELL deal closes a BUY position.
   const bool positionWasBuy=(HistoryDealGetInteger(trans.deal,DEAL_TYPE)==DEAL_TYPE_SELL);
   g_rm.RecordClosedTrade(price,volume,net,positionWasBuy);
   g_kz.RecordSessionResult(net>0.0);
  }
