// compute-week — server-side week calculation for the Household Budget app.
// Deployed as a Supabase Edge Function (Deno). The client NEVER computes
// authoritative numbers; it only displays what this function returns.
//
// Auth: the caller sends their Supabase user JWT (Authorization: Bearer).
// The function verifies it, checks the user belongs to the requested
// household (household_members), and returns the week math from the single
// shared engine (engine.mjs alongside this file).
// Role checks: any household member may READ their own week's numbers;
// this function performs no writes, so no admin check is needed here.
//
// FINAL (A2/A4) contract — read before changing the response:
// - Client-supplied D, T, and any legacy credit fields are IGNORED
//   entirely (audit P1-5). D is derived server-side from the latest
//   week_closes row before the requested week, minus restoration debt
//   cuts posted after that close (see below). T is derived server-side
//   from temp_increases for the requested week, unless the week already
//   has a close with a stored snapshot, in which case the snapshot's
//   B/T win (a later allowance change never rewrites a closed week).
// - Weekly allowance override (send-live-bundle): if a
//   weekly_allowance_overrides row exists for the requested week,
//   B is that override and T is 0 (debt still comes off the top).
//   A stored close snapshot still wins over a later override.
// - Week math counts: charges (including provisional charges) net of
//   fund allocations; refunds linked to a purchase in this week
//   (open weeks only — a locked week's refunds go through restoration,
//   never through this week's C), whether VERIFIED or PROVISIONAL
//   (F-1, owner rule Nov 23, 2026: a pending refund counts right
//   away, like a pending charge, and auto-reverses if it disappears
//   via the Plaid removed[] path); unlinked refunds dated in this
//   week (verified or provisional, same rule); and, for the CURRENT
//   week only, unposted late charges from locked weeks (audit P0-9
//   — see week-close for how they freeze into a snapshot when the
//   current week closes).
// - Excluded from math (engine.isExcludedFromMath): excluded rows,
//   state 'reversed', kind 'payment', kind 'cashback'. Provisional
//   REFUNDS COUNT (F-1) — the old P0-12 rule that excluded them is
//   gone. Provisional charges still count. Cash-back reclassified by
//   an admin via the reclassify_transaction RPC counts under its
//   CURRENT kind.
// - A linked refund nets by the OWNER RULE (F-1, Nov 23, 2026), not
//   the audit's fund-first logic: it restores to the classification
//   of the charge it links to — a refund on a spending charge nets
//   in full against C; a refund on a fund charge nets 0 (it goes
//   back to the fund via restoration). NO SPLITS: Cover with Savings
//   is always the WHOLE charge, so linkedRefundNormalPortionCents
//   (fund-first) is MOOT — the walk uses
//   linkedRefundSpendingPortionCents. The Swift list side must
//   compute the same total; the shared fixture is
//   supabase/tests/f1-owner-refund-rule.test.mjs.
// - Split transactions (owner, Dec 1, 2026): a purchase split between
//   Spending and Tzedaka contributes only its Spending parts to C
//   (engine chargeContribution reads split_parts); the Tzedaka parts
//   count as gifts, never as spending. A refund linked to a split
//   purchase never auto-nets in the linked walk — it is held for
//   review (split_refund_review_items); once decided to 'spending'
//   it nets like an unlinked refund in the refund's dated week
//   (up to the week's charges, excess held), and once decided to
//   'tzedaka' it reduces the gift total app-side. The fund-split
//   rule above is unchanged: Cover with Savings is still always the
//   WHOLE charge.
// - C is floored at 0 (FINAL A2). A negative net in an open week (a
//   refund larger than the week's charges) floors here; any amount
//   beyond the original purchase is captured by week-close's held
//   queue, not by this function.
//
// RESPONSE SHAPE (exact — the UI workstream codes against these
// fields and no others; do not add fields without coordinating):
// fund_returns_cents (Dec 6, 2026) IS coordinated: the app agent
// building the Take Money Out destination choice reads it.
// {
//   week_start: "YYYY-MM-DD" (Sunday; a supplied week_start must
//     already be a Sunday, else 400 — P2-B13; omitted → current week),
//   base_cents: B — the week's EFFECTIVE base allowance (owner,
//     Dec 14, 2026, seven-row Weekly Allowance sheet): the stored
//     close snapshot when one exists, else a weekly override when
//     one drives the week, else the household's set base. The sheet
//     leads with this figure so its rows reconcile from the
//     allowance the user set. Coordinated with the app agent
//     building the seven-row sheet, which decodes it optionally.
//   base_available_cents: base capacity left after incoming debt,
//   temp_cents: active temporary increment for the week,
//   carried_debt_cents: incoming debt D carried INTO the week
//     (NOT the engine's carriedDebt output, which is max(0, D - B);
//     the UI asked for "carried debt" and the dashboard's "incoming
//     debt" is D — see S2_NOTES.md for the mapping and the open
//     confirmation item),
//   charges_cents: C (floored net eligible charges),
//   gross_charges_cents / refund_applied_cents (owner, Dec 15,
//     2026): gross spent before refunds and the refund money
//     applied against it (linked portions + unlinked netted),
//     so gross − applied = charges_cents. Net alone hid real
//     purchases: $61.74 spent under a $148.28 unlinked refund
//     read "Spent $0". The unapplied remainder stays in
//     unlinked_excess_cents (held). Coordinated with the app
//     agent, which decodes both optionally.
//   fund_returns_cents: R — money returned from the Extra Spending
//     fund to Spending this week (see above). It is inside
//     available_cents (base + temp + returns − charges); its
//     unspent part becomes surplus at close, never lost. It does
//     NOT reduce the incoming debt and does NOT reduce the
//     set-aside deduction.
//   available_cents: base_available + temp + returns - charges (may be negative),
//   week_locked: boolean (28-day open window, FINAL A4),
//   pending_refund_excluded_cents: F-1 (Nov 23, 2026) — pending
//     refunds now COUNT toward the week's math, so nothing is
//     excluded on this account any more and this field is always 0.
//     Kept in the response shape (the UI codes against these fields)
//     rather than removed; do not read it as "pending refunds held
//     back". The pending-refund cents that ARE counted are visible
//     in the charges total itself.
//   debt_payment_cents: the base allowance paid toward the incoming
//     debt this week (Carried Debt fund, build 29) — the effective
//     payment, capped at the debt and at the base. Under the old
//     model (no rule) it is min(D, B): the base the debt consumed.
// }
// Pre-migration fallbacks: if the restoration-snapshots migration has
// not been applied yet (no snapshot columns, no restoration_entries
// table, no original_purchase_id column), this function still works
// on the old columns and treats linked-refund attribution and
// restoration debt cuts as zero, rather than failing the dashboard.
// Those fallbacks are marked FALLBACK below and disappear once the
// migration is applied.

