// Minimal MQL5 -> C++ shim so Include/ICT_PositionSizer.mqh compiles unchanged under clang++.
// Only the math built-ins used by the sizer are mapped. __MQL5__ is NOT defined here,
// so MQL5-only helpers (string reason text) are excluded.
#pragma once
#include <cmath>
#define MathRound(x) std::round(x)
#define MathFloor(x) std::floor(x)
#define MathAbs(x)   std::fabs(x)
#define MathPow(x,y) std::pow((x),(y))
