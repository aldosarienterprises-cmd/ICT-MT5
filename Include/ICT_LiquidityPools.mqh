/*
Project: ICT-MT5
Module: ICT_LiquidityPools
Description: Identifies buy-side liquidity, sell-side liquidity, equal highs, and equal lows, then monitors the resulting pools for sweep confirmation and mitigation.
Author: Malibongwe Ndhlovu
Supervisor: Malibongwe Ndhlovu
Date: 2026-05-18
Changes:
  - v1.05 (P2): mandatory sweep support.
      * Old: no rule required a sweep (BuyRule6 only checked that some pool sat within ~$0.50 of
        price; every new pool starts at strength 5). Sweep detection mixed the live bid with the
        previous close, swing tests compared against the still-forming bar 0 (repaint), pools
        broken by a close were never retired, and "equal highs" compared a swing to its own
        lower neighbours.
      * New pure rules (LIQ_*): a pool is a fractal swing confirmed only k bars later (no
        lookahead). It is intact until a closed bar trades through it. A SWEEP is a closed bar
        whose wick goes beyond an intact pool and whose close returns inside it. A close beyond
        the pool means the pool was TAKEN (breakout), not swept.
      * Pure functions compile in MQL5 and C++ (tests/cpp/test_smc.cpp).
Dependencies: ICT_Compat.mqh and native MQL5 price series functions.
*/
#ifndef ICT_LIQUIDITY_POOLS_MQH
#define ICT_LIQUIDITY_POOLS_MQH

#include "ICT_Compat.mqh"

// =====================================================================
// PURE LIQUIDITY RULES (MQL5 + C++). Bars oldest-first, CLOSED bars only.
// dir=+1: sell-side liquidity (swing LOWS) swept before a LONG.
// dir=-1: buy-side liquidity (swing HIGHS) swept before a SHORT (bars mirrored).
// =====================================================================

// Fractal swing low (mirrored: swing high) at bar p, strength k. Requires k CLOSED bars on the
// right (p+k <= lastBar): a swing is never known before it is confirmed.
bool LIQ_IsSwingLow(ICT_BARS(r),const int p,const int k,const int lastBar,const int dir)
  {
   return ICT_IsFractal(r,p,k,lastBar,dir);
  }

// Pool at swing p is intact going into bar s if no bar in (p, s) traded below its level.
bool LIQ_PoolIntactBefore(ICT_BARS(r),const int p,const int s,const int dir)
  {
   const double level=ICT_L(r,p,dir);
   for(int i=p+1;i<s;i++)
      if(ICT_L(r,i,dir)<level)
         return false;
   return true;
  }

// SWEEP at closed bar s: wick below an intact, confirmed pool (confirmed at p+k <= s-1) and
// close back above it. Pools are searched within `poolLookback` bars. Returns true and the
// deepest swept pool level (real price) in poolLevel.
bool LIQ_SweepAt(ICT_BARS(r),const int s,const int k,const int poolLookback,const int dir,double &poolLevel)
  {
   bool found=false;
   double deepest=0.0;
   const double low=ICT_L(r,s,dir);
   const double close=ICT_C(r,s,dir);
   for(int p=s-k-1;p>=0 && p>=s-poolLookback;p--)
     {
      const double level=ICT_L(r,p,dir);
      if(!(low<level && close>level)) continue;               // cheap test first
      if(!LIQ_IsSwingLow(r,p,k,s-1,dir)) continue;
      if(!LIQ_PoolIntactBefore(r,p,s,dir)) continue;
      if(!found || level<deepest) { deepest=level; found=true; }
     }
   if(found) poolLevel=(dir>0 ? deepest : -deepest);
   return found;
  }

// Pool TAKEN (not swept) at bar s: a close beyond an intact pool.
bool LIQ_PoolTakenAt(ICT_BARS(r),const int s,const int k,const int poolLookback,const int dir)
  {
   const double close=ICT_C(r,s,dir);
   for(int p=s-k-1;p>=0 && p>=s-poolLookback;p--)
      if(close<ICT_L(r,p,dir) && LIQ_IsSwingLow(r,p,k,s-1,dir) && LIQ_PoolIntactBefore(r,p,s,dir))
         return true;
   return false;
  }

