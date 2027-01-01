// Shared server plumbing for the teller-* Edge Functions (Deno).
// Auth/gate, token encryption, the mTLS Teller API client, and the
// sync core shared by teller-sync and teller-webhook.
//
// Deploy note: these functions import ../_shared/... and must deploy
// via the Supabase CLI / GitHub integration (supabase/config.toml),
// not by pasting into the dashboard editor (which has no _shared).
//
// Security rules, mirroring the plaid-* functions:
//   * Access tokens are stored AES-GCM-encrypted only
//     (TELLER_TOKEN_KEY, falling back to PLAID_TOKEN_KEY), decrypted
//     in memory, never logged, never returned to a client.
//   * Caller JWT is verified and household role checked in-code;
//     all table access then runs on the service-role client because
//     member JWTs have no direct table grants (S1 RLS hardening).
//   * households.plaid_approved gates every bank-connection path
//     (invite-only households must not create provider cost). The
//     column is live since Dec 30, 2026 but is not in this branch's
//     SQL history; a missing column or false value FAILS CLOSED with
//     plain wording. Disconnect is deliberately not gated: revoking
//     access must always work for an admin.

import { createClient } from 'https://esm.sh/@supabase/supabase-js@2';
import {
  accrueCharityForIncomeTx,
  canonicalHash,
  EMAIL_SOURCES,
  flagLookalikes,
  loadMerchantRules,
  shouldPreserveDate,
} from './canonical.ts';
import {
  disappearedPendingDecision,
  enrollmentCoveredBy,
  isTellerEnvironment,
  mapTellerTx,
  normInstitution,
  plaidBudgetDecision,
  syncWindowStart,
  TELLER_DATE_FLOOR,
  type MappedTellerTx,
  type TellerAccountLike,
  type TellerEnvironment,
  type TellerTxLike,
} from './teller.ts';

export const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
};

export function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, 'Content-Type': 'application/json' },
  });
}

// deno-lint-ignore no-explicit-any
export type Admin = any;

export function serviceClient(): Admin | null {
  const serviceKey = Deno.env.get('SERVICE_ROLE_SECRET') ??
    Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? '';
  if (!serviceKey) return null;
  return createClient(Deno.env.get('SUPABASE_URL')!, serviceKey);
}

export function tellerEnvironment(): TellerEnvironment | null {
  const env = Deno.env.get('TELLER_ENVIRONMENT') ?? '';
  return isTellerEnvironment(env) ? env : null;
}

export function tokenKey(): string | null {
  return Deno.env.get('TELLER_TOKEN_KEY') ?? Deno.env.get('PLAID_TOKEN_KEY') ?? null;
}

function timingSafeEqual(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return diff === 0;
}

export function isServiceBearer(req: Request): boolean {
  const auth = req.headers.get('Authorization') ?? '';
  const token = auth.startsWith('Bearer ') ? auth.slice('Bearer '.length) : '';
  const serviceKey = Deno.env.get('SERVICE_ROLE_SECRET') ??
    Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? '';
  return token !== '' && serviceKey !== '' && timingSafeEqual(token, serviceKey);
}

// Verify the caller JWT and household role. Returns the user id, or
// a ready-to-return error Response. role 'admin' requires admin;
// 'member' accepts any member (manual sync, like plaid-sync F-19).
export async function requireHouseholdRole(
  req: Request,
  householdId: string,
  role: 'admin' | 'member',
): Promise<{ userId: string } | { error: Response }> {
  const auth = req.headers.get('Authorization') ?? '';
  if (!auth.startsWith('Bearer ')) return { error: json({ error: 'missing authorization' }, 401) };
  const supabase = createClient(
    Deno.env.get('SUPABASE_URL')!,
    Deno.env.get('SUPABASE_ANON_KEY')!,
    { global: { headers: { Authorization: auth } } },
  );
  const { data: { user }, error: userErr } = await supabase.auth.getUser();
  if (userErr || !user) return { error: json({ error: 'unauthorized' }, 401) };
  const { data: membership } = await supabase
    .from('household_members')
    .select('role')
    .eq('household_id', householdId)
    .eq('user_id', user.id)
    .maybeSingle();
  if (!membership) return { error: json({ error: 'not a household member' }, 403) };
  if (role === 'admin' && membership.role !== 'admin') {
    return { error: json({ error: 'bank linking is admin-only' }, 403) };
  }
  return { userId: user.id };
}

