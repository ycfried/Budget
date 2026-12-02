-- reclassify-income-accrual.sql — LIVE v5 (regenerated Dec 2, 2026).
--
-- SOURCE OF TRUTH: the live database. This file was regenerated from
-- pg_get_functiondef (sync_charity_on_reclassify) + pg_get_triggerdef
-- (trg_sync_charity_on_reclassify). Do NOT edit the function body by
-- hand and do NOT re-apply an older version of this file: the pre-v5
-- file was verified-only and would REGRESS live (provisional income
-- would stop accruing on reclassify/restore).
--
-- v5 (live): TO-income accrues for state verified OR provisional
-- (owner rule Nov 22, 2026, build 58 — pending counts toward
-- totals); trigger fires on UPDATE OF kind, excluded, amount_cents,
-- date; re-derive branch (F-5/F-10) keeps the original rate on
-- amount/date corrections; reverse branches have no state guard.
-- The RPC (charity-auto-accrue.sql) is the ingest path and was
-- widened the same day (state NOT IN ('verified','provisional')).
-- Idempotent: CREATE OR REPLACE + DROP TRIGGER IF EXISTS.
--
CREATE OR REPLACE FUNCTION public.sync_charity_on_reclassify()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_rate integer;
  v_old_rate integer;
  v_amount integer;
  v_committed bigint;
  v_old_committed bigint;
  v_id uuid;
  v_do_accrue boolean := false;
  v_do_reverse boolean := false;
  v_do_rederive boolean := false;
  v_cause text;
