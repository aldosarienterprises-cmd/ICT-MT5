/*
Project: ICT-MT5
Module: ICT_OrderBlocks
Description: Detects bullish and bearish order blocks from displacement and structure events, then tracks each zone through pending, active, weakening, and broken states for confluence in the ICT EA.
Author: Malibongwe Ndhlovu
Supervisor: Malibongwe Ndhlovu
Date: 2026-05-18
Changes:
  - v1.05 (P2): invalidation fixed.
      * Old: a bullish OB became BROKEN when price traded ABOVE its high (the intended direction),
        so every OB was destroyed by its own displacement and could never be retested; bearish
        mirrored. Invalidation used the live mid price, so a wick could kill a zone.
      * New (OB_IsInvalidated): an OB is invalid only when a CLOSED bar CLOSES beyond its far
        edge (bull: close < low, bear: close > high). Moving away never invalidates.
      * Creation no longer fires on "last structure event" alone; it needs a real displacement
        (a later closed bar closes beyond the OB candle's far side) and uses closed bars only.
      * Pure functions compile in MQL5 and C++ (tests/cpp/test_smc.cpp).
Dependencies: ICT_Compat.mqh, ICT_MarketStructure.mqh and native MQL5 price series functions.
*/
#ifndef ICT_ORDER_BLOCKS_MQH
#define ICT_ORDER_BLOCKS_MQH

#include "ICT_Compat.mqh"

// =====================================================================
// PURE ORDER-BLOCK RULES (MQL5 + C++). Bars oldest-first; all indices are CLOSED bars.
// `dir` = +1 bullish OB, -1 bearish OB (bars read mirrored, see ICT_Compat.mqh).
// =====================================================================

// Bullish OB = last DOWN-close candle in [fromBar, toBar] before the up-displacement
// (mirrored: bearish OB = last UP-close candle). Returns the bar index or -1.
int OB_FindLastOpposingCandle(ICT_BARS(r),const int fromBar,const int toBar,const int dir)
  {
   for(int i=toBar;i>=fromBar && i>=0;i--)
      if(ICT_C(r,i,dir)<ICT_O(r,i,dir))
         return i;
   return -1;
  }

// Zone edges in mirrored space: zoneHi = near edge (where price returns first), zoneLo = far edge.
double OB_NearEdge(ICT_BARS(r),const int obBar,const int dir) { return ICT_H(r,obBar,dir); }
double OB_FarEdge(ICT_BARS(r),const int obBar,const int dir)  { return ICT_L(r,obBar,dir); }

// P2 FIX: invalid once any closed bar in (obBar, lastBar] CLOSES beyond the far edge.
// Bull: close < OB low. Bear: close > OB high. Trading through with a wick, or moving
// away in the trade direction, does NOT invalidate.
bool OB_IsInvalidated(ICT_BARS(r),const int obBar,const int lastBar,const int dir)
  {
   const double far=OB_FarEdge(r,obBar,dir);
   for(int i=obBar+1;i<=lastBar;i++)
      if(ICT_C(r,i,dir)<far)
         return true;
   return false;
  }

// First bar in [fromBar, lastBar] that trades back into the zone (bull: low <= OB high). -1 if none.
int OB_FirstTouch(ICT_BARS(r),const int obBar,const int fromBar,const int lastBar,const int dir)
  {
   const double nearEdge=OB_NearEdge(r,obBar,dir);
   for(int i=fromBar;i<=lastBar;i++)
      if(ICT_L(r,i,dir)<=nearEdge)
         return i;
   return -1;
  }

// Displacement confirmation: some closed bar in (obBar, obBar+window] closes beyond the
// OB candle's near side (bull: close > OB high). Returns that bar or -1.
int OB_DisplacementBar(ICT_BARS(r),const int obBar,const int lastBar,const int window,const int dir)
  {
   const double nearEdge=OB_NearEdge(r,obBar,dir);
   for(int i=obBar+1;i<=lastBar && i<=obBar+window;i++)
      if(ICT_C(r,i,dir)>nearEdge)
         return i;
   return -1;
  }

#ifdef __MQL5__
#include <ICT_MarketStructure.mqh>

enum ENUM_OB_TYPE
  {
   OB_BULL=0,
   OB_BEAR=1
  };

enum ENUM_OB_STATE
  {
   OB_PENDING=0,
   OB_ACTIVE=1,
   OB_WEAKENING=2,
   OB_BROKEN=3
  };

struct SOrderBlock
  {
   double          upper;
   double          lower;
   int             triggerBar;
   ENUM_OB_TYPE    type;
   ENUM_OB_STATE   state;
   double          volume;
   datetime        time;
   double          efficiency;
   bool            mitigated;
   int             mitigationTouches;
  };

