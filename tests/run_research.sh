#!/bin/bash
# P3 research runner: every configuration in tests/research/p3_configs.txt on the HistData XAUUSD M1 set,
# using the EA's own engine + sizer. Writes docs/backtest_real/P3_RESULTS_TABLE.md (+ funnel, trade CSVs).
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"; ROOT="$(dirname "$HERE")"
OUT="$ROOT/docs/backtest_real/p3"; mkdir -p "$OUT"
BIN="$(mktemp -d)/backtest_research"
clang++ -std=c++17 -Wall -Wextra -Werror -O2 -include "$HERE/cpp/mql5_shim.h" -x c++ "$HERE/cpp/backtest_research.cpp" -o "$BIN"
FILES=( "$HERE"/data/20*/DAT_ASCII_XAUUSD_M1_*.csv )
CFG="${1:-$HERE/research/p3_configs.txt}"
"$BIN" "$OUT" "$CFG" "${FILES[@]}" > "$OUT/P3_RESULTS_TABLE.md" 2> >(grep FUNNEL > "$OUT/P3_FUNNEL.txt")
cat "$OUT/P3_RESULTS_TABLE.md"
