# Legacy backtests (pre-P2) — NOT valid evidence

Moved here in P2 (v1.05). Kept for history only. **None of these test the EA's logic**, and
the headline figures quoted in older docs (e.g. "+137%", "R500 -> R1,186", "25.6% win rate")
must not be relied on.

| File | Data | Problem |
|---|---|---|
| `backtester.py` | **Synthetic prices** (`np.random.normal`) | Not market data at all |
| `backtest_nasus.py` (+ `backtest_nas100_*`, `backtest_us30_*`) | Yahoo index data | Trade **outcomes drawn at random** (`rng.random()` vs a hard-coded 38% win probability) |
| `backtest_xauusd.py`, `stress_test.py` (+ `stress_test_*`, `equity_curve.csv`, `backtest_equity_curve.png`) | Real Yahoo GC=F futures, D1/H1 | Separate Python re-implementation on daily/hourly bars, not the M5 EA rules; no per-trade cost model matching the EA sizer |
| `backtest_3week_compare.py` (+ `3wk_*`) | Real Yahoo data, 3 weeks | Separate re-implementation; 3 weeks is statistically meaningless |
| `plot_equity.py` | Reads the CSVs above | Inherits their problems |

The replacement is `tests/run_backtest.sh` (P2): genuine HistData XAUUSD M1 history, and the
**same** `SMC_Evaluate` + `ICT_PositionSizer` code the EA compiles. Results: `docs/backtest_real/`.
