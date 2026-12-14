// plaid-sync forced refresh tests (Dec 14, 2026)
// Run with: node --test test/plaid-force-refresh.test.mjs
// Owner report: a Zelle visible at the bank for over an hour never
// appeared after pressing Sync — /transactions/sync only re-reads
// what Plaid already extracted. An explicit manual Sync now sends
// force_refresh, and plaid-sync calls /transactions/refresh first;
// the SYNC_UPDATES_AVAILABLE webhook re-syncs when extraction
// lands. Source assertions only (index.ts calls Deno.serve).

import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';

const read = (p) => readFileSync(new URL(p, import.meta.url), 'utf8');
const plaidSync = read('../supabase/functions/plaid-sync/index.ts');
const webhook = read('../supabase/functions/plaid-webhook/index.ts');

test('force_refresh only honoured on member calls, never server/cron', () => {
  assert.match(plaidSync, /const forceRefresh = body\.force_refresh === true && !isServerCall;/);
});

test('manual sync calls /transactions/refresh before /transactions/sync', () => {
  const refreshAt = plaidSync.indexOf("'/transactions/refresh'");
  const syncAt = plaidSync.indexOf("'/transactions/sync'");
  assert.ok(refreshAt > 0, 'refresh call present');
  assert.ok(syncAt > refreshAt, 'refresh precedes sync');
  assert.match(plaidSync, /if \(forceRefresh\) \{/);
});

test('refresh refusal never fails the sync, and is reported', () => {
  assert.match(plaidSync, /refreshErrors\.push/);
  assert.match(plaidSync, /refresh_requested: refreshRequested/);
});

test('webhook re-syncs on SYNC_UPDATES_AVAILABLE (extraction backstop)', () => {
  assert.match(webhook, /SYNC_UPDATES_AVAILABLE/);
  assert.match(webhook, /functions\/v1\/plaid-sync/);
});
