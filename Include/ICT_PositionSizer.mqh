/*
Project: ICT-MT5
Module: ICT_PositionSizer
Description: P1 pure-math position sizer. No terminal calls: every input is passed in, so the
             same source compiles in MQL5 (EA) and in C++ (unit tests, tests/cpp/).

Risk model (all money in ACCOUNT currency):
  stopDist        = |entry - SL|            entry is the EXECUTABLE price (ask for buy, bid for sell),
                                            so the bid/ask spread is already inside stopDist.
  priceLossPerLot = stopDist / tickSize * tickValueLoss
  slipCostPerLot  = 2 * slippage / tickSize * tickValueLoss     (entry fill + stop fill)
  commPerLot      = 2 * commissionPerLotPerSide                 (round trip)
  lossPerLot      = priceLossPerLot + slipCostPerLot + commPerLot
  riskTarget      = equity * riskPercent / 100
  lots            = floor(riskTarget / lossPerLot / volStep) * volStep, capped at volMax / volLimit
  REJECT (never round up) if lots < volMin.
  Invariant: lots * lossPerLot <= riskTarget.

Any invalid specification or request is rejected with a reason code.
*/
#ifndef ICT_POSITION_SIZER_MQH
#define ICT_POSITION_SIZER_MQH

enum ENUM_SIZER_REASON
  {
   SIZER_OK=0,
   SIZER_BAD_TICK_SIZE=1,
   SIZER_BAD_TICK_VALUE=2,
   SIZER_BAD_CONTRACT=3,
   SIZER_BAD_VOLUME_SPEC=4,
   SIZER_SPEC_INCONSISTENT=5,
   SIZER_BAD_EQUITY=6,
   SIZER_BAD_RISK_PERCENT=7,
   SIZER_BAD_PRICE=8,
   SIZER_SL_WRONG_SIDE=9,
   SIZER_TP_WRONG_SIDE=10,
   SIZER_SL_TOO_CLOSE=11,
   SIZER_TP_TOO_CLOSE=12,
   SIZER_SPREAD_EXCEEDS_STOP=13,
   SIZER_BAD_COSTS=14,
   SIZER_DAILY_BUDGET=15,
   SIZER_BELOW_MIN_LOT=16,
   SIZER_VOLUME_LIMIT=17
  };

struct SSizerSpec
  {
   double tickSize;          // SYMBOL_TRADE_TICK_SIZE
   double tickValueLoss;     // SYMBOL_TRADE_TICK_VALUE_LOSS (account ccy per tick per 1 lot)
   double contractSize;      // SYMBOL_TRADE_CONTRACT_SIZE
   double point;             // SYMBOL_POINT
   double volMin;            // SYMBOL_VOLUME_MIN
   double volMax;            // SYMBOL_VOLUME_MAX
   double volStep;           // SYMBOL_VOLUME_STEP
   double volLimit;          // SYMBOL_VOLUME_LIMIT (0 = none)
   double stopsLevelPoints;  // SYMBOL_TRADE_STOPS_LEVEL
   bool   sameCurrency;      // account currency == symbol profit currency (enables cross-check)
  };

struct SSizerRequest
  {
   bool   isBuy;
   double entryPrice;               // executable price: ask (buy) / bid (sell)
   double slPrice;
   double tpPrice;
   double equity;                   // ACCOUNT_EQUITY
   double riskPercent;              // e.g. 1.0
   double maxRiskPercent;           // hard ceiling, 1.0
   double commissionPerLotPerSide;  // account ccy
   double slippagePrice;            // estimated adverse slippage per fill, price units
   double spreadPrice;              // ask - bid at decision time
   double dailyBudget;              // money left before the daily loss cap
   double existingVolume;           // open volume on the symbol (for volLimit)
  };

struct SSizerResult
  {
   bool   ok;
   int    reason;
   double lots;
   double slPrice;          // normalised to tick size
   double tpPrice;          // normalised to tick size
   double stopDist;
   double riskTarget;
   double priceLossPerLot;
   double slipCostPerLot;
   double commPerLot;
   double spreadCostPerLot; // informational: already contained in priceLossPerLot
   double lossPerLot;
   double worstCaseLoss;    // lots * lossPerLot
   double worstCasePct;     // worstCaseLoss / equity * 100
  };

