# ICT-MT5 — Automated ICT Smart Money Concepts EA

> **Author:** Malibongwe Ndhlovu
> **Supervisor:** Malibongwe Ndhlovu
> **Execution:** MetaTrader 5 / MQL5
> **Target Markets:** XAUUSD, NAS100, US30
> **Risk Model:** 1% per trade, 2% daily loss cap

## Overview

ICT-MT5 is a modular Expert Advisor that converts ICT / Smart Money Concepts into a rule-based MQL5 trading engine for MetaTrader 5. The project is built to be readable, testable, . Just structure, rules, and risk control.

The EA combines:
- market structure detection
- order block detection
- fair value gap detection
- liquidity pool and sweep tracking
- kill zone timing filters
- premium / discount analysis
- fixed risk management
- a single signal aggregator

## Repository Layout

```text
ICT-MT5/
├── Experts/
│   └── ICT_EA.mq5
├── Include/
│   ├── ICT_MarketStructure.mqh
│   ├── ICT_OrderBlocks.mqh
│   ├── ICT_FairValueGap.mqh
│   ├── ICT_LiquidityPools.mqh
│   ├── ICT_KillZones.mqh
│   ├── ICT_PDArray.mqh
│   ├── ICT_RiskManager.mqh
│   ├── ICT_SignalGenerator.mqh
│   ├── ICT_SafetyGuard.mqh        (P0)
│   ├── ICT_PositionSizer.mqh      (P1)
│   └── ICT_Compat.mqh             (P2)
├── tests/
│   ├── run_tests.sh               (clang++ unit tests of the same .mqh files)
│   ├── run_backtest.sh            (real-data backtest of the EA engine)
│   └── data/fetch_histdata.sh
├── docs/
│   ├── backtest_real/             (P2 results)
│   ├── legacy_backtests/          (pre-P2, invalid)
│   ├── BACKTEST_GUIDE.md
│   └── ICT_METHODOLOGY.md
└── README.md
```

## Module Summary

Since v1.05 (P2) every SMC rule is a pure function inside its module, compiled both by MetaEditor and by clang++
for tests and backtests. Closed bars only.

| Module | Purpose |
|---|---|
| `ICT_MarketStructure.mqh` | Close-based fractal structure (BOS / CHoCH); `MS_Aligned` = H1 + M15 in trade direction. |
| `ICT_OrderBlocks.mqh` | OB = last opposing candle before displacement; invalid only when a close goes beyond its far edge. |
| `ICT_FairValueGap.mqh` | 3-candle FVG; `FVG_InLeg` confirms displacement. |
| `ICT_LiquidityPools.mqh` | Confirmed swing pools; sweep = wick beyond an intact pool + close back inside. |
| `ICT_KillZones.mqh` | DST-aware New York time from the server clock (IC Markets NY+7 or fixed UTC); session windows. |
| `ICT_SignalGenerator.mqh` | `SMC_Evaluate`: sweep → MSS → OB retest → discount/premium → H1/M15 → kill zone; structural SL, 3R TP. |
| `ICT_RiskManager.mqh` | Consecutive-loss halt, ATR helper, trade history. |
| `ICT_PositionSizer.mqh` | 1% sizing from the broker contract spec incl. spread, slippage, commission. |
| `ICT_SafetyGuard.mqh` | Demo-only gate, signal-only default, kill switch, 2% daily cap, trades/day. |
| `ICT_PDArray.mqh` | Legacy, not compiled into the EA since P2. |
| `ICT_EA.mq5` | Evaluates once per closed M5 bar and routes signals through the safety + sizing path. |

## Installation

1. Clone the repository.
   ```bash
   git clone https://github.com/MB-Ndhlovu/ICT-MT5.git
   ```
2. Copy the files into MetaTrader 5:
   - `.mqh` files into `MQL5/Include/`
   - `ICT_EA.mq5` into `MQL5/Experts/`
3. Restart MetaTrader 5.
4. Attach `ICT_EA` to an **XAUUSD M5** chart on a **demo** account (the EA refuses live accounts).
5. Default is **signal-only** (`InpEnableDemoTrading=false`). Follow `docs/DEMO_VALIDATION_P3.md`.
   Do not enable order sending: the P2 real-data backtest shows no edge (see below).

## Recommended Usage

- **XAUUSD:** M5, higher noise, wider stops
- **NAS100:** H1, cleaner structure, lower frequency
- **US30:** H1, similar behaviour to NAS100

Run the EA on a VPS or a stable terminal if you want consistent session coverage. Trading from a laptop like it is 2009 is a choice, not a strategy.

## Input Parameters

