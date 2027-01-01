// Teller (teller.io) pure helpers — mapping, dedupe decisions, and
// signature verification. No Deno APIs, no network, no database: this
// file is imported by the teller-* Edge Functions (via
// _shared/teller-server.ts) AND by supabase/tests/teller.test.mjs
// under plain Node, so every money rule here is unit-tested.
//
// AMOUNT SIGN — read before touching. Teller's docs do NOT state the
// sign convention (checked Jan 1, 2027 against
// teller.io/docs/api/account/transactions — amount is a string, the
// one example is a positive "Transfer to Checking"). The convention
// below is the account-centric one reported by live Teller users:
//   depository (checking/savings): negative = money out,
//                                  positive = money in.
//   credit / loan:                 positive = purchase (balance owed
//                                  up), negative = payment/refund.
// STAGE stores charges positive and inflows negative (canonical.ts),
// so depository amounts flip sign and credit/loan amounts keep it.
// This MUST be proven against a real sandbox credit + depository
// account on the first sandbox sync before any development
// enrollment (docs/TELLER.md, "First-sync proof"). If sandbox shows
// the opposite for an account type, fix tellerAmountToStageCents and
// its tests — nothing else keys off the raw sign.

import {
  applyMerchantRuleToMerchant,
  classifyKind,
  hmacSha256Hex,
  normalizeMerchant,
  timingSafeEqualHex,
  type MerchantRule,
} from './canonical.ts';

export const TELLER_ENVIRONMENTS = ['sandbox', 'development', 'production'] as const;
export type TellerEnvironment = (typeof TELLER_ENVIRONMENTS)[number];

export function isTellerEnvironment(v: unknown): v is TellerEnvironment {
  return (TELLER_ENVIRONMENTS as readonly string[]).includes(String(v ?? ''));
}

// Exact decimal-string -> integer cents. Teller sends amount as a
// string ("-86.46"); parsing via Number()*100 invites float error
// (19.99 * 100 = 1998.999...). Returns null on anything unparseable
// so the caller skips the row instead of inventing money.
export function parseAmountCents(amount: unknown): number | null {
  const s = String(amount ?? '').trim();
  const m = /^([+-]?)(\d+)(?:\.(\d{1,2}))?$/.exec(s);
  if (!m) return null;
  const cents = Number(m[2]) * 100 + Number((m[3] ?? '').padEnd(2, '0') || '0');
  if (!Number.isSafeInteger(cents)) return null;
  return m[1] === '-' ? -cents : cents;
}

// Raw Teller amount -> STAGE signed cents (charges positive, inflows
// negative). See the sign note at the top of this file. Unknown
// account types take the depository convention (flip): a checking
// account is the common unknown, and a wrong flip on an exotic type
// is visible on first sync, whereas treating every unknown as credit
// would invert ordinary checking activity.
export function tellerAmountToStageCents(
  amount: unknown,
  accountType: string | null | undefined,
): number | null {
  const raw = parseAmountCents(amount);
  if (raw === null) return null;
  const t = String(accountType ?? '').toLowerCase();
  if (t === 'credit' || t === 'loan') return raw;
  return raw === 0 ? 0 : -raw;
}

export type TellerAccountLike = {
  id?: string;
  name?: string | null;
  type?: string | null;
  subtype?: string | null;
  last_four?: string | null;
  institution?: { id?: string | null; name?: string | null } | null;
  enrollment_id?: string | null;
  status?: string | null;
};

export type TellerTxLike = {
  id?: string;
  account_id?: string;
  date?: string;
  amount?: string;
  description?: string | null;
  status?: string | null; // 'pending' | 'posted'
  type?: string | null;
  details?: {
    category?: string | null;
    counterparty?: { name?: string | null; type?: string | null } | null;
  } | null;
};

export type MappedTellerTx = {
  externalId: string; // 'teller:' + Teller transaction id
  tellerTxId: string;
  accountId: string;
  date: string; // YYYY-MM-DD
  merchant: string; // display merchant (merchant rules applied, UPPER)
  merchantRaw: string; // pre-rule name classification ran on
  amountCents: number; // STAGE sign: charges positive
  cardSuffix: string; // account last_four, '0000' if unknown
  state: 'provisional' | 'verified';
  kind: string;
};

// Merchant name choice: a merchant counterparty name is the cleanest
// display name Teller gives. A person counterparty (Zelle etc.) is
// NOT used — the description carries the payment-method words
// ("Zelle payment to ...") that merchant rules and the P2P review
// queue key off, mirroring how Plaid descriptors are preserved.
export function tellerMerchantRaw(tx: TellerTxLike): string {
  const cp = tx.details?.counterparty;
  if (cp?.name && String(cp.type ?? '').toLowerCase() === 'merchant') {
    return String(cp.name);
  }
  if (tx.description) return String(tx.description);
  if (cp?.name) return String(cp.name);
  return 'UNKNOWN';
}

