# STAGE Audit — Funds Page + Charity + Debt + Event Funds + Expenses

Auditor: funds workstream. Base: `582b601` (live TestFlight build 136), branch `audit/funds`.
Date: Dec 1, 2026. Test household: Proof Household 2 (`3e9a0dc6-7c45-436b-8fcc-cd5d3a21fe55`).
Live household `647d1f23-606f-43af-92e5-1de2f1f34377`: read-only (`fund_shortfall_cents` only); nothing written.

Files audited (mine): `Funds/FundsView.swift`, `Funds/FundsViewModel.swift`,
`Funds/CharityIncomeForm.swift`, `Funds/FundsForms.swift`, `Funds/FundsRulesView.swift`,
`Funds/FundsShared.swift`, `Funds/ExpensesViews.swift`, `Funds/TemporaryAllowanceView.swift`.
Read-only cross-checks (not edited): `HomeView.swift` (event-fund auto-show),
`Transactions/TransactionActionsSheet.swift` + `TransactionsViewModel.swift` (tagging + fund requests),
`Transactions/TransactionFormatting.swift`, `Transactions/TransactionRowView.swift`,
`OnBudgetKit` models/RPCs, `supabase/*.sql`, `supabase/functions/week-close/index.ts`,
`supabase/functions/compute-week/index.ts`, `supabase/functions/_shared/engine.mjs`.

## Verdict

The Funds area is largely sound: the all-cards-ready gate, the charity accrual invariant,
the debt rule math, event-fund tagging + week math, and the expense editor all check out
against code and, where testable, live test-household data. Two high-severity findings
stand out, both cases where the code's own claims contradict live behaviour:

1. **The Extra Fund top-up shortfall-first split is still live server-side**, although the
   Nov 17 decision, the Add Money form, and memory all say it was removed.
2. **The fund-request queue is orphaned**: requests can be created (from a transaction's
   Actions sheet) but no admin can ever see, approve, or decline them — the Ask form has
   no entry point anywhere in the app.

Seven small clear bugs were fixed on this branch (see §4). Everything else below is a
finding with a proposal, not a unilateral change.

## 1. Test-household verification (Proof Household 2)

### 1.1 Event-fund tagging + week math — VERIFIED live

- Created test fund `AUDIT FUNDS TEST`, $50.00, lifetime (`a1f00000-…-000001`), and test
  charge `AUDIT FUNDS TEST`, $12.34, dated 2026-12-01, verified, kind `charge`
  (`a1f00000-…-000002`).
- Current-week (Nov 29–Dec 5) spending with the engine's own filter
  (`kind IN ('charge','fund_charge') AND excluded IS DISTINCT FROM true AND state <> 'reversed'
  AND event_fund_id IS NULL`): **11,534¢ before tagging → 10,300¢ after tagging**.
  Delta is exactly 1,234¢ — the tagged charge leaves weekly spending.
- Fund spent (client `EventFund.spentCents` mirror in SQL: tagged live charges minus
  linked refunds): **1,234¢**; cap 5,000¢ → left **3,766¢** (`max(0, 5000−1234)`).
- Charity untouched: the tagged row is kind `charge`; charity accrues only on income /
  kind `charity` rows, so no charity figure moves.
- **Cleanup verified**: both test rows deleted; re-count returns 0 rows. No other
  household rows were touched (other auditors' `AUDIT SCOPE TEST` /
  `AUDIT INCLUDES MARKETPLACE` rows were left alone).
- Code path behind it: `engine.mjs:252` (`if (t.event_fund_id != null) return 0`),
  `compute-week/index.ts:455`, `week-close/index.ts:504` (`!t.event_fund_id`),
  refund-back-to-fund via `linkedRefundSpendingPortionCents(…, purchase.event_fund_id != null)`
  (`week-close/index.ts:376`, `compute-week/index.ts:418`).

### 1.2 Charity accrual invariant — VERIFIED from code + live RPCs (no test rows exist)

