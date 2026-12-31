# STAGE paid household creation — design (owner, Dec 30, 2026)

Decision: app download is free. Creating a household costs a
**$20 one-time in-app purchase** (non-consumable, not a
subscription). Joining an existing household by invite code is
free. An owner-generated promo code bypasses payment. Existing
households are grandfathered (`households.plaid_approved = true`,
set by `supabase/invite-only-gate-dec30.sql`).

Until this ships, the invite-only gate is live: creation requires
an owner approval row in `household_creation_approvals` (exact
email, single-use, 30-day expiry), and Plaid link/exchange/sync
refuse unapproved households.

## Data model (next build)

```sql
create table public.household_creation_entitlements (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  source text not null check (source in ('iap','promo','owner_approval')),
  product_id text,                    -- iap only
  transaction_id text unique,         -- iap only, idempotency key
  original_transaction_id text,       -- iap only, restore/refund key
  promo_code_id uuid references public.promo_codes(id),
  status text not null default 'available'
    check (status in ('available','consumed','revoked','refunded')),
  consumed_household_id uuid references public.households(id),
  created_at timestamptz not null default now(),
  consumed_at timestamptz
);
create unique index one_available_entitlement_per_user
  on public.household_creation_entitlements(user_id)
  where status = 'available';

create table public.promo_codes (
  id uuid primary key default gen_random_uuid(),
  code_hash text not null unique,     -- sha256 of normalized code; never store plaintext
  max_uses integer not null default 1 check (max_uses > 0),
  uses integer not null default 0,
  expires_at timestamptz,
  disabled_at timestamptz,
  note text,                          -- who it was given to
  created_by uuid,
  created_at timestamptz not null default now()
);
-- RLS on, no client grants on either table (same as
-- household_creation_approvals). Only SECURITY DEFINER RPCs and
-- service-role Edge Functions touch them.
```

## Flow

1. App (next build): Create Household screen shows "$20 one-time"
   + Buy button + "Have a promo code?" field. Join stays free.
2. Purchase: StoreKit 2 non-consumable
   `com.onbudget.ios.create_household`. On success the app sends
   the signed transaction (JWS) to a new Edge Function
   `verify-household-purchase`, which verifies the Apple
   certificate chain, bundle id, product id, and transaction id
   server-side, then inserts an `iap` entitlement idempotently
   (`transaction_id` unique — replay/restore is a no-op).
3. Promo: app sends the code to `create_household` (new optional
   parameter with a default, so build 164's `p_name`-only call
   keeps working and still hits the invite-only refusal). Server
   hashes, checks expiry/disabled/uses, increments atomically.
4. `create_household` consumes exactly one available entitlement
   (iap/promo/owner_approval) in the same transaction as the
   household insert. No entitlement = plain refusal:
   "Creating a household costs $20 (one-time), or enter a promo
   code. Joining a household is free."
5. Restore Purchases button (Apple requires it for
   non-consumables): re-sends transactions to the verify function;
   an already-consumed entitlement reports the existing household
   instead of granting a second creation.
6. Refunds/revocations: App Store Server Notifications V2 webhook
   marks the entitlement `refunded`/`revoked`. If unused, creation
   is blocked again. If the household already exists, do NOT
   auto-delete data — flag for owner decision (options: set
   `plaid_approved = false` to stop Plaid cost, or leave as-is).

## Apple / App Store Connect checklist (Mats' account)

- Paid Apps agreement, tax, and banking must be active on the
  seller account before the IAP can be sold.
- Create non-consumable IAP: product id above, $20 price point,
  Family Sharing off, localized name/description
  ("Create a Household" / one-time, joining is free).
- Submit IAP with the next app version; review notes must explain
  the free-join path and give the reviewer a promo code (or a
  sandbox purchase path) so creation can be tested without paying.
- App Store description/metadata: state the $20 creation cost
  plainly so "Free" download + paid creation is not a surprise
  (Guideline 3.1 / misleading-metadata risk).
- Sandbox test: purchase, restore, promo, refund-revoke, and
  already-in-a-household refusal, all on synthetic accounts.

## Open owner decisions

- Refund after household creation: stop Plaid, or leave?
- Promo codes: single-use default; multi-use only if he asks.
- Whether $20 covers Plaid cost long-term is his call; the gate
  makes cost per household bounded and known either way.