// Map one Teller transaction + its account to the canonical row
// shape. Returns { skip: reason } instead of a row for anything
// that cannot be stored truthfully (no id, bad date/amount, unknown
// status) — the sync counts skips, never guesses.
export function mapTellerTx(
  tx: TellerTxLike,
  account: TellerAccountLike,
  rules: MerchantRule[] = [],
): { mapped: MappedTellerTx } | { skip: string } {
  const tellerTxId = String(tx.id ?? '');
  if (!tellerTxId) return { skip: 'missing-id' };
  const date = String(tx.date ?? '').slice(0, 10);
  if (!/^\d{4}-\d{2}-\d{2}$/.test(date)) return { skip: 'invalid-date' };
  const amountCents = tellerAmountToStageCents(tx.amount, account.type);
  if (amountCents === null) return { skip: 'invalid-amount' };
  const status = String(tx.status ?? '').toLowerCase();
  if (status !== 'pending' && status !== 'posted') return { skip: 'unknown-status' };
  const state = status === 'pending' ? 'provisional' : 'verified';

  const merchantRaw = normalizeMerchant(tellerMerchantRaw(tx)).slice(0, 80);
  // Merchant rules apply BEFORE the hash (same as plaid-sync), so a
  // Teller row and its email alert hash identically and the email
  // claim in the sync can fold them.
  const ruled = applyMerchantRuleToMerchant(rules, merchantRaw, amountCents);
  const accountType = String(account.type ?? '').toLowerCase();
  let kind: string = ruled.kindOverride
    ? ruled.kindOverride
    : classifyKind({}, merchantRaw, amountCents, accountType || undefined);
  // Teller's own type enum is not fully documented; only the one
  // unambiguous value is honoured, and only when no merchant rule
  // fixed the kind. A card payment is never a refund.
  if (!ruled.kindOverride && String(tx.type ?? '').toLowerCase() === 'card_payment') {
    kind = 'payment';
  }
  const lastFour = String(account.last_four ?? '').replace(/\D/g, '').slice(-4);
  return {
    mapped: {
      externalId: `teller:${tellerTxId}`,
      tellerTxId,
      accountId: String(tx.account_id ?? account.id ?? ''),
      date,
      merchant: ruled.merchant,
      merchantRaw,
      amountCents,
      cardSuffix: lastFour.length === 4 ? lastFour : '0000',
      state,
      kind,
    },
  };
}

// --- Cross-provider dedupe (Plaid + Teller on the same account) ---
//
// The same real purchase can arrive via Plaid AND via Teller (owner
// connects the same Amex both ways while evaluating). It must count
// ONCE. But two genuinely identical purchases (same merchant, date,
// amount, card — e.g. two $200 TOIREMORG gifts) must count TWICE.
// Hash equality alone cannot tell those apart; counts can:
//
//   For one dedupe_hash, let P = number of Plaid rows already stored
//   with that hash (snapshot when the hash is first seen this sync,
//   counting excluded/reversed rows too — money the owner trashed
//   must not resurrect via the other provider), and S = number of
//   Teller transactions with that hash already skipped as Plaid
//   duplicates this sync. A new Teller transaction (external_id not
//   yet stored) is skipped while S < P, and inserted once S >= P.
//
//   - Both providers see both identical purchases: P=2, both Teller
//     copies skip. Total rows 2. Correct.
//   - Plaid sees 1, Teller sees 2 identical: first skips (S=0<1),
//     second inserts (S=1). Total 2. Correct.
//   - Teller only, 2 identical: P=0, both insert under distinct
//     external_ids. Correct.
//   - Re-sync: stored Teller rows match by external_id before this
//     rule is consulted; skipped copies have no row and skip again
//     deterministically. Idempotent.
//   Limit, stated plainly: if Plaid later adds a row for a purchase
//   Teller already inserted (P grows after the fact), plaid-sync's
//   own hash claim only claims email rows, so that pair can double
//   until Review. Connecting the same account to both providers is
//   warned about at teller-exchange; the steady state should be one
//   provider per account.
export function plaidBudgetDecision(
  plaidRowCount: number,
  alreadySkippedForHash: number,
): 'skip-plaid-duplicate' | 'insert' {
  return alreadySkippedForHash < plaidRowCount ? 'skip-plaid-duplicate' : 'insert';
}

