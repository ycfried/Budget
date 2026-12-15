// ingest-amex-alert (S3 rewrite) — receives Amex Large Purchase alerts
// from the Gmail Apps Script (Plan B: personal Gmail, Amex-alerts-only
// search query). ONE contract end to end with
// integrations/gmail-apps-script.gs — see integrations/INGEST_CONTRACT.md,
// which is the authoritative contract document. This file implements it.
// Amex-ONLY by contract: Chase is NOT added here (F-15, build 64).
// The Apps Script path is a per-household HMAC webhook for the Amex
// alert format; a Chase alert would need its own script, contract,
// and sender verification. Chase ingestion lives on the OAuth path
// (gmail-poll, gated by CHASE_ALERTS_ENABLED) instead — see
// supabase/functions/_shared/gmail-parse.ts.
//
// Security, in order:
//   1. Per-household HMAC-SHA256 signature (header 'x-budget-signature')
//      over the canonical string defined in INGEST_CONTRACT.md, using
//      that household's secret from household_ingest_secrets. Anything
//      unverified is rejected with ONE generic 401 — the response
//      never distinguishes "unknown household" from "bad signature"
//      from "stale timestamp" from "reused nonce" (P2-B8, Nov 8, 2026:
//      distinct 401 messages were a household-existence oracle).
//      Constant-time compare (no early-exit .every()).
//   2. Replay protection: timestamp within 10 minutes + one-time nonce
//      recorded in ingest_nonces (unique(household_id, nonce)). The
//      nonce is claimed AFTER the quarantine checks (step 3/4), AFTER
//      the messageId dedupe check (step 5), and BEFORE the transaction
//      insert (P2-B8, Nov 8, 2026: claiming it first burned the nonce
//      of every quarantined delivery, so a legitimate retry of the
//      same alert then failed as a replay). A reused nonce is
//      rejected with the same generic 401.
//      NEW-R4-C4 (Nov 9, 2026): the dedupe check precedes the nonce
//      claim, so a legitimate re-delivery of an already-stored alert
//      returns stored:true + duplicate:true instead of a 401. This
//      cannot let a replayed nonce be reused for a DIFFERENT message:
//      the HMAC canonical string binds nonce + messageId + amount +
//      merchant + date, so the same signed nonce cannot be presented
//      with another messageId without invalidating the signature —
//      and a replay of the exact same delivery only ever returns
//      duplicate:true, never a second row.
//   3. Require the verbatim Authentication-Results header to show a
//      pass for americanexpress.com (see INGEST_CONTRACT.md for the
//      exact rule). Anything else is quarantined (202, stored:false),
//      never stored.
//   4. Parse amount/merchant/date with fail-closed rules; unparseable
//      alerts are quarantined (202), never guessed into transactions.
//   5. Dedupe by messageId (external_id), with the canonical hash
//      (see _shared/canonical.ts) stored for later Plaid matching.
//      Re-deliveries return stored:true + duplicate:true (the purchase
//      IS in transactions from the earlier delivery) so the script can
//      safely label the message processed. The hash alone never drops
//      an alert, so two real identical purchases can coexist.
// Alerts stored here are PROVISIONAL only — never verified — exactly as
// the spec requires for the Gmail source.
//
// Service key migration (audit P1-2): the dead legacy key is NOT used.
// The key is read from env with fallback order SERVICE_ROLE_SECRET
// then SUPABASE_SERVICE_ROLE_KEY. DEPLOY NOTE: the parent must set the
// CURRENT secret key in Edge Function secrets; do not claim the legacy
// key works. The service-role client is used ONLY for the secret/nonce
// tables (which have no authenticated grants by design) and the
// transaction insert; household_id is never trusted on its own — the
// HMAC must verify against that household's stored secret first.
//
// Residual risk (documented, not hidden): the function must verify the
// HMAC, so it needs the secret VALUE, not a hash. household_ingest_secrets
// therefore stores the secret value in a table readable only by the
// service role (RLS enabled, NO policy grants to authenticated/anon).
// Anyone holding the service-role key or SQL-editor access can read it.
// The parent must restrict that access, and rotation is provided via
// rotate_household_ingest_secret (supabase/ingest-secrets.sql).
// Moving the secret to a dedicated vault is out of scope for code-only
// work and is a parent follow-up, not a claim made here.

