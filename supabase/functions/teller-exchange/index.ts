// teller-exchange — stores a Teller Connect enrollment.
// Request: { household_id, access_token, enrollment_id, user_id,
//            institution_name, nonce, signatures[] }
// Admin-only + households.plaid_approved gate. The nonce must be
// one teller-connect-config issued for this household, unexpired
// and unused (consumed here). When TELLER_SIGNING_PUBLIC_KEY is set
// the Ed25519 enrollment signature must verify; in development/
// production the key is REQUIRED (503 without it) — sandbox may run
// without one while the owner is still setting up.
// The access token is AES-GCM-encrypted (TELLER_TOKEN_KEY, fallback
// PLAID_TOKEN_KEY) and never returned. Re-exchanging the same
// enrollment_id is idempotent (repair flow): the row reactivates
// with the fresh token. Response: { connected: true, enrollment_id,
// already_connected?, duplicate_warning? } — duplicate_warning is
// set when the same institution + account last-fours are already
// connected via Plaid or another Teller enrollment, so the app can
// warn instead of silently double-counting (sync also dedupes).

import {
  BANK_GATE_ERROR,
  corsHeaders,
  encryptToken,
  householdBankApproved,
  json,
  normInstitution,
  NOT_SET_UP_ERROR,
  requireHouseholdRole,
  serviceClient,
  tellerEnvironment,
  tellerFetch,
  tokenKey,
  upsertTellerAccounts,
} from '../_shared/teller-server.ts';
import { sha256Hex } from '../_shared/canonical.ts';
import { verifyEnrollmentSignatures, type TellerAccountLike } from '../_shared/teller.ts';

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders });
  try {
    const body = await req.json().catch(() => ({}));
    const householdId = String(body.household_id ?? '');
    const accessToken = String(body.access_token ?? '');
    const enrollmentId = String(body.enrollment_id ?? '');
    const userId = String(body.user_id ?? '');
    const institutionName = body.institution_name ? String(body.institution_name) : null;
    const nonce = String(body.nonce ?? '');
    const signatures = Array.isArray(body.signatures)
      ? body.signatures.map((s: unknown) => String(s)) : [];
    if (!householdId || !accessToken || !enrollmentId || !userId || !nonce) {
      return json({ error: 'household_id, access_token, enrollment_id, user_id and nonce required' }, 400);
    }
    const auth = await requireHouseholdRole(req, householdId, 'admin');
    if ('error' in auth) return auth.error;
    const admin = serviceClient();
    if (!admin) return json({ error: NOT_SET_UP_ERROR }, 503);
    if (!await householdBankApproved(admin, householdId)) {
      return json({ error: BANK_GATE_ERROR }, 403);
    }
    const environment = tellerEnvironment();
    const key = tokenKey();
    if (!environment || !key) return json({ error: NOT_SET_UP_ERROR }, 503);

    // Signature verification (before consuming the nonce, so a bad
    // signature does not burn a legitimate session's nonce... the
    // nonce is still single-use: it is consumed below on success,
    // and expires in 30 minutes either way).
    const signingKey = Deno.env.get('TELLER_SIGNING_PUBLIC_KEY');
    if (environment !== 'sandbox' && !signingKey) {
      return json({ error: NOT_SET_UP_ERROR }, 503);
    }
    if (signingKey) {
      const ok = await verifyEnrollmentSignatures({
        signatures,
        publicKey: signingKey,
        nonce,
        accessToken,
        userId,
        enrollmentId,
        environment,
      });
      if (!ok) return json({ error: 'bank connection could not be verified' }, 401);
    }

    // Consume the nonce: must exist for this household, be
    // unexpired, and not have been used. The update is the claim —
    // a replay finds used_at already set and is refused.
    const nonceHash = await sha256Hex(nonce);
    const { data: nonceRow } = await admin.from('teller_connect_nonces')
      .select('id, expires_at, used_at')
      .eq('household_id', householdId).eq('nonce_hash', nonceHash).maybeSingle();
    if (!nonceRow || nonceRow.used_at ||
        new Date(nonceRow.expires_at).getTime() < Date.now()) {
      return json({ error: 'bank connection session expired — please try again' }, 401);
    }
    const { data: claimed } = await admin.from('teller_connect_nonces')
      .update({ used_at: new Date().toISOString() })
      .eq('id', nonceRow.id).is('used_at', null).select('id').maybeSingle();
    if (!claimed) {
      return json({ error: 'bank connection session expired — please try again' }, 401);
    }

    const { data: existing } = await admin.from('teller_enrollments')
      .select('enrollment_id, status')
      .eq('household_id', householdId).eq('enrollment_id', enrollmentId).maybeSingle();
    const encrypted = await encryptToken(key, accessToken);
    const { error: upsertError } = await admin.from('teller_enrollments').upsert({
      household_id: householdId,
      enrollment_id: enrollmentId,
      institution_name: institutionName,
      user_id: userId,
      access_token_encrypted: encrypted,
      status: 'active',
      environment,
      disconnected_at: null,
      disconnected_reason: null,
      updated_at: new Date().toISOString(),
    }, { onConflict: 'household_id,enrollment_id' });
    if (upsertError) {
      console.error('teller-exchange: could not store enrollment:', upsertError.message);
      return json({ error: 'could not store bank connection' }, 500);
    }

    // Best-effort account fetch: seeds teller_accounts and powers
    // the duplicate warning. A failure here (e.g. certificate not
    // yet set) does not undo the connection — sync surfaces it.
    let duplicateWarning: string | null = null;
    try {
      const accounts = await tellerFetch(environment, accessToken, '/accounts') as TellerAccountLike[];
      const accountList = Array.isArray(accounts) ? accounts : [];
      await upsertTellerAccounts(admin, householdId, enrollmentId, accountList);
      if (!institutionName) {
        const fromAccounts = accountList.find((a) => a.institution?.name)?.institution?.name;
        if (fromAccounts) {
          await admin.from('teller_enrollments')
            .update({ institution_name: String(fromAccounts) })
            .eq('household_id', householdId).eq('enrollment_id', enrollmentId);
        }
      }
      duplicateWarning = await duplicateWarningFor(
        admin, householdId, enrollmentId, institutionName, accountList);
    } catch (e) {
      console.warn('teller-exchange: account fetch failed (connected anyway):',
        (e as Error)?.message ?? e);
    }

    return json({
      connected: true,
      enrollment_id: enrollmentId,
      ...(existing ? { already_connected: true } : {}),
      ...(duplicateWarning ? { duplicate_warning: duplicateWarning } : {}),
    });
  } catch (e) {
    console.error('teller-exchange failed:', (e as Error)?.message ?? e);
    return json({ error: 'could not complete bank connection' }, 500);
  }
});

