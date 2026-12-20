-- Extra Spending fund row backfill (owner, Dec 20, 2026 —
-- WHITE HOUSE $113.88: no Extra Spending label in Actions).
--
-- Root cause: the owner's household had NO kind='savings'
-- event_funds row — every other household has one (Dec 2
-- backfill), his was missed. Without the row the Actions
-- sheet's Spending Fund picker had nothing to offer, so the
-- Extra Spending option vanished entirely.
--
-- This creates the missing permanent savings fund row for any
-- household that lacks one, named from the household's own
-- fund_names ('fund' key, e.g. "Extra Spending"), falling back
-- to 'Extra Spending'. amount_cents = 1 and lifetime duration
-- mirror the Dec 2 rows: the fund ledger is the book, the row
-- amount is informational only. No money moves — fund_ledger
-- is untouched. Idempotent: households that already have a
-- savings row are skipped.

insert into public.event_funds
  (household_id, name, amount_cents, duration_type, duration_days,
   starts_on, ends_on, status, kind)
select
  h.id,
  coalesce(nullif(btrim(h.fund_names ->> 'fund'), ''), 'Extra Spending'),
  1,
  'lifetime',
  null,
  current_date,
  null,
  'active',
  'savings'
from public.households h
where not exists (
  select 1 from public.event_funds f
  where f.household_id = h.id and f.kind = 'savings'
);

-- Verify: every household now has exactly one savings fund.
select
  (select count(*) from public.households) as households,
  (select count(*) from public.event_funds where kind = 'savings') as savings_funds;
