/*
Project: ICT-MT5
Module: ICT_SignalGenerator
Description: Turns closed M5/M15/H1 bars into a BUY, SELL or no-trade decision using the ICT
             "sweep -> market structure shift -> order block retest" model.
Author: Malibongwe Ndhlovu
Supervisor: Malibongwe Ndhlovu
Date: 2026-05-23
Changes:
  - v1.05 (P2): decision logic replaced by the pure SMC_Evaluate() engine (MQL5 + C++, so the EA,
    the unit tests and the real-data backtest run the same code).
      Old v1.02 defects removed: no sweep requirement; "daily bias" was simply price below the
      previous day's 50% (identical to the discount rule, counted twice); liquidity rule passed
      whenever any pool was within ~$0.50; stop = fixed 0.5x ATR(H1) unrelated to structure;
      confidence score not used as a real filter.

  MODEL (long; short is the exact mirror via ICT_Compat direction mirroring):
    1. H1 and M15 close-based structure both bullish (MS_Aligned), closed bars only.
    2. M5 SELL-SIDE SWEEP (mandatory): a closed bar wicks below an intact, confirmed M5 swing low
       (strength kPool, within poolLookback bars) and closes back above it (LIQ_SweepAt).
    3. M5 MARKET STRUCTURE SHIFT within mssWindow bars of the sweep: a close above the latest
       internal swing high (strength kMSS) that existed at the sweep. Displacement must leave a
       bullish FVG between the sweep and the MSS (if requireFVG).
    4. ORDER BLOCK = last down-close candle between sweep and MSS. Invalidated only by a close
       below its low (OB_IsInvalidated semantics).
    5. ENTRY on the FIRST retest of the OB (low <= OB high) within entryExpiry bars of the MSS,
       only if the retest close is in the DISCOUNT half of the dealing range
       (sweep low .. highest high of the leg), and inside an allowed kill zone (DST-aware NY time).
    6. SL = sweep low - slBufferATR x ATR14(M5). TP = entry + rr x (entry - SL).
       Stop must be within [minStopATR, maxStopATR] x ATR. Lots are NOT decided here: the EA
       sizes every order with ICT_PositionSizer (1% incl. costs).
Dependencies: ICT_Compat, ICT_KillZones, ICT_OrderBlocks, ICT_LiquidityPools, ICT_MarketStructure,
              ICT_FairValueGap (pure parts); ICT_RiskManager (MQL5 wrapper only).
*/
#ifndef ICT_SIGNAL_GENERATOR_MQH
#define ICT_SIGNAL_GENERATOR_MQH

#include "ICT_Compat.mqh"
#include "ICT_KillZones.mqh"
#include "ICT_OrderBlocks.mqh"
#include "ICT_LiquidityPools.mqh"
#include "ICT_MarketStructure.mqh"
#include "ICT_FairValueGap.mqh"

// =====================================================================
// PURE ENGINE (MQL5 + C++)
// =====================================================================
#define SMC_OK               0
#define SMC_NO_SETUP         1   // no sweep -> MSS -> OB retest completing on this bar
#define SMC_NOT_ALIGNED      2   // H1/M15 structure not in the trade direction
#define SMC_OUTSIDE_SESSION  3   // retest outside the allowed kill zones
#define SMC_PREMIUM          4   // retest close in the premium half of the dealing range
#define SMC_STOP_RANGE       5   // stop distance outside [minStopATR, maxStopATR] x ATR
#define SMC_NO_DATA          6   // not enough closed bars
#define SMC_CONFLICT         7   // long and short both triggered (never trade)

struct SSMCParams
  {
   int    kPool;          // M5 fractal strength for liquidity pools (ICT_Lookback)
   int    kMSS;           // M5 fractal strength for the internal swing broken by the MSS
   int    kM15;           // M15 structure fractal strength
   int    kH1;            // H1 structure fractal strength
   int    poolLookback;   // M5 bars searched for intact pools before a sweep
   int    mssWindow;      // max M5 bars from sweep to MSS
   int    entryExpiry;    // max M5 bars from MSS to the OB retest
   bool   requireFVG;     // displacement must leave an FVG
   bool   requireSession; // false = ignore kill zones (ICT_UseKillZoneOnly=false)
   bool   requireM15;     // true = M15 structure must also match (H1 is always required)
   bool   requireH1;      // P3 research: false = no HTF alignment at all (diagnostics only; EA always true)
   int    poolMode;       // P3: 0 = M5 fractal pools (P2), 1 = session pools (prev-day + Asian range)
   int    entryMode;      // P3: 0 = market after the first retest close (P2), 1 = limit at OB near edge placed at MSS
   double slBufferATR;    // SL beyond the sweep extreme, x ATR14(M5)
   double minStopATR;     // reject stops tighter than this x ATR
   double maxStopATR;     // reject stops wider than this x ATR
   double rr;             // take-profit multiple of the stop distance
   int    sessionMask;    // KZ_MASK_* bits
   int    tzMode;         // ENUM_SERVER_TZ
   int    fixedOffsetHours;
   long   m5Seconds;      // 300
   long   m15Seconds;     // 900
   long   h1Seconds;      // 3600
  };