import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';
import {
  computeWeek, weekStartOf, nyTodayString, addDays, isWeekLocked,
  chargeContribution, hasSplit,
  linkedRefundSpendingPortionCents, restorationDebtCutsAfterClose,
  debtRulePayment, debtPaymentsAfterClose, debtAdjustmentsAfterClose,
  lockedLateChargesTotal, householdWeekAllowance,
} from './engine.mjs';

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
};

// P2-B13: strict Sunday-date check. The regex + round-trip reject
// malformed dates (weekStartOf normalises them instead of failing —
// e.g. 2026-13-45 rolls over to a real date in 2027), and the
// weekStartOf equality rejects non-Sundays.
function isValidWeekStart(s: string): boolean {
  const m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(s);
  if (!m) return false;
  const y = Number(m[1]), mo = Number(m[2]), d = Number(m[3]);
  const dt = new Date(Date.UTC(y, mo - 1, d));
  if (dt.getUTCFullYear() !== y || dt.getUTCMonth() !== mo - 1 || dt.getUTCDate() !== d) return false;
  return weekStartOf(s) === s;
}


// B6 (Nov 9, 2026): the old .limit(10000) silently dropped rows past
// 10,000 — and a single PostgREST response is capped at 1000 rows by
// default, so the cap could bite far earlier, on whichever rows the
// unordered query happened to return. Page through the whole
// household history in 1000-row pages, ordered so pages are stable;
// behaviour is identical below the old cap. withLinkage=false is the
// pre-migration fallback (no original_purchase_id column yet).
async function fetchHouseholdTxns(
  client: any, householdId: string, withLinkage: boolean,
): Promise<{ rows: any[]; error: any }> {
  const cols = withLinkage
    ? 'id, date, amount_cents, kind, state, excluded, fund_allocation_cents, original_purchase_id, event_fund_id, created_at'
    : 'id, date, amount_cents, kind, state, excluded, fund_allocation_cents, event_fund_id, created_at';
  const rows: any[] = [];
  const PAGE = 1000;
  for (let from = 0; ; from += PAGE) {
    const { data, error } = await client.from('transactions')
      .select(cols)
      .eq('household_id', householdId)
      .order('created_at', { ascending: true })
      .order('id', { ascending: true })
      .range(from, from + PAGE - 1);
    if (error) return { rows, error };
    rows.push(...(data ?? []));
    if ((data ?? []).length < PAGE) return { rows, error: null };
  }
}