// ---------------------------------------------------------------------
// P3 (H4): SESSION liquidity pools. Trading day = 17:00 NY -> 17:00 NY.
//   PDL/PDH : extreme of the previous trading day
//   Asia    : extreme of 19:00-24:00 NY of the current trading day (usable from 00:00 NY)
// A pool is intact if no bar after its completion (and before s) traded beyond it.
// SWEEP at s = wick beyond an intact session pool + close back inside. Deepest pool returned.
// ---------------------------------------------------------------------
long LIQ_TradingDay(const long serverTime,const int tzMode,const int fixedOffsetHours)
  {
   return ICT_FloorDiv(ICT_ServerToNY(serverTime,tzMode,fixedOffsetHours)+7*3600,86400);
  }

bool LIQ_SessionSweepAt(ICT_BARS(r),const int s,const int firstBar,const int dir,const int tzMode,const int fixedOffsetHours,double &poolLevel)
  {
   const long tdS=LIQ_TradingDay((long)r[s].time,tzMode,fixedOffsetHours);
   const int  nyMinS=ICT_MinuteOfDay(ICT_ServerToNY((long)r[s].time,tzMode,fixedOffsetHours));
   long prevTD=-1;
   double prevLow=0.0, asiaLow=0.0, curLowBefore=0.0, postAsiaLowBefore=0.0;
   bool havePrev=false, haveAsia=false, haveCur=false, havePostAsia=false;
   for(int i=s-1;i>=firstBar && i>=0;i--)
     {
      const long td=LIQ_TradingDay((long)r[i].time,tzMode,fixedOffsetHours);
      const double lo=ICT_L(r,i,dir);
      if(td==tdS)
        {
         const int m=ICT_MinuteOfDay(ICT_ServerToNY((long)r[i].time,tzMode,fixedOffsetHours));
         if(!haveCur || lo<curLowBefore) { curLowBefore=lo; haveCur=true; }
         if(m>=19*60) { if(!haveAsia || lo<asiaLow) { asiaLow=lo; haveAsia=true; } }
         else if(m<17*60) { if(!havePostAsia || lo<postAsiaLowBefore) { postAsiaLowBefore=lo; havePostAsia=true; } }
        }
      else
        {
         if(prevTD<0) prevTD=td;
         if(td!=prevTD) break;                                  // only the most recent earlier trading day
         if(!havePrev || lo<prevLow) { prevLow=lo; havePrev=true; }
        }
     }
   const double low=ICT_L(r,s,dir), close=ICT_C(r,s,dir);
   bool found=false; double deepest=0.0;
   // previous-day pool: intact if nothing in the current day (before s) traded below it
   if(havePrev && (!haveCur || curLowBefore>=prevLow) && low<prevLow && close>prevLow) { deepest=prevLow; found=true; }
   // Asian pool: only after 00:00 NY; intact if nothing after 00:00 (before s) traded below it
   const bool afterAsia=(nyMinS<17*60);
   if(haveAsia && afterAsia && (!havePostAsia || postAsiaLowBefore>=asiaLow) && low<asiaLow && close>asiaLow)
     { if(!found || asiaLow<deepest) deepest=asiaLow; found=true; }
   if(found) poolLevel=(dir>0 ? deepest : -deepest);
   return found;
  }

#ifdef __MQL5__

enum ENUM_LIQ_TYPE
  {
   LIQ_BSL=0,
   LIQ_SSL=1,
   LIQ_EQH=2,
   LIQ_EQL=3
  };

enum ENUM_SWEEP_STATE
  {
   SWEEP_NONE=0,
   SWEEP_DETECTED=1,
   SWEEP_CONFIRMED=2
  };

struct SLiquidityPool
  {
   double         price;
   ENUM_LIQ_TYPE  type;
   int            strength;
   int            barIndex;
   datetime       time;
   int            touches;
   bool           isSwept;
   double         sweepVolume;
   ENUM_SWEEP_STATE state;
   bool           mitigated;
  };

