-- =====================================================================
-- N4 migration — stored pre-exclusion state.
-- CANONICAL FILE for exclude_transaction + restore_transaction
-- (P1-M3, Nov 8, 2026). The merged restore (snapshot + reversed +
-- refund checks, admin-only) was recorded applied live Nov 5, 2026;
-- this file is the corrected canonical copy — see the restore
-- function's header for the column corrections vs the investigation
-- doc. Do NOT apply supabase/05-transaction-mutation-rpcs.sql in
-- full (reintroduces the N4 date bug, loses refund checks, loses
-- reversed-row handling). APPLIED LIVE Nov 8, 2026 and again
-- Nov 9, 2026, step 1 (R4 §2; R4-BE-2, Nov 9, 2026 — the "do not
-- apply as-is before the live probe" warning this header carried
-- before is spent: the probe happened, and the file is verified
-- live — column exists; restore has the locked-week check, the
-- auto_link_refund re-offer, and original_purchase_id).
-- Replaces the date-reconstruction rule in restore_transaction()
-- (reaudit N4): a pending refund restored after midnight used to
-- come back as 'verified' (posted) with no bank confirmation,
-- because restore guessed the state from the transaction date.
--
-- What changes:
--   * New nullable column transactions.pre_exclusion_state, holding
--     the state the row had immediately before it was excluded
--     ('provisional', 'verified', or 'reversed' — never 'excluded').
--   * exclude_transaction() snapshots v_row.state into that column
--     when the row is not already excluded. Re-excluding an
--     already-excluded row keeps the ORIGINAL snapshot (it does not
--     overwrite it with 'excluded'), so a retried tap cannot clobber
--     the restore target.
--   * restore_transaction() reads the snapshot instead of
--     reconstructing from the date. Rows excluded BEFORE this
--     migration have a NULL snapshot and restore is REFUSED for
--     them ('cannot restore: no prior state recorded') — there is
--     deliberately NO date fallback in the body: the date rule is
--     the exact bug N4 was written to kill (a pending row restored
--     as posted after midnight). Re-exclude/re-restore CANNOT fix
--     a NULL snapshot (re-exclude preserves the original snapshot,
--     NULL included — see exclude below), so the real remedies are
--     (a) a one-off owner-approved repair that sets
--     pre_exclusion_state from evidence for that row and then
--     restores it, or (b) accepting the row as unrestorable
--     (permanently excluded) with Trash UI copy saying so. The
--     23 rows live with NULL snapshots (recorded Nov 8, 2026)
--     are a known limitation, owner decision pending — no
--     backfill, no silent repair. (P2-NEW2, Nov 8, 2026: this
--     header previously promised a date fallback and a
--     re-exclude/re-restore remedy; both were wrong.)
--   * Restore clears the snapshot (NULL) and the reason, as before.
-- Closed-Week Guard (Dec 3, 2026, v1): exclude_transaction and
-- restore_transaction each gain p_confirm_closed_week boolean
-- DEFAULT false (old signatures dropped first — see each function).
-- Nothing else changes: same admin-only checks, same
-- 'transaction is not excluded' guard, same audit rows.
--
-- No secrets, tokens, or keys appear in this file.
-- =====================================================================

alter table transactions
  add column if not exists pre_exclusion_state text;

-- The snapshot is a prior state, never 'excluded' itself. NULL means
-- "excluded before this migration" (date fallback applies).
do $$
begin
  if not exists (
    select 1 from pg_constraint where conname = 'transactions_pre_exclusion_state_check'
  ) then
    alter table transactions
      add constraint transactions_pre_exclusion_state_check
      check (pre_exclusion_state is null
             or pre_exclusion_state in ('provisional', 'verified', 'reversed'));
  end if;
end;
$$;

