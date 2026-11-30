#!/bin/bash
# Downloads genuine XAUUSD M1 history (BID, New York local time incl. DST) from HistData.com
# into tests/data/<year>/. Files are not committed (licence: free for personal use).
set -euo pipefail
HERE="$(cd "$(dirname "$0")" && pwd)"
for Y in "${@:-2024 2025}"; do
  for Y1 in $Y; do
    U="https://www.histdata.com/download-free-forex-historical-data/?/ascii/1-minute-bar-quotes/xauusd/$Y1"
    CJ="$(mktemp)"; PAGE="$(mktemp)"
    curl -s -A "Mozilla/5.0" -c "$CJ" -o "$PAGE" "$U"
    TK=$(grep -o 'name="tk" id="tk" value="[^"]*"' "$PAGE" | head -1 | sed 's/.*value="//;s/"//')
    mkdir -p "$HERE/$Y1"
    curl -s -A "Mozilla/5.0" -b "$CJ" -e "$U" --form-string "tk=$TK" --form-string "date=$Y1" \
      --form-string "datemonth=$Y1" --form-string "platform=ASCII" --form-string "timeframe=M1" \
      --form-string "fxpair=XAUUSD" -o "$HERE/$Y1/xau_$Y1.zip" https://www.histdata.com/get.php
    unzip -o -q "$HERE/$Y1/xau_$Y1.zip" -d "$HERE/$Y1"
    rm -f "$CJ" "$PAGE"
  done
done
shasum -a 256 "$HERE"/*/DAT_ASCII_XAUUSD_M1_*.csv
