# Data Safety form — answers

Draft answers for Play Console → App content → Data safety. These must
be re-checked against the **final Android build's actual SDKs and
permissions** at submission; the form is a legal declaration, and a
mismatch with observed behaviour is a policy violation.

## Decision gates (answer these first)

1. **Gmail alerts in Android?** iOS launch was bank-only with Gmail
   optional. If the Android build does **not** connect Gmail, answer
   **No** to Messages/Emails below. If it does, declare Emails as
   shown. Do not declare a feature that is not in the build, and do
   not omit one that is.
2. **Push notifications?** If Android push ships (FCM), declare
   **Device or other IDs** (push token) for App functionality. If no
   push, answer No.
3. **Any analytics/crash/ads SDK added?** Currently none. Adding one
   changes several answers below — redo this file.

## Top-level answers

- Does your app collect or share any required user data types? **Yes**
- Is all user data encrypted in transit? **Yes** (HTTPS/TLS to
  Supabase/Plaid; confirm the Android build forbids cleartext traffic)
- Do you provide a way for users to request data deletion? **Yes**
  (in-app Delete Account + web link, below)
- Data **shared** with third parties? **No** — Supabase (hosting/auth),
  Plaid (bank linking), and Google (Gmail, only if connected) process
  data as service providers on STAGE's behalf, which Play does not
  count as "sharing". Confirm contracts still support this at
  submission. Household members see their own household's data by
  design — that is the product, disclosed in the privacy policy.
- Data sold? **Never.** No ads, no data brokers, no model training.

## Data types collected

| Play category / type | Collected | Shared | Required or optional | Purpose |
|---|---|---|---|---|
| Personal info → Name | Yes | No | Required (account) | Account management, App functionality |
| Personal info → Email address | Yes | No | Required (account) | Account management, App functionality |
| Personal info → User IDs | Yes | No | Required (account) | Account management, App functionality |
| Financial info → Purchase history | Yes (merchant, amount, date, card last-4; from Plaid sync or manual entry) | No | Optional (bank connection optional; manual entry user-entered) | App functionality |
| Financial info → Other financial info | Yes (income records, weekly allowance, charity/Tzedaka set-aside and giving, savings/Extra Spending, debt tracking) | No | Required for core budgeting | App functionality |
| Financial info → User payment info | **No** — no card numbers are collected or stored (last-4 only, under Purchase history) | — | — | — |
| Messages → Emails | **Only if Gmail alerts ship** (reads bank transaction-alert emails only; extracts amount/merchant/last-4/date, stores message ID for dedupe, does not store body/subject) | No | Optional | App functionality |
| Device or other IDs | **Only if push ships** (FCM registration token) | No | Optional | App functionality |
| Location, Contacts, Photos/videos, Audio, Files, Health, Calendar, Web browsing, App activity (analytics), Diagnostics/crash logs, Advertising ID | **No** | No | — | — |

Notes for the form's free-text/justification fields, if asked:

- Bank credentials are entered into **Plaid's** interface; STAGE never
  sees or stores them. Only an encrypted, read-only access token is
  stored server-side. The app cannot move money.
- Household data is isolated per household; joining requires an
  invite code.

## Account deletion (Play requirement — action owed)

Play requires **both**:

1. **In-app path** — Settings → Profile → **Delete Account** (two-step
   confirm), matching iOS. It must also work for a signed-up account
   that has **not yet created/joined a household** (the gap found on
   iOS Dec 30, 2026 — do not ship Android with the same gap).
2. **Web link** entered in the Data safety form where users can
   request account + data deletion without the app.
   Proposed: `https://getstag.us/delete-account`
   ⚠️ **This page does not exist yet — it must be created and live
   (public, no login wall that blocks the request) before the Data
   safety form can be submitted.** The page should name S.T.A.G.E. /
   Harbor Wash LLC, explain what is deleted (account, memberships;
   household and its data if last member; data stays for remaining
   members), and give a working request route (form or monitored
   email). Keep the wording consistent with the privacy policy.

Deletion semantics to state identically in app, web page, and policy:
deleting removes the account and memberships; a household left with
no members is deleted with its data; households with remaining
members keep their data for them.
