-- set-aside-open-week-backfill.sql — One-time backfill of the
-- set-aside future-weeks lock for the current open week (Dec 3, 2026
-- — FD-A5).
--
-- PROBLEM: set_aside_week_snapshots had 0 rows for all households.
-- The live household's last close was Nov 29 (pre-redesign, week
-- Nov 22); the current week Nov 29–Dec 5 had no snapshot. Until the
-- first post-deploy week-close run writes one, compute-week falls
-- back to live household values — so a set-aside change made today
-- WOULD move the current week's numbers, contradicting the in-app
-- line "Takes effect next week — this week's amount stays $75" and
-- the spec's transition ("the current week keeps the $75 already
-- set"). The lock happens at the first week-close run, not at Sunday
-- 00:00, so the transition week was unguarded.
--
-- FIX: one row per household for the current open week
-- (2026-11-29), carrying the LIVE household values
-- (set_aside_cents = households.weekly_set_aside_cents,
-- mode = households.weekly_set_aside_mode). This locks the current
-- week to the values already in effect, matching the spec's
-- transition. A NULL live amount/mode stays NULL in the snapshot
-- (falls back to live, exactly as a missing row does — same as
-- compute-week's rule). ON CONFLICT DO NOTHING: a snapshot the
-- week-close already wrote (or a re-run of this file) is never
-- overwritten — the lock is insert-if-absent.
--
-- The week is hardcoded (not computed from now()): this migration
-- locks the Dec 3 current week, and must stay that week even if it
-- is applied a day or two late. A late apply is a no-op for math
-- (compute-week reads a closed week's set-aside as 0/off anyway).
--
-- APPLY: verify in the test household FIRST (backfill its open week,
-- confirm compute-week still uses the snapshot after the live value
-- changes), then apply the same file live. Idempotent: re-running
-- changes nothing once the rows exist.
--
-- Verify (read-only):
--   select count(*) from set_aside_week_snapshots
--    where week_start = '2026-11-29';  -- one row per household

insert into public.set_aside_week_snapshots (household_id, week_start, set_aside_cents, mode)
select h.id, date '2026-11-29', h.weekly_set_aside_cents, h.weekly_set_aside_mode
  from public.households h
on conflict (household_id, week_start) do nothing;
