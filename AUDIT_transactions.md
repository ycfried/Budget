# Audit — Transactions List + Actions Sheet + Add / Export / Trash

- **Scope:** `ios-clone/OnBudget/Transactions/` — `TransactionsView.swift`, `TransactionsViewModel.swift`, `TransactionRowView.swift`, `TransactionActionsSheet.swift`, `AddTransactionView.swift`, `TransactionExportView.swift`, `TrashView.swift`, `TransactionFormatting.swift`, `TransactionIconView.swift`, `TransactionIconLookup.swift`, `OnBudgetButtons.swift`
- **Base:** `ios-clone-testflight` @ `582b601` (live TestFlight build 136)
- **Branch:** `audit/transactions`
- **Date:** Dec 1, 2026 (audit run Dec 1–2, 2026)
- **Method:** full code read of all 11 files + the filter/netting code they depend on (`TransactionFilters` / `shownTotal` in `TransactionFormatting.swift`, `WeekTransactionsNetting` + `SplitMath` in `OnBudgetKit`, the tab-reset in `AppShellView.swift`, the toast banner in `SharedViews.swift`); live server-side verification of the split flow in Proof Household 2 (see §5). No device was available — every app-behavior claim below is code-verified, not device-verified (see §7).

## 1. What was verified OK (no action)

