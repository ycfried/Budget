// gmail-poll — polls each connected Gmail mailbox for bank purchase
// alerts and stores them as PROVISIONAL transactions through
// the same contract as ingest-amex-alert.
//
// Contract:
//   Request (POST): { household_id }.
//   Auth, either of:
//     (a) a caller JWT: the caller must be a MEMBER of that household
//         (verified via the JWT + household_members lookup) — F-19,
//         build 64: members may trigger a manual email check too,
//         not just admins. Non-members get 403. This is the path the
//         app's "Check email now" button uses.
//     (b) a server bearer: the Authorization token equals the
//         SERVICE_ROLE_SECRET / SUPABASE_SERVICE_ROLE_KEY env value.
//         Anyone holding that key already has full database access, so
//         this grants nothing new; it exists so a future scheduled
//         trigger can call this function without a user session.
//         (Scheduled polling itself is NOT built here — see HANDOFF.)
//   Per active connection, in order:
//     1. Decrypt the refresh token IN MEMORY ONLY (GMAIL_TOKEN_KEY;
//        never logged, never returned) and exchange it for a short
//        access token. If Google rejects the refresh grant
//        (invalid_grant — user revoked access, or a Testing-mode token
//        expired), the connection flips to status='error' with
//        last_error='reauthorization required' and is skipped until
//        the admin reconnects. Transient failures leave the status
//        alone and only record last_error.
//     2. List messages matching buildAlertQuery() (Amex Large
//        Purchase + Amex merchant credit/refund clauses, nine bank
//        sender clauses, Nov 26, 2026),
//        paginated with pageToken (50 per page, up to 20 pages —
//        P2-C1, Nov 8, 2026) so a burst of alerts is processed, not
//        just the first page.
//     3. Skip message ids already in processed_email_ids for this
//        connection. NO Gmail labels are read or written — dedupe is
//        server-side, so only the gmail.readonly scope is ever needed.
//     4. For each new message: fetch it (format=full) and fail closed.
//        The sender routes the message. Amex keeps its exact original
//        rule (americanexpress.com + dkim=pass + spf=pass,
//        parseAmexAlertText). Any other allowlisted bank must pass its
//        own domain + dkim=pass + spf=pass (authResultsPassForBank)
//        and parse with parseBankAlertText; anything else — unknown
//        sender, lookalike domain, failed auth — is recorded
//        'quarantined' and NEVER stored. An alert that does not parse
//        (including declined / fraud / payment-due / deposit mail,
//        classified by headline, not subject) is recorded
//        'unparseable' and never guessed into a transaction. A message
//        already in transactions (same external_id) is recorded
//        'duplicate', never double-stored. A bank alert matching an
//        already-stored email row (pending authorisation, then the
//        posted charge) is likewise 'duplicate'.
//     5. A parsed alert inserts ONE provisional transaction, exactly
//        like ingest-amex-alert: source per bank ('amex_alert',
//        'chase_alert', … — see BANK_ALERT_SOURCE), state
//        'provisional', kind from the parser ('refund' for an Amex
//        merchant credit, Dec 2, 2026) or from classifyMerchantOnly,
//        external_id = the Gmail message id, dedupe_hash = canonical
//        hash (so a later Plaid sync can MATCH this row instead of
//        double counting). A refund row goes through auto_link_refund
//        (same as a Plaid refund). Nothing here touches week math
//        directly; pending alerts restore nothing (spec FINAL: email
//        is provisional, Plaid is authoritative).
//   Response: aggregate counts { connections, checked, stored,
//     duplicates, quarantined, unparseable } plus errors[] with
//     connection ids and generic messages. No tokens, no addresses,
//     no message bodies are ever returned.
// DEPLOY NOTE (dashboard editor layout): this file imports
// './gmail-parse.ts' and './canonical.ts' — the copies sitting
// ALONGSIDE it in this directory (same pattern as compute-week's
// alongside engine.mjs). Paste all three files verbatim; do not
// rewrite the imports to ../_shared/... — that path does not exist
// in the dashboard file tree. Keep the alongside copies in sync with
// supabase/functions/_shared/gmail-parse.ts and canonical.ts.

