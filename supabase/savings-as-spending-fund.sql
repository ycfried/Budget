-- Savings as a spending fund — owner-approved Dec 1, 2026
-- (spec SAVINGS_AS_SPENDING_FUND_SPEC.md §3.1, §3.3, §4.2, §6.1).
--
-- (a) event_funds.kind marks the one permanent ledger-backed Savings
--     fund ('savings') apart from ordinary event funds ('event').
-- (b) One Savings row per household: name from the household's custom
--     fund name (fund_names->>'fund', fall back 'Extra Fund'),
--     duration_type 'lifetime', starts_on today, ends_on NULL,
--     status 'active', amount_cents = the fund_ledger sum at migration
--     (1 cent if the ledger is empty) — informational only; the ledger
--     is the book. (starts_on is NOT NULL on event_funds, so the
--     lifetime fund starts on the migration date.)
-- (c) F-01: add_fund_money and confirm_fund_topup no longer split a
--     top-up shortfall-first. A top-up simply raises the cap:
--     covered = 0, added = the full amount, after = the shortfall
--     unchanged. The ledger always receives the full amount.
--     The fund_shortfall_cents column is NOT dropped here: old builds
--     still read it (FundSummary). It is frozen — nothing writes it
--     after this migration — and the app stops displaying it. Drop it
--     in a later cleanup once those builds are gone.
--
-- Applied live Dec 1, 2026 (see the report for the verification reads).
-- The app half (branch savings-as-spending-fund) is compile-checked
-- only — not merged, not pushed.

-- (a) Marker column.
alter table public.event_funds
  add column if not exists kind text not null default 'event'
  check (kind in ('event', 'savings'));

comment on column public.event_funds.kind is
  'savings = the permanent ledger-backed Savings fund (one per household); event = an ordinary spending fund.';

-- (b) One Savings row per household.
do $$
declare
  h record;
  v_name text;
  v_amount int;
  v_fid uuid;
begin
  for h in select id, fund_names from public.households loop
    if exists (select 1 from public.event_funds f
               where f.household_id = h.id and f.kind = 'savings') then
      continue;
    end if;
    v_name := coalesce(h.fund_names ->> 'fund', 'Extra Fund');
    select coalesce(sum(amount_cents), 0) into v_amount
      from public.fund_ledger where household_id = h.id;
    if v_amount = 0 then v_amount := 1; end if;
    insert into public.event_funds
      (household_id, name, amount_cents, duration_type, duration_days,
       starts_on, ends_on, status, kind)
    values (h.id, v_name, v_amount, 'lifetime', null, current_date, null, 'active', 'savings')
    returning id into v_fid;
    insert into public.audit_log (household_id, actor, actor_name, action, detail)
    values (h.id, null, 'migration', 'Savings fund created',
            'Savings spending fund created by migration: ' || v_name
            || ', cap ' || v_amount::text || ' cents (ledger sum at migration).');
  end loop;
end $$;