- Proof Household 2 has **zero `charity_income` rows and no `charity_settings` row**, so
  there was no live charity data to recompute. The invariant was verified against the
  live function bodies and the client model instead:
  - `record_charity_income` (`supabase/r13-charity.sql:151`): rate = override ?? default ??
    1000 (10%); committed = `(amount × rate + 5000) / 10000` (half-up, bigint — no int4
    overflow above ~$21.5k); admin-only; date floor 2026-11-01. Client preview
    (`CharityIncomeForm.swift`) and model (`Models.swift:1374`) use the identical formula.
  - `correct_charity_income` (`r13-charity.sql:194`): `v_rate := coalesce(p_rate_bp,
    v_old.rate_bp)` — a correction re-derives at the **original** rate when no override is
    passed; append-only (old row marked `reversed`, replacement carries `replaces_id`).
    The client prefill also passes the original rate as the override, so both layers agree.
  - `set_charity_default_rate`: future-only by construction (only new rows read it);
    the rate editor's preview says so ("New incomes will commit X% — future incomes only").
  - Auto-accrue (`charity-auto-accrue.sql:34,57`): rate resolved once at accrual time and
    stored as the row's `rate_bp`; changing the default never rewrites old rows.
- All 25 RPCs this area calls exist live (count query returned 25/25):
  `record/correct/reverse_charity_income`, `record/reverse_charity_cash_gift`,
  `set_charity_default_rate`, `create/update/end/delete_event_fund`,
  `set_transaction_event_fund`, `pay_debt_from_fund`, `clear_debt`, `add_debt`, `set_debt`,
  `set_debt_repayment_rule`, `tag/create/update/remove_recurring_expense`,
  `confirm_fund_topup`, `allocate_fund`, `approve/decline/create_fund_request`, `add_fund_money`.

### 1.3 Debt — VERIFIED (rule + settings); week-close surplus-to-debt from code only

- Test household `debt_settings`: `percent / 2500 / 0` — the 25% default. Client
  `DebtRule.default` (`Models.swift:849`) and `DebtRule.paymentCents` (`min(D, rule, B)`)
  match the engine's `debtRulePayment` (`engine.mjs`, percent floors, fixed is the amount,
  off is zero; engine caps at debt and at base). `compute-week` also defaults to
  percent/2500 when the settings row is missing (`week-close/index.ts:296`).
- Test household has **no `week_closes` rows**, so the week-close surplus-to-debt step
  could not be exercised live. Code-verified (`week-close/index.ts:676–740`):
  `surplusToDebt = min(earnedSurplus, outgoingDebt)`; the close stores outgoing debt NET
  of the payment and the fund-bound remainder only; one idempotent `source='surplus'`
  `debt_payments` row per week (partial unique index, re-runs update instead of
  double-inserting); `debtPaymentsAfterClose` never subtracts `surplus` rows again
  (`engine.mjs:116`), so no double-count.
- Pay from Extra Fund / Clear / Add / Set: client paths match the RPC contracts
  (`pay_debt_from_fund` refuses over-debt, never silently partial; `clear_debt`
  partial clear writes off exactly the amount, audited, never below zero —
  `engine.mjs computePartialClear` mirrors `partial-debt-clear.sql`). All have
  confirmation + audit; Clear's confirm is red-destructive, Adjust's is blue.

### 1.4 Event funds — VERIFIED in code (create / tag both ways / auto-show / end / delete)

- Create: `createEventFund` inserts optimistically at index 0 so the fund appears at once
  (`FundsViewModel.swift:2038`); `ends_on` is computed server-side for days/week/month
  (`event_fund_ends_on`, `supabase/event-funds.sql:12` — days = start + days−1, week = +6,
  month = +1 month −1 day); `update_event_fund` recomputes `ends_on` on duration change.
- Tag both ways: `TransactionActionsSheet.swift:617–757` lists active funds plus a
  "Regular Spending" row when already tagged; `set_transaction_event_fund` (RPC) untags
  with a null fund id. Row label `· <FundName>` + gold amount (`TransactionRowView.swift:266`,
  `TransactionFormatting.swift:120–128`, gold = `DesignTokens.fundDeep`).
