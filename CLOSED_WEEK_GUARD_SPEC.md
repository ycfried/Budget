# Closed-Week Guard — Spec (v1)

Owner-approved Dec 3, 2026 (~12:12 AM, 👍 on the confirm-first design).
Problem: changing a transaction in a week that already closed ripples through the
week-close walk into today's debt and spending balances. The walk builds candidate
weeks from ALL transactions + closes and recomputes/upserts every week from the
earliest forward, so a 2-week-old change moves current balances silently.

## Definitions
- **Open week**: the current week (week_start = current Sunday). Changes here are
  expected and immediate — NO guard.
- **Closed week**: a week that has ENDED (week_start < current week_start) AND has a
  `week_closes` row (it has been processed). The guard applies here.
- **Locked week**: a week 28+ days after its end. Already frozen (late adjustments +
  server refusals). UNCHANGED by this spec — the guard is for closed-but-unlocked
  weeks (roughly the last 4 weeks).

## Design: confirm-first, NOT a hard block
Legitimate fixes to closed weeks must stay possible (e.g. the Tidewater re-tag), so
the guard asks first instead of refusing. The app shows a native confirmation
naming the week; the server enforces the same rule so it cannot be bypassed.

Confirmation copy (v1): "This is in a closed week, Nov 15–21. Changing it will
recalculate your debt and spending. Continue?" Buttons: Cancel / Continue.
No dollar-impact figure in v1 (that needs a recompute preview — follow-up, not v1).

## Server (v1)
- Shared helper: a week is closed when `week_start < current_week_start` AND a
  `week_closes` row exists for (household_id, week_start). Locked weeks keep their
  existing refusal path; do not change it.
- Each guarded RPC gains `p_confirm_closed_week boolean DEFAULT false`. When the
  mutation touches a closed week and the flag is false, the RPC does NOT apply the
  change and returns a distinct error/code `closed_week` carrying week_start (and
  week_end for the copy). When the flag is true, it applies the change normally
  (the week-close walk then recomputes — that is the accepted consequence).
- Guarded RPCs in v1 (the ones that move current balances from a closed week):
  1. reclassify (kind change) — `reclassify_transaction` / the kind-change path.
  2. exclude / include a transaction.
  3. link / unlink a refund.
  4. duplicate resolve — `resolve_duplicate_candidate` (merge / Same Purchase).
- NOT in v1 (follow-up): expense amount/frequency changes, merchant-rename
  kind changes (they touch many rows; same pattern applies when added).

## App (v1)
- Before any guarded mutation, check whether the target row's week is closed
  (week_closes lookup, or the server's `closed_week` reply as the backstop).
- If closed: show the native confirmation alert with the week range (see copy
  above). Cancel = do nothing. Continue = call the RPC with confirm=true.
- If the server returns `closed_week` anyway (race / no pre-check), show the same
  alert and retry with confirm=true on Continue.
- The guard never fires on the open week. Locked weeks keep their existing
  refused behaviour (error toast, no confirm).

## Testing (PH2 test household only — never the live household)
- Guard fires on a closed-week reclassify; does NOT fire on the open week.
- Cancel leaves the row and the balances untouched.
- Continue applies the change and the week-close walk reflects it.
- Locked-week behaviour unchanged (still refused).
- All four v1 RPCs covered; the `closed_week` error carries the week range.

## Sequencing
Server half and app half ship TOGETHER. The server must not be deployed alone:
without the app passing the confirm flag, the server would start refusing changes
the app cannot confirm. Build the server half on a `server/*` branch → PR (held);
the app half joins it; merge + deploy together, after the current TestFlight push.
