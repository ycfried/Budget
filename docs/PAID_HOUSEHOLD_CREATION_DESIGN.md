# STAGE paid household creation — SUPERSEDED (Dec 30, 2026)

This design is **superseded**. The owner decided the same day
that STAGE is invite-only with **no in-app purchase**: no $20
creation charge, no StoreKit product, no Paid Apps agreement /
tax / banking work on Mats' account for this, and no promo-code
bypass to build.

Household creation now requires an owner-generated invitation
code (`STAGE-XXXX-XXXX-XXXX`, single-use) or an owner email
approval. Joining an existing household stays free. See
[`INVITATION_CODES.md`](INVITATION_CODES.md) for how codes are
generated, revoked, and redeemed, and
`supabase/household-invitation-codes-dec30.sql` for the server
implementation. The invite-only gate underneath it is
`supabase/invite-only-gate-dec30.sql`.

Do not revive the paid design without a new owner decision.
