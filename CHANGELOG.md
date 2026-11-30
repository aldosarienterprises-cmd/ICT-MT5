# Changelog — ICT-MT5

## [v1.06] — 2026-11-30
### P3 — Strategy research (pre-registered) + IC Markets SC signal-only validation tooling

**Verdict: no strategy recommended; EA strategy logic and defaults unchanged from v1.05.**
- Pre-registration `docs/P3_PREREGISTRATION.md` (committed before any variant ran): IS 2018–2021, OOS 2022–2025,
  7 acceptance criteria.
- Diagnosis: median M5 structural stop $2.13 vs ≈ $0.92/oz round-trip cost ⇒ 0.43 R cost per trade.
- Hypotheses H1 cost cap, H2 M15 execution, H3 2R, H4 session pools, H5 limit entry, plus combinations C1/C2:
  **none passed**. Positive rows have 2–7 trades in 8 years. Best in-sample candidate H5 fell to −0.35 R OOS.
- Power diagnostic: unfiltered core pattern, no costs = 712 trades, −0.04 R, 95% CI [−0.17, +0.08]; at 1R the
  win rate is 49.4%. No gross edge. Details: `docs/P3_RESULTS.md`, `docs/backtest_real/p3/`.
- Engine (pure, unit-tested, default OFF): `poolMode`, `entryMode`, `requireH1`; `LIQ_SessionSweepAt`.
  112 SMC checks.
- Research harness `tests/cpp/backtest_research.cpp` (reproduces P2 exactly; MT5-export loader with real spreads,
  parity-tested), configs `tests/research/p3_configs.txt`, runner `tests/run_research.sh`.
- EA v1.06 (validation tooling only): signal journal CSV (`InpSignalJournal`), account/server log + non-IC-Markets
  warning, warning if `InpEnableDemoTrading=true`. New `Scripts/ICT_ExportBars.mq5` (read-only) and
  `presets/ICT_EA_ICMarketsSC_signal_only.set`. Procedure: `docs/DEMO_VALIDATION_P3.md`.
- Unchanged: all safety, sizing and execution controls; signal-only default.

## [v1.05] — 2026-11-30
### P2 — SMC logic rebuilt; genuine historical-data backtest (safety, sizing, execution unchanged)

All SMC rules are now pure functions inside their modules, compiled by MetaEditor (EA) and by
clang++ (`tests/run_tests.sh`, `tests/run_backtest.sh`) from the same source. Closed bars only.

**Defects fixed**
- `ICT_OrderBlocks`: invalidation was inverted. A bullish OB was BROKEN when price moved *above* it (its
  own displacement), so no OB survived to be retested (bearish mirrored); invalidation used the live mid price.
  Now an OB is invalid only when a closed bar **closes** beyond its far edge. Creation requires a real displacement
  close (no "last structure event" shortcut).
- `ICT_LiquidityPools`: no sweep was ever required; the "liquidity" rule passed whenever a pool was within
  ~$0.50. Swings compared against the forming bar (repaint); live bid mixed with the prior close; broken pools
  never retired. Now: pools confirmed k bars later; sweep = wick beyond an intact pool + close back inside;
  close beyond = pool taken (breakout).
- `ICT_MarketStructure`: breaks on wicks; BOS/CHoCH labels based on HTF agreement instead of prior trend;
  state reset to NEUTRAL every bar without a break; levels ratcheted instead of following swings; "HTF bias" =
  two higher H1 bars; M15 unused. Now close-based fractal structure (BOS = with trend, CHoCH = against);
  `MS_Aligned` = H1 and M15 structure both in the trade direction.
- `ICT_KillZones`: NY time = `TimeGMT()-5h` always (1 h wrong Mar–Nov; in the Strategy Tester `TimeGMT()` is server
  time, so ~7 h wrong). Now explicit server model (`SERVER_TZ_NY_PLUS7` for IC Markets, or fixed UTC offset) +
  US DST rules; live clock cross-check blocks new signals on mismatch. London/NY inputs are honoured.
- `ICT_SignalGenerator`: "daily bias" (price below previous-day 50%) was the same condition as "discount"
  (double-counted); ATR stop unrelated to structure. Replaced by `SMC_Evaluate`: mandatory M5 sweep → M5 MSS
  (with FVG displacement) → OB first retest in discount/premium of the dealing range → H1+M15 aligned → allowed
  kill zone; SL beyond the sweep (+0.1×ATR), TP 3R.
- `ICT_FairValueGap`: detection used the forming bar 0 (repaint). `FVG_InLeg` pure rule added.
- EA: always-true "module touched" pre-gate removed; model evaluated once per closed M5 bar; one order per setup.

