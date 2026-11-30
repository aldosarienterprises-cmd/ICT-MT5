# P3 Demo Validation — IC Markets SC, XAUUSD, SIGNAL-ONLY

**Build:** ICT_EA v1.06, branch `p3-strategy-research`. Strategy logic = v1.05 (P2). **No orders are sent.**
**Purpose:** verify the plumbing on the real broker: clock/session model, contract spec, sizing, journal,
and parity between the EA and the C++ backtest on IC Markets' own bars.
**It does not validate profitability.** P3 found no edge (see `docs/P3_RESULTS.md`).

## 0. Safety pre-check
1. Confirm the terminal is logged into the IC Markets **demo** (`ICMarketsSC-Demo`; the log should say
   "demo account"). The terminal also used to hold a cached live Exness server, so check before attaching anything.
2. Toolbar **Algo Trading OFF** for the whole validation.
3. The EA refuses REAL/CONTEST accounts and defaults to signal-only. Do not change `InpEnableDemoTrading`.

## 1. Account
- **Open the demo on the IC Markets website / client area**, not inside MT5. In-terminal opening fails on every
  IC Markets server ("no demo/preliminary groups on server side", terminal log 2026-11-30). Then
  **File → Login to Trade Account** with the credentials IC Markets emails, server **`ICMarketsSC-Demo`**.
- Validated setup (2026-11-30): **Raw Spread, USD**, hedging mode. Raw = commission $3.50/lot/side
  (`InpCommissionPerLotSide=3.50`, already in the preset). For a Standard account set it to 0.
- Hedging mode is compatible: the EA blocks any second position on the symbol and filters its own deals by magic number.
- Symbol: `XAUUSD` (no suffix on IC Markets SC).

## 2. Copy and compile
```bash
MT5="$HOME/Library/Application Support/net.metaquotes.wine.metatrader5/drive_c/Program Files/MetaTrader 5/MQL5"
REPO="$HOME/Documents/ICT-MT5"
git -C "$REPO" checkout p3-strategy-research && git -C "$REPO" status --short     # expect no output
cp "$REPO/Experts/ICT_EA.mq5"                     "$MT5/Experts/"
cp "$REPO"/Include/ICT_*.mqh                      "$MT5/Include/"
cp "$REPO/Scripts/ICT_ExportBars.mq5"             "$MT5/Scripts/"
cp "$REPO/tests/mql5/ICT_PositionSizer_Tests.mq5" "$MT5/Scripts/"
mkdir -p "$MT5/Presets" && cp "$REPO/presets/ICT_EA_ICMarketsSC_signal_only.set" "$MT5/Presets/"
ls "$MT5"/Include/ICT_*.mqh | wc -l                                                # expect 11
```
MetaEditor (F4): compile `ICT_EA.mq5`, `ICT_ExportBars.mq5`, `ICT_PositionSizer_Tests.mq5`. Each should give
**0 errors, 0 warnings**.

## 3. Contract spec (read-only script)
Run `ICT_PositionSizer_Tests` on an XAUUSD chart (`InpCommissionPerLotSide` = 3.50 Raw / 0 Standard).
Pass: digits 2, contract 100, tick 0.01, tick value 1, min lot 0.01, step 0.01, every `worstCase` ≤ 1.0000%.

## 4. Attach (signal-only)
1. XAUUSD **M5** chart → drag `ICT_EA` → Inputs → **Load** `ICT_EA_ICMarketsSC_signal_only.set`.
   Set `ICT_Symbol` to the exact name. Commission 0 if Standard.
2. Common tab: **Allow Algo Trading unchecked**.
3. Expected Experts log:
   ```
   [ICT_SAFETY] account mode=DEMO | trading=DISABLED (signal-only) | magic=20261129 | ...
   [ICT_EA] CLOCK OK: server-UTC actual=+2.00h expected=+2.00h (model=NY+7)
   [ICT_EA] account: server=ICMarketsSC-Demo company=... currency=USD ...
   [ICT_EA] journal: ICT_signals_ICMarketsSC-Demo_20261129.csv (MQL5/Files)
   [ICT_EA] P2 model: sweep(k=5,288 bars) -> MSS(k=2,<=12 bars,FVG) -> OB retest(...) | align H1(k=3)+M15(k=3) | ...
   ```
   **Stop and report** if you see `trading=ENABLED`, a mode other than `DEMO`, `CLOCK MISMATCH`, or the
   "not IC Markets" warning.
   Winter (now) the expected offset is **+2.00h**; from 14 Mar 2027 (US DST) it is **+3.00h**.

