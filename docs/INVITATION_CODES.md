# STAGE household invitation codes (owner, Dec 30, 2026)

Decision: STAGE is **invite-only**. There is no in-app purchase
and no paid household creation (see
`PAID_HOUSEHOLD_CREATION_DESIGN.md`, superseded). Creating a
household requires either an owner-generated invitation code or
an owner email approval (`household_creation_approvals`, from
`supabase/invite-only-gate-dec30.sql`). Joining an existing
household with its invite code is free and unchanged.

Server SQL: `supabase/household-invitation-codes-dec30.sql`
(applied live Dec 30, 2026).

## How codes work

- Format: `STAGE-XXXX-XXXX-XXXX`, unambiguous alphabet (no
  0/O, 1/I/L). The person can type it with or without hyphens,
  in any case, with spaces — the server normalizes (uppercase,
  strip spaces/hyphens) before checking.
- Single-use. Default expiry 30 days. Optionally bound to one
  email address; a bound code only works for that account.
- Only the sha256 hash of the normalized code is stored
  (`household_invitation_codes.code_hash`). The plaintext exists
  only in the generation result — it cannot be looked up later.
  If it is lost, revoke it (if known) or let it expire, and
  generate a new one.
- The table is private: RLS on, no grants to `public`, `anon`,
  or `authenticated`. There is no public endpoint for generating
  or checking codes; `create_household` is the only way a code
  is redeemed, atomically in the same transaction that creates
  the household (`plaid_approved = true`).
- A failed attempt never consumes the code, and supplying a code
  never falls back to (or consumes) an email approval.

## Generating a code (owner request)

Muse generates codes only when the owner asks, through the
established Supabase Management API SQL route (the
`custom.supabase` connector helper
`~/workspace/custom-connectors/custom.supabase/bin/supabase_sql.py`,
which runs SQL on the STAGE project; no public endpoint is
involved). The generation and revoke functions are executable by
`service_role` only (the Management API route runs as project
owner).

```sh
# Plain code, 30-day expiry:
python3 ~/workspace/custom-connectors/custom.supabase/bin/supabase_sql.py \
  "select public.generate_household_invitation_code();"

# Bound to an email, with a note saying who it is for:
python3 ~/workspace/custom-connectors/custom.supabase/bin/supabase_sql.py \
  "select public.generate_household_invitation_code(p_email := 'person@example.com', p_expires_days := 30, p_note := 'who it is for');"

# Revoke an unused code (true = this call revoked it):
python3 ~/workspace/custom-connectors/custom.supabase/bin/supabase_sql.py \
  "select public.revoke_household_invitation_code('STAGE-XXXX-XXXX-XXXX');"
```

Give the returned plaintext to the person exactly once. Never
commit it, log it, or put it in a document. The `note` field is
the record of who a code was issued to.

**App Review:** generate a reviewer code only at submission
time, when the owner asks — not before. Put that one code in the
review notes so the reviewer can create a household; it is
single-use like any other.

## Errors the person can see

Exact plain messages from `create_household`:

- Unknown code: "That invitation code is not valid."
- Already redeemed: "That invitation code has already been used."
- Past expiry: "That invitation code has expired."
- Revoked: "That invitation code is no longer active."
- Bound to another email: "That invitation code was issued for a different email."
- No code and no email approval: "STAGE is invite-only. Enter an invitation code to create a household."

Build 164 calls `create_household` with `p_name` only; that call
still resolves (the code parameter defaults to null) and hits
the email-approval path or the invite-only message above.
