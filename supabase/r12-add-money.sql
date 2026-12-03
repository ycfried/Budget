-- R12 Add Money — APPLIED LIVE Nov 3, 2026 (R12 chain: A1 grants,
-- dedupe, R3 nicknames, R12, R13, Amazon merge — all six files
-- applied in order via the SQL editor and verified. R4-BE-2,
-- Nov 9, 2026 — the "PREPARED ONLY" header this file carried
-- before is stale). Do NOT re-apply blindly: add_fund_money is
-- idempotent on the client key, but re-apply only if a live probe
-- shows the live body has drifted from this file, and reconcile
-- first.
--
-- What it adds: logging cash the admin already deposited into checking
-- as Extra Fund money. The admin-only RPC add_fund_money is the only
-- write path; it touches only the fund tables and the audit log:
--   * fund_topups — one row per top-up (the auditable record), with
--     the split stored on the row itself (covered is always 0 now);
--   * fund_ledger — one 'adjustment' row for the full amount
--     (confirmed top-ups only; pending top-ups write no ledger row);
--   * households.fund_shortfall_cents — untouched by top-ups
--     (shortfall-first removed, F-01);
--   * audit_log — one row stating the full split.
-- It never changes weekly allowance, spending, debt, locked weeks, or
-- any transaction row, and no bank sync ever calls it: a deposit that
-- arrives by bank sync does NOT become fund money on its own. The
-- client must send the same client key when retrying one submit, so
-- a double-tap or a retried request can never double-credit: a replay
-- returns the stored split and moves no money.
--
-- The split (F-01, Dec 1, 2026 — shortfall-first REMOVED; the Nov 3
-- shortfall-first rule is gone): a top-up simply adds the full amount
-- to the fund (v_covered := 0, v_added := p_amount_cents). The
-- shortfall is never reduced by a top-up. A top-up may also be
-- recorded as pending (p_confirmed = false): the row is recorded
-- only, with no ledger row and no shortfall change, until confirmed.
-- The fund_topups row and audit row record the whole top-up.
-- (Canonical live home for the function itself:
-- supabase/savings-as-spending-fund.sql §(c) — see the note where
-- the body used to live, below.)
-- The fund summary needs no change: Available is the ledger sum, so
-- only the spendable part ever raises it.
begin;
create table if not exists public.fund_topups (
  id uuid primary key default gen_random_uuid(),
  household_id uuid not null references public.households(id) on delete cascade,
  client_key text not null,
  amount_cents integer not null check (amount_cents > 0),
  shortfall_covered_cents integer not null default 0 check (shortfall_covered_cents >= 0),
  fund_added_cents integer not null default 0 check (fund_added_cents >= 0),
  shortfall_after_cents integer not null default 0 check (shortfall_after_cents >= 0),
  note text not null default '',
  created_by uuid references auth.users(id),
  created_at timestamptz not null default now(),
  unique (household_id, client_key)
);
-- I-F7 (Dec 3, 2026): the live fund_topups row carries a status
-- ('confirmed' default, or 'pending' until confirmed) plus who/when
-- confirmed it — columns added after the original Nov 3 apply.
alter table public.fund_topups add column if not exists status text not null default 'confirmed';
alter table public.fund_topups add column if not exists confirmed_at timestamptz;
alter table public.fund_topups add column if not exists confirmed_by uuid references auth.users(id);
alter table public.fund_topups enable row level security;
drop policy if exists "members read own fund topups" on public.fund_topups;
create policy "members read own fund topups"
  on public.fund_topups for select
  using (household_id in (select household_id from public.household_members
                          where user_id = auth.uid()));
grant select on public.fund_topups to authenticated;

-- add_fund_money — REMOVED from this file (Dec 3, 2026, E-F9).
-- The 5-arg live body (p_confirmed, pending path, v_covered := 0)
-- used to live here too (synced by PR #154), but the CANONICAL live
-- home is supabase/savings-as-spending-fund.sql §(c). Two copies of
-- one function is the drift that produced E-F9: this file's old body
-- kept the shortfall-first split long after Dec 1 F-01 removed it
-- live. This file now holds only the fund_topups table DDL above;
-- the function lives there and only there. Do NOT re-add the body
-- here.

commit;
