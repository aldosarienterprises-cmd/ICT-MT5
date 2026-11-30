# P1 Demo Validation — IC Markets XAUUSD (signal-only)

> **P2 addendum (v1.05, branch `p2-smc-logic`).** The procedure is unchanged, with these differences:
> - Copy **11** include files (adds `ICT_Compat.mqh`). `ICT_PDArray.mqh` is copied but no longer compiled in.
> - Inputs `ICT_MinConfidence` and `ICT_UseHigherTFFilter` are gone. Keep `InpServerTZ=SERVER_TZ_NY_PLUS7`.
> - New init lines: `[ICT_EA] P2 model: ...` and `[ICT_EA] CLOCK OK: server-UTC actual=+2.00h expected=+2.00h (model=NY+7)`.
>   **If you see `CLOCK MISMATCH`, report it.** It means IC Markets' server time differs from the NY+7 model, and
>   signals are blocked until it is fixed.
> - Status lines are printed once per closed M5 bar inside a kill zone, or when a setup completes:
>   `[ICT_EA] bar=... NY=... kz=NY_OPEN(allowed) signal=... | <reason>`.
> - `SIZING` lines: the stop sits beyond the sweep (not ATR-based), so `tp − entry ≈ 3 × (entry − sl)` still holds.
>   Expect few signals: about 6 per year in the 2018–2025 backtest.

**Build:** v1.04, commit `3aacddd`, tag `P1-complete`, branch `p1-risk-execution`
**Mode:** signal-only. `InpEnableDemoTrading=false`. No orders are sent at any step.
**Rollback points:** `P1-complete` (3aacddd) → `P0-complete` (d168d16) → `pre-P0-backup` (e1d1a80) + folder `~/Documents/ICT-MT5-backup-pre-P0-20261129/`

---

## 0. Safety pre-check (do this before attaching anything)

This terminal has a cached **live** server (`Exness-MT5Real3`) and may log into it automatically on launch.

1. Open MetaTrader 5. Look at the bottom-right connection status and **Navigator → Accounts**.
2. If it is logged into any account that is not an IC Markets **demo**, log out or switch first (step 1).
3. Turn the toolbar **Algo Trading** button **OFF** (grey) for the whole validation. The EA runs and logs normally; trade functions are additionally blocked by the terminal.

The EA itself refuses to start on a REAL/CONTEST account (`INIT_FAILED`), but do not rely on that alone.

## 1. Open / log into an IC Markets demo

1. **File → Open an Account** → search `IC Markets` → choose a server whose name ends in **`-Demo`** (e.g. `ICMarketsSC-Demo`).
2. Choose **Open a demo account**. Account type: pick the one you will use later (Raw Spread = commission; Standard = no commission). Currency **USD**. Deposit **$10,000** (below ~$2,100 every trade is rejected by the 1% rule; see P1 report).
3. Confirm the title bar / Navigator shows the IC Markets **demo** server.
4. **Market Watch** → right-click → Symbols → make sure `XAUUSD` is shown. Note the exact name (some account types use a suffix).

## 2. Copy the files into the MT5 data folder

The active data folder for this Mac install is (portable mode):

```
~/Library/Application Support/net.metaquotes.wine.metatrader5/drive_c/Program Files/MetaTrader 5/MQL5
```

Confirm in MT5: **File → Open Data Folder** should open the folder that contains this `MQL5` directory.
It currently contains **no** `ICT_*` files, so nothing will be overwritten.

Run in Terminal (or in Claude Code with a leading `!`):

```bash
MT5="$HOME/Library/Application Support/net.metaquotes.wine.metatrader5/drive_c/Program Files/MetaTrader 5/MQL5"
REPO="$HOME/Documents/ICT-MT5"
git -C "$REPO" checkout p1-risk-execution && git -C "$REPO" status --short    # expect: no output (clean)
cp "$REPO/Experts/ICT_EA.mq5"                        "$MT5/Experts/"
cp "$REPO"/Include/ICT_*.mqh                         "$MT5/Include/"
cp "$REPO/tests/mql5/ICT_PositionSizer_Tests.mq5"    "$MT5/Scripts/"
ls "$MT5/Experts/ICT_EA.mq5" "$MT5/Scripts/ICT_PositionSizer_Tests.mq5" "$MT5"/Include/ICT_*.mqh
```