// --- Duplicate Teller enrollment coverage ---
// Same rule as the Plaid duplicate-connection guard: a candidate
// enrollment is a duplicate only when EVERY account it carries
// (last_four + name) is already carried by an older active
// enrollment at the same institution. Anything unprovable fails
// open (not a duplicate). The sync SKIPS a covered newer enrollment
// (never auto-revokes it — revoking is the admin's explicit
// teller-disconnect), so the same account enrolled twice cannot
// double-count while identical purchases on one enrollment still
// insert freely.
export function normInstitution(v: unknown): string {
  return String(v ?? '').trim().toLowerCase().replace(/\s+/g, ' ');
}

export type CoverageAccount = { lastFour?: string | null; name?: string | null };

export function enrollmentCoveredBy(
  candidateInstitution: string | null | undefined,
  candidateAccounts: CoverageAccount[],
  keeperInstitution: string | null | undefined,
  keeperAccounts: CoverageAccount[],
): boolean {
  if (!candidateAccounts.length) return false;
  const inst = normInstitution(candidateInstitution);
  if (!inst || inst !== normInstitution(keeperInstitution)) return false;
  for (const a of candidateAccounts) {
    if (!normInstitution(a.lastFour) || !normInstitution(a.name)) return false;
  }
  return candidateAccounts.every((a) =>
    keeperAccounts.some((k) =>
      normInstitution(k.lastFour) === normInstitution(a.lastFour) &&
      normInstitution(k.name) === normInstitution(a.name)));
}

// --- Sync window ---
// Initial sync pulls 90 days (Plaid's default backfill; the app's
// history starts Nov 2026 so more would mostly be dropped by the
// floor in the sync). Later syncs overlap 10 days before the last
// successful sync: Teller's docs warn pending dates shift on
// posting, and re-delivered rows reconcile by external_id.
export const TELLER_INITIAL_WINDOW_DAYS = 90;
export const TELLER_OVERLAP_DAYS = 10;
// Same app-start floor plaid-sync enforces on full pulls.
export const TELLER_DATE_FLOOR = '2026-11-01';

export function syncWindowStart(
  lastSyncedAt: string | null | undefined,
  now: Date,
): { startDate: string; initial: boolean } {
  const dayMs = 24 * 60 * 60 * 1000;
  if (!lastSyncedAt) {
    return {
      startDate: new Date(now.getTime() - TELLER_INITIAL_WINDOW_DAYS * dayMs)
        .toISOString().slice(0, 10),
      initial: true,
    };
  }
  const last = new Date(lastSyncedAt).getTime();
  if (!Number.isFinite(last)) {
    return {
      startDate: new Date(now.getTime() - TELLER_INITIAL_WINDOW_DAYS * dayMs)
        .toISOString().slice(0, 10),
      initial: true,
    };
  }
  return {
    startDate: new Date(last - TELLER_OVERLAP_DAYS * dayMs).toISOString().slice(0, 10),
    initial: false,
  };
}

// --- Disappeared pending decision ---
// Teller has no removed[] feed. A provisional Teller row whose
// external_id is absent from a COMPLETE fetch (every enrollment
// succeeded, no pagination truncation) covering its date, and which
// is old enough that it should have posted (>3 days), has vanished
// at the bank. The sync reverses it through exclude_transaction
// (never deletes). Every guard failing means leave it alone: a
// pending row lingering is visible and admin-fixable; reversing
// real money on a partial fetch is not.
export function disappearedPendingDecision(
  row: { external_id?: string | null; date: string; state?: string | null; excluded?: boolean | null },
  fetchedExternalIds: ReadonlySet<string>,
  opts: { fetchComplete: boolean; windowStart: string; today: string },
): boolean {
  if (!opts.fetchComplete) return false;
  if (row.state !== 'provisional' || row.excluded) return false;
  if (!row.external_id || fetchedExternalIds.has(row.external_id)) return false;
  if (row.date < opts.windowStart) return false;
  // Older than 3 days: date <= today - 4.
  const cutoff = new Date(new Date(`${opts.today}T00:00:00Z`).getTime() - 4 * 86400000)
    .toISOString().slice(0, 10);
  return row.date <= cutoff;
}

// --- Webhook signature (Teller-Signature: t=<unix>,v1=<hex>[,v1=...]) ---
// HMAC-SHA256 hex over `${t}.${rawBody}` with the dashboard signing
// secret. Multiple v1 values appear during secret rotation; any one
// matching verifies. Timestamps older than 3 minutes are rejected
// (Teller's replay guidance); a timestamp far in the future is
// rejected on the same bound.
export function parseTellerSignatureHeader(header: string): { t: string; v1: string[] } {
  let t = '';
  const v1: string[] = [];
  for (const part of String(header ?? '').split(',')) {
    const eq = part.indexOf('=');
    if (eq < 0) continue;
    const k = part.slice(0, eq).trim();
    const v = part.slice(eq + 1).trim();
    if (k === 't') t = v;
    else if (k === 'v1' && v) v1.push(v);
  }
  return { t, v1 };
}

