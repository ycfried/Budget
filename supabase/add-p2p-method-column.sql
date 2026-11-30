-- Add p2p_method to transactions (owner, Nov 29, 2026 — P2P marker).
--
-- Set at ingestion by plaid-sync from the RAW Plaid description/name
-- (tx.name / tx.merchant_name) via detectP2PMethod in canonical.ts,
-- BEFORE the merchant name is cleaned by rules. The raw description
-- is the only place the payment method survives: Plaid's
-- merchant_name is already clean ("CHONI MARASOW" carries no Zelle
-- marker), and the raw description is not stored anywhere else.
--
-- Values are the canonical slugs: 'zelle' | 'paypal' | 'venmo' |
-- 'cash_app'. ('cash app' and 'cashapp' both map to 'cash_app'; the
-- app-side p2pMethod returns "cash app" — the stored slug is the DB
-- canonical form.) NULL means "not a P2P payment" — or "not yet
-- derived" for rows ingested before this column existed. A later
-- Plaid re-delivery fills the marker in (the update path only sets
-- it when a method is derived, so a manually set value is never
-- blanked by a re-delivery whose raw name carries no signal).
--
-- The app-side icon/filter (commit 58ae360) still keys off the
-- merchant name; this column is the canonical source the app can
-- read once it selects/decodes it (a small app change, not in this
-- file). No weekly math reads this column — it is a display/filter
-- tag only, independent of kind (charge/income/excluded).
--
-- Idempotent: safe to re-run. Apply via the supabase_sql helper or
-- the dashboard SQL editor.
--
-- Verification (after applying):
--   select column_name, data_type, is_nullable
--     from information_schema.columns
--     where table_schema = 'public' and table_name = 'transactions'
--       and column_name = 'p2p_method';
-- Expect one row: p2p_method, text, YES.
--   select count(*) from transactions where p2p_method is not null;
-- Expect 0 until a P2P transaction is (re-)ingested or set by hand.

alter table public.transactions
  add column if not exists p2p_method text;

-- Guard the value set. A bad value is a bug, not data — reject it
-- rather than storing it. The column is nullable, so non-P2P rows
-- (the overwhelming majority) are unaffected, and a sync insert
-- never fails on this constraint unless the code itself passes a
-- bad slug.
do $$
begin
  if not exists (
    select 1 from pg_constraint where conname = 'transactions_p2p_method_check'
  ) then
    alter table public.transactions
      add constraint transactions_p2p_method_check
      check (p2p_method is null or p2p_method in ('zelle', 'paypal', 'venmo', 'cash_app'));
  end if;
end $$;