- Auto-show: Home loads active funds and renders `eventFundRows` (`HomeView.swift:2740`);
  Funds renders them below the four cards with their own `eventFundsReady` gate + retry on
  failure (never a false empty state).
- End vs delete: End is a status change — tagged purchases stay tagged/out of weekly
  spending, unspent cap disappears (`end_event_fund`, `event-funds.sql:260`). Delete untags
  first, then deletes (`delete_event_fund`, `:291`). Both confirms say so in plain language.
- **Recurring funding is NOT built** (see finding F-03): one-time cap + duration only.

### 1.5 Funds page load — VERIFIED in code (the 15s load itself is the Funds agent's)

- `refresh()` runs the four card loads + top-ups + weekly top-ups + calculator income in
  parallel; `cardsReady` flips once all have resolved (success or failure), so cards
  reveal together and a failed card shows its error box, never a skeleton forever
  (`FundsViewModel.swift:429`). Last-known values stay on screen during refresh.
- Supporting loads (requests, savings, review, rules, expenses, event funds) resolve after
  the gate, each with its own `*Ready` flag so lists show skeletons, never a false empty
  state. Event-fund skeletons mirror the loaded page via the last-known active-fund count
  in UserDefaults.
- Toasts: one shared top overlay, one line, slim, 4s auto-dismiss, tap-elsewhere dismisses
  without blocking the page (`SharedViews.swift:1388–1568`, `ToastBanner`/`ToastOverlayModifier`).
  Error toasts are red; failures that use `fail()` raise the alert instead of silence.

## 2. Findings

### HIGH

**F-01 — The Extra Fund top-up shortfall-first split is still live server-side, contradicting the Nov 17 removal decision and the form's own text.**
- Where: `supabase/r12-add-money.sql:104` and `supabase/pending-topups.sql` (live
  `add_fund_money`, verified by `pg_get_functiondef` just now):
  `v_covered := least(v_shortfall, p_amount_cents); v_added := p_amount_cents - v_covered`.
  `confirm_fund_topup` applies the same split at confirm time.
- Contradicts: `FundsForms.swift` AddMoneyForm header (Build 42, Nov 17, 2026: "the old
  'owed back' split is gone — a top-up adds to the fund, full stop; money owed lives on
  the Debt card"), MEMORY.md ("Shortfall-first / 'owed back' split removed Nov 17"), and
  the form preview ("Add $X to Extra Fund."). The client toast (before this branch's fix)
  still printed "covered owed back" on every save.
- Meanwhile the split is alive everywhere else: the Funds card still shows a "Shortfall"
  row, `formBalanceStrip` still shows "Owed back", the top-up feed detail still reports
  "covered owed back · added to fund · Owed back after", `week-close` still maintains
  `households.fund_shortfall_cents` (`week-close/index.ts:481`, `update_fund_shortfall`),
  and the ViewModel's own waterfall comment says "Confirming a top-up runs the standing
  shortfall-first split" (`FundsViewModel.swift:1404`). The Build 42 form comment and the
  Build 42 waterfall comment directly contradict each other.
- Impact today: **dormant** — both households currently have `fund_shortfall_cents = 0`
  (read just now), so every top-up currently adds in full. The next shortfall
  (week-close writes one whenever a late charge outruns the fund) silently re-activates
  the split: a top-up the owner was told "adds to the fund, full stop" would be partly
  or wholly absorbed by the shortfall instead.
- Fix needs an owner decision — two coherent options:
  - (a) **Remove the split server-side** (matches the stated Nov 17 decision): proposed SQL
    below, NOT applied. Then also decide the follow-ups: stop `week-close` maintaining
    `fund_shortfall_cents`, and remove the Shortfall / "Owed back" rows (card, balance
    strip, top-up feed detail).
  - (b) **Keep the split** and restore honest wording: preview "Add $X to Extra Fund —
    $Y covers owed back first" when a shortfall exists, and correct the Build 42 comment
    + MEMORY.md.
- Proposed SQL for (a) (apply only on owner go-ahead, in the SQL editor, in order):
  ```sql
  -- add_fund_money: no split. Covered is always 0; the whole top-up lands in the fund.
  -- Replace `v_covered := least(v_shortfall, p_amount_cents);` with `v_covered := 0;`
  -- and drop the `if v_covered > 0 then update households set fund_shortfall_cents ...`
  -- branch (keep the row lock + idempotent replay). Same change in confirm_fund_topup
  -- (pending-topups.sql): confirmed split becomes covered 0 / added = amount.
  ```
  Note the week-close surplus-to-debt step (`surplusToDebt = min(earnedSurplus, outgoingDebt)`)
  is a *separate* mechanism (debt, not fund shortfall) and is untouched by this change.

**F-02 — The fund-request queue is orphaned: requests can be created but never answered.**
- Where: `FundsView.swift:317` handles `FundsForm.ask`, and `FundRequestQueue` lives only
  inside `AskFundForm` (`FundsForms.swift:650`) — but **nothing in the app sets
  `openForm = .ask`** (grep over the whole app finds no setter). Members can still create
  a request from a transaction's Actions sheet (`TransactionsViewModel.requestExtraFund`,
  `TransactionActionsSheet.swift:1803`), and `createFundRequest` / `approveRequest` /
  `declineRequest` all exist — but there is no surface anywhere to list, approve, or
  decline them, so a request created today sits pending forever with no admin path to it.
- History: build 41 deliberately removed the "Request Money" button (`cb8accf`), and the
  commit message itself documents the gap: "the request mechanism (Ask form, queue, RPCs)
  stays. GAP: no standalone way to create a fund request remains except a transaction's
  Actions sheet; the queue has no entry point and Review has no fund-request surface."
- Proposal (for owner pick, NOT implemented — it extends a decision he made): add an
  admin-only "Fund Requests" entry in the Extra Fund card's expanded detail (visible only
  when pending requests exist, with the pending count), opening the existing
  `AskFundForm` (form + queue). Keep the member-facing "Ask" button removed, per build 41.
  Alternative placement: the Review page.