// The invite-only bank gate. Fails closed: missing column, missing
// household, query error, or plaid_approved != true all refuse.
export async function householdBankApproved(admin: Admin, householdId: string): Promise<boolean> {
  try {
    const { data, error } = await admin.from('households')
      .select('plaid_approved').eq('id', householdId).maybeSingle();
    if (error || !data) return false;
    return data.plaid_approved === true;
  } catch {
    return false;
  }
}

export const BANK_GATE_ERROR = 'Bank connections are not enabled for this household yet';
export const NOT_SET_UP_ERROR = 'Teller is not set up yet';

// --- Token encryption (same AES-GCM envelope as plaid-exchange) ---

export async function encryptToken(keyB64: string, plaintext: string): Promise<string> {
  const raw = Uint8Array.from(atob(keyB64), (c) => c.charCodeAt(0));
  const key = await crypto.subtle.importKey('raw', raw, { name: 'AES-GCM' }, false, ['encrypt']);
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const ct = await crypto.subtle.encrypt({ name: 'AES-GCM', iv }, key, new TextEncoder().encode(plaintext));
  const out = new Uint8Array(iv.length + ct.byteLength);
  out.set(iv, 0);
  out.set(new Uint8Array(ct), iv.length);
  return btoa(String.fromCharCode(...out));
}

export async function decryptToken(keyB64: string, b64: string): Promise<string> {
  const raw = Uint8Array.from(atob(keyB64), (c) => c.charCodeAt(0));
  const key = await crypto.subtle.importKey('raw', raw, { name: 'AES-GCM' }, false, ['decrypt']);
  const bytes = Uint8Array.from(atob(b64), (c) => c.charCodeAt(0));
  const pt = await crypto.subtle.decrypt(
    { name: 'AES-GCM', iv: bytes.slice(0, 12) }, key, bytes.slice(12));
  return new TextDecoder().decode(pt);
}

// --- Teller API client (Basic auth + mTLS outside sandbox) ---

export class TellerNotConfigured extends Error {}
export class TellerApiError extends Error {
  status: number;
  code: string;
  constructor(status: number, code: string) {
    super(`teller api ${status} ${code}`);
    this.status = status;
    this.code = code;
  }
  get enrollmentDisconnected(): boolean {
    return this.code.startsWith('enrollment.disconnected');
  }
}

// Secrets pasted into the dashboard often carry literal "\n" escapes
// instead of newlines; normalise before handing PEM to Deno.
function pemSecret(name: string): string | null {
  const v = Deno.env.get(name);
  if (!v) return null;
  return v.includes('\\n') ? v.replace(/\\n/g, '\n') : v;
}

// deno-lint-ignore no-explicit-any
let mtlsClient: any = null;

export async function tellerFetch(
  env: TellerEnvironment,
  accessToken: string,
  path: string,
  init: { method?: string } = {},
  // deno-lint-ignore no-explicit-any
): Promise<any> {
  const fetchInit: Record<string, unknown> = {
    method: init.method ?? 'GET',
    headers: {
      // Basic auth: access token as username, empty password.
      Authorization: `Basic ${btoa(`${accessToken}:`)}`,
      Accept: 'application/json',
    },
  };
  if (env !== 'sandbox') {
    // Development and production require the application client
    // certificate (mTLS); sandbox does not.
    const cert = pemSecret('TELLER_CERT_PEM');
    const key = pemSecret('TELLER_KEY_PEM');
    if (!cert || !key) throw new TellerNotConfigured('teller client certificate missing');
    if (!mtlsClient) {
      // deno-lint-ignore no-explicit-any
      mtlsClient = (Deno as any).createHttpClient({ cert, key });
    }
    fetchInit.client = mtlsClient;
  }
  const res = await fetch(`https://api.teller.io${path}`, fetchInit as RequestInit);
  if (res.status === 204) return null;
  const data = await res.json().catch(() => null);
  if (!res.ok) {
    const code = String(data?.error?.code ?? data?.code ?? '');
    throw new TellerApiError(res.status, code);
  }
  return data;
}