class COrderBlocks
  {
private:
   string            m_symbol;
   ENUM_TIMEFRAMES   m_timeframe;
   int               m_maxOBs;
   int               m_lookback;
   SOrderBlock      m_obBulls[];
   SOrderBlock      m_obBears[];
   CMarketStructure *m_struct;
   datetime         m_lastBarTime;

   bool IsBullishBar(const int index) const
     {
      return iClose(m_symbol,m_timeframe,index)>iOpen(m_symbol,m_timeframe,index);
     }

   bool IsBearishBar(const int index) const
     {
      return iClose(m_symbol,m_timeframe,index)<iOpen(m_symbol,m_timeframe,index);
     }

   double BarRange(const int index) const
     {
      return iHigh(m_symbol,m_timeframe,index)-iLow(m_symbol,m_timeframe,index);
     }

   double BarVolume(const int index) const
     {
      return (double)iVolume(m_symbol,m_timeframe,index);
     }

   double Efficiency(const int index) const
     {
      const double range=BarRange(index);
      if(range<=0.0) return 0.0;
      const double body=MathAbs(iClose(m_symbol,m_timeframe,index)-iOpen(m_symbol,m_timeframe,index));
      return MathMax(0.0,MathMin(1.0,body/range));
     }

   bool AlreadyTrackedBullish(const double upper,const double lower) const
     {
      for(int i=0;i<ArraySize(m_obBulls);i++)
        {
         if(MathAbs(m_obBulls[i].upper-upper)<=_Point*10.0 && MathAbs(m_obBulls[i].lower-lower)<=_Point*10.0)
            return true;
        }
      return false;
     }

   bool AlreadyTrackedBearish(const double upper,const double lower) const
     {
      for(int i=0;i<ArraySize(m_obBears);i++)
        {
         if(MathAbs(m_obBears[i].upper-upper)<=_Point*10.0 && MathAbs(m_obBears[i].lower-lower)<=_Point*10.0)
            return true;
        }
      return false;
     }

   void TrimBullish()
     {
      while(ArraySize(m_obBulls)>m_maxOBs)
        {
         for(int i=0;i<ArraySize(m_obBulls)-1;i++)
            m_obBulls[i]=m_obBulls[i+1];
         ArrayResize(m_obBulls,ArraySize(m_obBulls)-1);
        }
     }

   void TrimBearish()
     {
      while(ArraySize(m_obBears)>m_maxOBs)
        {
         for(int i=0;i<ArraySize(m_obBears)-1;i++)
            m_obBears[i]=m_obBears[i+1];
         ArrayResize(m_obBears,ArraySize(m_obBears)-1);
        }
     }

   bool CreateOB(const int obShift,const int dispShift,const bool bullish)
     {
      SOrderBlock ob;
      ob.upper=iHigh(m_symbol,m_timeframe,obShift);
      ob.lower=iLow(m_symbol,m_timeframe,obShift);
      ob.triggerBar=obShift;
      ob.type=bullish ? OB_BULL : OB_BEAR;
      ob.state=OB_PENDING;
      ob.volume=BarVolume(dispShift);
      ob.time=iTime(m_symbol,m_timeframe,obShift);
      ob.efficiency=Efficiency(obShift);
      ob.mitigated=false;
      ob.mitigationTouches=0;

      if(bullish)
        {
         if(AlreadyTrackedBullish(ob.upper,ob.lower)) return false;
         const int size=ArraySize(m_obBulls);
         ArrayResize(m_obBulls,size+1);
         m_obBulls[size]=ob;
         TrimBullish();
        }
      else
        {
         if(AlreadyTrackedBearish(ob.upper,ob.lower)) return false;
         const int size=ArraySize(m_obBears);
         ArrayResize(m_obBears,size+1);
         m_obBears[size]=ob;
         TrimBearish();
        }
      return true;
     }

   // P2: states are recomputed from CLOSED bars with the pure rules above.
   void UpdateZone(SOrderBlock &ob,const MqlRates &rates[],const int n,const int dir)
     {
      int obBar=-1;
      for(int i=n-1;i>=0;i--) if(rates[i].time==ob.time) { obBar=i; break; }
      if(obBar<0) { ob.state=OB_BROKEN; return; }               // scrolled out of the window
      if(OB_IsInvalidated(rates,obBar,n-1,dir)) { ob.state=OB_BROKEN; return; }
      const int disp=OB_DisplacementBar(rates,obBar,n-1,n,dir);
      const int touch=(disp<0 ? -1 : OB_FirstTouch(rates,obBar,disp+1,n-1,dir));
      int touches=0;
      if(touch>=0)
         for(int i=touch;i<n;i++) if(ICT_L(rates,i,dir)<=OB_NearEdge(rates,obBar,dir)) touches++;
      ob.mitigationTouches=touches;
      ob.mitigated=(touches>0);
      ob.state=(touches>0 ? OB_ACTIVE : OB_PENDING);
     }

   void UpdateStates()
     {
      MqlRates rates[];
      const int n=CopyRates(m_symbol,m_timeframe,1,m_lookback*4+10,rates);
      if(n<5) return;
      for(int i=0;i<ArraySize(m_obBulls);i++) if(m_obBulls[i].state!=OB_BROKEN) UpdateZone(m_obBulls[i],rates,n,+1);
      for(int i=0;i<ArraySize(m_obBears);i++) if(m_obBears[i].state!=OB_BROKEN) UpdateZone(m_obBears[i],rates,n,-1);
     }

public:
               COrderBlocks()
        {
         m_symbol="";
         m_timeframe=PERIOD_CURRENT;
         m_maxOBs=10;
         m_lookback=20;
         m_struct=NULL;
         m_lastBarTime=0;
        }

   void Init(const string symbol,const ENUM_TIMEFRAMES timeframe,CMarketStructure *structRef)
     {
      m_symbol=symbol;
      m_timeframe=timeframe;
      m_struct=structRef;
      ArrayResize(m_obBulls,0);
      ArrayResize(m_obBears,0);
     }

   void Refresh(const int lookback=20)
     {
      m_lookback=MathMax(lookback,5);
      const datetime barTime=iTime(m_symbol,m_timeframe,0);
      if(barTime==0 || barTime==m_lastBarTime)
         return;                                    // P2: closed-bar logic, once per new bar
      m_lastBarTime=barTime;
      MqlRates rates[];
      const int n=CopyRates(m_symbol,m_timeframe,1,m_lookback+4,rates);   // closed bars only
      if(n<5) return;
      for(int dir=-1;dir<=1;dir+=2)
        {
         // OB candidate = opposing candle that is followed (within 3 bars) by a displacement close.
         for(int i=n-2;i>=MathMax(0,n-1-m_lookback);i--)
           {
            if(!(ICT_C(rates,i,dir)<ICT_O(rates,i,dir))) continue;
            const int disp=OB_DisplacementBar(rates,i,n-1,3,dir);
            if(disp<0) continue;
            if(OB_FindLastOpposingCandle(rates,i,disp-1,dir)!=i) continue;   // last opposing candle only
            if(OB_IsInvalidated(rates,i,n-1,dir)) continue;
            CreateOB(n-1-i+1,n-1-disp+1,dir>0);
           }
        }
      UpdateStates();
     }

   bool GetNearestBullishOB(const double price,SOrderBlock &ob) const
     {
      double bestDist=DBL_MAX;
      bool found=false;
      for(int i=0;i<ArraySize(m_obBulls);i++)
        {
         if(m_obBulls[i].state==OB_BROKEN) continue;
         if(price<m_obBulls[i].lower) continue;
         const double dist=MathAbs(price-m_obBulls[i].lower);
         if(dist<bestDist)
           {
            bestDist=dist;
            ob=m_obBulls[i];
            found=true;
           }
        }
      return found;
     }

   bool GetNearestBearishOB(const double price,SOrderBlock &ob) const
     {
      double bestDist=DBL_MAX;
      bool found=false;
      for(int i=0;i<ArraySize(m_obBears);i++)
        {
         if(m_obBears[i].state==OB_BROKEN) continue;
         if(price>m_obBears[i].upper) continue;
         const double dist=MathAbs(m_obBears[i].upper-price);
         if(dist<bestDist)
           {
            bestDist=dist;
            ob=m_obBears[i];
            found=true;
           }
        }
      return found;
     }

   bool IsPriceInBullishOBZone(const double price) const
     {
      for(int i=0;i<ArraySize(m_obBulls);i++)
         if(m_obBulls[i].state!=OB_BROKEN && price>=m_obBulls[i].lower && price<=m_obBulls[i].upper)
            return true;
      return false;
     }

   bool IsPriceInBearishOBZone(const double price) const
     {
      for(int i=0;i<ArraySize(m_obBears);i++)
         if(m_obBears[i].state!=OB_BROKEN && price>=m_obBears[i].lower && price<=m_obBears[i].upper)
            return true;
      return false;
     }

   int CountActiveBullishOBs() const
     {
      int count=0;
      for(int i=0;i<ArraySize(m_obBulls);i++)
         if(m_obBulls[i].state==OB_ACTIVE) count++;
      return count;
     }

   int CountActiveBearishOBs() const
     {
      int count=0;
      for(int i=0;i<ArraySize(m_obBears);i++)
         if(m_obBears[i].state==OB_ACTIVE) count++;
      return count;
     }

   int CountMitigatedBullishOBs() const
     {
      int count=0;
      for(int i=0;i<ArraySize(m_obBulls);i++)
         if(m_obBulls[i].mitigated) count++;
      return count;
     }

   int CountMitigatedBearishOBs() const
     {
      int count=0;
      for(int i=0;i<ArraySize(m_obBears);i++)
         if(m_obBears[i].mitigated) count++;
      return count;
     }
  };
#endif // __MQL5__

#endif
