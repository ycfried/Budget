-- Fake-debt late-adjustment correction (Dec 14, 2026) — DO NOT RUN
-- without owner approval, and only AFTER the fixed week-close /
-- compute-week functions are deployed (merge of
-- server/late-adjustment-lock-fix-dec14). Running it before the
-- deploy would let the old code re-post the fake adjustment on
-- the next walk.
--
-- What happened: when the Nov 1, 2026 week locked on Dec 13, the
-- old late-charge rule summed EVERY charge dated in the locked
-- week ($4,321.13, none of it late) and froze it as
-- late_adjustment_cents on the Dec 6 close, inflating stored
-- outgoing debt $360.92 -> $4,682.05.
--
-- This script is guarded: it aborts unless the Dec 6 row still
-- holds the exact fake values, so it can never stomp a row that
-- has since changed for a real reason. After it runs, open the
-- app (or otherwise trigger week-close) so the normal walk
-- recomputes the Dec 6 week with late = 0, then verify
-- debt_balance_cents = 36092 (query at the bottom).
--
-- Rollback (only if the correction itself must be undone):
--   update week_closes
--      set late_adjustment_cents = 432113,
--          outgoing_debt_cents = 468205
--    where household_id = '647d1f23-606f-43af-92e5-1de2f1f34377'
--      and week_start = '2026-12-06';

do $$
declare
  v_late integer;
  v_outgoing integer;
begin
  select late_adjustment_cents, outgoing_debt_cents
    into v_late, v_outgoing
    from week_closes
   where household_id = '647d1f23-606f-43af-92e5-1de2f1f34377'
     and week_start = '2026-12-06';

  if not found then
    raise exception 'Dec 6 week_closes row not found — aborting, nothing changed';
  end if;
  if v_late <> 432113 or v_outgoing <> 468205 then
    raise exception 'Dec 6 row no longer holds the fake values (late=%, outgoing=%) — aborting, nothing changed', v_late, v_outgoing;
  end if;

  update week_closes
     set late_adjustment_cents = 0,
         outgoing_debt_cents = 36092
   where household_id = '647d1f23-606f-43af-92e5-1de2f1f34377'
     and week_start = '2026-12-06'
     and late_adjustment_cents = 432113
     and outgoing_debt_cents = 468205;
end $$;

-- Verify after the next week-close walk (app open):
--   select week_start, late_adjustment_cents, outgoing_debt_cents
--     from week_closes
--    where household_id = '647d1f23-606f-43af-92e5-1de2f1f34377'
--      and week_start = '2026-12-06';
--   -- expect late_adjustment_cents = 0, outgoing_debt_cents = 36092
--   select debt_balance_cents('647d1f23-606f-43af-92e5-1de2f1f34377');
--   -- expect 36092 (absent any real debt payment/adjustment since)
