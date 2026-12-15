-- Partial-first-week phantom surplus correction (Dec 15, 2026, owner approved).
-- Household created 2026-11-05; week Nov 1 is its partial first week
-- but closed with the full $375 allowance and released $365 surplus
-- ($10 spent). Prevention deployed first (PR #180): partial first
-- week prorates and releases no surplus. Removes the ledger release,
-- the surplus_release, and the Nov 1 week_close (else the walk would
-- chain from its full-base snapshot; next run recloses Nov 1 prorated
-- with $0 surplus). Legitimate rows preserved: $740 manual top-up and
-- Nov 8 surplus net $203.50. No surplus_notices exist for this week.
-- Guarded: aborts unless exact expected rows/amounts are present.
DO $$
DECLARE
  hh uuid := '95e1aff3-f664-41bb-be09-70e00f75a141';
  n int;
BEGIN
  SELECT count(*) INTO n FROM fund_ledger
   WHERE household_id = hh AND kind = 'release'
     AND week_start = '2026-11-01' AND amount_cents = 36500;
  IF n <> 1 THEN RAISE EXCEPTION 'expected 1 ledger release of 36500 for 2026-11-01, found %', n; END IF;
  SELECT count(*) INTO n FROM surplus_releases
   WHERE household_id = hh AND week_start = '2026-11-01'
     AND surplus_cents = 36500 AND released_cents = 36500 AND status = 'released';
  IF n <> 1 THEN RAISE EXCEPTION 'expected 1 released surplus_release of 36500 for 2026-11-01, found %', n; END IF;
  SELECT count(*) INTO n FROM week_closes
   WHERE household_id = hh AND week_start = '2026-11-01'
     AND surplus_cents = 36500 AND base_allowance_cents = 37500
     AND outgoing_debt_cents = 0;
  IF n <> 1 THEN RAISE EXCEPTION 'expected 1 week_close for 2026-11-01 with surplus 36500, found %', n; END IF;
  IF (SELECT coalesce(sum(amount_cents),0) FROM fund_ledger WHERE household_id = hh) <> 130850 THEN
    RAISE EXCEPTION 'ledger total is not 130850 before correction';
  END IF;
  IF debt_balance_cents(hh) <> 0 THEN
    RAISE EXCEPTION 'debt is not 0 before correction';
  END IF;

  DELETE FROM fund_ledger
   WHERE household_id = hh AND kind = 'release'
     AND week_start = '2026-11-01' AND amount_cents = 36500;
  DELETE FROM surplus_releases
   WHERE household_id = hh AND week_start = '2026-11-01';
  DELETE FROM surplus_notices
   WHERE household_id = hh AND week_start = '2026-11-01';
  DELETE FROM week_closes
   WHERE household_id = hh AND week_start = '2026-11-01';

  IF (SELECT coalesce(sum(amount_cents),0) FROM fund_ledger WHERE household_id = hh) <> 94350 THEN
    RAISE EXCEPTION 'ledger total is not 94350 after correction';
  END IF;
  IF debt_balance_cents(hh) <> 0 THEN
    RAISE EXCEPTION 'debt changed during correction';
  END IF;
END $$;
