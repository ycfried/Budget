// teller-sync — pulls Teller transactions into the canonical
// transactions table (see _shared/teller-server.ts syncTellerHousehold
// for the dedupe algorithm). Auth: a household MEMBER's JWT (manual
// sync, like plaid-sync) or the service-key bearer (webhook/cron).
// households.plaid_approved gate applies to both paths.
// Response: counts { added, updated, claimed_email,
// skipped_plaid_duplicate, skipped, skipped_by_reason,
// reversed_disappeared, enrollments, enrollments_synced,
// duplicate_enrollments_skipped, disconnected_enrollments,
// failed_enrollments, truncated } or { sync_skipped } when another
// household sync holds the lock. 502 only when every active
// enrollment failed; partial success is a 200 with the failures
// named. 503 plain wording when Teller is not set up.

import {
  BANK_GATE_ERROR,
  corsHeaders,
  householdBankApproved,
  isServiceBearer,
  json,
  NOT_SET_UP_ERROR,
  requireHouseholdRole,
  serviceClient,
  syncTellerHousehold,
  TellerNotConfigured,
} from '../_shared/teller-server.ts';

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders });
  try {
    const body = await req.json().catch(() => ({}));
    const householdId = String(body.household_id ?? '');
    if (!householdId) return json({ error: 'household_id required' }, 400);
    if (!isServiceBearer(req)) {
      const auth = await requireHouseholdRole(req, householdId, 'member');
      if ('error' in auth) return auth.error;
    }
    const admin = serviceClient();
    if (!admin) return json({ error: NOT_SET_UP_ERROR }, 503);
    if (!await householdBankApproved(admin, householdId)) {
      return json({ error: BANK_GATE_ERROR }, 403);
    }
    const result = await syncTellerHousehold(admin, householdId);
    if ('sync_skipped' in result) return json(result);
    if (result.enrollments > 0 && result.enrollments_synced === 0 &&
        result.duplicate_enrollments_skipped.length === 0 &&
        result.disconnected_enrollments.length === 0) {
      return json({ error: 'bank sync failed', ...result }, 502);
    }
    return json(result);
  } catch (e) {
    if (e instanceof TellerNotConfigured) return json({ error: NOT_SET_UP_ERROR }, 503);
    console.error('teller-sync failed:', (e as Error)?.message ?? e);
    return json({ error: 'bank sync failed' }, 500);
  }
});
