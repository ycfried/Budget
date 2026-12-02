# STAGE Audit — HOME + APP SHELL + TUTORIAL + WIDGETS + PUSH

Auditor: Home area · Branch: `audit/home` (off `582b601`, live TestFlight build 136)
Date: Dec 1, 2026 · Test household: Proof Household 2 (`3e9a0dc6-7c45-436b-8fcc-cd5d3a21fe55`, 1,034 transactions, base allowance $375.00 — read-only checks only; no rows created, nothing written)
Live household (`647d1f23-…`): read-only SQL only (push token/delivery/preference rows); nothing written.

Scope files: `HomeView.swift`, `AppShellView.swift`, `AppState.swift`, `ContentView.swift`,
`VideoTutorialView.swift`, `Tour/WalkthroughTour.swift`, `PushNotificationCoordinator.swift`,
`WidgetBackgroundRefreshTask.swift`, `OnBudgetWidget/OnBudgetWidget.swift`,
`OnBudgetKit` widget sources (`WidgetSnapshot`, `WidgetReloadGate`, `Widget*DeepLink`,
`WidgetSnapshotRefresher`), plus the push server path (`supabase/functions/push-notify/`,
`supabase/functions/register-push-token/`) because push delivery is in scope.

Compile status: **not run** — per instructions, no compile workflow triggered (shared
concurrency group). Coordinator runs compile checks sequentially. The TS push tests were
run locally: `node --test supabase/tests/push-notify.test.mjs` → **27/27 pass** after the
copy fix. No Swift toolchain exists on this VM, so Swift changes are review-checked only
(see "Honest limits").

---

## 1. FIXED ON THIS BRANCH (6)

### F1 — P1 · "Possible Duplicate" notification tap landed on the wrong tab (FIXED)
- **Where:** `AppState.routeToNotificationScreen` (`.money` case) + `PushNotificationCoordinator`
  + `AppShellView` + `OnBudgetKit/Sources/Notifications/PushNotifications.swift`.
- **What:** `screenForType('needs_review')` is `'money'`, so every "Possible Duplicate" /
  "Needs Review" tap opened the **Funds** tab — but the Review queue moved to the
  Transactions tab's Review page in build 30. There is nothing to review on Funds.
  `fund_request` also maps to `'money'` and Funds *is* correct for it, so the screen
  alone cannot tell them apart.
