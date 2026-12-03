# AUDIT — Review Queue + Duplicates + Refunds + P2P Review

- Branch: `audit/review`, head `582b601` (live TestFlight build 136)
- Worktree: `~/workspace/ios-clone-b41-audit-review`
- Auditor area: `Funds/ReviewPageView.swift`, `Funds/ReviewView.swift`,
  `Funds/RefundSuggestions.swift`, `Transactions/P2PMethodChoice.swift`
  (+ the review-action functions in `Funds/FundsViewModel.swift`, which the
  view files necessarily call; no other agent's files touched)
- Date: Dec 1, 2026
- Test household: Proof Household 2, `3e9a0dc6-7c45-436b-8fcc-cd5d3a21fe55`
  (demo@getstag.us is a MEMBER there; admin is
  `364987dd-4828-48cf-8a90-a847a4616396`. RPCs were exercised by setting
  `request.jwt.claims` for that admin id inside my own SQL session —
  test household only, never the live household
  `647d1f23-606f-43af-92e5-1de2f1f34377`, which was not written to.)

## Method

Read the four owned files, the review functions in `FundsViewModel.swift`,
`RefundSuggestions` + `SplitMath` + `WeekTransactionsNetting`, the PostgREST
fetch filters, and the server SQL in the branch (`dedupe-review-queue.sql`,
`refund-linking.sql`, `similar-name-review-backstop.sql`,
`auto-merge-bank-email.sql`, `compute-week/index.ts`, `engine.mjs`). Then
verified the live server by reading the deployed function definitions
(`pg_get_functiondef`) and by running the flows end to end in Proof
Household 2 with synthetic `AUDIT REVIEW …` rows. All fixtures were
deleted afterwards; the pre-existing fixtures were left untouched
(PROOF10 TWIN SHOP pending pair still pending, Proof3 Dupe Store still
merged). Cleanup verified: 0 `AUDIT REVIEW` transactions, candidates,
P2P items, split-review items, rules, or audit-log rows remain.

## End-to-end proof (Proof Household 2, all Dec 1, 2026)

| # | Flow | Result |
|---|------|--------|
| 1 | Merge identical-charge pair ($25.00, `AUDIT REVIEW MERGE SHOP`) via `resolve_duplicate_candidate` 'merge' | PASS. Duplicate `excluded=true`, `state='excluded'`, `pre_exclusion_state='verified'` (restorable); canonical untouched; candidate `merged`. Week Nov 8–14 live-charge total $634.80 → $609.80 (−$25.00 exactly). |
| 2 | Separate pair ($31.00) via 'separate' | PASS. Both rows stay live/verified; candidate `separate`. |
| 3 | Reopen the separated pair via `reopen_duplicate_candidate` | PASS. Candidate back to `pending`. |
| 4 | Double-resolve of the merged pair | PASS, refused: `duplicate candidate is not pending`. |
| 5 | Charity+charity merge ($5.00 ×2) with a $5.00 refund linked to the duplicate | PASS. Merge **succeeds**; the refund is **unlinked** (`original_purchase_id` → null) and the duplicate excluded. **This proves the Build 68 server follow-up has landed** — see F6. |
| 6 | P2P resolve (`resolve_p2p_review_item`, 'zelle') | PASS. Item `resolved`/`zelle`; transaction stamped `p2p_method='zelle'`; merchant rule created (exact, `p2p_method='zelle'`). |
| 7 | P2P change-of-mind (`update_merchant_rule` + `set_transaction_p2p_method`, 'venmo') | PASS. Rule and row both `venmo`; no second rule created. |
| 8 | Re-resolve of the decided P2P item | PASS, refused: `review item already resolved`. |
| 9 | P2P resolve as demo@getstag.us (member, not admin) | PASS, refused: `admin only`. |
| 10 | Split set ($100.00 → $60 spending / $40 tzedaka) via `set_transaction_split` | PASS. Allocations stored; a pending `split_refund_review_items` row auto-created for the linked $30.00 refund (`amount_cents=3000`, `pending`). |
| 11 | Decide split refund to Tzedaka via `decide_split_refund_review` | PASS. Item `decided`/`tzedaka`. **Note: it succeeded as the demo MEMBER** (not admin) — see R3. |
| 12 | Re-decide the same split-refund item | PASS, refused: `review item is not pending`. |
| 13 | Change the split after the decision via `set_transaction_split` | PASS, refused: `this split has decided refund reviews and cannot be changed` (freeze enforced). |
| 14 | Link an unlinked refund via `link_refund` ($20.00) | PASS. `original_purchase_id` set to the purchase. |

## Findings FIXED on this branch

### F1 — HIGH — Duplicate resolve failure showed a green success toast AND a failure alert
`FundsViewModel.resolveDuplicate` (catch block). It called `succeed()` ("Marked
as the same purchase." / "Kept as separate purchases.") optimistically, then on
RPC failure called `fail()` (alert) — leaving the green toast on screen next to
the failure alert. Contradictory, and it breaks the owner's rule that a failed
action answers with a RED toast, never a green success toast.
**Fix:** the catch now replaces the toast with a red error toast
(`toast = Toast(message: userMessage(for: error), kind: .error)`), matching the
sibling optimistic resolvers (P2P, split refund, merchant pair). No alert.
**Overlap note:** this is the failure path of the Same Purchase / Separate
taps, not the Separate toast-freeze itself (Funds agent's).

### F2 — MEDIUM — Split Refunds cards printed false "$0.00 Tzedaka · $0.00 Spending"
`FundsViewModel.loadReviewCore` never called `loadSplits()` — splits loaded only
inside `loadCharity()`, which runs only in the full `refresh()`. The Review page
loads via `refreshReview()` only, so opening Review straight from Transactions
left `splitParts` empty and every split card stated $0 parts as fact.
**Fix:** `loadReviewCore` now loads splits in parallel with the other queues,
and `SplitRefundReviewCard` omits the split breakdown entirely when `parts` is
empty (defence in depth), showing just the purchase line.

### F3 — MEDIUM — Change on a Decided Payment could silently do nothing
`FundsViewModel.changeP2PDecision` returned silently when the decided payment's
transaction row was missing from `resolvedP2PReviewTransactions` (deleted row,
or a fetch that returned fewer rows) — yet `DecidedP2PRow` still offers Change
("Payment Not Found" + Change button). A tap did nothing: no toast, no error.
**Fix:** the guard now shows a red toast ("Couldn't load that payment. Try
again.").

### F4 — MEDIUM — Link / Dismiss greyed out and lagged; Dismiss was silent on success
`FundsViewModel.linkRefund` / `dismissSuggestion` used `guarded()`, which holds
`busyAction` (button disabled, 0.6 opacity) through the RPC **plus a full
`refresh()`** — the same lag the Nov 29 duplicate fix removed. Dismiss also had
no success toast at all (the card just vanished = silence).
**Fix:** both are optimistic like the other resolvers — suggestion leaves at
once, success toast at once ("Refund linked to its purchase." /
"Suggestion dismissed."), RPC in the background, failure restores the suggestion
at its old spot with a red toast. Dead `isLinkBusy` / `isDismissBusy` plumbing
removed from `RefundLinkCard`.

### F5 — HIGH — A refund decided to Tzedaka never reduced Tzedaka Given / Pending
`FundsViewModel.loadCharity` adds split Tzedaka parts to Given/Pending
(`SplitMath.charityTotals`) but never subtracts a refund decided to come off
Tzedaka. Concrete case from the test fixtures: $100 split ($60 spending /
$40 tzedaka) + $30 refund decided to Tzedaka → Given kept the full $40, so
Tzedaka was overstated by $30.00.
**Fix:** `loadCharity` now fetches the decided items best-effort inside the
load (it runs concurrently with the review load, so reading
`decidedSplitRefundReview` there would race) and subtracts each decided-tzedaka
refund from Given (verified split) or Pending (provisional split), capped at the
purchase's Tzedaka part. Pending refunds still change nothing. The Home twin of
this bug is R2 (not fixed here — `HomeView.swift` is another agent's file).

### F6 — LOW — Stale Build 68 charity-merge translation (server fix has landed)
`ReviewPageView.friendlyAlertMessage` translated "repoint target is not a live
purchase" into "These two charity gifts can't be merged yet — the merge needs a
small server update first." Proof #5 above shows the server follow-up **has**
landed: the live `resolve_duplicate_candidate` unlinks refunds on the duplicate
instead of refusing a charity kept row. The translation would have told the
owner a server update is still needed when it is not.
**Fix:** translation removed; server messages surface verbatim. Stale comments
in `ReviewPageView` and `DuplicatePairCard.isCharityPair` updated.

### F7 — LOW — Dead grey-out plumbing on the duplicate and refund-link cards
`DuplicatePairCard` disabled + dimmed both buttons on `busyAction ==
"dedupe-<id>"`, which `resolveDuplicate` never sets (optimistic path) — the
grey-out could never fire. Same for the Link/Dismiss busy flags (see F4).
**Fix:** removed the `isBusy` param/plumbing from `DuplicatePairCard` and the
busy flags from `RefundLinkCard`. No greyed-out buttons, only buttons that work.

## Findings REPORTED (not fixed on this branch)

### R1 — HIGH (server) — compute-week has NO split handling at all
`supabase/functions/compute-week/index.ts` + `engine.mjs` (branch copy): the
comment still says "No splits exist". `chargeContribution` counts the FULL
charge net of fund allocation, and linked refunds net in full via
`linkedRefundSpendingPortionCents`, with no read of `split_allocations` or
`split_refund_review_items`. Consequences, using the test fixtures ($100 split
$60/$40, $30 refund):
- Home's spent figure (server `chargesCents`) counts the full $100 as spending
  instead of the $60 Spending part.
- A **pending** split refund nets immediately server-side, although the rule is
  "pending review items don't move totals".
- A refund **decided to Tzedaka** still nets against spending server-side.
The Transactions tab's client math (`WeekTransactionsNetting.spendingTotal`,
`nonSpendingRefundIds`) handles all three correctly — so Home and Transactions
disagree for any household with a split purchase + refund. Week-close uses the
same engine, so closed weeks would bake the wrong figures in too.
**Proposed fix (edge function, not SQL — needs a deploy):** in compute-week,
fetch `split_allocations` and `split_refund_review_items` for the household;
`chargeContribution` for a split charge returns only its Spending part;
linked refunds on a split purchase net 0 while pending or decided-tzedaka, and
cap at the Spending part when decided-spending. The client already implements
exactly this in `WeekTransactionsNetting` — mirror it server-side.
**Limit:** I audited the branch copy; the deployed edge-function source cannot
be read from here, so this needs a live compute-week probe with a real user JWT
before the fix ships. I could not call the edge function from SQL.

### R2 — HIGH (app, other agent's file) — HomeView's charity summary has the same F5 gap
`HomeView.swift:517-534` computes its own charity summary
(`givenAmounts + cashGiftCents + splitCharity.given`) with no decided-tzedaka
refund subtraction. Same fix as F5 applies there. Not edited — HomeView is
outside my file list.

### R3 — MEDIUM (server) — `decide_split_refund_review` is member-gated, not admin-only
Live def: checks only "not a household member". `resolve_duplicate_candidate`
and `resolve_p2p_review_item` both require `role = 'admin'`, and the Review
page itself is admin-gated in the app — so this is reachable only by direct
RPC, but it is an inconsistency: any member could decide split refunds.
Proved in test #11 (decided as demo member). **Proposed SQL:**
```sql
-- in decide_split_refund_review, replace the membership check with:
if not exists (select 1 from public.household_members
                 where household_id = v_item.household_id
                   and user_id = auth.uid() and role = 'admin') then
  raise exception 'admin only';
end if;
```
(`set_transaction_split` is also member-gated, by design — any member may
split; only the *decision* RPC is inconsistent with its siblings.)

### R4 — MEDIUM (server) — decide does not validate the refund fits the chosen part
`decide_split_refund_review` accepts any destination regardless of size: a $60
refund decided to a $40 Tzedaka part leaves $20 accounted for nowhere (the
client caps the subtraction at the part per F5, and the spending netting
excludes the whole refund via `nonSpendingRefundIds`). **Proposed SQL:** in
`decide_split_refund_review`, after loading the item, look up the chosen part
in `split_allocations` and `raise exception 'refund exceeds the % part'` when
`v_item.amount_cents` is greater than it (or, if the owner prefers, net the
overflow to the other part — needs an owner call, do not implement silently).

### R5 — LOW (server) — `resolve_p2p_review_item` does not verify the transaction's household
Live def fetches the transaction by id only, unlike `resolve_duplicate_candidate`
which checks both rows belong to the candidate's household. A corrupted item
pointing at another household's transaction would stamp it and teach a rule in
the wrong household. **Proposed SQL:** after loading `v_tx`, add
`if v_tx.household_id <> v_item.household_id then raise exception 'transaction belongs to another household'; end if;`

### R6 — LOW (app) — Release / Reopen / Restore still use the guarded grey-out path
`releaseHeldRefund`, `reopenDuplicate`, `restoreResolvedDuplicate` still use
`guarded()` (button disabled at 0.6 opacity through RPC + full `refresh()`).
Same defect class as F4. Deliberately NOT changed: Release moves money
(held-refund release), and Reopen/Restore sit on already-decided history rows.
Recommend the same optimistic treatment in a follow-up, or leave guarded.

### R7 — LOW (app, other agent's file) — Needs Review banner subtitle is static
`TransactionsView.needsReviewBanner` always says "Duplicates and refunds
waiting for you" while the count (`reviewCount`) can be entirely P2P items,
merchant pairs, or split refunds. Proposed copy: "Things waiting for your
review". `TransactionsView.swift` is not my file; not edited.

### R8 — LOW (server, observation) — Identical-charge backstop uses a 30-day window
Live `backstop_identical_charge_duplicates`: same squash merchant + amount,
dates within 30 days, same/unknown card, TOIREMORG excluded, no prior
candidate, flag-only (never merges). The 30-day window is wider than the 2-day
auto-merge window, so two genuinely separate identical purchases weeks apart
get flagged. That is flag-only noise under the owner's rule (identical purchases
are flagged for review, never auto-resolved), so no change proposed — noted
for the record. The Croustille pending+posted pairs were flagged by this
backstop exactly as designed; the underlying pending-row leak is the sync's
(owned elsewhere, not re-fixed here).

### R9 — LOW (app) — `changeP2PDecision` rule lookup may miss a rule
It matches rules by raw lowercased `patternText`/`displayName` vs the stored
merchant, while the server keys rules by normalized `pattern_key` (whitespace-
collapsed). A rule whose pattern differs in spacing/case from the stored
merchant would be missed and a duplicate rule created via the fallback create.
Edge case; the server-side upsert in `resolve_p2p_review_item` uses the
normalized key and does not have this gap.

### R10 — INFO — Repo SQL copies lag live
Live `bank_email_merge_check` / `try_auto_merge_bank_email` are newer than the
branch's `auto-merge-bank-email.sql` (all-banks Dec 1, expense-aware
charge/expense cross-kind), and the split + P2P server SQL is not in the repo
at all. Audit findings above were verified against the live function
definitions, not the repo copies.

### R11 — LOW (app) — Split loads in the Transactions list are best-effort + detached
`TransactionsViewModel.loadSplits` runs detached; until it lands, split charges
show unsplit and pending split refunds net immediately in the list total
(transient, self-corrects on load). Same best-effort pattern as elsewhere;
noted, not changed.

### R12 — LOW (server) — 'not_p2p' leaves an already-stamped row marker alone
`resolve_p2p_review_item` skips stamping for `not_p2p` but does not clear an
existing `p2p_method`. Unreachable in practice (flagged items are unstamped);
noted only.

## Verified working (no finding)

- **Possible Duplicates display:** Keep / Possible Duplicate sides with Amount /
  Date / Card / Source / Counts rows (`DuplicateSide`); match line (Same Amount /
  Date / Card / Source); charity-pair explainer line. Pair cards show the
  canonical row first.
- **Same Purchase vs Separate:** optimistic (card leaves + toast at once),
  double-tap guard is the synchronous removal, failure restores the card
  (F1 fixes the failure toast). Survivor is the canonical row; the duplicate is
  excluded, never deleted; `pre_exclusion_state` snapshotted so Restore works
  (proved in test #1).
- **Banner + badge counts:** `reviewCount` = pending held + pending duplicates +
  pending P2P + merchant pairs + refund suggestions + pending split refunds;
  the Transactions banner title is dynamic ("1 thing needs review" / "N things
  need review"); the Review menu badge reads the same `reviewCount` live.
  Decided/resolved items never count toward the badge or the all-clear.
  Resolved-vs-pending fetches filter on `status` correctly
  (`pending` vs `resolved`/`decided`/`!= pending`).
- **Split refunds:** pending items affect no totals in the *client* math
  (`nonSpendingRefundIds` = pending + decided-tzedaka; `spendingTotal` caps a
  decided-spending refund at the Spending part). Re-decide refused, split
  frozen after a decision (tests #12–13). Server side of the same rules is R1.
- **P2P queue:** one-tap chips (Zelle / PayPal / Venmo / Cash App + "Not a P2P
  payment" link), answer becomes a merchant rule (exact, pattern = merchant as
  stored) so the merchant is never asked again; Decided Payments section with
  inline Change (tests #6–8).
- **Refund linking:** `RefundSuggestions.compute` mirrors the server matcher —
  same card suffix required (missing suffix never matches), purchase on/before
  the refund within 90 days, refund must fit the purchase's remaining room,
  merchant match (equal / contains / confirmed alias), dismissed pairs never
  reappear, partial different-merchant never suggested. `link_refund` proved
  end to end (test #14). Unlinked refunds net in their dated week up to that
  week's charges with the excess exposed as `unlinked_excess_cents`
  (compute-week code read).
- **Owner rules, verified live:** two identical Plaid purchases are flagged for
  review, never auto-resolved (identical-charge backstop is flag-only; the
  PROOF10 pair sits pending, not merged); Plaid is canonical over email
  (auto-merge keeps the bank row, excludes the email row);
  auto-merge ONLY bank+email pairs (live `bank_email_merge_check`: Plaid +
  one of 10 alert sources, same amount, kind match except charge/expense
  cross-kind, dates ≤ 2 days, suffix rule, ambiguity refuses, any prior
  candidate blocks) and same-Plaid-id (sync unique rule); TOIREMORG never
  merges and never flags (guard present in `bank_email_merge_check`,
  `backstop_identical_charge_duplicates`, and `backstop_similar_name_duplicates`).
- **Standing rules spot-check:** toasts are top, one line, slim, 4s, tap-through
  (`FundsToastOverlay`/`ToastBanner`); Review page has shimmer skeletons shaped
  like the sections (no spinners, no "Loading..." text), a pinned back header,
  and its own edge swipe-back; no "budget" in user-facing review copy (only
  "allowance" where it appears); Title Case headlines; no three-button group
  shares a colour (Same Purchase solid blue vs Separate outline; Link primary
  vs Dismiss tertiary; P2P chips share one neutral outline, distinguished by
  brand icons). The Separate toast-freeze itself is the Funds agent's — not
  re-audited here beyond noting F1's adjacent failure path.
- **Review queue never shows a resolved item as pending or vice versa:**
  pending and decided/resolved lists are separate status-filtered fetches, and
  the optimistic updates move the item between the two lists atomically with the
  tap; a failed RPC puts it back (proved for duplicates/P2P/split/link/dismiss
  in code; proved live for duplicates/P2P/split at the RPC layer).

## Visual treatments proposed (owner's pick — NOT applied)

- **V1 — Show provisional/verified state on duplicate sides.** A pending-vs-
  posted pair (the Croustille shape: same merchant/amount/date, one
  provisional, one verified) currently reads as two identical rows — the user
  cannot tell which is the pending one. Propose adding a small state line
  (e.g. "Pending" / "Posted") to `DuplicateSide`. Display-only; needs the
  owner's pick.
- **V2 — Banner subtitle (R7).** "Duplicates and refunds waiting for you" →
  "Things waiting for your review". Copy-only; needs no pick beyond the words.

## Overlaps / explicitly not done

- Separate toast-freeze: Funds agent's; only the adjacent failure-toast path
  (F1) was touched.
- Croustille pending-row leak (sync keeps pending + posted): flagged to the
  owner already; not re-fixed. Noted only that the identical-charge backstop
  flags such pairs by design (R8).
- All-banks auto-merge: ordering agent's. (Live code already contains it;
  verified, not changed.)
- Transactions list scroll glitch: alignment agent's.
- Blank merchant editor: fixed in 136; not re-audited.
- App Store Connect / in-review build 134: not touched. Web app / site: not touched.

## Honest limits

- **No device:** all app behaviour was verified from code, not by tapping the
  app. The optimistic flows, toast timing, and layouts need device confirmation
  on build 137+.
- **No compile run:** the shared compile workflow was not triggered (per
  brief). No Swift toolchain exists on this VM, so not even a local parse check
  was possible. The coordinator's sequential compile check is required — the
  diff touches `FundsViewModel.swift` (also touched by the Funds agent's
  Separate-freeze work; expect a merge reconciliation there, centred on
  `resolveDuplicate`).
- **Live compute-week deployment not read:** R1 is verified against the branch
  copy of `compute-week`/`engine.mjs`; the deployed edge function could only
  be probed with a real user JWT, which this task did not provide.
- **Live household untouched:** nothing was read from or written to
  `647d1f23-606f-43af-92e5-1de2f1f34377` beyond the pre-existing state already
  known from the brief.
- **Demo user is not an admin of Proof Household 2:** RPC verification used the
  household's admin id via session-local JWT claims; the app's own admin gating
  was verified separately (test #9).
