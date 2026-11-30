// Minimal MQL5 -> C++ shim so the pure parts of Include/*.mqh compile unchanged under clang++.
// Only built-ins used by pure functions are mapped. __MQL5__ is NOT defined here, so
// MQL5-only code (terminal calls, classes, string reason text) is excluded.
#pragma once
#include <cmath>
#define MathRound(x) std::round(x)
#define MathFloor(x) std::floor(x)
#define MathAbs(x)   std::fabs(x)
#define MathPow(x,y) std::pow((x),(y))
#define MathMax(a,b) std::fmax((double)(a),(double)(b))
#define MathMin(a,b) std::fmin((double)(a),(double)(b))
// Same field names/order as MQL5's MqlRates.
struct MqlRates { long time; double open, high, low, close; long tick_volume; int spread; long real_volume; };