// Upsert the accounts an enrollment carries (display + dedupe
// coverage + webhook account->household lookup). Never stores
// balances or account numbers — transactions product only.
export async function upsertTellerAccounts(
  admin: Admin,
  householdId: string,
  enrollmentId: string,
  accounts: TellerAccountLike[],
): Promise<void> {
  for (const acc of accounts) {
    if (!acc.id) continue;
    const { error } = await admin.from('teller_accounts').upsert({
      household_id: householdId,
      enrollment_id: enrollmentId,
      account_id: String(acc.id),
      name: acc.name ? String(acc.name) : null,
      type: acc.type ? String(acc.type) : null,
      subtype: acc.subtype ? String(acc.subtype) : null,
      last_four: acc.last_four ? String(acc.last_four) : null,
      institution_name: acc.institution?.name ? String(acc.institution.name) : null,
      updated_at: new Date().toISOString(),
    }, { onConflict: 'household_id,account_id' });
    if (error) console.error('teller: account upsert failed:', error.message);
  }
}

// --- Sync core ---

export type TellerSyncCounts = {
  added: number;
  updated: number;
  claimed_email: number;
  skipped_plaid_duplicate: number;
  skipped: number;
  skipped_by_reason: Record<string, number>;
  reversed_disappeared: number;
  enrollments: number;
  enrollments_synced: number;
  duplicate_enrollments_skipped: string[];
  disconnected_enrollments: string[];
  failed_enrollments: string[];
  truncated: boolean;
};

const PAGE_SIZE = 500;
const MAX_PAGES_PER_ACCOUNT = 20; // 10k transactions/account/sync cap