struct SSMCSetup
  {
   int    dir;            // +1 buy, -1 sell, 0 none
   int    reason;         // SMC_* code
   int    rawDir;         // direction of a completed retest before filters (diagnostics)
   int    sweepBar;
   int    mssBar;
   int    obBar;
   int    entryBar;
   long   setupId;        // open time of the sweep bar (unique per setup)
   int    session;        // ENUM_SESSION at decision time
   double poolLevel;      // swept pool (real price)
   double sweepExtreme;   // sweep wick extreme (real price)
   double obHigh;
   double obLow;
   double legExtreme;     // highest high (long) / lowest low (short) of the leg
   double equilibrium;    // 50% of sweep extreme .. leg extreme (real price)
   double entryRef;       // close of the retest bar (real price)
   double stopLoss;       // real price
   double takeProfit;     // real price (from entryRef; the EA recomputes from the fill price)
   double atr;            // ATR14(M5) at the retest bar
  };

void SMC_DefaultParams(SSMCParams &p)
  {
   p.kPool=5; p.kMSS=2; p.kM15=3; p.kH1=3;
   p.poolLookback=288; p.mssWindow=12; p.entryExpiry=24;
   p.requireFVG=true; p.requireSession=true; p.requireM15=true; p.poolMode=0; p.entryMode=0; p.requireH1=true;
   p.slBufferATR=0.10; p.minStopATR=0.5; p.maxStopATR=4.0; p.rr=3.0;
   p.sessionMask=KZ_MASK_NY_OPEN|KZ_MASK_NY_CLOSE;
   p.tzMode=SERVER_TZ_NY_PLUS7; p.fixedOffsetHours=0;
   p.m5Seconds=300; p.m15Seconds=900; p.h1Seconds=3600;
  }

void SMC_ResetSetup(SSMCSetup &s)
  {
   s.dir=0; s.reason=SMC_NO_SETUP; s.rawDir=0;
   s.sweepBar=-1; s.mssBar=-1; s.obBar=-1; s.entryBar=-1; s.setupId=0; s.session=SESSION_NONE;
   s.poolLevel=0.0; s.sweepExtreme=0.0; s.obHigh=0.0; s.obLow=0.0; s.legExtreme=0.0;
   s.equilibrium=0.0; s.entryRef=0.0; s.stopLoss=0.0; s.takeProfit=0.0; s.atr=0.0;
  }

// Latest internal swing high (in dir-space) confirmed by bar `atBar`, located before `beforeBar`.
// Returns its dir-space level via `level`; false if none above `mustExceed`.
bool SMC_RefSwing(ICT_BARS(r),const int beforeBar,const int atBar,const int k,const int minBar,const int dir,const double mustExceed,double &level)
  {
   for(int p=beforeBar-1;p>=minBar && p>=k;p--)
     {
      if(!ICT_IsFractal(r,p,k,atBar,-dir)) continue;
      const double h=ICT_H(r,p,dir);
      if(h>mustExceed) { level=h; return true; }
     }
   return false;
  }