Expected: 1 EA, 1 script, **10** include files (`ICT_FairValueGap, ICT_KillZones, ICT_LiquidityPools, ICT_MarketStructure, ICT_OrderBlocks, ICT_PDArray, ICT_PositionSizer, ICT_RiskManager, ICT_SafetyGuard, ICT_SignalGenerator`).

## 3. Compile inside your terminal

1. MT5 → **Tools → MetaQuotes Language Editor** (F4).
2. Open `Experts/ICT_EA.mq5` → **Compile** (F7). Expected: `0 errors, 0 warnings`.
3. Open `Scripts/ICT_PositionSizer_Tests.mq5` → **Compile**. Expected: `0 errors, 0 warnings`.
4. Back in MT5: Navigator → right-click **Expert Advisors** and **Scripts** → Refresh.

## 4. Verify the XAUUSD contract specification (live, from IC Markets)

**4a. Terminal spec window:** Market Watch → right-click `XAUUSD` → **Specification**. Record:

| Field | Expected (assumed in unit tests) | Your value |
|---|---|---|
| Digits | 2 | |
| Contract size | 100 | |
| Tick size | 0.01 | |
| Tick value | 1 (USD account) | |
| Minimal volume | 0.01 | |
| Volume step | 0.01 | |
| Maximal volume | (record) | |
| Stops level | (record, expect 0) | |
| Filling | (record) | |
| Commission (if shown) | Raw: per-lot; Standard: none | |

**4b. Script (read-only, sends nothing):**
1. Open an `XAUUSD` chart, any timeframe.
2. Drag **ICT_PositionSizer_Tests** from Navigator → Scripts onto the chart.
3. Inputs: `InpSymbol` = the exact symbol name from step 1; `InpCommissionPerLotSide` = 3.50 (Raw) or 0 (Standard); `InpSlippagePoints` = 30. OK.
4. **Toolbox → Experts** tab shows:
   ```
   === XAUUSD live specification (...) ===
   digits=2 point=0.01 tickSize=0.01 tickValueLoss=1.0 contract=100.0
   volMin=0.01 volMax=... volStep=0.01 volLimit=... stopsLevel=... freezeLevel=... fillingMode=... sameCurrency=true
   equity  10000 stop $ 20.00 -> OK       lots=0.04 lossPerLot=2067.00 worstCase=82.68 (0.8268%)
   ...
   === done (no orders sent) ===
   ```
   **Pass:** values match the table, every `worstCase` ≤ 1.0000%, and `$20 / $10,000` gives `lots=0.04` (with commission 3.50 and slippage 30).
   If `sameCurrency=true` and `tickValueLoss` ≠ `contract × tickSize`, every trade will be rejected with `SPEC_INCONSISTENT`; report it.

**4c. Commission:** after you know your account type, confirm the commission per lot per side on IC Markets' site or in a demo trade statement later. Set `InpCommissionPerLotSide` accordingly.

## 5. Attach the EA in signal-only mode

1. Open an **XAUUSD M5** chart (the EA refuses if the chart symbol ≠ `ICT_Symbol`).
2. Drag **ICT_EA** onto the chart.
3. **Common** tab: leave **Allow Algo Trading unchecked**.
4. **Inputs** tab — verify exactly:

   | Input | Value |
   |---|---|
   | InpEnableDemoTrading | **false** |
   | InpEmergencyStop | false |
   | InpMagic | 20261129 |
   | ICT_Symbol | exact XAUUSD name from step 1 |
   | ICT_ExecTf | M5 |
   | ICT_RiskPercent | 1.0 |
   | ICT_MaxDailyLoss | 2.0 |
   | ICT_MaxTrades | 3 |
   | InpCommissionPerLotSide | 3.50 (Raw) / 0 (Standard) |
   | InpSlippagePoints | 30 |
   | InpMaxSpreadPoints | 50 |
   | ICT_DebugMode | true |