export async function syncTellerHousehold(
  admin: Admin,
  householdId: string,
  opts: { enrollmentId?: string } = {},
): Promise<TellerSyncCounts | { sync_skipped: string }> {
  const counts: TellerSyncCounts = {
    added: 0, updated: 0, claimed_email: 0, skipped_plaid_duplicate: 0,
    skipped: 0, skipped_by_reason: {}, reversed_disappeared: 0,
    enrollments: 0, enrollments_synced: 0,
    duplicate_enrollments_skipped: [], disconnected_enrollments: [],
    failed_enrollments: [], truncated: false,
  };
  const skip = (reason: string) => {
    counts.skipped += 1;
    counts.skipped_by_reason[reason] = (counts.skipped_by_reason[reason] ?? 0) + 1;
  };

  // Shared household sync lock (same lock plaid-sync claims, so a
  // Plaid and a Teller sync can never interleave their dedupe
  // decisions). Fail open if the lock SQL is absent, like plaid-sync.
  const lockOwner = `teller-sync:${Date.now()}:${Math.random().toString(36).slice(2, 8)}`;
  let lockHeld = false;
  try {
    const { data: claimed, error: lockErr } = await admin.rpc('try_claim_sync_lock', {
      p_household_id: householdId, p_owner: lockOwner, p_ttl_seconds: 600,
    });
    if (lockErr) console.error('teller-sync: lock claim failed (syncing without lock):', lockErr.message ?? lockErr);
    else if (claimed === true) lockHeld = true;
    else return { sync_skipped: 'already_running' };
  } catch (e) {
    console.error('teller-sync: lock claim threw (syncing without lock):', (e as Error)?.message ?? e);
  }
  const releaseLock = async () => {
    if (!lockHeld) return;
    lockHeld = false;
    try {
      await admin.rpc('release_sync_lock', { p_household_id: householdId, p_owner: lockOwner });
    } catch { /* lock expires on its own */ }
  };

  try {
    const env = tellerEnvironment();
    const key = tokenKey();
    if (!env || !key) throw new TellerNotConfigured('teller env/token key missing');

    const { data: enrollmentRows, error: enrErr } = await admin.from('teller_enrollments')
      .select('enrollment_id, institution_name, access_token_encrypted, status, environment, last_synced_at, created_at')
      .eq('household_id', householdId)
      .order('created_at', { ascending: true });
    if (enrErr) throw new Error(`teller enrollments unreadable: ${enrErr.message}`);
    const active = (enrollmentRows ?? []).filter((e: Admin) =>
      (e.status ?? 'active') !== 'disconnected' &&
      (!opts.enrollmentId || e.enrollment_id === opts.enrollmentId));
    counts.enrollments = active.length;
    if (!active.length) return counts;

    const rules = await loadMerchantRules(admin, householdId);

    // Duplicate-enrollment coverage from stored accounts (older
    // enrollment is the keeper; a covered newer one is skipped, not
    // revoked — see enrollmentCoveredBy).
    const { data: storedAccounts } = await admin.from('teller_accounts')
      .select('enrollment_id, name, last_four').eq('household_id', householdId);
    const accountsByEnrollment = new Map<string, { name: string | null; lastFour: string | null }[]>();
    for (const row of storedAccounts ?? []) {
      const list = accountsByEnrollment.get(row.enrollment_id) ?? [];
      list.push({ name: row.name, lastFour: row.last_four });
      accountsByEnrollment.set(row.enrollment_id, list);
    }
    const coveredEnrollments = new Set<string>();
    for (let i = 0; i < active.length; i++) {
      for (let j = 0; j < i; j++) {
        if (enrollmentCoveredBy(
          active[i].institution_name, accountsByEnrollment.get(active[i].enrollment_id) ?? [],
          active[j].institution_name, accountsByEnrollment.get(active[j].enrollment_id) ?? [],
        )) {
          coveredEnrollments.add(active[i].enrollment_id);
          break;
        }
      }
    }

    // Cross-provider budget state, per dedupe_hash (see
    // plaidBudgetDecision): Plaid row count snapshot on first sight
    // of the hash this sync, plus skips consumed against it.
    const plaidCountByHash = new Map<string, number>();
    const plaidSkipsByHash = new Map<string, number>();
    const fetchedExternalIds = new Set<string>();
    let fetchComplete = !opts.enrollmentId; // scoped syncs never reverse
    let earliestWindowStart: string | null = null;

    for (const enrollment of active) {
      if (coveredEnrollments.has(enrollment.enrollment_id)) {
        counts.duplicate_enrollments_skipped.push(enrollment.enrollment_id);
        fetchComplete = false;
        continue;
      }
      let accessToken: string;
      try {
        accessToken = await decryptToken(key, enrollment.access_token_encrypted);
      } catch {
        counts.failed_enrollments.push(enrollment.enrollment_id);
        fetchComplete = false;
        continue;
      }
      const enrollmentEnv = isTellerEnvironment(enrollment.environment)
        ? enrollment.environment : env;
      try {
        const accounts = await tellerFetch(enrollmentEnv, accessToken, '/accounts') as TellerAccountLike[];
        const accountList = Array.isArray(accounts) ? accounts : [];
        await upsertTellerAccounts(admin, householdId, enrollment.enrollment_id, accountList);

        const { startDate } = syncWindowStart(enrollment.last_synced_at, new Date());
        if (!earliestWindowStart || startDate < earliestWindowStart) {
          earliestWindowStart = startDate;
        }

        const mappedAll: MappedTellerTx[] = [];
        for (const account of accountList) {
          if (!account.id) continue;
          let fromId: string | null = null;
          for (let page = 0; page < MAX_PAGES_PER_ACCOUNT; page++) {
            const params = new URLSearchParams({
              count: String(PAGE_SIZE),
              start_date: startDate,
            });
            if (fromId) params.set('from_id', fromId);
            const txs = await tellerFetch(
              enrollmentEnv, accessToken,
              `/accounts/${encodeURIComponent(String(account.id))}/transactions?${params}`,
            ) as TellerTxLike[];
            const list = Array.isArray(txs) ? txs : [];
            for (const tx of list) {
              const result = mapTellerTx(tx, account, rules);
              if ('skip' in result) { skip(result.skip); continue; }
              if (result.mapped.date < TELLER_DATE_FLOOR) { skip('before-floor'); continue; }
              mappedAll.push(result.mapped);
            }
            if (list.length < PAGE_SIZE) break;
            const lastId = String(list[list.length - 1]?.id ?? '');
            if (!lastId || lastId === fromId) break;
            fromId = lastId;
            if (page === MAX_PAGES_PER_ACCOUNT - 1) {
              counts.truncated = true;
              fetchComplete = false;
              console.warn(`teller-sync: page cap hit for account ${account.id}; truncated`);
            }
          }
        }

        // Oldest first so email claims and the Plaid budget consume
        // deterministically.
        mappedAll.sort((a, b) =>
          a.date < b.date ? -1 : a.date > b.date ? 1
            : a.externalId < b.externalId ? -1 : 1);
        for (const mapped of mappedAll) {
          fetchedExternalIds.add(mapped.externalId);
          const outcome = await upsertTellerTx(
            admin, householdId, mapped, plaidCountByHash, plaidSkipsByHash);
          if (outcome === 'added') counts.added += 1;
          else if (outcome === 'updated') counts.updated += 1;
          else if (outcome === 'claimed-email') { counts.updated += 1; counts.claimed_email += 1; }
          else if (outcome === 'skipped-plaid-duplicate') counts.skipped_plaid_duplicate += 1;
          else skip(outcome);
        }

        await admin.from('teller_enrollments')
          .update({ last_synced_at: new Date().toISOString(), updated_at: new Date().toISOString() })
          .eq('household_id', householdId).eq('enrollment_id', enrollment.enrollment_id);
        counts.enrollments_synced += 1;
      } catch (e) {
        fetchComplete = false;
        if (e instanceof TellerNotConfigured) throw e;
        if (e instanceof TellerApiError && e.enrollmentDisconnected) {
          await admin.from('teller_enrollments')
            .update({
              status: 'disconnected',
              disconnected_at: new Date().toISOString(),
              disconnected_reason: e.code,
              updated_at: new Date().toISOString(),
            })
            .eq('household_id', householdId).eq('enrollment_id', enrollment.enrollment_id);
          counts.disconnected_enrollments.push(enrollment.enrollment_id);
        } else {
          console.error(`teller-sync: enrollment ${enrollment.enrollment_id} failed:`,
            (e as Error)?.message ?? e);
          counts.failed_enrollments.push(enrollment.enrollment_id);
        }
      }
    }

    // Disappeared pending rows: only on a complete full-household
    // fetch (see disappearedPendingDecision for the guards).
    if (fetchComplete && !counts.truncated && earliestWindowStart &&
        counts.enrollments_synced > 0 && counts.failed_enrollments.length === 0) {
      const { data: provisional } = await admin.from('transactions')
        .select('id, external_id, date, state, excluded')
        .eq('household_id', householdId).eq('source', 'teller').eq('state', 'provisional');
      const today = new Date().toISOString().slice(0, 10);
      for (const row of provisional ?? []) {
        if (!disappearedPendingDecision(row, fetchedExternalIds, {
          fetchComplete: true, windowStart: earliestWindowStart, today,
        })) continue;
        const { error: exErr } = await admin.rpc('exclude_transaction', {
          txn_id: row.id, reason: 'teller-pending-disappeared',
        });
        if (exErr) {
          console.error('teller-sync: disappeared-pending exclude failed:', exErr.message ?? exErr);
          continue;
        }
        await admin.from('transactions').update({ state: 'reversed' })
          .eq('id', row.id).eq('household_id', householdId);
        counts.reversed_disappeared += 1;
      }
    }

    return counts;
  } finally {
    await releaseLock();
  }
}