- Related (same orphaned code, fix with F-02): the queue's Approve/Decline buttons disable
  on **any** `busyAction != nil` (`FundsForms.swift:884`), so an unrelated in-flight action
  greys them out; and the approve path sets no busy key at all, so a double-tap can fire
  two approve RPCs (the server should refuse the second as not-pending, but the client
  shows no busy state).

### MEDIUM

**F-03 — Recurring funding for event funds is not built (gap, not a bug).**
- Where: `EventFundFormSheet` (`FundsView.swift:4349`) offers duration lifetime / days /
  week / month / dates and a one-time amount; `EventFund` has no recurring fields and
  `create_event_fund` takes no recurring params. The sealed spec (`EventFunds.swift:1`)
  says "CORE FIRST — the recurring funding schedule is NOT built here" and memory records
  it as "still the next step". The form's explainer ("Unspent allowance disappears when the
  fund ends") and the card ("A one-time allowance for …") are accurate for what exists.
- Proposal: follow-up build for the recurring schedule; no change on this branch.

**F-04 — Temporary Allowance "Remove Override" fired with no confirm. — FIXED on branch.**
- Where: `TemporaryAllowanceView.swift` (used from the Home Weekly sheet). One tap removed
  a 1–4 week override with no dialog, while the merged `AdjustWeeklyBudgetSheet` confirms
  the identical action (`FundsRulesView.swift`, "Remove Temporary Total" alert).