export async function verifyTellerWebhookSignature(
  secret: string,
  header: string,
  rawBody: string,
  nowSec: number,
): Promise<{ ok: boolean; reason: string }> {
  if (!secret) return { ok: false, reason: 'no-secret' };
  const { t, v1 } = parseTellerSignatureHeader(header);
  const ts = Number(t);
  if (!t || !Number.isFinite(ts) || !v1.length) return { ok: false, reason: 'malformed-header' };
  if (Math.abs(nowSec - ts) > 180) return { ok: false, reason: 'stale-timestamp' };
  const expected = await hmacSha256Hex(secret, `${t}.${rawBody}`);
  for (const sig of v1) {
    if (timingSafeEqualHex(expected, sig.toLowerCase())) return { ok: true, reason: 'ok' };
  }
  return { ok: false, reason: 'bad-signature' };
}

// --- Enrollment signature (Connect onSuccess) ---
// Ed25519 over `nonce.accessToken.userId.enrollmentId.environment`,
// verified with the dashboard Token Signing Key. Teller's docs add
// "with a SHA-256 digest", which is ambiguous between signing the
// message and signing its SHA-256 digest; both are tried (either
// verifying is proof Teller signed these exact values — trying the
// second form does not weaken the check). Key and signature
// encodings are likewise undocumented, so the common forms are
// accepted: PEM SPKI, base64/base64url raw 32-byte key or SPKI,
// hex; signatures base64/base64url/hex. At least one signature in
// the list must verify (key rotation).

function b64ToBytes(s: string): Uint8Array | null {
  try {
    const b64 = s.replace(/-/g, '+').replace(/_/g, '/')
      .padEnd(Math.ceil(s.length / 4) * 4, '=');
    return Uint8Array.from(atob(b64), (c) => c.charCodeAt(0));
  } catch {
    return null;
  }
}

function hexToBytes(s: string): Uint8Array | null {
  if (!/^[0-9a-fA-F]+$/.test(s) || s.length % 2 !== 0) return null;
  const out = new Uint8Array(s.length / 2);
  for (let i = 0; i < out.length; i++) out[i] = parseInt(s.slice(i * 2, i * 2 + 2), 16);
  return out;
}

function decodeFlexible(s: string): Uint8Array | null {
  const trimmed = String(s ?? '').trim();
  if (!trimmed) return null;
  if (/^[0-9a-fA-F]{64}$/.test(trimmed) || /^[0-9a-fA-F]{128}$/.test(trimmed)) {
    return hexToBytes(trimmed);
  }
  return b64ToBytes(trimmed.replace(/\s+/g, ''));
}

async function importEd25519Key(keyMaterial: string): Promise<CryptoKey | null> {
  const pem = /-----BEGIN [^-]+-----([\s\S]+?)-----END [^-]+-----/.exec(keyMaterial);
  const bytes = pem ? b64ToBytes(pem[1].replace(/\s+/g, '')) : decodeFlexible(keyMaterial);
  if (!bytes) return null;
  // Raw 32-byte public key.
  if (bytes.length === 32) {
    try {
      return await crypto.subtle.importKey('raw', bytes, { name: 'Ed25519' }, false, ['verify']);
    } catch { /* fall through to SPKI */ }
  }
  try {
    return await crypto.subtle.importKey('spki', bytes, { name: 'Ed25519' }, false, ['verify']);
  } catch {
    return null;
  }
}

export async function verifyEnrollmentSignatures(opts: {
  signatures: string[];
  publicKey: string;
  nonce: string;
  accessToken: string;
  userId: string;
  enrollmentId: string;
  environment: string;
}): Promise<boolean> {
  const key = await importEd25519Key(opts.publicKey);
  if (!key) return false;
  const message = [opts.nonce, opts.accessToken, opts.userId, opts.enrollmentId, opts.environment]
    .join('.');
  const messageBytes = new TextEncoder().encode(message);
  const digestBytes = new Uint8Array(await crypto.subtle.digest('SHA-256', messageBytes));
  for (const sig of opts.signatures ?? []) {
    const sigBytes = decodeFlexible(String(sig ?? ''));
    if (!sigBytes || sigBytes.length !== 64) continue;
    for (const data of [messageBytes, digestBytes]) {
      try {
        if (await crypto.subtle.verify({ name: 'Ed25519' }, key, sigBytes, data)) return true;
      } catch { /* malformed signature bytes: try the next */ }
    }
  }
  return false;
}