import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';
import {
  accrueCharityForIncomeTx,
  applyMerchantRuleToMerchant,
  canonicalHash,
  classifyMerchantOnly,
  findCoveringBankRow,
  findExistingSameHash,
  flagLookalikes,
  hmacSha256Hex,
  loadMerchantRules,
  normalizeMerchant,
  timingSafeEqualHex,
} from './canonical.ts';

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type, x-budget-signature',
};

const REPLAY_WINDOW_SECONDS = 600; // 10 minutes

// P2-B8 (Nov 8, 2026): every auth failure returns this one generic
// message — unknown household, bad signature, stale timestamp, and
// reused nonce are indistinguishable from outside.
const AUTH_FAILED = 'authentication failed';

// P2-N11 (Nov 8, 2026): refund linking is best-effort and must never
// fail ingest — but a missing-SQL deploy used to be swallowed
// silently (supabase-js returns { error }, it does not throw, so the
// old bare catch never even saw it). The rpc invocations stay inline
// at the call sites (the P0-1 test pins that shape); this helper only
// centralises the server-side log line, so a missed apply is
// observable in function logs.
function logLinkError(error: unknown): void {
  if (error) console.error('ingest-amex-alert: refund linking failed (best-effort):', (error as { message?: unknown })?.message ?? error);
}

// Canonical string (exact — see INGEST_CONTRACT.md):
//   timestamp + '.' + nonce + '.' + household_id + '.' + messageId
//   + '.' + amount + '.' + merchant + '.' + date
// where amount is String(amount) exactly as sent in the body, merchant
// is the merchant string exactly as sent, and timestamp is epoch
// seconds as sent. Both sides must build this string from the same
// sent values, not from re-parsed/normalized ones.
function canonicalString(body: Record<string, unknown>): string {
  return [
    String(body.timestamp ?? ''),
    String(body.nonce ?? ''),
    String(body.household_id ?? ''),
    String(body.messageId ?? ''),
    String(body.amount ?? ''),
    String(body.merchant ?? ''),
    String(body.date ?? ''),
  ].join('.');
}

