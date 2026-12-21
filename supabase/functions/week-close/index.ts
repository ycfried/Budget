// week-close — close completed weeks into the Extra Fund (FINAL A4/A5).
// Deploy note (Nov 2, 2026): redeploying so this function picks up the current SERVICE_ROLE_SECRET value.
// Admin-only, caller JWT, idempotent: running it twice changes nothing
// the second time (locked weeks are never recomputed, released weeks
// are never re-released, restoration entries are unique per refund).
//
// What changed from the old implementation (audit §0, P0-8–P0-15,
// P1-5–P1-9):
// - NO refund-credit chain. Debt chains alone (outgoing debt of one
//   week is the next week's incoming debt). No credit is persisted,
//   read, or returned anywhere.
// - Per-week policy snapshots (P0-11): week_closes stores the
//   effective base_allowance_cents and temp_increase_cents used for
//   that week. A recompute of a week that already has a snapshot uses
//   the SNAPSHOT, never the household's current allowance. Weeks
//   closed for the first time stamp the current allowance (backfill
//   limitation — see S2_NOTES.md: run week-close before changing the
//   allowance, because a never-closed completed week has no snapshot
//   to recover its old allowance from). set_base_allowance is
//   future-effective only (S1 RPC); this function never applies the
//   current allowance to a snapshotted week.
// - Pending window anchored to the ACTUAL close date (P1-6): a new
//   release gets release_date = close date + 7 days, not weekStart +
//   14. Legacy pending releases without a closed_at get one derived
//   from their close row's created_at on recompute.
// - Surplus INCREASE after release releases the delta net of
//   shortfall (P1-7); surplus decrease still reduces the fund to at
//   most zero with the remainder as shortfall (A4).
// - Surplus DESTINATION (Dec 9, 2026 — owner: the user chooses
//   where week-close surplus goes; the default is to pay down
//   debt; it must never happen silently): the household setting
//   (households.surplus_destination) is stamped onto the
//   surplus_releases row when the release is created at close time,
//   and releaseDue routes the shortfall remainder by that snapshot
//   — Extra Spending (fund_ledger 'release', as before), Debt (a
//   'surplus_release' debt_payments row, remainder falling back to
//   Extra Spending), Tzedaka (no server money row — the app credits
//   Tzedaka Available from the notice), or an event fund (its cap
//   rises). Every release writes a surplus_notices row naming the
//   amount and the final destination, even when the whole surplus
//   covered the shortfall — except a $0 release covering $0 of
//   shortfall, which moved no money and writes no notice
//   (Dec 14, 2026 noise fix). The close-time surplus-to-debt step is
//   unchanged: the setting governs only the release destination
//   of the remainder.
// - Locked-week late charges (P0-9) post as current-week adjustments:
//   compute-week shows them dynamically in the current week, and when
//   that current week itself closes, its week_closes row freezes them
//   in late_adjustment_cents. The rule is total-minus-stored (see
//   below), so a late charge is frozen exactly once, never twice.
// - Refund restoration (P0-8, FINAL A4): verified refunds linked to
//   a purchase get ONE restoration_entry each (see restoration.mjs
//   for the pure math). Surplus + fund credits offset any recorded
//   shortfall FIRST; the remainder reaches the fund ledger as kind
//   'restoration'. Debt cuts do not move ledger money — they reduce
//   the debt carried into the week the entry was posted in (and into
//   later closes through the chain; compute-week applies the same
//   rule). Excess over the original charge goes to held_refunds.
//   Pending refunds are never processed here.
//   Split purchases (owner, Dec 1, 2026) are EXCLUDED from this
//   phase: their refunds are held for split-refund review instead
//   (pending nets nothing; decided 'spending' nets like an unlinked
//   refund in the refund's dated week via the open-week walk).
// - EVERY write is checked (P0-15): any write error throws and the
//   run returns 500 instead of success counts. Shortfall is persisted
//   ONLY via the update_fund_shortfall RPC (S1 workstream, exact
//   name, arguments { household_id, shortfall_cents }); it is called
//   only when the shortfall value actually changed.
// - Concurrency guard (P1-9): a release is claimed with a conditional
//   update (… where status = 'pending', row count checked) BEFORE
//   the fund ledger row is inserted, so two concurrent runs cannot
//   both release the same surplus. True multi-table atomicity still
//   needs a DB transaction (S1 RPC); this is the conditional-claim
//   mitigation the audit prescribes for Edge Functions, plus loud
//   failure and a best-effort revert if the ledger insert then fails.
//
// Deployment order: apply supabase/restoration-snapshots.sql BEFORE
// deploying this function. Pre-migration fallbacks below keep closes
// and releases working on old columns, but restoration posting needs
// the new tables and the fund_ledger 'restoration' kind; without them
// restoration is skipped (reported, not silent) or fails loudly.
// Write path dependency: restoration_entries / held_refunds have NO
// direct member write grants by design (RLS hardening is another
// workstream's file). Until that workstream provides a write path
// for this function, restoration inserts will fail loudly — see
// S2_NOTES.md. Closes/releases already persisted before the
// restoration phase are NOT rolled back; the 500 response reports
// exactly what succeeded so a re-run is safe.
//
// Late-charge freezing rule (total-minus-stored, idempotent):
//   lockedLateTotal = sum of charges dated in locked, already-
//     closed weeks that ARRIVED after that week's close was last
//     recomputed (engine lockedLateChargesTotal; Dec 14, 2026
//     fake-debt fix — the old rule summed the locked week's whole
//     charge total, re-adding charges already inside the stored
//     close the day the week locked).
//   alreadyPosted = sum of late_adjustment_cents over all close rows.
//   unposted = max(0, lockedLateTotal - alreadyPosted).
//   The most recent completed week being (re)computed in this run
//   absorbs `unposted` on top of its stored late value; every other
//   week keeps its stored late value. A re-run then computes
//   unposted = 0. If no week is (re)computed this run (all locked),
//   `unposted` is reported as pending_late_adjustment_cents and
//   freezes on the next run that closes a week.