5. Expected **Experts** log on attach:
   ```
   [ICT_SAFETY] account mode=DEMO | trading=DISABLED (signal-only) | magic=20261129 | maxDailyLoss=2.00% | maxTrades/day=3
   [ICT_SAFETY] XAUUSD spec: digits=2 point=0.01 contract=100.00 tickSize=0.01 tickValue=1.0000 minLot=0.01 lotStep=0.01 stopsLevel=...
   [ICT_SAFETY] day-start equity set to 10000.00
   ```
   **FAIL / stop immediately** if you see `account mode=` anything other than `DEMO`, or `trading=ENABLED`.

## 6. Observe during kill zones (signal-only)

The current (unchanged) strategy only evaluates gold inside **NY 07:00–10:00** and **NY 15:00–17:00** (New York time; UTC−5 until DST resumes in March). The market is closed on weekends; no ticks = no log output.

Log lines to look for:

| Line | Meaning |
|---|---|
| `[ICT_EA] bias=... atrReady=true ...` | gates passed; `atrReady=false` means the H1 ATR history is still loading |
| `[ICT_EA] SIZING BUY entry=... sl=... tp=... lossPerLot=... lots=... worstCase=... (x.xxx% of equity ...)` | full sizing breakdown for a signal |
| `[ICT_EA] ORDER BLOCKED (trading disabled (signal-only mode)) \| would ...` | **expected** — proves the order gate works |
| `[ICT_EA] TRADE REJECTED: sizer: ...` / `spread ... > max` | a risk/spec rule rejected the trade (expected sometimes) |

**Pass criteria for every SIZING line:** `worstCase %` ≤ 1.000; `sl`/`tp` on the correct side; `tp − entry ≈ 3 × (entry − sl)`; lots a multiple of 0.01. Recompute one by hand: `lots × [(|entry−sl| + 0.60) × 100 + 7]` ≈ `worstCase`.

There must be **no** `Trade opened`, `OrderSend`, or `OrderCheck` lines in this phase.

## 7. Safety-control tests (no orders involved)

1. **Kill switch:** **Tools → Global Variables** (F3) → Add → name `ICT_EA_KILL`, value `1`. On the next tick the log shows `EMERGENCY STOP active (input=false, GV ICT_EA_KILL=true)`. Then delete the variable (or set 0).
2. **Input guard:** re-open EA properties, set `ICT_RiskPercent = 1.5` → EA is removed with `REFUSED: ICT_RiskPercent must be in (0, 1.0]`. Restore 1.0 and re-attach.
3. **Symbol guard:** attach the EA to a non-XAUUSD chart (e.g. EURUSD) → `REFUSED: EA symbol 'XAUUSD' must match the chart symbol`.
4. **Do not** test the demo-only guard on a live account. It is verified by code review only.

## 8. Report back

After at least one full NY kill zone, tell Claude. Logs are read directly (read-only) from:
`.../MetaTrader 5/MQL5/Logs/YYYYMMDD.log` (EA/script output) and `.../MetaTrader 5/logs/YYYYMMDD.log` (terminal).
Also provide the spec table from step 4a.

## Overall pass criteria (P1 demo validation)

- [ ] Logged into IC Markets **demo**; Algo Trading off
- [ ] EA + script compile 0/0 in your MetaEditor
- [ ] Live spec matches assumptions (or differences reported)
- [ ] Init log shows `DEMO` and `DISABLED (signal-only)`
- [ ] Every SIZING line ≤ 1.000% worst case, correct SL/TP sides, 3R TP
- [ ] Only `ORDER BLOCKED` / `TRADE REJECTED` — never `Trade opened`
- [ ] Kill switch, input guard and symbol guard behave as above

Enabling demo order execution (`InpEnableDemoTrading=true`) is a separate step that requires explicit approval.
