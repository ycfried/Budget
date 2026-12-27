-- Zelle detection backfill (owner, Dec 26, 2026).
-- TD Bank abbreviates "ZEL TO/FROM PERSON" and its app reads
-- "Zelle Payment To ..." while Plaid's name arrives clean
-- ("FAMILY INVESTMENT TRUST LLC", $1,261 Dec 24, 2026) — so
-- those rows carried no p2p_method and showed as plain
-- purchases. Detection now scans every raw Plaid field and
-- knows the ZEL abbreviation (canonical.ts); this stamps the
-- rows already stored. ONLY p2p_method changes: kind, state,
-- excluded, amount and every money figure are untouched.
-- Idempotent: only null-method rows are stamped.

update transactions
set p2p_method = 'zelle'
where p2p_method is null
  and (
    merchant ~* '^(ZELLE( PAYMENT)?|ZEL) (TO|FROM) '
    or plaid_raw_name ~* '^(ZELLE( PAYMENT)?|ZEL) (TO|FROM) '
    or merchant ~* '\mzelle\M'
    or plaid_raw_name ~* '\mzelle\M'
  );

-- The owner's Dec 24 row specifically: bank app says "Zelle
-- Payment To Abba ..." (TD Bank); Plaid name/raw carry no
-- marker, so no pattern above can catch it. Guarded to the
-- exact row in its exact current shape; excluded state and
-- money preserved.
update transactions
set p2p_method = 'zelle'
where id = '5e5c64b2-31a6-4705-bdee-df603ecbc166'
  and household_id = '647d1f23-606f-43af-92e5-1de2f1f34377'
  and merchant = 'FAMILY INVESTMENT TRUST LLC'
  and amount_cents = 126100
  and date = '2026-12-24'
  and p2p_method is null;