-- (c) add_fund_money — a top-up simply raises the cap (F-01).
-- Same signature and same return keys as before; shortfall_covered_cents
-- is always 0 and shortfall_after_cents is the (frozen) shortfall.
create or replace function public.add_fund_money(p_household_id uuid, p_amount_cents integer, p_note text, p_client_key text, p_confirmed boolean default true)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v_shortfall integer;
  v_covered integer;
  v_added integer;
  v_after integer;
  v_key text;
  v_existing fund_topups%rowtype;
  v_note text;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  if p_amount_cents is null or p_amount_cents <= 0 then raise exception 'amount must be positive'; end if;
  if not exists (select 1 from public.household_members
                 where household_id = p_household_id
                   and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  -- Serialize concurrent top-ups against the same household row so
  -- two simultaneous saves cannot both write the same ledger state.
  select fund_shortfall_cents into v_shortfall
    from public.households where id = p_household_id for update;
  if not found then raise exception 'household not found'; end if;
  v_shortfall := coalesce(v_shortfall, 0);
  v_key := nullif(btrim(coalesce(p_client_key, '')), '');
  if v_key is not null then
    select * into v_existing from public.fund_topups
     where household_id = p_household_id and client_key = v_key;
    if found then
      -- Idempotent replay: return the stored row, move no money —
      -- and never confirm a pending row by replaying it.
      return jsonb_build_object(
        'amount_cents', v_existing.amount_cents,
        'shortfall_covered_cents', v_existing.shortfall_covered_cents,
        'fund_added_cents', v_existing.fund_added_cents,
        'shortfall_after_cents', v_existing.shortfall_after_cents,
        'status', v_existing.status,
        'replayed', true);
    end if;
  else
    -- No key supplied (no client should do this): still record the
    -- top-up once, under a fresh key, so the row stays unique.
    v_key := gen_random_uuid()::text;
  end if;
  v_note := left(btrim(coalesce(p_note, '')), 120);
  if coalesce(p_confirmed, true) is false then
    -- Pending: record the row only. No ledger row, no shortfall
    -- change — the money counts for nothing until confirmed.
    insert into public.fund_topups
      (household_id, client_key, amount_cents, shortfall_covered_cents,
       fund_added_cents, shortfall_after_cents, note, created_by, status)
    values (p_household_id, v_key, p_amount_cents, 0, 0, v_shortfall,
            v_note, auth.uid(), 'pending');
    insert into public.audit_log (household_id, actor, actor_name, action, detail)
    values (p_household_id, auth.uid(), 'admin', 'Extra Fund top-up recorded as pending',
            'Manual top-up ' || p_amount_cents::text || ' cents saved as pending — not in checking yet.'
            || case when v_note <> '' then ' Note: ' || v_note else '' end);
    return jsonb_build_object(
      'amount_cents', p_amount_cents,
      'shortfall_covered_cents', 0,
      'fund_added_cents', 0,
      'shortfall_after_cents', v_shortfall,
      'status', 'pending',
      'replayed', false);
  end if;
  -- F-01 (Dec 1, 2026): no shortfall-first split. A top-up simply
  -- raises the cap: the full amount goes to the fund.
  v_covered := 0;
  v_added := p_amount_cents;
  v_after := v_shortfall;
  insert into public.fund_topups
    (household_id, client_key, amount_cents, shortfall_covered_cents,
     fund_added_cents, shortfall_after_cents, note, created_by, status,
     confirmed_at, confirmed_by)
  values (p_household_id, v_key, p_amount_cents, v_covered,
          v_added, v_after, v_note, auth.uid(), 'confirmed',
          now(), auth.uid());
  insert into public.fund_ledger (household_id, kind, amount_cents, note, created_by)
  values (p_household_id, 'adjustment', v_added,
          'Manual top-up: ' || p_amount_cents::text || ' cents added to fund.'
          || case when v_note <> '' then ' Note: ' || v_note else '' end,
          auth.uid());
  insert into public.audit_log (household_id, actor, actor_name, action, detail)
  values (p_household_id, auth.uid(), 'admin', 'Extra Fund top-up recorded',
          'Manual top-up ' || p_amount_cents::text || ' cents: '
          || v_added::text || ' cents added to fund.'
          || case when v_note <> '' then ' Note: ' || v_note else '' end);
  return jsonb_build_object(
    'amount_cents', p_amount_cents,
    'shortfall_covered_cents', v_covered,
    'fund_added_cents', v_added,
    'shortfall_after_cents', v_after,
    'status', 'confirmed',
    'replayed', false);
end;
$function$;

-- (c) confirm_fund_topup — confirming a pending top-up adds the full
-- amount to the fund (F-01). Same signature and return keys as before.
create or replace function public.confirm_fund_topup(p_topup_id uuid)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v_row fund_topups%rowtype;
  v_shortfall integer;
  v_covered integer;
  v_added integer;
  v_after integer;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  select * into v_row from public.fund_topups where id = p_topup_id for update;
  if not found then raise exception 'top-up not found'; end if;
  if not exists (select 1 from public.household_members
                 where household_id = v_row.household_id
                   and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  if v_row.status = 'confirmed' then
    -- Idempotent re-confirm: return the stored split, move nothing.
    return jsonb_build_object(
      'amount_cents', v_row.amount_cents,
      'shortfall_covered_cents', v_row.shortfall_covered_cents,
      'fund_added_cents', v_row.fund_added_cents,
      'shortfall_after_cents', v_row.shortfall_after_cents,
      'status', 'confirmed',
      'replayed', true);
  end if;
  select fund_shortfall_cents into v_shortfall
    from public.households where id = v_row.household_id for update;
  if not found then raise exception 'household not found'; end if;
  v_shortfall := coalesce(v_shortfall, 0);
  -- F-01 (Dec 1, 2026): no shortfall-first split at confirm time
  -- either — the full amount goes to the fund.
  v_covered := 0;
  v_added := v_row.amount_cents;
  v_after := v_shortfall;
  update public.fund_topups
     set status = 'confirmed', confirmed_at = now(), confirmed_by = auth.uid(),
         shortfall_covered_cents = v_covered, fund_added_cents = v_added,
         shortfall_after_cents = v_after
   where id = p_topup_id;
  insert into public.fund_ledger (household_id, kind, amount_cents, note, created_by)
  values (v_row.household_id, 'adjustment', v_added,
          'Manual top-up confirmed: ' || v_row.amount_cents::text || ' cents added to fund.'
          || case when v_row.note <> '' then ' Note: ' || v_row.note else '' end,
          auth.uid());
  insert into public.audit_log (household_id, actor, actor_name, action, detail)
  values (v_row.household_id, auth.uid(), 'admin', 'Extra Fund top-up confirmed',
          'Manual top-up ' || v_row.amount_cents::text || ' cents confirmed in checking: '
          || v_added::text || ' cents added to fund.'
          || case when v_row.note <> '' then ' Note: ' || v_row.note else '' end);
  return jsonb_build_object(
    'amount_cents', v_row.amount_cents,
    'shortfall_covered_cents', v_covered,
    'fund_added_cents', v_added,
    'shortfall_after_cents', v_after,
    'status', 'confirmed',
    'replayed', false);
end;
$function$;

-- (d) reverse_fund_topup — owner, Dec 2, 2026 ("Should also be
-- able to delete/reverse these.."): a top-up row is append-only,
-- never hard-deleted — reversing flips its status to 'reversed'
-- and writes an audit row. A PENDING top-up never moved money
-- (no ledger row), so the flip alone is the whole reversal. A
-- CONFIRMED top-up wrote a +fund_added_cents 'adjustment' ledger
-- row at confirm time, so reversing takes it back out with a
-- compensating 'reversal' ledger row of −fund_added_cents, and
-- refuses when that would take the fund balance negative
-- ('insufficient fund', same message shape as allocate_fund, so
-- the app's insufficient-fund mapping fires). Old pre-F-01 rows
-- that covered a shortfall (shortfall_covered_cents > 0) give
-- that cover back to households.fund_shortfall_cents; new rows
-- never cover a shortfall, so the frozen shortfall is untouched.
-- Same signature and return keys as confirm_fund_topup, so the
-- app reuses AddFundMoneyResult. Re-reversing is idempotent.
-- The status CHECK below gains 'reversed' first — the old
-- ('pending','confirmed') CHECK would reject the flip.
alter table public.fund_topups drop constraint if exists fund_topups_status_check;
alter table public.fund_topups add constraint fund_topups_status_check
  check (status in ('pending', 'confirmed', 'reversed'));

create or replace function public.reverse_fund_topup(p_topup_id uuid)
 returns jsonb
 language plpgsql
 security definer
 set search_path to 'public'
as $function$
declare
  v_row fund_topups%rowtype;
  v_available integer;
  v_taken_back integer;
  v_after integer;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  select * into v_row from public.fund_topups where id = p_topup_id for update;
  if not found then raise exception 'top-up not found'; end if;
  if not exists (select 1 from public.household_members
                 where household_id = v_row.household_id
                   and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  if v_row.status = 'reversed' then
    -- Idempotent re-reverse: return the stored split, move nothing.
    return jsonb_build_object(
      'amount_cents', v_row.amount_cents,
      'shortfall_covered_cents', v_row.shortfall_covered_cents,
      'fund_added_cents', v_row.fund_added_cents,
      'shortfall_after_cents', v_row.shortfall_after_cents,
      'status', 'reversed',
      'replayed', true);
  end if;
  if v_row.status = 'confirmed' then
    select coalesce(sum(amount_cents), 0) into v_available
      from public.fund_ledger where household_id = v_row.household_id;
    v_taken_back := v_row.fund_added_cents;
    if v_taken_back > v_available then
      raise exception 'insufficient fund: available % cents', v_available;
    end if;
    insert into public.fund_ledger (household_id, kind, amount_cents, note, created_by)
    values (v_row.household_id, 'reversal', -v_taken_back,
            'Top-up reversed: ' || v_row.amount_cents::text || ' cents taken out of the fund.'
            || case when v_row.note <> '' then ' Note: ' || v_row.note else '' end,
            auth.uid());
    -- Old split rows only: give the shortfall cover back.
    if v_row.shortfall_covered_cents > 0 then
      update public.households
         set fund_shortfall_cents = coalesce(fund_shortfall_cents, 0) + v_row.shortfall_covered_cents
       where id = v_row.household_id;
    end if;
  else
    -- Pending: no ledger row exists, nothing to take back.
    v_taken_back := 0;
  end if;
  select coalesce(fund_shortfall_cents, 0) into v_after
    from public.households where id = v_row.household_id;
  update public.fund_topups
     set status = 'reversed'
   where id = p_topup_id;
  insert into public.audit_log (household_id, actor, actor_name, action, detail)
  values (v_row.household_id, auth.uid(), 'admin', 'Extra Fund top-up reversed',
          'Manual top-up ' || v_row.amount_cents::text || ' cents reversed'
          || case when v_row.status = 'confirmed'
               then ' — ' || v_taken_back::text || ' cents taken out of the fund.'
               else ' (was pending — no money moved).' end
          || case when v_row.note <> '' then ' Note: ' || v_row.note else '' end);
  return jsonb_build_object(
    'amount_cents', v_row.amount_cents,
    'shortfall_covered_cents', v_row.shortfall_covered_cents,
    'fund_added_cents', v_row.fund_added_cents,
    'shortfall_after_cents', v_after,
    'status', 'reversed',
    'replayed', false);
end;
$function$;