double SizerNormalizeToTick(const double price,const double tickSize)
  {
   if(tickSize<=0.0) return price;
   return MathRound(price/tickSize)*tickSize;
  }

int SizerStepDecimals(const double step)
  {
   int d=0;
   double s=step;
   while(d<8 && MathAbs(s-MathRound(s))>1e-9)
     {
      s*=10.0;
      d++;
     }
   return d;
  }

double SizerRoundTo(const double value,const int decimals)
  {
   const double f=MathPow(10.0,decimals);
   return MathRound(value*f)/f;
  }

void SizerResetResult(SSizerResult &r)
  {
   r.ok=false;
   r.reason=SIZER_OK;
   r.lots=0.0;
   r.slPrice=0.0;
   r.tpPrice=0.0;
   r.stopDist=0.0;
   r.riskTarget=0.0;
   r.priceLossPerLot=0.0;
   r.slipCostPerLot=0.0;
   r.commPerLot=0.0;
   r.spreadCostPerLot=0.0;
   r.lossPerLot=0.0;
   r.worstCaseLoss=0.0;
   r.worstCasePct=0.0;
  }

bool SizerReject(SSizerResult &r,const int reason)
  {
   r.ok=false;
   r.reason=reason;
   r.lots=0.0;
   return false;
  }

bool SizerCalculate(const SSizerSpec &s,const SSizerRequest &q,SSizerResult &r)
  {
   SizerResetResult(r);

   // ---- specification validation ----
   if(!(s.tickSize>0.0)) return SizerReject(r,SIZER_BAD_TICK_SIZE);
   if(!(s.tickValueLoss>0.0)) return SizerReject(r,SIZER_BAD_TICK_VALUE);
   if(!(s.contractSize>0.0)) return SizerReject(r,SIZER_BAD_CONTRACT);
   if(!(s.volStep>0.0) || !(s.volMin>0.0) || !(s.volMax>=s.volMin) || s.volLimit<0.0)
      return SizerReject(r,SIZER_BAD_VOLUME_SPEC);
   if(s.sameCurrency)
     {
      // For a USD account on XAUUSD: tickValue must equal contractSize * tickSize (100 * 0.01 = 1.00).
      const double expected=s.contractSize*s.tickSize;
      if(MathAbs(s.tickValueLoss/expected-1.0)>0.02)
         return SizerReject(r,SIZER_SPEC_INCONSISTENT);
     }

   // ---- request validation ----
   if(!(q.equity>0.0)) return SizerReject(r,SIZER_BAD_EQUITY);
   if(!(q.riskPercent>0.0) || !(q.maxRiskPercent>0.0) || q.riskPercent>q.maxRiskPercent)
      return SizerReject(r,SIZER_BAD_RISK_PERCENT);
   if(q.commissionPerLotPerSide<0.0 || q.slippagePrice<0.0 || q.spreadPrice<0.0)
      return SizerReject(r,SIZER_BAD_COSTS);
   if(!(q.entryPrice>0.0) || !(q.slPrice>0.0) || !(q.tpPrice>0.0))
      return SizerReject(r,SIZER_BAD_PRICE);

   r.slPrice=SizerNormalizeToTick(q.slPrice,s.tickSize);
   r.tpPrice=SizerNormalizeToTick(q.tpPrice,s.tickSize);

   if(q.isBuy)
     {
      if(r.slPrice>=q.entryPrice) return SizerReject(r,SIZER_SL_WRONG_SIDE);
      if(r.tpPrice<=q.entryPrice) return SizerReject(r,SIZER_TP_WRONG_SIDE);
     }
   else
     {
      if(r.slPrice<=q.entryPrice) return SizerReject(r,SIZER_SL_WRONG_SIDE);
      if(r.tpPrice>=q.entryPrice) return SizerReject(r,SIZER_TP_WRONG_SIDE);
     }

   r.stopDist=MathAbs(q.entryPrice-r.slPrice);
   const double tpDist=MathAbs(r.tpPrice-q.entryPrice);
   const double minDist=s.stopsLevelPoints*s.point;
   if(r.stopDist<minDist || r.stopDist<s.tickSize) return SizerReject(r,SIZER_SL_TOO_CLOSE);
   if(tpDist<minDist || tpDist<s.tickSize) return SizerReject(r,SIZER_TP_TOO_CLOSE);
   if(q.spreadPrice>=r.stopDist) return SizerReject(r,SIZER_SPREAD_EXCEEDS_STOP);

   // ---- money per 1.0 lot if the stop is hit ----
   const double valuePerPrice=s.tickValueLoss/s.tickSize;     // account ccy per 1.0 price move per lot
   r.priceLossPerLot=r.stopDist*valuePerPrice;
   r.slipCostPerLot=2.0*q.slippagePrice*valuePerPrice;
   r.commPerLot=2.0*q.commissionPerLotPerSide;
   r.spreadCostPerLot=q.spreadPrice*valuePerPrice;
   r.lossPerLot=r.priceLossPerLot+r.slipCostPerLot+r.commPerLot;

   r.riskTarget=q.equity*q.riskPercent/100.0;
   if(q.dailyBudget<r.riskTarget)
      return SizerReject(r,SIZER_DAILY_BUDGET);

   // ---- volume: always round DOWN to the step ----
   double steps=MathFloor(r.riskTarget/r.lossPerLot/s.volStep+1e-9);
   const double maxSteps=MathFloor(s.volMax/s.volStep+1e-9);
   if(steps>maxSteps) steps=maxSteps;
   if(s.volLimit>0.0)
     {
      const double room=s.volLimit-q.existingVolume;
      if(room<s.volMin) return SizerReject(r,SIZER_VOLUME_LIMIT);
      const double roomSteps=MathFloor(room/s.volStep+1e-9);
      if(steps>roomSteps) steps=roomSteps;
     }

   const int dec=SizerStepDecimals(s.volStep);
   double lots=SizerRoundTo(steps*s.volStep,dec);
   // Guard against floating-point rounding pushing risk above target.
   while(steps>0.0 && lots*r.lossPerLot>r.riskTarget)
     {
      steps-=1.0;
      lots=SizerRoundTo(steps*s.volStep,dec);
     }

   if(lots<s.volMin-1e-12)
      return SizerReject(r,SIZER_BELOW_MIN_LOT);   // never clamp UP to the minimum lot

   r.lots=lots;
   r.worstCaseLoss=lots*r.lossPerLot;
   r.worstCasePct=r.worstCaseLoss/q.equity*100.0;
   r.ok=true;
   r.reason=SIZER_OK;
   return true;
  }

