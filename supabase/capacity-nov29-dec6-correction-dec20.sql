-- Capacity-rule Nov 29 / Dec 6 correction (Dec 20, 2026) — owner
-- approved (👍) after the Dec 13 week correction. Run ONLY after
-- server/capacity-nov29-dec20 is merged and deployed (week-close +
-- compute-week gate at 2026-11-29, Nov 29 slice Model B). Running
-- it before the deploy would let the old Dec 13 gate recompute
-- Nov 29 / Dec 6 back to the uncorrected values on the next walk.
--
-- What happened: the set-aside slice never reduced charge
-- capacity in the old surplus-netting model, so overspent weeks
-- never owed their slice back. Dec 13 was corrected by moving
-- the capacity gate to that week; the same missing slice sat in
-- Nov 29 ($75 Model B: the $50 manual transfer counted toward
-- the $75 target, never $125) and Dec 6 ($125 additive:
-- $75 target + $50 manual). Both weeks overspent with $0
-- surplus, so each slice adds to outgoing debt in full and
-- chains forward: Nov 29 $78.95 -> $153.95, Dec 6 $377.87 ->
-- $577.87, Dec 13 $186.57 -> $386.57 (debt +$200 exactly).
-- No fund ledger, surplus release, or payment row changes —
-- the money already moved; only the debt chain was understated.
--
-- Guarded: aborts unless all three closes still hold the exact
-- pre-correction values, so a late row or payment that changed
-- a close since the check can never be stomped. If it aborts,
-- re-derive from the new stored values (subject to late rows)
-- instead of forcing these numbers. updated_at is deliberately
-- untouched: it is the late-charge attribution cutoff, and the
-- next week-close walk stamps it when it recomputes (with the
-- new gate the walk reproduces these exact values, so the
-- correction is stable, not a one-off override).
--
-- Rollback (only with the gate moved back to 2026-12-13):
--   update week_closes set outgoing_debt_cents = 7895
--    where household_id = '647d1f23-606f-43af-92e5-1de2f1f34377'
--      and week_start = '2026-11-29';
--   update week_closes set outgoing_debt_cents = 37787
--    where household_id = '647d1f23-606f-43af-92e5-1de2f1f34377'
--      and week_start = '2026-12-06';
--   update week_closes set outgoing_debt_cents = 18657
--    where household_id = '647d1f23-606f-43af-92e5-1de2f1f34377'
--      and week_start = '2026-12-13';
do $$
declare
  v_household constant uuid := '647d1f23-606f-43af-92e5-1de2f1f34377';
  v_nov29 integer;
  v_dec6 integer;
  v_dec13 integer;
begin
  select outgoing_debt_cents into v_nov29
    from week_closes
   where household_id = v_household and week_start = '2026-11-29'
     and surplus_cents = 0 and set_aside_cents = 7500;
  select outgoing_debt_cents into v_dec6
    from week_closes
   where household_id = v_household and week_start = '2026-12-06'
     and surplus_cents = 0 and set_aside_cents = 12500;
  select outgoing_debt_cents into v_dec13
    from week_closes
   where household_id = v_household and week_start = '2026-12-13'
     and surplus_cents = 0 and set_aside_cents = 11000;

  if v_nov29 is distinct from 7895
     or v_dec6 is distinct from 37787
     or v_dec13 is distinct from 18657 then
    raise exception 'closes no longer hold pre-correction values (Nov29=%, Dec6=%, Dec13=%) — aborting, nothing changed',
      v_nov29, v_dec6, v_dec13;
  end if;

  update week_closes set outgoing_debt_cents = 15395
   where household_id = v_household and week_start = '2026-11-29'
     and outgoing_debt_cents = 7895;
  update week_closes set outgoing_debt_cents = 57787
   where household_id = v_household and week_start = '2026-12-06'
     and outgoing_debt_cents = 37787;
  update week_closes set outgoing_debt_cents = 38657
   where household_id = v_household and week_start = '2026-12-13'
     and outgoing_debt_cents = 18657;
end $$;

-- Verify (absent a real payment/adjustment/late row since):
--   select week_start, surplus_cents, outgoing_debt_cents
--     from week_closes
--    where household_id = '647d1f23-606f-43af-92e5-1de2f1f34377'
--      and week_start >= '2026-11-29'
--    order by week_start;
--   -- expect 15395 / 57787 / 38657, surplus 0 each
--   select debt_balance_cents('647d1f23-606f-43af-92e5-1de2f1f34377');
--   -- expect 38657