import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';
import {
  computeWeek, weekStartOf, nyTodayString, addDays, isWeekLocked,
  chargeContribution, hasSplit, linkedRefundSpendingPortionCents,
  restorationDebtCutsAfterClose,
  debtRulePayment, debtPaymentsAfterClose, debtAdjustmentsAfterClose,
  lockedLateChargesTotal, shouldWriteSurplusNotice, householdWeekAllowance,
} from './engine.mjs';
import {
  computeRestorationTotal, computeIncrementalRestoration,
} from './restoration.mjs';

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
};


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
    ? 'id, date, amount_cents, kind, state, excluded, fund_allocation_cents, original_purchase_id, event_fund_id, created_at, merchant'
    : 'id, date, amount_cents, kind, state, excluded, fund_allocation_cents, event_fund_id, created_at, merchant';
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

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders });
  }
  try {
    const auth = req.headers.get('Authorization') ?? '';
    if (!auth.startsWith('Bearer ')) {
      return json({ error: 'missing authorization' }, 401);
    }
    const supabase = createClient(
      Deno.env.get('SUPABASE_URL')!,
      Deno.env.get('SUPABASE_ANON_KEY')!,
      { global: { headers: { Authorization: auth } } },
    );
    const { data: { user }, error: userErr } = await supabase.auth.getUser();
    if (userErr || !user) return json({ error: 'unauthorized' }, 401);

    const body = await req.json().catch(() => ({}));
    const householdId = String(body.household_id ?? '');
    if (!householdId) return json({ error: 'household_id required' }, 400);

    const { data: membership, error: memErr } = await supabase
      .from('household_members')
      .select('role')
      .eq('household_id', householdId)
      .eq('user_id', user.id)
      .maybeSingle();
    if (memErr || !membership) return json({ error: 'not a household member' }, 403);
    if (membership.role !== 'admin') return json({ error: 'admin only' }, 403);

    const { data: household, error: hhErr } = await supabase
      .from('households')
      .select('base_allowance_cents, fund_shortfall_cents, weekly_set_aside_cents, weekly_set_aside_mode, created_at')
      .eq('id', householdId)
      .single();
    if (hhErr || !household) return json({ error: 'household not found' }, 404);
    // Weekly set-aside (owner, Dec 3, 2026 — set-aside redesign, as
    // reversed Dec 7, 2026): the set-aside is the WEEKLY TARGET going
    // to Extra Spending; manual "Add from Allowance" transfers are
    // ADDITIONAL to it. The amount + mode in
    // effect when a week STARTED is locked for that whole week
    // (set_aside_week_snapshots); a mid-week change only affects the NEXT
    // week. A snapshot row's absence (pre-redesign week) falls back to the
    // live household values — the old behaviour. A snapshot amount of 0 is
    // a genuine $0, NOT "unset" (the table is new; only a missing row or a
    // NULL column falls back). The mode defaults to 'on' when the column
    // is not yet migrated. Zero means no set-aside — the walk below is
    // then exactly the old walk.
    const liveSetAsideCents = Math.max(0, household.weekly_set_aside_cents ?? 0);
    const liveSetAsideMode = household.weekly_set_aside_mode ?? 'on';
    // Plaid historical backfill (owner, Nov 29, 2026): the
    // week-math floor is the HOUSEHOLD's start, not the global
    // Nov 1, 2026 — same rule as compute-week (see there). A
    // backfilled row from before the household started can never
    // stamp an old week or chain debt into the first week.
    const householdStartDate = String(household.created_at ?? '').slice(0, 10) || '2026-11-01';
    const weekMathFloor = householdStartDate >= '2026-11-01' ? householdStartDate : '2026-11-01';
    // Phantom surplus (Dec 15, 2026): weeks before the creation
    // week never enter the walk — no surplus, no debt chain.
    const firstEligibleWeek = weekStartOf(weekMathFloor);
    // Coordinator integration: membership/admin already verified above via the
    // caller JWT. All DB access below uses the service-role key (server-side
    // only, never in the browser) because member JWTs lost direct table/RPC
    // access in the S1 RLS hardening.
    const serviceKey = Deno.env.get('SERVICE_ROLE_SECRET') ?? Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? '';
    if (!serviceKey) return json({ error: 'service key not configured' }, 503);
    const supabaseAdmin = createClient(Deno.env.get('SUPABASE_URL')!, serviceKey);

    // ---- Loads (with pre-migration fallbacks; every read checked
    // except the explicitly optional restoration tables). ----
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
    // Merged-audit B6 floor: a slipped pre-start row can never
    // stamp an old week or chain debt into the first week. The
    // floor is the household's start date (see above), not the
    // global Nov 1, 2026; rows before it are dropped from this
    // run's walk (plaid-sync drops pre-Nov-2026 rows at pull time
    // too, and the DB CHECK never stores one).
    txns = txns.filter((t: any) => (t.date ?? '') >= weekMathFloor);
    // Split transactions (owner, Dec 1, 2026): allocations and
    // split-refund review decisions — same shape as compute-week.
    // Best-effort: a missing table means no splits, old behaviour.
    // A decided split-refund with destination 'spending' nets like
    // an unlinked refund in the refund's dated week (see
    // unlinkedAbsInWeek); a pending one nets nothing yet (held).
    // Restoration skips split purchases entirely (see the
    // restoration phase): their refunds are review-governed.
    const partsByTx = new Map<string, { destination: string; amount_cents: number; sort_order: number }[]>();
    const decidedSplitRefund = new Map<string, string>(); // refund tx id -> 'spending'
    const splitReviewRefundIds = new Set<string>(); // refund tx ids with a review item in any status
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
        splitReviewRefundIds.add(r.refund_transaction_id);
        if (r.status === 'decided' && r.decided_destination === 'spending') {
          decidedSplitRefund.set(r.refund_transaction_id, r.decided_destination);
        }
      }
    }
    // Refund destination decisions (Dec 9, 2026): a refund decided
    // to a fund other than Spending has already had its money
    // moved there — it must NOT net in the unlinked walk below
    // (unlinkedAbsInWeek), or the money would count twice.
    // Best-effort like the split read — a missing table means no
    // decisions, old behaviour.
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
    const { data: temps, error: tempErr } = await supabase
      .from('temp_increases')
      .select('week_start, amount_cents')
      .eq('household_id', householdId);
    if (tempErr) return json({ error: 'temp increase read failed' }, 500);

    // Fund returns to Spending (Dec 6, 2026 — owner decision: Take
    // Money Out offers Spending as a destination). LIVE read, no
    // snapshot column: fund_returns rows are permanent and the RPC
    // stamps only the CURRENT week, so a closed week's rows can
    // never grow after the close and a live read reproduces the
    // close exactly. Best-effort: a missing table (the SQL not
    // applied yet) means no returns, old behaviour. NOT
    // temp_increases: a return is money back in the week, not a
    // Temporary Increase.
    let fundReturns: any[] = [];
    const frRes = await supabase
      .from('fund_returns')
      .select('week_start, amount_cents')
      .eq('household_id', householdId);
    if (!frRes.error) fundReturns = frRes.data ?? [];

    // Weekly allowance overrides (send-live-bundle; SQL in
    // supabase/weekly-allowance-override.sql, owner review only).
    // A row for a week replaces base + temp with B = override,
    // T = 0 when that week is closed, so the snapshot stores the
    // override base. If the table does not exist yet, the read
    // fails and overrides are treated as absent — old behaviour.
    const overrideByWeek = new Map<string, number>();
    const ovRes = await supabase
      .from('weekly_allowance_overrides')
      .select('week_start, allowance_cents')
      .eq('household_id', householdId);
    if (!ovRes.error) {
      for (const o of (ovRes.data ?? [])) {
        if (o.allowance_cents != null) overrideByWeek.set(o.week_start, o.allowance_cents);
      }
    }

    let closes: any[] = [];
    const closesRes = await supabase
      .from('week_closes')
      .select('week_start, surplus_cents, outgoing_debt_cents, late_adjustment_cents, base_allowance_cents, temp_increase_cents, debt_payment_cents, created_at, updated_at, recompute_requested')
      .eq('household_id', householdId);
    if (closesRes.error) {
      const retry = await supabase
        .from('week_closes')
        .select('week_start, surplus_cents, outgoing_debt_cents, created_at')
        .eq('household_id', householdId);
      if (retry.error) return json({ error: 'week close read failed' }, 500);
      closes = (retry.data ?? []).map((c: any) => ({ ...c, late_adjustment_cents: 0, base_allowance_cents: null, temp_increase_cents: null, debt_payment_cents: null, recompute_requested: false }));
    } else {
      closes = closesRes.data ?? [];
    }
    // Set-aside snapshots (Model B, Dec 3, 2026): one row per week, locking
    // the amount + mode in effect when that week started. Best-effort: a
    // missing table (pre-migration) means no snapshots, and every week
    // falls back to the live household values — the old behaviour.
    const snapByWeek = new Map<string, { set_aside_cents?: number | null; mode?: string | null }>();
    const snapRes = await supabase
      .from('set_aside_week_snapshots')
      .select('week_start, set_aside_cents, mode')
      .eq('household_id', householdId);
    if (!snapRes.error) {
      for (const s of (snapRes.data ?? [])) snapByWeek.set(s.week_start, s);
    }
    // The effective set-aside for a week: its snapshot when one exists
    // (a NULL column falls back to the live value; a 0 amount is real),
    // else the live household values.
    const setAsideForWeek = (ws: string) => {
      const snap = snapByWeek.get(ws);
      return {
        amount: snap?.set_aside_cents != null ? Math.max(0, snap.set_aside_cents) : liveSetAsideCents,
        mode: snap?.mode ?? liveSetAsideMode,
      };
    };
    // Capacity rule (owner, Dec 20, 2026): from the week of
    // Nov 29, 2026, the week's OWN set-aside slice reduces the
    // capacity charges can use — capacity = B - payment - slice.
    // The old model only netted the NEXT week's top-up and the
    // allowance outflows out of earned surplus, so an overspent
    // week never owed its set-aside slice back: week of Dec 13
    // (B $400, slice $110, charges $393.13) closed with $0 new
    // debt instead of $103.13. The owner then approved the same
    // correction for the Nov 29 and Dec 6 weeks (slices $75 and
    // $125 on his household, debt +$200 in the chain). The slice
    // follows each week's own set-aside model, exactly like the
    // stored close total: Nov 29 is Model B max(target, moved)
    // — his $50 manual transfer counted TOWARD the $75 target,
    // so the slice is $75, never $125 — and Dec 6+ is additive
    // target + moved. Manual debt payments from the allowance
    // are a separate outflow and always add in full. Earlier
    // weeks keep the old model exactly, so history before
    // Nov 29 is never silently rewritten.
    const CAPACITY_RULE_FROM_WEEK = '2026-11-29';
    const capacitySliceForWeek = (ws: string) => {
      if (ws < CAPACITY_RULE_FROM_WEEK) return 0;
      const own = setAsideForWeek(ws);
      const target = own.mode === 'on' ? own.amount : 0;
      const moved = setAsideMovedByWeek.get(ws) ?? 0;
      const setAsidePart = ws >= '2026-12-06'
        ? target + moved
        : Math.max(target, moved);
      const debtAllowance = (allowanceOutByWeek.get(ws) ?? 0) - moved;
      return setAsidePart + debtAllowance;
    };
    // Surplus destination (Dec 9, 2026): the household setting in
    // effect when a week closes is stamped onto the release row at
    // close time (see the new-release branch below). Best-effort:
    // a missing pair of columns (SQL not applied yet) means no
    // stamp — the release row keeps a NULL destination and
    // releaseDue treats it as legacy 'extra_spending'.
    let liveSurplusDestination: string | null = null;
    let liveSurplusDestinationFundId: string | null = null;
    const destRes = await supabase
      .from('households')
      .select('surplus_destination, surplus_destination_fund_id')
      .eq('id', householdId)
      .maybeSingle();
    if (!destRes.error && destRes.data) {
      liveSurplusDestination = destRes.data.surplus_destination ?? 'debt';
      liveSurplusDestinationFundId = destRes.data.surplus_destination_fund_id ?? null;
    }
    // Surplus notices (Dec 9, 2026): best-effort like the other
    // optional tables — a missing table (SQL not applied yet) means
    // releases still route, only the notice is skipped.
    let surplusNoticesAvailable = false;
    const noticesRes = await supabase
      .from('surplus_notices')
      .select('id')
      .eq('household_id', householdId)
      .limit(1);
    if (!noticesRes.error) surplusNoticesAvailable = true;
    let releases: any[] = [];
    // Tiered selects, newest columns first: a DB with closed_at
    // but without the destination columns (the surplus-destination
    // SQL not applied yet) must keep closed_at — the old two-tier
    // fallback would have dropped it along with the new columns.
    const relSelects = [
      'week_start, surplus_cents, release_date, status, released_cents, closed_at, destination, destination_fund_id',
      'week_start, surplus_cents, release_date, status, released_cents, closed_at',
      'week_start, surplus_cents, release_date, status, released_cents',
    ];
    let relLoaded = false;
    for (const cols of relSelects) {
      const relRes = await supabase
        .from('surplus_releases')
        .select(cols)
        .eq('household_id', householdId);
      if (!relRes.error) {
        releases = (relRes.data ?? []).map((r: any) => ({
          ...r, closed_at: r.closed_at ?? null,
          destination: r.destination ?? null,
          destination_fund_id: r.destination_fund_id ?? null,
        }));
        relLoaded = true;
        break;
      }
    }
    if (!relLoaded) return json({ error: 'surplus release read failed' }, 500);
    const { data: ledger, error: ledgerErr } = await supabase
      .from('fund_ledger')
      .select('amount_cents')
      .eq('household_id', householdId);
    if (ledgerErr) return json({ error: 'fund ledger read failed' }, 500);

    // Optional restoration tables: a read failure here means the
    // migration has not been applied; restoration is skipped and
    // reported (not silent), while closes/releases still run.
    let restorationEntries: any[] = [];
    let heldRows: any[] = [];
    let restorationTablesMissing = false;
    const restRes = await supabase
      .from('restoration_entries')
      .select('week_start, purchase_transaction_id, refund_transaction_id, restored_surplus_cents, debt_reduction_cents, fund_credit_cents')
      .eq('household_id', householdId);
    if (restRes.error) {
      restorationTablesMissing = true;
    } else {
      restorationEntries = restRes.data ?? [];
      const heldRes = await supabase
        .from('held_refunds')
        .select('refund_transaction_id, held_cents, status')
        .eq('household_id', householdId);
      if (!heldRes.error) heldRows = heldRes.data ?? [];
    }

    // Debt repayment rule (Carried Debt fund, build 29): read once
    // for the whole walk, same fallbacks as compute-week. A missing
    // table (the SQL not applied yet) means the OLD behaviour for
    // the entire walk — no rule, no surplus-to-debt step. A missing
    // ROW means the default: 25% of the base allowance.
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

    // Debt payments (Pay from Extra Fund / Clear / Pay from
    // Allowance rows) posted after a close, keyed by week — they
    // reduce the incoming debt for later weeks in the walk.
    // 'surplus' rows are NOT in this map: they are already inside
    // the close that recorded them (see engine.mjs
    // debtPaymentsAfterClose). A missing table means no payments.
    // The raw rows are kept too: the restoration phase needs them
    // for the same window helper.
    const debtPaymentsByWeek = new Map<string, number>();
    let debtPaymentRows: any[] = [];
    const payRes = await supabase
      .from('debt_payments')
      .select('week_start, amount_cents, source')
      .eq('household_id', householdId);
    if (!payRes.error) {
      debtPaymentRows = payRes.data ?? [];
      for (const p of debtPaymentRows) {
        // 'surplus_release' (Dec 9, 2026) joins 'extra_fund' /
        // 'clear' / 'allowance' here: a release-time payment is
        // dated to the current week at release time — a week the
        // walk WILL close — so it must reduce the incoming debt
        // for later weeks exactly like a manual payment does, or
        // the next close would re-inflate the debt by the payment.
        // 'surplus' stays out: it is already inside the close
        // that recorded it (see engine.mjs
        // debtPaymentsAfterClose).
        if (p.source === 'extra_fund' || p.source === 'clear' || p.source === 'allowance' || p.source === 'surplus_release') {
          debtPaymentsByWeek.set(p.week_start, (debtPaymentsByWeek.get(p.week_start) ?? 0) + p.amount_cents);
        }
      }
    }

    // Allowance outflows by week (owner, Dec 2, 2026 — allowance
    // as a funding source): a manual debt payment from the
    // allowance (debt_payments source 'allowance') and a one-time
    // transfer to the Extra Spending fund (fund_ledger kind
    // 'allowance_transfer'). Both leave the week's allowance the
    // moment they are tapped, so the walk nets them out of that
    // week's earned surplus below — a dollar that already left
    // the allowance never ALSO flows to the fund as surplus at
    // the close. Keyed by the row's own week (unlike the
    // set-aside, which is a forward-only setting): a payment made
    // in week W is netted from W's surplus whenever W closes. A
    // missing table means no outflows.
    const allowanceOutByWeek = new Map<string, number>();
    for (const p of debtPaymentRows) {
      if (p.source === 'allowance') {
        allowanceOutByWeek.set(p.week_start, (allowanceOutByWeek.get(p.week_start) ?? 0) + p.amount_cents);
      }
    }
    // Dec 7, 2026: manual transfers are ADDITIONAL to the set-aside
    // target (owner reversal of Model B) — they are netted from the
    // surplus here via allowanceOutByWeek, and the top-up below is
    // the FULL target, never reduced by them. A manual debt payment
    // from the allowance goes to the debt fund, never to Extra
    // Spending.
    // Version-aware set-aside total (owner, Dec 9, 2026 — pastWeeks
    // split): the transfers-only map below is for the per-week total
    // stored on the close (see the walk) — it is NOT the top-up.
    // The top-up stays the FULL target, never reduced by transfers.
    const setAsideMovedByWeek = new Map<string, number>();
    const allowTrRes = await supabase
      .from('fund_ledger')
      .select('week_start, amount_cents')
      .eq('household_id', householdId)
      .eq('kind', 'allowance_transfer');
    if (!allowTrRes.error) {
      for (const r of (allowTrRes.data ?? [])) {
        allowanceOutByWeek.set(r.week_start, (allowanceOutByWeek.get(r.week_start) ?? 0) + r.amount_cents);
        setAsideMovedByWeek.set(r.week_start, (setAsideMovedByWeek.get(r.week_start) ?? 0) + r.amount_cents);
      }
    }

    // Manual debt adjustments (Add / Set Carried Debt, build 41),
    // keyed by week like the payments: each adjustment enters the
    // walk's debt chain exactly once, in its own week, then flows
    // into the stored close like any other debt. The amount is a
    // SIGNED delta (+ = added, − = a Set below the balance), so
    // there is no source filter — every adjustment counts. A
    // missing table means no adjustments. The raw rows are kept
    // too: the restoration phase needs them for the same window
    // helper.
    const debtAdjustmentsByWeek = new Map<string, number>();
    let debtAdjustmentRows: any[] = [];
    const adjRes = await supabase
      .from('debt_adjustments')
      .select('week_start, amount_cents')
      .eq('household_id', householdId);
    if (!adjRes.error) {
      debtAdjustmentRows = adjRes.data ?? [];
      for (const a of debtAdjustmentRows) {
        debtAdjustmentsByWeek.set(a.week_start, (debtAdjustmentsByWeek.get(a.week_start) ?? 0) + a.amount_cents);
      }
    }

    const today = nyTodayString();
    const currentWeekStart = weekStartOf(today);
    const lastCompleted = addDays(currentWeekStart, -7);

    // Lock this week's set-aside (Model B, Dec 3, 2026): the first
    // week-close run of a week snapshots the live amount + mode as that
    // week's set-aside, so a mid-week change cannot move the current
    // week's numbers. Insert-if-absent only — an existing snapshot is
    // never overwritten. Best-effort: a missing table (pre-migration)
    // fails silently and the week falls back to live values. This also
    // covers the deploy transition: the first run after the redesign
    // locks the current week's live set-aside in place.
    // Limitation: the lock happens at the first run of the week, not at
    // Sunday 00:00 exactly — a change made before the week's first run
    // is captured by the snapshot. In practice the run happens on the
    // first Home load of the week.
    await supabaseAdmin.from('set_aside_week_snapshots').upsert(
      { household_id: householdId, week_start: currentWeekStart, set_aside_cents: liveSetAsideCents, mode: liveSetAsideMode },
      { onConflict: 'household_id,week_start', ignoreDuplicates: true },
    );
    // Mirror the insert in the in-memory map — but only when the week had
    // no snapshot yet. An existing snapshot is the lock; overwriting it
    // here with the live values would defeat the future-weeks rule.
    if (!snapByWeek.has(currentWeekStart)) {
      snapByWeek.set(currentWeekStart, { set_aside_cents: liveSetAsideCents, mode: liveSetAsideMode });
    }

    closes = closes.filter((c: any) => c.week_start >= firstEligibleWeek);
    releases = releases.filter((r: any) => r.week_start >= firstEligibleWeek);
    const closeByWeek = new Map(closes.map((c: any) => [c.week_start, c]));
    // Locked-week confirm (owner, Dec 17, 2026): a confirmed
    // change to a locked week flags its close recompute_requested
    // (guard_closed_week). Such a week recomputes like an open
    // closed week — current transactions, linked/unlinked refund
    // netting included — and the walk chains the corrected debt
    // forward, adjusting any released surplus by delta. Every
    // other locked week keeps chaining its stored values.
    const recomputeWeeks = new Set(
      closes.filter((c: any) => c.recompute_requested === true).map((c: any) => c.week_start)
    );
    const lockedForMath = (ws: string) =>
      isWeekLocked(ws, currentWeekStart) && !recomputeWeeks.has(ws);
    const releaseByWeek = new Map(releases.map((r: any) => [r.week_start, r]));
    const tempSum = (ws: string) => (temps ?? [])
      .filter((t: any) => t.week_start === ws)
      .reduce((s: number, t: any) => s + (t.amount_cents ?? 0), 0);
    // Fund returns for a week (Dec 6, 2026): same per-week sum as
    // tempSum. A return covers charges after base and before temp,
    // and its unspent part becomes surplus (engine computeWeek) —
    // so the close's surplus / outgoing debt include R correctly.
    const returnsSum = (ws: string) => (fundReturns ?? [])
      .filter((r: any) => r.week_start === ws)
      .reduce((s: number, r: any) => s + (r.amount_cents ?? 0), 0);
    // Two refund predicates (F-1, Nov 23, 2026). The open-week walk
    // below counts VERIFIED or PROVISIONAL refunds (a pending refund
    // counts right away, like a pending charge). The restoration
    // phase further down keeps POSTED-only: restoration posts real
    // entries for locked weeks, and a pending refund on a locked
    // purchase restores only once it posts (then the restoration
    // phase picks it up). That is the one boundary where a pending
    // refund still waits — it counts nowhere until it posts, rather
    // than posting a provisional restoration that would need
    // reversing if the refund disappeared.
    const postedRefund = (t: any) =>
      t.kind === 'refund' && t.state === 'verified' && t.excluded !== true && t.state !== 'reversed';
    const countableRefund = (t: any) =>
      t.kind === 'refund' && (t.state === 'verified' || t.state === 'provisional') && t.excluded !== true && t.state !== 'reversed';
    const inWeek = (t: any, ws: string) => t.date >= ws && t.date < addDays(ws, 7);
    const ownCharges = (ws: string) =>
      txns.filter((t: any) => inWeek(t, ws)).reduce((s: number, t: any) => s + chargeContribution(t), 0);
    // F-1 owner rule (Nov 23, 2026) — refund restores to its
    // purchase's classification, counted once per purchase (see
    // engine.mjs linkedRefundSpendingPortionCents). A spending
    // purchase's refund nets in full; a fund purchase's refund nets
    // 0 (back to the fund via restoration). No splits exist, so the
    // old fund-first helper is not used here any more. Aggregated
    // per purchase from the cumulative refund total (verified OR
    // provisional), so partial refunds are order-independent.
    // Returns a Map purchaseId -> spending portion (positive cents)
    // so the restoration simulation can add back exactly what this
    // walk netted for one purchase.
    const linkedSpendingPortionByPurchase = (ws: string) => {
      // §2.4 (Dec 3, 2026): same exclusion as compute-week — an
      // excluded purchase is not in the map, so its linked refund
      // cannot net against unrelated charges (exclude_transaction
      // re-points or excludes the refund; this is defence in depth).
      const purchaseById = new Map(
        txns.filter((t: any) => inWeek(t, ws) && (t.kind === 'charge' || t.kind === 'fund_charge') && t.excluded !== true && t.state !== 'reversed').map((t: any) => [t.id, t]),
      );
      const refundTotalByPurchase = new Map<string, number>();
      for (const r of txns) {
        if (countableRefund(r) && r.original_purchase_id && purchaseById.has(r.original_purchase_id)) {
          // Split purchase (Dec 1, 2026): its refunds are
          // review-governed, never auto-netted — same skip as
          // compute-week's linked walk.
          const linkedPurchase: any = purchaseById.get(r.original_purchase_id);
          if (linkedPurchase && hasSplit(linkedPurchase)) continue;
          refundTotalByPurchase.set(
            r.original_purchase_id,
            (refundTotalByPurchase.get(r.original_purchase_id) ?? 0) + Math.abs(r.amount_cents ?? 0),
          );
        }
      }
      const out = new Map<string, number>();
      for (const [purchaseId, totalRefunded] of refundTotalByPurchase) {
        const purchase: any = purchaseById.get(purchaseId);
        // §2.4 defence in depth (see compute-week): never throw on a stale link.
        if (!purchase) continue;
        out.set(purchaseId, linkedRefundSpendingPortionCents(
          purchase.kind, purchase.amount_cents, purchase.fund_allocation_cents, totalRefunded,
          purchase.event_fund_id != null,
        ));
      }
      return out;
    };
    const linkedPostedToWeek = (ws: string) => {
      let total = 0;
      for (const portion of linkedSpendingPortionByPurchase(ws).values()) total += portion;
      return -total; // negative: reduces C, as the old full-amount sum did
    };
    const unlinkedAbsInWeek = (ws: string) =>
      txns.filter((t: any) => inWeek(t, ws) && countableRefund(t)
        && (!t.original_purchase_id || decidedSplitRefund.has(t.id))
        && !decidedNonSpendingRefund.has(t.id))
        .reduce((s: number, t: any) => s + Math.abs(t.amount_cents ?? 0), 0);
    // Split refunds (Dec 1, 2026): a DECIDED split-refund with
    // destination 'spending' joins the unlinked walk above — it nets
    // in the refund's dated week, up to the week's charges, excess
    // held, exactly like an unlinked refund. A PENDING one is linked,
    // so it is excluded here and nets nothing yet (held). A decided
    // 'tzedaka' refund never enters this walk (it reduces the gift
    // total app-side). Locked weeks net 0 via unlinkedPostedInWeek,
    // same as every other unlinked refund.
    // Defence in depth (Nov 5, 2026), mirroring compute-week: unlinked
    // refunds net only up to the week's charges after linked
    // refunds. The excess is NOT netted; unlinkedExcessInWeek exposes
    // it so a future misclassification is visible instead of silent.
    // P1-M1 (Nov 8, 2026): locked weeks never net unlinked refunds —
    // the same rule as compute-week. Locked history is rewritten only
    // by restoration, never by re-netting. F-1: unlinked PROVISIONAL
    // refunds count here too (countableRefund, same as compute-week).
    const unlinkedPostedInWeek = (ws: string) => {
      if (lockedForMath(ws)) return 0;
      const cap = Math.max(0, ownCharges(ws) + linkedPostedToWeek(ws));
      return -Math.min(unlinkedAbsInWeek(ws), cap);
    };
    const unlinkedExcessInWeek = (ws: string) => {
      // Locked: nothing netted, so the whole unlinked amount is excess.
      if (lockedForMath(ws)) return unlinkedAbsInWeek(ws);
      const cap = Math.max(0, ownCharges(ws) + linkedPostedToWeek(ws));
      return unlinkedAbsInWeek(ws) - Math.min(unlinkedAbsInWeek(ws), cap);
    };
    // Charges for a week as the walk/simulation reconstruct them.
    // Open weeks net linked refunds (recompute); locked weeks never
    // net linked refunds (restoration instead). Unlinked posted
    // refunds dated in the week net in that week only while it is
    // open (P1-M1) — a locked week never re-nets them. Stored late
    // adjustments are part of the week.
    const weekCharges = (ws: string) => {
      const locked = lockedForMath(ws);
      const storedLate = closeByWeek.get(ws)?.late_adjustment_cents ?? 0;
      return ownCharges(ws)
        + (locked ? 0 : linkedPostedToWeek(ws))
        + unlinkedPostedInWeek(ws)
        + storedLate;
    };
    const weekPolicy = (ws: string) => {
      // Snapshot precedence, as in compute-week: a stored snapshot
      // wins over any later override, so closing a week freezes the
      // override that was in force when it closed, and a later
      // override does not rewrite a closed week.
      // Dec 2, 2026 (debt-inflation incident): a snapshot of 0 is
      // NOT a real policy — it is the DEFAULT 0 the snapshot-columns
      // migration (PR #147) wrote for rows that never had a
      // snapshot. A 0 snapshot must fall through to override /
      // household / default exactly like NULL, or the walk
      // recomputes the week with a $0 allowance and turns every
      // charge into new debt (live debt $4.34 -> $1,576.72). A
      // genuine non-zero snapshot still wins. If the household base
      // itself is genuinely 0 the fallback yields 0 anyway, so the
      // guard is safe. Snapshot columns must default to NULL, never
      // 0, so "no snapshot" stays distinguishable from
      // "intentionally 0" (see
      // supabase/week-closes-snapshot-zero-backfill.sql).
      const snap = closeByWeek.get(ws);
      const snapB = snap?.base_allowance_cents;
      const snapT = snap?.temp_increase_cents;
      const rawB = snapB != null && snapB !== 0 ? snapB : overrideByWeek.has(ws) ? overrideByWeek.get(ws)! : household.base_allowance_cents ?? 37500;
      return {
        // F-32 (build 64): a NULL household base means "unset" — the
        // $375 default applies until the admin sets a value.
        // Dec 3, 2026 (E-F7): temp 0 IS genuine — a 0 temp means "no
        // temp increase", unlike base 0 which is never valid (see the
        // Dec 2 note above). A snapshot temp of 0 wins over a
        // later-added live temp; base keeps the !== 0 guard.
        // Partial first week prorates (no snapshot yet); a stored
        // snapshot wins unchanged for already-closed weeks.
        B: snap ? rawB : householdWeekAllowance(weekMathFloor, ws, rawB).baseCents,
        T: snapT != null ? snapT : overrideByWeek.has(ws) ? 0 : tempSum(ws),
      };
    };

    let fundAvailable = (ledger ?? []).reduce((s: number, r: any) => s + (r.amount_cents ?? 0), 0);
    let shortfall = household.fund_shortfall_cents ?? 0;
    const shortfallAtStart = shortfall;
    // Merged-audit B9: week-close never writes its stale in-memory
    // shortfall absolutely. persistShortfall re-reads the live row
    // fresh, applies only the delta this run made since its last
    // persist, and writes that — so a concurrent top-up (which
    // serializes on the households row inside its own RPC) is never
    // clobbered by this run's absolute write. The delta window is
    // the read-to-write gap only, not the whole run.
    let lastPersistedShortfall = shortfallAtStart;
    // Design-questions (owner, Nov 5, audit N20): the same stale-read
    // problem also hit the surplus reductions themselves — a
    // concurrent top-up's ledger insert was invisible to the run, so
    // a same-run surplus reduction could under-apply and overstate
    // the shortfall. refreshFundState re-reads the live shortfall
    // and the live ledger sum just before a surplus reduction, and
    // reconciles this run's own deltas on top of the fresh values
    // (the same delta accounting persistShortfall uses), so the
    // reduction sees the fund as it is now, not as it was at run
    // start. A failed re-read keeps the previous values — the run
    // then behaves exactly as it did before this fix. No lock.
    let fundAvailableAtSync = fundAvailable;
    const refreshFundState = async () => {
      const { data: freshHh } = await supabaseAdmin.from('households')
        .select('fund_shortfall_cents').eq('id', householdId).single();
      if (freshHh) {
        const freshShortfall = freshHh.fund_shortfall_cents ?? lastPersistedShortfall;
        shortfall = Math.max(0, freshShortfall + (shortfall - lastPersistedShortfall));
        lastPersistedShortfall = freshShortfall;
      }
      const { data: freshLedger } = await supabaseAdmin.from('fund_ledger')
        .select('amount_cents').eq('household_id', householdId);
      if (freshLedger) {
        const freshSum = freshLedger.reduce((s: number, r: any) => s + (r.amount_cents ?? 0), 0);
        fundAvailable = freshSum + (fundAvailable - fundAvailableAtSync);
        fundAvailableAtSync = freshSum;
      }
    };
    const persistShortfall = async () => {
      const { data: fresh } = await supabaseAdmin.from('households')
        .select('fund_shortfall_cents').eq('id', householdId).single();
      const freshVal = fresh?.fund_shortfall_cents ?? lastPersistedShortfall;
      const target = Math.max(0, freshVal + (shortfall - lastPersistedShortfall));
      if (target !== freshVal) {
        const rpc = await supabase.rpc('update_fund_shortfall', { household_id: householdId, shortfall_cents: target });
        check(rpc, 'update_fund_shortfall RPC');
        shortfall = target;
      }
      lastPersistedShortfall = shortfall;
    };

    // ---- Walk range ----
    const candidateWeeks: string[] = [];
    for (const t of txns) candidateWeeks.push(weekStartOf(t.date));
    for (const c of closes) candidateWeeks.push(c.week_start);
    for (const r of releases) candidateWeeks.push(r.week_start);
    if (candidateWeeks.length === 0) {
      return json({ weeks_closed: 0, releases: 0, held_legacy: 0, restorations: 0, held_refunds_created: 0, fund_available_cents: fundAvailable, shortfall_cents: shortfall, pending_late_adjustment_cents: 0, restorations_skipped: [] });
    }
    const earliest = candidateWeeks.sort()[0];

    // ---- Late-charge precompute (total-minus-stored) ----
    // Dec 14, 2026: only charges that arrived after their locked
    // week's close was last recomputed count as late (see engine
    // lockedLateChargesTotal). Split-aware via chargeContribution.
    // A recompute_requested locked week counts its charges in
    // its own recompute, so they are not also late adjustments
    // for the absorbing week (Dec 17, 2026).
    const lockedLateTotal = lockedLateChargesTotal(
      txns,
      closes.filter((c: any) => !recomputeWeeks.has(c.week_start)),
      currentWeekStart
    );
    const alreadyPostedLate = closes.reduce((s: number, c: any) => s + (c.late_adjustment_cents ?? 0), 0);
    const unpostedLate = Math.max(0, lockedLateTotal - alreadyPostedLate);

    // Restoration debt cuts by posting week (for the walk's D input).
    const cutsByWeek = new Map<string, number>();
    for (const r of restorationEntries) {
      cutsByWeek.set(r.week_start, (cutsByWeek.get(r.week_start) ?? 0) + (r.debt_reduction_cents ?? 0));
    }

    // Write helpers: every write checked; a failure throws (P0-15).
    const check = (res: any, label: string) => {
      if (res?.error) throw new Error(`${label} failed: ${res.error.message ?? res.error}`);
      return res;
    };
    const upsertClose = async (row: any) => {
      // Fallback variants, newest columns first: a DB that has not
      // applied a migration yet must still close the week instead of
      // failing the whole run. F-13 (build 61 audit, Nov 23, 2026):
      // the old second variant dropped debt_payment_cents along with
      // the snapshot columns, so a closed week written via the
      // fallback stored NULL there — the very column the debt fund
      // reads. The intermediate variant below keeps
      // debt_payment_cents (dropping only the older snapshot
      // columns), so the fallback loses the debt figure only when
      // the debt_payment_cents column itself does not exist yet.
      // The second variant below drops only set_aside_cents (Dec 9,
      // 2026): a DB that has not applied that column yet still
      // stores base/temp/debt_payment, losing only the set-aside
      // total (compute-week derives it on the fly for such weeks).
      const variants = [
        row,
        (({ recompute_requested: _r, ...rest }: any) => rest)(row),
        (({ set_aside_cents: _s, recompute_requested: _r, ...rest }: any) => rest)(row),
        { household_id: row.household_id, week_start: row.week_start, surplus_cents: row.surplus_cents, outgoing_debt_cents: row.outgoing_debt_cents, late_adjustment_cents: row.late_adjustment_cents, debt_payment_cents: row.debt_payment_cents },
        { household_id: row.household_id, week_start: row.week_start, surplus_cents: row.surplus_cents, outgoing_debt_cents: row.outgoing_debt_cents, late_adjustment_cents: row.late_adjustment_cents },
        { household_id: row.household_id, week_start: row.week_start, surplus_cents: row.surplus_cents, outgoing_debt_cents: row.outgoing_debt_cents },
      ];
      let lastErr: any = null;
      for (const payload of variants) {
        const res = await supabaseAdmin.from('week_closes').upsert(payload, { onConflict: 'household_id,week_start' });
        if (!res.error) return;
        lastErr = res.error;
      }
      throw new Error(`week_closes upsert failed: ${lastErr?.message ?? lastErr}`);
    };
    const upsertRelease = async (row: any) => {
      const variants = [row, (({ closed_at: _c, ...rest }: any) => rest)(row)];
      let lastErr: any = null;
      for (const payload of variants) {
        const res = await supabaseAdmin.from('surplus_releases').upsert(payload, { onConflict: 'household_id,week_start' });
        if (!res.error) return;
        lastErr = res.error;
      }
      throw new Error(`surplus_releases upsert failed: ${lastErr?.message ?? lastErr}`);
    };
    const insertRelease = async (row: any) => {
      // delta3 concurrent-run hardening: two runs that both loaded "no
      // release row" for the same week can both reach this insert, and
      // the second hits the (household_id, week_start) unique key (the
      // Nov 2 concurrent-run 500 mode). A unique violation means the
      // other run already created this release, so it is swallowed —
      // the caller's in-memory copy is a fresh pending row (release_date
      // 7 days out), which the due-check below correctly leaves alone.
      // Fallback variants, newest columns first: a DB that has not
      // applied a migration yet must still create the release instead
      // of failing the whole run. The third variant drops the
      // surplus-destination snapshot columns (Dec 9, 2026) along with
      // closed_at, so a pre-migration close still lands the release
      // (destination NULL = legacy 'extra_spending' at release time).
      const isUniqueViolation = (e: any) => e?.code === '23505';
      const stripClosedAt = ({ closed_at: _c, ...rest }: any) => rest;
      const stripNewCols = ({ closed_at: _c, destination: _d, destination_fund_id: _f, ...rest }: any) => rest;
      const variants = [row, stripClosedAt(row), stripNewCols(row)];
      let lastErr: any = null;
      for (const payload of variants) {
        const res = await supabaseAdmin.from('surplus_releases').insert(payload);
        if (!res.error) return;
        if (isUniqueViolation(res.error)) return;
        lastErr = res.error;
      }
      check({ error: lastErr }, 'surplus_releases insert');
    };

    // Claim a pending release (conditional update, P1-9). Returns true
    // when this run won the claim, false when another run won.
    const claimRelease = async (ws: string, releasedCents: number) => {
      const res = await supabaseAdmin.from('surplus_releases')
        .update({ status: 'released', released_cents: releasedCents })
        .eq('household_id', householdId)
        .eq('week_start', ws)
        .eq('status', 'pending')
        .select('week_start');
      check(res, 'surplus_releases release claim');
      return (res.data ?? []).length > 0;
    };
    const releaseDue = async (ws: string, surplusCents: number, dest: string | null, destFundId: string | null) => {
      // Computes the shortfall offset from CURRENT in-memory shortfall,
      // claims, then routes the remainder by the release row's
      // SNAPSHOTTED destination (Dec 9, 2026 — the setting in effect
      // when the week closed; NULL on legacy rows = 'extra_spending').
      // Shortfall offsets FIRST, unchanged (applied = min(shortfall,
      // surplus); toFund = surplus - applied). On ledger failure the
      // claim is best-effort reverted and the error propagates — but
      // ONLY when no money has moved yet: once a debt payment or an
      // event-fund credit has landed, reverting the claim would let a
      // re-run pay the same surplus a second time, so the claim is
      // left released and the error stays loud instead.
      // Design-questions (owner, Nov 5): re-read the fund first, so
      // a concurrent top-up is visible to this reduction.
      await refreshFundState();
      const applied = Math.min(shortfall, surplusCents);
      const toFund = surplusCents - applied;
      const won = await claimRelease(ws, toFund);
      if (!won) return false;
      const snapDest = dest ?? 'extra_spending';
      // Final destination after fallback. amountAtDest is the amount
      // that arrived at the FINAL destination: when a debt payment
      // fell back in part, the debt-paid part is
      // toFund - amountAtDest (the audit detail names both parts).
      let finalDest = 'extra_spending';
      let finalFundId: string | null = null;
      let finalName = 'Extra Spending';
      let amountAtDest = toFund;
      let fellBack = false;
      let fallbackReason: string | null = null;
      let auditDetail = '';
      let moneyMoved = false;
      try {
        if (toFund === 0) {
          // All of the surplus covered the shortfall: nothing reaches
          // a destination, but the notice is still created below.
          auditDetail = `Surplus ${surplusCents} cents for week ${ws} covered a fund shortfall of ${applied} cents; nothing reached a destination.`;
        } else if (snapDest === 'debt') {
          const debtRes = await supabaseAdmin.rpc('debt_balance_cents', { p_household_id: householdId });
          check(debtRes, 'debt_balance_cents read');
          const vDebt = Math.max(0, (debtRes.data ?? 0) as number);
          const paid = Math.min(toFund, vDebt);
          if (paid > 0) {
            check(await supabaseAdmin.from('debt_payments').insert({
              household_id: householdId, amount_cents: paid, source: 'surplus_release',
              week_start: currentWeekStart,
              note: `Surplus released for week ${ws} paid toward the carried debt.`,
              created_by: user.id,
            }), 'debt_payments surplus_release insert');
            moneyMoved = true;
          }
          const remainder = toFund - paid;
          if (remainder > 0) {
            check(await supabaseAdmin.from('fund_ledger').insert({
              household_id: householdId, kind: 'release', amount_cents: remainder,
              week_start: ws, note: `Surplus released for week ${ws}`, created_by: user.id,
            }), 'fund_ledger release insert');
            fundAvailable += remainder;
            moneyMoved = true;
          }
          if (paid >= toFund) {
            finalDest = 'debt'; finalFundId = null; finalName = 'Debt'; amountAtDest = toFund;
            auditDetail = `Surplus ${surplusCents} cents for week ${ws} released to Debt (${paid} cents paid toward the carried debt).`;
          } else {
            // Partial payment or no debt left: the remainder falls
            // back to Extra Spending and the notice names the
            // fallback — the money never waits silently.
            finalDest = 'extra_spending'; finalFundId = null; finalName = 'Extra Spending';
            amountAtDest = remainder; fellBack = true; fallbackReason = 'no_debt';
            auditDetail = paid > 0
              ? `Surplus ${surplusCents} cents for week ${ws} released: ${paid} cents paid toward the carried debt, ${remainder} cents fell back to Extra Spending (no debt left).`
              : `Surplus ${surplusCents} cents for week ${ws} released to Extra Spending (destination was Debt, but there is no debt left).`;
          }
        } else if (snapDest === 'tzedaka') {
          // No server money row: charity is app-side, same as refund
          // decisions — the app credits Tzedaka Available from the
          // notice. The notice below is the whole record.
          finalDest = 'tzedaka'; finalFundId = null; finalName = 'Tzedaka'; amountAtDest = toFund;
          auditDetail = `Surplus ${surplusCents} cents for week ${ws} released to Tzedaka (app credits Tzedaka Available from the notice; no server money row).`;
        } else if (snapDest === 'event_fund' && destFundId) {
          const fundName = await supabaseAdmin.rpc('credit_event_fund', { p_fund_id: destFundId, p_amount_cents: toFund });
          check(fundName, 'credit_event_fund');
          if (fundName.data) {
            finalDest = 'event_fund'; finalFundId = destFundId; finalName = fundName.data as string; amountAtDest = toFund;
            moneyMoved = true;
            auditDetail = `Surplus ${surplusCents} cents for week ${ws} released to event fund ${finalName}.`;
          } else {
            // Fund deleted since the close: fall back to Extra Spending.
            check(await supabaseAdmin.from('fund_ledger').insert({
              household_id: householdId, kind: 'release', amount_cents: toFund,
              week_start: ws, note: `Surplus released for week ${ws}`, created_by: user.id,
            }), 'fund_ledger release insert');
            fundAvailable += toFund;
            moneyMoved = true;
            finalDest = 'extra_spending'; finalFundId = null; finalName = 'Extra Spending';
            amountAtDest = toFund; fellBack = true; fallbackReason = 'fund_gone';
            auditDetail = `Surplus ${surplusCents} cents for week ${ws} released to Extra Spending (destination event fund no longer exists).`;
          }
        } else {
          // extra_spending, or a legacy NULL snapshot, or an
          // event_fund snapshot whose fund id is already NULL.
          check(await supabaseAdmin.from('fund_ledger').insert({
            household_id: householdId, kind: 'release', amount_cents: toFund,
            week_start: ws, note: `Surplus released for week ${ws}`, created_by: user.id,
          }), 'fund_ledger release insert');
          fundAvailable += toFund;
          moneyMoved = true;
          finalDest = 'extra_spending'; finalFundId = null; finalName = 'Extra Spending'; amountAtDest = toFund;
          if (snapDest === 'event_fund') {
            fellBack = true; fallbackReason = 'fund_gone';
            auditDetail = `Surplus ${surplusCents} cents for week ${ws} released to Extra Spending (destination event fund no longer exists).`;
          } else {
            auditDetail = `Surplus ${surplusCents} cents for week ${ws} released to the Extra Fund.`;
          }
        }
        shortfall -= applied;
        // Surplus notice (Dec 9, 2026): created AFTER the money
        // moves, only when this run won the claim, and EVEN when
        // toFund = 0 (all surplus covered the shortfall) — but NOT
        // for a $0 surplus covering $0 shortfall, which moved no
        // money (Dec 14, 2026 noise fix). The unique
        // key + 23505 ignore make a re-run a no-op, same pattern as
        // insertRelease. A notice failure after money moved must
        // never revert the claim (that would double-pay on re-run)
        // and never 500 the run: it is logged, and the money + audit
        // rows below are still the record.
        if (surplusNoticesAvailable && shouldWriteSurplusNotice(surplusCents, applied)) {
          const notice = {
            household_id: householdId, week_start: ws,
            surplus_cents: surplusCents, amount_cents: amountAtDest,
            shortfall_cents: applied, destination: finalDest,
            destination_fund_id: finalFundId, destination_name: finalName,
            fell_back: fellBack, fallback_reason: fallbackReason,
          };
          const nres = await supabaseAdmin.from('surplus_notices').insert(notice);
          if (nres.error && (nres.error as any).code !== '23505') {
            const nretry = await supabaseAdmin.from('surplus_notices').insert(notice);
            if (nretry.error && (nretry.error as any).code !== '23505') {
              console.error('week-close: surplus notice insert failed:', (nretry.error as any).message ?? nretry.error);
            }
          }
        }
      } catch (e) {
        if (!moneyMoved) {
          await supabaseAdmin.from('surplus_releases')
            .update({ status: 'pending', released_cents: 0 })
            .eq('household_id', householdId)
            .eq('week_start', ws)
            .eq('status', 'released');
        } else {
          console.error('week-close: surplus release failed after money moved (claim left released, no re-run will retry it):', (e as any)?.message ?? e);
        }
        throw e;
      }
      check(await supabaseAdmin.from('audit_log').insert({
        household_id: householdId, actor: user.id, actor_name: 'admin',
        action: 'Surplus released',
        detail: auditDetail,
      }), 'audit_log insert');
      return true;
    };

    // ---- Walk ----
    let Dchain = 0;
    {
      const before = closes.filter((c: any) => c.week_start < earliest).sort((a: any, b: any) => (a.week_start < b.week_start ? 1 : -1))[0];
      Dchain = before ? (before.outgoing_debt_cents ?? 0) : 0;
    }
    // Determine the absorbing week for unposted late charges: the
    // most recent completed week that will be (re)computed.
    let absorbingWeek: string | null = null;
    for (let ws = earliest; ws < currentWeekStart; ws = addDays(ws, 7)) {
      const locked = isWeekLocked(ws, currentWeekStart);
      if (!(locked && closeByWeek.has(ws))) absorbingWeek = ws;
    }
    const pendingLateAfterRun = absorbingWeek ? 0 : unpostedLate;

    // Late-charge notices (Dec 6, 2026): capture the current
    // week's incoming debt and debt payment BEFORE the walk
    // recomputes any closed week, so a recompute that changes a
    // closed week's totals can report the before/after on this
    // week's allowance. D and the payment mirror compute-week
    // exactly (latest close before this week, minus restoration
    // cuts / debt payments after it, plus adjustments after it).
    // The latest close is fixed here (before the walk): a week
    // closed for the FIRST time in this run is expected, not a
    // late arrival, so it must not move the notice's before/after.
    const latestCloseBeforeRun = closes
      .filter((c: any) => c.week_start < currentWeekStart)
      .sort((a: any, b: any) => (a.week_start < b.week_start ? 1 : -1))[0] ?? null;
    const lateNoticeBefore = (() => {
      if (!latestCloseBeforeRun) return null;
      const cuts = restorationDebtCutsAfterClose(restorationEntries, latestCloseBeforeRun.week_start, currentWeekStart);
      const pays = debtPaymentsAfterClose(debtPaymentRows, latestCloseBeforeRun.week_start, currentWeekStart);
      const adjs = debtAdjustmentsAfterClose(debtAdjustmentRows, latestCloseBeforeRun.week_start, currentWeekStart);
      const dBefore = Math.max(0, (latestCloseBeforeRun.outgoing_debt_cents ?? 0) - cuts - pays + adjs);
      const bCurrent = weekPolicy(currentWeekStart).B;
      const allRule = !debtRuleMissing && debtRule?.mode === 'all';
      const pBefore = debtRuleMissing ? dBefore : debtRulePayment(debtRule, bCurrent, dBefore);
      const payBefore = computeWeek({ B: bCurrent, T: 0, D: dBefore, C: 0, P: pBefore, ...(allRule ? { uncappedDebtPayment: true } : {}) }).debtPayment;
      return { bCurrent, allRule, dBefore, payBefore, cuts, pays, adjs, lastWs: latestCloseBeforeRun.week_start };
    })();
    // Recomputed closed weeks whose totals changed because a
    // transaction arrived after the week first closed. One entry
    // per changed week; several late transactions in one week
    // share that week's entry (no per-transaction spam).
    const lateChanges: { ws: string; oldDebt: number; newDebt: number; oldSurplus: number; newSurplus: number; late: any[] }[] = [];

    let weeksClosed = 0, releasesDone = 0, heldLegacy = 0;
    const closedWeekStarts: string[] = [];
    const unlinkedExcessByWeek: { week_start: string; unlinked_excess_cents: number }[] = [];
    const handledReleaseWeeks = new Set<string>();
    for (let ws = earliest; ws < currentWeekStart; ws = addDays(ws, 7)) {
      const locked = isWeekLocked(ws, currentWeekStart);
      const existingClose = closeByWeek.get(ws);
      if (locked && existingClose && !recomputeWeeks.has(ws)) {
        // Locked history never changes: chain from recorded
        // values. A recompute_requested locked week (confirmed
        // locked-week change, Dec 17, 2026) falls through and
        // recomputes from current transactions instead.
        Dchain = existingClose.outgoing_debt_cents ?? 0;
        continue;
      }
      const { B, T } = weekPolicy(ws);
      const storedLate = existingClose?.late_adjustment_cents ?? 0;
      const lateWs = ws === absorbingWeek ? storedLate + unpostedLate : storedLate;
      // C for this week: own + open-week linked refunds + unlinked
      // refunds + late. (weekCharges adds the STORED late; replace it
      // with lateWs for the absorbing week.)
      const lockedNow = lockedForMath(ws);
      const Cnet = ownCharges(ws)
        + (lockedNow ? 0 : linkedPostedToWeek(ws))
        + unlinkedPostedInWeek(ws)
        + lateWs;
      const Dws = Math.max(0, Dchain - (cutsByWeek.get(ws) ?? 0) - (debtPaymentsByWeek.get(ws) ?? 0) + (debtAdjustmentsByWeek.get(ws) ?? 0));
      // Debt payment for this week (Carried Debt fund, build 29):
      // the rule in effect now, from the base only. No rule (the
      // SQL not applied yet) means the old behaviour — P = Dws, the
      // base absorbs the whole debt — and the surplus-to-debt step
      // below is skipped entirely, so the walk is the old walk.
      // ALL (owner, Dec 2, 2026): the payment is the whole
      // remaining debt, even above the base — the B cap in
      // computeWeek is skipped for this mode only. The stored
      // debt_payment_cents below is then the full debt, and the
      // card's Remaining After This Week reads $0.
      const P = debtRuleMissing ? Dws : debtRulePayment(debtRule, B, Dws);
      // R (Dec 6, 2026): fund returns to Spending for this week.
      // P is computed from the ORIGINAL B and is unaffected by R.
      const capacitySlice = capacitySliceForWeek(ws);
      const result = computeWeek({ B, T, R: returnsSum(ws), D: Dws, C: Math.max(0, Cnet), S: capacitySlice, P, ...(!debtRuleMissing && debtRule?.mode === 'all' ? { uncappedDebtPayment: true } : {}) });

      // Weekly set-aside (owner, Dec 3, 2026 — §3.9 as redesigned,
      // as reversed Dec 7, 2026): the set-aside is the first slice
      // of the week's budget, so the week's surplus is computed from
      // the allowance NET of it — the same dollar is never credited
      // twice. Only the week whose close opens the CURRENT week is
      // netted: older weeks in a catch-up run are history (their
      // surpluses were already released). The amount netted is the
      // TOP-UP for the new week — the FULL target when the mode is
      // on. Manual transfers are ADDITIONAL to the target (owner,
      // Dec 7, 2026), so they are netted separately below via
      // allowanceOutByWeek, never subtracted from the top-up. The
      // set-aside + mode come from the new week's snapshot (locked
      // when the week opened), never the live values. When the week
      // overspent, earnedSurplus is already 0, so the netting
      // changes nothing and the set-aside credit below still stands
      // (see there).
      const opensCurrentWeek = addDays(ws, 7) === currentWeekStart;
      const currentSetAside = setAsideForWeek(currentWeekStart);
      const currentTopUp = currentSetAside.mode === 'on'
        ? currentSetAside.amount
        : 0;
      // Capacity-rule weeks already paid their own slice inside
      // the engine (S above): netting the next top-up or the
      // allowance outflows again would count the slice twice.
      const earnedAfterSetAside = capacitySlice > 0 || ws >= CAPACITY_RULE_FROM_WEEK
        ? result.earnedSurplus
        : opensCurrentWeek
        ? Math.max(0, result.earnedSurplus - currentTopUp)
        : result.earnedSurplus;

      // Allowance outflows (owner, Dec 2, 2026 — allowance as a
      // funding source): this week's manual debt payments from
      // the allowance and one-time transfers to the Extra Spending
      // fund are netted out of the earned surplus, exactly like
      // the set-aside above — the same dollar is never credited
      // twice. The payment side is already in Dws (via
      // debtPaymentsByWeek above); this is the surplus side only.
      // When the week overspent, earnedSurplus is already 0, so
      // the netting changes nothing — the payment still stands
      // in the debt chain and the transfer still stands in the
      // fund ledger.
      const partialFirstWeek = !existingClose
        && !householdWeekAllowance(weekMathFloor, ws, B).surplusAllowed;
      const earnedAfterAllowance = partialFirstWeek
        ? 0
        : ws >= CAPACITY_RULE_FROM_WEEK
        ? earnedAfterSetAside
        : Math.max(0, earnedAfterSetAside - (allowanceOutByWeek.get(ws) ?? 0));

      // Surplus pays the debt down FIRST (same shortfall-first
      // logic as the Extra Fund top-up rule, Nov 3, 2026): only the
      // remainder becomes surplus for the fund. The close stores
      // the outgoing debt NET of this payment, and the
      // surplus_releases row stores only the fund-bound remainder —
      // so the payment is never counted twice: a 'surplus'
      // debt_payments row is not subtracted again from D (see
      // engine.mjs debtPaymentsAfterClose).
      const surplusToDebt = debtRuleMissing ? 0 : Math.min(earnedAfterAllowance, result.outgoingDebt);
      const outgoingStored = result.outgoingDebt - surplusToDebt;
      const fundBoundSurplus = earnedAfterAllowance - surplusToDebt;

      // Version-aware set-aside total for the week being closed
      // (owner, Dec 9, 2026 — pastWeeks split): the week's OWN Extra
      // Spending set-aside, stored on the close so the past-weeks
      // display reads history instead of recomputing it with today's
      // model. Same marker as compute-week: a week starting
      // 2026-12-06 or later is additive (target + moved); an earlier
      // week is Model B (max(target, moved)). The target comes from
      // the week's own snapshot (locked when the week started);
      // mode off means target 0. A recompute of an old week rewrites
      // its stored total with its own model, never today's. A
      // transfer made after the close runs (same week, still open
      // that Sunday) is picked up by the next recompute — same
      // staleness rule as the other stored figures.
      const closeSetAside = setAsideForWeek(ws);
      const closeSetAsideTarget = closeSetAside.mode === 'on' ? closeSetAside.amount : 0;
      const closeSetAsideMoved = setAsideMovedByWeek.get(ws) ?? 0;
      const closeSetAsideTotal = ws >= '2026-12-06'
        ? closeSetAsideTarget + closeSetAsideMoved
        : Math.max(closeSetAsideTarget, closeSetAsideMoved);

      await upsertClose({
        household_id: householdId, week_start: ws,
        surplus_cents: fundBoundSurplus,
        outgoing_debt_cents: outgoingStored,
        base_allowance_cents: B,
        temp_increase_cents: T,
        late_adjustment_cents: lateWs,
        debt_payment_cents: P,
        set_aside_cents: closeSetAsideTotal,
        recompute_requested: false,
        updated_at: new Date().toISOString(),
      });
      closeByWeek.set(ws, {
        week_start: ws, surplus_cents: fundBoundSurplus,
        outgoing_debt_cents: outgoingStored, late_adjustment_cents: lateWs,
        base_allowance_cents: B, temp_increase_cents: T,
        debt_payment_cents: P,
        created_at: existingClose?.created_at ?? new Date().toISOString(),
      });
      // Late-charge notice (Dec 6, 2026): a RECOMPUTE of a week
      // that already had a close row changed its totals. Only a
      // newly arrived transaction counts — a change with no late
      // transaction (e.g. a user exclusion, a rule change) is
      // something the owner did knowingly, not a silent arrival,
      // so it creates no notice. Locked weeks never recompute
      // (they `continue` above), so they can never land here.
      // Attribution fix (Dec 6, 2026): "late" is measured against
      // the stored close's LAST RECOMPUTE (updated_at), not its
      // first creation (created_at). The baseline being compared
      // is the stored close — the latest recompute — which already
      // includes every transaction that existed when it ran. A
      // transaction created after the first close but before that
      // recompute is already in the baseline, so it cannot explain
      // a change vs the baseline; listing it misattributes a
      // user-caused change (e.g. an exclusion or a fund tag) to a
      // late arrival. updated_at falls back to created_at for
      // closes written before the column existed. A charge tagged
      // to an event fund is also excluded: it contributes 0 to
      // weekly spending (engine chargeContribution), so its
      // arrival cannot move this week's totals.
      if (existingClose) {
        const oldDebt = existingClose.outgoing_debt_cents ?? 0;
        const oldSurplus = existingClose.surplus_cents ?? 0;
        if (outgoingStored !== oldDebt || fundBoundSurplus !== oldSurplus) {
          const closeCutoff = existingClose.updated_at ?? existingClose.created_at;
          const closeCutoffAt = closeCutoff ? new Date(closeCutoff).getTime() : 0;
          const late = txns.filter((t: any) =>
            weekStartOf(t.date) === ws
            && t.created_at && new Date(t.created_at).getTime() > closeCutoffAt
            && t.state !== 'reversed' && t.excluded !== true
            && (t.kind === 'charge' || t.kind === 'fund_charge' || t.kind === 'refund')
            && !((t.kind === 'charge' || t.kind === 'fund_charge') && t.event_fund_id != null));
          if (late.length > 0) {
            lateChanges.push({ ws, oldDebt, newDebt: outgoingStored, oldSurplus, newSurplus: fundBoundSurplus, late });
          }
        }
      }
      // Surplus-to-debt payment ledger (build 29): one 'surplus'
      // row per week. A partial unique index on (household_id,
      // week_start) WHERE source = 'surplus' keeps re-runs
      // idempotent — the row is selected first, then inserted or
      // updated (a plain upsert cannot target a partial index), and
      // deleted when a recompute yields zero, so a payment that no
      // longer happens leaves no trace.
      if (!debtRuleMissing) {
        if (surplusToDebt > 0) {
          const existing = await supabaseAdmin.from('debt_payments')
            .select('id, amount_cents').eq('household_id', householdId)
            .eq('week_start', ws).eq('source', 'surplus').maybeSingle();
          check(existing, 'debt_payments surplus read');
          if (existing.data) {
            if (existing.data.amount_cents !== surplusToDebt) {
              check(await supabaseAdmin.from('debt_payments').update({ amount_cents: surplusToDebt }).eq('id', existing.data.id), 'debt_payments surplus update');
            }
          } else {
            const ins = await supabaseAdmin.from('debt_payments').insert({
              household_id: householdId, amount_cents: surplusToDebt, source: 'surplus', week_start: ws, note: '', created_by: null,
            });
            if (ins.error) {
              if (ins.error.code === '23505') {
                // A concurrent run inserted the same row; align it.
                const again = await supabaseAdmin.from('debt_payments')
                  .select('id, amount_cents').eq('household_id', householdId)
                  .eq('week_start', ws).eq('source', 'surplus').maybeSingle();
                if (again.data && again.data.amount_cents !== surplusToDebt) {
                  check(await supabaseAdmin.from('debt_payments').update({ amount_cents: surplusToDebt }).eq('id', again.data.id), 'debt_payments surplus update');
                }
              } else {
                check(ins, 'debt_payments surplus insert');
              }
            }
          }
          check(await supabaseAdmin.from('audit_log').insert({
            household_id: householdId, actor: user.id, actor_name: 'admin',
            action: 'Surplus paid toward debt',
            detail: `Surplus ${surplusToDebt} cents for week ${ws} paid toward the carried debt before the remainder became surplus.`,
          }), 'audit_log insert');
        } else {
          check(await supabaseAdmin.from('debt_payments').delete()
            .eq('household_id', householdId).eq('week_start', ws).eq('source', 'surplus'),
            'debt_payments surplus delete');
        }
      }
      // Weekly set-aside credit (owner, Dec 3, 2026 — §3.9 as
      // redesigned, as reversed Dec 7, 2026): when this close opens
      // the current week, the fund holds the week's set-aside TARGET
      // as the credit — manual transfers are ADDITIONAL to it, so
      // the fund holds target + transfers for the week, and the
      // credit is available to tag against during the new week.
      // RECONCILED on every run, not insert-once: the credit row is
      // SET to the full target (or 0 when the mode is off). A
      // transfer made after the week opened no longer shrinks it;
      // a set-aside raised for a later week grows it back. The row
      // is keyed by (household, kind 'set_aside', week_start), so
      // the same week is never credited twice. When the mode is off
      // there is no credit (top-up 0). The credit stands even when
      // the week overspent (surplus $0 above): it was the week's
      // budget allocation, and the surplus was already net of it, so
      // the same dollar is never credited twice.
      // Edge: if purchases were already tagged against a higher cap and
      // the credit shrinks, the remaining cap can go negative — the tag
      // guard then refuses NEW tags, and existing tags stay. Honest, and
      // it self-corrects as the fund recovers.
      // N-F6 (Dec 3, 2026): the credit is a real upsert now
      // (upsert_set_aside_credit, supabase/
      // fund-ledger-set-aside-unique.sql), backed by the partial
      // unique index on (household_id, week_start) WHERE kind =
      // 'set_aside' — two concurrent runs can no longer both insert.
      // PostgREST upsert({ onConflict }) cannot express the partial
      // index's predicate (Postgres 42P10), so the helper carries it.
      if (opensCurrentWeek) {
        const setAsideUp = await supabaseAdmin.rpc('upsert_set_aside_credit', {
          p_household_id: householdId, p_week_start: currentWeekStart,
          p_amount_cents: currentTopUp,
          p_note: `Weekly set-aside for week ${currentWeekStart}`, p_created_by: user.id,
        });
        check(setAsideUp, 'fund_ledger set-aside upsert');
        const setAsideRow = (setAsideUp.data ?? [])[0];
        if (setAsideRow?.action === 'inserted') {
          check(await supabaseAdmin.from('audit_log').insert({
            household_id: householdId, actor: user.id, actor_name: 'admin',
            action: 'Weekly set-aside credited',
            detail: `Weekly set-aside ${currentTopUp} cents credited to the Extra Spending fund for week ${currentWeekStart}.`,
          }), 'audit_log insert');
        } else if (setAsideRow?.action === 'updated') {
          check(await supabaseAdmin.from('audit_log').insert({
            household_id: householdId, actor: user.id, actor_name: 'admin',
            action: 'Weekly set-aside adjusted',
            detail: `Weekly set-aside for week ${currentWeekStart} adjusted${setAsideRow.old_amount_cents != null ? ` from ${setAsideRow.old_amount_cents} cents` : ''} to ${currentTopUp} cents (manual transfers are additional to the weekly target).`,
          }), 'audit_log insert');
        }
      }
      weeksClosed += 1;
      closedWeekStarts.push(ws);
      // Defence in depth (Nov 5, 2026): record any unlinked-refund
      // excess for this week so it is visible in the response instead
      // of silently floored away.
      if (unlinkedExcessInWeek(ws) > 0) {
        unlinkedExcessByWeek.push({ week_start: ws, unlinked_excess_cents: unlinkedExcessInWeek(ws) });
      }

      const existingRelease = releaseByWeek.get(ws);
      if (existingRelease) {
        if (existingRelease.status === 'held') {
          // Legacy old-model held release: left untouched, never
          // auto-released (see S2_NOTES.md). Counted, not changed.
          heldLegacy += 1;
        } else if (existingRelease.status === 'released') {
          const oldSurplus = existingRelease.surplus_cents ?? 0;
          if (fundBoundSurplus < oldSurplus) {
            // Reduction after release (A4): fund to at most zero,
            // remainder becomes shortfall. Re-read the fund first
            // (design-questions, owner, Nov 5): a concurrent top-up
            // is visible to this reduction, not just to the persist.
            await refreshFundState();
            const reduction = oldSurplus - fundBoundSurplus;
            const applied = Math.min(reduction, fundAvailable);
            if (applied > 0) {
              check(await supabaseAdmin.from('fund_ledger').insert({
                household_id: householdId, kind: 'adjustment', amount_cents: -applied,
                week_start: ws, note: `Surplus correction for week ${ws}`, created_by: user.id,
              }), 'fund_ledger adjustment insert');
              fundAvailable -= applied;
            }
            shortfall += reduction - applied;
            // P2-M4 (Nov 8, 2026): the fund was debited by `applied`
            // above, so the released total must fall by the same
            // amount — keeping the old released_cents overstated
            // what the fund received from this week.
            const newReleasedCents = Math.max(0, (existingRelease.released_cents ?? 0) - applied);
            await upsertRelease({
              household_id: householdId, week_start: ws,
              surplus_cents: fundBoundSurplus,
              release_date: existingRelease.release_date,
              status: 'released',
              released_cents: newReleasedCents,
            });
            releaseByWeek.set(ws, { ...existingRelease, surplus_cents: fundBoundSurplus, released_cents: newReleasedCents });
          } else if (fundBoundSurplus > oldSurplus) {
            // Increase after release (P1-7): release the delta net
            // of shortfall. Re-read the fund first (design-questions,
            // owner, Nov 5): the claim below and the offset after it
            // must see a concurrent top-up. Claim first (optimistic on old surplus)
            // so a concurrent run cannot double-release the delta.
            await refreshFundState();
            const delta = fundBoundSurplus - oldSurplus;
            const claim = await supabaseAdmin.from('surplus_releases')
              .update({
                surplus_cents: fundBoundSurplus,
                released_cents: (existingRelease.released_cents ?? 0) + Math.max(0, delta - shortfall),
              })
              .eq('household_id', householdId)
              .eq('week_start', ws)
              .eq('status', 'released')
              .eq('surplus_cents', oldSurplus)
              .select('week_start');
            check(claim, 'surplus_releases delta claim');
            if ((claim.data ?? []).length > 0) {
              const offset = Math.min(shortfall, delta);
              const toFund = delta - offset;
              shortfall -= offset;
              try {
                if (toFund > 0) {
                  check(await supabaseAdmin.from('fund_ledger').insert({
                    household_id: householdId, kind: 'release', amount_cents: toFund,
                    week_start: ws, note: `Surplus increase released for week ${ws}`, created_by: user.id,
                  }), 'fund_ledger delta release insert');
                  fundAvailable += toFund;
                }
              } catch (e) {
                await supabaseAdmin.from('surplus_releases')
                  .update({ surplus_cents: oldSurplus, released_cents: existingRelease.released_cents ?? 0 })
                  .eq('household_id', householdId)
                  .eq('week_start', ws)
                  .eq('status', 'released');
                throw e;
              }
              releaseByWeek.set(ws, {
                ...existingRelease, surplus_cents: fundBoundSurplus,
                released_cents: (existingRelease.released_cents ?? 0) + toFund,
              });
              releasesDone += 1;
            }
          }
          // Equal surplus: nothing to change.
        } else if (existingRelease.status === 'pending') {
          // P1-6 for legacy rows: derive closed_at from the close
          // row when missing so the pending window anchors to the
          // actual close, then keep release_date = closed_at + 7.
          let closedAt = existingRelease.closed_at ?? null;
          let releaseDate = existingRelease.release_date;
          if (!closedAt && existingClose?.created_at) {
            closedAt = existingClose.created_at;
            const d = new Date(closedAt);
            const parts = new Intl.DateTimeFormat('en-US', {
              timeZone: 'America/New_York', year: 'numeric', month: '2-digit', day: '2-digit',
            }).formatToParts(d);
            const get = (t: string) => parts.find((p: any) => p.type === t).value;
            releaseDate = addDays(`${get('year')}-${get('month')}-${get('day')}`, 7);
          }
          await upsertRelease({
            household_id: householdId, week_start: ws,
            surplus_cents: fundBoundSurplus,
            release_date: releaseDate,
            status: 'pending',
            released_cents: existingRelease.released_cents ?? 0,
            closed_at: closedAt,
          });
          releaseByWeek.set(ws, {
            ...existingRelease, surplus_cents: fundBoundSurplus,
            release_date: releaseDate, closed_at: closedAt,
          });
        }
      } else {
        // New release: pending 7 days from the ACTUAL close (today).
        // Surplus destination (Dec 9, 2026): stamp the household's
        // CURRENT setting onto the release row now. A setting change
        // after this close does NOT redirect this surplus — it
        // applies from the next week that closes. A NULL stamp (SQL
        // not applied yet — liveSurplusDestination stays null) is
        // stripped by insertRelease's fallback variants and reads
        // back as legacy 'extra_spending' at release time.
        const rel = {
          household_id: householdId, week_start: ws,
          surplus_cents: fundBoundSurplus,
          release_date: addDays(today, 7),
          status: 'pending',
          released_cents: 0,
          closed_at: new Date().toISOString(),
          destination: liveSurplusDestination,
          destination_fund_id: liveSurplusDestination === 'event_fund' ? liveSurplusDestinationFundId : null,
        };
        await insertRelease(rel);
        releaseByWeek.set(ws, { ...rel, closed_at: rel.closed_at });
      }

      // Due release for this week.
      const rel = releaseByWeek.get(ws);
      handledReleaseWeeks.add(ws);
      if (rel && rel.status === 'pending' && rel.release_date <= today) {
        if (await releaseDue(ws, rel.surplus_cents ?? 0, rel.destination ?? null, rel.destination_fund_id ?? null)) releasesDone += 1;
      }
      Dchain = outgoingStored;
    }

    // Second pass: due releases for weeks not walked (locked +
    // existing closes whose releases are still pending).
    for (const [ws, rel] of releaseByWeek) {
      if (handledReleaseWeeks.has(ws)) continue;
      if (rel.status === 'pending' && rel.release_date <= today) {
        if (await releaseDue(ws, rel.surplus_cents ?? 0, rel.destination ?? null, rel.destination_fund_id ?? null)) releasesDone += 1;
      } else if (rel.status === 'held') {
        heldLegacy += 1;
      }
    }

    // Persist release-driven shortfall before restoration, so a
    // restoration failure never loses the release shortfall.
    await persistShortfall();

    // Late-charge notices (Dec 6, 2026): record one notice per
    // recomputed week whose totals changed because a transaction
    // arrived after the week first closed. The notice carries the
    // week's before/after (overspend + surplus), the late
    // transactions, and the effect on THIS week's debt payment
    // (before/after) — so the app can show what arrived, where it
    // landed, and how the allowance moved. The payment after uses
    // the latest close's UPDATED outgoing debt (the recompute's
    // propagated effect); the payment before uses the stored one.
    // A recompute that changed nothing creates no notice, and the
    // partial unique index makes a repeat detection of the same
    // resulting state a no-op (23505 ignored, like restoration
    // entries). This is visibility only — no accounting changes.
    if (lateChanges.length > 0 && lateNoticeBefore) {
      const lastAfter = closeByWeek.get(lateNoticeBefore.lastWs);
      const dAfter = Math.max(0, (lastAfter?.outgoing_debt_cents ?? 0) - lateNoticeBefore.cuts - lateNoticeBefore.pays + lateNoticeBefore.adjs);
      const pAfterRaw = debtRuleMissing ? dAfter : debtRulePayment(debtRule, lateNoticeBefore.bCurrent, dAfter);
      const payAfter = computeWeek({ B: lateNoticeBefore.bCurrent, T: 0, D: dAfter, C: 0, P: pAfterRaw, ...(lateNoticeBefore.allRule ? { uncappedDebtPayment: true } : {}) }).debtPayment;
      const isUniqueViolation = (e: any) => e?.code === '23505';
      const fmtMoney = (cents: number) => `$${(cents / 100).toFixed(2)}`;
      for (const ch of lateChanges) {
        const lateSummary = ch.late.map((t: any) => ({
          id: t.id,
          merchant: t.merchant ?? '',
          amount_cents: t.amount_cents ?? 0,
          date: t.date,
          kind: t.kind,
        }));
        const ins = await supabaseAdmin.from('late_charge_notices').insert({
          household_id: householdId, week_start: ch.ws,
          old_outgoing_debt_cents: ch.oldDebt, new_outgoing_debt_cents: ch.newDebt,
          old_surplus_cents: ch.oldSurplus, new_surplus_cents: ch.newSurplus,
          debt_payment_before_cents: lateNoticeBefore.payBefore, debt_payment_after_cents: payAfter,
          late_charges: lateSummary,
        });
        if (ins.error && !isUniqueViolation(ins.error)) {
          check(ins, 'late_charge_notices insert');
        }
        if (!ins.error) {
          const names = ch.late.map((t: any) => `${fmtMoney(Math.abs(t.amount_cents ?? 0))} ${((t.merchant ?? '').trim() || 'charge')} (${t.date})`).join(', ');
          const debtPart = ch.newDebt !== ch.oldDebt
            ? `overspend ${fmtMoney(ch.oldDebt)} → ${fmtMoney(ch.newDebt)}`
            : null;
          const surplusPart = ch.newSurplus !== ch.oldSurplus
            ? `surplus ${fmtMoney(ch.oldSurplus)} → ${fmtMoney(ch.newSurplus)}`
            : null;
          const changed = [debtPart, surplusPart].filter(Boolean).join(', ');
          check(await supabaseAdmin.from('audit_log').insert({
            household_id: householdId, actor: user.id, actor_name: 'admin',
            action: 'Late charge changed a closed week',
            detail: `Late arrival${ch.late.length > 1 ? 's' : ''} (${names}) changed week ${ch.ws}: ${changed}.`,
          }), 'audit_log late charge notice insert');
        }
      }
    }

    // ---- Restoration phase (post-walk; see header on failure) ----
    let restorations = 0, heldCreated = 0;
    const restorationsSkipped: any[] = [];
    let restorationError: string | null = null;
    if (restorationTablesMissing) {
      restorationsSkipped.push({ reason: 'restoration tables not yet migrated (apply restoration-snapshots.sql)' });
    } else {
      try {
        const existingEntryByRefund = new Map(
          restorationEntries.map((r: any) => [r.refund_transaction_id, r]),
        );
        const txnById = new Map(txns.map((t: any) => [t.id, t]));
        // Group verified linked refunds by purchase, in date order.
        // POSTED-only on purpose (F-1 boundary, see the two
        // predicates above): a pending refund on a locked purchase
        // restores only once it posts.
        const refundsByPurchase = new Map<string, any[]>();
        for (const t of txns) {
          if (postedRefund(t) && t.original_purchase_id) {
            const arr = refundsByPurchase.get(t.original_purchase_id) ?? [];
            arr.push(t);
            refundsByPurchase.set(t.original_purchase_id, arr);
          }
        }
        for (const [purchaseId, refundList] of refundsByPurchase) {
          const purchase: any = txnById.get(purchaseId);
          if (!purchase) {
            restorationsSkipped.push({ purchase_transaction_id: purchaseId, reason: 'purchase row not found' });
            continue;
          }
          // Split purchase (Dec 1, 2026): its refunds are
          // review-governed, never restored by simulation — a
          // pending review nets nothing yet (held), a decided one
          // nets like an unlinked refund in the refund's dated week
          // via the open-week walk, never by rewriting locked
          // history here.
          // Dec 3, 2026 (E-F5): the exception is a refund DECIDED
          // to spending whose REFUND week is locked — the open-week
          // walk nets 0 in locked weeks, so it nets nowhere at all.
          // It restores here like any other locked-week refund, but
          // against the purchase's SPENDING part only (the Tzedaka
          // part never counted in charges): purchaseAmount below is
          // the Spending part, fundAllocation 0. A pending refund
          // still nets nothing, a decided-to-tzedaka refund reduces
          // the gift total app-side, and a decided-spending refund
          // dated in an OPEN week already netted via the open-week
          // walk (skipped in the per-refund loop below), never here.
          const splitLockedSpending = hasSplit(purchase)
            && refundList.some((r: any) => decidedSplitRefund.get(r.id) === 'spending'
              && isWeekLocked(weekStartOf(r.date), currentWeekStart));
          if (hasSplit(purchase) && !splitLockedSpending) {
            restorationsSkipped.push({ purchase_transaction_id: purchaseId, reason: 'purchase has a split — linked refunds are held for split-refund review' });
            continue;
          }
          // P2-N10 (Nov 8, 2026): auto-link accepts provisional
          // purchases, so a linked refund can point at a purchase
          // that is now excluded, reversed, or not a charge at all
          // (e.g. reclassified to payment). Restoration re-checks
          // the purchase's CURRENT state/kind before restoring
          // against it; the linker itself is left alone.
          if (purchase.excluded === true || purchase.state === 'excluded' || purchase.state === 'reversed'
            || (purchase.kind !== 'charge' && purchase.kind !== 'fund_charge')) {
            restorationsSkipped.push({ purchase_transaction_id: purchaseId, reason: 'purchase not restorable (excluded, reversed, or not a charge)' });
            continue;
          }
          // Event funds (owner, Nov 28, 2026 — core): a refund on a
          // purchase tagged to an event fund never counted toward
          // weekly spending, so there is no spending surplus to
          // restore — it goes back to the fund, not the week.
          if (purchase.event_fund_id) {
            restorationsSkipped.push({ purchase_transaction_id: purchaseId, reason: 'purchase is on an event fund' });
            continue;
          }
          const purchaseWeek = weekStartOf(purchase.date);
          // E-F5 (Dec 3, 2026): a split purchase restoring here
          // restores against its Spending part only (chargeContribution
          // is the split's Spending part; the Tzedaka part never
          // counted in charges), fundAllocation 0. An all-Tzedaka
          // split has a Spending part of 0 and is skipped as invalid
          // below — correct, there is nothing to restore.
          const purchaseAmount = splitLockedSpending ? chargeContribution(purchase) : purchase.amount_cents ?? 0;
          const fundAllocation = splitLockedSpending ? 0 : purchase.fund_allocation_cents ?? 0;
          if (purchaseAmount <= 0 || fundAllocation < 0 || fundAllocation > purchaseAmount) {
            restorationsSkipped.push({ purchase_transaction_id: purchaseId, reason: 'invalid purchase amount/fund allocation' });
            continue;
          }
          const purchaseLocked = isWeekLocked(purchaseWeek, currentWeekStart);
          // Horizon: purchase week through the LAST COMPLETED week
          // only (never the in-progress current week — see
          // restoration.mjs horizon rule).
          if (purchaseWeek > lastCompleted) {
            restorationsSkipped.push({ purchase_transaction_id: purchaseId, reason: 'purchase week not yet completed' });
            continue;
          }
          // Simulation weeks: snapshot policy for closed weeks,
          // current policy otherwise; charges per weekCharges rule
          // EXCEPT the purchase week's own linked refunds are not
          // netted (the reduction models them) and other purchases'
          // linked refunds follow the same open/locked rule.
          const simWeeks: any[] = [];
          for (let ws = purchaseWeek; ws <= lastCompleted; ws = addDays(ws, 7)) {
            const { B, T } = weekPolicy(ws);
            // Reconstruct charges excluding ALL refunds for THIS
            // purchase (they are modeled by the reduction), but
            // including other weeks' booked inputs as weekCharges
            // does — then subtract this purchase's linked refunds
            // that weekCharges would have added for open weeks.
            let charges = weekCharges(ws);
            // weekCharges already includes linked refunds for open
            // weeks via linkedPostedToWeek, which includes this
            // purchase's refunds when the purchase week is open.
            // Remove them: baseline must carry the FULL purchase
            // charge, with refunds modeled only by the reduction.
            if (!isWeekLocked(ws, currentWeekStart) && ws === purchaseWeek) {
              // F-1: weekCharges netted only the SPENDING portion of
              // this purchase's refunds (linkedPostedToWeek), so
              // exactly that portion is added back here — adding
              // back the full refund sum would put the fund portion
              // into the baseline charges too and overstate the
              // restoration. (Other purchases' refunds linked to
              // this week stay, as booked.)
              charges += linkedSpendingPortionByPurchase(purchaseWeek).get(purchaseId) ?? 0;
            }
            simWeeks.push({
              week_start: ws, B, T, R: returnsSum(ws), S: capacitySliceForWeek(ws), charges_cents: Math.max(0, charges),
              // Debt payment for this simulated week (Carried Debt
              // fund, build 29): a closed week's STORED payment wins
              // (same snapshot rule as weekPolicy's B/T); otherwise
              // the rule in effect now, from the base only. No rule
              // (the SQL not applied yet) means the field is absent
              // and the simulation is exactly the old one.
              ...(debtRuleMissing ? {} : {
                debtPaymentCents: closeByWeek.get(ws)?.debt_payment_cents ?? debtRulePayment(debtRule, B),
              }),
            });
          }
          // Initial debt into the purchase week: latest close
          // before it (steady state: the immediately preceding
          // week). See S2_NOTES.md for the backfill approximation.
          // Merged-audit B8: subtract debt cuts already posted by
          // earlier runs, so a debt already relieved by a prior
          // restoration is not relieved a second time. Floored at 0.
          // Merged-audit B7: this simulation uses the same shared
          // computeWeek + restoration math as compute-week (snapshot
          // policy via weekPolicy, charges via weekCharges, debt via
          // computeWeek) — the walk calls that shared logic per week
          // rather than keeping a second copy of the week math.
          const priorClose = [...closeByWeek.values()]
            .filter((c: any) => c.week_start < purchaseWeek)
            .sort((a: any, b: any) => (a.week_start < b.week_start ? 1 : -1))[0];
          // N2 Option A — adopt compute-week's definition of
          // incoming debt (Nov 5, 2026): subtract only cuts posted
          // AFTER the prior close's week and UP TO the purchase
          // week (shared helper in engine.mjs, same window
          // compute-week uses). The old window (every cut before
          // today) subtracted cuts already inside the stored close
          // a second time, and cuts from weeks after the purchase
          // week — time-travelling debt relief backwards — so a
          // later refund posted phantom surplus instead of a debt
          // cut (e.g. $75 surplus + $25 debt cut instead of $0
          // surplus + $100 debt cut).
          const priorCuts = priorClose
            ? restorationDebtCutsAfterClose(restorationEntries, priorClose.week_start, purchaseWeek)
            : 0;
          // Carried Debt fund (build 29): debt payments posted after
          // the prior close reduce the incoming debt in the same
          // window as the cuts ('surplus' rows are already inside
          // the close that recorded them — see
          // engine.mjs debtPaymentsAfterClose).
          const priorPayments = priorClose
            ? debtPaymentsAfterClose(debtPaymentRows, priorClose.week_start, purchaseWeek)
            : 0;
          // Manual debt adjustments (Add / Set Carried Debt, build
          // 41): adjustments posted after the prior close increase
          // (or, for a Set below the balance, decrease) the
          // incoming debt in the same window as the cuts and
          // payments.
          const priorAdjustments = priorClose
            ? debtAdjustmentsAfterClose(debtAdjustmentRows, priorClose.week_start, purchaseWeek)
            : 0;
          const initialDebt = priorClose
            ? Math.max(0, (priorClose.outgoing_debt_cents ?? 0) - priorCuts - priorPayments + priorAdjustments)
            : 0;

          const sortedRefunds = [...refundList].sort((a: any, b: any) =>
            (a.date < b.date ? -1 : a.date > b.date ? 1 : (a.id < b.id ? -1 : 1)));
          let cumulative = 0;
          const totalFor = (n: number) => computeRestorationTotal({
            weeks: simWeeks, purchaseWeekStart: purchaseWeek,
            purchaseAmountCents: purchaseAmount, fundAllocationCents: fundAllocation,
            totalRefundedCents: n, initialDebtCents: initialDebt,
            debtRule: debtRuleMissing ? null : debtRule,
          });
          for (const refund of sortedRefunds) {
            // Defensive (Dec 1, 2026): a refund with a split-refund
            // review item never restores here even if its purchase
            // somehow carries no split any more — its decision (or
            // pending held state) governs it, not the simulation.
            // E-F5 (Dec 3, 2026): except a refund DECIDED to
            // spending — and only when its week is locked (an
            // open-week one already netted via the open-week walk).
            if (splitReviewRefundIds.has(refund.id) && decidedSplitRefund.get(refund.id) !== 'spending') continue;
            if (splitReviewRefundIds.has(refund.id) && !isWeekLocked(weekStartOf(refund.date), currentWeekStart)) continue;
            const refundAmount = Math.abs(refund.amount_cents ?? 0);
            const priorTotal = totalFor(cumulative);
            cumulative += refundAmount;
            const newTotal = totalFor(cumulative);
            if (existingEntryByRefund.has(refund.id)) {
              continue; // idempotent: this refund event already posted
            }
            const inc = computeIncrementalRestoration({
              priorTotal, newTotal, newRefundCents: refundAmount,
            });
            const postedSurplus = purchaseLocked ? inc.restoredSurplusCents : 0;
            const postedDebt = purchaseLocked ? inc.debtReductionCents : 0;
            const postedFund = inc.fundCreditCents;
            // Shortfall-first for all restoration credits (surplus
            // first, then fund credit), remainder to the fund ledger.
            const credits = postedSurplus + postedFund;
            const offset = Math.min(shortfall, credits);
            const surplusOffset = Math.min(offset, postedSurplus);
            const fundOffset = offset - surplusOffset;
            const toFundSurplus = postedSurplus - surplusOffset;
            const toFundFund = postedFund - fundOffset;
            shortfall -= offset;
            // Merged-audit B10: the held row is queued BEFORE the
            // restoration entry, and a unique violation on either
            // insert means a concurrent run already posted it — that
            // is swallowed as idempotent, not a failure. Any other
            // held-insert failure throws BEFORE the entry exists, so
            // the next run retries this refund instead of silently
            // losing its held amount behind a completed entry.
            const isUniqueViolation = (e: any) => e?.code === '23505';
            if (inc.heldCents > 0) {
              const heldRes = await supabaseAdmin.from('held_refunds').insert({
                household_id: householdId, refund_transaction_id: refund.id,
                purchase_transaction_id: purchaseId, held_cents: inc.heldCents, status: 'held',
                refund_id: refund.id, original_purchase_id: purchaseId,
              });
              if (heldRes.error && !isUniqueViolation(heldRes.error)) {
                check(heldRes, 'held_refunds insert');
              } else if (!heldRes.error) {
                heldCreated += 1;
              }
            }
            const entryRes = await supabaseAdmin.from('restoration_entries').insert({
              household_id: householdId, week_start: currentWeekStart,
              purchase_transaction_id: purchaseId, refund_transaction_id: refund.id,
              refund_id: refund.id, original_purchase_id: purchaseId,
              restored_surplus_cents: postedSurplus,
              debt_reduction_cents: postedDebt,
              fund_credit_cents: postedFund,
            });
            if (entryRes.error && !isUniqueViolation(entryRes.error)) {
              check(entryRes, 'restoration_entries insert');
            }
            if (entryRes.error) {
              // Concurrent run already posted this refund: undo this
              // run's in-memory shortfall offset and skip the fund
              // credits, so money is never credited twice.
              shortfall += offset;
              existingEntryByRefund.set(refund.id, true);
              continue;
            }
            if (toFundSurplus > 0) {
              check(await supabaseAdmin.from('fund_ledger').insert({
                household_id: householdId, kind: 'restoration', amount_cents: toFundSurplus,
                week_start: currentWeekStart,
                note: `Refund restoration surplus for purchase week ${purchaseWeek}`,
                created_by: user.id,
              }), 'fund_ledger restoration insert');
              fundAvailable += toFundSurplus;
            }
            if (toFundFund > 0) {
              check(await supabaseAdmin.from('fund_ledger').insert({
                household_id: householdId, kind: 'restoration', amount_cents: toFundFund,
                week_start: currentWeekStart,
                note: `Refund restoration fund credit for purchase week ${purchaseWeek}`,
                created_by: user.id,
              }), 'fund_ledger restoration fund insert');
              fundAvailable += toFundFund;
            }
            // (Held row already queued above, before the entry.)
            check(await supabaseAdmin.from('audit_log').insert({
              household_id: householdId, actor: user.id, actor_name: 'admin',
              action: 'Refund restoration',
              detail: `Refund ${refund.id} for purchase week ${purchaseWeek}: surplus ${postedSurplus}, debt reduction ${postedDebt}, fund ${postedFund}, held ${inc.heldCents}.`,
            }), 'audit_log restoration insert');
            restorations += 1;
            existingEntryByRefund.set(refund.id, true);
          }
        }
        // Unlinked verified refunds are noted for the S3 linking gap
        // (they net by date in open weeks; a locked-week unlinked
        // refund has no purchase to restore against).
        const unlinkedCount = txns.filter((t: any) => postedRefund(t) && !t.original_purchase_id).length;
        if (unlinkedCount > 0) {
          restorationsSkipped.push({ reason: `${unlinkedCount} unlinked posted refund(s) noted (S3 linking gap; they net by date in open weeks only)` });
        }
        await persistShortfall();
      } catch (e) {
        restorationError = String((e as any)?.message ?? e);
      }
    }

    // delta3: log an activity row ONLY when this run actually changed
    // something (a week closed, a release posted, a restoration posted,
    // or a held refund created). A no-op run — the common case on every
    // admin app load — returns its summary silently instead of writing
    // another "Weeks processed" row. heldLegacy is deliberately NOT in
    // this condition: legacy held releases are counted, never changed.
    if (weeksClosed > 0 || releasesDone > 0 || restorations > 0 || heldCreated > 0) {
      check(await supabaseAdmin.from('audit_log').insert({
        household_id: householdId, actor: user.id, actor_name: 'admin',
        action: 'Weeks processed',
        detail: `${weeksClosed} week(s) closed, ${releasesDone} release(s), ${restorations} restoration(s), ${heldCreated} held refund(s).`,
      }), 'audit_log insert');
    }

    const payload = {
      weeks_closed: weeksClosed, releases: releasesDone, held_legacy: heldLegacy,
      restorations, held_refunds_created: heldCreated,
      fund_available_cents: fundAvailable, shortfall_cents: shortfall,
      pending_late_adjustment_cents: pendingLateAfterRun,
      unlinked_excess_by_week: unlinkedExcessByWeek,
      restorations_skipped: restorationsSkipped,
    };
    if (restorationError) {
      console.error('week-close restoration failed:', restorationError);
      // Loud partial failure: closes/releases above ARE persisted;
      // restoration stopped at the error and is re-runnable (entries
      // are unique per refund). Never report this as success.
      console.error('week-close restoration failed partway:', restorationError);
      return json({ ...payload, error: 'restoration failed partway' }, 500);
    }
    // Notifications (push-notify, Nov 16, 2026): best-effort, never
    // fail the close. Week-closed + new-week fire from the same run
    // that closed the week(s). NOT on the 500 restoration-error path
    // above. When the APNs key is not configured, push-notify is a
    // safe no-op and these calls return immediately.
    if (weeksClosed > 0) {
      try {
        await fetch(`${Deno.env.get('SUPABASE_URL')!}/functions/v1/push-notify`, {
          method: 'POST',
          headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${serviceKey}` },
          body: JSON.stringify({ type: 'week_closed', household_id: householdId, week_starts: closedWeekStarts }),
        });
        await fetch(`${Deno.env.get('SUPABASE_URL')!}/functions/v1/push-notify`, {
          method: 'POST',
          headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${serviceKey}` },
          body: JSON.stringify({ type: 'new_week', household_id: householdId }),
        });
        // Review queue: a close can hold a refund for review.
        await fetch(`${Deno.env.get('SUPABASE_URL')!}/functions/v1/push-notify`, {
          method: 'POST',
          headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${serviceKey}` },
          body: JSON.stringify({ type: 'needs_review', household_id: householdId }),
        });
      } catch {
        console.error('week-close: push-notify call failed');
      }
    }
    return json(payload);
  } catch (e) {
    // Log failures: previously the function returned 500s with no
    // console output, leaving the dashboard logs empty (Nov 2, 2026:
    // 7 unexplained 500s). The message below is what the next
    // failure investigation reads first.
    console.error('week-close failed:', (e as any)?.message ?? e);
    return json({ error: 'could not close week' }, 500);
  }
});

function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, 'Content-Type': 'application/json' },
  });
}
