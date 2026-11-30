#!/bin/bash
# Compiles the pure parts of Include/*.mqh (unchanged) with clang++ via tests/cpp/mql5_shim.h and runs the suites.
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
TMP="$(mktemp -d)"
for t in test_position_sizer test_smc; do
  clang++ -std=c++17 -Wall -Wextra -Werror -O1 -include "$HERE/cpp/mql5_shim.h" \
    -x c++ "$HERE/cpp/$t.cpp" -o "$TMP/$t"
  echo "=== $t ==="
  "$TMP/$t"
done
