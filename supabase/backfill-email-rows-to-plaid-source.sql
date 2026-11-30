-- backfill-email-rows-to-plaid-source.sql — PREPARED, DO NOT APPLY
-- without the owner's explicit approval.
--
-- PURPOSE (owner rule, Nov 29, 2026 — Plaid over email): the bank
-- (Plaid) record is canonical. Before this rule, plaid-sync's
-- upsert claimed earlier email-alert rows IN PLACE — writing the
-- Plaid ids onto them but leaving source='amex_alert' / 'chase_alert',
-- so the surviving row reads as Email (the live AMAZON $5.30 rows,
-- Nov 23 + Nov 24, are the example: each carries its own
-- plaid_transaction_id but shows Source "Email"). New claims convert
-- the row to source='plaid' automatically (buildBankClaimUpdate in
-- canonical.ts). This file converts the rows the old code already
-- claimed, so they read as the bank records they are.
--
-- WHAT IT DOES (one update, idempotent — re-running changes 0 rows):
--   * source -> 'plaid' for email rows that already carry a
--     plaid_transaction_id;
--   * external_id -> plaid_transaction_id on the same rows, so the
--     row is a full bank row (what plaid-sync writes on claim, and
--     what its step-1 re-delivery match uses). The Gmail message id
--     previously in external_id is not needed on the transaction
--     row — processed_email_ids still tracks the message.
-- WHAT IT DOES NOT DO:
--   * It does NOT touch date, amount, kind, state, or dedupe_hash.
--     (A row the old code already claimed may have had its date
--     moved to the bank's posting date; the original alert date is
--     not recoverable from the row, so this backfill does not try.)
--   * It does NOT merge, exclude, or delete any row, and does NOT
--     create duplicate candidates.
-- GUARDS:
--   * Only rows whose plaid_transaction_id is set (the bank sync
--     actually claimed them).
--   * Only where no OTHER live row already has external_id =
--     that plaid id (protects the partial unique index on
--     external_id; a bank tx claims exactly one row).
--   * Only live rows (excluded=false, state not 'excluded').
-- VERIFY FIRST (read-only): run the SELECT below and confirm the
-- count and the sample rows, then run the UPDATE in a transaction.

-- 1. Dry run: how many rows would change, and which ones.
select id, household_id, merchant, date, amount_cents, card_suffix,
       source, external_id, plaid_transaction_id
  from public.transactions
 where source in ('amex_alert', 'chase_alert')
   and plaid_transaction_id is not null
   and excluded = false
   and state <> 'excluded'
   and not exists (select 1 from public.transactions t2
                    where t2.household_id = transactions.household_id
                      and t2.id <> transactions.id
                      and t2.external_id = transactions.plaid_transaction_id
                      and t2.excluded = false
                      and t2.state <> 'excluded')
 order by date desc;

-- 2. The backfill (run only after the owner approves, in a transaction).
-- begin;
-- update public.transactions
--    set source = 'plaid',
--        external_id = plaid_transaction_id
--  where source in ('amex_alert', 'chase_alert')
--    and plaid_transaction_id is not null
--    and excluded = false
--    and state <> 'excluded'
--    and not exists (select 1 from public.transactions t2
--                     where t2.household_id = transactions.household_id
--                       and t2.id <> transactions.id
--                       and t2.external_id = transactions.plaid_transaction_id
--                       and t2.excluded = false
--                       and t2.state <> 'excluded');
-- commit;
