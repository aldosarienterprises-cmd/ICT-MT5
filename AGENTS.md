# Bantu-OS — ICT Automation Project

## Project: ICT Trading EA for MT5 (MQL5)

**Supervisor:** Malibongwe Ndhlovu
**Markets:** XAUUSD, NAS100, US30
**Risk:** 1% per trade | Daily loss cap: -2%
**Execution:** MQL5 EA via MetaTrader 5

## Architecture

```text
Experts/ICT_EA.mq5                  ← Main EA shell
Include/ICT_MarketStructure.mqh     ← Structure engine
Include/ICT_OrderBlocks.mqh         ← Order block engine
Include/ICT_FairValueGap.mqh        ← FVG engine
Include/ICT_LiquidityPools.mqh      ← Liquidity engine
Include/ICT_KillZones.mqh           ← Session timing engine
Include/ICT_PDArray.mqh             ← Premium / discount engine
Include/ICT_RiskManager.mqh         ← Risk and sizing engine
Include/ICT_SignalGenerator.mqh     ← Signal aggregation engine
Include/ICT_SafetyGuard.mqh         ← Demo-only gate, kill switch, daily cap (P0/P1)
Include/ICT_PositionSizer.mqh       ← Spec-based 1% sizing incl. costs (P1, pure math)
Include/ICT_Compat.mqh              ← MQL5/C++ shared helpers (P2): bar access, mirroring, fractal, ATR
tests/run_tests.sh                  ← clang++ unit tests: sizer + SMC rules (same .mqh)
tests/run_backtest.sh               ← real-data backtest of SMC_Evaluate + sizer (HistData XAUUSD M1)
tests/data/fetch_histdata.sh        ← downloads data (not committed)
```

## Audit status (2026-11-30)

- P0 done (`p0-safety-compile`, tag `P0-complete`): compiles 0/0; demo-only, trading off by default.
- P1 done (`p1-risk-execution`, tag `P1-complete`): spec-based sizing incl. costs, equity daily cap, duplicate prevention.
- P2 done (`p2-smc-logic`, rollback tag `pre-P2`): OB invalidation fixed, mandatory sweep, H1/M15/M5 alignment,
  DST-aware sessions, pure `SMC_Evaluate` engine, genuine-data backtest. Compiles 0/0; 1,426 + 103 checks pass.
- P2 RESULT: XAUUSD 2018–2025 with EA defaults = 51 trades, PF 0.58, −16R. Gross PF 1.05. **No edge. Do not enable
  order execution.** Strategy redesign / MT5 real-tick validation needed (requires approval).
- Not yet done: P1 demo validation on IC Markets (signal-only); IC Markets server-time model (NY+7) unverified live.
- Old Python backtests moved to `docs/legacy_backtests/` (invalid).

## Current Status

- [x] ICT_MarketStructure — complete
- [x] ICT_OrderBlocks — complete
- [x] ICT_FairValueGap — complete
- [x] ICT_LiquidityPools — complete
- [x] ICT_KillZones — complete
- [x] ICT_PDArray — complete
- [x] ICT_RiskManager — complete
- [x] ICT_SignalGenerator — complete
- [x] ICT_EA (main shell) — complete
- [x] README.md — updated
- [x] BACKTEST_GUIDE.md — updated
- [x] ICT_METHODOLOGY.md — updated
- [x] CHANGELOG.md — updated
- [x] P2 SMC logic (structure, OB, sweep, sessions, engine) — complete; strategy not profitable on real data

## Market-Specific Settings

| Market | Timeframe | Lookback | Notes |
|---|---|---:|---|
| XAUUSD | M5 | 3–5 | High noise, wider stops |
| NAS100 | H1 | 8–12 | Slower structure, avoid M1 |
| US30 | H1 | 8–12 | Correlates with DXY + SPX |

## Supervisor Preferences

- Report format: supervisor style — design decisions, flags, testing checklist
- Build directly and explain simultaneously
- No fluff. Direct, technical, honest.
- 1% risk per trade, 0.5% optional tightening
- Starting capital is irrelevant; use an R-based system

## Notes

Keep this file compact and current. It is a routing map, not a transcript log.