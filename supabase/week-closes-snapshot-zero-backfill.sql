-- Backfill week_closes snapshots that carry a default 0 instead of a real policy.
--
-- Dec 2, 2026 debt-inflation incident (PR #147 regression): the snapshot columns
-- (late_adjustment_cents / base_allowance_cents / temp_increase_cents) were added
-- with DEFAULT 0, so every pre-existing close carries base_allowance_cents = 0
-- (and temp_increase_cents = 0). week-close weekPolicy and compute-week trust any
-- non-null snapshot, so a 0 snapshot beat the household's real allowance and the
-- evening walks recomputed past weeks with a $0 allowance, inflating live debt
-- from $4.34 to $1,576.72 (+$400/week). The code guard (0-as-unset in weekPolicy /
-- compute-week) is the durable fix; this backfill cleans stored rows for every
-- household so the snapshot holds the real policy, and the defaults below make
-- "no snapshot" (NULL) distinguishable from "intentionally 0" going forward.
--
-- RULE: snapshot columns must default to NULL, never 0.
--
-- Backfill scope: only rows whose snapshot is 0 AND whose household has a known
-- non-zero base. A household with a NULL or 0 base is left alone (nothing to
-- copy; the code guard falls back to the household value / $375 default anyway).
-- temp_increase_cents is NOT backfilled: a 0 temp snapshot is indistinguishable
-- from "no temp increase", there is no household-level temp to copy, and the code
-- guard recovers a real temp from temp_increases, so stored 0s there are harmless.
-- Idempotent: re-running changes nothing once the 0s are gone.
update public.week_closes wc
set base_allowance_cents = h.base_allowance_cents
from public.households h
where wc.household_id = h.id
  and wc.base_allowance_cents = 0
  and h.base_allowance_cents is not null
  and h.base_allowance_cents <> 0;

alter table public.week_closes alter column base_allowance_cents set default null;
alter table public.week_closes alter column temp_increase_cents set default null;
alter table public.week_closes alter column late_adjustment_cents set default null;
