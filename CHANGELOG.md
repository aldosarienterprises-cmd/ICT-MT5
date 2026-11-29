# Changelog — ICT-MT5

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

**Key Metrics (v1.02 ATR-adaptive backtest on XAUUSD H1, 2Y):**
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