# P3 Pre-registration — strategy improvements (written BEFORE any P3 variant was run)

Date: 2026-11-30. Branch `p3-strategy-research`. Baseline = P2 (`P2-complete`).

## Data split
- **In-sample (design): 2018–2021.** All diagnostics and hypothesis selection use these years only.
- **Out-of-sample (holdout): 2022–2025.** Each final candidate is run on these years **once**.
- Disclosure: P2's full-period result (including 2022–2025) was already seen in P2. No P3 variant has been
  run on any period at the time of writing.
- Data: HistData XAUUSD **M1 bars** (BID), not ticks. Same execution model as P2 (`tests/cpp/backtest_smc.cpp`).

## Diagnosis (in-sample, P2 baseline, n = 32)
- Median structural stop $2.13 (min $0.60). Round-trip cost ≈ $0.92/oz (spread 0.25 + 2×0.30 slippage +
  $7/lot commission) ⇒ median cost **0.43 R**. A 3R winner nets ≈ 2.1 R.
- Entry vs OB edge ≈ 0 R (entry timing is not the problem).
- 8/26 losers stopped within 15 min; 10/26 losers first reached +1R; only 19% of trades reach 3R.
- Root cause: M5 sweep stops are small relative to a fixed per-trade cost. The sample is also thin (8/yr).

## Hypotheses (one structural change each; parameters fixed here, no sweeps)
| ID | Change | Rationale | Fixed value |
|---|---|---|---|
| H1 | Cost-ratio filter: skip a setup if round-trip cost > 0.20 R | caps cost drag at a fifth of risk | 0.20 |
| H2 | Same rules one timeframe up: M15 execution, H1 + H4 alignment, bar counts unchanged | stops scale with timeframe volatility; cost is fixed in $ | tf = M15 |
| H3 | Take profit 2R instead of 3R | only 19% reach 3R; lower target trades payoff for hit rate | rr = 2 |
| H4 | Session liquidity: pools = previous-day high/low and the Asian range (19:00–00:00 NY) instead of M5 fractals | standard ICT "Judas swing"; larger, well-defined pools | — |
| H5 | Limit entry at the OB near edge, placed when the MSS confirms | removes market-entry slippage (≈ 0.30 $/oz) | — |

Combinations: only of hypotheses that individually improve in-sample avg net R over baseline, max 2 combined
candidates. Total configurations evaluated are reported (multiple-testing disclosure).

## Acceptance criteria — a strategy is recommended only if ALL hold (default, conservative costs)
1. Out-of-sample 2022–2025: avg net R > 0 **and** profit factor ≥ 1.20.
2. Full 2018–2025: bootstrap 95% CI lower bound of mean net R > 0.
3. Sample: ≥ 100 trades in 2018–2025.
4. Positive net R in ≥ 5 of 8 calendar years.
5. Full period still positive avg net R at 1.5× costs.
6. Max drawdown ≤ 20% at 1% risk.
7. In-sample and out-of-sample avg net R both > 0.

If no candidate passes, the report says so and no strategy is recommended. The EA defaults stay as they are
and order execution stays disabled.
