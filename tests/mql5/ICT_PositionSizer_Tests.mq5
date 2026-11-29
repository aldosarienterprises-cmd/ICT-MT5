//+------------------------------------------------------------------+
//| ICT_PositionSizer_Tests.mq5                                       |
//| In-terminal check of the P1 sizer against the LIVE broker spec.   |
//| Read-only: prints the XAUUSD specification and sample sizings.    |
//| It never calls OrderSend / OrderCheck and never modifies anything.|
//+------------------------------------------------------------------+
#property copyright "Malibongwe Ndhlovu"
#property version   "1.04"
#property script_show_inputs

#include <ICT_PositionSizer.mqh>

input string InpSymbol              = "XAUUSD";
input double InpCommissionPerLotSide= 3.50;
input int    InpSlippagePoints      = 30;

void OnStart()
  {
   if(!SymbolSelect(InpSymbol,true))
     { Print("Symbol not available: ",InpSymbol); return; }

   SSizerSpec s;
   s.tickSize=SymbolInfoDouble(InpSymbol,SYMBOL_TRADE_TICK_SIZE);
   s.tickValueLoss=SymbolInfoDouble(InpSymbol,SYMBOL_TRADE_TICK_VALUE_LOSS);
   if(!(s.tickValueLoss>0.0)) s.tickValueLoss=SymbolInfoDouble(InpSymbol,SYMBOL_TRADE_TICK_VALUE);
   s.contractSize=SymbolInfoDouble(InpSymbol,SYMBOL_TRADE_CONTRACT_SIZE);
   s.point=SymbolInfoDouble(InpSymbol,SYMBOL_POINT);
   s.volMin=SymbolInfoDouble(InpSymbol,SYMBOL_VOLUME_MIN);
   s.volMax=SymbolInfoDouble(InpSymbol,SYMBOL_VOLUME_MAX);
   s.volStep=SymbolInfoDouble(InpSymbol,SYMBOL_VOLUME_STEP);
   s.volLimit=SymbolInfoDouble(InpSymbol,SYMBOL_VOLUME_LIMIT);
   s.stopsLevelPoints=(double)SymbolInfoInteger(InpSymbol,SYMBOL_TRADE_STOPS_LEVEL);
   s.sameCurrency=(AccountInfoString(ACCOUNT_CURRENCY)==SymbolInfoString(InpSymbol,SYMBOL_CURRENCY_PROFIT));

   Print("=== ",InpSymbol," live specification (",AccountInfoString(ACCOUNT_COMPANY),", acct ccy ",AccountInfoString(ACCOUNT_CURRENCY),") ===");
   Print("digits=",SymbolInfoInteger(InpSymbol,SYMBOL_DIGITS)," point=",s.point," tickSize=",s.tickSize,
         " tickValueLoss=",s.tickValueLoss," contract=",s.contractSize);
   Print("volMin=",s.volMin," volMax=",s.volMax," volStep=",s.volStep," volLimit=",s.volLimit,
         " stopsLevel=",s.stopsLevelPoints," freezeLevel=",SymbolInfoInteger(InpSymbol,SYMBOL_TRADE_FREEZE_LEVEL),
         " fillingMode=",SymbolInfoInteger(InpSymbol,SYMBOL_FILLING_MODE),
         " sameCurrency=",s.sameCurrency);

   const double ask=SymbolInfoDouble(InpSymbol,SYMBOL_ASK);
   const double bid=SymbolInfoDouble(InpSymbol,SYMBOL_BID);
   const double ref=(ask>0.0 ? ask : 2650.0);
   const double equities[4]={1000,10000,50000,100000};
   const double stops[4]={5,10,20,50};
   for(int e=0;e<4;e++)
      for(int k=0;k<4;k++)
        {
         SSizerRequest q;
         q.isBuy=true; q.entryPrice=ref; q.slPrice=ref-stops[k]; q.tpPrice=ref+stops[k]*3.0;
         q.equity=equities[e]; q.riskPercent=1.0; q.maxRiskPercent=1.0;
         q.commissionPerLotPerSide=InpCommissionPerLotSide; q.slippagePrice=InpSlippagePoints*s.point;
         q.spreadPrice=(ask>bid && bid>0.0 ? ask-bid : 0.20); q.dailyBudget=equities[e]*0.02; q.existingVolume=0.0;
         SSizerResult r;
         const bool ok=SizerCalculate(s,q,r);
         PrintFormat("equity %9.0f stop $%6.2f -> %s lots=%.2f lossPerLot=%.2f worstCase=%.2f (%.4f%%)",
                     equities[e],stops[k],(ok?"OK      ":SizerReasonText(r.reason)),r.lots,r.lossPerLot,r.worstCaseLoss,r.worstCasePct);
        }
   Print("=== done (no orders sent) ===");
  }