**EA inputs:** added `InpServerTZ`, `InpServerUtcOffset`, `InpMSSLookback`, `InpM15Lookback`, `InpH1Lookback`,
`InpRequireM15Align`, `InpPoolLookbackBars`, `InpMSSWindowBars`, `InpEntryExpiryBars`, `InpRequireFVG`,
`InpSLBufferATR`, `InpMinStopATR`, `InpMaxStopATR`. Removed dead inputs `ICT_MinConfidence`, `ICT_UseHigherTFFilter`.
`ICT_UseLondonKZ` default `false` (it was never wired; the v1.02 gold filter excluded London). `ICT_ExecTf` must be M5.
`ICT_PDArray.mqh` is no longer compiled into the EA (its "bias" logic was the defect above); file kept.

**Unchanged:** demo-only gate, signal-only default (`InpEnableDemoTrading=false`), kill switch, 2% daily cap, 3 trades/day,
`ICT_PositionSizer` 1% sizing incl. costs, spread/margin/`OrderCheck`, duplicate prevention, magic number.

**Tests:** `tests/run_tests.sh` — sizer 1,426 checks (unchanged) + SMC 103 checks (DST 2024–2027, OB, sweep, structure,
end-to-end engine with each mandatory rule removed in isolation, mirror symmetry, no lookahead). MetaEditor: 0 errors / 0 warnings.

**Backtest (genuine data):** `tests/run_backtest.sh` on HistData XAUUSD M1 2018–2025 using the EA's own engine and sizer.
EA defaults: **51 trades, 21.6% win, −0.32 R/trade, PF 0.58, −15.3%, max DD 16.3%**. Without any costs: PF 1.05
(+0.06 R/trade). Average stop $2.5–2.8 → costs 0.17–0.41 R per trade. **No demonstrated edge.** See `docs/backtest_real/SUMMARY.md`.
The v1.02 figures below (+137%, R500→R1,186) came from synthetic / random-outcome / non-EA Python scripts, now in
`docs/legacy_backtests/`, and are **invalid**.

## [v1.04] — 2026-11-29
### P1 — Risk management and execution accuracy (SMC entry logic unchanged)

**New `Include/ICT_PositionSizer.mqh`** (pure math, unit-tested via `tests/run_tests.sh`):
- Lots from the broker spec: tick size, tick value (loss), contract size, volume min/max/step/limit.
- Money at risk per lot = stop distance (from executable price, so spread is included) + 2x slippage + round-trip commission.
- Always rounds DOWN to the volume step; rejects (never clamps up) when the minimum lot would exceed 1%.
- Rejects invalid specs, tick value inconsistent with contract*tickSize (same-currency accounts), SL/TP on wrong side or inside stops level, spread >= stop, risk % > 1.0, trade risk > remaining daily budget.

**`ICT_EA.mq5`:**
- Removed `ICT_FixedLot` (risk bypass). Removed the EA's 0.01 "pip" sizing (sizing was ~10x too small).
- Inputs: `InpCommissionPerLotSide`, `InpSlippagePoints`, `InpMaxSpreadPoints`; hard limits risk <= 1%, daily <= 2%, trades 1..3.
- SL/TP keep the signal's distances, re-anchored to the live ask/bid and normalised to tick size.
- Spread filter, margin check (`OrderCalcMargin`), `OrderCheck` pre-validation, fill mode from `SYMBOL_FILLING_MODE`.
- Duplicate prevention: any open position on the symbol or EA pending order blocks entry; max one order per M5 bar.
- Post-fill check logs real money at risk from the actual fill price; warns if slippage exceeded the estimate.
- `OnTradeTransaction` counts only this EA's deals and records real net P&L.

**`ICT_RiskManager.mqh`:** persistent ATR handle read on the last closed bar; removed fixed 500-pip fallback (no ATR → no trade); removed min-lot-clamping `CalcLotSize`/`NormalizeVolume`; `RecordClosedTrade` records real net P&L.

**`ICT_SafetyGuard.mqh`:** daily cap = 2% of start-of-day equity (persisted); loss = worse of account equity drawdown and EA realized+floating; `RemainingDailyBudget()` feeds the sizer.

**Tests:** `tests/run_tests.sh` (1,426 checks + 300,000 random cases, 0 violations). `tests/mql5/ICT_PositionSizer_Tests.mq5` prints the live broker spec and sample sizings (read-only).

## [v1.03] — 2026-11-29
### P0 — Compilation fixes + demo-only safety layer (strategy logic unchanged)