type UpsertOutcome = 'added' | 'updated' | 'claimed-email' | 'skipped-plaid-duplicate' | string;

// One mapped transaction into the canonical transactions table.
// Order (mirrors plaid-sync, adapted for a second bank provider):
//   1. external_id match -> update (pending->posted same id lands
//      here; trashed state and admin kind are never overwritten;
//      the pending date is preserved on posting).
//   2. Email-source hash claim (exact hash, then suffix-0000
//      fallback) -> fold the alert row into this bank row: source
//      becomes 'teller', external_id is stamped. Bank is canonical.
//   3. Plaid count budget -> skip while unclaimed Plaid rows with
//      this hash remain (plaidBudgetDecision).
//   4. Insert.
async function upsertTellerTx(
  admin: Admin,
  householdId: string,
  mapped: MappedTellerTx,
  plaidCountByHash: Map<string, number>,
  plaidSkipsByHash: Map<string, number>,
): Promise<UpsertOutcome> {
  const hash = await canonicalHash(
    mapped.merchant, mapped.date, mapped.amountCents, mapped.cardSuffix);

  const selectCols = 'id,state,excluded,source,kind,date';
  let existing: Admin = null;
  let claimedEmail = false;
  {
    const { data } = await admin.from('transactions').select(selectCols)
      .eq('household_id', householdId).eq('external_id', mapped.externalId).maybeSingle();
    existing = data;
  }
  if (!existing) {
    const { data } = await admin.from('transactions').select(selectCols)
      .eq('household_id', householdId).eq('dedupe_hash', hash)
      .in('source', [...EMAIL_SOURCES])
      .order('created_at', { ascending: true }).limit(1).maybeSingle();
    existing = data;
    claimedEmail = !!data;
  }
  if (!existing) {
    const { data } = await admin.from('transactions').select(selectCols)
      .eq('household_id', householdId)
      .eq('merchant', mapped.merchant).eq('date', mapped.date)
      .eq('amount_cents', mapped.amountCents)
      .in('source', [...EMAIL_SOURCES]).eq('card_suffix', '0000')
      .order('created_at', { ascending: true }).limit(1).maybeSingle();
    existing = data;
    claimedEmail = !!data;
  }

  if (existing) {
    const trashed = existing.excluded === true || existing.state === 'excluded';
    const preserveDate = shouldPreserveDate(existing.state ?? null, mapped.state) && !!existing.date;
    const storedHash = preserveDate
      ? await canonicalHash(mapped.merchant, existing.date, mapped.amountCents, mapped.cardSuffix)
      : hash;
    const update: Record<string, unknown> = {
      merchant: mapped.merchant,
      amount_cents: mapped.amountCents,
      card_suffix: mapped.cardSuffix,
      source: 'teller',
      external_id: mapped.externalId,
      dedupe_hash: storedHash,
    };
    if (!preserveDate) update.date = mapped.date;
    if (!trashed) update.state = mapped.state;
    // kind is set at insert only (admin reclassification survives),
    // except a claimed email row keeps its kind for the same reason.
    const { error } = await admin.from('transactions').update(update)
      .eq('id', existing.id).eq('household_id', householdId);
    if (error) return 'update-failed';
    await afterBankRow(admin, householdId, existing.id, existing.kind ?? mapped.kind,
      mapped.state, trashed, existing.state, false);
    return claimedEmail ? 'claimed-email' : 'updated';
  }

  // Plaid budget: snapshot the Plaid row count for this hash once
  // per sync, then consume one unit per skipped copy.
  if (!plaidCountByHash.has(hash)) {
    const { count } = await admin.from('transactions')
      .select('id', { count: 'exact', head: true })
      .eq('household_id', householdId).eq('dedupe_hash', hash).eq('source', 'plaid');
    plaidCountByHash.set(hash, count ?? 0);
  }
  const decision = plaidBudgetDecision(
    plaidCountByHash.get(hash) ?? 0, plaidSkipsByHash.get(hash) ?? 0);
  if (decision === 'skip-plaid-duplicate') {
    plaidSkipsByHash.set(hash, (plaidSkipsByHash.get(hash) ?? 0) + 1);
    return 'skipped-plaid-duplicate';
  }

  const { data: inserted, error } = await admin.from('transactions').insert({
    household_id: householdId,
    date: mapped.date,
    merchant: mapped.merchant,
    amount_cents: mapped.amountCents,
    card_suffix: mapped.cardSuffix,
    source: 'teller',
    state: mapped.state,
    kind: mapped.kind,
    external_id: mapped.externalId,
    dedupe_hash: hash,
    original_purchase_id: null,
  }).select('id, created_at').single();
  if (error || !inserted) {
    // Lost a race under the same external_id: re-select and update.
    if (error && (error.code === '23505' || /duplicate key/i.test(error.message ?? ''))) {
      const { data: raced } = await admin.from('transactions').select(selectCols)
        .eq('household_id', householdId).eq('external_id', mapped.externalId).maybeSingle();
      if (raced) {
        const racedTrashed = raced.excluded === true || raced.state === 'excluded';
        const update: Record<string, unknown> = {
          merchant: mapped.merchant, amount_cents: mapped.amountCents,
          card_suffix: mapped.cardSuffix, source: 'teller',
          external_id: mapped.externalId, dedupe_hash: hash, date: mapped.date,
        };
        if (!racedTrashed) update.state = mapped.state;
        const { error: retryErr } = await admin.from('transactions').update(update)
          .eq('id', raced.id).eq('household_id', householdId);
        if (!retryErr) return 'updated';
      }
    }
    console.error('teller-sync: insert failed:', error?.message ?? error);
    return 'insert-failed';
  }
  await afterBankRow(admin, householdId, inserted.id, mapped.kind, mapped.state,
    false, null, true, {
      merchant: mapped.merchant, date: mapped.date,
      amount_cents: mapped.amountCents, card_suffix: mapped.cardSuffix,
      created_at: inserted.created_at,
    });
  return 'added';
}