// Raw pattern in one direction: does a sweep -> MSS -> OB first-retest complete exactly at bar e?
// All prices inside are dir-space; outputs converted to real prices.
bool SMC_FindPattern(ICT_BARS(r),const int n,const SSMCParams &p,const int dir,SSMCSetup &out)
  {
   const int e=n-1;
   const int span=p.mssWindow+p.entryExpiry+2;
   const int start=e-span;
   if(start<p.poolLookback+p.kPool+2) return false;

   int state=0;               // 0 idle, 1 swept, 2 MSS (waiting for retest)
   int s=-1, m=-1, ob=-1;
   double sweepLow=0.0, pool=0.0, ref=0.0, legHigh=0.0;

   for(int i=start;i<=e;i++)
     {
      if(state==2)
        {
         const double obLow=ICT_L(r,ob,dir), obHigh=ICT_H(r,ob,dir);
         if(ICT_C(r,i,dir)<obLow) { state=0; }                    // close through far edge: invalid
         else if(ICT_L(r,i,dir)<=obHigh)
           {
            // first retest -> trigger (only reported if it is the decision bar)
            if(i==e)
              {
               out.rawDir=dir;
               out.sweepBar=s; out.mssBar=m; out.obBar=ob; out.entryBar=e;
               out.setupId=(long)r[s].time;
               out.poolLevel=(dir>0 ? pool : -pool);
               out.sweepExtreme=(dir>0 ? sweepLow : -sweepLow);
               out.obHigh=r[ob].high; out.obLow=r[ob].low;
               out.legExtreme=(dir>0 ? legHigh : -legHigh);
               const double eq=(sweepLow+legHigh)*0.5;
               out.equilibrium=(dir>0 ? eq : -eq);
               out.entryRef=r[e].close;
               return true;
              }
            state=0;                                               // consumed: one entry per setup
           }
         else if(i-m>p.entryExpiry) state=0;
         else legHigh=MathMax(legHigh,ICT_H(r,i,dir));
         if(state==2) continue;
        }

      if(state==1)
        {
         if(ICT_C(r,i,dir)<pool) state=0;                          // reclaimed pool lost by a close: failed
         else if(ICT_C(r,i,dir)>ref)
           {
            const bool fvgOk=(!p.requireFVG || FVG_InLeg(r,s+1,i,dir));
            const int obBar=OB_FindLastOpposingCandle(r,s,i-1,dir);
            if(fvgOk && obBar>=0)
              {
               state=2; m=i; ob=obBar;
               legHigh=sweepLow;
               for(int j=s;j<=i;j++) legHigh=MathMax(legHigh,ICT_H(r,j,dir));
               if(p.entryMode==1 && i==e)
                 {
                  // P3 H5: pending limit at the OB near edge, decided on the MSS close
                  out.rawDir=dir;
                  out.sweepBar=s; out.mssBar=m; out.obBar=ob; out.entryBar=e;
                  out.setupId=(long)r[s].time;
                  out.poolLevel=(dir>0 ? pool : -pool);
                  out.sweepExtreme=(dir>0 ? sweepLow : -sweepLow);
                  out.obHigh=r[ob].high; out.obLow=r[ob].low;
                  out.legExtreme=(dir>0 ? legHigh : -legHigh);
                  const double eq=(sweepLow+legHigh)*0.5;
                  out.equilibrium=(dir>0 ? eq : -eq);
                  const double nearEdge=ICT_H(r,ob,dir);
                  out.entryRef=(dir>0 ? nearEdge : -nearEdge);
                  return true;
                 }
               if(p.entryMode==1) { state=0; continue; }   // limit mode: setups only reported at MSS
               continue;
              }
            state=0;
           }
         else if(i-s>p.mssWindow) state=0;
        }

      // new (or deeper) sweep starts / restarts a setup
      double lvl=0.0;
      bool swept=false;
      if(state!=2)
         swept=(p.poolMode==1 ? LIQ_SessionSweepAt(r,i,MathMax(0,i-p.poolLookback),dir,p.tzMode,p.fixedOffsetHours,lvl)
                              : LIQ_SweepAt(r,i,p.kPool,p.poolLookback,dir,lvl));
      if(swept)
        {
         const double close=ICT_C(r,i,dir);
         double refLevel=0.0;
         if(SMC_RefSwing(r,i,i,p.kMSS,i-p.poolLookback,dir,close,refLevel))
           {
            state=1; s=i;
            sweepLow=ICT_L(r,i,dir);
            pool=(dir>0 ? lvl : -lvl);
            ref=refLevel;
           }
         else state=0;
        }
     }
   return false;
  }