import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';
import {
  authResultsPass,
  authResultsPassForBank,
  BANK_ALERT_SOURCE,
  bankAlertMatches,
  bankForSource,
  buildAlertQuery,
  extractPlainText,
  filterNewMessageIds,
  gmailDateToNY,
  headerValue,
  identifyBankAlert,
  parseAmexAlertText,
  parseBankAlertText,
} from './gmail-parse.ts';
import { accrueCharityForIncomeTx, addDaysToDate, applyMerchantRuleToMerchant, canonicalHash, classifyMerchantOnly, EMAIL_SOURCES, findCoveringBankRow, findExistingSameHash, flagLookalikes, loadMerchantRules, normalizeMerchant } from './canonical.ts';

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
};

const MAX_MESSAGES_PER_POLL = 50;

// Hex key decoding (see gmail-oauth-callback): GMAIL_TOKEN_KEY is
// 64-char hex, not base64 — atob() on it yields 48 bytes and AES-GCM
// importKey throws "Invalid key length".
function hexToBytes(hex: string): Uint8Array {
  const clean = hex.trim();
  const out = new Uint8Array(clean.length / 2);
  for (let i = 0; i < out.length; i++) out[i] = parseInt(clean.slice(i * 2, i * 2 + 2), 16);
  return out;
}