// Best-effort post-write hooks, mirroring plaid-sync: refund linking,
// charity accrual on verified income, lookalike review flagging for
// new rows. None of these may fail the sync. The Bank+Email
// auto-merge RPC is NOT called: it requires source='plaid' today
// (auto-merge-bank-email.sql), so the similar-name/2-day merge does
// not cover Teller rows until that SQL is widened — the exact-hash
// and suffix-0000 email claims above cover the common case, and
// lookalikes still flag for Review.
async function afterBankRow(
  admin: Admin,
  householdId: string,
  txId: string,
  kind: string,
  state: string,
  trashed: boolean,
  previousState: string | null,
  isNew: boolean,
  lookalikeRow?: { merchant: string; date: string; amount_cents: number; card_suffix: string; created_at?: string },
): Promise<void> {
  try {
    if (kind === 'refund') {
      const { error } = await admin.rpc('auto_link_refund', { p_refund_id: txId });
      if (error) console.error('teller-sync: refund linking failed (best-effort):', error.message ?? error);
    } else if (isNew && (kind === 'charge' || kind === 'fund_charge')) {
      const { error } = await admin.rpc('link_refunds_to_purchase', { p_purchase_id: txId });
      if (error) console.error('teller-sync: refund linking failed (best-effort):', error.message ?? error);
    }
  } catch (e) {
    console.error('teller-sync: refund linking failed (best-effort):', (e as Error)?.message ?? e);
  }
  if (!trashed && state === 'verified' && previousState !== 'verified') {
    await accrueCharityForIncomeTx(admin, householdId, txId, kind, state);
  }
  if (isNew && lookalikeRow) {
    await flagLookalikes(admin, householdId, {
      id: txId, merchant: lookalikeRow.merchant, date: lookalikeRow.date,
      amount_cents: lookalikeRow.amount_cents, card_suffix: lookalikeRow.card_suffix,
      source: 'teller', created_at: lookalikeRow.created_at,
    });
  }
}

export { normInstitution };
