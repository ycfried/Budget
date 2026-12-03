-- P2P review queue (owner, Nov 30, 2026 — layer 2 of the P2P work).
--
-- THE PROBLEM IT SOLVES: the keyword detector only stamps a payment
-- when the bank's raw description carries the word Zelle/Venmo/etc.,
-- and the teachable rule (PR #115) only covers merchants somebody
-- already taught. A NEW person paid via Zelle still slips through
-- the first time, because nobody has taught the system about them
-- yet. This queue is the safety net: a payment that LOOKS like a
-- person-to-person transfer is flagged ONCE for a human tap, and
-- the answer becomes a rule, so it is never asked again.
--
-- HOW A PAYMENT GETS FLAGGED (plaid-sync, at ingest — the only
-- place the full Plaid record is in hand): ALL of these must hold.
--   * keyword detection found no P2P word, and no rule teaches one;
--   * Plaid's personal_finance_category says TRANSFER_OUT — a
--     transfer, not a purchase (this is the primary gate: "ROYAL
--     FARMS" is two words and a business, but its category is a
--     purchase, so it is never flagged);
--   * the merchant name is person-like: 2–3 capitalized words, no
--     business words, not a charity org, not TOIREMORG.
-- Either signal alone is not enough, and the flag NEVER auto-tags:
-- the queue asks a human, and the human's tap is the truth.
-- A business named like a person ("HAZELLE BAKERY") is answered
-- "Not P2P" once and never asked again.
--
-- 'not_p2p' (new rule value): a taught answer, not a method — "this
-- merchant is never a P2P payment, stop flagging them". It is never
-- stored on transactions (their CHECK allows only the 4 slugs);
-- ingest maps it to null for storage and to "taught" for flagging.
--
-- WHAT:
--   1. merchant_rules.p2p_method also allows 'not_p2p'.
--   2. p2p_review_items table (one open item per transaction).
--   3. resolve_p2p_review_item RPC (admin-only): the answer becomes
--      a rule + stamps the row (or leaves it unstamped for
--      'not_p2p'), and closes the item.
--   4. create/update_merchant_rule overloads accepting p2p_method,
--      so the app's "Mark as Zelle" action can teach a rule
--      directly (the app half of layer 2).
--   5. Seed: the live household's existing unclassified person
--      payments (hand-picked person names only — businesses and
--      charities excluded; the category gate applies going forward,
--      it cannot run over stored rows because the category is not
--      stored).
--
-- ORDER MATTERS: apply this SQL BEFORE the code deploys (the flag
-- helper inserts into p2p_review_items; a missing table would make
-- it silently no-op, and the resolve RPC must exist for the app).
--
-- Idempotent: safe to re-run. Apply via the supabase_sql helper or
-- the dashboard SQL editor.

-- 1. 'not_p2p' joins the taught answers. The transactions CHECK is
-- untouched (4 slugs only).
do $$
begin
  if exists (select 1 from pg_constraint where conname = 'merchant_rules_p2p_method_check') then
    alter table public.merchant_rules drop constraint merchant_rules_p2p_method_check;
  end if;
  alter table public.merchant_rules
    add constraint merchant_rules_p2p_method_check
    check (p2p_method is null or p2p_method in ('zelle', 'paypal', 'venmo', 'cash_app', 'not_p2p'));
end $$;

-- 2. The queue table. One open item per transaction (partial unique
-- index); resolving closes it, and a later re-delivery cannot
-- re-open it for the same transaction (the flag helper inserts
-- best-effort; a conflict is a no-op).
create table if not exists public.p2p_review_items (
  id uuid primary key default gen_random_uuid(),
  household_id uuid not null references public.households(id) on delete cascade,
  transaction_id uuid not null references public.transactions(id) on delete cascade,
  status text not null default 'pending' check (status in ('pending', 'resolved')),
  resolved_method text check (resolved_method is null or resolved_method in ('zelle', 'paypal', 'venmo', 'cash_app', 'not_p2p')),
  resolved_by uuid references auth.users(id),
  created_at timestamptz not null default now(),
  resolved_at timestamptz
);
create unique index if not exists p2p_review_items_open_unique
  on public.p2p_review_items (household_id, transaction_id) where status = 'pending';
create index if not exists p2p_review_items_household_idx
  on public.p2p_review_items (household_id, status, created_at desc);

alter table public.p2p_review_items enable row level security;
drop policy if exists "members read own p2p review items" on public.p2p_review_items;
create policy "members read own p2p review items"
  on public.p2p_review_items for select
  using (household_id in (select household_id from public.household_members
                          where user_id = auth.uid()));
grant select on public.p2p_review_items to authenticated;

-- 3. Resolve one item (admin-only). The answer becomes a rule, so
-- the merchant is never asked about again. A method stamps the row
-- and teaches future rows; 'not_p2p' teaches "never flag this
-- merchant" and leaves the row unstamped. Returns void.
CREATE OR REPLACE FUNCTION public.resolve_p2p_review_item(p_item_id uuid, p_method text)
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO 'public'
AS $function$
declare
  v_item public.p2p_review_items%rowtype;
  v_tx public.transactions%rowtype;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  if p_method is null or p_method not in ('zelle', 'paypal', 'venmo', 'cash_app', 'not_p2p') then
    raise exception 'invalid p2p method: %', p_method;
  end if;
  select * into v_item from public.p2p_review_items where id = p_item_id for update;
  if not found then raise exception 'review item not found'; end if;
  if v_item.status <> 'pending' then raise exception 'review item already resolved'; end if;
  if not exists (select 1 from public.household_members
                 where household_id = v_item.household_id
                   and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  select * into v_tx from public.transactions where id = v_item.transaction_id;
  if not found then raise exception 'transaction not found'; end if;
  -- R-P10 (Dec 3, 2026): the transaction must belong to the
  -- caller's household. The def previously fetched it by id only,
  -- so a crafted item id could stamp a row in another household
  -- (and teach a rule there).
  if v_tx.household_id <> v_item.household_id then
    raise exception 'transaction belongs to another household';
  end if;
  -- Teach the rule (pattern = the merchant as stored; exact match;
  -- display name unchanged). A later answer for the same merchant
  -- overwrites the method; other rule fields (fixed kind, rename)
  -- are preserved by the ON CONFLICT update.
  insert into public.merchant_rules
    (household_id, pattern_text, pattern_key, pattern_squash, match_type,
     display_name, fixed_kind, p2p_method, created_by)
  values
    (v_item.household_id, v_tx.merchant,
     public.merchant_rule_key(v_tx.merchant),
     public.merchant_rule_squash(v_tx.merchant),
     'exact', v_tx.merchant, null, p_method, auth.uid())
  on conflict (household_id, pattern_key, match_type)
  do update set p2p_method = excluded.p2p_method, updated_at = now();
  -- Stamp this row when the answer is a real method. 'not_p2p'
  -- leaves the stored marker alone (null).
  if p_method <> 'not_p2p' then
    update public.transactions set p2p_method = p_method where id = v_tx.id;
  end if;
  update public.p2p_review_items
     set status = 'resolved', resolved_method = p_method,
         resolved_by = auth.uid(), resolved_at = now()
   where id = p_item_id;
end;
$function$;
revoke execute on function public.resolve_p2p_review_item(uuid, text) from public;
grant execute on function public.resolve_p2p_review_item(uuid, text) to authenticated;

-- 4. Rule RPC overloads accepting a P2P method, for the app's
-- "Mark as Zelle" action. Both delegate to the existing RPCs so
-- the admin check and the upsert logic live in exactly one place.
-- Passing null for p_p2p_method leaves the method untouched on
-- create and clears it on update (mirroring how fixed_kind
-- behaves in update_merchant_rule: null clears).
create or replace function public.create_merchant_rule(
  p_household_id uuid, p_pattern text, p_match_type text,
  p_display_name text, p_fixed_kind text, p_p2p_method text)
returns uuid
language plpgsql
security definer
set search_path = public
as $$
declare
  v_id uuid;
begin
  if p_p2p_method is not null and p_p2p_method not in
    ('zelle', 'paypal', 'venmo', 'cash_app', 'not_p2p') then
    raise exception 'invalid p2p method: %', p_p2p_method;
  end if;
  v_id := public.create_merchant_rule(
    p_household_id, p_pattern, p_match_type, p_display_name, p_fixed_kind);
  if p_p2p_method is not null then
    update public.merchant_rules
       set p2p_method = p_p2p_method, updated_at = now()
     where id = v_id;
  end if;
  return v_id;
end;
$$;
revoke execute on function public.create_merchant_rule(uuid, text, text, text, text, text) from public;
grant execute on function public.create_merchant_rule(uuid, text, text, text, text, text) to authenticated;

create or replace function public.update_merchant_rule(
  p_rule_id uuid, p_display_name text, p_fixed_kind text, p_match_type text,
  p_pattern text, p_p2p_method text)
returns void
language plpgsql
security definer
set search_path = public
as $$
begin
  if p_p2p_method is not null and p_p2p_method not in
    ('zelle', 'paypal', 'venmo', 'cash_app', 'not_p2p') then
    raise exception 'invalid p2p method: %', p_p2p_method;
  end if;
  -- NOTE (Nov 30, 2026): the live update_merchant_rule is 5-arg
  -- (p_pattern, mutable, re-applies the rule) — the repo's
  -- merchant-rules.sql still carries the older 4-arg version. This
  -- overload is 6-arg so it cannot collide with the live 5-arg; it
  -- delegates to it, then sets the method. Do NOT re-apply the
  -- repo's merchant-rules.sql as-is: it would clobber the live
  -- 5-arg version.
  perform public.update_merchant_rule(
    p_rule_id, p_display_name, p_fixed_kind, p_match_type, p_pattern);
  update public.merchant_rules
     set p2p_method = p_p2p_method, updated_at = now()
   where id = p_rule_id;
end;
$$;
revoke execute on function public.update_merchant_rule(uuid, text, text, text, text, text) from public;
grant execute on function public.update_merchant_rule(uuid, text, text, text, text, text) to authenticated;

-- 5. Seed: the live household's existing unclassified person
-- payments. Hand-picked person names only — FRAIDA GROSSMAN,
-- MENACHEM KAMINKER, AVRAHAM FRIEDMAN (the $1,000 income, Nov 29),
-- TALIA NIEBLOOM. Businesses (ROYAL FARMS, NORDSTROM RACK, ...),
-- charities (COLEL CHABAD, KEREN HATZEDAKA) and the owner's own
-- name are NOT seeded. The owner answers each once; the answer
-- becomes the rule. (The ingest flagger covers future rows; it
-- cannot backfill these because the Plaid category is not stored.)
insert into public.p2p_review_items (household_id, transaction_id)
select '647d1f23-606f-43af-92e5-1de2f1f34377', t.id
  from public.transactions t
 where t.household_id = '647d1f23-606f-43af-92e5-1de2f1f34377'
   and t.source = 'plaid' and t.state = 'verified' and t.excluded = false
   and t.p2p_method is null
   and t.merchant in ('FRAIDA GROSSMAN', 'MENACHEM KAMINKER', 'AVRAHAM FRIEDMAN', 'TALIA NIEBLOOM')
on conflict (household_id, transaction_id) where status = 'pending' do nothing;
