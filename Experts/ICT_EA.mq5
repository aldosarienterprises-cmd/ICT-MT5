#property copyright "Malibongwe Ndhlovu"
#property link      "https://github.com/MB-Ndhlovu/ICT-MT5"
#property version   "1.04"
// v1.03 (P0): compile fixes + demo-only safety layer (ICT_SafetyGuard). Strategy logic unchanged.
// v1.04 (P1): spec-based position sizing incl. costs (ICT_PositionSizer), validated SL/TP,
//             equity-based daily cap with pre-trade budget, duplicate-order prevention.
//             SMC entry logic unchanged.

#include <Trade/Trade.mqh>
#include <ICT_SafetyGuard.mqh>
#include <ICT_PositionSizer.mqh>
#include <ICT_MarketStructure.mqh>
#include <ICT_OrderBlocks.mqh>
#include <ICT_FairValueGap.mqh>
#include <ICT_LiquidityPools.mqh>
#include <ICT_KillZones.mqh>
#include <ICT_PDArray.mqh>
#include <ICT_RiskManager.mqh>
#include <ICT_SignalGenerator.mqh>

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

input group "=== ICT MODULES ==="
input int            ICT_Lookback           = 5;
input bool           ICT_UseLondonKZ        = true;
input bool           ICT_UseNYKZ            = true;
input bool           ICT_UseHigherTFFilter   = true;

input group "=== SIGNAL FILTERING ==="
input int            ICT_MinConfidence      = 60;
input bool           ICT_UseKillZoneOnly     = true;

input group "=== DIAGNOSTICS ==="
// P1: ICT_FixedLot removed — every order is sized by ICT_PositionSizer; no bypass exists.
input bool           ICT_DebugMode          = true;

CMarketStructure g_struct;
COrderBlocks     g_ob;
CFairValueGap    g_fvg;
CLiquidityPools  g_liq;
CKillZones       g_kz;
CPDArray         g_pd;
CRiskManager     g_rm;
CSignalGenerator g_sig;
CSafetyGuard     g_guard;
datetime         g_lastSignalOnlyLogBar=0;
datetime         g_lastOrderBar=0;          // P1: at most one order per execution bar
datetime         g_lastRejectLogBar=0;
int              g_tradesToday=0;
datetime         g_lastTradeDay=0;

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

   if(!g_guard.Init(ICT_Symbol,InpMagic,ICT_MaxDailyLoss,ICT_MaxTrades,InpEnableDemoTrading,InpEmergencyStop))
      return(INIT_FAILED);

   g_struct.Init(ICT_ExecTf,ICT_Symbol,ICT_Lookback,PERIOD_H1);
   g_ob.Init(ICT_Symbol,ICT_ExecTf,&g_struct);
   g_fvg.Init(ICT_Symbol,ICT_ExecTf);
   g_liq.Init(ICT_Symbol,ICT_ExecTf,ICT_Lookback);
   g_kz.Init();
   g_pd.Init(ICT_Symbol,PERIOD_D1);
   g_rm.Init(ICT_Symbol,ICT_RiskPercent,ICT_MaxDailyLoss);
   g_sig.Init(ICT_Symbol,&g_struct,&g_ob,&g_fvg,&g_liq,&g_kz,&g_pd,&g_rm,ICT_ExecTf);
   g_sig.SetMinConfidence(ICT_MinConfidence);
   g_sig.SetRequireKillZone(ICT_UseKillZoneOnly);
   g_lastTradeDay=CurrentDayKey();
   g_kz.SetSymbol(ICT_Symbol);
   return(INIT_SUCCEEDED);
  }

void OnDeinit(const int reason)
  {
   g_rm.Deinit();
   Print("[ICT_EA] Deinit reason=",reason);
  }