- Fix: removal now confirms via `appConfirmDialog` ("The base allowance applies again from
  this week."), same wording as the merged sheet.

**F-05 — Member expense rows were Buttons that silently did nothing. — FIXED on branch.**
- Where: `ExpensesViews.swift expenseRow` wrapped every row in a `Button` with
  `guard isAdmin else { return }` — a member tap did nothing, no toast, no feedback,
  violating "an action that does nothing shows a RED toast — never silence".
- Fix: the row is a `Button` (opening the editor) only for admins; members get the same
  row as plain content (no chevron — already admin-only).

**F-06 — Top-up toasts printed "$0.00 covered owed back" when there was no shortfall. — FIXED on branch.**
- Where: `FundsViewModel.addTopup` / `confirmTopup` always rendered both figures:
  "Top-up saved: $0.00 covered owed back, $50.00 added to fund." — noise that also
  advertises a split the form says is gone. (The one-line toast truncates long messages,
  so the useful figure could also be the part cut off.)
- Fix: the "covered owed back" clause renders only when `shortfallCoveredCents > 0`,
  mirroring `designateTransactionAsSavings`, which already did this correctly.

**F-07 — "End Fund" and "Remove Temporary Total" confirms had two same-colour buttons. — FIXED on branch.**
- Where: `FundsView.swift` End alert (`Button("End Fund")` plain + `Button("Keep It",
  role: .cancel)`) and `FundsRulesView.swift` Remove Temporary Total alert
  (`Button("Remove")` plain + Cancel). A plain system-alert button renders blue, so both
  buttons read the same colour — contradicting the alert's own comment ("two buttons are
  different colours") and the standing no-two-alike rule. (The Delete confirm right below
  the End alert already used `role: .destructive`.)
- Fix: both destructive buttons now carry `role: .destructive` (red vs blue cancel).

**F-08 — Charity card order is Available, Given, Pending gifts, Total — Given sits between Available and Pending.**
- Where: `FundsView.swift` charityCard breakdown. The standing sheet rule is "Available
  then Pending then Total"; the Extra Fund card follows it exactly (Available, Pending,
  Total). The charity card inserts Given between Available and Pending.
- Proposal (owner pick — visual treatment, NOT applied): move Given below Total
  (Available, Pending gifts, Total, Given) or keep as-is. Given is a core figure the owner
  asks about, so this may be deliberate; flagging only.

**F-09 — Long custom fund / event-fund names can wrap the card title and button labels.**
- Where: `FundsShared.swift` card header title is `.lineLimit(2)` — a 2-line title is
  explicitly allowed, against the "no label/name/title may wrap to two lines — ever" rule.
  Rename allows 40 characters (`RenameFundSheet.saveTapped`); event-fund names have no
  length cap at all. A renamed Extra Fund also feeds button labels ("Pay from <name>",
  "Adjust or Clear Debt" is safe, but "Pay from …" and the form headings are not), and
  the outline buttons (`FundsInkOutlineButton` etc.) set no `lineLimit`, so a long name
  wraps the button to two lines.
- Proposal (owner pick — NOT applied): cap fund/event-fund names at ~24 characters at
  save time (with the existing "Keep the name to 40 characters or fewer" error pattern),
  or keep 40 and accept the 2-line header. Do not silently truncate — the rule forbids
  clipping too.

**F-10 — Event-fund overspend has no indicator: Left clamps at $0.00.**
- Where: `EventFund.leftCents` = `max(0, amount − spent)`. A fund that spent $60 of a $50
  cap shows Allowance $50.00 / Spent $60.00 / Left $0.00 — the overspend is visible only by
  comparing Spent to Allowance.
- Proposal (owner pick): show "Over by $10.00" (red) when spent exceeds the cap, or leave
  as-is — the cap is a budget cap, and overspend is the owner's choice to allow.

### LOW / observations

- **F-11 — Dead code.** `debtPaymentPreview()` (`FundsViewModel.swift:399`) has no callers
  (the debt-rule preview paragraph was removed Nov 15); `FundsPaleButton`
  (`FundsShared.swift:150`) lost its only caller when `RecordCashGiftSection` was removed
  (see §4); the `FundsForm.temp` case has no opener on the Funds page (the merged
  Adjust sheet replaced it; `TemporaryAllowanceView` still serves the Home Weekly sheet).
  Harmless; `debtPaymentPreview` and `FundsPaleButton` left in place, noted here.
- **F-12 — `recordCharityCashGift` computed a `leftCents` it never used. — FIXED** (dead
  variable removed; the RPC's own `remainingCents` reads high by pending gifts, so it must
  not be shown — the toast correctly carries no "left to give" figure). Its sibling
  `deleteCharityCashGift` DOES use `leftCents` in its toast ("Donation removed. $X left to
  give.") and was left alone.
- **F-13 — `RecordCashGiftSection` was dead code with stale comments. — FIXED** (deleted;
  see §4). It claimed the card "stacks THREE full-width buttons (Add to Charity / Record
  a Transaction / Record Income)" — that layout has not existed since build 65.
