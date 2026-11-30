# P3 Results — why the strategy loses, what was tried, and the verdict

Branch `p3-strategy-research`, baseline tag `P2-complete`. Method and pass/fail criteria were fixed in
`docs/P3_PREREGISTRATION.md` (commit `252ef2b`) **before** any variant was run.

**Verdict: no strategy is recommended.** No candidate met the pre-registered criteria. The core
sweep → MSS → OB-retest entry shows **no edge on XAUUSD M5 even before costs** (712 trades, −0.04 R, 95% CI
[−0.17, +0.08]). The EA defaults stay at P2 (v1.05 logic) and order execution stays disabled.

## Test framework
- Data: HistData XAUUSD **M1 bars** (BID), 2018–2025. These are bars, not ticks. The timezone was verified
  against Yahoo UTC data.
- Engine and sizing: the EA's own `SMC_Evaluate` and `ICT_PositionSizer`, compiled from the same `.mqh` files.
- Execution: next-bar market entry (or a limit for H5). Spread $0.25, slippage $0.30 per fill, commission
  $3.50/lot/side. SL/TP walked on M1, SL first when one bar touches both. 1% risk, 2% daily cap, 3 trades/day,
  one position at a time.
- Harness: `tests/cpp/backtest_research.cpp`. It reproduces P2 exactly (51 trades, −16.1 R).
  Configurations: `tests/research/p3_configs.txt`. Runner: `tests/run_research.sh`.
- Statistics: bootstrap 95% CI of mean net R (10,000 resamples, fixed seed).

## 1. Why P2 loses after costs (in-sample diagnosis, 2018–2021)
| Finding | Value |
|---|---|
| Median structural stop | $2.13 (min $0.60) |
| Round-trip cost | ≈ $0.92/oz ⇒ median **0.43 R** per trade |
| Net value of a 3R winner | ≈ 2.1 R |
| Entry vs OB edge | −0.01 R (entry timing is not the cause) |
| Losers stopped within 15 min | 8 of 26 |
| Trades reaching 3R | 19% (break-even after costs ≈ 27%) |

Cost is a fixed number of dollars per ounce. The stop is a small M5 swing distance. So costs take a large,
fixed share of risk. More importantly, section 3 shows the entry has no gross edge to pay those costs from.

## 2. Hypotheses (pre-registered), holdout and full-period results
See `docs/backtest_real/p3/P3_RESULTS_TABLE.md` for every row (in-sample, OOS, full, 1.5× cost).

| ID | Change | IS avg R (n) | OOS avg R (n) | Full avg R (n) | Full PF | Full max DD |
|---|---|---:|---:|---:|---:|---:|
| P2 | baseline | −0.40 (32) | −0.17 (19) | −0.32 (51) | 0.58 | 16.3% |
| H1 | skip if cost > 0.20 R | +0.79 (4) | +0.17 (3) | +0.53 (7) | 1.91 | 1.9% |
| H2 | same rules on M15, H1+H4 alignment | −0.55 (8) | −0.20 (9) | −0.36 (17) | 0.54 | 6.2% |
| H3 | TP 2R | −0.25 (32) | −0.36 (19) | −0.29 (51) | 0.57 | 14.4% |
| H4 | session pools (PDH/PDL, Asian range) | +1.87 (1) | −0.98 (1) | +0.46 (2) | 1.91 | 1.0% |
| H5 | limit entry at OB edge | −0.08 (16) | −0.35 (24) | −0.24 (40) | 0.64 | 9.8% |
| C1 | H5 + H3 | −0.15 (16) | −0.26 (24) | −0.22 (40) | 0.63 | 10.7% |
| C2 | H5 + H3 + H1 | +1.71 (1) | −0.02 (3) | +0.39 (4) | 1.82 | 1.9% |

Acceptance (all must hold): OOS avg R > 0 and PF ≥ 1.2; full-period CI lower bound > 0; ≥ 100 trades;
≥ 5/8 positive years; positive at 1.5× cost; DD ≤ 20%; IS and OOS both > 0.
**No candidate passes.** The only positive full-period rows (H1, H4, C2) have **2–7 trades in 8 years**.
Their CIs span roughly −1 R to +2 R; that is noise. H1 at 1.5× cost has zero trades.
H5 was the best in-sample candidate with a real sample. It degraded out-of-sample (−0.08 → −0.35 R),
which is the typical signature of selecting on noise.

Multiple-testing disclosure: 8 configurations × (IS, OOS, full, 1.5× cost) + 4 diagnostics = 36 runs.

## 3. Power diagnostic — does the core pattern have any edge?
Filters removed (no H1/M15 alignment, no kill zone), so the sample is large enough to answer the question:

| Unfiltered pattern 2018–2025 | Trades | Win % | Avg R | 95% CI | PF |
|---|---:|---:|---:|---|---:|
| No costs, 3R | 712 | 23.9 | −0.044 | [−0.167, +0.083] | 0.94 |
| No costs, 1R | 720 | 49.4 | −0.011 | [−0.085, +0.061] | 0.97 |
| No costs, + H1 alignment | 363 | 21.8 | −0.127 | [−0.290, +0.046] | 0.83 |
| Default costs, 3R | 626 | 19.5 | −0.391 | [−0.476, −0.304] | 0.47 |

At 1R with zero costs the win rate is 49.4%. As implemented on M5 gold, the entry is statistically
indistinguishable from a random entry, and H1 alignment does not add information. A filter cannot create
an edge that the underlying entry lacks. A filtered subset of about 50 trades that looks profitable is
sampling noise.

## 4. What this does and does not show
- It shows that this rule set (fractal or session sweep → M5 MSS with FVG → OB first retest, structural
  stop, fixed R target, NY sessions) has no detectable edge on XAUUSD 2018–2025 with realistic costs.
- It does not prove that every SMC/ICT idea fails. Other definitions (different timeframe stack,
  discretionary context, news filters, time-based exits) are untested. Each would be a new hypothesis and
  needs its own pre-registration and holdout. The 2022–2025 holdout has now been used once by P3, so new
  work should treat it as partially seen.
- Data limits: BID-only HistData feed with a fixed spread, no swap. The IC Markets feed can be tested
  directly with `Scripts/ICT_ExportBars.mq5`; the harness reads that format, including real spreads.

## 5. Engine changes kept (all default OFF, EA behaviour identical to v1.05)
`poolMode` (session pools), `entryMode` (limit at MSS), `requireH1` (research only). They are unit-tested
(`tests/run_tests.sh`, 112 SMC checks) so the research is reproducible. The EA does not expose them.
