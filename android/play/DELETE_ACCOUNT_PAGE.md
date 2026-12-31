# getstag.us/delete-account — page draft

Public account-deletion page required by Google Play (Data safety →
account deletion web link). The URL entered in Play Console is
`https://getstag.us/delete-account`. It must load publicly with no
login wall blocking the request, name the app and developer, and
give a working request route for people who no longer have the app.

Status: **PUBLISHED Dec 31, 2026** at https://getstag.us/delete-account
(verified live 200, www 301s to apex; PR #217, Cloudflare Worker
redeploy). Support email resolved to the existing privacy/terms
contact ycfried1@gmail.com. Use this URL in Play Console → Data
safety → account deletion.

## Decisions needed before publishing (owner)

- [ ] **Request route:** a monitored email address or a web form.
  No public support email is decided yet (`STORE_LISTING.md` still
  carries the placeholder; privacy/terms contact is also TBD).
  Replace every `ycfried1@gmail.com` below with the real, monitored
  address — the same one used on the Play listing — or swap the
  email steps for a form that collects the same fields. Do not
  publish with the placeholder.
- [ ] **Response time** promised on the page (draft says "within
  30 days" — confirm this is a commitment that will be kept;
  Play expects deletion without undue delay).
- [ ] **Identity check:** draft asks the request to come from the
  account's email address, with a confirmation reply before
  deleting. Confirm who monitors the inbox and performs deletions
  for web requests (in-app deletion is self-serve via the
  `delete-account` function; a web request needs a manual/assisted
  equivalent — it must delete the same things).
- [ ] Wording checked against https://getstag.us/privacy so the two
  pages say the same thing (deletion semantics below already match
  `DATA_SAFETY.md` and the current privacy draft).

---

## Page copy (publish from here down)

# Delete your S.T.A.G.E. account

S.T.A.G.E. (Spend, Track & Give Easily) is provided by Harbor Wash
LLC. This page explains how to delete your account and what happens
to your data.

## Delete in the app (fastest)

1. Open S.T.A.G.E. and sign in.
2. Go to **Settings → Profile → Delete Account**.
3. Confirm twice. Your account is deleted and the app returns to
   the sign-in screen.

This works even if you never created or joined a household.

## Request deletion on the web

If you no longer have the app, email **ycfried1@gmail.com** from the
email address on your S.T.A.G.E. account, with the subject
**"Delete my STAGE account"**. Include:

- the email address you signed up with, and
- a sentence confirming you want the account deleted.

We reply to that email address to confirm the request is really
yours before deleting anything. Once confirmed, we delete the
account within 30 days and email you when it is done. There is no
charge.

If you cannot email from the account address, write to
ycfried1@gmail.com anyway and explain — we will verify your identity
another way before deleting.

## What is deleted

Deleting your account, in the app or by web request:

- removes your sign-in and your account;
- removes your membership in every household you belong to;
- deletes any household left with no members, together with that
  household's budget data (transactions, weekly budgets, Tzedaka
  and savings records, and its bank connection).

## What is kept

- If other members remain in a household, that household and its
  budget data stay for them — deleting your account does not delete
  their data.
- Nothing else is kept for advertising or analytics: S.T.A.G.E.
  has no ads and does not sell data.

Deletion cannot be undone. If you only want to stop using
S.T.A.G.E. for a while, you can simply sign out and uninstall the
app; your account and household will be there when you return.

## Questions

Email ycfried1@gmail.com, or see our
[privacy policy](https://getstag.us/privacy) and
[terms of use](https://getstag.us/terms).

---

## Implementation notes (do not publish)

- Serve at exactly `/delete-account` (no login, no app-install
  wall, works on mobile). Link it from the site footer next to
  Privacy/Terms, and use the same URL in Play Console → Data
  safety → account deletion.
- Keep the semantics identical everywhere — app confirm dialog,
  this page, privacy policy: account + memberships removed;
  household with no members deleted with its data; households with
  remaining members keep their data.
- A web request must end in the same deletion as the in-app path,
  including for an account that never created/joined a household.
  Decide and document the internal procedure (who runs it, how
  identity is verified, how completion is confirmed to the user)
  before the page goes live — a request route nobody acts on is a
  Play policy violation, not just a support delay.
- If a form replaces email: collect account email + explicit
  deletion confirmation, send a confirmation email to the account
  address, and do not require creating any new account to submit.
- After publishing, verify logged-out: page loads, mailto/form
  works, privacy/terms links resolve.