// Full decision on the last CLOSED M5 bar m5[n5-1]. HTF arrays may include a forming bar; it is
// excluded via ICT_ClosedCount. serverDecisionTime = close time of m5[n5-1] on the server clock.
int SMC_Evaluate(ICT_BARS(m5),const int n5,ICT_BARS(m15),const int n15,ICT_BARS(h1),const int nH1,
                 const SSMCParams &p,SSMCSetup &out)
  {
   SMC_ResetSetup(out);
   if(n5<p.poolLookback+p.mssWindow+p.entryExpiry+p.kPool+20) { out.reason=SMC_NO_DATA; return 0; }
   const long decision=(long)m5[n5-1].time+p.m5Seconds;
   const int c15=ICT_ClosedCount(m15,n15,p.m15Seconds,decision);
   const int cH1=ICT_ClosedCount(h1,nH1,p.h1Seconds,decision);

   SSMCSetup bull, bear;
   SMC_ResetSetup(bull); SMC_ResetSetup(bear);
   const bool okB=SMC_FindPattern(m5,n5,p,+1,bull);
   const bool okS=SMC_FindPattern(m5,n5,p,-1,bear);
   if(okB && okS) { out.reason=SMC_CONFLICT; return 0; }
   if(!okB && !okS) { out.reason=SMC_NO_SETUP; return 0; }
   if(okB) out=bull; else out=bear;
   const int dir=out.rawDir;

   const long ny=ICT_ServerToNY(decision,p.tzMode,p.fixedOffsetHours);
   out.session=KZ_SessionAtNY(ny);

   out.atr=ICT_ATR(m5,n5-1,14);
   const double sweepD=(dir>0 ? out.sweepExtreme : -out.sweepExtreme);
   const double entryD=(dir>0 ? out.entryRef : -out.entryRef);
   const double eqD=(dir>0 ? out.equilibrium : -out.equilibrium);
   const double slD=sweepD-p.slBufferATR*out.atr;
   const double stop=entryD-slD;
   out.stopLoss=(dir>0 ? slD : -slD);
   const double tpD=entryD+p.rr*stop;
   out.takeProfit=(dir>0 ? tpD : -tpD);

   const bool aligned=(!p.requireH1 ? true :
                       (p.requireM15 ? MS_Aligned(h1,cH1,p.kH1,m15,c15,p.kM15,dir)
                                     : (cH1>=2*p.kH1+2 && MS_Trend(h1,cH1-1,p.kH1)==dir)));
   if(!aligned)                                                   { out.reason=SMC_NOT_ALIGNED; return 0; }
   if(p.requireSession && !KZ_SessionAllowed(out.session,p.sessionMask)) { out.reason=SMC_OUTSIDE_SESSION; return 0; }
   if(entryD>eqD)                                                 { out.reason=SMC_PREMIUM; return 0; }
   if(!(out.atr>0.0) || stop<p.minStopATR*out.atr || stop>p.maxStopATR*out.atr) { out.reason=SMC_STOP_RANGE; return 0; }

   out.dir=dir;
   out.reason=SMC_OK;
   return dir;
  }

#ifdef __MQL5__
#include <ICT_RiskManager.mqh>

string SMC_ReasonText(const int reason)
  {
   switch(reason)
     {
      case SMC_OK:              return "OK";
      case SMC_NO_SETUP:        return "no sweep->MSS->OB retest on this bar";
      case SMC_NOT_ALIGNED:     return "H1/M15 structure not aligned";
      case SMC_OUTSIDE_SESSION: return "outside allowed kill zone";
      case SMC_PREMIUM:         return "retest in premium (long) / discount (short)";
      case SMC_STOP_RANGE:      return "stop outside ATR range";
      case SMC_NO_DATA:         return "not enough closed bars";
      case SMC_CONFLICT:        return "long and short both triggered";
     }
   return "?";
  }

enum ENUM_SIGNAL
  {
   SIGNAL_NONE=0,
   SIGNAL_BUY=1,
   SIGNAL_SELL=2
  };

struct SSignal
  {
   ENUM_SIGNAL direction;
   int         confidence;      // 100 when every mandatory rule passed, else 0 (no partial credit)
   double      entryPrice;      // executable price at evaluation (ask / bid)
   double      stopLoss;        // ABSOLUTE structural stop (beyond the sweep)
   double      takeProfit;      // from entryPrice; the EA recomputes from the fill price
   double      rrRatio;
   double      equilibrium;     // dealing-range 50%; entry must stay on the discount/premium side
   double      atr;
   double      maxStopATR;
   long        setupId;
   bool        obConfirmed;
   bool        fvgConfirmed;
   bool        liqConfirmed;
   bool        kzConfirmed;
   bool        bosConfirmed;
   bool        pdBiasConfirmed;
   bool        riskConfirmed;
   string      reason;
  };

