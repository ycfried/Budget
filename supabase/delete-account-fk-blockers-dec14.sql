-- Delete-account FK blockers, round 2 — Dec 14, 2026 (build 163,
-- App Store Guideline 5.1.1(v) account-deletion rejection).
--
-- WHY: delete-account deletes the caller's auth user FIRST, via the
-- admin API (admin.auth.admin.deleteUser), before memberships and
-- any emptied household. That delete is blocked by every public
-- history row referencing the user under a NO ACTION / RESTRICT
-- foreign key. The Nov 3, 2026 migration
-- (delete-account-fk-migration.sql) re-pointed the nine references
-- known then to ON DELETE SET NULL, but tables/columns added since
-- (or missed then) reintroduced the blocker. Live probe Dec 14,
-- 2026 (pg_constraint, confrelid = auth.users) found exactly nine
-- remaining NO ACTION references in public, and no RESTRICT ones:
--
--   charity_cash_gifts.created_by
--   debt_adjustments.created_by
--   debt_payments.created_by
--   fund_topups.confirmed_by        (created_by already SET NULL)
--   merchant_rule_conflicts.resolved_by
--   merchant_rules.created_by
--   merchant_separations.decided_by
--   p2p_review_items.resolved_by
--   weekly_budget_topups.created_by  (NOT NULL — relaxed below)
--
-- Every other public reference to auth.users is already SET NULL
-- (audit_log.actor, charity_income.created_by,
-- fund_ledger.created_by, fund_requests.requested_by/decided_by,
-- fund_returns.created_by, fund_topups.created_by,
-- households.owner_id, savings_ledger.attested_by,
-- temp_increases.created_by,
-- weekly_allowance_overrides.created_by) or CASCADE
-- (household_members.user_id, notification_preferences.user_id,
-- push_tokens.user_id). There is no public profiles/users table.
--
-- FIX: re-point each of the nine to ON DELETE SET NULL, so deleting
-- an account nulls only the attribution link and the history row
-- (amount, date, note, rule, decision) survives for any remaining
-- household members. Eight columns are already nullable.
-- weekly_budget_topups.created_by is NOT NULL and is relaxed to
-- nullable first: it is attribution only (no server code reads the
-- table at all; the row's meaning is household/week/amount), the
-- same treatment the Nov 3 migration gave its four NOT NULL
-- columns. Dropping NOT NULL cannot break existing inserts, which
-- still supply created_by.
--
-- SAFETY / IDEMPOTENCE: constraint changes only; no row is updated
-- or deleted. Each block looks the FK up by table+column (any
-- name), and drops/re-adds it under the conventional name only if
-- its delete rule is not already SET NULL, so re-running is a
-- no-op. DROP NOT NULL on an already-nullable column is a no-op.
-- One transaction: any failure rolls everything back.

begin;

alter table public.weekly_budget_topups
  alter column created_by drop not null;

do $$
declare
  r record;
  c text;
  d "char";
begin
  for r in
    select * from (values
      ('charity_cash_gifts',     'created_by',   'charity_cash_gifts_created_by_fkey'),
      ('debt_adjustments',       'created_by',   'debt_adjustments_created_by_fkey'),
      ('debt_payments',          'created_by',   'debt_payments_created_by_fkey'),
      ('fund_topups',            'confirmed_by', 'fund_topups_confirmed_by_fkey'),
      ('merchant_rule_conflicts','resolved_by',  'merchant_rule_conflicts_resolved_by_fkey'),
      ('merchant_rules',         'created_by',   'merchant_rules_created_by_fkey'),
      ('merchant_separations',   'decided_by',   'merchant_separations_decided_by_fkey'),
      ('p2p_review_items',       'resolved_by',  'p2p_review_items_resolved_by_fkey'),
      ('weekly_budget_topups',   'created_by',   'weekly_budget_topups_created_by_fkey')
    ) as t(tbl, col, con)
  loop
    select conname, confdeltype into c, d
      from pg_constraint
     where conrelid = ('public.' || r.tbl)::regclass
       and contype = 'f'
       and confrelid = 'auth.users'::regclass
       and pg_get_constraintdef(oid) like '%(' || r.col || ') REFERENCES auth.users%';
    if c is null then
      raise exception 'no FK found for %.% -> auth.users', r.tbl, r.col;
    end if;
    if d <> 'n' then  -- 'n' = SET NULL; 'a' = NO ACTION, 'r' = RESTRICT
      execute format('alter table public.%I drop constraint %I', r.tbl, c);
      execute format(
        'alter table public.%I add constraint %I foreign key (%I) references auth.users(id) on delete set null',
        r.tbl, r.con, r.col);
    end if;
  end loop;
end $$;

commit;

-- Verification (read-only): all nine must show ON DELETE SET NULL,
-- and no public FK to auth.users may remain NO ACTION / RESTRICT.
select conrelid::regclass::text as table_name, conname,
       confdeltype, pg_get_constraintdef(oid) as definition
  from pg_constraint
 where contype = 'f'
   and confrelid = 'auth.users'::regclass
   and connamespace = 'public'::regnamespace
 order by table_name, conname;
