-- Abi phantom surplus correction (Dec 15, 2026, owner approved).
-- Household created 2026-11-26; releases for weeks Nov 1/8/15
-- (before creation) and Nov 22 (partial first week, full $6,000
-- allowance) totaled $23,097.08 into Extra Fund. Prevention
-- deployed first (PR #180). Removes the 4 ledger releases, the
-- 4 surplus_releases, and the 4 week_closes (else the walk would
-- recompute Nov 22 from its snapshot and recreate the release;
-- next run recloses Nov 22 prorated with $0 surplus).
-- Guarded: aborts unless exact expected rows/amounts are present.
DO $$
DECLARE
  hh uuid := 'ab7ccbaf-4739-4821-a7ab-da49caec1a9e';
  n int;
BEGIN
  SELECT count(*) INTO n FROM fund_ledger
   WHERE household_id = hh AND kind = 'release'
     AND week_start IN ('2026-11-01','2026-11-08','2026-11-15','2026-11-22');
  IF n <> 4 THEN RAISE EXCEPTION 'expected 4 ledger releases, found %', n; END IF;
  IF (SELECT coalesce(sum(amount_cents),0) FROM fund_ledger WHERE household_id = hh) <> 2309708 THEN
    RAISE EXCEPTION 'ledger total is not 2309708';
  END IF;
  IF debt_balance_cents(hh) <> 481975 THEN
    RAISE EXCEPTION 'debt is not 481975 before correction';
  END IF;

  DELETE FROM fund_ledger
   WHERE household_id = hh AND kind = 'release'
     AND week_start IN ('2026-11-01','2026-11-08','2026-11-15','2026-11-22');
  DELETE FROM surplus_releases
   WHERE household_id = hh
     AND week_start IN ('2026-11-01','2026-11-08','2026-11-15','2026-11-22');
  DELETE FROM surplus_notices
   WHERE household_id = hh
     AND week_start IN ('2026-11-01','2026-11-08','2026-11-15','2026-11-22');
  DELETE FROM week_closes
   WHERE household_id = hh
     AND week_start IN ('2026-11-01','2026-11-08','2026-11-15','2026-11-22');

  IF (SELECT coalesce(sum(amount_cents),0) FROM fund_ledger WHERE household_id = hh) <> 0 THEN
    RAISE EXCEPTION 'ledger not zero after correction';
  END IF;
  IF debt_balance_cents(hh) <> 481975 THEN
    RAISE EXCEPTION 'debt changed during correction';
  END IF;
END $$;
