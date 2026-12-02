-- week_closes snapshot columns (Dec 2, 2026).
--
-- THE FINDING (Dec 2 push audit, open question 6 — verified live):
-- week_closes lacks late_adjustment_cents / base_allowance_cents /
-- temp_increase_cents, so the week-close walk's upsertClose falls
-- through its variants: variant 1 (full row) fails, variants 2–3
-- (which still reference late_adjustment_cents) fail, and only
-- variant 4 (household_id, week_start, surplus_cents,
-- outgoing_debt_cents) succeeds. The walk still closes the week,
-- and the debt math is unaffected (it uses debt_payments rows +
-- the walk, not these columns) — but the close row stores NO
-- late_adjustment_cents, NO base/temp snapshot, and NO
-- debt_payment_cents: all 4 live closes carry debt_payment_cents
-- NULL, so the Week Breakdown's per-week payment figure cannot be
-- shown for old weeks (the known Nov 8 $50 gap).
--
-- THE FIX: add the three columns. Types/defaults match the table's
-- own convention (surplus_cents / outgoing_debt_cents /
-- outgoing_credit_cents are all integer NOT NULL DEFAULT 0); the
-- walk always passes explicit values, and the reads are NULL-safe
-- (late_adjustment_cents ?? 0; base/temp snapshot ?? fallback).
-- Existing rows take 0 until the next walk rewrites them — the
-- live Nov 8 close repopulates on the owner's next Home-load walk
-- (that week locks Dec 20, so it is still unlocked and re-savable).
-- No Edge Function change: the deployed walk already writes the
-- full row as variant 1 (supabase/functions/week-close/index.ts,
-- upsertClose), and its close read already selects these columns
-- with a pre-migration fallback.
--
-- Idempotent: ADD COLUMN IF NOT EXISTS; safe to re-run.
-- Apply live via the supabase_sql helper, then merge.

alter table public.week_closes
  add column if not exists late_adjustment_cents integer not null default 0;

alter table public.week_closes
  add column if not exists base_allowance_cents integer not null default 0;

alter table public.week_closes
  add column if not exists temp_increase_cents integer not null default 0;