#ifdef __MQL5__
string SizerReasonText(const int reason)
  {
   switch(reason)
     {
      case SIZER_OK:                  return "OK";
      case SIZER_BAD_TICK_SIZE:       return "invalid tick size";
      case SIZER_BAD_TICK_VALUE:      return "invalid tick value";
      case SIZER_BAD_CONTRACT:        return "invalid contract size";
      case SIZER_BAD_VOLUME_SPEC:     return "invalid volume min/max/step";
      case SIZER_SPEC_INCONSISTENT:   return "tick value inconsistent with contract*tickSize";
      case SIZER_BAD_EQUITY:          return "invalid equity";
      case SIZER_BAD_RISK_PERCENT:    return "risk percent outside (0, max]";
      case SIZER_BAD_PRICE:           return "invalid entry/SL/TP price";
      case SIZER_SL_WRONG_SIDE:       return "SL on wrong side of entry";
      case SIZER_TP_WRONG_SIDE:       return "TP on wrong side of entry";
      case SIZER_SL_TOO_CLOSE:        return "SL inside broker stops level";
      case SIZER_TP_TOO_CLOSE:        return "TP inside broker stops level";
      case SIZER_SPREAD_EXCEEDS_STOP: return "spread >= stop distance";
      case SIZER_BAD_COSTS:           return "negative cost input";
      case SIZER_DAILY_BUDGET:        return "trade risk exceeds remaining daily loss budget";
      case SIZER_BELOW_MIN_LOT:       return "1% risk is below minimum lot (would exceed risk)";
      case SIZER_VOLUME_LIMIT:        return "symbol volume limit reached";
     }
   return "unknown";
  }
#endif

#endif
