/*
Project: ICT-MT5
Module: ICT_MarketStructure
Description: Detects swing highs and lows, Break of Structure, Change of Character, and higher-timeframe bias alignment for the ICT EA. This module is the structural foundation for all downstream ICT logic.
Author: Malibongwe Ndhlovu
Supervisor: Malibongwe Ndhlovu
Date: 2026-05-18
Changes:
  - v1.05 (P2): structure rebuilt on closed-bar, close-based rules.
      * Old: breaks fired on wicks; "aligned with HTF" was labelled BOS and everything else CHoCH;
        state reset to NEUTRAL on every bar without a break; the structure level only ratcheted
        via max(level, close) instead of following new swings; the "HTF bias" was two consecutive
        higher H1 bars; M15 was never used.
      * New MS_Trend(): fractal swings confirmed k bars later; a CLOSE beyond the last unbroken
        swing high/low is a break. Break with the prior trend = BOS, against it = CHoCH. The trend
        persists until the opposite break.
      * MS_Aligned(): H1 trend and M15 trend must both equal the trade direction (M5 executes).
      * Pure functions compile in MQL5 and C++ (tests/cpp/test_smc.cpp).
Dependencies: ICT_Compat.mqh and native MQL5 price series functions.
*/
#ifndef ICT_MARKET_STRUCTURE_MQH
#define ICT_MARKET_STRUCTURE_MQH

#include "ICT_Compat.mqh"

// =====================================================================
// PURE STRUCTURE RULES (MQL5 + C++). Bars oldest-first, CLOSED bars only.
// =====================================================================
#define MS_EVENT_NONE  0
#define MS_EVENT_BOS   1
#define MS_EVENT_CHOCH 2

// Close-based market structure over bars [0..last]. Returns +1 bullish, -1 bearish, 0 undefined.
// lastBreakBar / lastEvent describe the most recent break (-1 / MS_EVENT_NONE if none).
// swingHigh / swingLow return the latest confirmed swing levels (0 if none).
int MS_TrendEx(ICT_BARS(r),const int last,const int k,int &lastBreakBar,int &lastEvent,double &swingHigh,double &swingLow)
  {
   int trend=0;
   double sh=0.0, sl=0.0;
   bool shLive=false, slLive=false;
   bool haveSh=false, haveSl=false;
   lastBreakBar=-1;
   lastEvent=MS_EVENT_NONE;
   for(int i=0;i<=last;i++)
     {
      const int p=i-k;
      if(p>=k)
        {
         if(ICT_IsFractal(r,p,k,i,-1)) { sh=r[p].high; shLive=true; haveSh=true; }
         if(ICT_IsFractal(r,p,k,i,+1)) { sl=r[p].low;  slLive=true; haveSl=true; }
        }
      const double c=r[i].close;
      if(shLive && c>sh)
        {
         lastEvent=(trend==1 ? MS_EVENT_BOS : MS_EVENT_CHOCH);
         trend=1; shLive=false; lastBreakBar=i;
        }
      else if(slLive && c<sl)
        {
         lastEvent=(trend==-1 ? MS_EVENT_BOS : MS_EVENT_CHOCH);
         trend=-1; slLive=false; lastBreakBar=i;
        }
     }
   swingHigh=(haveSh ? sh : 0.0);
   swingLow=(haveSl ? sl : 0.0);
   return trend;
  }

int MS_Trend(ICT_BARS(r),const int last,const int k)
  {
   int b=-1, e=0; double h=0.0, l=0.0;
   return MS_TrendEx(r,last,k,b,e,h,l);
  }

// Multi-timeframe alignment: H1 (bias) and M15 (intermediate) must both trend in `dir`.
// Arrays must contain only bars CLOSED at decision time (see ICT_ClosedCount).
bool MS_Aligned(ICT_BARS(h1),const int nH1,const int kH1,ICT_BARS(m15),const int nM15,const int kM15,const int dir)
  {
   if(nH1<2*kH1+2 || nM15<2*kM15+2) return false;
   return MS_Trend(h1,nH1-1,kH1)==dir && MS_Trend(m15,nM15-1,kM15)==dir;
  }


enum ENUM_STRUCTURE_STATE
  {
   STRUCTURE_NEUTRAL=0,
   STRUCTURE_BULLISH=1,
   STRUCTURE_BEARISH=2
  };

enum ENUM_STRUCTURE_EVENT
  {
   EVENT_NONE=0,
   EVENT_BULLISH_BOS=1,
   EVENT_BEARISH_BOS=2,
   EVENT_BULLISH_CHOCH=3,
   EVENT_BEARISH_CHOCH=4,
   EVENT_LIQUIDITY_POOL=5
  };