class CLiquidityPools
  {
private:
   string          m_symbol;
   ENUM_TIMEFRAMES m_timeframe;
   int             m_maxPools;
   int             m_lookback;
   double          m_tolerancePoints;
   SLiquidityPool  m_pools[];
   datetime        m_lastBarTime;

   // P2: pools are rebuilt from CLOSED bars with the pure rules each new bar.
   void Rebuild()
     {
      MqlRates rates[];
      const int want=m_lookback*16+m_lookback*2+5;
      const int n=CopyRates(m_symbol,m_timeframe,1,want,rates);
      ArrayResize(m_pools,0);
      if(n<m_lookback*2+3) return;
      const int last=n-1;
      for(int dir=-1;dir<=1;dir+=2)
        {
         for(int p=last-m_lookback;p>=MathMax(m_lookback,last-m_lookback*16);p--)
           {
            if(!LIQ_IsSwingLow(rates,p,m_lookback,last,dir)) continue;
            SLiquidityPool pool;
            pool.price=(dir>0 ? rates[p].low : rates[p].high);
            pool.type=(dir>0 ? LIQ_SSL : LIQ_BSL);
            pool.strength=5;
            pool.barIndex=n-p;                 // shift
            pool.time=rates[p].time;
            pool.touches=1;
            pool.isSwept=false;
            pool.sweepVolume=0.0;
            pool.state=SWEEP_NONE;
            pool.mitigated=false;
            for(int s=p+m_lookback+1;s<=last;s++)
              {
               if(!LIQ_PoolIntactBefore(rates,p,s,dir)) break;
               const double lvl=ICT_L(rates,p,dir);
               if(ICT_L(rates,s,dir)<lvl)
                 {
                  if(ICT_C(rates,s,dir)>lvl) { pool.isSwept=true; pool.state=SWEEP_CONFIRMED; pool.sweepVolume=(double)rates[s].tick_volume; }
                  else pool.mitigated=true;    // taken by a close: breakout, not a sweep
                  break;
                 }
              }
            const int size=ArraySize(m_pools);
            if(size>=m_maxPools) break;
            ArrayResize(m_pools,size+1);
            m_pools[size]=pool;
           }
        }
     }

public:
               CLiquidityPools()
        {
         m_symbol="";
         m_timeframe=PERIOD_CURRENT;
         m_maxPools=20;
         m_lookback=5;
         m_tolerancePoints=20.0;
         m_lastBarTime=0;
         ArrayResize(m_pools,0);
        }

   void Init(const string symbol,const ENUM_TIMEFRAMES timeframe,const int lookback=5)
     {
      m_symbol=symbol;
      m_timeframe=timeframe;
      m_lookback=MathMax(2,lookback);
      ArrayResize(m_pools,0);
     }

   void Refresh()
     {
      const datetime barTime=iTime(m_symbol,m_timeframe,0);
      if(barTime==0 || barTime==m_lastBarTime) return;
      m_lastBarTime=barTime;
      Rebuild();
     }

   bool GetNearestBSL(const double price,SLiquidityPool &pool) const
     {
      double bestDist=DBL_MAX;
      bool found=false;
      for(int i=0;i<ArraySize(m_pools);i++)
        {
         if(m_pools[i].isSwept || m_pools[i].mitigated) continue;
         if(m_pools[i].type!=LIQ_BSL && m_pools[i].type!=LIQ_EQH) continue;
         if(m_pools[i].price<price) continue;
         const double dist=m_pools[i].price-price;
         if(dist<bestDist)
           {
            bestDist=dist;
            pool=m_pools[i];
            found=true;
           }
        }
      return found;
     }

   bool GetNearestSSL(const double price,SLiquidityPool &pool) const
     {
      double bestDist=DBL_MAX;
      bool found=false;
      for(int i=0;i<ArraySize(m_pools);i++)
        {
         if(m_pools[i].isSwept || m_pools[i].mitigated) continue;
         if(m_pools[i].type!=LIQ_SSL && m_pools[i].type!=LIQ_EQL) continue;
         if(m_pools[i].price>price) continue;
         const double dist=price-m_pools[i].price;
         if(dist<bestDist)
           {
            bestDist=dist;
            pool=m_pools[i];
            found=true;
           }
        }
      return found;
     }

   ENUM_SWEEP_STATE WasLiquiditySwept() const
     {
      for(int i=0;i<ArraySize(m_pools);i++)
         if(m_pools[i].state==SWEEP_CONFIRMED)
            return SWEEP_CONFIRMED;
      return SWEEP_NONE;
     }

   int GetPoolStrength(const double price,const bool isBullishSetup) const
     {
      int strength=0;
      for(int i=0;i<ArraySize(m_pools);i++)
        {
         const double dist=MathAbs(price-m_pools[i].price);
         const double threshold=MathMax(_Point*m_tolerancePoints*2.5,_Point*50.0);
         if(dist>threshold) continue;
         if(isBullishSetup && (m_pools[i].type==LIQ_SSL || m_pools[i].type==LIQ_EQL))
            strength+=m_pools[i].strength;
         if(!isBullishSetup && (m_pools[i].type==LIQ_BSL || m_pools[i].type==LIQ_EQH))
            strength+=m_pools[i].strength;
        }
      return MathMin(30,strength);
     }

   int CountSweptPools() const
     {
      int count=0;
      for(int i=0;i<ArraySize(m_pools);i++) if(m_pools[i].isSwept) count++;
      return count;
     }
  };
#endif // __MQL5__

#endif