**Compilation** (MetaEditor build via Wine; logs in `docs/compile/`): baseline 105 errors / 5 warnings → 0 errors / 0 warnings.
- `ICT_RiskManager.mqh`, `ICT_KillZones.mqh`: removed stray backslash-escaped quotes (`\"` → `"`).
- `ICT_OrderBlocks.mqh`, `ICT_SignalGenerator.mqh`: pointer member access `->` → `.` (MQL5 syntax).
- `ICT_OrderBlocks.mqh`, `ICT_FairValueGap.mqh`, `ICT_LiquidityPools.mqh`: local reference variables (not allowed in MQL5) replaced by direct array indexing. Logic unchanged.
- `ICT_KillZones.mqh`: MQL4 `TimeMinute()` → `MqlDateTime`.
- `ICT_SignalGenerator.mqh`: added missing `RuleScore()` (10 points per passed rule, as documented).
- `ICT_LiquidityPools.mqh`: explicit `(double)` cast on `iVolume` (warning 43).
- `ICT_EA.mq5`: removed stray indicator `OnCalculate()` and MQL4 `#property strict`.

**Safety** (new `Include/ICT_SafetyGuard.mqh`):
- Demo-only: `OnInit` fails on REAL/CONTEST accounts; every order re-checks account mode. Strategy Tester allowed.
- `InpEnableDemoTrading=false` by default → signal-only mode; blocked orders are logged once per bar.
- Emergency kill switch: `InpEmergencyStop` input or terminal global variable `ICT_EA_KILL` > 0 → closes this EA's positions, blocks orders.
- Magic number (`InpMagic`) on all orders.
- Daily loss cap from broker deal history (profit+commission+swap+fee) + floating P&L vs start-of-day balance; breach closes EA positions and halts until next server day; halt persists across restarts.
- Trades/day counted from deal history (survives restarts).
- Symbol must exist on the server and match the chart symbol; contract spec printed at init.

**Not changed (pending P1/P2 approval):** position sizing, SL/TP, entry logic, sessions.

## [v1.02] — 2026-05-23
### Stress Test Optimization — ATR-Adaptive Stops

**Root Cause Identified:**
- XAUUSD H1 mean bar range: 2,849 pips
- Original SL=8 pips was 97% too tight
- Original TP=24 pips was 99% too tight
- Strategy hit breakeven but not profiting


- Stress test results on 2Y XAUUSD H1 data showed: 946 trades, 27.9% win rate, +137% return with ATR-adaptive stops

**Code Changes:**

`ICT_RiskManager.mqh`:
- Added `ComputeATRStops()` — calculates SL = 0.5x ATR(H1) for XAUUSD, fixed stops for NAS100/US30
- Added `GetStopLossPips()`, `GetTakeProfitPips()`, `GetATRValue()` accessors
- Added `CalcLotSizeATR()`, `CalcATRStopLoss()`, `CalcARRTakeProfit()` helpers
- ATR recomputed every `Refresh()` tick (adapts to market volatility)
- ATR fallback: if indicator unavailable, uses fixed values (XAUUSD: 500p, NAS100: 15p, US30: 20p)

`ICT_KillZones.mqh`:
- Added XAUUSD-specific session weights: London(0.8), NY_OPEN(1.3), LONDON_CLOSE(0.6), NY_CLOSE(1.5)
- Added `IsGoldHighConvictionSession()` — only fires during weight ≥ 1.3 sessions
- Added `GetWeightedSessionProbability()` — baseProb × xauusdWeight for gold
- Added `SetSymbol()` to enable gold mode at init
- Enhanced pip tracking per session for win rate analysis

`ICT_SignalGenerator.mqh`:
- Updated `BuyRule3()`/`SellRule3()` to use gold high-conviction filter
- Updated `BoostScore()` to use weighted kill zone probability (0-9 points for gold)
- Added `ATRStopBuffer()` — replaces fixed pip buffer with 0.5x ATR minimum
- Signal output now includes ATR pips in reason string
- Stops and TPs now use `CalcATRStopLoss()` and `CalcARRTakeProfit()` from risk manager

`ICT_EA.mq5`:
- Version bumped to 1.02
- Calls `g_kz.SetSymbol(ICT_Symbol)` in OnInit to activate gold mode
- Debug output includes ATR values and weighted kill zone probability

**Key Metrics (v1.02 — INVALID, see v1.05: produced by non-EA Python scripts):**
- Win rate: 27.9% (above 25% breakeven for 1:3 R:R)
- Expectancy: +$0.72/trade
- Starting capital: R500 → R1,186 (+137%)
- Best month: Jul 2025 +3,550%
- Worst month: May 2024 -1,000%

---

## [v1.01] — 2026-05-18
### Initial Production Build

Full MQL5 EA with all modules complete:
- MarketStructure, OrderBlocks, FairValueGap, LiquidityPools
- KillZones, PDArray, RiskManager, SignalGenerator
- Main EA shell with trade execution, daily loss cap, session tracking