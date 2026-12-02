Debt-card ALL mode — server patches (parent applies; DO NOT apply from this worktree).
Order: 1) debt-fund.sql (live SQL)  2) engine.mjs + compute-week + week-close (one deploy — both functions import _shared/engine.mjs).
The app sends mode 'all' through the existing set_debt_repayment_rule RPC (same 4 params); the OLD server refuses it with 'mode must be percent, fixed, or off', which the app shows in the error box — no silent failure. So the app build is safe against the old server, and ALL works end to end only after these land.

ALL SEMANTICS (owner, Dec 2, 2026): the week's payment is the whole remaining debt, even when it exceeds the base allowance. The engine's B cap is skipped for this mode only (new `uncappedDebtPayment` input to computeWeek). Consequences, verified against engine.mjs computeWeek:
- Available = B - D + T - C goes negative by the excess.
- The excess returns as new debt at the close (overBase grows by it), so with no temporary increase the outgoing debt is IDENTICAL to %100 — ALL does not clear debt faster; what it buys is the payment recorded in full (week_closes.debt_payment_cents = D) and Remaining After This Week at $0.
- One real caveat: a temporary increase in the same week CAN absorb part of the excess through overBase (coveredTemp), so with a temp the debt can end up lower than under %100 — the temp-never-pays-old-debt rule is bent for that week only. Documented in the engine patch.
- Fixed-$ rules larger than the base still cap at B (unchanged); only ALL bypasses the cap.
- A stored payment above the base (only an ALL close can write one) is trusted verbatim by compute-week — the cap is skipped for it too, so a closed ALL week keeps its stored payment instead of being re-capped to B on read.

## Files
- 01-engine.mjs.patch — computeWeek `uncappedDebtPayment` flag + `debtRulePayment` 'all' branch.
- 02-compute-week-index.ts.patch — pass D + the flag when the rule is ALL (stored payments above the base trusted verbatim).
- 03-week-close-index.ts.patch — same in the close walk. The refund-restoration simulation call is left as-is (documented fallback to B).
- 04-debt-fund.sql.patch — header comment, CHECK (fresh installs) + ALTER (live constraint `debt_settings_mode_check`), set-RPC validation, audit detail.
All four are real unified diffs, verified to apply cleanly with `git apply` against the site repo's current working-tree files.
