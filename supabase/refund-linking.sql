-- Household Budget — refund → purchase linking (P0-1, Nov 8, 2026).
--
-- PROBLEM (full audit Nov 8, P0-1): nothing anywhere wrote
-- transactions.original_purchase_id, so linked-refund restoration was
-- unreachable for real refunds — every real refund fell into the
-- unlinked fallback and netted against the CURRENT week's charges
-- instead of restoring the locked week it belongs to. The restoration
-- math itself (restoration.mjs, week-close, compute-week) is verified
-- correct; only the link was missing.
--
-- WHAT THIS FILE ADDS — one conservative matcher, used by every
-- ingestion path, plus admin-only manual link/unlink:
--
-- AUTO-LINK RULES (auto_link_refund / link_refunds_to_purchase):
-- A refund is auto-linked to a purchase ONLY when ALL of these hold:
--   * refund kind = 'refund', purchase kind in ('charge', 'fund_charge', 'charity', 'expense');
--   * same household, same card suffix;
--   * normalized merchant equal (UPPER, trimmed, whitespace collapsed —
--     the same normalization as canonical.ts normalizeMerchant);
--   * EXACT amount: purchase.amount_cents = -refund.amount_cents
--     (a full refund only — partial refunds never auto-link);
--   * purchase date on or before the refund date, within 90 days;
--   * the purchase is not already fully refunded (linked refunds so
--     far total less than the purchase amount);
--   * EXACTLY ONE purchase matches. Zero matches or two-or-more
--     matches (e.g. two identical purchases) link NOTHING — the refund
--     stays unlinked for an admin to link by hand. Auto-linking never
--     guesses between lookalikes (same rule as the Nov 3 Amazon case:
--     lookalikes are flagged for admin review, never auto-merged).
-- A charge insert runs the reverse direction (link_refunds_to_purchase)
-- so a refund that arrived BEFORE its purchase still gets linked.
-- Auto-linking is best-effort: ingestion never fails because linking
-- did. A linked provisional refund counts in OPEN-week math (F-1,
-- owner rule Nov 23, 2026 — pending refunds count right away);
-- restoration for LOCKED weeks still counts posted refunds only.
--
-- MANUAL LINK (link_refund / unlink_refund): admin-only, same
-- household, same card suffix, purchase date on or before the refund
-- date, and the refund must fit in what the purchase has left to
-- refund (|refund| + already-linked total <= purchase amount).
-- Merchant equality and the 90-day window are NOT required here —
-- that is the admin's judgment call. Unlink refuses when a
-- restoration entry already exists for the refund (a posted
-- restoration cannot be undone by unlinking).
--
-- P2 FIXES (Nov 8, 2026, R3):
--   * P2-N6 "fully refunded" totals count only live linked refunds:
--     every linked-total subquery filters `excluded is not true and
--     state not in ('excluded','reversed')`, so a trashed or
--     reversed linked refund no longer makes its purchase look
--     fully refunded and block a real refund from linking.
--   * P2-N8 card suffixes must match EXACTLY in manual link,
--     including NULL on either side: a NULL suffix is never a
--     match (the old `<>` test passed on NULL, because NULL <>
--     anything is NULL, not true). Auto-link stays strict the
--     other way: `c.card_suffix = v_ref.card_suffix` can never
--     match a NULL suffix, so auto-link never links a row with
--     an unknown card.
--   * P2-N9 row locks: the candidate purchase row is locked
--     (SELECT ... FOR UPDATE) before the linked total it gates is
--     trusted, and the total is RE-CHECKED after the lock — the
--     B10 pattern. The purchase row is the single serialization
--     point for all three link paths (auto, reverse, manual), so
--     two refunds racing for the same purchase cannot both see
--     "not yet fully refunded" and both link. The refund row
--     itself is deliberately NOT locked first: locking refund-
--     then-purchase in one path and purchase-then-refund in
--     another could deadlock; the over-refund race is on the
--     purchase, and that is what the lock covers.
--   * P2-N14 unlink refuses when a PENDING held_refunds row exists
--     for the refund (a held row with no restoration entry yet):
--     unlinking first would orphan the held row — it would point
--     at a refund that no longer has a purchase, and the release
--     path could never resolve it.
--   * R4-BE-3 (Nov 9, 2026): every linked-total subquery also
--     filters kind = 'refund', so a linked refund reclassified
--     away from 'refund' stops consuming its purchase's refund
--     room. The link itself is kept (original_purchase_id is
--     untouched), so reclassifying back restores the room
--     automatically; no money math changes beyond this filter.
--   * BUG FIX (Nov 9, 2026): `max(uuid)` does not exist in
--     Postgres (ERROR 42883 live) — both candidate picks used
--     `select count(*), max(<alias>.id)`, so EVERY auto-link call
--     errored and live auto-linking never worked (ingestion calls
--     it best-effort, so the error was swallowed). Both picks now
--     use `(array_agg(<alias>.id))[1]`, uuid-safe; the id is only
--     used when the count is exactly 1. Matching rules unchanged.
--   * P2-N7 (call sites): restore_transaction and
--     reclassify_transaction call auto_link_refund /
--     link_refunds_to_purchase best-effort at the end (see
--     n4-pre-exclusion-state.sql and
--     refund-classification-income-kind.sql), so a restored or
--     reclassified pair links without waiting for a re-delivery.
--
-- APPLIED LIVE Nov 9, 2026, step 2 (R4 §2; R4-BE-2, Nov 9, 2026 —
-- the STEP 0 claim below that none of these four functions exists
-- live yet is stale: all four exist live now, verified with the
-- P2-N6/N8/N9/N14 markers).
-- STEP 0 — VERIFY LIVE FIRST (read-only): all four functions exist
-- live. If a re-probe shows any missing or drifted, stop and
-- reconcile before re-applying.
--   select proname from pg_proc where proname in
--     ('auto_link_refund', 'link_refunds_to_purchase', 'link_refund', 'unlink_refund');
-- STEP 1 — Apply this file in the SQL editor, in order. No other file.
--   The Edge Function wiring (plaid-sync, ingest-amex-alert, gmail-poll
--   calling auto_link_refund / link_refunds_to_purchase after insert)
--   ships with the same release; until it is deployed, new refunds
--   still arrive unlinked and only the manual link path is live.
-- The transactions.original_purchase_id column itself already exists
-- (restoration-snapshots.sql:109); this file adds no columns.

