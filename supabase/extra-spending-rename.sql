-- Extra Spending rename (owner, Dec 1, 2026, 11:23 PM).
--
-- The fund is renamed from "Savings" to "Extra Spending" ("Other
-- Spending" was floated as an alternative — a one-word change if
-- he picks it). Only households that actually call it "Savings"
-- move: 3 rows named "Savings" and 3 households whose custom fund
-- name is "Savings" (live, Proof Household 2, and one other).
-- The 49 Savings rows carrying the default "Extra Fund" keep the
-- default name — the default itself is unchanged
-- (FundsView.swift:85) — and the savings_ledger / "Past savings
-- records" is untouched.
--
-- Applied live Dec 2, 2026. Verify after: 0 rows named 'Savings'
-- with kind='savings'; 3 rows named 'Extra Spending'; fund_names
-- 'fund' = 'Extra Spending' in the same 3 households.

update public.event_funds
   set name = 'Extra Spending'
 where kind = 'savings'
   and name = 'Savings';

update public.households
   set fund_names = jsonb_set(fund_names, '{fund}', '"Extra Spending"'::jsonb, true)
 where fund_names ->> 'fund' = 'Savings';

insert into public.audit_log (household_id, actor, actor_name, action, detail)
select id, null, 'migration', 'Fund renamed',
       'Savings renamed to Extra Spending.'
  from public.households
 where fund_names ->> 'fund' = 'Extra Spending'
   and id in (select household_id from public.event_funds where kind = 'savings');
