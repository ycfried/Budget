-- week_closes.updated_at (Dec 6, 2026) — late-charge notice
-- attribution fix (PR #160 gap).
--
-- The notice must measure "late" against the stored close's LAST
-- RECOMPUTE, not its first creation. The baseline a recompute is
-- compared against is the stored close — the latest recompute —
-- which already includes every transaction that existed when it
-- ran. A transaction created after the first close but before
-- that recompute is already in the baseline, so it cannot explain
-- a change vs the baseline; listing it misattributes a
-- user-caused change (e.g. an exclusion or a fund tag) to a late
-- arrival. That is exactly what happened on Dec 6, 2026: the
-- Nov 29 close was first created ~10:19 AM, recomputed at
-- 12:38/12:42 PM with the MC KENZIE $182.50 charge already in it
-- (debt $261.45), and the owner's approved exclude+tag then
-- dropped the debt to $78.95 — but the notice listed the $182.50
-- charge (created 12:24 PM, after the first creation) as the
-- cause. week-close now stamps updated_at on every recompute
-- (upsert) and reads it as the cutoff, falling back to
-- created_at for closes written before this column existed.
--
-- Backfill to created_at: the conservative fallback — identical
-- behaviour to before until the close is recomputed once, after
-- which updated_at is exact. Do NOT backfill to now(): that
-- would make genuinely late transactions (created after the last
-- recompute but before now) look already-included and suppress
-- legitimate notices. The column is added WITHOUT a default
-- first, so existing rows are NULL for the backfill; the default
-- is set after. (Adding it WITH a default would fill existing
-- rows with now() at ALTER time and the backfill would find no
-- NULLs.)
--
-- Apply via the Supabase SQL editor. Additive only; re-running
-- is safe (IF NOT EXISTS / WHERE guards).

alter table week_closes
  add column if not exists updated_at timestamptz;

update week_closes
  set updated_at = created_at
  where updated_at is null;

alter table week_closes
  alter column updated_at set default now();