// Timing-safe string comparison for the service-key check below
// (same helper as gmail-poll / plaid-sync).
function timingSafeEqual(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders });
  }
  try {
    const auth = req.headers.get('Authorization') ?? '';
    if (!auth.startsWith('Bearer ')) {
      return json({ error: 'missing authorization' }, 401);
    }
    const bearer = auth.slice('Bearer '.length);
    const serviceKey = Deno.env.get('SERVICE_ROLE_SECRET') ?? Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? '';
    // Dual auth (Nov 16, 2026): the user-JWT path below is unchanged.
    // The service-key path lets push-notify call compute-week
    // server-to-server for the new-week amount and the over-budget
    // check. The service key already grants full DB access, so this
    // path adds no privilege; the membership check is skipped and
    // reads use the admin client.
    let supabase = createClient(
      Deno.env.get('SUPABASE_URL')!,
      Deno.env.get('SUPABASE_ANON_KEY')!,
      { global: { headers: { Authorization: auth } } },
    );
    const { data: { user } } = await supabase.auth.getUser();
    if (user) {
      // User path — membership checked below.
    } else if (serviceKey && timingSafeEqual(bearer, serviceKey)) {
      supabase = createClient(Deno.env.get('SUPABASE_URL')!, serviceKey);
    } else {
      return json({ error: 'unauthorized' }, 401);
    }

    const body = await req.json().catch(() => ({}));
    const householdId = String(body.household_id ?? '');
    if (!householdId) return json({ error: 'household_id required' }, 400);
    const rawWeek = String(body.week_start ?? '');
    const today = nyTodayString();
    const currentWeekStart = weekStartOf(today);
    // P2-B13 (Nov 8, 2026): a supplied week_start must be a real
    // Sunday date — anything else is a 400, not figures for a week
    // nobody asked for. (Omitted week_start still defaults to the
    // current week.)
    if (rawWeek && !isValidWeekStart(rawWeek)) {
      return json({ error: 'week_start must be a Sunday date (YYYY-MM-DD)' }, 400);
    }
    const weekStart = rawWeek ? weekStartOf(rawWeek) : currentWeekStart;
    // NOTE: body.D, body.T, and any legacy credit fields are
    // deliberately never read here. Server-side derivation only.

    // User path only: the service-key path skips the membership
    // check (the key already grants full DB access).
    if (user) {
      const { data: membership, error: memErr } = await supabase
        .from('household_members')
        .select('role')
        .eq('household_id', householdId)
        .eq('user_id', user.id)
        .maybeSingle();
      if (memErr || !membership) return json({ error: 'not a household member' }, 403);
    }

    const { data: household, error: hhErr } = await supabase
      .from('households')
      .select('base_allowance_cents, weekly_set_aside_cents, weekly_set_aside_mode, created_at')
      .eq('id', householdId)
      .single();
    if (hhErr || !household) return json({ error: 'household not found' }, 404);

    // Plaid historical backfill (owner, Nov 29, 2026): the
    // week-math floor is the HOUSEHOLD's start, not the global
    // Nov 1, 2026. A household created Dec 1, 2027 that backfills
    // Jan–Nov 2027 must not have those rows in any week's math
    // (there was no budget then). The floor never goes earlier
    // than 2026-11-01 (the app's start) and falls back to it when
    // created_at is missing. For the live household (created
    // 2026-11-01) this is identical to the old hardcoded floor.
    // The date is the UTC date of creation; a row dated on the
    // creation day itself is still in the math (the user started
    // that day).
    const householdStartDate = String(household.created_at ?? '').slice(0, 10) || '2026-11-01';
    const weekMathFloor = householdStartDate >= '2026-11-01' ? householdStartDate : '2026-11-01';
    const firstEligibleWeek = weekStartOf(weekMathFloor);

    // Debt repayment rule (Carried Debt fund, build 29): one row per
    // household in debt_settings. A missing table (the SQL not
    // applied yet) means the OLD behaviour — no rule, P defaults to
    // D in the engine. A missing ROW means the default: 25% of the
    // base allowance (the migration backfills existing households;
    // new households get the same default here).
    let debtRule: { mode: string; percentBp?: number; fixedCents?: number } | null = null;
    let debtRuleMissing = false;
    const ruleRes = await supabase
      .from('debt_settings')
      .select('mode, percent_bp, fixed_cents')
      .eq('household_id', householdId)
      .maybeSingle();
    if (ruleRes.error) {
      debtRuleMissing = true;
    } else if (ruleRes.data) {
      debtRule = { mode: ruleRes.data.mode, percentBp: ruleRes.data.percent_bp, fixedCents: ruleRes.data.fixed_cents };
    } else {
      debtRule = { mode: 'percent', percentBp: 2500 };
    }

    // Week closes, with snapshot columns when the migration exists.
    // FALLBACK: without the migration, snapshot fields are null and
    // the live allowance / temp sums below are used instead.
    let closes: any[] = [];
    const closesRes = await supabase
      .from('week_closes')
      .select('week_start, surplus_cents, outgoing_debt_cents, late_adjustment_cents, base_allowance_cents, temp_increase_cents, debt_payment_cents, set_aside_cents, created_at, updated_at')
      .eq('household_id', householdId);
    if (closesRes.error) {
      const retry = await supabase
        .from('week_closes')
        .select('week_start, surplus_cents, outgoing_debt_cents, created_at')
        .eq('household_id', householdId);
      if (retry.error) return json({ error: 'week close read failed' }, 500);
      closes = (retry.data ?? []).map((c: any) => ({ ...c, late_adjustment_cents: 0, base_allowance_cents: null, temp_increase_cents: null, debt_payment_cents: null, set_aside_cents: null }));
    } else {
      closes = closesRes.data ?? [];
    }
    closes = closes.filter((c: any) => c.week_start >= firstEligibleWeek);
    const closeByWeek = new Map(closes.map((c: any) => [c.week_start, c]));
    const thisClose = closeByWeek.get(weekStart);

    // Weekly set-aside (owner, Dec 3, 2026 — set-aside redesign, as
    // reversed Dec 7, 2026): the set-aside is the WEEKLY TARGET going
    // to Extra Spending, and manual "Add from Allowance" transfers
    // are ADDITIONAL to it — they do NOT count toward the target.
    // The week's total deduction for Extra Spending is
    // set-aside + transfers, and the top-up still to come at the
    // close is max(0, set-aside - credited).
    //
    // Future weeks only: the amount + mode in effect when the week STARTED
    // is locked for that whole week (set_aside_week_snapshots, written by
    // week-close when the week opens). A mid-week change only affects the
    // NEXT week — it can never push the current week negative. No snapshot
    // row (pre-redesign week, or the table not yet migrated) falls back to
    // the live household values. A snapshot amount of 0 is a genuine $0,
    // NOT "unset": the table is new, so there are no legacy 0 rows — only
    // a missing row (or a NULL column) falls back. A closed week is frozen
    // by its own snapshot — today's set-aside never rewrites it — so only
    // open weeks are netted.
    //
    // On/off: mode 'off' means no automatic weekly amount (the amount
    // stays saved); manual transfers still work and still leave the
    // allowance. The engine itself is untouched: only the two response
    // fields below are netted, so earnedSurplus / newDebt (which
    // week-close reads from the engine directly) never see the
    // set-aside here — week-close nets the surplus itself (PR #131),
    // exactly once.
    let setAsideSnap: { set_aside_cents?: number | null; mode?: string | null } | null = null;
    if (!thisClose) {
      const snapRes = await supabase
        .from('set_aside_week_snapshots')
        .select('set_aside_cents, mode')
        .eq('household_id', householdId)
        .eq('week_start', weekStart)
        .maybeSingle();
      if (!snapRes.error && snapRes.data) setAsideSnap = snapRes.data;
    }
    // The mode for this week: snapshot first, live household second,
    // 'on' when the column is not yet migrated. A closed week reads as
    // 'off' (its set-aside is 0 below, frozen).
    const setAsideMode = thisClose
      ? 'off'
      : setAsideSnap?.mode ?? household.weekly_set_aside_mode ?? 'on';
    const setAsideOn = setAsideMode === 'on';
    // The set-aside TARGET for this week: 0 for a closed week or when the
    // mode is off; the snapshot amount when the week has one (0 is real);
    // else the live household amount.
    const setAsideCents = !setAsideOn
      ? 0
      : setAsideSnap?.set_aside_cents != null
      ? Math.max(0, setAsideSnap.set_aside_cents)
      : Math.max(0, household.weekly_set_aside_cents ?? 0);

    // Allowance outflows this week (owner, Dec 2, 2026 — allowance
    // as a funding source): a manual debt payment from the allowance
    // (debt_payments source 'allowance') and a one-time transfer to
    // the Extra Spending fund (fund_ledger kind
    // 'allowance_transfer') both leave this week's allowance the
    // moment they are tapped — and only for open weeks (a closed week
    // is frozen by its snapshot). The engine itself is untouched,
    // same as the set-aside: week-close nets the surplus itself,
    // exactly once. A missing table means 0, the old figure.
    // Dec 7, 2026: manual transfers no longer count toward the
    // set-aside target (owner reversal of Model B) — they are
    // additional to it. A manual debt payment goes to the debt fund,
    // never to Extra Spending, so it never counted toward the target
    // either; both outflows leave the allowance in full.
    let fundTransferCents = 0;
    let debtAllowanceCents = 0;
    // Owner, Dec 5, 2026 — the set-aside credit already in the fund:
    // week-close writes the week's top-up into fund_ledger as kind
    // 'set_aside' when the week opens (or on a late close), so the
    // fund can already hold part — or all — of the target before the
    // close. That credit is NOT a manual transfer (it never appears
    // in allowanceOutCents: it was funded from the PRIOR week's
    // surplus, netted there), so it must not be folded into
    // fundTransferCents — but it DOES count toward the target, and
    // the "already moved" / "more at the close" figures must count
    // it, or the screen undercounts what's moved and overstates
    // what's still to come (live, Dec 5: $50 manual + $25 credit
    // already in the fund read as "$50 moved, $25 more"). Manual
    // transfers are separate: they are additional to the target
    // (owner, Dec 7, 2026), so they never shrink the remaining
    // top-up below.
    let setAsideCreditedCents = 0;
    if (!thisClose) {
      const allowPayRes = await supabase
        .from('debt_payments')
        .select('amount_cents')
        .eq('household_id', householdId)
        .eq('source', 'allowance')
        .eq('week_start', weekStart);
      if (!allowPayRes.error) {
        debtAllowanceCents += (allowPayRes.data ?? []).reduce((s: number, p: any) => s + (p.amount_cents ?? 0), 0);
      }
      const allowTrRes = await supabase
        .from('fund_ledger')
        .select('amount_cents')
        .eq('household_id', householdId)
        .eq('kind', 'allowance_transfer')
        .eq('week_start', weekStart);
      if (!allowTrRes.error) {
        fundTransferCents += (allowTrRes.data ?? []).reduce((s: number, r: any) => s + (r.amount_cents ?? 0), 0);
      }
      const setAsideCrRes = await supabase
        .from('fund_ledger')
        .select('amount_cents')
        .eq('household_id', householdId)
        .eq('kind', 'set_aside')
        .eq('week_start', weekStart);
      if (!setAsideCrRes.error) {
        setAsideCreditedCents += (setAsideCrRes.data ?? []).reduce((s: number, r: any) => s + (r.amount_cents ?? 0), 0);
      }
    }
    const allowanceOutCents = fundTransferCents + debtAllowanceCents;
    // Additive deduction (owner, Dec 7, 2026 — reversal of Model B):
    // the full set-aside target PLUS what already left the
    // allowance. Total = set-aside + transfers + debt payments
    // from the allowance when ON; just the outflows when OFF (the
    // target is already 0 then). This is the ALLOWANCE side — the
    // $25 credit above never left this week's allowance (it came
    // from the prior week's surplus), so the deduction must NOT
    // subtract it: the allowance still gives up the full target
    // slice, or the user could spend money the fund already holds.
    const setAsideDeductionCents = setAsideOn ? setAsideCents : 0;
    const totalAllowanceDeductionCents = setAsideDeductionCents + allowanceOutCents;
    // Display (owner, Dec 5, 2026, as amended Dec 7, 2026): the
    // top-up still to be CREDITED at the close — max(0, target −
    // credited). Manual transfers are additional to the target, so
    // they no longer shrink the remaining top-up. Once the credit
    // row is in the ledger the close has nothing left to add for
    // this week (its upsert SETS the row, never adds), so the
    // remaining is $0 when the target is already credited. The app
    // reads this plus set_aside_credited_cents for the status line
    // ("already moved" = transfers + credited).
    const setAsideRemainingCents = setAsideOn
      ? Math.max(0, setAsideCents - setAsideCreditedCents)
      : 0;

    // Version-aware set-aside TOTAL for the requested week (owner,
    // Dec 9, 2026 — pastWeeks split): the week's OWN Extra Spending
    // set-aside — what the Dec 9 Weekly sheet shows as the Set Aside
    // Extra Spending part — computed with the model in force for
    // THAT week, never today's model:
    //   - a week starting 2026-12-06 or later (closing Dec 13, 2026
    //     or later) is additive: target + manual transfers.
    //   - a week starting earlier closed under Model B (Dec 3, 2026):
    //     max(target, transfers).
    // The marker is the week_start date, not a household or a flag,
    // so a recompute of an old week still uses its own model. A
    // stored value on the close row wins (week-close wrote it at
    // close time); otherwise the total is derived here from the
    // week's snapshot + its transfers, so weeks closed before the
    // column existed still read right. Mode off means target 0
    // (manual transfers still count — both models agree there).
    // Existing fields are untouched: the sheet keeps reading
    // weekly_set_aside_cents + allowance_to_fund_cents for the
    // current week, and this total agrees with their sum.
    const SET_ASIDE_ADDITIVE_FROM_WEEK = '2026-12-06';
    let setAsideTotalCents: number;
    if (thisClose?.set_aside_cents != null) {
      setAsideTotalCents = Math.max(0, thisClose.set_aside_cents);
    } else if (!thisClose) {
      // Open week: target + moved, additive for any week starting
      // 2026-12-06 or later; Model B max for an older open week
      // (none can exist now, but the marker stays correct if one
      // ever does).
      setAsideTotalCents = weekStart >= SET_ASIDE_ADDITIVE_FROM_WEEK
        ? setAsideCents + fundTransferCents
        : Math.max(setAsideCents, fundTransferCents);
    } else {
      // Closed week, no stored total: derive it from the week's own
      // snapshot + its transfers. The deduction above forces a
      // closed week's target to 0 (frozen — never deducted again),
      // but the TOTAL is history, so it reads the snapshot's real
      // amount + mode here.
      let totalSnap = setAsideSnap;
      let totalMoved = fundTransferCents;
      const totalSnapRes = await supabase
        .from('set_aside_week_snapshots')
        .select('set_aside_cents, mode')
        .eq('household_id', householdId)
        .eq('week_start', weekStart)
        .maybeSingle();
      if (!totalSnapRes.error && totalSnapRes.data) totalSnap = totalSnapRes.data;
      const totalMovedRes = await supabase
        .from('fund_ledger')
        .select('amount_cents')
        .eq('household_id', householdId)
        .eq('kind', 'allowance_transfer')
        .eq('week_start', weekStart);
      if (!totalMovedRes.error) {
        totalMoved = (totalMovedRes.data ?? []).reduce((s: number, r: any) => s + (r.amount_cents ?? 0), 0);
      }
      const totalMode = totalSnap?.mode ?? household.weekly_set_aside_mode ?? 'on';
      const totalTarget = totalMode === 'on'
        ? Math.max(0, totalSnap?.set_aside_cents != null ? totalSnap.set_aside_cents : (household.weekly_set_aside_cents ?? 0))
        : 0;
      setAsideTotalCents = weekStart >= SET_ASIDE_ADDITIVE_FROM_WEEK
        ? totalTarget + totalMoved
        : Math.max(totalTarget, totalMoved);
    }

    // Temporary increases for the requested week (server-side).
    const { data: temps, error: tempErr } = await supabase
      .from('temp_increases')
      .select('week_start, amount_cents')
      .eq('household_id', householdId);
    if (tempErr) return json({ error: 'temp increase read failed' }, 500);
    const tempSum = (temps ?? [])
      .filter((t: any) => t.week_start === weekStart)
      .reduce((s: number, t: any) => s + (t.amount_cents ?? 0), 0);

    // Fund returns to Spending for the requested week (Dec 6, 2026 —
    // owner decision: Take Money Out offers Spending as a
    // destination). LIVE read, no snapshot column: fund_returns
    // rows are permanent and the RPC stamps only the CURRENT week,
    // so a closed week's rows can never grow after the close and a
    // live read reproduces the close exactly — the same reason the
    // temp read above is live for open weeks. Best-effort like the
    // other optional reads: a missing table (the SQL not applied
    // yet) means no returns, old behaviour. NOT temp_increases:
    // a return is money back in the week, not a Temporary Increase.
    let fundReturnSum = 0;
    const frRes = await supabase
      .from('fund_returns')
      .select('week_start, amount_cents')
      .eq('household_id', householdId);
    if (!frRes.error) {
      fundReturnSum = (frRes.data ?? [])
        .filter((r: any) => r.week_start === weekStart)
        .reduce((s: number, r: any) => s + (r.amount_cents ?? 0), 0);
    }

    // Weekly allowance overrides (send-live-bundle; SQL in
    // supabase/weekly-allowance-override.sql, owner review only).
    // A row for the requested week replaces base + temp with
    // B = override, T = 0. If the table does not exist yet (the
    // SQL has not been applied), the read fails and the override
    // is treated as absent — old behaviour, no error.
    let overrideCents: number | null = null;
    const ovRes = await supabase
      .from('weekly_allowance_overrides')
      .select('week_start, allowance_cents')
      .eq('household_id', householdId);
    if (!ovRes.error) {
      const row = (ovRes.data ?? []).find((o: any) => o.week_start === weekStart);
      if (row && row.allowance_cents != null) overrideCents = row.allowance_cents;
    }

    // Restoration debt cuts posted after the latest close (FALLBACK:
    // no table yet -> no cuts). These reduce the debt carried into
    // later weeks; cuts are never subtracted twice because only
    // entries after the latest close week are counted.
    let restorationCuts = 0;
    const latestCloseBefore = closes
      .filter((c: any) => c.week_start < weekStart)
      .sort((a: any, b: any) => (a.week_start < b.week_start ? 1 : -1))[0];
    if (latestCloseBefore) {
      const restRes = await supabase
        .from('restoration_entries')
        .select('week_start, debt_reduction_cents')
        .eq('household_id', householdId);
      if (!restRes.error) {
        // N2 Option A: same shared window as week-close (see engine.mjs
        // restorationDebtCutsAfterClose) — only cuts after the latest
        // close and up to this week; cuts already inside the close
        // are never subtracted twice.
        restorationCuts = restorationDebtCutsAfterClose(restRes.data ?? [], latestCloseBefore.week_start, weekStart);
      }
    }

    // Debt payments posted after the latest close (Carried Debt
    // fund, build 29): Pay from Extra Fund and Clear rows reduce
    // the incoming debt in the same window as the restoration
    // cuts. 'surplus' payments are NOT subtracted — they are
    // already inside the close that recorded them (see
    // engine.mjs debtPaymentsAfterClose). A missing table (the SQL
    // not applied yet) means no payments.
    let debtPaymentsAfter = 0;
    if (latestCloseBefore) {
      const payRes = await supabase
        .from('debt_payments')
        .select('week_start, amount_cents, source')
        .eq('household_id', householdId);
      if (!payRes.error) {
        debtPaymentsAfter = debtPaymentsAfterClose(payRes.data ?? [], latestCloseBefore.week_start, weekStart);
      }
    }

    // E-F4 (Dec 3, 2026): manual Add/Set debt adjustments, same
    // window as the payments above — a signed delta, so a Set down
    // is negative and a Set up is positive. A missing table (the
    // SQL not applied yet) means no adjustments.
    let debtAdjustmentsAfter = 0;
    if (latestCloseBefore) {
      const adjRes = await supabase
        .from('debt_adjustments')
        .select('week_start, amount_cents')
        .eq('household_id', householdId);
      if (!adjRes.error) {
        debtAdjustmentsAfter = debtAdjustmentsAfterClose(adjRes.data ?? [], latestCloseBefore.week_start, weekStart);
      }
    }

    // Transactions for the household, paged whole-history
    // (fetchHouseholdTxns, B6). FALLBACK: without the migration's
    // linkage column, refunds net by date in their own week.
    let txns: any[] = [];
    let hasLinkage = true;
    const txRes = await fetchHouseholdTxns(supabase, householdId, true);
    if (txRes.error) {
      const retry = await fetchHouseholdTxns(supabase, householdId, false);
      if (retry.error) return json({ error: 'transaction read failed' }, 500);
      txns = retry.rows.map((t: any) => ({ ...t, original_purchase_id: null }));
      hasLinkage = false;
    } else {
      txns = txRes.rows;
    }
    // Merged-audit B6 floor (same rule as week-close): pre-start
    // rows never enter this week's math, even after a cursor reset.
    // The floor is the household's start date (see above), not the
    // global Nov 1, 2026 — a backfilled row from before the
    // household started is history, not this week's spending.
    txns = txns.filter((t: any) => (t.date ?? '') >= weekMathFloor);

    // Split transactions (owner, Dec 1, 2026): allocations and
    // split-refund review decisions. Best-effort like the other
    // optional reads — a missing table means no splits, old
    // behaviour. When allocations exist for a transaction, its own
    // single type is IGNORED for math (engine chargeContribution
    // reads the Spending parts); a decided split-refund with
    // destination 'spending' nets like an unlinked refund in the
    // refund's dated week (see the unlinked walk below), while a
    // pending one nets nothing yet (held).
    const partsByTx = new Map<string, { destination: string; amount_cents: number; sort_order: number }[]>();
    const decidedSplitRefund = new Map<string, string>(); // refund tx id -> 'spending'
    const splitRes = await supabase
      .from('split_allocations')
      .select('transaction_id, destination, amount_cents, sort_order')
      .eq('household_id', householdId);
    if (!splitRes.error) {
      for (const p of (splitRes.data ?? [])) {
        const arr = partsByTx.get(p.transaction_id) ?? [];
        arr.push({ destination: p.destination, amount_cents: p.amount_cents, sort_order: p.sort_order ?? 0 });
        partsByTx.set(p.transaction_id, arr);
      }
      for (const arr of partsByTx.values()) arr.sort((a, b) => (a.sort_order ?? 0) - (b.sort_order ?? 0));
    }
    const splitRevRes = await supabase
      .from('split_refund_review_items')
      .select('refund_transaction_id, decided_destination, status')
      .eq('household_id', householdId);
    if (!splitRevRes.error) {
      for (const r of (splitRevRes.data ?? [])) {
        if (r.status === 'decided' && r.decided_destination === 'spending') {
          decidedSplitRefund.set(r.refund_transaction_id, r.decided_destination);
        }
      }
    }
    // Refund destination decisions (Dec 9, 2026): a refund decided
    // to a fund other than Spending has already had its money
    // moved there — it must NOT net in the unlinked walk below,
    // or the money would count twice (once as reduced spending,
    // once as fund money). A Spending decision keeps the refund
    // in the walk (the status quo). Best-effort like the split
    // read — a missing table means no decisions, old behaviour.
    const decidedNonSpendingRefund = new Set<string>();
    const refundDestRes = await supabase
      .from('refund_destination_decisions')
      .select('refund_id, destination')
      .eq('household_id', householdId);
    if (!refundDestRes.error) {
      for (const r of (refundDestRes.data ?? [])) {
        if (r.destination !== 'spending') {
          decidedNonSpendingRefund.add(r.refund_id);
        }
      }
    }
    for (const t of txns) {
      const parts = partsByTx.get(t.id);
      if (parts && parts.length > 0) {
        t.split_parts = parts.map(({ destination, amount_cents }) => ({ destination, amount_cents }));
      }
    }

    const weekEnd = addDays(weekStart, 7);
    const inWindow = (t: any) => t.date >= weekStart && t.date < weekEnd;
    const windowRows = txns.filter(inWindow);
    const weekLocked = isWeekLocked(weekStart, currentWeekStart);

    // Charges in the window (charge/fund_charge net of fund allocation;
    // provisional charges count; refunds/payments/cash-back do not
    // contribute here — see chargeContribution).
    let chargesNet = windowRows.reduce((s: number, t: any) => s + chargeContribution(t), 0);
    // Refund money applied against this week's charges (owner,
    // Dec 15, 2026) — linked portions plus unlinked netted,
    // reported as refund_applied_cents with gross alongside.
    let refundAppliedCents = 0;

    // Refunds (verified OR provisional — F-1, Nov 23, 2026: a pending
    // refund counts right away): linked to a purchase in this week
    // (open weeks only), plus unlinked refunds dated in this week.
    // §2.4 (Dec 3, 2026): an EXCLUDED purchase is not in the window —
    // its linked refund must not net against unrelated charges (the
    // refund is re-pointed or excluded with the purchase by
    // exclude_transaction; this filter is defence in depth so a
    // stale link can never net here).
    const purchaseIdsInWindow = new Set(
      windowRows.filter((t: any) => (t.kind === 'charge' || t.kind === 'fund_charge') && t.excluded !== true && t.state !== 'reversed').map((t: any) => t.id),
    );
    // F-1: verified or provisional, not excluded, not reversed. The
    // old posted-only filter (state === 'verified') is gone — a
    // provisional refund nets now and auto-reverses via the Plaid
    // removed[] path if it disappears.
    const countableRefund = (t: any) =>
      t.kind === 'refund' && (t.state === 'verified' || t.state === 'provisional') && t.excluded !== true && t.state !== 'reversed';
    if (!weekLocked) {
      // F-1 owner rule (Nov 23, 2026) — refund restores to its
      // purchase's classification, counted once per purchase:
      // a spending purchase's refund nets in full against this
      // week's charges; a fund purchase's refund nets 0 (it goes
      // back to the fund via restoration, never via this walk).
      // No splits exist (Cover with Savings is always the whole
      // charge), so there is no fund-first split to compute — the
      // old linkedRefundNormalPortionCents call is replaced by the
      // classification helper. Aggregated per purchase from the
      // cumulative refund total, so partial refunds are
      // order-independent; capped at the purchase's spending
      // portion (excess over the charge is HELD).
      // Unlinked refunds (below) still net in full — they have no
      // purchase to classify against.
      const purchaseById = new Map(
        windowRows.filter((t: any) => (t.kind === 'charge' || t.kind === 'fund_charge') && t.excluded !== true && t.state !== 'reversed').map((t: any) => [t.id, t]),
      );
      const refundTotalByPurchase = new Map<string, number>();
      for (const t of txns) {
        if (countableRefund(t) && t.original_purchase_id && purchaseIdsInWindow.has(t.original_purchase_id)) {
          // Split purchase (Dec 1, 2026): its refunds are
          // review-governed, never auto-netted — a pending review
          // item nets nothing (held), a decided one nets via the
          // unlinked-style walk below, never here.
          const linkedPurchase: any = purchaseById.get(t.original_purchase_id);
          if (linkedPurchase && hasSplit(linkedPurchase)) continue;
          refundTotalByPurchase.set(
            t.original_purchase_id,
            (refundTotalByPurchase.get(t.original_purchase_id) ?? 0) + Math.abs(t.amount_cents ?? 0),
          );
        }
      }
      for (const [purchaseId, totalRefunded] of refundTotalByPurchase) {
        const purchase: any = purchaseById.get(purchaseId);
        // §2.4 defence in depth: an excluded purchase never reaches
        // this map, but a stale link must not throw here either.
        if (!purchase) continue;
        const linkedPortion = linkedRefundSpendingPortionCents(
          purchase.kind, purchase.amount_cents, purchase.fund_allocation_cents, totalRefunded,
          purchase.event_fund_id != null,
        );
        chargesNet -= linkedPortion;
        refundAppliedCents += linkedPortion;
      }
    }
    // Defence in depth (Nov 5, 2026): unlinked refunds net only
    // up to the week's charges. A refund bigger than the week's spending
    // (e.g. a misclassified $7,000 check deposit) used to floor spent to
    // $0 silently. The excess is exposed as unlinked_excess_cents
    // instead of being dropped. The cap is a visibility guard, not the
    // fix for a misclassification — the classifier is what must label
    // the row right. P1-M1 (Nov 8, 2026): the LOCK rule replaces the
    // old created_at guard — an open week recomputes (so a refund
    // arriving after the close DOES count on the next recompute, which
    // is how the Nov 1–7 week corrected itself to $396.67 surplus),
    // while a locked week never nets unlinked refunds (restoration
    // handles locked-week refunds instead). The excess stays exposed
    // in both cases, so a late locked-week refund is visible, not lost.
    // F-1: unlinked PROVISIONAL refunds count here too (same rule).
    // Split refunds (Dec 1, 2026): a DECIDED split-refund with
    // destination 'spending' joins this walk — it nets in the
    // refund's dated week, up to the week's charges, excess held,
    // exactly like an unlinked refund. A PENDING one is linked, so
    // it is excluded here and nets nothing yet (held). A decided
    // 'tzedaka' refund never enters this walk: it reduces the gift
    // total, which the app computes (the server computes no charity
    // Given). In a locked week the cap below nets 0, same as every
    // other unlinked refund — locked history never changes.
    // Refund destination decisions (Dec 9, 2026): a refund decided
    // to a fund other than Spending is excluded here — its money
    // already went to that fund, so netting it would count twice.
    const unlinkedRefundAbs = windowRows
      .filter((t: any) => countableRefund(t) && ((!hasLinkage || !t.original_purchase_id) || decidedSplitRefund.has(t.id)) && !decidedNonSpendingRefund.has(t.id))
      .reduce((s: number, t: any) => s + Math.abs(t.amount_cents ?? 0), 0);
    const unlinkedNetted = weekLocked ? 0 : Math.min(unlinkedRefundAbs, Math.max(0, chargesNet));
    chargesNet -= unlinkedNetted;
    refundAppliedCents += unlinkedNetted;
    const unlinkedExcessCents = unlinkedRefundAbs - unlinkedNetted;

    // Late charges (P0-9): for the CURRENT week, add locked-week
    // charges not yet frozen into any close snapshot. For a week
    // that already has a close, use its stored late adjustment so a
    // recompute reproduces the close; other past weeks get 0 here
    // (late charges belong to the current week until they freeze).
    let latePart = 0;
    if (weekStart === currentWeekStart) {
      // Dec 14, 2026 fake-debt fix: only charges that arrived
      // after their locked week's close was last recomputed are
      // late (engine lockedLateChargesTotal, identical to
      // week-close). The old sum of every charge dated in a
      // locked closed week re-added the whole week on lock day.
      const lockedTotal = lockedLateChargesTotal(txns, closes, currentWeekStart);
      const alreadyPosted = closes.reduce((s: number, c: any) => s + (c.late_adjustment_cents ?? 0), 0);
      latePart = Math.max(0, lockedTotal - alreadyPosted);
      chargesNet += latePart;
    } else if (thisClose) {
      latePart = thisClose.late_adjustment_cents ?? 0;
      chargesNet += latePart;
    }

    // F-1 (Nov 23, 2026): pending refunds are no longer "excluded
    // from math" — they count in the netting walks above, so there
    // is no excluded pending-refund total any more. The response
    // field pending_refund_excluded_cents is kept for shape
    // compatibility and is always 0 (see the header contract).
    const pendingExcluded = 0;

    // Snapshot precedence: a closed week's stored B/T win over any
    // later override (a later change never rewrites a closed week).
    // An override set after a week closed therefore does not change
    // that week; it applies to open and future weeks, and week-close
    // stores the override as the snapshot when it closes the week.
    // Dec 2, 2026 (debt-inflation incident): a snapshot of 0 is NOT
    // a real policy — it is the DEFAULT 0 the snapshot-columns
    // migration (PR #147) wrote for rows that never had a snapshot.
    // A 0 snapshot falls through exactly like NULL (same guard as
    // week-close weekPolicy); a genuine non-zero snapshot still wins.
    const rawB = thisClose && thisClose.base_allowance_cents != null && thisClose.base_allowance_cents !== 0
      ? thisClose.base_allowance_cents
      : overrideCents != null
      ? overrideCents
      // F-32 (build 64): a NULL household base means "unset" — the
      // $375 default applies until the admin sets a value.
      : household.base_allowance_cents ?? 37500;
    // Phantom surplus (Dec 15, 2026): pre-creation weeks have no
    // allowance; the partial first week prorates. A stored close
    // snapshot wins unchanged.
    const B = thisClose ? rawB : householdWeekAllowance(weekMathFloor, weekStart, rawB).baseCents;
    // Dec 3, 2026 (E-F7): temp 0 IS genuine — a 0 temp means "no
    // temp increase", unlike base 0 which is never valid. A snapshot
    // temp of 0 must win over a later-added live temp, or the week
    // recomputes with a temp it never had. Base keeps the !== 0 guard.
    const T = thisClose && thisClose.temp_increase_cents != null
      ? thisClose.temp_increase_cents
      : overrideCents != null
      ? 0
      : tempSum;
    const D = latestCloseBefore
      ? Math.max(0, (latestCloseBefore.outgoing_debt_cents ?? 0) - restorationCuts - debtPaymentsAfter + debtAdjustmentsAfter)
      : 0;
    const C = Math.max(0, chargesNet);

    // Debt payment for this week (Carried Debt fund, build 29). A
    // closed week's STORED payment wins — a later rule change never
    // rewrites a closed week, same as the B/T snapshot rule.
    // Otherwise the rule in effect now, from the base only. No rule
    // (the debt_settings table not migrated) means the old
    // behaviour: P = D, the base absorbs the whole debt.
    const storedP = thisClose?.debt_payment_cents;
    // ALL (owner, Dec 2, 2026): the payment is the whole remaining
    // debt, even above the base — so the B cap in computeWeek is
    // skipped for this mode only. A stored payment above the base
    // can only have come from an ALL close, so it is trusted
    // verbatim too (never re-capped to B on read).
    const allRule = !debtRuleMissing && debtRule?.mode === 'all';
    const P = storedP != null
      ? storedP
      : debtRuleMissing
      ? D
      : debtRulePayment(debtRule, B, D);
    const uncapped = storedP != null ? storedP > B : allRule;
    // R (Dec 6, 2026): fund returns to Spending for the week, read
    // live above. P is computed from the ORIGINAL B and is
    // unaffected by R — a return never pays the incoming debt down,
    // it only adds to this week's capacity.
    // Capacity rule (owner, Dec 20, 2026): from the week of
    // Nov 29, 2026 the set-aside slice is inside the engine
    // (S), matching week-close exactly; the response fields
    // below then must NOT subtract the deduction a second time.
    // Earlier weeks keep the old response-side netting. The
    // slice is the week's own set-aside total under its own
    // model (Nov 29 Model B max(target, moved) — the stored
    // close total for a closed week — Dec 6+ additive) plus
    // manual debt payments from the allowance. A closed week's
    // allowance outflows are not read above (frozen), so its
    // allowance debt payments are read here; without them a
    // closed capacity week's available/newDebt would not match
    // its stored close.
    let closedDebtAllowanceCents = 0;
    if (thisClose && weekStart >= '2026-11-29') {
      const closedAllowPayRes = await supabase
        .from('debt_payments')
        .select('amount_cents')
        .eq('household_id', householdId)
        .eq('source', 'allowance')
        .eq('week_start', weekStart);
      if (!closedAllowPayRes.error) {
        closedDebtAllowanceCents = (closedAllowPayRes.data ?? [])
          .reduce((sum: number, pay: any) => sum + (pay.amount_cents ?? 0), 0);
      }
    }
    const capacitySliceCents = weekStart >= '2026-11-29'
      ? setAsideTotalCents + (thisClose ? closedDebtAllowanceCents : debtAllowanceCents)
      : 0;
    // What the response fields subtract beyond the engine: an
    // open week subtracts its full allowance deduction (the
    // part of it not already inside S — $50 on a Model B week
    // whose manual transfer counted toward the target); a
    // closed week's deduction IS the slice, already inside S,
    // so nothing more comes off.
    const responseDeductionCents = thisClose
      ? capacitySliceCents
      : totalAllowanceDeductionCents;
    const result = computeWeek({ B, T, R: fundReturnSum, D, C, S: capacitySliceCents, P, ...(uncapped ? { uncappedDebtPayment: true } : {}) });

    // Response shape: the fields above plus unlinked_excess_cents
    // (Nov 5, 2026) — the part of unlinked refunds that exceeded the
    // week's charges and was NOT netted, so a future misclassification
    // is visible instead of silent.
    return json({
      week_start: weekStart,
      // Effective base B (owner, Dec 14, 2026): snapshot/override-
      // aware, the seven-row sheet's first line.
      base_cents: B,
      base_available_cents: result.baseAvailable - (responseDeductionCents - capacitySliceCents),
      temp_cents: result.T,
      // Dec 6, 2026: money returned from the Extra Spending fund
      // to Spending this week (fund_returns rows for the week).
      // Included in available_cents via result.available (base +
      // temp + returns − charges); unspent returns become surplus
      // at close, never lost. NOT a Temporary Increase.
      fund_returns_cents: result.R,
      carried_debt_cents: result.D,
      debt_payment_cents: result.debtPayment,
      charges_cents: result.C,
      // Gross spent + refund applied (owner, Dec 15, 2026):
      // gross − applied = charges_cents by construction (late
      // charges sit in both gross and net), so Home and the
      // Weekly sheet can show Spent / Refund / Net reconciling.
      gross_charges_cents: result.C + refundAppliedCents,
      refund_applied_cents: refundAppliedCents,
      available_cents: result.available - (responseDeductionCents - capacitySliceCents),
      weekly_set_aside_cents: setAsideCents,
      allowance_out_cents: allowanceOutCents,
      // Additive set-aside (owner, Dec 7, 2026 — reversal of Model B):
      // the top-up still to come at the close, and the manual moves
      // that are ADDITIONAL to the target. The app's Weekly sheet
      // shows ONE set-aside row for the target
      // (weekly_set_aside_cents) with the already-moved amount
      // (allowance_to_fund_cents) noted inside it — not a second deduction.
      // Dec 5, 2026, as amended Dec 7: set_aside_remaining_cents is
      // now max(0, target − credited) — the credit already in
      // fund_ledger (kind 'set_aside') counts toward the target, so
      // the remaining is $0 once the fund already holds the target;
      // manual transfers no longer shrink it. The credit itself is
      // reported as set_aside_credited_cents so the app's status line
      // can show "already moved" = transfers + credited.
      // allowance_to_fund_cents stays manual transfers ONLY (the
      // app splits allowanceOutCents on it) and the Available math
      // above is unchanged — the credit never left this week's
      // allowance, so the deduction still counts the full target.
      set_aside_remaining_cents: setAsideRemainingCents,
      set_aside_credited_cents: setAsideCreditedCents,
      allowance_to_fund_cents: fundTransferCents,
      // Version-aware set-aside total for the requested week (owner,
      // Dec 9, 2026 — pastWeeks split): the week's own Extra Spending
      // set-aside under its own model — additive (target + moved) for
      // weeks starting 2026-12-06 or later, Model B max(target, moved)
      // for earlier weeks. Agrees with the Dec 9 Weekly sheet's Set
      // Aside Extra Spending part for the current week.
      set_aside_total_cents: setAsideTotalCents,
      week_locked: weekLocked,
      pending_refund_excluded_cents: pendingExcluded,
      unlinked_excess_cents: unlinkedExcessCents,
    });
  } catch (e) {
    // P1-B3 (Nov 8, 2026): never leak a raw DB/server error to the
    // client — log the detail server-side, return a generic string.
    console.error('compute-week failed:', (e as any)?.message ?? e);
    return json({ error: 'could not compute week' }, 500);
  }
});

function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, 'Content-Type': 'application/json' },
  });
}
