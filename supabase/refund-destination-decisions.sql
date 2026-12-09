-- Household Budget — refund destination decisions (Dec 9, 2026).
--
-- OWNER APPROVAL (Dec 9, 2026): when a refund is dismissed (Leave
-- Unlinked), the user can choose where the money goes, from all
-- funds on the account. "Yes you should chose where the money goes
-- back, it should give an option of all funds on the account."
--
-- THE 8 DEC 5 QUESTIONS, ANSWERED:
--   (1) Scope: non-split UNLINKED refunds dismissed via Leave
--       Unlinked in Review. Split refunds keep their own decide
--       flow (decide_split_refund_review). Already-linked refunds
--       are out of scope — unlinking returns them to the unlinked
--       pool; the destination choice happens when they are then
--       left unlinked from Review.
--   (2) Destination list (owner): all funds on the account —
--       Spending, Tzedaka, Extra Spending, each ACTIVE event fund,
--       Debt (pay down debt).
--   (3) Money effect per destination:
--       - Spending: status quo — nets against the dated week's
--         charges, capped at that week's charges (excess exposed
--         as unlinked_excess_cents). The decision is recorded
--         but changes nothing in the math.
--       - Extra Spending: fund_ledger credit, kind='refund'
--         (new kind), amount +|refund|, week_start = refund's
--         week. The refund is EXCLUDED from the unlinked walk
--         (compute-week + week-close) so it cannot double-count.
--         Fund Available rises by the refund (FundSummary sums
--         all ledger kinds). It does NOT count toward the
--         set-aside target.
--       - Tzedaka: increases Tzedaka Available by the refund
--         amount, app-side (loadCharity reads the decisions;
--         CharitySummary.refundCreditCents). The refund is
--         EXCLUDED from the unlinked walk. No server money row —
--         charity is app-side; the server computes no charity
--         Given.
--       - Event fund: the event fund's cap rises by the refund
--         (event_funds.amount_cents += |refund|). Event funds
--         are budget caps, not money pots — raising the cap IS
--         "the money goes back to the fund". The refund is
--         EXCLUDED from the unlinked walk.
--       - Debt: debt_payments row, source='refund' (new source),
--         amount = |refund|, week_start = refund's week. The
--         debt balance falls (debt_balance_cents now counts
--         'refund'). The refund is EXCLUDED from the unlinked
--         walk. Refused when the refund exceeds the current
--         debt (same rule as pay_debt_from_fund) or when there
--         is no debt at all.
--   (4) Over-refund cap: non-Spending destinations receive the
--       FULL refund amount (no cap) — the money is real and the
--       fund/debt is a real balance. Spending keeps the existing
--       cap (nets up to the week's charges; excess exposed).
--       This does NOT change R-P9/Q15 (the Spending walk cap).
--   (5) Closed/locked weeks: confirm-first on the refund's dated
--       week (guard_closed_week, via p_confirm_closed_week),
--       with locked-week refusal FIRST (N-F3 pattern: current
--       week > refund week + 35 days → 'week is locked'). Only
--       the refund's dated week matters — there is no purchase
--       week, the refund is unlinked.
--   (6) Final vs changeable: FINAL, like split decisions (no
--       un-decide path). Shown in the Decided tab history
--       ("Decided Refund Destinations"). Admin-only, like every
--       other refund RPC (link_refund, unlink_refund,
--       dismiss_refund_link_suggestion).
--   (7) What "Dismiss" means: dismissing a suggestion pair only
--       hides the suggestion (unchanged). "Leave Unlinked" now
--       opens the destination picker: the user picks where the
--       money goes. Spending = money keeps netting as today.
--       Any other fund = money moves there and stops netting
--       against week charges.
--   (8) Later matching purchase: a Spending decision keeps the
--       refund linkable (linking later just moves it from the
--       unlinked walk to linked restoration — same money, no
--       double-count). A non-Spending decision LOCKS the refund
--       out of linking: auto_link_refund and
--       link_refunds_to_purchase skip it, link_refund refuses
--       ("this refund was decided to go to a fund"). The money
--       already went to the fund; linking it would count twice.
--
-- WHAT THIS FILE DOES:
--   * refund_destination_decisions: one row per decided refund.
--     Unique on refund_id — a second decide raises 'already
--     decided'. The decision is the source of truth for hiding
--     the card from Review (the app filters decided refunds out
--     of refundSuggestions) and for the money effects below.
--   * decide_refund_destination RPC (admin-only, SECURITY
--     DEFINER): validates, locked-refusal, closed-week guard,
--     records the decision, applies the money effect, audits.
--   * fund_ledger kind CHECK gains 'refund'; debt_payments
--     source CHECK gains 'refund'.
--   * debt_balance_cents counts 'refund' payments (live body +
--     one source; the repo debt-fund.sql is stale — it lacks
--     'allowance' and the E-F4 adjustments term, so the live
--     body is reproduced here, not the repo's).
--   * link_refund / auto_link_refund / link_refunds_to_purchase
--     refuse/skip refunds decided to a non-Spending destination
--     (Q8). These are full CREATE OR REPLACE from the LIVE
--     bodies fetched Dec 9, 2026 (the repo refund-linking.sql
--     is stale — it lacks the Dec 3 closed-week guard) — the
--     ONLY change is the decision check; the guard and every
--     other rule are reproduced verbatim.
--
-- COMPANION CHANGES (separate files, same PR):
--   * supabase/functions/compute-week/index.ts + week-close:
--     read refund_destination_decisions and exclude
--     non-Spending-decided refunds from the unlinked walk
--     (mirrors the decidedSplitRefund pattern).
--   * App: destination picker on Leave Unlinked, Decided-tab
--     history, client netting (nonSpendingRefundIds), Tzedaka
--     Available credit (CharitySummary.refundCreditCents).
--
-- Apply via the Supabase SQL editor, in order. Additive, except
-- the three function re-creates (which are verbatim live bodies
-- plus the decision check). Re-running is safe (IF NOT EXISTS /
-- CREATE OR REPLACE guards).

-- ---------------------------------------------------------------------
-- 1. Decision table.
-- ---------------------------------------------------------------------
create table if not exists refund_destination_decisions (
  id uuid primary key default gen_random_uuid(),
  household_id uuid not null references households(id) on delete cascade,
  refund_id uuid not null references transactions(id) on delete cascade,
  destination text not null
    check (destination in ('spending', 'tzedaka', 'extra_spending', 'event_fund', 'debt')),
  fund_id uuid references event_funds(id) on delete set null,
  decided_by uuid,
  decided_at timestamptz not null default now(),
  unique (refund_id),
  -- An event-fund destination names the fund; every other
  -- destination names none.
  check ((destination = 'event_fund' and fund_id is not null)
      or (destination <> 'event_fund' and fund_id is null))
);
create index if not exists refund_destination_decisions_household_idx
  on refund_destination_decisions (household_id);

alter table refund_destination_decisions enable row level security;
drop policy if exists "members read own refund destination decisions" on refund_destination_decisions;
create policy "members read own refund destination decisions"
  on refund_destination_decisions for select
  using (household_id in (select household_id from household_members where user_id = auth.uid()));
grant select on refund_destination_decisions to authenticated;

-- ---------------------------------------------------------------------
-- 2. Money-path CHECK updates.
-- ---------------------------------------------------------------------
-- fund_ledger kind gains 'refund' (Extra Spending destination).
-- Live CHECK (verified Dec 9, 2026): release, allocation,
-- override_allocation, adjustment, reversal, restoration,
-- set_aside, allowance_transfer.
alter table fund_ledger drop constraint if exists fund_ledger_kind_check;
alter table fund_ledger add constraint fund_ledger_kind_check
  check (kind in ('release', 'allocation', 'override_allocation', 'adjustment', 'reversal', 'restoration', 'set_aside', 'allowance_transfer', 'refund'));

-- debt_payments source gains 'refund' (Debt destination).
-- Live CHECK (verified Dec 9, 2026): extra_fund, surplus, clear,
-- allowance.
alter table debt_payments drop constraint if exists debt_payments_source_check;
alter table debt_payments add constraint debt_payments_source_check
  check (source in ('extra_fund', 'surplus', 'clear', 'allowance', 'refund'));

-- ---------------------------------------------------------------------
-- 3. debt_balance_cents counts 'refund' payments.
-- Live body (verified Dec 9, 2026) + one source. A refund paid
-- toward debt reduces the balance exactly like an extra_fund
-- payment does.
-- ---------------------------------------------------------------------
create or replace function public.debt_balance_cents(p_household_id uuid)
returns integer
language plpgsql
stable
set search_path = public
as $$
declare
  v_now date := (now() at time zone 'America/New_York')::date;
  v_cur_week date := v_now - extract(dow from v_now)::int;
  v_close_week date;
  v_outgoing integer;
  v_cuts integer := 0;
  v_payments integer := 0;
  v_adjustments integer := 0;
begin
  select week_start, outgoing_debt_cents into v_close_week, v_outgoing
    from public.week_closes
    where household_id = p_household_id and week_start < v_cur_week
    order by week_start desc limit 1;
  if not found then return 0; end if;
  select coalesce(sum(debt_reduction_cents), 0) into v_cuts
    from public.restoration_entries
    where household_id = p_household_id
      and week_start > v_close_week and week_start <= v_cur_week;
  select coalesce(sum(amount_cents), 0) into v_payments
    from public.debt_payments
    where household_id = p_household_id
      and source in ('extra_fund', 'clear', 'allowance', 'refund')
      and week_start > v_close_week and week_start <= v_cur_week;
  -- E-F4 (Dec 3, 2026): manual Add/Set deltas, same window —
  -- signed, so a Set down is a negative delta and a Set up is
  -- positive. Without this the adjustments were invisible until
  -- the next close, and add_debt/set_debt computed their new
  -- balance from a stale base.
  select coalesce(sum(amount_cents), 0) into v_adjustments
    from public.debt_adjustments
    where household_id = p_household_id
      and week_start > v_close_week and week_start <= v_cur_week;
  return greatest(0, v_outgoing - v_cuts - v_payments + v_adjustments);
end;
$$;

-- ---------------------------------------------------------------------
-- 4. decide_refund_destination(p_refund_id, p_destination,
--    p_fund_id, p_confirm_closed_week) — admin-only.
-- Records the decision (final) and applies the money effect.
-- Returns the destination.
-- ---------------------------------------------------------------------
create or replace function public.decide_refund_destination(
  p_refund_id uuid, p_destination text, p_fund_id uuid default null,
  p_confirm_closed_week boolean default false)
returns text
language plpgsql
security definer
set search_path = public
as $$
declare
  v_ref transactions%rowtype;
  v_ref_week date;
  v_now date;
  v_cur_week date;
  v_amount integer;
  v_fund event_funds%rowtype;
  v_debt integer;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  if p_destination is null
     or p_destination not in ('spending', 'tzedaka', 'extra_spending', 'event_fund', 'debt') then
    raise exception 'invalid destination: % (expected spending, tzedaka, extra_spending, event_fund or debt)', coalesce(p_destination, '');
  end if;
  select * into v_ref from transactions where id = p_refund_id;
  if not found then raise exception 'refund not found'; end if;
  if not exists (select 1 from household_members
                 where household_id = v_ref.household_id and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  if v_ref.kind <> 'refund' then raise exception 'not a refund'; end if;
  if v_ref.excluded is true or v_ref.state in ('excluded', 'reversed') then
    raise exception 'refund is excluded or reversed';
  end if;
  -- Q1 scope: only UNLINKED refunds. A linked refund must be
  -- unlinked first (it then returns to the unlinked pool and can
  -- be decided from Review).
  if v_ref.original_purchase_id is not null then
    raise exception 'refund is already linked — unlink it first';
  end if;
  -- Q6 final: one decision per refund.
  if exists (select 1 from refund_destination_decisions where refund_id = p_refund_id) then
    raise exception 'this refund already has a destination decided';
  end if;
  -- Event-fund destination names a fund in this household.
  if p_destination = 'event_fund' then
    if p_fund_id is null then raise exception 'an event fund destination needs a fund'; end if;
    select * into v_fund from event_funds where id = p_fund_id;
    if not found then raise exception 'fund not found'; end if;
    if v_fund.household_id <> v_ref.household_id then
      raise exception 'fund is in a different household';
    end if;
  elsif p_fund_id is not null then
    raise exception 'a fund is only used with the event_fund destination';
  end if;

  v_amount := abs(v_ref.amount_cents);
  v_ref_week := v_ref.date - extract(dow from v_ref.date)::int;

  -- Q5 closed/locked weeks: locked weeks are REFUSED, not
  -- confirm-first (N-F3 pattern, same as link_refund) — checked
  -- BEFORE the closed-week guard so a locked week can never be
  -- confirmed through. Only the refund's dated week matters.
  v_now := (now() at time zone 'America/New_York')::date;
  v_cur_week := v_now - extract(dow from v_now)::int;
  if v_cur_week > v_ref_week + 35 then
    raise exception 'week is locked: a locked-week transaction cannot be changed here';
  end if;
  perform public.guard_closed_week(v_ref.household_id, v_ref_week, p_confirm_closed_week);

  -- Q3 money effect. Spending records the decision only (the
  -- refund keeps netting in the unlinked walk, as today).
  -- Tzedaka has no server money row (charity is app-side; the
  -- app adds the refund to Tzedaka Available from this decision).
  if p_destination = 'extra_spending' then
    insert into fund_ledger (household_id, kind, amount_cents, week_start, note, created_by)
      values (v_ref.household_id, 'refund', v_amount, v_ref_week,
              'Refund ' || coalesce(v_ref.merchant, '') || ' ' || v_ref.amount_cents::text || ' cents to Extra Spending.',
              auth.uid());
  elsif p_destination = 'event_fund' then
    update event_funds set amount_cents = amount_cents + v_amount where id = p_fund_id;
  elsif p_destination = 'debt' then
    -- Same rule as pay_debt_from_fund: the amount must fit the
    -- debt that is left. A refund bigger than the debt is refused
    -- with the remaining debt named — pick another destination.
    v_debt := public.debt_balance_cents(v_ref.household_id);
    if v_debt <= 0 then raise exception 'there is no debt to pay'; end if;
    if v_amount > v_debt then
      raise exception 'refund is more than the debt left: % cents', v_debt;
    end if;
    insert into debt_payments (household_id, amount_cents, source, week_start, note, created_by)
      values (v_ref.household_id, v_amount, 'refund', v_ref_week,
              'Refund ' || coalesce(v_ref.merchant, '') || ' to debt.', auth.uid());
  end if;

  insert into refund_destination_decisions (household_id, refund_id, destination, fund_id, decided_by)
    values (v_ref.household_id, p_refund_id, p_destination, p_fund_id, auth.uid());
  insert into audit_log (household_id, actor, actor_name, action, detail)
    values (v_ref.household_id, auth.uid(), 'admin', 'Refund destination decided',
            'Refund ' || coalesce(v_ref.merchant, '') || ' ' || v_ref.amount_cents::text
            || ' cents decided to go to ' || p_destination
            || case when p_destination = 'event_fund' then ' (' || coalesce(v_fund.name, '') || ')'
                    else '' end || '.');
  return p_destination;
end;
$$;
revoke execute on function public.decide_refund_destination(uuid, text, uuid, boolean) from public;
grant execute on function public.decide_refund_destination(uuid, text, uuid, boolean) to authenticated;

-- ---------------------------------------------------------------------
-- 5. Link guards (Q8): a refund decided to a fund other than
--    Spending has already had its money moved there — linking it
--    would count the money twice. A Spending decision keeps the
--    refund linkable.
--    These are full CREATE OR REPLACE from the LIVE bodies
--    fetched Dec 9, 2026 (the repo refund-linking.sql is stale —
--    it lacks the Dec 3 closed-week guard). The ONLY change in
--    each is the decision check; the guard and every other rule
--    are reproduced verbatim.
-- ---------------------------------------------------------------------

-- 5a. link_refund: refuse a non-Spending-decided refund.
create or replace function public.link_refund(p_refund_id uuid, p_purchase_id uuid, p_confirm_closed_week boolean DEFAULT false)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  v_ref transactions%rowtype;
  v_pur transactions%rowtype;
  v_linked_total integer;
  v_now date;
  v_cur_week date;
  v_ref_week date;
  v_pur_week date;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  select * into v_ref from transactions where id = p_refund_id;
  if not found then raise exception 'refund not found'; end if;
  select * into v_pur from transactions where id = p_purchase_id;
  if not found then raise exception 'purchase not found'; end if;
  if v_ref.household_id <> v_pur.household_id then raise exception 'refund and purchase are in different households'; end if;
  if not exists (select 1 from household_members
                 where household_id = v_ref.household_id and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  if v_ref.kind <> 'refund' then raise exception 'not a refund'; end if;
  if v_pur.kind not in ('charge', 'fund_charge') then raise exception 'not a purchase'; end if;
  if v_ref.excluded is true or v_ref.state in ('excluded', 'reversed') then raise exception 'refund is excluded or reversed'; end if;
  if v_pur.excluded is true or v_pur.state in ('excluded', 'reversed') then raise exception 'purchase is excluded or reversed'; end if;
  if v_ref.original_purchase_id is not null then
    if v_ref.original_purchase_id = p_purchase_id then return p_purchase_id; end if;
    raise exception 'refund is already linked — unlink it first';
  end if;
  -- Refund destination decision (Dec 9, 2026, Q8): a refund
  -- decided to a fund other than Spending has already had its
  -- money moved there — linking it now would count the money
  -- twice. A Spending decision keeps the refund linkable.
  if exists (select 1 from refund_destination_decisions
             where refund_id = p_refund_id and destination <> 'spending') then
    raise exception 'this refund was decided to go to a fund — it cannot be linked';
  end if;
  -- P2-N8: the suffixes must match exactly, and a NULL suffix on
  -- either side is a mismatch, not a match. The old `<>` test
  -- passed on NULL (NULL <> anything is NULL, not true), so a
  -- refund with an unknown card could be linked to any purchase.
  if v_ref.card_suffix is null or v_pur.card_suffix is null
     or v_ref.card_suffix <> v_pur.card_suffix then
    raise exception 'refund and purchase are on different cards';
  end if;
  if v_pur.date > v_ref.date then raise exception 'purchase is after the refund'; end if;
  -- P2-N9 (same class as the auto-link lock): lock the purchase row
  -- before reading the linked total it gates, so two concurrent
  -- manual links to the same purchase cannot both pass the fit
  -- check. P2-N6: the total counts only live linked refunds —
  -- trashed/reversed ones no longer consume the purchase's room.
  perform 1 from transactions where id = p_purchase_id for update;
  select coalesce(sum(abs(amount_cents)), 0) into v_linked_total from transactions
    where original_purchase_id = p_purchase_id
      and kind = 'refund'
      and excluded is not true and state not in ('excluded', 'reversed');
  if abs(v_ref.amount_cents) + v_linked_total > v_pur.amount_cents then
    raise exception 'refund is more than the purchase has left to refund';
  end if;
  -- Closed-Week Guard (Dec 3, 2026, v1): linking moves the refund
  -- from netting against its own week's charges to restoring the
  -- purchase's week, so BOTH weeks' math can move. Guard on either
  -- week being closed (earliest closed week reported); needs the
  -- caller's explicit confirmation (see closed-week-guard.sql).
  -- Placed after the fit checks, so a link that cannot happen anyway
  -- still reports its own reason.
  v_ref_week := v_ref.date - extract(dow from v_ref.date)::int;
  v_pur_week := v_pur.date - extract(dow from v_pur.date)::int;
  -- N-F3 (Dec 3, 2026): locked weeks are REFUSED, not
  -- confirm-first — a locked week's math is frozen. Checked BEFORE
  -- the closed-week guard so a locked week can never be confirmed
  -- through. Both weeks matter: linking moves the refund between
  -- the refund's week and the purchase's week.
  v_now := (now() at time zone 'America/New_York')::date;
  v_cur_week := v_now - extract(dow from v_now)::int;
  if v_cur_week > v_ref_week + 35 or v_cur_week > v_pur_week + 35 then
    raise exception 'week is locked: a locked-week transaction cannot be changed here';
  end if;
  perform public.guard_closed_weeks(v_ref.household_id, v_ref_week, v_pur_week, p_confirm_closed_week);
  update transactions set original_purchase_id = p_purchase_id where id = p_refund_id;
  return p_purchase_id;
end;
$$;
revoke execute on function public.link_refund(uuid, uuid, boolean) from public;
grant execute on function public.link_refund(uuid, uuid, boolean) to authenticated;

-- 5b. auto_link_refund: skip a non-Spending-decided refund.
create or replace function public.auto_link_refund(p_refund_id uuid)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  v_ref transactions%rowtype;
  v_cand_id uuid;
  v_cand_count integer;
  v_cand_amount integer;
  v_linked_total integer;
begin
  select * into v_ref from transactions where id = p_refund_id;
  if not found then return null; end if;
  if v_ref.kind <> 'refund' then return null; end if;
  if v_ref.excluded is true or v_ref.state in ('excluded', 'reversed') then return null; end if;
  if v_ref.original_purchase_id is not null then return null; end if;
  -- Refund destination decision (Dec 9, 2026, Q8): a refund
  -- decided to a fund other than Spending is never auto-linked —
  -- its money already went there. A Spending decision stays
  -- linkable.
  if exists (select 1 from refund_destination_decisions
             where refund_id = p_refund_id and destination <> 'spending') then
    return null;
  end if;

  -- BUG FIX (Nov 9, 2026): max(uuid) does not exist in Postgres
  -- (ERROR 42883 live) — the old `max(c.id)` made EVERY call to
  -- this function error out, so live auto-linking never worked;
  -- ingestion calls it best-effort, so the error was swallowed and
  -- refunds arrived unlinked. array_agg is uuid-safe; the picked id
  -- is only used when the count is exactly 1, so the arbitrary
  -- element of the array is never trusted.
  select count(*), (array_agg(c.id))[1] into v_cand_count, v_cand_id
  from transactions c
  where c.household_id = v_ref.household_id
    and c.kind in ('charge', 'fund_charge')
    and c.excluded is not true
    and c.state not in ('excluded', 'reversed')
    and c.card_suffix = v_ref.card_suffix
    and public._same_normalized_merchant(c.merchant, v_ref.merchant)
    and c.amount_cents = -v_ref.amount_cents
    and c.date <= v_ref.date
    and c.date >= v_ref.date - interval '90 days'
    and (select coalesce(sum(abs(r.amount_cents)), 0) from transactions r
         where r.original_purchase_id = c.id
           and r.kind = 'refund'
           and r.excluded is not true and r.state not in ('excluded', 'reversed')) < c.amount_cents;

  if v_cand_count <> 1 then
    -- F-4 arrival direction (owner-agreed, Nov 23, 2026): the refund
    -- ARRIVED after its purchase was already excluded. Two branches:
    -- (1) a surviving live purchase exists — the live-candidate
    -- search above already links to it (it only ever considers
    -- live purchases; exactly one live match links). That branch
    -- needs no new code, only the test in this file's verification
    -- section to lock it in.
    -- (2) NO live purchase matches (v_cand_count = 0) but exactly
    -- ONE excluded purchase matches the same exact-match rule —
    -- the refund's purchase is gone with no survivor. The refund
    -- then FOLLOWS the purchase into exclusion (state='excluded',
    -- excluded=true, with a pre_exclusion_state snapshot and the
    -- link PRESERVED so restore_transaction can bring it back with
    -- the purchase), instead of staying unlinked and netting
    -- against the current week for a purchase that never counted.
    -- Ambiguity stays conservative: two-or-more live candidates,
    -- or two-or-more excluded matches, link/exclude NOTHING — the
    -- refund stays unlinked for an admin to link by hand.
    if v_cand_count = 0 then
      declare
        v_exc_count integer;
        v_exc_id uuid;
      begin
        select count(*), (array_agg(c.id))[1] into v_exc_count, v_exc_id
        from transactions c
        where c.household_id = v_ref.household_id
          and c.kind in ('charge', 'fund_charge')
          and c.excluded is true
          and c.state = 'excluded'
          and c.card_suffix = v_ref.card_suffix
          and public._same_normalized_merchant(c.merchant, v_ref.merchant)
          and c.amount_cents = -v_ref.amount_cents
          and c.date <= v_ref.date
          and c.date >= v_ref.date - interval '90 days';
        if v_exc_count = 1 then
          update transactions
             set excluded = true, state = 'excluded',
                 pre_exclusion_state = v_ref.state,
                 exclude_reason = 'Purchase excluded; refund follows the purchase (F-4)',
                 original_purchase_id = v_exc_id
           where id = p_refund_id;
          insert into public.audit_log (household_id, actor, actor_name, action, detail)
          values (v_ref.household_id, null, 'auto-refund-follow',
                  'Refund excluded with purchase',
                  'Refund ' || v_ref.merchant || ' ' || v_ref.amount_cents::text
                  || ' cents excluded: its purchase is excluded with no surviving purchase; '
                  || 'restoring the purchase restores this refund.');
        end if;
      end;
    end if;
    return null;
  end if;
  -- P2-N9: lock the candidate purchase row before trusting the
  -- count above, then re-check the linked total after the lock.
  -- Two refunds for the same purchase racing here could otherwise
  -- both see "not yet fully refunded" and both link. The lock is
  -- held to end of transaction, so the re-check cannot be raced.
  select amount_cents into v_cand_amount from transactions where id = v_cand_id for update;
  if not found then return null; end if;
  select coalesce(sum(abs(r.amount_cents)), 0) into v_linked_total from transactions r
    where r.original_purchase_id = v_cand_id
      and r.kind = 'refund'
      and r.excluded is not true and r.state not in ('excluded', 'reversed');
  if v_linked_total >= v_cand_amount then return null; end if;
  update transactions set original_purchase_id = v_cand_id where id = p_refund_id;
  return v_cand_id;
end;
$$;
revoke execute on function public.auto_link_refund(uuid) from public;
grant execute on function public.auto_link_refund(uuid) to service_role;

-- 5c. link_refunds_to_purchase: skip non-Spending-decided refunds.
create or replace function public.link_refunds_to_purchase(p_purchase_id uuid)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  v_pur transactions%rowtype;
  v_cand_id uuid;
  v_cand_count integer;
begin
  -- P2-N9: lock the purchase row BEFORE counting linked refunds
  -- against it — this row is the serialization point shared with
  -- auto_link_refund and link_refund, so a concurrent linker for
  -- the same purchase blocks here instead of racing the count.
  select * into v_pur from transactions where id = p_purchase_id for update;
  if not found then return null; end if;
  if v_pur.kind not in ('charge', 'fund_charge') then return null; end if;
  if v_pur.excluded is true or v_pur.state in ('excluded', 'reversed') then return null; end if;

  -- BUG FIX (Nov 9, 2026): same max(uuid) 42883 bug as
  -- auto_link_refund above — array_agg is uuid-safe; the picked id
  -- is only used when the count is exactly 1.
  select count(*), (array_agg(r.id))[1] into v_cand_count, v_cand_id
  from transactions r
  where r.household_id = v_pur.household_id
    and r.kind = 'refund'
    and r.excluded is not true
    and r.state not in ('excluded', 'reversed')
    and r.original_purchase_id is null
    and r.card_suffix = v_pur.card_suffix
    and public._same_normalized_merchant(r.merchant, v_pur.merchant)
    and r.amount_cents = -v_pur.amount_cents
    and r.date >= v_pur.date
    and r.date <= v_pur.date + interval '90 days'
    -- Refund destination decision (Dec 9, 2026, Q8): a refund
    -- decided to a fund other than Spending is never linked —
    -- its money already went there. A Spending decision stays
    -- linkable.
    and not exists (select 1 from refund_destination_decisions d
                    where d.refund_id = r.id and d.destination <> 'spending')
    and (select coalesce(sum(abs(x.amount_cents)), 0) from transactions x
         where x.original_purchase_id = v_pur.id
           and x.kind = 'refund'
           and x.excluded is not true and x.state not in ('excluded', 'reversed')) < v_pur.amount_cents;

  if v_cand_count <> 1 then return null; end if;
  update transactions set original_purchase_id = p_purchase_id where id = v_cand_id;
  return v_cand_id;
end;
$$;
revoke execute on function public.link_refunds_to_purchase(uuid) from public;
grant execute on function public.link_refunds_to_purchase(uuid) to service_role;
