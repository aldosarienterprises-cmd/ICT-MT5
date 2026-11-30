# Checkpoint — 2026-11-30 (resume here)

**Branch:** `p3-strategy-research` (backed up to the fork `aldosarienterprises-cmd/ICT-MT5`). **EA:** ICT_EA v1.06.
**Safety state:** signal-only (`InpEnableDemoTrading=false`), demo-only gate, kill switch, 1% risk / 2% daily cap /
3 trades/day. **Unchanged since P1.** Strategy logic = v1.05 (P2). **No strategy is recommended for trading.**

## 1. Completed work
| Phase | Tag / commit | Result |
|---|---|---|
| P0 compile + safety | `P0-complete` | 105 errors → 0/0; demo-only, signal-only default, kill switch, daily cap |
| P1 risk + execution | `P1-complete` | Spec-based 1% sizing incl. spread/slippage/commission; equity daily cap; duplicate prevention |
| P2 SMC logic | `P2-complete` (branch `p2-smc-logic`) | OB invalidation fixed, mandatory sweep, H1/M15/M5 alignment, DST-aware sessions, pure `SMC_Evaluate`; real-data backtest harness |
| P3 research | `462462f` | Pre-registered (`docs/P3_PREREGISTRATION.md`); 36 configs; **none passes**; core pattern has no gross edge (`docs/P3_RESULTS.md`) |
| P3 tooling | `462462f`, `1f0b737` | Signal journal, IC Markets checks, bar export script, preset, signal-only validation + tester docs |

Rollback points: tags `pre-P0-backup`, `P0-complete`, `P1-complete`, `pre-P2`, `P2-complete`, `checkpoint-2026-11-30`;
folders `~/Documents/ICT-MT5-backup-pre-P0-20261129`, `-pre-P2-20261130`, `-P2-complete-20261130`.

## 2. Evidence (all reproducible)
- Unit tests `tests/run_tests.sh`: sizer 1,426 / 0 failed; SMC 112 / 0 failed.
- MetaEditor: EA, `ICT_ExportBars`, `ICT_PositionSizer_Tests` → **0 errors, 0 warnings** (staging and live terminal).
- Real-data backtest (HistData XAUUSD M1 2018–2025, EA's own engine + sizer, IC Markets Raw costs):
  P2 defaults **51 trades, −0.32 R/trade, PF 0.58, max DD 16.3%**. At 1.5× cost: −0.51 R, PF 0.37.
  Unfiltered pattern with no costs: 712 trades, −0.044 R, 95% CI [−0.17, +0.08]. Details: `docs/P3_RESULTS.md`,
  `docs/backtest_real/p3/P3_RESULTS_TABLE.md`.

## 3. MT5 deployment status (IC Markets SC demo, Mac/Wine, portable terminal)
| Item | Status |
|---|---|
| Account | `ICMarketsSC-Demo`, **Raw**, USD, hedging, leverage 1:1000, equity 10,000. Company "Raw Trading Ltd". Opened via the IC Markets website (in-terminal opening fails) |
| Files in `MQL5/` | EA, 11 `ICT_*.mqh`, 2 scripts, `Presets/ICT_EA_ICMarketsSC_signal_only.set`. **Byte-identical to repo** |
| Compile in terminal | All three programs **0/0** in MetaEditor (12:14 / 12:26). `.ex5` present |
| EA running | Attached 12:22 and re-initialised 12:26 after a terminal restart (Deinit reason 9). Chart **XAUUSD M1** (see §5) |
| Init log | `account mode=DEMO \| trading=DISABLED (signal-only)` ✓ |
| Contract spec (live) | digits 2, contract 100, tick 0.01, tick value 1.0, min lot 0.01, step 0.01, stops level 0 ✓ matches unit-test assumptions |
| Clock model | `CLOCK OK: server-UTC actual=+2.00h expected=+2.00h (model=NY+7)` ✓. **NY+7 now verified live** |
| Journal | `MQL5/Files/ICT_signals_ICMarketsSC-Demo_20261129.csv`: header only (no setup completed yet; expected) |
| Local history | XAUUSD M1 2026 only, ticks Nov 2026 only (tester will download more) |

## 4. Validation progress (`docs/DEMO_VALIDATION_P3.md`)
| Step | Status |
|---|---|
| 0 Safety pre-check / 1 Account | ✅ |
| 2 Copy + compile | ✅ |
| 3 Contract-spec script (`ICT_PositionSizer_Tests`) | ⏳ compiled, **not yet run** (EA init log already confirms the spec) |
| 4 Attach signal-only | ✅ running (on an M1 chart, see §5) |
| 4b Strategy Tester signal-only (Option A) | ⏳ not started |
| 5 ≥ 2 trading weeks of journal | ⏳ started 2026-11-30 |
| 6 Parity (export bars → harness → compare) | ⏳ |
| 7 Safety-control tests | ⏳ |

## 5. Open items / flags
1. **Chart timeframe:** the EA is on an XAUUSD **M1** chart. It still evaluates M5 bars (`ICT_ExecTf=M5`), so logic is
   unaffected, but the procedure says M5. Re-attach on M5 at the next convenient time (no input changes).
2. **Expect very few signals** (about 6 per year). Two weeks may show 0 `SIGNAL` rows; `FILTERED` rows are about 4 per week.
3. **No edge.** The validation checks plumbing only. Order execution must stay disabled. Any new strategy idea
   needs its own pre-registration; the 2022–2025 holdout is now partially seen.
4. Tester real-tick depth on IC Markets is unknown until the first tester run.
5. Doc `DEMO_VALIDATION_P1.md` is historical; use `DEMO_VALIDATION_P3.md`.

## 6. Exact next steps (when resuming)
1. In MT5: move the EA to an **XAUUSD M5** chart (load the preset; Algo Trading stays **off**). Confirm the init log
   again shows `DEMO`, `DISABLED (signal-only)`, `CLOCK OK`.
2. Run `ICT_PositionSizer_Tests` on XAUUSD (commission 3.50, slippage 30). Pass: `$20 / $10,000 → lots=0.04`,
   every worst case ≤ 1.000%.
3. Strategy Tester per §4b: `ICT_EA`, XAUUSD, M5, real ticks, 2026-01-01 → latest, 10,000 USD, optimisation
   **disabled**, preset loaded, `InpEnableDemoTrading=false`. Expect **0 trades**. Collect the tester log and
   `Tester/Agent-*/MQL5/Files/ICT_signals_*.csv`.
4. Run `ICT_ExportBars` over the same range. Then ask Claude to run the parity check (harness on the export
   vs the tester journal).
5. Leave the live-chart EA running signal-only for at least 2 trading weeks. Then ask Claude to audit the journal (§5 checks).
6. Safety-control tests (§7 of the procedure).
7. Decision point afterwards: plumbing sign-off only. No order execution without a strategy that passes the P3
   acceptance criteria.
