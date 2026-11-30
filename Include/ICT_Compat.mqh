/*
Project: ICT-MT5
Module: ICT_Compat
Description: P2. Lets the pure SMC rule functions compile unchanged in MQL5 (EA) and in C++
             (tests/cpp unit tests and the real-data backtest). Only constructs valid in both
             languages are used by code that includes this file.
             Bars are passed oldest-first (index 0 = oldest, n-1 = newest CLOSED bar).
*/
#ifndef ICT_COMPAT_MQH
#define ICT_COMPAT_MQH

#ifdef __MQL5__
   #define ICT_BARS(name) const MqlRates &name[]
#else
   // C++ build: tests/cpp/mql5_shim.h provides MqlRates, MathMax, MathMin, MathAbs, MathFloor.
   #define ICT_BARS(name) const MqlRates *name
#endif

// Direction-mirrored bar access. dir=+1 reads the bar as-is; dir=-1 reads the bar negated
// (high'=-low, low'=-high, open'=-open, close'=-close) so ONE implementation of each bullish
// rule also serves the bearish case, with symmetry guaranteed by construction.
double ICT_O(ICT_BARS(r),const int i,const int dir) { return dir>0 ? r[i].open  : -r[i].open;  }
double ICT_H(ICT_BARS(r),const int i,const int dir) { return dir>0 ? r[i].high  : -r[i].low;   }
double ICT_L(ICT_BARS(r),const int i,const int dir) { return dir>0 ? r[i].low   : -r[i].high;  }
double ICT_C(ICT_BARS(r),const int i,const int dir) { return dir>0 ? r[i].close : -r[i].close; }

// Simple-average true range over `period` bars ending at bar `last` (MT5 iATR uses an SMA of TR).
// Returns 0 if there is not enough history.
double ICT_ATR(ICT_BARS(r),const int last,const int period)
  {
   if(period<1 || last-period<0) return 0.0;
   double sum=0.0;
   for(int i=last-period+1;i<=last;i++)
     {
      const double pc=r[i-1].close;
      const double tr=MathMax(r[i].high,pc)-MathMin(r[i].low,pc);
      sum+=tr;
     }
   return sum/period;
  }

#endif