-- ---------------------------------------------------------------------
-- exclude_transaction(txn_id uuid, reason text) returns void
--   Same as supabase/05-transaction-mutation-rpcs.sql, plus the
--   pre-exclusion snapshot (see header). Blank reasons stay allowed
--   (owner decision 4); re-exclude stays idempotent.
-- ---------------------------------------------------------------------
-- Closed-Week Guard (Dec 3, 2026, v1): signature change — drop the
-- old 2-arg form first (CREATE OR REPLACE cannot change a signature,
-- and leaving the old form would let 2-arg calls bypass the guard).
drop function if exists public.exclude_transaction(uuid, text);
create or replace function public.exclude_transaction(txn_id uuid, reason text, p_confirm_closed_week boolean default false)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_row transactions%rowtype;
  v_now date;
  v_cur_week date;
  v_tx_week date;
  v_refund transactions%rowtype;
  v_survivor uuid;
  v_has_split boolean;
  v_repointed integer := 0;
  v_refunds_excluded integer := 0;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  select * into v_row from transactions where id = txn_id;
  if not found then raise exception 'transaction not found'; end if;
  if not exists (select 1 from household_members
                 where household_id = v_row.household_id and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  -- P1-M2 (Nov 8, 2026): a locked week's transactions are immutable
  -- through the mutation RPCs — the same 35-day rule as
  -- mark_transaction_charity (r13-charity.sql). Locked-week
  -- corrections go through restoration, never a direct edit.
  v_now := (now() at time zone 'America/New_York')::date;
  v_cur_week := v_now - extract(dow from v_now)::int;
  v_tx_week := v_row.date - extract(dow from v_row.date)::int;
  if v_cur_week > v_tx_week + 35 then
    raise exception 'week is locked: a locked-week transaction cannot be changed here';
  end if;
  -- Closed-Week Guard (Dec 3, 2026, v1): excluding a closed week's
  -- row removes it from that week's math, so it needs the caller's
  -- explicit confirmation (see closed-week-guard.sql). Locked weeks
  -- already refused above.
  perform public.guard_closed_week(v_row.household_id, v_tx_week, p_confirm_closed_week);
  update transactions
    set excluded = true, state = 'excluded',
        exclude_reason = coalesce(reason, ''),
        pre_exclusion_state = case
          when v_row.state <> 'excluded' then v_row.state
          else v_row.pre_exclusion_state
        end
    where id = txn_id;
  -- §2.4 (Dec 3, 2026 — owner rule Nov 23, F-1): a refund linked to
  -- this purchase must never net against unrelated charges. When the
  -- excluded row is a purchase, each of its live linked refunds is
  -- re-pointed to a SURVIVING purchase of the same charge — same
  -- household, same kind (so the refund keeps its classification),
  -- same amount, same merchant (squash-compared), same card, with
  -- room left after that purchase's existing linked refunds — or
  -- excluded with the purchase when no survivor exists. Split
  -- purchases are never re-pointed (their refunds are
  -- review-governed); their refunds are only excluded. The refunds'
  -- own week needs no second guard call: they move (or leave) as
  -- part of this one confirmed exclude, not as a separate change.
  -- The linked walks in compute-week/week-close ALSO skip excluded
  -- purchases now, so even a stale link can never net here.
  if v_row.kind = 'charge' or v_row.kind = 'fund_charge' then
    select exists (select 1 from public.split_allocations where transaction_id = txn_id) into v_has_split;
    for v_refund in
      select * from public.transactions
       where household_id = v_row.household_id
         and kind = 'refund' and original_purchase_id = txn_id
         and excluded is distinct from true
         and state in ('verified', 'provisional')
    loop
      v_survivor := null;
      if not v_has_split then
        select p.id into v_survivor
          from public.transactions p
         where p.household_id = v_row.household_id
           and p.id <> txn_id
           and p.kind = v_row.kind
           and p.excluded is distinct from true and p.state <> 'reversed'
           and p.amount_cents = v_row.amount_cents
           and public.merchant_rule_squash(p.merchant) = public.merchant_rule_squash(v_row.merchant)
           and p.card_suffix is not distinct from v_row.card_suffix
           and not exists (select 1 from public.split_allocations s where s.transaction_id = p.id)
           and (p.amount_cents - coalesce(
                 (select sum(abs(r2.amount_cents)) from public.transactions r2
                   where r2.original_purchase_id = p.id and r2.kind = 'refund'
                     and r2.excluded is distinct from true
                     and r2.state in ('verified', 'provisional')), 0))
               >= abs(v_refund.amount_cents)
         order by case when p.date - extract(dow from p.date)::int = v_tx_week then 0 else 1 end,
                  p.date desc
         limit 1;
      end if;
      if v_survivor is not null then
        update public.transactions set original_purchase_id = v_survivor where id = v_refund.id;
        v_repointed := v_repointed + 1;
      else
        update public.transactions
           set excluded = true, state = 'excluded',
               exclude_reason = 'Purchase excluded — refund has no surviving purchase',
               pre_exclusion_state = case
                 when v_refund.state <> 'excluded' then v_refund.state
                 else v_refund.pre_exclusion_state
               end
         where id = v_refund.id;
        v_refunds_excluded := v_refunds_excluded + 1;
      end if;
    end loop;
    if v_repointed + v_refunds_excluded > 0 then
      insert into audit_log (household_id, actor, actor_name, action, detail)
        values (v_row.household_id, auth.uid(), 'admin', 'Linked refunds re-pointed on exclusion',
                v_repointed::text || ' refund(s) re-pointed to a surviving purchase, '
                || v_refunds_excluded::text || ' excluded with the purchase.');
    end if;
  end if;
  insert into audit_log (household_id, actor, actor_name, action, detail)
    values (v_row.household_id, auth.uid(), 'admin', 'Transaction excluded',
            v_row.merchant || ' ' || v_row.amount_cents::text || ' cents excluded'
            || case when reason is not null and btrim(reason) <> ''
                    then ' — reason: ' || reason else ' — no reason given' end || '.');
end;
$$;
revoke execute on function public.exclude_transaction(uuid, text, boolean) from public;
grant execute on function public.exclude_transaction(uuid, text, boolean) to authenticated;

-- ---------------------------------------------------------------------
-- restore_transaction(txn_id uuid) returns void
--   MERGED version (Nov 5, 2026; P1-M3 canonical, Nov 8, 2026):
--   N4's snapshot restore + live's reversed-restore + live's refund
--   checks, admin-only throughout (the only callers are admin-only
--   already, and spec A7 requires admin-only mutations).
--   Accepts state 'excluded' OR 'reversed'; restores the stored
--   pre_exclusion_state; clears excluded / reason / snapshot.
--
--   CORRECTIONS vs SQL_RESTORE_SHORTFALL_INVESTIGATION.md §7 (the
--   doc's verbatim SQL references columns that DO NOT EXIST in the
--   schema — live or repo — and would fail every restore at runtime:
--   refund_of_transaction_id, source_transaction_id, excluded_at,
--   excluded_by, excluded_reason, exclusion_note. None appears in
--   supabase/schema.sql or in the live 21-column probe of Nov 7).
--   The refund check now uses the real linkage column
--   original_purchase_id (P0-1); the UPDATE clears only real
--   columns. If the live body still matches the doc verbatim, it
--   must be replaced with THIS file — probe first, see the
--   live-apply order in the P1 batch report.
--
--   Deliberate (kept from the doc): NO date fallback for a NULL
--   snapshot — raises 'cannot restore: no prior state recorded'
--   instead. The N4 date fallback is the exact bug N4 was written
--   to kill (a pending row restored as posted after midnight). A
--   pre-N4 excluded row with a NULL snapshot cannot be fixed by
--   re-exclude/re-restore (re-exclude preserves the NULL snapshot);
--   see the file header for the real remedies (one-off
--   owner-approved repair, or accept as unrestorable). Do NOT
--   silently re-add the fallback.
--
--   P2-NEW1 (Nov 8, 2026): restore now has the same 35-day locked-
--   week check as exclude/reclassify (P1-M2) — a locked week's
--   transactions are immutable through the mutation RPCs, and
--   restoring an excluded row re-enters it into compute-week's
--   live recompute for that week while week_closes keeps the
--   stored close. CHOICE: raise by default, with a documented
--   escape hatch — NOT a second bypass RPC (that would defeat
--   the lock) and NOT "restore is the sanctioned locked-week
--   path" (that would leave the P1-M2 hole open in reverse: any
--   locked-week row excluded before the week locked could be
--   re-entered at will). The sanctioned locked-week restore is a
--   ONE-OFF OWNER-APPROVED SQL REPAIR, run in the SQL editor
--   only, with an audit row, never from the app:
--     update transactions set excluded = false,
--       state = pre_exclusion_state, exclude_reason = '',
--       pre_exclusion_state = null
--       where id = '<txn-uuid>' and state = 'excluded'
--         and pre_exclusion_state is not null;
--     insert into audit_log (household_id, actor, actor_name,
--       action, detail) values ('<household-uuid>', auth.uid(),
--       'admin', 'Transaction restored (locked-week repair)',
--       'Restored <merchant> <amount> cents to its locked week
--        by owner-approved one-off repair.');
--   The repair refuses NULL snapshots by its own WHERE clause, so
--   it cannot silently resurrect one of the 23 unrestorable rows.
--   P2-N7 (Nov 8, 2026): after a successful restore, the row is
--   re-offered to the refund linker best-effort (below) so a
--   restored refund/purchase pair links without waiting for a
--   re-delivery. Linking never fails the restore.
-- ---------------------------------------------------------------------
-- Closed-Week Guard (Dec 3, 2026, v1): signature change — drop the
-- old 1-arg form first (same reason as exclude above).
drop function if exists public.restore_transaction(uuid);
create or replace function public.restore_transaction(txn_id uuid, p_confirm_closed_week boolean default false)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_row transactions%rowtype;
  v_state text;
  v_original_kind text;
  v_now date;
  v_cur_week date;
  v_tx_week date;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  select * into v_row from transactions where id = txn_id;
  if not found then raise exception 'transaction not found'; end if;
  if not exists (select 1 from household_members
                 where household_id = v_row.household_id and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  -- P2-NEW1 (Nov 8, 2026): same 35-day locked-week check as
  -- exclude/reclassify (P1-M2). A locked-week restore re-enters
  -- the row into compute-week's live recompute while week_closes
  -- keeps the stored close, so it raises here; the sanctioned
  -- locked-week path is the one-off owner-approved SQL repair
  -- documented in this function's header above.
  v_now := (now() at time zone 'America/New_York')::date;
  v_cur_week := v_now - extract(dow from v_now)::int;
  v_tx_week := v_row.date - extract(dow from v_row.date)::int;
  if v_cur_week > v_tx_week + 35 then
    raise exception 'week is locked: a locked-week transaction cannot be changed here';
  end if;
  if v_row.state <> 'excluded' and v_row.state <> 'reversed' then
    raise exception 'transaction is not excluded or reversed';
  end if;
  if v_row.pre_exclusion_state is null then
    raise exception 'cannot restore: no prior state recorded';
  end if;
  -- Refund check (live's rule, via the real linkage column): a
  -- linked refund restores only while its original purchase still
  -- exists. Unlinked refunds (original_purchase_id null) restore
  -- without this check.
  if v_row.kind = 'refund' and v_row.original_purchase_id is not null then
    select kind into v_original_kind from transactions where id = v_row.original_purchase_id;
    if v_original_kind is null then
      raise exception 'cannot restore refund: original transaction is missing';
    end if;
  end if;
  -- Closed-Week Guard (Dec 3, 2026, v1): restoring a closed week's
  -- row re-enters it into that week's math, so it needs the caller's
  -- explicit confirmation (see closed-week-guard.sql). Placed after
  -- the validity checks above, so a restore that cannot happen
  -- anyway still reports its own reason. Locked weeks already
  -- refused above.
  perform public.guard_closed_week(v_row.household_id, v_tx_week, p_confirm_closed_week);
  v_state := v_row.pre_exclusion_state;
  update transactions
    set excluded = false, state = v_state, exclude_reason = '',
        pre_exclusion_state = null
    where id = txn_id;
  insert into audit_log (household_id, actor, actor_name, action, detail)
    values (v_row.household_id, auth.uid(), 'admin', 'Transaction restored',
            v_row.merchant || ' ' || v_row.amount_cents::text || ' cents restored to the week as '
            || case when v_state = 'provisional' then 'pending' else 'posted' end || '.');
  -- P2-N7 (Nov 8, 2026): a restored row can become linkable (it was
  -- excluded when its pair arrived, or its counterpart arrived while
  -- it was in Trash). Offer it to the refund linker best-effort:
  -- a refund links to its purchase, a purchase picks up an earlier
  -- unlinked refund. The linker is SECURITY DEFINER-safe to call
  -- from here (same pattern as approve_fund_request calling
  -- approve_and_allocate), and a linking failure must never fail
  -- the restore, so errors are swallowed deliberately.
  begin
    if v_row.kind = 'refund' then
      perform public.auto_link_refund(txn_id);
    elsif v_row.kind in ('charge', 'fund_charge') then
      perform public.link_refunds_to_purchase(txn_id);
    end if;
  exception when others then
    null;
  end;
end;
$$;
revoke execute on function public.restore_transaction(uuid, boolean) from public;
grant execute on function public.restore_transaction(uuid, boolean) to authenticated;

-- =====================================================================
-- VERIFICATION (commented — run manually after deploy, do NOT run
-- blindly against production data; use a throwaway transaction):
--   -- Column exists:
--   select column_name from information_schema.columns
--    where table_name = 'transactions'
--      and column_name = 'pre_exclusion_state';  -- 1 row
--   -- Exclude snapshots the prior state (as admin, throwaway row):
--   select exclude_transaction('<txn-uuid>', 'test');
--   select state, excluded, pre_exclusion_state from transactions
--    where id = '<txn-uuid>';
--     -- expect: state 'excluded', excluded true,
--     -- pre_exclusion_state = the row's prior state (not 'excluded')
--   -- Restore returns the snapshot, not the date rule:
--   select restore_transaction('<txn-uuid>');
--   select state, excluded, pre_exclusion_state from transactions
--    where id = '<txn-uuid>';
--     -- expect: state = prior state, excluded false,
--     -- pre_exclusion_state null
-- =====================================================================