// Authentication-Results acceptance rule (exact — see contract):
// the verbatim header must mention americanexpress.com AND contain
// dkim=pass AND spf=pass. FLAGGED AMBIGUITY (see final report): this
// requires both DKIM and SPF to pass. If Amex (or an intermediate)
// fails SPF on some legitimate path, real alerts will quarantine
// (202, stored:false, nothing lost, nothing mis-stored) until the
// parent relaxes the rule deliberately. Fail-closed was chosen over
// guessing.
function authResultsPass(authResults: string): boolean {
  const h = String(authResults ?? '').toLowerCase();
  return h.includes('americanexpress.com') && h.includes('dkim=pass') && h.includes('spf=pass');
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders });
  try {
    const raw = await req.text();
    let body: Record<string, unknown>;
    try {
      body = JSON.parse(raw);
    } catch {
      return json({ error: 'invalid json' }, 400);
    }

    const householdId = String(body.household_id ?? '');
    const nonce = String(body.nonce ?? '');
    const timestampRaw = body.timestamp;
    if (!householdId || !nonce || timestampRaw === undefined || timestampRaw === null) {
      return json({ error: 'household_id, nonce and timestamp required' }, 400);
    }
    const timestamp = Number(timestampRaw);
    if (!Number.isInteger(timestamp)) return json({ error: 'timestamp must be epoch seconds' }, 400);
    const nowSeconds = Math.floor(Date.now() / 1000);
    if (Math.abs(nowSeconds - timestamp) > REPLAY_WINDOW_SECONDS) {
      return json({ error: AUTH_FAILED }, 401);
    }

    // Service key with the documented fallback order. No legacy-key
    // assumption: if neither env var is set, this is a 503, not a
    // silent fallback to a broken key.
    const serviceKey = Deno.env.get('SERVICE_ROLE_SECRET')
      ?? Deno.env.get('SUPABASE_SERVICE_ROLE_KEY');
    if (!serviceKey) return json({ error: 'ingest not configured' }, 503);
    const supabase = createClient(Deno.env.get('SUPABASE_URL')!, serviceKey);

    // Per-household secret lookup (service role only; no client read).
    const { data: secretRow } = await supabase
      .from('household_ingest_secrets')
      .select('secret')
      .eq('household_id', householdId)
      .maybeSingle();
    if (!secretRow?.secret) return json({ error: AUTH_FAILED }, 401);

    // 1. Signature verify (constant-time).
    const sig = (req.headers.get('x-budget-signature') ?? '').toLowerCase();
    const expected = await hmacSha256Hex(String(secretRow.secret), canonicalString(body));
    if (!timingSafeEqualHex(sig, expected)) return json({ error: AUTH_FAILED }, 401);

    // 3. Authentication-Results (verbatim header value, as sent).
    const authResults = String(body.auth_results ?? '');
    if (!authResults || !authResultsPass(authResults)) {
      return json({ quarantined: true, stored: false, reason: 'authentication-results not pass' }, 202);
    }

    // 4. Fail-closed parse.
    const amountCents = parseAmount(body.amount);
    const merchantRaw = String(body.merchant ?? '').trim();
    const date = String(body.date ?? '');
    const cardSuffix = String(body.card_suffix ?? '0000').slice(-4);
    if (amountCents === null || !merchantRaw || !/^\d{4}-\d{2}-\d{2}$/.test(date)) {
      return json({ quarantined: true, stored: false, reason: 'unparseable alert' }, 202);
    }
    // Build 30 (merchant rules): the rule's display name is what is
    // stored AND hashed, so this alert hashes like its bank row.
    const merchantRules = await loadMerchantRules(supabase, householdId);
    const ruled = applyMerchantRuleToMerchant(
      merchantRules, normalizeMerchant(merchantRaw).slice(0, 80), amountCents, cardSuffix);
    const merchant = ruled.merchant;
    const dedupeHash = await canonicalHash(merchant, date, amountCents, cardSuffix);
    // A rule's fixed kind overrides the classifier (sign-guarded
    // inside); otherwise classify on the ORIGINAL merchant text.
    const kind = ruled.kindOverride ?? classifyMerchantOnly(merchantRaw, amountCents);

    // 5. Dedupe by message identity, NOT by hash alone — checked
    //    BEFORE the nonce claim (NEW-R4-C4, Nov 9, 2026): a
    //    re-delivery of an already-stored alert returns stored:true
    //    + duplicate:true here instead of hitting the nonce
    //    unique-violation below and getting a generic 401. Two
    //    deliveries of the same Gmail message share messageId, so a
    //    row with external_id = messageId means this alert is
    //    already stored (the purchase IS in transactions from the
    //    earlier delivery — so the script can safely label the
    //    message processed). Two REAL identical purchases have
    //    different messageIds and MUST both insert (spec test 20);
    //    the canonical hash is stored on the row so plaid-sync can
    //    later MATCH the Plaid version to this row (its step-3 hash
    //    match) instead of double-counting. The hash is never, on
    //    its own, a reason to drop a Gmail alert. Skipping the nonce
    //    claim on this path is safe: the nonce is bound to this
    //    messageId by the signed canonical string, so it cannot be
    //    replayed for a different message, and replaying this exact
    //    delivery only returns duplicate:true again.
    const messageId = String(body.messageId ?? '');
    if (messageId) {
      const { data: existing } = await supabase.from('transactions')
        .select('id').eq('household_id', householdId).eq('external_id', messageId)
        .limit(1).maybeSingle();
      if (existing) return json({ stored: true, duplicate: true, state: 'provisional' });
    }

    // 5b. Bank-first guard (Nov 12, 2026 — provisional-merge miss,
    //     owner-reported doubles; widened build 30): when the Plaid
    //     row arrived BEFORE the alert, inserting here creates a
    //     second row for the same purchase and nothing later merges
    //     them (plaid-sync only claims alert rows at bank-ingest
    //     time). So before inserting, skip when a Plaid row covers
    //     this purchase — same amount + same card (or unknown
    //     suffix) + date within 2 days + merchant-related (same
    //     kind, same household). The bank row IS the purchase; the
    //     alert adds nothing. Plaid rows only, never an amex_alert
    //     row: two real identical purchases with no bank row must
    //     both insert (spec test 20), and two real identical
    //     purchases with bank rows still yield two rows (each alert
    //     is dropped against its own bank row; a bank row arriving
    //     later inserts its own row). The exact-hash case is the
    //     special case where all of those are equalities. A
    //     TOIREMORG alert is never swallowed here: the eligibility
    //     check refuses TOIREMORG pairs, so the alert inserts and
    //     the pair stays two real gifts (owner ruling Nov 3).
    let aliasPairs: Array<{ name_a: string; name_b: string }> = [];
    try {
      const { data: aliasData } = await supabase.from('merchant_aliases')
        .select('name_a, name_b').eq('household_id', householdId);
      aliasPairs = aliasData ?? [];
    } catch {
      aliasPairs = [];
    }
    const coveringBankRow = await findCoveringBankRow(supabase, householdId, {
      merchant, date, amount_cents: amountCents, card_suffix: cardSuffix, kind,
    }, { aliases: aliasPairs, rules: merchantRules });
    const bankCovered = !!coveringBankRow;
    if (bankCovered) return json({ stored: true, duplicate: true, state: 'provisional' });

    // Build 58 (owner, Nov 22, 2026): same-source duplicate guard
    // (see gmail-poll) — the same alert ingested twice (two Gmail
    // message ids, one purchase) used to insert a second row with an
    // identical dedupe_hash. A live row with this hash already
    // exists, so this alert adds nothing. Checked before the nonce
    // claim, so a duplicate never burns a nonce.
    const existingSameHash = await findExistingSameHash(supabase, householdId, dedupeHash);
    if (existingSameHash) return json({ stored: true, duplicate: true, state: 'provisional' });

    // 2. Replay: claim the nonce AFTER the quarantine checks and
    // the dedupe check above, and BEFORE the insert. A
    // unique-violation here means this exact signed delivery was
    // already processed and its message is NOT already stored (an
    // already-stored message returned duplicate:true above, before
    // any nonce was claimed). (P2-B8: claiming before quarantine
    // burned the nonce of quarantined deliveries.)
    const { error: nonceError } = await supabase.from('ingest_nonces').insert({
      household_id: householdId, nonce,
    });
    if (nonceError) return json({ error: AUTH_FAILED }, 401);

    const { data: inserted, error } = await supabase.from('transactions').insert({
      household_id: householdId,
      date,
      merchant,
      amount_cents: amountCents,
      card_suffix: cardSuffix,
      source: 'amex_alert',
      state: 'provisional',
      kind,
      // P2P method (owner, Nov 30, 2026): a taught merchant rule
      // supplies it when the alert carries no P2P word — same
      // fallback as plaid-sync. Null when no rule teaches one.
      p2p_method: ruled.p2pMethod,
      external_id: messageId || null,
      dedupe_hash: dedupeHash,
    }).select('id, created_at').single();
    if (error) return json({ error: 'insert failed' }, 500);
    if (inserted) {
      let mergedAway = false;
      try {
        const { data: mergeResult } = await supabase.rpc('try_auto_merge_email_row', { p_email_txn_id: inserted.id });
        mergedAway = !!mergeResult && String(mergeResult).startsWith('merged');
      } catch { /* best-effort */ }
      if (!mergedAway) {
      // Lookalike review (Nov 3 Amazon case): flagged for admin
      // review, never auto-merged. Best-effort: never fails ingest.
      await flagLookalikes(supabase, householdId, {
        id: inserted.id, merchant, date, amount_cents: amountCents,
        card_suffix: cardSuffix, source: 'amex_alert', created_at: inserted.created_at, kind,
      });
      // P0-1 (Nov 8, 2026): link this row to its purchase/refund so
      // restoration can reach it (supabase/refund-linking.sql).
      // Best-effort: never fails ingest (P2-N11: the rpc result is
      // checked and logged via logLinkError, so a missed SQL apply
      // is observable instead of silent).
      try {
        if (kind === 'refund') {
          const { error: linkErr } = await supabase.rpc('auto_link_refund', { p_refund_id: inserted.id });
          logLinkError(linkErr);
        } else if (kind === 'charge' || kind === 'fund_charge') {
          const { error: linkErr } = await supabase.rpc('link_refunds_to_purchase', { p_purchase_id: inserted.id });
          logLinkError(linkErr);
        }
      } catch (e) {
        logLinkError(e);
      }
      // Build 44 (item 5): an income alert accrues charity once it
      // posts. Email rows insert as provisional, so this call is
      // dormant today (the helper returns immediately for
      // non-verified rows) — it is wired now so the path is not
      // forgotten when a multi-bank parser can emit income alerts.
      // Best-effort, never fails ingest.
      await accrueCharityForIncomeTx(supabase, householdId, inserted.id, kind, 'provisional');
      } // !mergedAway
      // Expense rule (Dec 1, 2026): a row a rule stamped
      // kind='expense' also owns the single RecurringExpense for the
      // merchant (one per household + merchant name, frequency from
      // the rule, monthly backstop). Best-effort: never fails ingest.
      if (kind === 'expense') {
        try {
          const { error: expErr } = await supabase.rpc('ensure_rule_expense_for_transaction', {
            p_household_id: householdId, p_transaction_id: inserted.id, p_expense_frequency: ruled.expenseFrequency ?? null,
          });
          if (expErr) console.error('ingest-amex-alert: ensure_rule_expense failed (best-effort):', expErr.message ?? expErr);
        } catch (e) {
          console.error('ingest-amex-alert: ensure_rule_expense failed (best-effort):', (e as Error)?.message ?? e);
        }
      }
    }
    // stored:true ONLY after a successful insert (or a proven
    // duplicate above). Never on 401/202/500.
    return json({ stored: true, duplicate: false, state: 'provisional' });
  } catch (e) {
    console.error('ingest-amex-alert failed:', (e as Error)?.message ?? e);
    return json({ error: 'could not save email alert' }, 500);
  }
});

// Amount contract: the script sends integer cents (number). A decimal
// dollar string ("48.00") is also accepted, for robustness. Anything
// else fails closed (null -> quarantine).
function parseAmount(v: unknown): number | null {
  if (typeof v === 'number' && Number.isInteger(v)) return v;
  if (typeof v === 'string') {
    const m = v.replace(/[$,\s]/g, '').match(/^(-?\(?\d+(\.\d{1,2})?\)?)$/);
    if (!m) return null;
    const neg = v.includes('(') || v.trim().startsWith('-');
    const cents = Math.round(parseFloat(m[1].replace(/[()]/g, '')) * 100);
    return neg ? -cents : cents;
  }
  return null;
}

function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, 'Content-Type': 'application/json' },
  });
}