function timingSafeEqual(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

// P2-C5 (Nov 8, 2026): staleness signal. The client already shows
// "Last checked" from email_connections.last_poll_at; this response
// also reports how long it had been since the previous successful
// poll, so a dead scheduled job is visible instead of silent. The
// cron runs every 5 minutes; a gap over 60 minutes means scheduled
// polling has not run recently. The client warning itself is a
// live.js follow-up — these fields are the API half.
const STALE_POLL_MINUTES = 60;
function minutesSince(iso: string | null, nowMs: number): number | null {
  if (!iso) return null;
  const t = new Date(iso).getTime();
  if (!Number.isFinite(t)) return null;
  return Math.max(0, Math.floor((nowMs - t) / 60000));
}

// P2-N11 (Nov 8, 2026): refund linking is best-effort and must never
// fail the poll — but a missing-SQL deploy used to be swallowed
// silently (supabase-js returns { error }, it does not throw, so the
// old bare catch never even saw it). The rpc invocations stay inline
// at the call sites (the P0-1 test pins that shape); this helper only
// centralises the server-side log line, so a missed apply is
// observable in function logs.
function logLinkError(error: unknown): void {
  if (error) console.error('gmail-poll: refund linking failed (best-effort):', (error as { message?: unknown })?.message ?? error);
}

async function decryptToken(keyHex: string, b64: string): Promise<string> {
  const raw = hexToBytes(keyHex);
  const key = await crypto.subtle.importKey('raw', raw, { name: 'AES-GCM' }, false, ['decrypt']);
  const bytes = Uint8Array.from(atob(b64), (c) => c.charCodeAt(0));
  const iv = bytes.slice(0, 12);
  const ct = bytes.slice(12);
  const pt = await crypto.subtle.decrypt({ name: 'AES-GCM', iv }, key, ct);
  return new TextDecoder().decode(pt);
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders });
  try {
    const auth = req.headers.get('Authorization') ?? '';
    if (!auth.startsWith('Bearer ')) return json({ error: 'missing authorization' }, 401);
    const bearer = auth.slice('Bearer '.length);
    const serviceKey = Deno.env.get('SERVICE_ROLE_SECRET') ?? Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? '';
    if (!serviceKey) return json({ error: 'service key not configured' }, 503);

    const body = await req.json().catch(() => ({}));
    const householdId = String(body.household_id ?? '');
    if (!householdId) return json({ error: 'household_id required' }, 400);

    const supabase = createClient(
      Deno.env.get('SUPABASE_URL')!,
      Deno.env.get('SUPABASE_ANON_KEY')!,
      { global: { headers: { Authorization: auth } } },
    );
    const { data: { user } } = await supabase.auth.getUser();
    if (user) {
      // User path: any member of this household (F-19, build 64).
      // Members could not trigger a manual email check before;
      // the household's email data is shared, so a member
      // refreshing it grants nothing new. Non-members still 403.
      const { data: membership } = await supabase
        .from('household_members')
        .select('role')
        .eq('household_id', householdId)
        .eq('user_id', user.id)
        .maybeSingle();
      if (!membership) return json({ error: 'not a household member' }, 403);
    } else if (!timingSafeEqual(bearer, serviceKey)) {
      // Neither a valid user session nor the server key.
      return json({ error: 'unauthorized' }, 401);
    }
    // Server path (bearer === service key): trusted trigger, household
    // comes from the body. The service key already grants full DB
    // access, so this path adds no privilege.

    const supabaseAdmin = createClient(Deno.env.get('SUPABASE_URL')!, serviceKey);
    const clientId = Deno.env.get('GOOGLE_CLIENT_ID');
    const clientSecret = Deno.env.get('GOOGLE_CLIENT_SECRET');
    const tokenKey = Deno.env.get('GMAIL_TOKEN_KEY');
    if (!clientId || !clientSecret) return json({ error: 'gmail oauth not configured' }, 503);
    if (!tokenKey) return json({ error: 'gmail token key not configured' }, 503);

    const { data: connections, error: connErr } = await supabaseAdmin
      .from('email_connections')
      .select('id, email_address, refresh_token_encrypted, status, last_poll_at')
      .eq('household_id', householdId)
      .eq('status', 'active');
    if (connErr) return json({ error: 'could not load email connections' }, 500);

    const totals = { connections: connections?.length ?? 0, checked: 0, stored: 0, duplicates: 0, quarantined: 0, unparseable: 0 };
    const errors: { connection_id: string; error: string }[] = [];
    // Build 30 (merchant rules + auto-merge): load the household's
    // rules and confirmed aliases once for the whole poll. Alerts
    // are ruled BEFORE the hash (so they hash like their bank row),
    // and the bank-first guard below uses the widened
    // findCoveringBankRow (amount + card + 2-day window +
    // merchant-related), not just the exact hash. Best-effort: no
    // rules/aliases = old behaviour.
    const merchantRules = await loadMerchantRules(supabaseAdmin, householdId);
    let aliasPairs: Array<{ name_a: string; name_b: string }> = [];
    try {
      const { data: aliasData } = await supabaseAdmin.from('merchant_aliases')
        .select('name_a, name_b').eq('household_id', householdId);
      aliasPairs = aliasData ?? [];
    } catch {
      aliasPairs = [];
    }
    // P2-C5: gap since the previous successful poll, read BEFORE
    // this run updates last_poll_at. The worst gap across
    // connections is reported, so one dead connection is visible.
    const pollStartedAt = Date.now();
    const prevGaps = (connections ?? [])
      .map((c: { last_poll_at?: string | null }) => minutesSince(c.last_poll_at ?? null, pollStartedAt))
      .filter((n: number | null): n is number => n !== null);
    const minutesSincePreviousPoll = prevGaps.length ? Math.max(...prevGaps) : null;
    const stale = minutesSincePreviousPoll !== null && minutesSincePreviousPoll > STALE_POLL_MINUTES;

    for (const conn of connections ?? []) {
      try {
        const refreshToken = await decryptToken(tokenKey, conn.refresh_token_encrypted);
        // Exchange the refresh token for a short access token.
        const tokenRes = await fetch('https://oauth2.googleapis.com/token', {
          method: 'POST',
          headers: { 'Content-Type': 'application/x-www-form-urlencoded' },
          body: new URLSearchParams({
            client_id: clientId,
            client_secret: clientSecret,
            refresh_token: refreshToken,
            grant_type: 'refresh_token',
          }),
        });
        const tokenData = await tokenRes.json().catch(() => ({}));
        if (!tokenRes.ok || !tokenData.access_token) {
          if (tokenData.error === 'invalid_grant') {
            await supabaseAdmin.from('email_connections').update({
              status: 'error',
              last_error: 'reauthorization required',
            }).eq('id', conn.id);
            errors.push({ connection_id: conn.id, error: 'reauthorization required' });
            // Notifications (push-notify, Nov 16, 2026): the Gmail
            // connection needs reauthorization — tell the admins.
            // Best-effort; push-notify dedupes to once per day per
            // connection, so repeated polls do not spam.
            try {
              await fetch(`${Deno.env.get('SUPABASE_URL')!}/functions/v1/push-notify`, {
                method: 'POST',
                headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${serviceKey}` },
                body: JSON.stringify({ type: 'gmail_expiring', household_id: householdId, connection_id: conn.id }),
              });
            } catch {
              console.error('gmail-poll: push-notify call failed');
            }
            continue;
          }
          throw new Error('token refresh failed');
        }
        const accessToken = String(tokenData.access_token);
        const gHeaders = { Authorization: `Bearer ${accessToken}` };

        // P2-C1 (Nov 8, 2026): paginate with pageToken so a poll
        // processes all unprocessed messages, not just the first 50.
        // Capped at 20 pages (1,000 messages) so a runaway mailbox
        // cannot loop forever; hitting the cap logs a warning and
        // processes what was listed (the rest wait for the next poll).
        const allIds: string[] = [];
        let pageToken: string | null = null;
        let pagesFetched = 0;
        const MAX_PAGES_PER_POLL = 20;
        for (;;) {
          const listUrl = `https://gmail.googleapis.com/gmail/v1/users/me/messages?q=${encodeURIComponent(buildAlertQuery())}&maxResults=${MAX_MESSAGES_PER_POLL}` +
            (pageToken ? `&pageToken=${encodeURIComponent(pageToken)}` : '');
          let listRes = await fetch(listUrl, { headers: gHeaders });
          let listData = await listRes.json().catch(() => ({}));
          if (!listRes.ok && (listRes.status === 429 || listRes.status >= 500)) {
            // Transient Gmail rate limit / server error (Dec 18,
            // 2026: cron + manual polls listing at once): one
            // retry after a pause before giving up.
            await new Promise((resolve) => setTimeout(resolve, 2000));
            listRes = await fetch(listUrl, { headers: gHeaders });
            listData = await listRes.json().catch(() => ({}));
          }
          if (!listRes.ok) {
            // Pages already listed still process — a rate limit
            // mid-pagination defers the rest to the next poll
            // instead of failing the whole email check.
            if (allIds.length > 0) {
              console.warn(`gmail-poll: message list failed after ${allIds.length} ids for connection ${conn.id}; processing what was listed`);
              break;
            }
            throw new Error('message list failed');
          }
          for (const m of (listData.messages ?? [])) {
            const id = String((m as { id?: string })?.id ?? '');
            if (id) allIds.push(id);
          }
          pagesFetched += 1;
          pageToken = listData.nextPageToken ? String(listData.nextPageToken) : null;
          if (!pageToken) break;
          if (pagesFetched >= MAX_PAGES_PER_POLL) {
            console.warn(`gmail-poll: page cap of ${MAX_PAGES_PER_POLL} hit for connection ${conn.id}; remaining messages deferred to the next poll`);
            break;
          }
        }

        const { data: processed } = await supabaseAdmin
          .from('processed_email_ids')
          .select('message_id')
          .eq('connection_id', conn.id);
        const processedIds = (processed ?? []).map((r: { message_id: string }) => r.message_id);
        const newIds = filterNewMessageIds(allIds, processedIds);
        totals.checked += newIds.length;

        for (const messageId of newIds) {
          try {
            const msgRes = await fetch(
              `https://gmail.googleapis.com/gmail/v1/users/me/messages/${encodeURIComponent(messageId)}?format=full`,
              { headers: gHeaders },
            );
            const msg = await msgRes.json().catch(() => ({}));
            if (!msgRes.ok) continue; // transient: not marked processed, retried next poll
            const headers = (msg.payload?.headers ?? []) as { name: string; value: string }[];
            const authResults = headerValue(headers, 'Authentication-Results');
            const subject = headerValue(headers, 'Subject');
            const from = headerValue(headers, 'From');
            const date = gmailDateToNY(msg.internalDate);
            const body = extractPlainText(msg.payload);
            // Route by sender. Amex keeps its exact original path
            // (americanexpress.com + dkim + spf, parseAmexAlertText,
            // source 'amex_alert'). Any other allowlisted bank uses
            // its own domain + dkim + spf gate and parseBankAlertText;
            // anything else quarantines, never stores.
            const fromAmex = /americanexpress\.com/i.test(from) || /americanexpress\.com/i.test(authResults);
            let parsed: { amountCents: number; merchant: string; cardSuffix: string; date: string; kind?: 'refund' | 'purchase' } | null = null;
            let source = 'amex_alert';
            if (fromAmex) {
              if (!authResultsPass(authResults)) {
                await supabaseAdmin.from('processed_email_ids').insert({
                  connection_id: conn.id, message_id: messageId, disposition: 'quarantined',
                });
                totals.quarantined += 1;
                continue;
              }
              parsed = parseAmexAlertText({ subject, body, date });
            } else {
              const bank = identifyBankAlert(from, authResults);
              if (!bank || !authResultsPassForBank(authResults, bank)) {
                await supabaseAdmin.from('processed_email_ids').insert({
                  connection_id: conn.id, message_id: messageId, disposition: 'quarantined',
                });
                totals.quarantined += 1;
                continue;
              }
              source = BANK_ALERT_SOURCE[bank];
              parsed = parseBankAlertText({ subject, body, date, from, authResults });
            }
            if (!parsed) {
              await supabaseAdmin.from('processed_email_ids').insert({
                connection_id: conn.id, message_id: messageId, disposition: 'unparseable',
              });
              totals.unparseable += 1;
              continue;
            }
            // Dedupe by message identity, NOT by hash alone (same rule
            // as ingest-amex-alert: two real identical purchases have
            // different message ids and must both insert).
            const { data: existing } = await supabaseAdmin.from('transactions')
              .select('id').eq('household_id', householdId).eq('external_id', messageId)
              .limit(1).maybeSingle();
            if (existing) {
              await supabaseAdmin.from('processed_email_ids').insert({
                connection_id: conn.id, message_id: messageId, disposition: 'duplicate',
              });
              totals.duplicates += 1;
              continue;
            }
            // Pending-vs-posted dedupe (multi-bank, Nov 26, 2026):
            // Capital One / Discover email twice for one purchase
            // (authorisation, then the posted charge) and Wells
            // Fargo can fire several alert types for one purchase.
            // The message-id dedupe above cannot catch those —
            // different messages. So a bank alert matching an
            // already-stored EMAIL row (same bank + amount +
            // squashed merchant + card or unknown + date ±1 day,
            // bankAlertMatches) is a duplicate, never a second row.
            // Amex is excluded: its Large Purchase alerts fire once
            // per purchase. Best-effort: a failed lookup falls
            // through to the insert (the bank-first guard below
            // still protects against a Plaid double).
            if (source !== 'amex_alert') {
              const alertBank = bankForSource(source);
              if (alertBank) {
                const thisAlert = { bank: alertBank, cardSuffix: parsed.cardSuffix, amountCents: parsed.amountCents, merchant: parsed.merchant, date: parsed.date };
                try {
                  const { data: priorAlerts } = await supabaseAdmin.from('transactions')
                    .select('merchant, date, amount_cents, card_suffix, source')
                    .eq('household_id', householdId)
                    .eq('amount_cents', parsed.amountCents)
                    .gte('date', addDaysToDate(parsed.date, -1))
                    .lte('date', addDaysToDate(parsed.date, 1))
                    .in('source', [...EMAIL_SOURCES]);
                  const dupe = (priorAlerts ?? []).some((row: { merchant?: string; date?: string; amount_cents?: number; card_suffix?: string; source?: string }) => {
                    const rowBank = bankForSource(String(row.source ?? ''));
                    if (!rowBank) return false;
                    return bankAlertMatches(
                      thisAlert,
                      { bank: rowBank, cardSuffix: String(row.card_suffix ?? '0000'), amountCents: Number(row.amount_cents ?? 0), merchant: String(row.merchant ?? ''), date: String(row.date ?? '') },
                    );
                  });
                  if (dupe) {
                    await supabaseAdmin.from('processed_email_ids').insert({
                      connection_id: conn.id, message_id: messageId, disposition: 'duplicate',
                    });
                    totals.duplicates += 1;
                    continue;
                  }
                } catch {
                  // Fall through to the insert below.
                }
              }
            }
            // Build 30 (merchant rules): the rule's display name is
            // what is stored AND hashed, so this alert hashes like
            // its bank row. A rule's fixed kind overrides the
            // classifier (sign-guarded inside); otherwise classify
            // on the ORIGINAL merchant text, so name patterns still
            // match as before.
            const ruled = applyMerchantRuleToMerchant(
              merchantRules, normalizeMerchant(parsed.merchant).slice(0, 80), parsed.amountCents, parsed.cardSuffix);
            const merchant = ruled.merchant;
            const dedupeHash = await canonicalHash(merchant, parsed.date, parsed.amountCents, parsed.cardSuffix);
            // A parser-declared refund wins before any rule or
            // classifier (Dec 2, 2026): the Amex credit email says
            // refund, so it stays a refund. A rule's fixed_kind
            // (e.g. 'income') applies to negative amounts and would
            // otherwise re-stamp the credit — and the sign-based
            // classifier alone is not the guarantee. Since Dec 3,
            // 2026 (I-F5) a non-Amex bank refund alert also carries
            // kind 'refund' from parseBankAlertText, so the win
            // applies to every source, not just Amex.
            const kind = parsed.kind === 'refund'
              ? 'refund'
              : (ruled.kindOverride ?? classifyMerchantOnly(parsed.merchant, parsed.amountCents));
            // Bank-first guard (Nov 12, 2026 — provisional-merge
            // miss, owner-reported doubles; widened build 30): when
            // the Plaid row arrived BEFORE the alert, inserting here
            // creates a second row for the same purchase and nothing
            // later merges them. Skip when a Plaid row covers this
            // purchase — same amount + same card (or unknown suffix)
            // + date within 2 days + merchant-related (same kind,
            // same household). Plaid rows only, never an email
            // row, so two real identical purchases with no bank row
            // still both insert. The exact-hash case is the special
            // case where all of those are equalities. A TOIREMORG
            // alert is never swallowed here: the eligibility check
            // refuses TOIREMORG pairs, so the alert inserts and the
            // pair stays two real gifts (owner ruling Nov 3).
            const coveringBankRow = await findCoveringBankRow(supabaseAdmin, householdId, {
              merchant, date: parsed.date, amount_cents: parsed.amountCents,
              card_suffix: parsed.cardSuffix, kind,
            }, { aliases: aliasPairs, rules: merchantRules });
            const bankCovered = !!coveringBankRow;
            if (bankCovered) {
              await supabaseAdmin.from('processed_email_ids').insert({
                connection_id: conn.id, message_id: messageId, disposition: 'duplicate',
              });
              totals.duplicates += 1;
              continue;
            }
            // Build 58 (owner, Nov 22, 2026): same-source duplicate
            // guard — the same alert ingested twice (two Gmail
            // message ids, one purchase) used to insert a second
            // row with an identical dedupe_hash. A live row with
            // this hash already exists, so this alert adds nothing.
            const existingSameHash = await findExistingSameHash(supabaseAdmin, householdId, dedupeHash);
            if (existingSameHash) {
              await supabaseAdmin.from('processed_email_ids').insert({
                connection_id: conn.id, message_id: messageId, disposition: 'duplicate',
              });
              totals.duplicates += 1;
              continue;
            }
            const { data: inserted, error: insertErr } = await supabaseAdmin.from('transactions').insert({
              household_id: householdId,
              date: parsed.date,
              merchant,
              amount_cents: parsed.amountCents,
              card_suffix: parsed.cardSuffix,
              source,
              state: 'provisional',
              kind,
              // P2P method (owner, Nov 30, 2026): a taught merchant
              // rule supplies it when the alert text carries no P2P
              // word — same fallback as plaid-sync. Null when no
              // rule teaches one.
              p2p_method: ruled.p2pMethod,
              external_id: messageId,
              dedupe_hash: dedupeHash,
            }).select('id, created_at').single();
            if (insertErr) continue; // transient: not marked processed, retried next poll
            if (inserted) {
              // Bank+email auto-merge (Dec 15, 2026): an email row
              // arriving after its bank twin merges server-side
              // (bank kept, email shell hidden) — including the
              // unique dissimilar-name refund case. Ambiguity
              // flags Review inside the RPC. Best-effort.
              let mergedAway = false;
              try {
                const { data: mergeResult } = await supabaseAdmin.rpc('try_auto_merge_email_row', { p_email_txn_id: inserted.id });
                mergedAway = !!mergeResult && String(mergeResult).startsWith('merged');
              } catch { /* best-effort */ }
              if (!mergedAway) {
              // Lookalike review (Nov 3 Amazon case): flagged for admin
              // review, never auto-merged. Best-effort: never fails poll.
              await flagLookalikes(supabaseAdmin, householdId, {
                id: inserted.id, merchant, date: parsed.date, amount_cents: parsed.amountCents,
                card_suffix: parsed.cardSuffix, source, created_at: inserted.created_at, kind,
              });
              // P0-1 (Nov 8, 2026): link this row to its purchase/refund
              // so restoration can reach it (supabase/refund-linking.sql).
              // Best-effort: never fails the poll (P2-N11: the rpc
              // result is checked and logged via logLinkError, so a
              // missed SQL apply is observable instead of silent).
              try {
                if (kind === 'refund') {
                  const { error: linkErr } = await supabaseAdmin.rpc('auto_link_refund', { p_refund_id: inserted.id });
                  logLinkError(linkErr);
                } else if (kind === 'charge' || kind === 'fund_charge') {
                  const { error: linkErr } = await supabaseAdmin.rpc('link_refunds_to_purchase', { p_purchase_id: inserted.id });
                  logLinkError(linkErr);
                }
              } catch (e) {
                logLinkError(e);
              }
              // Build 44 (item 5): an income alert accrues charity
              // once it posts. Email rows insert as provisional, so
              // this call is dormant today (the helper returns
              // immediately for non-verified rows) — it is wired now
              // so the path is not forgotten when a multi-bank parser
              // can emit income alerts. Best-effort, never fails poll.
              await accrueCharityForIncomeTx(supabaseAdmin, householdId, inserted.id, kind, 'provisional');
              } // !mergedAway
              // Expense rule (Dec 1, 2026): a row a rule stamped
              // kind='expense' also owns the single RecurringExpense
              // for the merchant (one per household + merchant name,
              // frequency from the rule, monthly backstop).
              // Best-effort: never fails the poll.
              if (kind === 'expense') {
                try {
                  const { error: expErr } = await supabaseAdmin.rpc('ensure_rule_expense_for_transaction', {
                    p_household_id: householdId, p_transaction_id: inserted.id, p_expense_frequency: ruled.expenseFrequency ?? null,
                  });
                  if (expErr) console.error('gmail-poll: ensure_rule_expense failed (best-effort):', expErr.message ?? expErr);
                } catch (e) {
                  console.error('gmail-poll: ensure_rule_expense failed (best-effort):', (e as Error)?.message ?? e);
                }
              }
            }
            await supabaseAdmin.from('processed_email_ids').insert({
              connection_id: conn.id, message_id: messageId, disposition: 'stored',
            });
            totals.stored += 1;
          } catch {
            // Per-message failure: leave unprocessed so the next poll
            // retries it. Never partial-mark a message.
            continue;
          }
        }
        await supabaseAdmin.from('email_connections').update({
          last_poll_at: new Date().toISOString(),
          last_error: null,
        }).eq('id', conn.id);
      } catch (e) {
        // P2-NEW3 (Nov 8, 2026): last_error is client-readable via
        // email_connections_public, so it stores a generic string
        // only; the detail goes to the server log, never the column.
        console.error('gmail-poll: connection failed:', conn.id, (e as Error)?.message ?? e);
        errors.push({ connection_id: conn.id, error: 'poll failed' });
        await supabaseAdmin.from('email_connections').update({
          last_error: 'poll failed',
        }).eq('id', conn.id);
      }
    }

    // Notifications (push-notify, Nov 16, 2026): best-effort, never
    // fail the poll. push-notify re-reads the new charges / incomes /
    // charity gifts itself and dedupes by dedupe_hash, so a purchase
    // already notified via Plaid is not re-notified here.
    if (totals.stored > 0) {
      try {
        await fetch(`${Deno.env.get('SUPABASE_URL')!}/functions/v1/push-notify`, {
          method: 'POST',
          headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${serviceKey}` },
          body: JSON.stringify({ type: 'new_transaction', household_id: householdId, source: 'gmail' }),
        });
        // Review queue: a sync can create possible duplicates.
        await fetch(`${Deno.env.get('SUPABASE_URL')!}/functions/v1/push-notify`, {
          method: 'POST',
          headers: { 'Content-Type': 'application/json', Authorization: `Bearer ${serviceKey}` },
          body: JSON.stringify({ type: 'needs_review', household_id: householdId }),
        });
      } catch {
        console.error('gmail-poll: push-notify call failed');
      }
    }

    // Auto-merge sweep (owner, Nov 30, 2026 — Pariser's/Sunoco):
    // an email alert whose bank row already existed should have been
    // skipped by the bank-first guard above, but a guard miss (or a
    // future ingest path without one) leaves a Bank+Email pair
    // sitting in Review for a manual tap. The pending-queue pass
    // merges exactly the eligible pairs — the same bar as the PR #107
    // backfill (Bank+Email only, same amount/kind, dates within 2
    // days, same card, merchants related, never TOIREMORG, never two
    // bank rows) — so a missed pair heals itself within one poll
    // cycle (~5 min) instead of waiting on the owner. Best-effort,
    // never fails the poll.
    let autoMerged = 0;
    try {
      const { data: sweepRows, error: sweepErr } = await supabaseAdmin.rpc(
        'auto_merge_pending_bank_email_duplicates',
        { p_household_id: householdId },
      );
      if (!sweepErr && Array.isArray(sweepRows)) {
        autoMerged = sweepRows.filter((r) => r?.outcome === 'merged').length;
      }
    } catch {
      console.error('gmail-poll: auto-merge sweep failed (best-effort)');
    }
    return json({ ...totals, auto_merged: autoMerged, errors, minutes_since_previous_poll: minutesSincePreviousPoll, stale });
  } catch (e) {
    console.error('gmail-poll failed:', (e as Error)?.message ?? e);
    return json({ error: 'email check failed' }, 500);
  }
});

function json(body: unknown, status = 200) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, 'Content-Type': 'application/json' },
  });
}