- **F-14 — Fund-request overview row could wrap on a long note. — FIXED** (one-line limit;
  the full note is in the expanded detail, matching the income-row pattern).
- **F-15 — `TzedakaActionSheet` optimistic submit is sound but worth noting.** The sheet
  dismisses and toasts immediately; the RPC runs in the background and a failure becomes
  an error toast via the `silent` path (`guarded(..., silent: true)`). The success toast
  can therefore precede a failure by seconds. This is the owner's explicit Nov 27 decision
  (item 5b/c), not a bug — noted for the record.
- **F-16 — `guarded()` double-tap guard returns silently when busy.** Unreachable in
  practice: every submit button is `.disabled(isBusy)` + `opacity(0.6)` while its action
  runs. Noted, not changed.
- **F-17 — Buttons dim to 0.6 opacity while busy** (`FundsPrimaryButton` etc.). Transient
  busy-state dimming, not a permanently greyed-out button; consistent with the
  double-tap guard. Noted against the "no greyed-out buttons" rule, not changed.
- **F-18 — `DebtManagementSheet` confirm button is hidden (not disabled) when the amount
  is invalid.** Matches the no-greyed-out rule (hide instead of disable). The form still
  reads clearly ("Drag the slider or type an amount."). OK.
- **F-19 — Spending card "Top Ups" line always shows, even $0.00.** Deliberate (owner
  Nov 17: Base + Top Ups = Total must read explicitly). OK.
- **F-20 — Charity "Given includes $X given off-card…" explainer** only renders when
  `cashGiftCents > 0`; it explains why Given differs from the Transactions Tzedaka filter
  total (filter counts pending too). Accurate. OK.
- **F-21 — `createExpense` does not uppercase the name, `updateExpense` does.**
  A from-scratch expense keeps typed case; a tagged expense's name is forced UPPER on
  save (and renames the merchant). Merchant names render ALL CAPS display-only everywhere,
  so the visible difference is nil; noted for consistency only.
