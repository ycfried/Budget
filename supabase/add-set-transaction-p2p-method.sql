-- Set one transaction's P2P method (owner, Nov 30, 2026 — app
-- half of the P2P review queue, layer 2).
--
-- WHY: the Actions sheet's "Mark as Zelle / Venmo / ..." needs to
-- stamp the row it was tapped on, and no existing RPC does that.
-- Every other single-field transaction mutation has its own RPC
-- (set_transaction_event_fund, reclassify_transaction,
-- exclude_transaction); this mirrors set_transaction_event_fund
-- exactly: admin-only, household-scoped, one row, one field.
--
-- `p_method` is one of the 4 stored slugs ('zelle' | 'paypal' |
-- 'venmo' | 'cash_app') or NULL, which clears the marker (the
-- 'not_p2p' answer: the RULE remembers "never flag this merchant",
-- the row itself simply stays unstamped). The rule itself is
-- created by the app's create_merchant_rule 6-arg call; this RPC
-- only stamps the row.
--
-- Idempotent: safe to re-run. Apply via the supabase_sql helper or
-- the dashboard SQL editor.
create or replace function public.set_transaction_p2p_method(
  p_transaction_id uuid,
  p_method text default null
)
returns void
language plpgsql
security definer
set search_path = public
as $$
declare
  v_txn public.transactions%rowtype;
begin
  if auth.uid() is null then raise exception 'not authenticated'; end if;
  if p_method is not null and p_method not in ('zelle', 'paypal', 'venmo', 'cash_app') then
    raise exception 'invalid p2p method: %', p_method;
  end if;
  select * into v_txn from public.transactions where id = p_transaction_id;
  if not found then raise exception 'transaction not found'; end if;
  if not exists (select 1 from public.household_members
                 where household_id = v_txn.household_id
                   and user_id = auth.uid() and role = 'admin') then
    raise exception 'admin only';
  end if;
  update public.transactions set p2p_method = p_method where id = p_transaction_id;
end;
$$;
revoke execute on function public.set_transaction_p2p_method(uuid, text) from public;
grant execute on function public.set_transaction_p2p_method(uuid, text) to authenticated;
