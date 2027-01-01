// teller-connect-config — hands the app what Teller Connect needs
// to open: { application_id, environment, nonce }.
// Admin-only + households.plaid_approved gate (invite-only bank
// gate). The nonce is generated server-side, stored hashed with a
// 30-minute expiry, and consumed exactly once by teller-exchange —
// that is what makes the enrollment signature a proof of THIS
// session rather than a reusable token bundle.
// 503 { error: 'Teller is not set up yet' } until the owner creates
// the Teller application and sets the secrets (docs/TELLER.md).
// Products are the client's choice at Connect setup; the contract
// is transactions ONLY (no verify/identity/balance — cost/privacy).

import {
  BANK_GATE_ERROR,
  corsHeaders,
  householdBankApproved,
  json,
  NOT_SET_UP_ERROR,
  requireHouseholdRole,
  serviceClient,
  tellerEnvironment,
} from '../_shared/teller-server.ts';
import { sha256Hex } from '../_shared/canonical.ts';

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders });
  try {
    const body = await req.json().catch(() => ({}));
    const householdId = String(body.household_id ?? '');
    if (!householdId) return json({ error: 'household_id required' }, 400);
    const auth = await requireHouseholdRole(req, householdId, 'admin');
    if ('error' in auth) return auth.error;
    const admin = serviceClient();
    if (!admin) return json({ error: NOT_SET_UP_ERROR }, 503);
    if (!await householdBankApproved(admin, householdId)) {
      return json({ error: BANK_GATE_ERROR }, 403);
    }
    const applicationId = Deno.env.get('TELLER_APPLICATION_ID');
    const environment = tellerEnvironment();
    if (!applicationId || !environment) return json({ error: NOT_SET_UP_ERROR }, 503);

    const nonceBytes = crypto.getRandomValues(new Uint8Array(32));
    // Best-effort prune so the nonce table stays tiny.
    await admin.from('teller_connect_nonces').delete()
      .eq('household_id', householdId).lt('expires_at', new Date().toISOString());
    const nonce = [...nonceBytes].map((b) => b.toString(16).padStart(2, '0')).join('');
    const { error } = await admin.from('teller_connect_nonces').insert({
      household_id: householdId,
      nonce_hash: await sha256Hex(nonce),
      expires_at: new Date(Date.now() + 30 * 60 * 1000).toISOString(),
    });
    if (error) {
      // SQL not applied yet (supabase/teller.sql): fail closed plain.
      console.error('teller-connect-config: nonce store failed:', error.message);
      return json({ error: NOT_SET_UP_ERROR }, 503);
    }
    return json({ application_id: applicationId, environment, nonce });
  } catch (e) {
    console.error('teller-connect-config failed:', (e as Error)?.message ?? e);
    return json({ error: 'could not start bank connection' }, 500);
  }
});
