-- Household Budget — Dec 5, 2026, B-1 backfill-flip (HELD).
--
-- *** DO NOT APPLY without the owner's approval (Monday Dec 7 report). ***
-- The sweep exclusion (audit-dec03-merchant-ingest-fixes.sql §4, merged
-- in the same batch) already protects these rows once deployed, so there
-- is no urgency to run this before Monday.
--
-- WHY: the I-F4(a) flip (a merge flips a provisional kept row to
-- verified) went live Dec 3, 2026, but three rows were merged BEFORE
-- Dec 3, so they never got flipped and no backfill ran. They are still
-- provisional today, and the I-F4 staleness sweep would auto-reverse
-- them once they pass 30 days old (~Dec 18 for the Nov 17 rows,
-- ~Jan 1 for the Dec 1 row) — $260.87 of proven-real spending deleted
-- by a heuristic. The Nov 15–21 week is already closed, so reversing
-- the Croustille rows would also rewrite a closed week's recompute.
--
-- ROWS (verified read-only Dec 5, 2026 — predicate below returns
-- exactly these 3, all in the live household
-- 647d1f23-606f-43af-92e5-1de2f1f34377):
--   CROUSTILLE        $7.90  2026-11-17  a0d4fead-9c82-49ba-9953-f23547f93372
--     canonical of merged identical-charge candidate cfa772a2…
--   CROUSTILLE       $19.28  2026-11-17  5bce74d2-0bd3-4b49-969a-855062e1a512
--     canonical of merged identical-charge candidate ea8a0564…
--   MACKENZIE-CHILDS $233.69 2026-12-01  4577a92b-0376-4e09-ac0d-7950cc1e3a57
--     canonical of merged auto-merge candidate 7f8debcf…
--     (resolved 2026-12-01 23:20 UTC, pre-flip)
--
-- STATEMENT: the same flip the live merge paths already run
-- (merge_bank_email_pair / resolve_duplicate_candidate), applied to
-- any pre-fix strays — same predicate as the audit's blast-radius
-- query (provisional Plaid rows that are canonical in a `merged`
-- duplicate candidate). Expected result: exactly 3 rows updated.
-- Deliberately NOT scoped to the live household id: the predicate
-- itself is the scope, and it returns exactly the 3 rows above.
-- Re-running is a no-op (flipped rows are no longer provisional).
--
-- VERIFY FIRST (read-only — run before applying, expect exactly
-- the 3 rows above):
--   select t.id, t.merchant, t.amount_cents, t.date, t.source, t.state
--     from public.transactions t
--    where t.source = 'plaid'
--      and t.state = 'provisional'
--      and coalesce(t.excluded, false) is not true
--      and exists (
--        select 1 from public.duplicate_candidates c
--         where c.status = 'merged'
--           and c.canonical_transaction_id = t.id
--      )
--    order by t.date, t.amount_cents;
--
-- NOTE: already-reversed rows are NOT resurrected by this statement
-- (they are state='reversed', not provisional). In particular the
-- TOIREM $1.00 Plaid row 21ae3a73… (reversed by the sweep Dec 5
-- 00:00 UTC) is out of scope: it was the canonical of two merged
-- candidates, so under the new sweep exclusion it would NOT have
-- been swept — whether that reversal was correct zombie cleanup or
-- a $1 data loss is a Monday owner question, not settled here.

update public.transactions t
   set state = 'verified'
 where t.source = 'plaid'
   and t.state = 'provisional'
   and coalesce(t.excluded, false) is not true
   and exists (
     select 1 from public.duplicate_candidates c
      where c.status = 'merged'
        and c.canonical_transaction_id = t.id
   );