- **F-22 — Stale comments, not behaviour.** `FundsRulesView.swift` tempBlock still says
  the entry point is "Adjust This Week's Budget" (renamed to "Adjust This Week's
  Allowance"); `FundsView.swift:720` formBalanceStrip comment still mentions the old
  split preview. Left alone (comment-only), flagged here.

## 3. Verified OK (no finding)

- **All-cards-ready gate + skeletons**: parallel loads, reveal together, failed card shows
  error never a skeleton forever; event funds have their own gate + retry; supporting loads
  have per-load `*Ready` flags; skeletons are shaped like the loaded content (card
  skeleton per last-known fund, detail skeletons, full-page skeleton counts). No spinners,
  no "Loading…" text in these files.
- **Charity**: Record Income / Correct (append-only, original rate) / Delete (reverse, no
  replacement) / Record a Donation (cash, off-card, no transaction row, RPC refuses over
  Available) / Add to Tzedaka (100% rate override, note now saved — build 78). Rate editor
  future-only with preview. Detail shows Available / Given / Pending gifts / Total with the
  off-card explainer.
- **Debt**: rule editor (% / $ / Off) with Apply as the single full-width primary, always
  tappable, errors in the box; rule applies current week onward, closed weeks keep stored
  payments; Pay from Extra Fund hides at $0 debt (no button that cannot work); Adjust or
  Clear Debt always shows (Adjust can set from $0); ledger "How It Adds Up" rows add up to
  the current debt.
- **Extra Fund top-ups**: admin-only, confirmation dialog, pending-until-confirmed flow,
  confirm from the feed entry, pending top-ups folded into Pending/Total (build 42 $650 fix),
  idempotent client key, distinct from surplus (top-ups never touch weekly math).
- **Ask / Use Fund**: Use Fund waterfall Available → Pending top-ups → Carried Debt is
  correctly ordered with no rollback (partial split reported with the error) and refuses to
  run on unknown balances; designate-as-savings money-in uses `add_fund_money` with a
  transaction-derived client key (replay-safe) and honest split reporting. Ask flow: see F-02.
- **Expenses**: list (monthly total + weekly impact, skeletons until `expensesReady`, whole
  rows only, Load More, merchant search, tag picker with 35-day lock, 50-row cap) and editor
  (name/amount/frequency, save renames the merchant display name everywhere with the bank
  name unchanged, remove reclassifies the linked transaction back to `charge` so it counts
  as weekly spending again, from-scratch expenses have no Remove). Buttons: "Create a New
  Expense" solid blue primary, "Add Recurring Expense" distinct outline — no two alike.
- **Button rules**: charity card is Add to Tzedaka solid blue on top + Record a Donation
  ink outline (two distinct); debt card is Apply solid blue (in the rule section) +
  Pay-from ink outline + Adjust-or-Clear slate outline (three distinct); event-fund card
  is Edit solid blue + End ink outline + Delete red outline (three distinct). No two
  adjacent buttons share a colour in these groups.
- **Text rules**: user-facing text says "allowance" (Calculator sheet title is "Weekly
  Allowance Calculator"; "Adjust This Week's Allowance"); headlines Title Case; amounts
  are one uniform size with no shrinking; transaction colours are Income deep blue /
  Spending ink / Charity primary blue / Excluded grey / fund-tagged gold.
- **Back / swipe-back**: forms replace the page with a pinned `PinnedPageHeader` back
  button (never scrolls off); sheets have SheetHeader X + drag dismiss; the temp-block
  row and fund cards are whole-area tappable.

## 4. Fixes applied on this branch

| # | File | Fix |
|---|------|-----|
| F-04 | `Funds/TemporaryAllowanceView.swift` | "Remove Override" now confirms via `appConfirmDialog` before removing the 1–4 week override (same wording as the merged sheet). |
| F-05 | `Funds/ExpensesViews.swift` | `expenseRow` is a `Button` only for admins; members get the same row as plain content. New `expenseRowContent` helper; no behaviour change for admins. |
| F-06 | `Funds/FundsViewModel.swift` | `addTopup` / `confirmTopup` toasts omit the "covered owed back" clause when it is $0. |
| F-07 | `Funds/FundsView.swift`, `Funds/FundsRulesView.swift` | `role: .destructive` added to the "End Fund" confirm and to "Remove" in the "Remove Temporary Total" confirm. |
| F-12 | `Funds/FundsViewModel.swift` | Removed the unused `leftCents` computation in `recordCharityCashGift` (RPC result now discarded with `_ =`). |
| F-13 | `Funds/CharityIncomeForm.swift` | Deleted the unused `RecordCashGiftSection` (stale three-button comment; no callers). |
| F-14 | `Funds/FundsForms.swift` | Fund-request overview row is now one line (`.lineLimit(1)`); full note stays in the expanded detail. |

Not touched, per the audit split: the Funds 15s load, the "Correct" box layout
(`incomeRow` Correct button left exactly as-is), the Separate toast-freeze,
Counts-as/expense ordering and expense label-time details, the Transactions list scroll
glitch, App Store Connect / in-review build 134, the web app, and site pages. No live
server change was applied; the only server proposal in this document (F-01 option (a)) is
a proposal, not an apply.

## 5. Honest limits (not verified on device)

- No device was available to this agent: actual rendering (wrap/clip on small phones,
  skeleton appearance, toast position/appearance, tap targets, freeze behaviour) is
  verified from code only, not from a running build. In particular the no-wrap rule for
  long custom names (F-09) and the card-title 2-line allowance need a phone check.
- TestFlight build 136 behaviour was not exercised; the compile check was not run here
  (coordinator runs compile checks sequentially — shared concurrency group).
- Week-close surplus-to-debt (F-§1.3) and the charity invariant on live rows (§1.2) were
  verified from code + live RPC bodies because Proof Household 2 has no week closes and
  no charity rows; the event-fund tagging math (§1.1) was verified with live test rows.
- Push notifications triggered by allowance/debt/request actions were not tested
  end-to-end (the `notifyPush` calls are best-effort and silent on failure by design).