## 4b. Strategy Tester (signal-only, Option A)
Same inputs, same preset, **`InpEnableDemoTrading=false`**. The tester therefore sends **no simulated orders**:
the report will show **0 trades**. That is expected. The outputs are the Journal log and the signal journal CSV.
1. **View → Strategy Tester**. Expert `ICT_EA`, symbol `XAUUSD`, period **M5**,
   modelling **Every tick based on real ticks**, deposit **10000 USD**, **Optimization: Disabled**.
2. Date range: start with what IC Markets serves (try 2026-01-01 → latest). The first run downloads history.
   The tester log shows how far back real ticks go.
3. Inputs → **Load** `ICT_EA_ICMarketsSC_signal_only.set`. Check that `InpEnableDemoTrading` is `false`.
4. Expected log: `account mode=STRATEGY_TESTER | trading=DISABLED (signal-only)`, then `[ICT_EA] bar=... kz=...` status lines inside kill zones.
5. The journal CSV is written to the **tester agent** folder, not `MQL5/Files`:
   `.../MetaTrader 5/Tester/Agent-127.0.0.1-3000/MQL5/Files/ICT_signals_ICMarketsSC-Demo_20261129.csv`
   (the agent folder name may differ; search for `ICT_signals_*.csv` under `Tester/`).
6. Pass: no `SENT` rows; every `BLOCKED` row `risk_pct` ≤ 1.000; every row's `ny_time` inside 07:00–10:00 or 15:00–17:00.
   The tester's "Commission" column stays empty because there are no trades.

## 5. Run for at least 2 trading weeks
What to expect (from 8 years of history): about **4 `FILTERED` setup rows per week**, and only about
**6 `SIGNAL` rows per year**. Two weeks may well show **zero signals**. That is expected; the goal is plumbing.

Journal columns: `server_time, ny_time, stage, status, dir, reason, sweep_time, pool, ob_low, ob_high,
equilibrium, stop, atr, bid, ask, spread_pts, lots, entry, sl, tp, risk_pct`.

| Check | Pass |
|---|---|
| `ny_time` = server time − 7 h | every row |
| `SIGNAL` / `BLOCKED` rows only inside 07:00–10:00 or 15:00–17:00 NY | every row |
| `BLOCKED` reason | `trading disabled (signal-only mode)` |
| `risk_pct` on `BLOCKED` rows | ≤ 1.000 |
| BUY: `stop` < `pool` < `entry`; SELL mirrored | every signal |
| `entry` ≤ `equilibrium` (buy) / ≥ (sell) | every signal |
| No `SENT` rows, no `Trade opened` lines | always |

## 6. Parity check (EA vs backtest on IC Markets bars)
1. Run `ICT_ExportBars` (`InpFrom` = validation start − 5 days). Output: `MQL5/Files/ICT_bars_XAUUSD_M1_ICMarketsSC-Demo.csv`.
2. Copy it to `tests/data/icm/` and run:
   ```bash
   printf 'ICM trades=1\n' > /tmp/icm.txt
   clang++ -std=c++17 -O2 -include tests/cpp/mql5_shim.h -x c++ tests/cpp/backtest_research.cpp -o /tmp/br
   /tmp/br /tmp /tmp/icm.txt tests/data/icm/ICT_bars_XAUUSD_M1_ICMarketsSC-Demo.csv
   ```
3. Every journal `SIGNAL` row should match a trade in `/tmp/ICM_trades.csv` at the same M5 bar and direction.
   Small level differences can come from bid/ask: MT5 bars are BID, as in the harness.
   Claude can do this comparison: tell Claude when the files exist.

## 7. Safety-control tests (no orders involved)
- Kill switch: global variable `ICT_EA_KILL` = 1 → `EMERGENCY STOP active`. Then delete it.
- `ICT_RiskPercent = 1.5` → `REFUSED`. `ICT_ExecTf = M15` → `REFUSED: P2 model executes on M5`.
- Attach to EURUSD → `REFUSED: EA symbol ... must match the chart symbol`.

## Overall pass
- [ ] IC Markets SC demo, Algo Trading off, `trading=DISABLED (signal-only)`
- [ ] 3 files compile 0/0; spec script passes
- [ ] `CLOCK OK` with the expected offset
- [ ] Journal rows satisfy every check in §5; no `SENT` rows
- [ ] Parity: every EA `SIGNAL` reproduced by the harness on exported IC Markets bars
- [ ] Safety-control tests behave as in §7

Enabling demo order execution is out of scope. It would require explicit approval **and** a strategy that
passes the P3 acceptance criteria, which none currently does.