// Warn (never block) when these accounts look already connected:
// same institution and a shared last-four on an active Plaid item
// or another active Teller enrollment. Last-four alone is not
// identity, so this is a warning for the admin, and the sync's
// count-matching dedupe is the backstop.
async function duplicateWarningFor(
  // deno-lint-ignore no-explicit-any
  admin: any,
  householdId: string,
  enrollmentId: string,
  institutionName: string | null,
  accounts: TellerAccountLike[],
): Promise<string | null> {
  const inst = normInstitution(institutionName ??
    accounts.find((a) => a.institution?.name)?.institution?.name);
  const lastFours = new Set(accounts.map((a) => String(a.last_four ?? '')).filter(Boolean));
  if (!inst || !lastFours.size) return null;
  try {
    const { data: plaidItems } = await admin.from('plaid_items')
      .select('plaid_item_id, institution_name, status').eq('household_id', householdId);
    const activePlaid = (plaidItems ?? []).filter((i: { status?: string }) =>
      (i.status ?? 'active') !== 'disconnected');
    if (activePlaid.some((i: { institution_name?: string }) =>
      normInstitution(i.institution_name) === inst)) {
      const { data: plaidAccounts } = await admin.from('plaid_accounts')
        .select('mask, disconnected_at').eq('household_id', householdId);
      const overlap = (plaidAccounts ?? []).some((a: { mask?: string; disconnected_at?: string }) =>
        !a.disconnected_at && a.mask && lastFours.has(String(a.mask)));
      if (overlap) {
        return 'This bank account also looks connected through Plaid. ' +
          'STAGE will avoid counting purchases twice, but keeping one connection is cleaner.';
      }
    }
    const { data: others } = await admin.from('teller_enrollments')
      .select('enrollment_id, institution_name, status').eq('household_id', householdId);
    const otherSameInst = (others ?? []).filter((e: { enrollment_id: string; institution_name?: string; status?: string }) =>
      e.enrollment_id !== enrollmentId &&
      (e.status ?? 'active') !== 'disconnected' &&
      normInstitution(e.institution_name) === inst);
    if (otherSameInst.length) {
      const { data: otherAccounts } = await admin.from('teller_accounts')
        .select('enrollment_id, last_four').eq('household_id', householdId);
      const overlap = (otherAccounts ?? []).some((a: { enrollment_id: string; last_four?: string }) =>
        otherSameInst.some((e: { enrollment_id: string }) => e.enrollment_id === a.enrollment_id) &&
        a.last_four && lastFours.has(String(a.last_four)));
      if (overlap) {
        return 'This bank account also looks connected through another Teller connection. ' +
          'Only the older connection will sync.';
      }
    }
  } catch (e) {
    console.warn('teller-exchange: duplicate check failed open:', (e as Error)?.message ?? e);
  }
  return null;
}
