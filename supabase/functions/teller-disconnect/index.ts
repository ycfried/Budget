// teller-disconnect — revokes a Teller enrollment.
// Request: { household_id, enrollment_id }. Admin-only. Deliberately
// NOT behind the plaid_approved gate: revoking access must always
// work. Calls DELETE https://api.teller.io/accounts with the
// enrollment's token (revokes the whole enrollment at Teller), then
// marks the row disconnected. Transactions and account rows are
// kept. If Teller refuses for a reason other than the enrollment
// already being gone (404), the row is NOT marked and the admin can
// retry (502) — same semantics as plaid-disconnect. Already
// disconnected is idempotent success.

import {
  corsHeaders,
  decryptToken,
  json,
  NOT_SET_UP_ERROR,
  requireHouseholdRole,
  serviceClient,
  tellerEnvironment,
  TellerApiError,
  tellerFetch,
  TellerNotConfigured,
  tokenKey,
} from '../_shared/teller-server.ts';
import { isTellerEnvironment } from '../_shared/teller.ts';

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders });
  try {
    const body = await req.json().catch(() => ({}));
    const householdId = String(body.household_id ?? '');
    const enrollmentId = String(body.enrollment_id ?? '');
    if (!householdId || !enrollmentId) {
      return json({ error: 'household_id and enrollment_id required' }, 400);
    }
    const auth = await requireHouseholdRole(req, householdId, 'admin');
    if ('error' in auth) return auth.error;
    const admin = serviceClient();
    if (!admin) return json({ error: NOT_SET_UP_ERROR }, 503);

    const { data: enrollment } = await admin.from('teller_enrollments')
      .select('enrollment_id, status, environment, access_token_encrypted')
      .eq('household_id', householdId).eq('enrollment_id', enrollmentId).maybeSingle();
    if (!enrollment) return json({ error: 'bank connection not found' }, 404);
    if (enrollment.status === 'disconnected') {
      return json({ disconnected: true, enrollment_id: enrollmentId, already_disconnected: true });
    }

    const key = tokenKey();
    const env = isTellerEnvironment(enrollment.environment)
      ? enrollment.environment : tellerEnvironment();
    if (!key || !env) return json({ error: NOT_SET_UP_ERROR }, 503);

    let accessToken: string | null = null;
    try {
      accessToken = await decryptToken(key, enrollment.access_token_encrypted);
    } catch {
      accessToken = null; // unreadable token: still mark locally below
    }
    if (accessToken) {
      try {
        await tellerFetch(env, accessToken, '/accounts', { method: 'DELETE' });
      } catch (e) {
        if (e instanceof TellerNotConfigured) return json({ error: NOT_SET_UP_ERROR }, 503);
        // 404 = enrollment already gone at Teller: idempotent.
        if (!(e instanceof TellerApiError && e.status === 404)) {
          console.error('teller-disconnect: revoke failed:', (e as Error)?.message ?? e);
          return json({ error: 'could not disconnect bank — please try again' }, 502);
        }
      }
    }

    const { error } = await admin.from('teller_enrollments')
      .update({
        status: 'disconnected',
        disconnected_at: new Date().toISOString(),
        disconnected_reason: 'disconnected.by_admin',
        updated_at: new Date().toISOString(),
      })
      .eq('household_id', householdId).eq('enrollment_id', enrollmentId);
    if (error) return json({ error: 'could not mark disconnected' }, 500);
    return json({ disconnected: true, enrollment_id: enrollmentId });
  } catch (e) {
    console.error('teller-disconnect failed:', (e as Error)?.message ?? e);
    return json({ error: 'could not disconnect bank' }, 500);
  }
});
