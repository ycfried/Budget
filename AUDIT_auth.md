# STAGE Audit — Sign-In / Auth + Settings + Household & Members + Delete Account

- **Branch:** `audit/auth` (worktree `ios-clone-b41-audit-auth`), base `582b601` (TestFlight build 136)
- **Auditor:** auth area agent, Dec 1–2, 2026
- **Files audited:** `AuthViews.swift`, `HouseholdViews.swift`, `Settings/SettingsView.swift`, `Settings/SettingsShared.swift`, `Settings/ProfileSettingsView.swift`, `Settings/MembersSettingsView.swift`, `Settings/ActivityView.swift`, `Settings/CSVImportView.swift`, `Settings/ConnectedAccountsView.swift`, `Settings/EmailAlertsView.swift`, `Settings/NotificationsSettingsView.swift`, `Settings/PastWeeksView.swift`, `Settings/PlaidLinkKitLauncher.swift`
- **Compile:** NOT run by this agent (coordinator runs compile checks sequentially; shared concurrency group). All fixes are small, in-file, and follow existing patterns — but treat as uncompiled until the coordinator's check passes.
- **Device verification:** NOT possible from here (no device). App behaviour verified from code; server behaviour verified live via read-only SQL against the Supabase project and by reading the deployed Edge Function sources in-repo. Nothing was written to any household. No test rows were created, so there is nothing to clean up.

## Live server facts established (read-only SQL, Dec 1–2, 2026)

- Proof Household 2 (`3e9a0dc6-7c45-436b-8fcc-cd5d3a21fe55`): name "Proof Household 2", owner `364987dd-4828-48cf-8a90-a847a4616396`, invite code `Q6GFME`. **270 members** — the test household is heavily polluted with stale test accounts.
- `demo@getstag.us` is user `42094fe2-fcf0-4a90-8782-2874ba4f9451` and is **not** the owner of Proof Household 2.
- `notification_preferences` and `push_tokens` for Proof Household 2: both empty (no rows).
- RPCs present live: `list_household_members`, `remove_household_member`, `set_household_member_role`, `rename_household`, `sync_my_display_name`, `create_household`, `join_household_by_code`.
- `audit_log.actor` FK is `ON DELETE SET NULL` (delete-account FK migration applied live); `audit_log.household_id` FK is `CASCADE`.
- `getstag.us/reset-app.html` fetched live (Dec 2, 00:22 UTC): renders the reset form; handoff logic read from the site-repo copy at `~/workspace/ios-clone-server/reset-app.html` (read-only; site not touched).

## P1 — Broken / must fix