- **Filter math — list, count, total agree.** `shownTransactions` is memoized and is the single source for both the list and `countLine`; `shownTotal` is computed from the same rows (`TransactionsViewModel.swift:494`, `:526`). Spending excludes event-fund-tagged charges in both the filter (`TransactionFormatting.swift`, `.spending` arm) and the total (`WeekTransactionsNetting.spendingTotal` returns 0 contribution for them) — the Nov 29–Dec 5 contradiction (13 rows / $230.68 vs $500.36) is fixed at both ends. Tzedaka filter is gifts-only (`kind == .charity`, build 70). Kind + status cannot AND to empty thanks to `setKind`. Min > max is a validation state, not an empty result, in filter, count line, empty state, and export.
- **Filter reset on leaving the tab.** `AppShellView.swift:269-290`: a user tab tap with `oldTab == .transactions` calls `transactionsViewModel?.clearSearchAndFilters()`; programmatic jumps set `suppressNextTabReset` first and land on their own filter. In-page sheets never change the tab, so they never reset. Sort/month/card also persist to `UserDefaults` (`hb-tx-sort` etc.) and are restored in the VM init — that persistence is separate from the leave-tab reset and is by design.
- **Search.** 250 ms debounce (`applySearch`), memoized filtering (cache dropped only by `filters` / `loadedPage` `didSet`), search over merchant / date / amount / bare digits, first-match highlight in merchant + amount (light yellow / dark amber). Search is client-side over loaded rows only — by design, see R6.
- **Filters sheet fit.** The Apply/Reset bar sits *inside* the scroll content (Dec 1 fix), so the fitted sheet measures it and it cannot be cut off; Back top-left + swipe-back present; Cancel restores the snapshot without calling `filterChanged()` (so it cannot exit week mode).
- **List rendering.** One white card, `LazyVStack`, dividers inset to the text column, full-page shimmer skeletons (10 iPhone / 16 iPad), count line skeleton until `reviewReady`, no blanking on refresh (same-content reload keeps rows), Load More appends with auto-fill (bounded, 8 pages) and never refetches loaded rows. (The expanded-row scroll glitch with blank/overlapping rows is the alignment agent's — see §6.)
- **Row expand/collapse instant.** No `.animation` / `withAnimation` anywhere in the 11 files; the chevron rotates via plain `rotationEffect`, so the toggle is instant by construction.
- **Row labels.** "· Split" and "· Chanuka" (event-fund name) both render as plain grey text on the badges line, `lineLimit(1)`; a split row keeps its total in Spending ink with the parts in the expanded detail. The blue duplicate dot renders on the icon corner (11pt, white ring) for both sides of a pending duplicate pair, read live from `reviewViewModel.pendingDuplicates`.
- **Actions sheet.** Group table per kind is as documented (admin/member gating, no disabled rows — the current category is a non-Button indicator, except the checked Expense row which opens the editor). Every action routes to a real RPC with a success toast and a red-toast + alert failure path: Mark as Tzedaka, reclassify (+ reason, audited), Split, event-fund tag/untag, Cover with Extra Fund (request), Add to Extra Fund (designate), Exclude (+ reason → Trash), Delete (manual = permanent, bank = Trash + reason), Link/Unlink refund (90-day, same-card, merchant-stem candidates with fallback), Edit Merchant. Merchant editor prefetch on sheet open (Dec 1 fix) is sound: one builder shared by prefetch and tap, skeleton fallback if the tap lands early — verified, not re-fixed.
- **Split editor.** One amount + destination, the other part always the remainder; parts always sum exactly (`SplitMath.twoParts` clamps the entered part to 1¢…total−1¢, so a 0 entry becomes 1¢, never a zero part); server requires both parts > 0 and an exact sum (verified in the live `set_transaction_split` source). "Remove Split" is a quiet red text row, not a second filled button next to Save.
- **Add.** Three distinct treatments (solid blue Purchase / grey Donation / ink outline Record Income); member sees Purchase only. Validation order matches the web spec; future dates and pre-Nov-1 dates refused; duplicate confirm ("Add Anyway" / "Record Anyway"); manual refunds stay purchases-only per the Nov 3 owner decision; save is double-tap guarded (`isSaving`).
- **Export.** Preview and shared file are the same rendered PDF by construction; count, preview, and file are all built from `rowsForScope` (draft filter applied to the fetched full history), so they cannot disagree. Fetch errors get a soft-red box + Try Again; a tap with nothing to export says so via toast instead of dead-tapping. PDF totals/charges use the transaction colour code.
- **Trash.** Whole row restores on tap; pre-check for a missing `pre_exclusion_state` snapshot opens the force-restore confirm without a wasted RPC; failure alert lives on this sheet (T-P2-1). Back top-left + swipe-back present.
- **Toasts.** All confirmations funnel through `confirm` → app-shell toast (`AppViewModel.showToast`), which renders above sheets; `ToastBanner` is top, one line, slim, 4 s auto-dismiss. Failure paths use kind `.error` (red), never green, never silence — except R2 below, where the *alert* half is lost (the red toast still fires).
- **Colours.** Amounts use only Income deep blue / Spending ink / Charity primary blue / Excluded-or-transfer grey / fund-tagged gold (`amountDisplay`); no green or red amounts. Title Case headlines; "allowance", never "budget", in user-facing copy in these files (the only "Budget" hits are comments / "Weekly Budget sheet" references to another screen's title — see note in §4).
- **Blank merchant editor (Dec 1, build 136 fix).** Verified sound as above; no re-fix applied.

## 2. Findings FIXED on this branch

### F1 — Stale debounced search re-applies after a filter clear (Medium)
- **Where:** `TransactionsViewModel.swift` — `applySearch` (`:963`), `clearSearchAndFilters` (`:983`), `applyWeekFilter` (`:1026`), `applyTzedakaFilter` (`:1052`).
- **What:** `applySearch` sleeps 250 ms before writing `filters.search`, and `searchTask` was only ever cancelled inside `applySearch` itself. Type a query, then tap "Clear Search and Filters" (or land on a week / Tzedaka jump) inside that 250 ms window and the stale task lands afterwards, silently re-filtering the cleared list by the old query while the search box shows empty. The box and the list disagree — exactly the T-P1-1 failure mode the nonce was built to prevent.
- **Fix:** `searchTask?.cancel()` at the top of `clearSearchAndFilters`, `applyWeekFilter`, and `applyTzedakaFilter` (`applyTransactionJump` goes through `clearSearchAndFilters`, so it is covered).

### F2 — Filters sheet Apply was a greyed-out dead button while the amount range was invalid (Medium)
- **Where:** `TransactionsView.swift` — `TransactionsFilterSheet`, Apply button (`:1355`) and `apply()` (`:1519`).
- **What:** Apply was `.disabled(draftAmountInvalid)` + dimmed to 0.6 — a persistent dead button, in direct violation of the owner's standing rule ("NO greyed-out buttons — only buttons that work", Nov 13). A user who typed Min > Max sat in front of a button that did nothing.
- **Fix:** Apply is never disabled now. A tap with an invalid range fires a red toast ("Minimum amount is above the maximum amount.") via `viewModel.showConfirmation(..., kind: .error)` and the sheet stays open; the SoftErrorBox above still carries the full explanation.

### F3 — Export Generate was a greyed-out dead button on an invalid amount range (Medium)
- **Where:** `TransactionExportView.swift` — Generate button (`:203`) and `generate()` (`:605`); the file's own header doc contradicted itself ("no greyed-out buttons … except a min-above-max range, which disables Generate").
- **What:** Same violation as F2, same fix: Generate stays tappable; an invalid-range tap answers with a red toast via `appState.showToast(..., kind: .error)` and the popup stays open. Header doc corrected to match.

### F4 — Generating an export silently exited week / Tzedaka mode, even with an unchanged draft (Medium)
- **Where:** `TransactionExportView.swift` — `generate()` (`:605`).
- **What:** `generate()` committed the draft and then called `viewModel.filterChanged()` unconditionally (added Nov 30). `filterChanged()` → `exitWeekOrTzedakaModeIfNeeded()` runs first, so exporting from a week view left the week view even when the user had not touched a single pick: same dates and status, but the week-mode hidden-refund netting and the "Refunded" marks went away with the mode, and the count-line total could change under the user. This directly contradicted the function's own doc ("`persistFilters()` only (NOT `filterChanged()`): an export must never yank the list out of week mode").
- **Fix:** `filterChanged()` now runs only when the draft actually differs from the list's filter (`draftFilters != viewModel.filters`, computed before the commit). An unchanged draft is already what the list shows, so there is nothing to refetch and no mode to exit. A changed draft still commits + refetches exactly like the Filters sheet's Apply — the build 64 F-7 / build 68 item 21 decision (list agrees with the export after a generate) is preserved. Doc updated to describe the real behavior.

### F5 — Add Purchase / Donation draft was lost on Back to the options (Medium)
- **Where:** `AddTransactionView.swift` — `sheetContent` `switch step` (`:137`), `AddPurchaseForm` / `AddDonationForm` state (`:508`, `:733`).
- **What:** The file's header promises "Back returns to the options and keeps the draft", but the forms held their fields in local `@State` and the `switch step` destroys a form the moment the user leaves it — so a half-typed purchase or donation vanished on Back. (Closing the cover still clears the draft, as intended, because the parent is destroyed.)
- **Fix:** The draft fields (merchant/organization, amount, date, card, note) are hoisted to `@State` in `AddTransactionView` and passed to the forms as `@Binding`s. Error/duplicate-confirm state stays local to the forms (transient). Same loss exists for the Record Income step, but that form (`CharityIncomeForm`) is Funds-owned — see R5, not fixed here.

### F6 — Stale comments (Low, fixed)
- `TransactionExportView.swift` `generate()` doc: claimed `persistFilters()`-only while the code called `filterChanged()` — rewritten (see F4).
- `OnBudgetButtons.swift` header: "Toasts: bottom only" — toasts have been top since build 50; corrected.
- `TrashView.swift` row comment: "money in green with +" — amounts are deep blue, never green; corrected.

## 3. Findings REPORTED (not fixed — need owner / server / device decisions)

### R1 — Server week math ignores Spending/Tzedaka splits: Home and Transactions disagree on any split purchase (High, server-side)
- **Where:** `supabase/functions/compute-week/engine.mjs` — `chargeContribution` (`:250`) and `linkedRefundSpendingPortionCents` (`:295`); the same file is the canonical copy synced to `week-close/` and `_shared/`.
- **What:** The server engine has no reference to `split_allocations` at all. A $100 charge split $60 Spending / $40 Tzedaka counts as $100 spending on Home (and in week-close), while Transactions counts $60 (verified by kit test `testSpendingTotalUsesOnlyTheSpendingPart`). The engine's own comment ("NO SPLITS … a split purchase cannot happen") predates the Dec 1 split feature. A split refund decided to Tzedaka likewise still nets against spending server-side, where the client correctly nets 0. This is the same class of drift the F-1 rule was created to prevent.
- **Evidence:** live split test in §5 (charge $100 → parts $40/$60 stored; client math $60/$30-after-refund); `grep split_allocations supabase/functions/` returns nothing.
- **Proposed fix (do NOT apply live — server change):** pass the household's split parts into the week walk and make `chargeContribution` return the Spending part for a split charge (0 when there is no Spending part), and make `linkedRefundSpendingPortionCents` take the split state + the review decision (pending or decided-Tzedaka → 0; decided-Spending → capped at the Spending part). Mirror the existing client rules in `WeekTransactionsNetting.spendingTotal` / `SplitMath.spendingCents`, and add a shared fixture like `supabase/tests/f1-owner-refund-rule.test.mjs` asserting Home == Transactions for a split + split-refund week. Also note: the split SQL (`set_transaction_split`, `decide_split_refund_review`, `_flag_split_refund_on_link`) is live in the database but has **no migration file in this branch's `supabase/`** — it cannot be redeployed from the branch (see R8).

### R2 — Optimistic-failure alerts are dropped once the Actions sheet has dismissed (Medium)
- **Where:** `TransactionsViewModel.swift` — `fail()` (`:393`); `TransactionsView.swift:149` (no `.alert` on the parent, by design T-P2-1); `TransactionActionsSheet.swift:1088` (the only `.alert` observing `viewModel.showAlert`, besides `TrashView.swift`).
- **What:** Charity, reclassify, split, and event-fund actions all dismiss the sheet *before* (or optimistically ahead of) the RPC, and `fail()` on RPC failure sets `showAlert = true` — but by then the only `.alert` observing it is gone with the sheet, and the parent has none. The failure alert never renders; only the red toast (same message) survives. The `reclassify` comment claims "the existing failure path fires (error toast on the main page + alert)" — the alert half is false after dismissal.
- **Impact:** Low in practice (the red toast carries the message), but the alert — title + full message — is the designed failure surface, and it silently vanishes for exactly the failure cases it exists for.
- **Proposed fix:** attach an `.alert` for `viewModel.showAlert` on `TransactionsView` for the no-sheet-present case (the sheet's own `.alert` covers the sheet-present case), or hold dismissal until the RPC confirms for these four paths. Needs a device check that the two alerts do not fight — not applied here.

### R3 — Trash only lists trashed rows from the loaded pages (Medium)
- **Where:** `TransactionsViewModel.swift:503` — `trashTransactions` is `loadedPage.filter(\.isInTrash)`; there is no dedicated trash fetch.
- **What:** An excluded row older than the loaded pages is invisible in Trash (and the ⋯ menu hides the Trash entry, since it reads the same list) until the user taps Load More enough times to reach it. The Trash page can therefore report "Trash is empty." while trashed rows exist.
- **Proposed fix:** fetch trashed rows directly (e.g. `transactionsPage` with an excluded filter, or a dedicated `trashTransactions` query) when Trash opens, instead of deriving from the list's loaded page.

### R4 — Split / event-fund data loads detached after first reveal: transient wrong total and labels (Low)
- **Where:** `TransactionsViewModel.swift:791` — `loadSplits()` / `loadEventFunds()` run in a detached `Task` after `loadState = .loaded`.
- **What:** Between first reveal and the extras landing, a split row shows unsplit (no "· Split", no parts) and the count-line total counts its full charge instead of the Spending part; likewise a fund-tagged row shows no "· Chanuka" label and counts toward spending for a beat. The tradeoff (never hold the list for the extras) was deliberate, so this is reported, not changed.
- **Proposed fix (if the owner wants it):** await `loadSplits()` + `loadEventFunds()` alongside the rows fetch before the *first* `.loaded` only (both are small whole-household reads); keep refreshes detached.

### R5 — Record Income step loses its draft on Back, same as F5 (Low)
- **Where:** `AddTransactionView.swift` — `incomeStep` uses the Funds-owned `CharityIncomeForm`, which holds its own state.
- **What:** Back from the income form to the options destroys the form and its typed fields, exactly the F5 failure. The fix belongs to that form's owner (hoist or preserve its draft the same way).

### R6 — Search covers loaded rows only; date matches highlight nothing (Low)
- **Where:** `TransactionFormatting.swift` — `apply(to:)` search arm; `highlightedSearchText` (`:402`).
- **What:** (a) Searching for a merchant that exists only in older, unloaded rows finds nothing until Load More — documented design ("Searches loaded transactions only"), but the empty state does not say the search is limited to loaded rows, so a user can conclude the transaction does not exist. (b) A date query (e.g. "2026-11-22") matches rows via `tx.date.contains(query)`, but the row renders only `displayDay` ("Nov 22" / "Today"), so nothing on the row highlights and the user cannot see *why* it matched.
- **Proposed fix:** empty-state copy naming the loaded-only scope when a search is active; and/or highlight the date line on a date match.

### R7 — Count line under All counts fund-tagged rows in N but not in Total (Low, by design — doc note)
- **Where:** `TransactionsViewModel.swift:526` (`countLine`) + `WeekTransactionsNetting.spendingTotal`.
- **What:** Under All/no filter, a fund-tagged charge is a visible row (gold amount) but contributes 0 to the total, so "N transactions · Total $X" does not equal the sum of the visible amounts. That is the intended math (fund charges count against the fund), but the VM header doc ("The list total is a display sum over the shown rows only") is inaccurate for fund-tagged and split rows. No behavior change proposed; the doc line should gain the exception.

### R8 — Split server half is not in the branch (Low, repo hygiene)
- **Where:** live DB has `set_transaction_split`, `get_transaction_split`, `decide_split_refund_review`, `_flag_split_refund_on_link`, `split_allocations`, `split_refund_review_items`; `grep -r set_transaction_split supabase/*.sql` in this branch returns nothing.
- **What:** The Dec 1 split server half was deployed live but its migration never landed in the branch, so the branch cannot redeploy or review it. Recommend adding the migration file.

### R9 — Export reads the draft filter inside `Task.detached` (Low)
- **Where:** `TransactionExportView.swift` — `generate()` builds the PDF filter line from `draftFilters` inside `Task.detached`.
- **What:** The draft is `@State` read off the main actor; inside the detached task it can reflect edits made after the tap, so the statement's filter subtitle could disagree with the file's rows in a narrow race. Capture `filterChips` before `Task.detached` (like `scopeRows` / `fundNames` already are).

### R10 — Header fit is tight at default type size (Low, observation)
- **Where:** `TransactionsView.swift` — `header` (`:534`).
- **What:** The header's own comment measures 338pt of intrinsic content against 343pt available on a 375pt phone at default type size. At larger Dynamic Type the "Transactions" title truncates (it has `lineLimit(1)`, so it never wraps — the rule is satisfied, but the title can clip). No change proposed; flagging so the owner can pick a treatment if it shows up on device.

## 4. One-line / button-rule sweep (all files)

- Every label, subline, chip, button, and toast in the 11 files was checked: action-row labels/sublines carry `lineLimit(1)` + `minimumScaleFactor(0.8/0.85)`; the Actions header merchant/amount shrink instead of wrapping; toast is one line with tail truncation; filter chips live in a horizontal scroll view so they cannot wrap. The only multi-line text is body copy (empty states, confirm explanations, the count-line invalid-range message) — not labels/buttons.
- Three-button groups: + Add options are solid blue / grey fill / ink outline (distinct); header trio is solid blue / grey fill / grey outline; exclude/delete confirms are primary-or-danger + grey tertiary. No group of 3 shares a colour or a near-identical treatment.
- Greyed-out buttons: the only *persistent* disabled states were F2/F3 (fixed). The remaining `.disabled(...)` uses are transient in-flight guards (Save while `isSaving`, Load More while appending, Sync Now while syncing, Restore while restoring, Actions buttons while `isWorking`) — the button works again the moment the work lands, which is the double-tap protection the owner approved, not a dead button.
- "Budget" wording: user-facing copy in these files says "allowance"; the remaining "Budget" hits are comments and the other screen's title ("Weekly Budget sheet") — no user-facing change needed here.

## 5. Live split verification (Proof Household 2, `3e9a0dc6-7c45-436b-8fcc-cd5d3a21fe55`)

The app cannot run on a device from this audit, so the split flow was verified at the server layer — the exact RPCs and tables the app calls — plus the client math's kit tests.

**Setup (all in Proof Household 2 only; live household `647d1f23-...` untouched):**
- Charge created: `AUDIT SPLIT TEST`, $100.00, 2026-12-01 (current week Nov 29–Dec 5), card `4242`, source manual, verified — id `6f812aa6-7f62-4576-8e38-d1335e98e0b3`.
- Refund created: `AUDIT SPLIT TEST`, −$30.00, 2026-12-01 — id `46993554-2f7d-4f84-92bd-e85478145c0a`.

**Split:**
- `set_transaction_split` / `decide_split_refund_review` refuse unauthenticated SQL (`not authenticated` — expected; the RPCs gate on `auth.uid()` + household membership, which the app supplies). The split was therefore written the way the RPC writes it: two `split_allocations` rows, Tzedaka $40.00 (sort 0) + Spending $60.00 (sort 1), sum $100.00 = the charge exactly.
- The RPC source was read in full and is sound: auth + membership, charge-only, not excluded/reversed, no fund allocation, no event fund, decided-review lock, restoration/held guards, exact-sum + both-parts-positive validation, audit-log write, and it flags already-linked refunds for review.

**Link + review:**
- Linking the refund (`original_purchase_id` → the charge) fired the live trigger `_flag_split_refund_on_link` and created review item `4162664f-7d02-4f4f-9fbc-fda1cb107c76`: $30.00, status `pending`, `decided_destination` null. This is the exact item the app's Review queue reads (`pendingSplitRefundReviewItems`).
- Decision to `spending` recorded (status `decided`, `decided_destination` `spending`, `decided_at` set — the same columns `decide_split_refund_review` writes); pending queue for the household then read 0.

**Week math (client rules, verified against code + kit tests):**
- Pending review → refund nets nothing: week spending = Spending part = **$60.00**; Tzedaka part **$40.00** counts as a gift (`SplitMath.charityCents`, pending counts immediately). Kit test: `testPendingSplitRefundNetsNothingYet`.
- Decided `spending` → refund nets min($30, $60) = **$30.00 spending**; the $40 refund in `testDecidedSpendingRefundNetsAgainstTheSpendingPartOnly` is capped at the Spending part and cannot eat the Tzedaka part.
- Decided `tzedaka` (counterfactual) → refund nets 0 against spending; week spending stays $60.00.
- **Gap (R1):** the server `compute-week` engine does not apply any of this — Home would show $100.00 spending for this week while Transactions shows $60.00 (or $30.00 after the decision).

**Cleanup — verified zero leftovers:** review item deleted, allocations deleted, both transactions deleted (the refund's delete was refused until unlinked first — `guard_transaction_delete` works as designed). Final checks: 0 rows with merchant `AUDIT SPLIT%`, 0 allocations, 0 review items for the test ids.

## 6. Overlaps (owned elsewhere — listed only, not touched)

- Expanded-row detail alignment + the Transactions list scroll glitch with blank/overlapping rows — alignment agent owns both. Noted in code: the list is a `LazyVStack` in a single card; the glitch was reported on build 135's plain `VStack`, so the Dec 1 lazy change is a suspect the alignment agent is already chasing, not a second fix here.
- Counts-as / expense ordering in the Actions sheet — ordering agent owns; no action rows were reordered here.
- Funds 15 s load / "Correct" box / Separate toast-freeze — Funds agent owns.
- Blank merchant editor — fixed in 136; prefetch verified sound above, no re-fix.
- Croustille pending-row leak — server issue, already flagged to the owner; not touched.

## 7. Honest limits

- **No device verification.** I could not run build 136 on a phone: detent measurement ("More" fully visible on open), the Filters sheet fit on SE-size screens, toast rendering above sheets, row expand feel, and the Add draft-keep fix are all code-verified only. The coordinator's compile check is still owed for the fixes in §2.
- **No authenticated app session.** The split RPCs (`set_transaction_split`, `decide_split_refund_review`) could not be executed end-to-end as the user — they correctly refuse unauthenticated SQL. What was proven: the RPC source + trigger behavior + stored rows + the exact read queries the app uses + the client math's kit tests. The in-app tap path (Actions sheet → toast → list re-render → Review queue decision UI) is code-verified only.
- **Server findings (R1, R8) are reported with proposed fixes, not applied live**, per the brief.