-- ---------------------------------------------------------------------
-- Shared match test: normalized merchant equality, as in canonical.ts.
-- ---------------------------------------------------------------------
create or replace function public._same_normalized_merchant(a text, b text)
returns boolean
language sql
immutable
set search_path = public
as $$
  select upper(regexp_replace(btrim(coalesce(a, '')), '\s+', ' ', 'g'))
       = upper(regexp_replace(btrim(coalesce(b, '')), '\s+', ' ', 'g'));
$$;
revoke execute on function public._same_normalized_merchant(text, text) from public;
grant execute on function public._same_normalized_merchant(text, text) to service_role;

-- ---------------------------------------------------------------------
-- auto_link_refund(p_refund_id) — link one refund to its purchase.
-- Returns the purchase id, or NULL when nothing was linked (not a
-- refund, already linked, excluded/reversed, zero or several matches).
-- Never raises for a non-match: ingestion calls it best-effort.
-- ---------------------------------------------------------------------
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
    and c.kind in ('charge', 'fund_charge', 'charity', 'expense')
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
          and c.kind in ('charge', 'fund_charge', 'charity', 'expense')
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

-- ---------------------------------------------------------------------
-- link_refunds_to_purchase(p_purchase_id) — reverse direction: a charge
-- that has just been inserted links one earlier unlinked refund to it.
-- Returns the refund id, or NULL when nothing was linked.
-- ---------------------------------------------------------------------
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
  if v_pur.kind not in ('charge', 'fund_charge', 'charity', 'expense') then return null; end if;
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

