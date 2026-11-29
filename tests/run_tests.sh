#!/bin/bash
# Compiles Include/ICT_PositionSizer.mqh (unchanged) with clang++ via tests/cpp/mql5_shim.h and runs the suite.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
OUT="$(mktemp -d)/test_position_sizer"
clang++ -std=c++17 -Wall -Wextra -Werror -O1 -include "$HERE/cpp/mql5_shim.h" \
  -x c++ "$HERE/cpp/test_position_sizer.cpp" -o "$OUT"
"$OUT"