#ifdef __MQL5__
class CMarketStructure
  {
private:
   string               m_symbol;
   ENUM_TIMEFRAMES      m_timeframe;
   ENUM_TIMEFRAMES      m_alignmentTf;
   int                  m_lookback;
   int                  m_scanDepth;
   ENUM_STRUCTURE_STATE m_state;
   ENUM_STRUCTURE_EVENT m_lastEvent;
   double               m_swingHigh;
   double               m_swingLow;
   datetime             m_swingHighTime;
   datetime             m_swingLowTime;
   bool                 m_boSStrong;
   datetime             m_lastBarTime;

   int TrendOn(const ENUM_TIMEFRAMES tf,const int k,const int depth) const
     {
      MqlRates rates[];
      const int n=CopyRates(m_symbol,tf,1,depth,rates);   // closed bars only
      if(n<2*k+2) return 0;
      return MS_Trend(rates,n-1,k);
     }

public:
                     CMarketStructure()
        {
         m_symbol="";
         m_timeframe=PERIOD_CURRENT;
         m_alignmentTf=PERIOD_H1;
         m_lookback=5;
         m_scanDepth=300;
         m_state=STRUCTURE_NEUTRAL;
         m_lastEvent=EVENT_NONE;
         m_swingHigh=0.0;
         m_swingLow=0.0;
         m_swingHighTime=0;
         m_swingLowTime=0;
         m_boSStrong=false;
         m_lastBarTime=0;
        }

   void Init(const ENUM_TIMEFRAMES timeframe,const string symbol,const int lookback=5,const ENUM_TIMEFRAMES alignmentTf=PERIOD_H1)
     {
      m_timeframe=timeframe;
      m_symbol=symbol;
      m_lookback=MathMax(2,lookback);
      m_alignmentTf=alignmentTf;
      m_scanDepth=MathMax(300,m_lookback*40);
     }

   void Refresh()
     {
      const datetime barTime=iTime(m_symbol,m_timeframe,0);
      if(barTime==0 || barTime==m_lastBarTime) return;
      m_lastBarTime=barTime;
      MqlRates rates[];
      const int n=CopyRates(m_symbol,m_timeframe,1,m_scanDepth,rates);
      if(n<2*m_lookback+2) return;
      int breakBar=-1, ev=MS_EVENT_NONE; double sh=0.0, sl=0.0;
      const int trend=MS_TrendEx(rates,n-1,m_lookback,breakBar,ev,sh,sl);
      m_state=(trend>0 ? STRUCTURE_BULLISH : (trend<0 ? STRUCTURE_BEARISH : STRUCTURE_NEUTRAL));
      m_lastEvent=EVENT_NONE;
      if(ev==MS_EVENT_BOS)   m_lastEvent=(trend>0 ? EVENT_BULLISH_BOS : EVENT_BEARISH_BOS);
      if(ev==MS_EVENT_CHOCH) m_lastEvent=(trend>0 ? EVENT_BULLISH_CHOCH : EVENT_BEARISH_CHOCH);
      m_swingHigh=sh;
      m_swingLow=sl;
      m_boSStrong=(breakBar>=0 && breakBar>=n-3);
     }

   ENUM_STRUCTURE_STATE GetState() const { return m_state; }
   ENUM_STRUCTURE_EVENT GetLastEvent() const { return m_lastEvent; }
   double GetSwingHigh() const { return m_swingHigh; }
   double GetSwingLow() const { return m_swingLow; }
   double GetLastStructureHigh() const { return m_swingHigh; }
   double GetLastStructureLow() const { return m_swingLow; }
   datetime GetSwingHighTime() const { return m_swingHighTime; }
   datetime GetSwingLowTime() const { return m_swingLowTime; }
   bool IsBoSStrong() const { return m_boSStrong; }

   // P2: higher-timeframe bias = close-based structure on that timeframe (k=3), closed bars only.
   bool IsBullishOnHigher(const ENUM_TIMEFRAMES higherTf) const { return TrendOn(higherTf,3,300)>0; }
   bool IsBearishOnHigher(const ENUM_TIMEFRAMES higherTf) const { return TrendOn(higherTf,3,300)<0; }

   string StateToString() const
     {
      if(m_state==STRUCTURE_BULLISH) return "BULLISH";
      if(m_state==STRUCTURE_BEARISH) return "BEARISH";
      return "NEUTRAL";
     }

   string EventToString() const
     {
      if(m_lastEvent==EVENT_BULLISH_BOS) return "BULLISH BoS";
      if(m_lastEvent==EVENT_BEARISH_BOS) return "BEARISH BoS";
      if(m_lastEvent==EVENT_BULLISH_CHOCH) return "BULLISH ChoCh";
      if(m_lastEvent==EVENT_BEARISH_CHOCH) return "BEARISH ChoCh";
      if(m_lastEvent==EVENT_LIQUIDITY_POOL) return "LIQUIDITY";
      return "NONE";
     }

   void PrintStatus() const
     {
      Print("[ICT_MS] Symbol=",m_symbol," TF=",EnumToString(m_timeframe)," State=",StateToString()," Event=",EventToString()," SwingH=",DoubleToString(m_swingHigh,_Digits)," SwingL=",DoubleToString(m_swingLow,_Digits));
     }
  };
#endif // __MQL5__

#endif