class CSignalGenerator
  {
private:
   CRiskManager *m_rm;
   string        m_symbol;
   ENUM_TIMEFRAMES m_execTf;
   SSMCParams    m_p;
   SSMCSetup     m_last;
   int           m_minConfidence;

public:
               CSignalGenerator()
     {
      m_rm=NULL;
      m_symbol="";
      m_execTf=PERIOD_M5;
      m_minConfidence=60;
      SMC_DefaultParams(m_p);
      SMC_ResetSetup(m_last);
     }

   void Init(const string symbol,CRiskManager *rm,const SSMCParams &params)
     {
      m_symbol=symbol;
      m_rm=rm;
      m_p=params;
     }

   void SetMinConfidence(const int conf) { m_minConfidence=MathMax(0,MathMin(100,conf)); }
   int  GetMinConfidence() const { return m_minConfidence; }
   SSMCSetup LastSetup() const { return m_last; }
   int  BarsNeeded() const { return m_p.poolLookback+m_p.mssWindow+m_p.entryExpiry+m_p.kPool+40; }

   // Evaluate on the last CLOSED M5 bar. Call once per new M5 bar.
   SSignal CheckSignals()
     {
      SSignal sig;
      sig.direction=SIGNAL_NONE; sig.confidence=0; sig.entryPrice=0.0; sig.stopLoss=0.0;
      sig.takeProfit=0.0; sig.rrRatio=m_p.rr; sig.equilibrium=0.0; sig.atr=0.0;
      sig.maxStopATR=m_p.maxStopATR; sig.setupId=0;
      sig.obConfirmed=false; sig.fvgConfirmed=false; sig.liqConfirmed=false; sig.kzConfirmed=false;
      sig.bosConfirmed=false; sig.pdBiasConfirmed=false; sig.riskConfirmed=false;
      sig.reason="";

      if(m_rm==NULL || !m_rm.CanOpenTrade()) { sig.reason="Risk manager blocked trading"; return sig; }
      sig.riskConfirmed=true;

      MqlRates m5[], m15[], h1[];
      const int n5=CopyRates(m_symbol,PERIOD_M5,1,BarsNeeded(),m5);     // closed bars only
      const int n15=CopyRates(m_symbol,PERIOD_M15,1,300,m15);
      const int nH1=CopyRates(m_symbol,PERIOD_H1,1,300,h1);
      if(n5<=0 || n15<=0 || nH1<=0) { sig.reason="history not ready"; return sig; }

      const int dir=SMC_Evaluate(m5,n5,m15,n15,h1,nH1,m_p,m_last);
      sig.reason=SMC_ReasonText(m_last.reason);
      if(m_last.rawDir!=0)
         sig.reason=sig.reason+StringFormat(" | %s setup sweep=%s pool=%.2f ob=[%.2f,%.2f] eq=%.2f sl=%.2f",
                    (m_last.rawDir>0?"BUY":"SELL"),TimeToString((datetime)m_last.setupId),m_last.poolLevel,
                    m_last.obLow,m_last.obHigh,m_last.equilibrium,m_last.stopLoss);
      if(dir==0) return sig;

      const double bid=SymbolInfoDouble(m_symbol,SYMBOL_BID);
      const double ask=SymbolInfoDouble(m_symbol,SYMBOL_ASK);
      sig.direction=(dir>0 ? SIGNAL_BUY : SIGNAL_SELL);
      sig.confidence=100;
      sig.entryPrice=(dir>0 ? ask : bid);
      sig.stopLoss=m_last.stopLoss;
      const double stop=MathAbs(sig.entryPrice-sig.stopLoss);
      sig.takeProfit=(dir>0 ? sig.entryPrice+m_p.rr*stop : sig.entryPrice-m_p.rr*stop);
      sig.equilibrium=m_last.equilibrium;
      sig.atr=m_last.atr;
      sig.setupId=m_last.setupId;
      sig.obConfirmed=true; sig.fvgConfirmed=m_p.requireFVG; sig.liqConfirmed=true;
      sig.kzConfirmed=m_p.requireSession; sig.bosConfirmed=true; sig.pdBiasConfirmed=true;
      return sig;
     }
  };
#endif // __MQL5__

#endif
