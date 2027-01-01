# Teller Integration (iOS, test)

Teller as an alternative bank-connection kind alongside Plaid, in
Settings → Bank Connection, below the Plaid list. Labelled
"Teller (Test)" / "Connect with Teller (test)" until it is proven
on device and the server is configured for real enrollments.
Apple/TestFlight first; Android follows under the cross-platform
rule once the flow is proven.

## Server contract (server workstream owns these)

| Call | Body | Result |
| --- | --- | --- |
| `POST teller-connect-config` | `{household_id}` | `{application_id, environment, nonce}`; **503** = not configured |
| `POST teller-exchange` | `{household_id, access_token, enrollment_id, user_id, institution_name, nonce, signatures}` | `{connected, duplicate?, enrollment_id?}` |
| `POST teller-sync` | `{household_id}` | counts (`added`, `updated`, …) |
| `POST teller-disconnect` | `{household_id, enrollment_id}` | `{disconnected, enrollment_id?}` |
| `GET teller_enrollments_public` | household filter | institution, status, last synced (never the token) |

Client code: `OnBudgetKit/Sources/API/Teller.swift` (models,
config validation, bridge parsing, hosted page),
`EdgeFunctions.swift` (`tellerConnectConfig` / `tellerExchange` /
`tellerSync` / `tellerDisconnect`), `PostgrestClient.tellerEnrollments`,
`OnBudget/Settings/TellerConnectView.swift` (presentation),
`ConnectedAccountsView.swift` (section + view model).

Rules the client keeps:

- The **application id only ever comes from
  `teller-connect-config`** — nothing Teller-related is hardcoded,
  and there is no client secret in the app at all.
- The **nonce is server-generated per session** (Teller's docs
  require this; a client-generated nonce would let an enrollment
  object be replayed). It is passed into Connect and back to
  `teller-exchange` with the `signatures` for server-side
  Ed25519 verification.
- The **access token is never stored or logged on device** — it
  goes from the Connect bridge straight to `teller-exchange`
  over TLS.
- **503 is a plain state**, not an error dump: "Teller is not set
  up yet." The button stays enabled so a later server setup just
  works. A missing `teller_enrollments_public` view reads the
  same way and never breaks the Plaid card above it.
- The walkthrough **demo transport answers 503** for every
  `teller-*` function and an empty enrollment list, so the tour
  can never open a real bank flow.

## SDK vs hosted Connect JS — decision

**Chosen: Teller's hosted Connect JS
(`https://cdn.teller.io/connect/connect.js`) in a WKWebView**,
with a self-contained host page built in the kit
(`TellerConnectPage.html`) and a script-message bridge.