begin
  -- Decide the direction from the transition. Excluded transitions
  -- are checked first: exclusion wins over a kind change in the same
  -- statement, because an excluded row accrues nothing regardless
  -- of its kind.
  if coalesce(NEW.excluded, false) and not coalesce(OLD.excluded, false) then
    -- v3: the row became excluded -> charity no longer owed.
    v_do_reverse := true;
    v_cause := 'excluded';
  elsif coalesce(OLD.excluded, false) and not coalesce(NEW.excluded, false) and NEW.kind = 'income' then
    -- v3: the row was restored and is income -> charity owed again.
    v_do_accrue := true;
  elsif NEW.kind = 'income' and OLD.kind is distinct from 'income' then
    -- v2: kind changed TO income -> accrue.
    v_do_accrue := true;
  elsif OLD.kind = 'income' and NEW.kind is distinct from 'income' then
    -- v2: kind changed AWAY from income -> reverse.
    v_do_reverse := true;
    v_cause := 'reclassified away from income';
  elsif NEW.kind = 'income' and OLD.kind = 'income'
    and (OLD.amount_cents is distinct from NEW.amount_cents
         or OLD.date is distinct from NEW.date) then
    -- v5 (F-5): the row STAYS income but its amount or date was
    -- corrected (typically a Plaid re-delivery). Re-derive the
    -- linked accrual — never a no-op, never a restatement at the
    -- current rate (see the re-derive block below). A kind change
    -- in the same statement takes the branches above instead.
    v_do_rederive := true;
  else
    return null;
  end if;

  -- Re-derive (v5, F-5 + F-10): the row stays income but its amount
  -- or date was corrected. The existing active accrual (if any) is
  -- reversed and a NEW one is inserted for the NEW amount at the
  -- ORIGINAL rate_bp — the rate locks at income time (F-10), so a
  -- later household rate change never restates this row, and a
  -- correction never re-accrues at the current default rate. When
  -- no active accrual exists, the row accrues fresh at the current
  -- default rate instead (same as the TO-income path — e.g. its
  -- date just crossed into eligibility, or it never accrued). When
  -- the corrected date falls before 2026-11-01 or the corrected
  -- amount is 0, the accrual is reversed and nothing replaces it.
  if v_do_rederive then
    if NEW.state not in ('verified', 'provisional') then return null; end if;
    if coalesce(NEW.excluded, false) then return null; end if;
    select id, amount_cents, rate_bp into v_id, v_amount, v_old_rate
      from public.charity_income
     where household_id = NEW.household_id
       and transaction_id = NEW.id
       and status = 'active';
    if NEW.date < date '2026-11-01' or abs(NEW.amount_cents) <= 0 then
      -- No longer eligible: reverse the old accrual (if any) and stop.
      if v_id is not null then
        v_old_committed := (v_amount::bigint * v_old_rate + 5000) / 10000;
        update public.charity_income set status = 'reversed' where id = v_id;
        insert into public.audit_log (household_id, actor, actor_name, action, detail)
        values (NEW.household_id, null, 'auto-accrual', 'Charity income reversed',
                'Income ' || NEW.merchant || ' ' || v_amount::text || ' cents on ' || OLD.date::text
                || ' at ' || v_old_rate::text || ' basis points was corrected out of eligibility ('
                || case when NEW.date < date '2026-11-01' then 'date before 2026-11-01' else 'amount is zero' end || '); '
                || v_old_committed::text || ' cents deducted from charity owed.');
      end if;
      return null;
    end if;
    if v_id is null then
      -- Never accrued: accrue fresh at the current default rate.
      v_do_accrue := true;
    else
      -- Reverse the old accrual, then insert the corrected one at
      -- the ORIGINAL rate. The reversal frees the partial-unique
      -- slot, so the insert below cannot conflict with it.
      v_old_committed := (v_amount::bigint * v_old_rate + 5000) / 10000;
      begin
        update public.charity_income set status = 'reversed' where id = v_id;
      exception when others then
        raise warning 'reclassify-income-accrual: re-derive reversal failed for transaction % (%): %', NEW.id, NEW.merchant, SQLERRM;
        return null;
      end;
      v_rate := v_old_rate;
      v_amount := abs(NEW.amount_cents);
      v_committed := (v_amount::bigint * v_rate + 5000) / 10000;
      begin
        insert into public.charity_income
          (household_id, source_label, amount_cents, income_date, rate_bp, note, transaction_id, created_by)
        values (NEW.household_id,
                coalesce(nullif(btrim(NEW.merchant), ''), 'Income'),
                v_amount, NEW.date, v_rate, 'Auto-accrued from synced income', NEW.id, null);
      exception when others then
        raise warning 'reclassify-income-accrual: re-derive insert failed for transaction % (%): %', NEW.id, NEW.merchant, SQLERRM;
        return null;
      end;
      begin
        insert into public.audit_log (household_id, actor, actor_name, action, detail)
        values (NEW.household_id, null, 'auto-accrual', 'Charity income corrected',
                'Income ' || NEW.merchant || ' corrected from ' || OLD.amount_cents::text || ' cents on ' || OLD.date::text
                || ' to ' || v_amount::text || ' cents on ' || NEW.date::text
                || ' at the original rate ' || v_rate::text || ' basis points; charity corrected from '
                || v_old_committed::text || ' to ' || v_committed::text || ' cents.');
      exception when others then
        raise warning 'reclassify-income-accrual: re-derive audit row failed for transaction %: %', NEW.id, SQLERRM;
      end;
      return null;
    end if;
    -- Falls through to the accrue block below (v_do_accrue = true)
    -- when there was no active accrual to re-derive.
  end if;

  -- Accrue: TO income, or restored to income. The guards are
  -- re-checked here so a direct invocation cannot accrue wrongly.
  -- Logic unchanged from v2 except v4: provisional income accrues
  -- too (owner rule, Nov 22, 2026 — pending counts toward totals).
  if v_do_accrue then
    if NEW.state not in ('verified', 'provisional') then return null; end if;
    if coalesce(NEW.excluded, false) then return null; end if;
    if NEW.date < date '2026-11-01' then return null; end if;
    select default_rate_bp into v_rate from public.charity_settings where household_id = NEW.household_id;
    v_rate := coalesce(v_rate, 1000);
    -- Income rows store negative cents; the ledger stores positive.
    v_amount := abs(NEW.amount_cents);
    if v_amount <= 0 then return null; end if;
    -- P2-B14: bigint product — the int4 product overflows above ~$21.5k
    -- of income at the 10% default rate (see r13-charity.sql header).
    v_committed := (v_amount::bigint * v_rate + 5000) / 10000;
    begin
      insert into public.charity_income
        (household_id, source_label, amount_cents, income_date, rate_bp, note, transaction_id, created_by)
      values (NEW.household_id,
              coalesce(nullif(btrim(NEW.merchant), ''), 'Income'),
              v_amount, NEW.date, v_rate, 'Auto-accrued from synced income', NEW.id, null)
      on conflict (household_id, transaction_id) where status = 'active' do nothing
      returning id into v_id;
    exception when others then
      -- Fail open: never break the reclassification / restoration
      -- because the accrual failed. The WARNING is visible in the
      -- Postgres logs.
      raise warning 'reclassify-income-accrual: accrual failed for transaction % (%): %', NEW.id, NEW.merchant, SQLERRM;
      return null;
    end;
    if v_id is null then
      -- Already accrued (race, or an ingest-accrued row reclassified
      -- back to income): no duplicate, no second audit row.
      return null;
    end if;
    begin
      insert into public.audit_log (household_id, actor, actor_name, action, detail)
      values (NEW.household_id, null, 'auto-accrual', 'Charity income auto-accrued',
              'Income ' || NEW.merchant || ' ' || v_amount::text || ' cents on ' || NEW.date::text
              || ' at ' || v_rate::text || ' basis points commits ' || v_committed::text || ' cents to charity.');
    exception when others then
      -- The accrual already landed; a failed audit row must not undo
      -- it. The WARNING is visible in the Postgres logs.
      raise warning 'reclassify-income-accrual: audit row failed for transaction %: %', NEW.id, SQLERRM;
    end;
    return null;
  end if;

  -- Reverse: AWAY from income, or excluded. The active
  -- charity_income row linked to this transaction is set to
  -- status='reversed' (append-only; the row stays as a record and
  -- no longer counts toward the committed total). No replacement
  -- row is created, so replaces_id stays NULL — unlike
  -- correct_charity_income, which reverses AND replaces. No state /
  -- excluded / date guards here: the UPDATE only touches an ACTIVE
  -- accrual row if one exists for this transaction, and such a row
  -- exists only if charity was actually accrued from it. If there is
  -- no active row (it never accrued, or it was already reversed),
  -- the UPDATE affects 0 rows and the function no-ops.
  if v_do_reverse then
    begin
      -- At most one row can match: the partial unique index
      -- charity_income_household_transaction_uidx allows only one
      -- ACTIVE accrual per (household_id, transaction_id).
      update public.charity_income
         set status = 'reversed'
       where household_id = NEW.household_id
         and transaction_id = NEW.id
         and status = 'active'
      returning id, amount_cents, rate_bp into v_id, v_amount, v_rate;
    exception when others then
      -- Fail open: never break the reclassification / exclusion
      -- because the reversal failed. The WARNING is visible in the
      -- Postgres logs.
      raise warning 'reclassify-income-accrual: reversal failed for transaction % (%): %', NEW.id, OLD.merchant, SQLERRM;
      return null;
    end;
    if v_id is null then
      -- No active accrual for this transaction (it never accrued:
      -- provisional, excluded, or pre-Nov at ingest — or it was
      -- already reversed). Nothing to deduct, nothing to audit.
      return null;
    end if;
    v_committed := (v_amount::bigint * v_rate + 5000) / 10000;
    begin
      insert into public.audit_log (household_id, actor, actor_name, action, detail)
      values (NEW.household_id, null, 'auto-accrual', 'Charity income reversed',
              'Income ' || OLD.merchant || ' ' || v_amount::text || ' cents on ' || OLD.date::text
              || ' at ' || v_rate::text || ' basis points was ' || v_cause || '; '
              || v_committed::text || ' cents deducted from charity owed.');
    exception when others then
      -- The reversal already landed; a failed audit row must not undo
      -- it. The WARNING is visible in the Postgres logs.
      raise warning 'reclassify-income-accrual: audit row failed for reversal of transaction %: %', NEW.id, SQLERRM;
    end;
    return null;
  end if;

  return null;
end;
$function$

DROP TRIGGER IF EXISTS trg_sync_charity_on_reclassify ON public.transactions;
CREATE TRIGGER trg_sync_charity_on_reclassify AFTER UPDATE OF kind, excluded, amount_cents, date ON public.transactions FOR EACH ROW WHEN ((((new.kind = 'income'::text) AND (old.kind IS DISTINCT FROM 'income'::text) AND (new.state = ANY (ARRAY['verified'::text, 'provisional'::text])) AND (NOT COALESCE(new.excluded, false)) AND (new.date >= '2026-11-01'::date)) OR ((old.kind = 'income'::text) AND (new.kind IS DISTINCT FROM 'income'::text)) OR (new.excluded IS DISTINCT FROM old.excluded) OR (((old.amount_cents IS DISTINCT FROM new.amount_cents) OR (old.date IS DISTINCT FROM new.date)) AND (new.kind = 'income'::text) AND (old.kind = 'income'::text)))) EXECUTE FUNCTION sync_charity_on_reclassify();