-- ---------------------------------------------------------------------
-- repoint_refund_links(p_from_id, p_to_id) — move every live linked
-- refund from one purchase to another (F-4, build 61 audit, Nov 23,
-- 2026). This function was CALLED by cleanup_same_hash_duplicates
-- and plaid-sync's reversal branch but never DEFINED anywhere in
-- the repo — both callers swallowed the "function does not exist"
-- error best-effort, so refunds were silently never re-pointed.
-- Defining it here makes those calls real.
--   * p_to_id NOT NULL: re-point all live refunds linked to
--     p_from_id at p_to_id. The target must be a LIVE purchase in
--     the SAME household, else it raises (a refund must never be
--     left linked to an excluded charge).
--   * p_to_id NULL: UNLINK all refunds linked to p_from_id (the
--     plaid-sync reversal case: the purchase is genuinely reversed
--     with no surviving row, so the refund is unlinked and can
--     re-link or fall to the unlinked fallback instead of restoring
--     nothing).
-- Returns the number of refunds moved / unlinked. SECURITY DEFINER,
-- service_role only (called from Edge Functions and from other
-- SECURITY DEFINER functions); the client never calls it directly.
-- ---------------------------------------------------------------------
create or replace function public.repoint_refund_links(p_from_id uuid, p_to_id uuid)
returns integer
language plpgsql
security definer
set search_path = public
as $$
declare
  v_from_household uuid;
  v_to_household uuid;
  v_count integer;
begin
  select household_id into v_from_household from public.transactions where id = p_from_id;
  if v_from_household is null then return 0; end if;
  if p_to_id is not null then
    select household_id into v_to_household from public.transactions where id = p_to_id;
    if v_to_household is null then
      raise exception 'repoint target purchase not found';
    end if;
    if v_to_household <> v_from_household then
      raise exception 'repoint target is in a different household';
    end if;
    if not exists (select 1 from public.transactions
                    where id = p_to_id and kind in ('charge', 'fund_charge', 'charity', 'expense')
                      and excluded is not true and state not in ('excluded', 'reversed')) then
      raise exception 'repoint target is not a live purchase';
    end if;
    update public.transactions set original_purchase_id = p_to_id
     where original_purchase_id = p_from_id and kind = 'refund';
  else
    update public.transactions set original_purchase_id = null
     where original_purchase_id = p_from_id and kind = 'refund';
  end if;
  get diagnostics v_count = row_count;
  return v_count;
end;
$$;
revoke execute on function public.repoint_refund_links(uuid, uuid) from public;
grant execute on function public.repoint_refund_links(uuid, uuid) to service_role;

-- ---------------------------------------------------------------------
-- link_refund(p_refund_id, p_purchase_id) — admin-only manual link.
-- Same household, same card suffix, purchase on or before the refund,
-- refund fits in what the purchase has left to refund. Merchant
-- equality and the 90-day window are the admin's judgment, not checked.
-- Returns the purchase id. Raises on any failed check.
-- ---------------------------------------------------------------------
create or replace function public.link_refund(p_refund_id uuid, p_purchase_id uuid)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  v_ref transactions%rowtype;
  v_pur transactions%rowtype;
  v_linked_total integer;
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
  if v_pur.kind not in ('charge', 'fund_charge', 'charity', 'expense') then raise exception 'not a purchase'; end if;
  if v_ref.excluded is true or v_ref.state in ('excluded', 'reversed') then raise exception 'refund is excluded or reversed'; end if;
  if v_pur.excluded is true or v_pur.state in ('excluded', 'reversed') then raise exception 'purchase is excluded or reversed'; end if;
  if v_ref.original_purchase_id is not null then
    if v_ref.original_purchase_id = p_purchase_id then return p_purchase_id; end if;
    raise exception 'refund is already linked — unlink it first';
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
  update transactions set original_purchase_id = p_purchase_id where id = p_refund_id;
  return p_purchase_id;