Why not the official TellerKit SDK (`tellerhq/tellerkit`, the
"Apple" link from Teller's Connect docs)? Researched Jan 1, 2027:

- The repo contains **only a prebuilt `TellerKit.xcframework`
  and a README** — no `Package.swift`, no tags, no releases,
  5 commits, created/last touched May 2024. **There is no SPM
  package to pin.** (The older `tellerhq/iOS-SDK` is a different,
  alpha, drag-and-drop framework for TAuth certificates, also
  with no SPM/CocoaPods/Carthage.)
- Its API, from the README and the framework's swiftinterface
  (via DeepWiki's index of the repo): `Teller.Config(appId:
  environment: selectAccount: products:) { completion in … }`
  with completion cases `.ready`, `.exit`,
  `.enrollment(Authorization)` (accessToken, enrollment,
  signatures), `.payment`, `.failure`, `.event`; presented via
  the SwiftUI `.tellerConnect(isPresented:config:)` modifier or
  `Teller.ViewController(configuration:)`. Config also carries
  `enrollmentId` (reconnect), `institution`, `skipPicker`. No
  `nonce` parameter is documented in the README/config tables —
  a problem, because our server contract verifies signatures
  against a server-issued nonce.
- Integrating it would mean **vendoring an unversioned binary
  framework** into the repo: unverifiable provenance in CI, no
  version to pin or roll back, unknown privacy manifest, and it
  would break `scripts/validate_project.py`, which allows
  exactly one remote package (Plaid LinkKit) and no other
  frameworks. For a bank-credential flow in a TestFlight build,
  that risk is not justified when Teller's own hosted UI does
  the same job.
- TellerKit is itself a WebKit wrapper around the same hosted
  Connect service, so the hosted-JS route is not a lesser
  credential story — it is the same UI without the binary blob.

If Teller ships a versioned SPM package with a documented nonce
parameter, revisit: the view-model/contract layer here does not
change, only `TellerConnectView` would be swapped.

## App Store / bank-credential safety evaluation

- **Credentials are entered only in Teller's hosted UI** (its
  iframe inside the web view). The app's own page has no
  username/password fields and its JS never sees credentials —
  only the enrollment object (`accessToken`, ids, institution,
  signatures) on success. This is the same shape as Plaid Link
  (LinkKit is also a hosted web flow) and as Teller's own
  documented web integration.
- This is **not** a Guideline 4.2 "web wrapper" concern: the app
  is native; the web view is one third-party auth flow, like
  Plaid Link and OAuth sign-in sheets.
- Hardening in `TellerConnectView`: non-persistent website data
  store (no bank/Teller cookies survive the flow), host page on
  an opaque origin (`baseURL: nil`), navigation restricted to
  https (+ the initial `about:blank`), `window.open` (bank
  OAuth) kept in the same web view, one terminal outcome only,
  a 10-minute bound and an always-working X (Plaid audit A-P32
  pattern), config JSON escaped so a value cannot break out of
  the script block.
- **Least privilege**: `products: ["transactions"]` only (no
  identity/balance/verify/payments), `selectAccount: "multiple"`
  so the user chooses which accounts to share instead of
  silently connecting every account at the institution.
- **Reconnect/repair**: a disconnected enrollment's Reconnect
  fetches a fresh config and opens Connect with
  `enrollmentId` (update mode — skips the institution picker,
  re-authenticates, restores the same enrollment).
- Privacy label impact: none beyond what bank connection
  already declares (financial data via a third-party aggregator,
  now Plaid and/or Teller). If Teller goes beyond test, name it
  wherever Plaid is named (privacy policy / App Store privacy
  answers) before release.

## UI rules kept

- Connect button pale (`PaleButtonStyle`) — distinct from
  Plaid's solid `primaryFill` (#2f6bff) Connect; Sync now grey
  tertiary. Adjacent buttons never share a colour.
- Disconnect confirm is the app dialog: destructive soft-red
  Disconnect vs grey Cancel (2-option popup rule).
- Reconnect (soft blue) stacked over Disconnect (soft red).
- Full-screen cover for Connect, never a fitted sheet.
- Plain errors only; raw server text never reaches the screen.

## Proof owed (not proven by tests)

1. CI compile workflow (`ios-clone-compile.yml`, branch
   `ios-clone-testflight` only) — kit tests + build-for-testing.
   There is no local Swift toolchain in the agent environment,
   so nothing here is compile-proven until CI runs.
2. On device via TestFlight, against a **sandbox** Teller
   application: Connect opens (hosted page + iframe from an
   opaque-origin host page), sandbox enrollment succeeds,
   exchange stores it, the row lists with status/last-synced,
   Sync now pulls transactions, Disconnect removes it, and a
   disconnected enrollment reconnects in update mode.
3. The not-configured state on a build whose server has no
   Teller keys (503 → "Teller is not set up yet.", no crash).
4. iPad: Connect cover fills the screen sensibly; buttons in
   the Teller section stay one line.

Known unknowns the device proof must settle: whether Teller
Connect accepts an opaque-origin host page (if it requires a
registered origin, the fix is a server-hosted connect page or
the SDK — do not fake an origin), and the exact
`teller_enrollments_public` column spellings (the client decodes
tolerantly and selects `*` for this reason).
