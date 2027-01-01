# Teller bank connections — server setup

Status: **built, not deployed, not live.** No Teller account exists
yet; every `teller-*` function answers `503 "Teller is not set up
yet"` until the secrets below are set. Nothing here touches the
live household. Plaid keeps working exactly as before; Teller is a
second provider an admin can connect per household (admin-only,
`households.plaid_approved` gate, same as Plaid).

Products: **transactions only.** Never enable verify / identity /
balance — they cost money and pull account numbers / holder data
STAGE does not need.

## Owner signup steps (exact)

1. Go to **teller.io** and create a developer account (sign up with
   the email you want owning the application; this is a business
   account, not a personal bank login).
2. In the Teller Dashboard, create an **application** (name it
   STAGE). The dashboard shows:
   - **Application ID** (`app_...`) — goes in secret
     `TELLER_APPLICATION_ID`.
   - **Token Signing Key** (public key for enrollment signatures) —
     goes in secret `TELLER_SIGNING_PUBLIC_KEY`. Required before
     development/production; optional in sandbox.
3. Download the application's **client certificate + private key**
   from the dashboard (Application Settings). API calls in
   development and production require this certificate (mTLS);
   sandbox does not. The PEM contents go in secrets
   `TELLER_CERT_PEM` and `TELLER_KEY_PEM` (paste the whole PEM,
   including the `BEGIN`/`END` lines; literal `\n` escapes are also
   accepted). Never commit these files or paste them in chat.
4. In Application Settings, add the **webhook URL**:
   `https://tnkhvdkmwmwiogiienee.supabase.co/functions/v1/teller-webhook`
   Then copy the webhook **signing secret** into secret
   `TELLER_WEBHOOK_SECRET`. Use the dashboard's test webhook
   (`webhook.test`) after deploy to prove delivery.
5. Set the Edge Function secrets in the Supabase dashboard
   (Project → Edge Functions → Secrets). Names only — values come
   from the steps above, never from this repo:
   - `TELLER_APPLICATION_ID`
   - `TELLER_ENVIRONMENT` — `sandbox` first, then `development`,
     later `production`.
   - `TELLER_SIGNING_PUBLIC_KEY`
   - `TELLER_WEBHOOK_SECRET`
   - `TELLER_CERT_PEM`
   - `TELLER_KEY_PEM`
   - `TELLER_TOKEN_KEY` — optional; if unset, tokens encrypt with
     the existing `PLAID_TOKEN_KEY`. If you set a separate key,
     set it **before** the first real enrollment and never change
     it afterwards (stored tokens would become unreadable).
6. Apply `supabase/teller.sql` in the Supabase SQL editor.
   **First check** `select plaid_approved from households limit 1;`
   — the file creates that column (default `false`) only if it is
   missing, and if it was missing, bank linking stays off for every
   household until you set `plaid_approved = true` for the approved
   ones.
7. Deploy the five functions via the Supabase CLI / GitHub
   integration (`supabase/config.toml` already declares them).
   Do **not** paste them into the dashboard editor — they import
   `supabase/functions/_shared/`, which the editor does not have.

## Environments

- **sandbox** — simulated banks, free, unlimited. No certificate
  needed. Test credentials in Teller Connect: username `username`,
  password `password` (username `otp` / password `password` tests
  the MFA flow). Prove the whole flow here first, including the
  first-sync sign check below.
- **development** — real banks, real data, **100 enrollments free**
  (the limit counts total enrollments ever created, deleting does
  not restore it). Certificate required. Enrollments do not carry
  over to production.
- **production** — live. Requires Teller's business verification
  (KYB) and a paid plan (transactions are billed per enrollment
  per month). Do not start KYB until development proves Amex works
  (below).

## Amex is unproven

Whether Teller can connect **American Express** accounts (the
household's main cards) is **not proven** — institution coverage
varies and Amex has historically been restrictive with aggregators.
Prove it in development with one real enrollment before relying on
Teller for anything, and keep Plaid connected until then. If the
same account is connected through both Plaid and Teller,
`teller-exchange` returns a `duplicate_warning` and the sync's
count-matching dedupe avoids double-counting (see
`_shared/teller.ts`), but one provider per account is the clean
steady state.

## First-sync proof (required, sandbox then development)

Teller's docs do not state the amount sign convention. The server
maps it account-centrically (credit/loan: positive = purchase;
depository: negative = money out) into STAGE's charges-positive
sign — see `_shared/teller.ts`. On the first sandbox sync, check
one known purchase and one known deposit/payment on each account
type against the app before connecting anything real. If a sign is
backwards, fix `tellerAmountToStageCents` and its tests; do not
hand-edit transactions.

## API contract (iOS builds to this)

All POST, JSON, caller JWT unless noted. Errors are plain wording.

- `teller-connect-config {household_id}` (admin, gate) →
  `{application_id, environment, nonce}`. Open Teller Connect with
  `products: ["transactions"]` and this nonce.
- `teller-exchange {household_id, access_token, enrollment_id,
  user_id, institution_name, nonce, signatures[]}` (admin, gate) →
  `{connected: true, enrollment_id, already_connected?,
  duplicate_warning?}`. Send the `onSuccess` enrollment fields
  verbatim (`accessToken`, `enrollment.id`, `user.id`,
  `enrollment.institution.name`, `signatures`) plus the nonce from
  connect-config. The nonce is single-use, 30 minutes.
- `teller-sync {household_id}` (member, or service bearer) →
  counts `{added, updated, claimed_email,
  skipped_plaid_duplicate, skipped, skipped_by_reason,
  reversed_disappeared, enrollments, enrollments_synced,
  duplicate_enrollments_skipped, disconnected_enrollments,
  failed_enrollments, truncated}` or `{sync_skipped:
  "already_running"}`.
- `teller-disconnect {household_id, enrollment_id}` (admin) →
  `{disconnected: true, enrollment_id}`. Revokes at Teller, keeps
  transactions.
- `teller-webhook` — Teller only, signature-verified; no client
  calls.
- Client reads: `teller_enrollments_public` view (no token column)
  and `teller_accounts` (member read), mirroring
  `plaid_items_public` / `plaid_accounts`.

## Sync behaviour notes

- Initial pull 90 days; later pulls overlap 10 days before the
  last successful sync; rows before 2026-11-01 are skipped (same
  floor as Plaid). Pagination `count=500` + `from_id`, capped at
  20 pages/account with `truncated: true` reported, never silent.
- Pending → `provisional`, posted → `verified`; same transaction id
  updates in place (pending date preserved on posting). A pending
  row that vanishes from a complete fetch and is over 3 days old is
  reversed via `exclude_transaction`, never deleted.
- Email alerts fold into the Teller bank row by exact hash /
  suffix-0000 claim (bank canonical). The similar-name 2-day
  Bank+Email auto-merge RPC still requires `source='plaid'`, so
  that one path does not cover Teller rows yet; lookalikes still
  flag for Review.
- An enrollment Teller reports disconnected (API error
  `enrollment.disconnected*` or the webhook) is marked
  `disconnected` with the reason; repair is Teller Connect in
  update mode with the same `enrollmentId`, then `teller-exchange`
  again (idempotent).
