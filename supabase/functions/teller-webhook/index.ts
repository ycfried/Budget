// teller-webhook — receives Teller webhook events.
// verify_jwt=false (config.toml): Teller sends no Supabase JWT.
// Authenticity is the Teller-Signature header: HMAC-SHA256 over
// `${timestamp}.${rawBody}` with TELLER_WEBHOOK_SECRET, timestamps
// older than 3 minutes rejected (see verifyTellerWebhookSignature).
// No secret configured -> 503, never accept unsigned events.
//   enrollment.disconnected  -> mark the enrollment disconnected
//                               (idempotent; unknown enrollment is
//                               acknowledged and ignored).
//   transactions.processed   -> sync that enrollment's household
//                               (gate-checked; sync is idempotent,
//                               and the household lock turns a
//                               concurrent run into a skip).
//                               The payload carries transactions[]
//                               with account_id and may not carry
//                               enrollment_id, so the household is
//                               resolved either way.
//   webhook.test / other     -> acknowledged, ignored.

import {
  householdBankApproved,
  serviceClient,
  syncTellerHousehold,
  TellerNotConfigured,
} from '../_shared/teller-server.ts';
import { verifyTellerWebhookSignature } from '../_shared/teller.ts';

function reply(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { 'Content-Type': 'application/json' },
  });
}

Deno.serve(async (req) => {
  if (req.method !== 'POST') return reply({ error: 'method not allowed' }, 405);
  const raw = await req.text();
  const secret = Deno.env.get('TELLER_WEBHOOK_SECRET');
  if (!secret) return reply({ error: 'Teller is not set up yet' }, 503);
  const verdict = await verifyTellerWebhookSignature(
    secret,
    req.headers.get('teller-signature') ?? '',
    raw,
    Math.floor(Date.now() / 1000),
  );
  if (!verdict.ok) {
    console.warn('teller-webhook: signature rejected:', verdict.reason);
    return reply({ error: 'verification failed' }, 401);
  }
  let body: { type?: string; payload?: Record<string, unknown> };
  try {
    body = JSON.parse(raw);
  } catch {
    return reply({ error: 'invalid json' }, 400);
  }
  const type = String(body.type ?? '');
  const payload = body.payload ?? {};
  const admin = serviceClient();
  if (!admin) return reply({ error: 'Teller is not set up yet' }, 503);

  try {
    if (type === 'enrollment.disconnected') {
      const enrollmentId = String(payload.enrollment_id ?? '');
      if (!enrollmentId) return reply({ ignored: true, type });
      const { data: rows } = await admin.from('teller_enrollments')
        .update({
          status: 'disconnected',
          disconnected_at: new Date().toISOString(),
          disconnected_reason: String(payload.reason ?? 'disconnected'),
          updated_at: new Date().toISOString(),
        })
        .eq('enrollment_id', enrollmentId)
        .neq('status', 'disconnected')
        .select('household_id');
      return reply({ recorded: true, type, marked: (rows ?? []).length });
    }

    if (type === 'transactions.processed') {
      // Resolve household + enrollment from enrollment_id when
      // present, else from a transaction's account_id.
      let householdId: string | null = null;
      let enrollmentId: string | null = payload.enrollment_id
        ? String(payload.enrollment_id) : null;
      if (enrollmentId) {
        const { data } = await admin.from('teller_enrollments')
          .select('household_id').eq('enrollment_id', enrollmentId).maybeSingle();
        householdId = data?.household_id ?? null;
      }
      if (!householdId) {
        const txs = Array.isArray(payload.transactions) ? payload.transactions : [];
        const accountId = txs.length
          ? String((txs[0] as Record<string, unknown>)?.account_id ?? '') : '';
        if (accountId) {
          const { data } = await admin.from('teller_accounts')
            .select('household_id, enrollment_id').eq('account_id', accountId).maybeSingle();
          householdId = data?.household_id ?? null;
          enrollmentId = data?.enrollment_id ?? enrollmentId;
        }
      }
      if (!householdId) return reply({ ignored: true, type, reason: 'unknown enrollment' });
      if (!await householdBankApproved(admin, householdId)) {
        return reply({ ignored: true, type, reason: 'household not approved' });
      }
      // Sync the whole household (not just this enrollment) so the
      // disappeared-pending guards see a complete fetch; the lock
      // makes concurrent webhook/manual runs safe. A sync failure
      // still 200s: the next webhook, manual sync, or cron recovers,
      // and a non-200 would only make Teller retry into the lock.
      try {
        const result = await syncTellerHousehold(admin, householdId);
        return reply({ recorded: true, type, sync: result });
      } catch (e) {
        if (e instanceof TellerNotConfigured) {
          return reply({ recorded: true, type, sync_error: 'not set up' });
        }
        console.error('teller-webhook: sync failed:', (e as Error)?.message ?? e);
        return reply({ recorded: true, type, sync_error: 'sync failed' });
      }
    }

    return reply({ ignored: true, type });
  } catch (e) {
    console.error('teller-webhook failed:', (e as Error)?.message ?? e);
    return reply({ error: 'could not record event' }, 500);
  }
});