### P1-1. CSV import screen exists but is unreachable anywhere in the app
- **Where:** `Settings/CSVImportView.swift` (whole file); `Transactions/AddTransactionView.swift:24-27` (not my file).
- **Evidence:** Zero references to `CSVImportView` outside its own file (grep over `ios-clone/OnBudget`). The Add screen's own note says "CSV import is out of scope for this workstream — the options list gains Upload when that screen lands." The screen landed; the entry point never did. There is no way in the app to import a CSV, although the preview/dedupe/confirm code is complete.
- **Fix (proposed, NOT applied — it touches another agent's file):** add an "Upload" row to the Add Transaction options list that presents `CSVImportView` in a full-screen cover (the pattern every other popup uses). Left for the coordinator to route to the Transactions agent.
- **Fixed on this branch instead:** the dead Confirm button and the wrapping preview rows (see P2-2).

### P1-2. Native Gmail connect cannot complete — server redirects to the web, never to the app
- **Where (server, report only — do not apply live from here):** `supabase/functions/gmail-oauth-callback/index.ts:25,68-73`, `supabase/functions/gmail-oauth-start/index.ts:25-27,92-106`.
- **Evidence:** The callback's `APP_URL` is `https://ycfried.github.io/Budget/live.html` and `page()` does `Response.redirect(\`${APP_URL}?gmail=${result}\`, 303)` — despite the comment claiming it "redirects straight back to the app". There is no `native:` state encoding in `gmail-oauth-start` (bare nonce only), no native branch in the callback, and the branch `gmail-callback-native-redirect` named in `EmailAlertsView.swift`'s header does not exist (`git branch -a` shows only `gmail-redirect-auth-getstag` and `server/gmail-query-single-brace`). The app's `ASWebAuthenticationSession` waits for scheme `onbudget` (`GmailOAuthPresenter`, `callbackURLScheme: "onbudget"`), which never fires — so the session hangs on the web page until the user dismisses it, which reports `.cancelled` → **silent nothing**: no error, no toast, and the card only updates on the next manual load. The in-app "Gmail return: Connected/Failed" line can therefore never fire for a native connect.
- **Proposed server fix:** (a) encode the client in the OAuth state in `gmail-oauth-start` (`native:<nonce>`); (b) in `gmail-oauth-callback`, redirect native states to `onbudget://gmail-callback?gmail=connected|failed` instead of `live.html`; (c) point the web fallback at `getstag.us`, not `ycfried.github.io/Budget`. Until that ships + deploys, native Gmail connect is broken end-to-end. (The header comment in `EmailAlertsView.swift` already flags this as STILL OWED — this audit confirms the live code still has no native path at all.)
- **App side (verified sound):** presenter, 409 multi-household picker, per-connection error banner, "Check Now" surfacing `errors[]`, and the plain-language `last_error` mapping are all correct.

### P1-3. Reset link arriving during a cold-start boot is swallowed (race)
- **Where (report only — `AppState.swift` / `ContentView.swift` are outside my files):** `AppState.handleResetDeepLink` (`AppState.swift:951-990`), `ContentView.swift:16`, `AppState.boot()`.
- **Evidence:** `handleResetDeepLink` sets `pendingResetCode` and `phase = .auth`, but `ContentView` only renders `ResetPasswordView` when `phase == .auth`, and `boot()` (already running on cold start) later sets `phase = .app` (or `.household`) unconditionally once membership loads — overwriting `.auth`. Result: the reset screen never appears, the code is never exchanged, and the stale `pendingResetCode` survives — so the next time the phase becomes `.auth` (e.g. after a sign-out) the reset screen suddenly appears with an already-stale code and fails. A link tapped while the app is already running is fine (no boot in flight).
- **Proposed fix (AppState.swift, for the coordinator):** at the end of `boot()`, after the phase is resolved, if `pendingResetCode != nil || resetLinkError != nil`, force `phase = .auth` so the pending reset always wins over the boot landing.

### P1-4. `reset-app.html` races the app for the single-use PKCE code (site, report only)
- **Where:** site `reset-app.html` (read from `~/workspace/ios-clone-server/reset-app.html`; live page verified at `getstag.us/reset-app.html`).
- **Evidence:** The page hands `?code=` to the app immediately via a hidden iframe (`onbudget://reset-password?code=…`) **and** unconditionally exchanges the same code on the web 2s later (`if (appUrl) { setTimeout(exchange, 2000); }`). PKCE codes are single-use. If the app is slow to cold-start (>2s), the web exchange wins, the app's exchange fails, and the user must request a fresh link. If the app wins, Safari behind it shows a spurious "This reset link could not be used" error. Hash-style links are unaffected on the web side (Supabase JS auto-adopts the fragment session) but the same double-consume logic applies to the handoff.
- **Proposed fix (site, for the coordinator):** only run the web exchange if the app handoff demonstrably did not happen (e.g. exchange on user tap of a "Continue on the web" control, or after the page regains visibility without the app having opened) — never on a fixed 2s timer alongside an immediate handoff.

## P2 — Clear bugs, FIXED on this branch

### P2-1. Clear × missing on most email/name fields (checklist item)
- **Where:** `AuthViews.swift` (Forgot sheet), `HouseholdViews.swift` (invite code, household name), `SettingsShared.swift` (`LabeledField` → Profile Name/Email, household rename draft), `ConnectedAccountsView.swift` (nickname).
- **Fix:** new shared `FieldClearButtonModifier` + `View.fieldClearButton(text:label:)` in `SettingsShared.swift` (same behaviour as `AuthViews`' private modifier: 18pt × in a grey circle, 44pt hit area, 36pt trailing padding permanently reserved). Applied to all five fields above; sign-in email and the name-step fields already had it. Password fields deliberately excluded (eye toggle occupies the trailing end); `LabeledField`'s secure path keeps no clear button.
- **Also fixed in the same edits:** the sign-in email, forgot-password email and join-code fields used `DesignTokens.surface` (`#1c1c1e` in Dark Mode) while every other field uses `fieldBackground` (`#2c2c2e` in Dark Mode) — the Email and Password fields on sign-in were visibly different greys in Dark Mode. All unified to `fieldBackground`.

### P2-2. CSV "Confirm Import" was a dead greyed-out button; no-op tap was blue, not red
- **Where:** `Settings/CSVImportView.swift` (`confirmImport`, Confirm button).
- **Fix:** removed `.disabled(...)` + the 0.6 dimming — the button is now always tappable (standing rule: no greyed-out buttons, only buttons that work). With no new rows it now shows a **red** "Nothing new to import." toast (was blue info); a tap mid-import shows a red "Import already in progress." toast instead of silently doing nothing. Preview rows also got `.lineLimit(1)` — a long merchant name wrapped the row to two lines (the file's own comment flagged the residual).

### P2-3. Profile "Save Email" with the unchanged address showed a blue info toast for a no-op
- **Where:** `Settings/ProfileSettingsView.swift` (`requestSaveEmail`).
- **Fix:** "That is already your sign-in email." is now `showError` (red), per the standing rule that an action that does nothing shows a red toast — never green/blue, never silence.

### P2-4. Past Weeks hid the 100-week cap notice under an active date filter
- **Where:** `Settings/PastWeeksView.swift`.
- **Fix:** "Showing the latest 100 closed weeks." now shows whenever `weekCapped`, not only when no filter is active — a filtered view could also be truncated with no notice.

### P2-5. Activity silently truncated a filtered view at 1,000 rows with no Load More
- **Where:** `Settings/ActivityView.swift` (`load()`, view body).
- **Evidence:** a filtered load fetches at most 1,000 rows and `hasMore` is forced false under a filter, so older matching entries vanished with no notice and no way to reach them.
- **Fix:** new `auditCapped` flag (set when a filtered fetch returns ≥ the 1,000 cap) and a "Showing the newest 1,000 entries in this period." line above the list.

## P2 — Server findings, report only (proposed SQL/function change, NOT applied live)

### P2-6. Delete-account can orphan a household with a live invite code
- **Where:** `supabase/functions/delete-account/index.ts` (membership-delete path after `authDeleted = true`).
- **Evidence:** if the membership delete fails (after the one retry), `fail('membership-delete')` runs — but `restoreMemberships()` cannot re-insert rows pointing at the deleted auth user, so the dead member row stays. The emptied-household loop then sees a "remaining" member and skips the household delete, leaving an ownerless household with a **live invite code** — anyone joining it gets its data. The household-cleanup path already revokes the invite code on failure; the membership-delete path does not.
- **Proposed fix:** in the membership-delete failure branch, also revoke the household's invite code (`update households set invite_code = null`) for every household whose only remaining rows point at the deleted user, and log the orphan for the runbook (same compensating treatment as the existing household-cleanup path).

### P2-7. Delete-account / remove-member leave `push_tokens` rows behind
- **Where:** `supabase/functions/delete-account/index.ts` (never touches `push_tokens`); `remove_household_member` (same).
- **Evidence:** the client unregisters only the current device's token, best-effort, after the delete. A second device, or a failed unregister, leaves token rows for a deleted/removed user. Harmless today only because `push-notify` builds its recipient list from current members and then filters tokens to allowed users — but the stale rows accumulate and any future recipient-listing change would notify ex-members.
- **Proposed fix:** `delete from push_tokens where user_id = <caller>` inside `delete-account` (service-role admin client), and delete the removed member's tokens in `remove_household_member`.

### P2-8. Repo `supabase/remove-household-member.sql` was stale vs live (doc fix applied)
- **Evidence:** the file's header said admin-only + "cannot remove the last admin". Live `pg_get_functiondef` shows the function is **owner-only** (`raise exception 'owner only'`) with no last-admin guard — matching the client and the Nov 11 roles decision.
- **Fix applied on this branch:** header + verification comments updated to the live owner-only behaviour. Function body untouched; nothing applied live.

## P3 — Observations / proposals for the owner's pick (not applied)

### P3-1. Auto-sync toggle is disabled (greyed) when the server value cannot be read
- **Where:** `Settings/ConnectedAccountsView.swift` (`.disabled(isTogglingAutoSync || autoSyncUnknown)` + "Could not check automatic sync." note).
- Deliberate design with an explanatory note, and a toggle is not a button — but it is a control that does nothing while shown. Left as-is. Alternative for the owner: keep it enabled and answer a tap with a red error toast while unknown. Note the toggle is otherwise exemplary: it never claims success until a fresh server read confirms the new value.

### P3-2. Plaid Link has no timeout — a hung session strands the Connect button
- **Where:** `Settings/PlaidLinkKitLauncher.swift`, `Settings/ConnectedAccountsView.swift` (`startLink`).
- If LinkKit never fires `onSuccess`/`onExit` (e.g. the presenter is dismissed abnormally), `present` never resumes, `isConnecting` stays true, and Connect sits on "Connecting…" with no recovery except restarting the app. Proposal: a timeout (e.g. 60s) in `startLink` that clears `isConnecting` and shows a red "The bank connection didn't finish. Try again." toast.

### P3-3. Notifications: no in-app prompt from Settings when never asked
- **Where:** `Settings/NotificationsSettingsView.swift` (`systemIsOn` false → "Open Settings" only).
- The one system prompt fires on Home's first appearance with a household (`PushNotificationCoordinator.requestPermissionIfNeeded`, once, decline respected forever). A user who never reaches Home with a household never gets prompted, and Settings offers only the iOS Settings deep link. Acceptable; flagging only so the gap is known.

### P3-4. Trivia (verified harmless, not changed)
- `MembersSettingsView.load()` is called from both `.task` and `.onAppear` — redundant, but the `isLoading` guard makes the second call a no-op.
- `HouseholdNamePanel.create()` calls both `localError` (shown) and `onError` (sets the parent message, invisible while the name panel shows; the Back button clears it, so it is effectively dead).
- `ConnectedAccountsView` "Sync failed" is a heuristic (`item.lastSyncAt < householdLastSync`); it could false-positive if items ever sync on different cadences. Low confidence — verify against real sync behaviour before changing.
- `check-email-exists` lets anyone with the public anon key test whether an email has an account (owner-accepted trade-off, Nov 11); its own header notes a per-IP rate limit and audit log as owed follow-ups.

## Verified sound (spot-check summary — no finding)

- **Sign-in:** logo 72pt at top, tagline + Privacy/Terms pinned at bottom via a single spacer; segmented Sign In / Create Account pill; one primary button following the mode; no dead gap between Password and Sign In in sign-in mode (Confirm Password only exists in layout in create mode); Remember-me (on by default, persists email, in-memory store when off) + AutoFill (`.username` / `.password` / `.newPassword`); wrong-credential errors are plain ("Username is incorrect." / "Password is incorrect." via `SignInErrorMessage` + live `check-email-exists`, degrading to generic "Username or password is incorrect." when the check fails); "email already registered" surfaces at the name step with "Sign in instead"; errors auto-dismiss after 4s (`DismissableErrorBox`, `ToastStyle.autoDismissSeconds = 4.0`) and clear on field edit and on appear; no raw status codes; Face ID auto-prompt once + icon in the password row.
- **Forgot password:** dedicated sheet, generic wording, sends only on tap; live countdown toast ticks each second from the server's own remaining seconds, re-posts so the 4s auto-dismiss never swallows it mid-countdown, clears on dismiss; Send Again stays tappable during cooldown and re-shows the remaining time.
- **Reset:** `ResetPasswordView` skeletons match the form, back button pinned top-left and never disabled (tap ignored while busy), post-save navigates at once with a top success toast; deep-link handling covers `onbudget://reset-password` (code + hash) and Universal Links for `/reset.html` and `/reset-app.html`.
- **Profile:** Save Name + Save Email are primary blue (`SmallPrimaryButtonStyle`), Change Password is grey tertiary, Sign Out is red (`FundsDangerButton`, `#dc2626`); email change is two-step with the address read back and a persistent "Confirmation pending" note; change-password verifies the current password first and keeps errors inline.
- **Household & members:** invite code fetched/shown owner-only (client gate + `households.invite_code` column, never the UUID); Remove shown only to the owner on other members' rows and enforced server-side as owner-only (verified live); promote is owner-or-admin, demote owner-only (verified live in `set_household_member_role`); one household per person enforced server-side in both `create_household` and `join_household_by_code` ("already in a household"); join rate limit 5 failed attempts/hour live, codes upper-cased server-side so lowercase entry works; household rename owner-only with 80-char cap.
- **Settings hub:** Profile / Household & Members / Connections / Notifications / App / Appearance; every control traced to a real call; toasts top, one line (`ToastBanner` `lineLimit(1)`), slim, auto-dismiss 4s; errors in the soft-red box; loading is skeletons shaped like content (no spinners, no "Loading…" text) in every audited screen.
- **Connected accounts:** Plaid Link via the real LinkKit session launcher (never fakes connected state); per-account disconnect, nickname, history presets, already-connected guard; auto-sync toggle claims success only after a fresh server read confirms it; bank logos via Google favicon with monogram fallback.
- **Notifications:** master toggle gates everything server-side (`push-notify` checks `notifications_enabled` + per-type, missing row = all on); per-type toggles hidden, never greyed, when master is off; failed saves revert the toggle with a red toast; system-off state shows "Open Settings".
- **Past Weeks / Activity:** read-only, correct carry-in chain over the full chain before filtering, "N/A" never "$0" for missing figures, one "Released" label with moved-or-not carried by `releaseIsReleased`; week tap routes to Transactions filtered to that week (`showTransactionsForWeek`); Activity type chips are local-only and instant; identical system rows collapse display-side only.
- **Delete account:** two confirms ("Delete Account" → "Delete Everything?"); server deletes the auth user first, restores memberships if a pre-auth step fails, revokes Plaid items + Gmail grants for emptied households before deleting them, and deletes the household cascade; client unregisters the push token best-effort, signs out, and shows "Your account was deleted." The Dec 1 on-device proof (throwaway account gone from `auth.users`) matches this code path.
- **Standing rules:** no user-facing "budget" wording in the audited files ("allowance" throughout); Title Case headlines; back button top-left + swipe-back on every audited subpage; confirmation primaries blue; Sign Out always red; in any 3-button group no two share a colour (checked: forgot sheet Done/Send Again, rename Save/Cancel, member row Make Admin grey / Remove red, Connect primary / Sync tertiary).

## Honest limits

- **No device:** nothing in this audit was tapped on a phone. Layout claims (no wrapping/clipping, toast position, skeleton shapes) are from code reading only — the owner still needs to confirm on his device, as always.
- **Email confirmations OFF:** not verifiable from the repo — `supabase/config.toml` has no `[auth]` section; the setting lives only in the Supabase dashboard. The code handles both outcomes (`.needsConfirmation` branch exists), so the app is correct either way, but the dashboard value itself was not confirmed here.
- **Compile not run** (per task — coordinator runs it sequentially). Fixes are small and follow existing patterns, but must pass that check before merge.
- **CSV import end-to-end** could not be exercised without the entry point (P1-1); the dedupe/insert/audit code was read, not run.
- **Gmail connect end-to-end** could not be exercised (server redirect is wrong — P1-2); no Gmail account was connected from here.
- **Delete-account end-to-end** was not re-run (the Dec 1 throwaway proof stands); the server path was re-read and the FK preconditions re-verified live.
- **Live household untouched:** nothing was written to Proof Household 2 or to the live household `647d1f23-606f-43af-92e5-1de2f1f34377`; no test rows were created.