// =====================================================================
// P1 helpers
// =====================================================================
void LogRejectOncePerBar(const string why)
  {
   const datetime bar=iTime(ICT_Symbol,ICT_ExecTf,0);
   if(bar==g_lastRejectLogBar) return;
   g_lastRejectLogBar=bar;
   Print("[ICT_EA] TRADE REJECTED: ",why);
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

void RefreshModules()
  {
   g_struct.Refresh();
   g_ob.Refresh(20);
   g_fvg.Refresh(30);
   g_liq.Refresh();
   g_kz.Refresh();
   g_pd.Refresh();
   g_rm.Refresh();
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

   // ---- P1: SL/TP keep the signal's distances, re-anchored to the executable price ----
   const double slDist=MathAbs(sig.entryPrice-sig.stopLoss);
   const double tpDist=MathAbs(sig.takeProfit-sig.entryPrice);
   if(!(slDist>0.0) || !(tpDist>0.0))
     { LogRejectOncePerBar("signal has no valid SL/TP distance (ATR not ready?)"); return false; }

   SSizerSpec spec;
   if(!ReadSymbolSpec(spec))
     { LogRejectOncePerBar("symbol specification unavailable"); return false; }

   SSizerRequest q;
   q.isBuy=isBuy;
   q.entryPrice=entry;
   q.slPrice=(isBuy ? entry-slDist : entry+slDist);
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
   request.comment="ICT P1";

   // P1: local pre-validation (does not send anything to the server).
   MqlTradeCheckResult check={};
   if(!OrderCheck(request,check) || check.retcode!=0)
     { LogRejectOncePerBar("OrderCheck retcode="+IntegerToString(check.retcode)+" "+check.comment); return false; }

   g_lastOrderBar=bar;   // P1: mark before sending so a retry in the same bar is impossible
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
   Print("[ICT_EA] bias=",EnumToString(g_pd.GetDailyBias()),
         " kz=",g_kz.IsKillZoneTrue(),
         " state=",g_struct.StateToString(),
         " event=",g_struct.EventToString(),
         " conf=",sig.confidence,
         " dailyPnL=",DoubleToString(g_rm.GetDailyPnL(),2),
         " tradesToday=",g_tradesToday,
         " dayLoss=",DoubleToString(g_guard.DayLoss(),2),"/",DoubleToString(g_guard.DailyLimit(),2),
         " atrReady=",g_rm.IsATRReady(),
         " minConf=",g_sig.GetMinConfidence());
  }

void OnTick()
  {
   // P0: kill switch + daily loss cap are evaluated every tick (throttled to 1/s),
   // independently of whether a signal exists.
   g_guard.Update();
   if(g_guard.IsKillActive() || g_guard.IsDailyHalted())
      return;

   RefreshModules();

   const double bid=SymbolInfoDouble(ICT_Symbol,SYMBOL_BID);
   const ENUM_STRUCTURE_STATE structureState=g_struct.GetState();
   const ENUM_STRUCTURE_EVENT structureEvent=g_struct.GetLastEvent();
   const bool structureStrong=g_struct.IsBoSStrong();
   SOrderBlock bullOB;
   SOrderBlock bearOB;
   SFairValueGap bullFvg;
   SFairValueGap bearFvg;
   SLiquidityPool bslPool;
   SLiquidityPool sslPool;
   const bool structureTouched=(structureState!=STRUCTURE_NEUTRAL || structureEvent!=EVENT_NONE || structureStrong);
   const bool obTouched=(g_ob.IsPriceInBullishOBZone(bid) || g_ob.IsPriceInBearishOBZone(bid) || g_ob.GetNearestBullishOB(bid,bullOB) || g_ob.GetNearestBearishOB(bid,bearOB) || g_ob.CountActiveBullishOBs()>0 || g_ob.CountActiveBearishOBs()>0);
   const bool fvgTouched=(g_fvg.IsPriceInBullishFVG(bid) || g_fvg.IsPriceInBearishFVG(bid) || g_fvg.GetNearestOpenBullishFVG(bid,bullFvg) || g_fvg.GetNearestOpenBearishFVG(bid,bearFvg) || g_fvg.CountOpenBullishFVGs()>0 || g_fvg.CountOpenBearishFVGs()>0);
   const bool liqTouched=(g_liq.GetNearestBSL(bid,bslPool) || g_liq.GetNearestSSL(bid,sslPool) || g_liq.WasLiquiditySwept()!=SWEEP_NONE || g_liq.CountSweptPools()>0);
   const bool pdTouched=(g_pd.IsInDiscountZone(bid) || g_pd.IsInPremiumZone(bid) || g_pd.IsInOTEBuyZone(bid) || g_pd.IsInOTESellZone(bid) || g_pd.GetFib50()>0.0);
   const bool kzTouched=ICT_UseKillZoneOnly ? g_kz.IsKillZoneTrue() : true;
   const bool rmTouched=(g_rm.GetState()!=RISK_HALTED && g_rm.GetDailyLossCap()>0.0 && g_rm.GetPipSize()>0.0 && g_rm.GetPipValuePerLot()>0.0);
   if(!(structureTouched && obTouched && fvgTouched && liqTouched && pdTouched && kzTouched && rmTouched))
      return;

   SSignal sig=g_sig.CheckSignals();
   if(ICT_DebugMode)
      PrintDebugStatus(sig);
   if(sig.direction==SIGNAL_NONE)
      return;
   if(sig.confidence<ICT_MinConfidence)
      return;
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