| Input | Default | Description |
|---|---:|---|
| `ICT_Symbol` | `XAUUSD` | Trading symbol used by the EA. |
| `ICT_ExecTf` | `PERIOD_M5` | Execution timeframe. |
| `InpEnableDemoTrading` | `false` | Order sending on DEMO accounts only; `false` = signal-only. EA refuses to load on live accounts. |
| `InpEmergencyStop` | `false` | Kill switch (also: terminal global variable `ICT_EA_KILL` = 1). |
| `InpMagic` | `20261129` | Magic number for this EA's trades. |
| `ICT_RiskPercent` | `1.0` | Risk per trade, % of equity, including commission + slippage. Hard max 1.0. |
| `ICT_MaxDailyLoss` | `2.0` | Daily loss cap, % of start-of-day equity. Hard max 2.0. |
| `ICT_MaxTrades` | `3` | Maximum number of trades per day (1..3). |
| `InpCommissionPerLotSide` | `3.50` | Commission per lot per side, account currency (0 for Standard accounts). |
| `InpSlippagePoints` | `30` | Estimated adverse slippage per fill (points); also the order deviation. |
| `InpMaxSpreadPoints` | `50` | Trades are rejected when the spread is wider. |
| `InpServerTZ` | `SERVER_TZ_NY_PLUS7` | Server clock model (IC Markets = NY+7). Live clock is cross-checked. |
| `InpServerUtcOffset` | `0` | Only for `SERVER_TZ_FIXED_UTC`. |
| `ICT_UseLondonKZ` | `false` | London 03:00–05:00 NY. |
| `ICT_UseNYKZ` | `true` | NY open 07:00–10:00 and NY close 15:00–17:00 NY time. |
| `ICT_UseKillZoneOnly` | `true` | Hard session filter for entries. |
| `ICT_Lookback` | `5` | M5 fractal strength for liquidity pools. |
| `InpMSSLookback` | `2` | M5 fractal strength of the swing broken by the MSS. |
| `InpM15Lookback` / `InpH1Lookback` | `3` / `3` | Structure fractal strength on M15 / H1. |
| `InpRequireM15Align` | `true` | M15 must agree with H1 (H1 always required). |
| `InpPoolLookbackBars` | `288` | M5 bars searched for intact pools. |
| `InpMSSWindowBars` / `InpEntryExpiryBars` | `12` / `24` | Max bars sweep→MSS / MSS→retest. |
| `InpRequireFVG` | `true` | Displacement must leave an FVG. |
| `InpSLBufferATR` | `0.10` | SL beyond the sweep extreme, × ATR14(M5). |
| `InpMinStopATR` / `InpMaxStopATR` | `0.5` / `4.0` | Allowed stop range, × ATR. |
| `ICT_DebugMode` | `true` | Prints diagnostic status to the terminal. |

## Backtesting Workflow

**Genuine-data backtest of the EA engine (P2):**

```bash
tests/data/fetch_histdata.sh 2018 2019 2020 2021 2022 2023 2024 2025   # HistData XAUUSD M1
tests/run_backtest.sh                                                   # -> docs/backtest_real/SUMMARY.md
```

Result with EA defaults, XAUUSD 2018–2025: **51 trades, 21.6% win rate, PF 0.58, −16.1 R, max DD 16.3%.**
Gross of costs, PF is 1.05. The strategy has **no demonstrated edge**. Earlier figures (+137%, R500 → R1,186)
came from invalid scripts, now in `docs/legacy_backtests/`.

**P3 research (pre-registered, `docs/P3_RESULTS.md`):** five structural changes and two combinations were tested
in-sample (2018–2021) and on a holdout (2022–2025). None passed. With no costs the unfiltered core pattern
has no edge: 712 trades, −0.04 R, 95% CI [−0.17, +0.08]. **No strategy is recommended.**

Demo validation (signal-only, IC Markets SC) is described in `docs/DEMO_VALIDATION_P3.md`. MT5 Strategy Tester
("every tick based on real ticks" on the IC Markets feed) remains the broker-specific check.

## Roadmap

- [x] Modular ICT detection engine
- [x] Risk-controlled EA shell
- [x] Session and liquidity logic
- [x] Portfolio-ready documentation
- [x] Backtest guide and methodology notes
- [ ] Visual chart annotations for structure, OBs, FVGs, and liquidity
- [ ] Multi-symbol optimisation presets
- [ ] Walk-forward testing report template
- [ ] Live trading journal export
- [ ] Performance dashboard for results review

## Disclaimer

This project is for educational and portfolio purposes only. It is not financial advice. Backtest thoroughly before any live deployment.