- **Fix:** `NotificationPayload` now parses `data["type"]` (push-notify sends `type` in
  every payload's `data`). The coordinator passes the type through `routeToScreen`.
  `routeToNotificationScreen(.money, type: "needs_review")` now selects Transactions
  (with `suppressNextTabReset`) and sets a new `pendingShowReview` handoff; the shell
  consumes it by appending `.review` to the Transactions `NavigationStack` path once
  (guarded against duplicates). `fund_request` and typeless payloads keep the old Funds
  landing. Flag cleared on sign-out and on consume. Added a `payload.type` assertion
  to `PushNotificationsTests.testNotificationPayloadParsing`.
- **Needs device proof:** tap a needs_review notification on a TestFlight build from
  this branch; it must open Transactions with the Review page on top.

### F2 — P2 · Push notifications said "budget" (FIXED, server copy — needs a deploy)
- **Where:** `supabase/functions/push-notify/apns.ts` (`buildCopy`).
- **What:** Two user-facing notification texts violated the owner's standing rule
  ("allowance", never "budget"): title `'Over Budget'` / `"You're over budget this
  week. $45.67 over."` and `'Budget Increased'` / `"Budget increased by $50.00.
  Weekly budget is now $450.00."` These are the only "budget" wordings in the
  notification copy (all other copy already says allowance/week).
- **Fix:** Now `'Over Allowance'` / `"You're over your allowance this week. …"` and
  `'Allowance Increased'` / `"Allowance increased by … Weekly allowance is now …"`.
  Internal names deliberately unchanged: notify type (`over_budget`,
  `budget_increased`), toggle columns, and dedupe keys stay as-is (renaming those
  needs a DB migration). Updated `supabase/tests/push-notify.test.mjs` expectations;
  **27/27 pass**. This is a repo-only change — it reaches devices only when
  push-notify is next deployed to Supabase.

### F3 — P2 · Widget Tzedaka figures disagreed with Home on split purchases (FIXED)
- **Where:** `OnBudgetKit/Sources/OnBudgetKit/WidgetSnapshotRefresher.swift`.
- **What:** The refresher computed Given from `verifiedCharityGiftAmounts` + cash gifts
  and Pending from `provisionalCharityGiftAmounts`. Those server queries only see
  `kind='charity'` rows — the Tzedaka part of a split purchase lives on a **charge**
  row, so it was invisible. Home adds the split parts (`HomeViewModel`
  `splitCharityTask` → `SplitMath.charityTotals`); the widget did not. Any split with
  a Tzedaka part made the widget's Given / Available / ring disagree with Home.
- **Fix:** Same derivation as Home, best-effort: fetch `splitAllocations` + parent rows,
  add `SplitMath.charityTotals` to given/pending (a failed read adds $0, never fails
  the sync; a failed provisional query no longer zeroes the known split pending).

### F4 — P2 · Home Spending donut was Tzedaka blue (FIXED)
- **Where:** `HomeView.swift` `spendingDonut`.
- **What:** The spent slice used `DesignTokens.primary` (#2f6bff, the Tzedaka blue)
  while the widget's donut uses `DesignTokens.deep` (#1d4ed8, the Spending blue) —
  despite the code comment claiming "Same colours as OnBudgetWidget.donut, so the card
  and the widget can never drift apart". The card's own amount, name, and icon are
  all deep; the ring was the outlier.
- **Fix:** Spent slice is now `DesignTokens.deep`, matching the widget, the card's
  amount/name, and the widget's spending progress bar. Over-budget red and the pale
  track are unchanged. (If the owner actually prefers the brighter ring, this is a
  one-line revert — but the internal-consistency evidence points to deep.)

### F5 — P3 · Tutorial video stayed paused after backgrounding (FIXED)
- **Where:** `VideoTutorialView.swift` `.onAppear`.
- **What:** `onDisappear` pauses the player, but `onAppear` returned early whenever a
  player already existed, so returning from the background (or from a cover over the
  video) left it paused with no auto-resume. The player controls let the user press
  play by hand, but a tutorial that silently stops mid-sentence reads as broken.
- **Fix:** On every appear, resume playback unless the video already played through
  (then it stays on its last frame with Done showing).

### F6 — Verified sound, no change: blank merchant editor fix (build 136)
- `MerchantEditorView`: the sheet height no longer gates on the save bar (hidden while
  loading), the loading state shows a skeleton, and the Actions sheet prefetches the
  rule so a second fetch doesn't flash the skeleton over loaded content; a failed
  prefetch retries on open (`.task { if viewModel.entry == nil { await load() } }`).
  Sound as designed; not re-fixed.

---

## 2. REPORTED, NOT FIXED (owner/coordinator decision, or outside my files)

### H1 — P1 · Home SCROLLS on iPhone; Recent Transactions sits below the fold
- **Where:** `HomeView.swift` body (`ScrollView` + `fittedRowCount`, min 3).
- **Evidence (code arithmetic — needs device confirmation):** the stacked iPhone
  above-content measures ≈806pt: hero card ≈243 (header 50 + body 193: label + 88pt
  donut row + two-line bottom block + 40pt padding) + Tzedaka card ≈243 (shared body)
  + quiet card ≈145 (2 × 72pt rows) + Past Weeks ≈72 + Recent header ≈27 + spacing
  (14×2 inside `simpleContent`, 16×3 inside `aboveContent`) ≈76. The tab viewport on
  iPhone 14 Pro is ≈641pt (852 − 47 top safe − 34 bottom safe − 60 top bar − ~70 page
  select). Above-content alone exceeds the viewport by ~165pt — before any Recent row.
  `fittedRowCount` then floors at 3 rows, so the page totals ≈1,014pt and scrolls
  ~370pt. On iPhone 16 Pro Max (≈721pt viewport) it still scrolls ~290pt. iPad is
  fine: two-column above-content ≈533pt, viewport ≈995pt, 7 rows fit with room.
- **Consequence:** the Nov 26 rule "Home is NOT scrollable; it shows exactly the rows
  that fit" does not hold on iPhone in build 136 — the `ScrollView` is load-bearing
  (and required for pull-to-refresh), and no `.scrollDisabled` exists anywhere. The
  fitted count still guarantees no *partial* row, but the page scrolls to reveal the
  Recent list at all. Larger Dynamic Type makes it worse (fixed-size fonts still
  scale).
- **Why not fixed here:** the fix is a layout decision, not a bug patch — shrink the
  hero/donut, move Past Weeks / quiet rows off Home, cap Recent at 0 rows when nothing
  fits, or accept scrolling on iPhone. Proposing, not applying, per the visual-treatment
  rule. **Coordinator: please confirm on device** (screenshot + whether Home scrolls
  on the owner's iPhone) — this is the one finding I most want device proof for.

### H2 — P2 · iPhone hero vs Tzedaka cards are NOT the same size in every state
- **Where:** `HomeView.swift` `heroBodyAmountDonut` `extra:` slot + `simpleFundCard`
  failed bodies.
- **What:** On iPad the two-column `minHeight` + stretch `Spacer` equalises the cards
  in loaded/loading/error states. On iPhone (stacked) nothing equalises them: the
  hero's `extra` slot (allowance-error box, "Set Your Weekly Allowance" button,
  empty-week hint) renders **below** the chevron and only on the hero, so the hero is
  taller than Tzedaka exactly in the never-set / error / empty-week states; and the
  failed bodies differ in text length (hero: "Couldn't update this week's numbers —
  check your connection and try again." wraps to 2 lines; Tzedaka: "Could not load
  Tzedaka." is 1 line). Loaded-with-allowance-set and loading states do match
  (shared `HomeCardLoadedBody` / `HomeCardSkeletonBody`, same 20pt padding).
- **Proposal (owner pick):** reserve the extra slot's height on both cards, shorten
  the hero error text to one line, or accept that stacked cards differ when the hero
  carries a setup CTA. Not changed unilaterally.

### H3 — P2 · Foreground "reopen" does not return Home
- **Where:** `OnBudgetApp.swift` `scenePhase` handler; `AppState.boot()`.
- **What:** Home-on-fresh-load is enforced at boot, login (`enterHousehold`), and
  sign-out — but **not** on foregrounding. Returning to the app after backgrounding
  resumes wherever the user left it (e.g. Transactions with a filter, Funds with a
  card expanded). The standing rule as written in memory ("Home on every fresh load —
  refresh, app start, login, or reopen") reads as if reopening counts. `OnBudgetApp`
  is outside my file list, and yanking the user Home mid-flow (e.g. back from a phone
  call) would be a behaviour change, so: report only. Proposal: reset to Home on
  `.active` only after a long background (or leave as-is and narrow the rule's
  wording to cold start / login).

### H4 — P1 (server) · Push delivery: dedupe keys are claimed BEFORE sending, and failures are silent and unlogged
- **Where:** `supabase/functions/push-notify/index.ts` (`claimKeys` before `sendPush`
  in every case; `sendPush` logs only `console.error('push-notify: APNs non-200
  status')` with no per-event record).
- **Evidence (live household, read-only SQL):**
  - 3 `push_tokens` rows, environment `production`, `last_seen` **Dec 2 00:14 UTC** —
    registration is live and current (re-registered after the Nov 30 2:10 PM first
    token, so the owner's phone is still reporting its token).
  - `notification_preferences`: one row, master + `new_purchase`/`new_income`/
    `new_charity`/`needs_review`/`over_budget`/`week_closed` all `true` — nothing
    is switched off.
  - `push_deliveries` claimed **after** registration: purchases at Dec 1 01:55,
    02:55, 05:19, 09:45, 12:25, 17:00, 17:19, 17:20, 22:25, 23:20 UTC, plus
    `over_budget:…:2026-11-29` at 09:45 and 3× `needs_review:duplicate:…` at
    23:20/23:24 UTC. So qualifying events **did** fire after the token existed.
  - But a claimed key is **not** proof of delivery: there is no send log, and
    `push_deliveries` cannot tell accepted from rejected.
- **Failure mode:** if APNs rejects (e.g. **403 InvalidProviderToken** — the prime
  suspect to check, since Mats sent a **new** push key `8P3YR4R3SN` on Nov 30 and the
  server's `APNS_KEY_P8`/`APNS_KEY_ID`/`APNS_TEAM_ID` secrets must match it exactly),
  `sendPush` only logs and drops the send — 403 is not even in the token-deletion
  branches (only 410 / 400 BadDeviceToken / Unregistered delete the row) — and the
  dedupe key is already claimed, so that event **can never re-fire**. Same for
  429/5xx (logged, dropped, key claimed). A misconfigured .p8 therefore looks
  exactly like "delivery is not proven": tokens live, prefs on, events claimed,
  nothing arrives, nothing retries.
- **Proposed fix (server, NOT applied — needs a deploy + the secrets check):**
  1. Verify in the Supabase dashboard that `APNS_KEY_ID` = `8P3YR4R3SN`,
     `APNS_TEAM_ID` = `H38376B6RX`, and `APNS_KEY_P8` is the new key's .p8.
  2. Record delivery outcomes (a `push_send_log` row per event: sent/token count /
     APNs status / reason) so "did it send?" is answerable from data.
  3. Claim dedupe keys only after `sendPush` reports `sent > 0` for that event
     (or claim-then-confirm), so a failed send stays retryable by the next sync /
     close — weighing the small double-send risk on concurrent callers.
  4. Surface APNs 403 distinctly in logs (config error, not a per-token failure).
- **Also honest:** delivery may in fact have worked and gone unnoticed (Focus, banner
  dismissed, phone locked) — the server side cannot distinguish that from a 403.
  The Dec 1 claimed events are the test set: ask the owner whether any notification
  arrived Dec 1; if none did, check the secrets first.

### H5 — P2 · The interactive tour is dead in production (1,408 lines, no entry point)
- **Where:** `Tour/WalkthroughTour.swift` (39 steps), `AppShellView` tour overlays,
  `HomeView.maybeStartTour`.
- **What:** `tourAutoShow` defaults to **false** (owner Nov 27: highlights inaccurate,
  dropping it for now); the Settings "Show on first open" toggle is gone; Settings →
  Replay Tutorial plays the **video** (`AppState.replayTutorial`), not the tour. The
  only production paths left are a legacy stored `tourAutoShow=true` and the
  `-uitest-replay-starts-tour` test flag. The tour code itself is coherent (Skip/Done
  mark seen, Back/Skip/Next are three distinct treatments per the button rule,
  skippable-step logic agrees forward/backward) — it is simply unreachable.
- **Proposal:** remove the tour + its overlays/anchors (large, low-risk deletion once
  the owner confirms the rebuild will be a fresh implementation) or keep it parked
  for the rebuild. Not deleted unilaterally. Minor race worth noting for the legacy
  path: `maybeStartTour` and `maybeShowVideoTutorial` both sleep 800ms and check
  `!tour.isActive` / tour-not-active independently, so a stored-`true` user could get
  the video and the tour starting in the same window, the tour running invisibly
  under the video cover.

### H6 — P3 · Fitted row count jumps once after first paint
- **Where:** `HomeView.swift` `fittedRowCount` fallback.
- **What:** Before the first measurement lands, iPhone falls back to 6 rows and iPad
  to `SkeletonFill.rows(rowHeight: 54, above: 520)` (a guess that matches the
  two-column layout, not the stacked iPhone one). The "ONE count drives skeleton and
  loaded" claim holds *per moment*, but the count changes when measurement lands —
  and the boot preload means data is often already loaded at first paint, so the
  Recent list can visibly shrink from 6 skeletons to 3 loaded rows. Small, one-time.
- **Proposal:** render skeletons at the fallback count until the first measurement,
  then swap to the measured count once (already the behaviour in practice); or seed
  the initial viewport/above heights from screen geometry. Owner/coordinator pick.

### H7 — P3 · APNs token can be dropped if it arrives before AppViewModel exists
- **Where:** `PushNotificationCoordinator.didRegister` → `registerToken?`.
- **What:** If APNs delivers a (rotated) token before `AppViewModel.init` wires the
  `registerToken` closure, the `Task { await registerToken?(…) }` no-ops. The token
  hex is kept in `lastDeviceTokenHex`, and the next cold boot self-heals via
  `setupPushNotifications` → `reregisterIfAuthorized` → APNs re-delivers. Narrow
  window, self-healing; noted, not changed.

### H8 — P3 · Open-sync failure consumes the 15-minute throttle window
- **Where:** `HomeViewModel.syncBankOnOpenIfDue`.
- **What:** The `plaid.openSyncAt.*` timestamp is written **before** the sync runs, so
  a failed background sync still blocks retry for 15 minutes. Deliberate throttling
  vs. retry trade-off; noted, not changed.

### H9 — P3 · Latent "budget" wording in `FundDescriptor.spending`
- **Where:** `OnBudgetKit/Sources/API/Models.swift:973` (outside my file list —
  **not edited**): `FundDescriptor(id: "spending", name: "Weekly Budget", …)`.
- **What:** Not rendered user-facing today — every view resolves the Spending name
  through `FundSectionID.displayName` ("Spending") — but the stale "Weekly Budget"
  name sits in the model for any future caller. Suggest the Funds/other agent rename
  it to `"Spending"` for consistency with the allowance rule.

### H10 — P3 · Video tutorial never triggers while the week load is failing
- **Where:** `HomeView.maybeShowVideoTutorial` (requires `viewModel.week.isLoaded`).
- **What:** A new sign-up whose first week load fails never sees the tutorial that
  session; the pending flag survives, so it shows on the next successful load.
  Acceptable; noted.

### H11 — Observation · Long sync toasts truncate (by design)
- The combined sync toast (`bankText + emailText`) can exceed one line and the
  `ToastBanner` truncates with an ellipsis (one-line rule, Dec 1). The partial-sync
  text names the failed institution first, so truncation loses the counts, not the
  failure. No change.

### Overlaps (owned elsewhere — noted only, not touched)
- Funds 15s load / "Correct" box / Separate toast-freeze (Funds agent).
- Counts-as/expense ordering + all-banks auto-merge (ordering agent).
- Expanded-row alignment + Transactions list scroll glitch (alignment agent).
- **Croustille pending-row leak** (server, flagged to owner): Home's Recent list
  shows the duplicate Plaid rows as separate rows — that is the symptom, not a Home
  bug; the sync-side pending→posted linking fix is the cure. No Home change.
- App Store Connect / in-review build 134: untouched. Web app / site: untouched.

---

## 3. VERIFIED SOUND (spot-checks, no action)

- **Two cards, all states (iPad):** shared `HomeCardLoadedBody` + `HomeCardSkeletonBody`,
  same sizes/padding; two-column height probe reports *natural* heights (probe sits
  inside the `minHeight` frame) and both columns render at the taller height, with the
  stretch `Spacer(minLength: 0)` filling the white card in loaded/loading/error.
  Skeleton count == loaded count via the single `fittedRowCount`; refresh never blanks
  loaded cards; the four sections reveal together (all fetches collected, then one
  assignment pass).
- **Recent rows:** tap → `jumpToTransaction` (shell pre-expands when the row is in the
  loaded page; otherwise the Transactions screen reloads and expands — no "not in the
  loaded list" dead end). "See All" clears filters first. Amount colours follow the
  one shared rule (Income deep blue, Spending ink, Charity primary blue, Excluded
  grey, fund-tagged gold); fund "· Fund" and "· Split" labels match Transactions.
- **Toasts:** top overlay, one line, 4s auto-dismiss, tap-to-dismiss; failures are red
  (sync failure, hide-fund failure, member sync 403 line); successes green; no silent
  failures on Home paths (open-sync is deliberately silent, manual sync always toasts).
- **No in-page spinners / "Loading…" text on Home:** shimmer skeletons shaped like the
  loaded content everywhere; `LoadingView` is the branded boot splash only. No
  `Task.sleep` / artificial delay on any Home data path (the 800ms sleeps are only the
  tutorial/tour first-entry pauses; the 1.5s boot hold breaks early once Home loads).
- **Shell / tabs:** no `TabView`, one `PageSelectControl` at the bottom; Home on boot /
  login / sign-out; user tab tap resets the tab to its top-level page (Transactions
  path popped, expanded card collapsed, Transactions filters cleared on leaving);
  programmatic jumps set `suppressNextTabReset` and land on their sub-view; root toast
  cleared on tab change (history toast deliberately survives the Past-Weeks pop).
- **Tutorial video:** once per device for new sign-ups only (`videoTutorialPending`
  set on create/join in `HouseholdViews`, cleared on any dismissal); Skip / Done /
  X / swipe-right all mark seen; Settings → Replay Tutorial works even after seen
  (drives `showVideoTutorial` directly); bundled `StageWalkthrough.mp4` is **203.7s**
  (~3.4 min), matching the Settings card's "3-minute video walkthrough" text.
- **Widgets:** 24 hourly timeline entries (never falls back to placeholder once a
  snapshot exists); stale = 1h, shown with amber dot / "Updated … ago — tap to
  refresh" (never "Stale"); circle labels `SPENDING` / `TZEDAKA` are static,
  unredacted text so gallery previews name the widget before any snapshot; deep links
  all handled (`onbudget://home` → Home, `//transactions` → full list,
  `//funds` → Tzedaka fund, `//widget-sync` → refresh + reload); sync-button intent
  fetches fresh numbers in place with spinner → checkmark (15s) / persistent red on
  failure; background refresh registered at launch and re-scheduled on every
  foreground; snapshot deleted on sign-out; reload gate prevents budget burn
  (byte-identical snapshots skip the reload). Widget Given/Pending now include split
  parts (F3); widget donut/ring colours match Home after F4.
- **Push registration path:** permission asked once, after first sign-in, never
  re-prompted after a decline; token re-registered on launch when authorized; sign-out
  unregisters best-effort. Server callers all wired: plaid-sync / gmail-poll (on
  `added`/`stored > 0`), week-close (week_closed + new_week), member join/leave,
  fund_request, bank_broken, gmail_expiring.
- **"Allowance" wording in my files:** no user-facing "budget" remains in Home /
  shell / widget / video copy after F2 (remaining hits are code comments,
  identifiers like `home.weeklyBudget`, and the latent `FundDescriptor` name in H9).
  Title Case headlines hold; no greyed-out buttons on Home paths (the sync button is
  `.disabled` while syncing but keeps its visible ink/deep-blue arrow and spins —
  it is a busy state, not a dead grey button).

---

## 4. COMMITS (branch `audit/home`)

1. `Push copy says allowance, not budget` — `apns.ts` + `push-notify.test.mjs`
   (F2; TS tests 27/27 pass).
2. `Needs-review notification opens the Review page, not Funds` — `PushNotifications.swift`,
   `PushNotificationCoordinator.swift`, `AppState.swift`, `AppShellView.swift`,
   `PushNotificationsTests.swift` (F1).
3. `Tutorial video resumes after backgrounding` — `VideoTutorialView.swift` (F5).
4. `Widget charity figures include split Tzedaka parts` —
   `WidgetSnapshotRefresher.swift` (F3).
5. `Spending donut uses Spending deep blue like the widget` — `HomeView.swift` (F4).

Pushed to origin as `audit/home`. **Do not merge** — coordinator merges after compile
checks. No TestFlight push. No live Supabase changes (F2 needs a push-notify deploy to
take effect; H4 needs the secrets check + a deploy).

## 5. HONEST LIMITS (what I could not verify)

- **No device.** I cannot run the app. Everything device-side is code-read + arithmetic:
  H1 (Home scrolling on iPhone) is the finding most in need of a device check; the
  two-card equality, fitted-row behaviour at real screen sizes, video resume, widget
  rendering, and the needs_review tap landing all need TestFlight device proof on a
  build from this branch.
- **No Swift compile.** No Xcode/Swift toolchain on this VM. The Swift edits are small
  and review-checked (signatures, optionals, `Hashable.contains`, module-visible APIs
  copied from adjacent call sites), but the coordinator's compile run is the real gate.
  The TS change is proven (27/27 tests pass).
- **No live-household writes.** All live-household evidence is read-only SQL; the test
  household was used read-only too (no test rows created, so nothing to clean up).
- **Push delivery outcome is unknowable from the data available.** `push_deliveries`
  proves events were *claimed*, not *sent*; there is no send log. H4's 403 hypothesis
  is the leading explanation, not a proven cause — it needs the Supabase secrets check
  and/or the owner confirming whether any Dec 1 notification arrived.
- **Tour accuracy unprobed.** The 39 tour steps were read, not run (the tour is
  unreachable in production); step anchors may have drifted with later UI changes —
  only a device run of the tour (via the test flag) could prove them.