end;
$$;
revoke execute on function public.link_refund(uuid, uuid) from public;
grant execute on function public.link_refund(uuid, uuid) to authenticated;

-- ---------------------------------------------------------------------
-- unlink_refund(p_refund_id) — admin-only manual unlink. Refuses when
-- a restoration entry already exists for the refund (a posted
-- restoration cannot be undone by unlinking), and refuses when a
-- PENDING held_refunds row exists for it (P2-N14 — unlinking would
-- orphan the held row).
-- ---------------------------------------------------------------------
create or replace function public.unlink_refund(p_refund_id uuid)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_ref transactions%rowtype;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  select * into v_ref from transactions where id = p_refund_id;
  if not found then raise exception 'refund not found'; end if;
  if not exists (select 1 from household_members
                 where household_id = v_ref.household_id and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  if v_ref.kind <> 'refund' then raise exception 'not a refund'; end if;
  if v_ref.original_purchase_id is null then raise exception 'refund is not linked'; end if;
  if exists (select 1 from restoration_entries where refund_transaction_id = p_refund_id) then
    raise exception 'this refund already restored a week — it cannot be unlinked';
  end if;
  -- P2-N14: refuse while a PENDING held_refunds row exists for this
  -- refund, even though no restoration entry exists yet. A held row
  -- is excess refund money queued for release/write-off against
  -- the linked purchase; unlinking first would orphan it — it
  -- would point at a refund with no purchase, and the release path
  -- could never resolve it. Resolve (release/write off) the held
  -- row first, then unlink.
  if exists (select 1 from held_refunds where refund_transaction_id = p_refund_id and status = 'pending') then
    raise exception 'this refund has a pending held amount — resolve the held refund first';
  end if;
  update transactions set original_purchase_id = null where id = p_refund_id;
end;
$$;
revoke execute on function public.unlink_refund(uuid) from public;
grant execute on function public.unlink_refund(uuid) to authenticated;

-- =====================================================================
-- VERIFICATION — F-4 (commented, test household only, as an admin;
-- replace <household> with the test household id):
--
-- repoint_refund_links exists now (it was called but never defined
-- before build 64 — both callers swallowed the missing-function
-- error best-effort):
--   select proname from pg_proc where proname = 'repoint_refund_links';
--     -- expect: 1 row
--
-- Branch 1 — refund arrives, purchase excluded as a duplicate, a
-- surviving purchase exists: the refund links to the SURVIVOR.
-- (Setup: two live identical purchases P1/P2, same merchant/amount/
-- card/date; exclude P1 via exclude_transaction; then insert a
-- refund row for the same merchant/amount/card and call
-- auto_link_refund on it — or let ingestion link it.)
--   select auto_link_refund('<refund>');
--     -- expect: returns P2's id (the survivor), not null.
--   select original_purchase_id from transactions where id = '<refund>';
--     -- expect: P2's id.
--
-- Branch 2 — refund arrives, purchase excluded, NO survivor: the
-- refund follows the purchase into exclusion (it must NOT stay
-- unlinked and net against the current week).
-- (Setup: one live purchase P; exclude P via exclude_transaction;
-- then insert a refund row for the same merchant/amount/card and
-- call auto_link_refund on it.)
--   select auto_link_refund('<refund>');
--     -- expect: null (no live purchase to link to).
--   select state, excluded, pre_exclusion_state, original_purchase_id
--     from transactions where id = '<refund>';
--     -- expect: state 'excluded', excluded true,
--     -- pre_exclusion_state = the refund's prior state,
--     -- original_purchase_id = P's id (link preserved).
--   -- Restoring P restores the refund with it (n4
--   -- restore_transaction, F-4): 
--   select restore_transaction('<P>');
--   select state, excluded from transactions where id = '<refund>';
--     -- expect: state = the refund's prior state, excluded false.
-- =====================================================================
