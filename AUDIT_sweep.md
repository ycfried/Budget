# STAGE Audit — Cross-Cutting Sweep (standing rules + performance)

- **Branch:** `audit/sweep` (worktree `~/workspace/ios-clone-b41-audit-sweep`), head `582b601` (= live TestFlight build 136)
- **Scope:** whole codebase — `ios-clone/OnBudget`, `OnBudgetKit/Sources`, `OnBudgetWidget` (~77k Swift lines incl. tests; ~50 app files + ~45 kit files). Grep + targeted reads; every file in `OnBudget/` was at least grepped, shared infra read in full.
- **Test household (read-only SQL):** Proof Household 2, `3e9a0dc6-7c45-436b-8fcc-cd5d3a21fe55` — 1,037 transactions, 287 audit rows. Nothing written anywhere; live household untouched.
- **Method:** (a)–(h) sweeps below; line numbers are at head `582b601`. Severities: **High** = user-visible rule break; **Medium** = visible in common flows or real perf cost; **Low** = edge case / owner-pick / code hygiene.
- **Compile status:** NOT RUN — coordinator runs compile checks sequentially (shared concurrency group). No workflow triggered, nothing merged, nothing pushed to TestFlight.

## Verdict in one paragraph

The standing rules are mostly *already* enforced by shared infrastructure: toasts are top/one-line/slim everywhere, there are no user-facing "Loading…" strings or loading-screen spinners, search is debounced and client-side, boot's six household reads were parallelised Dec 1, and the visible app already says "allowance" everywhere (the two remaining "budget" strings are dead code). The real findings are (1) a **systemic contradiction** between the "no greyed-out buttons" rule and the deliberate build-74 "Funds pattern" (`.disabled` + 0.6 opacity, 21 sites) — plus the opposite failure mode where style-based disabled buttons don't dim at all, so they look live while dead; (2) **Home refetches fully on every return to the tab** and `enterHousehold` still runs its six reads sequentially (boot was fixed, join was missed); (3) a handful of **one-line-rule gaps** on merchant/fund/breakdown labels; (4) **two adjacent blue buttons** ("Create a New Expense" solid blue + "Add Recurring Expense" blue outline) with near-duplicate labels. Two small lineLimit fixes were applied in `SharedViews.swift` (the only file this sweep edits).

## Fixes applied on this branch

| # | File:line | Change |
|---|---|---|
| F-S1 | `ios-clone/OnBudget/SharedViews.swift` (PinnedPageHeader) | Page title `Text(title)` had no `lineLimit` — a long page title could wrap/clip. Added `.lineLimit(1)`. |
| F-S2 | `ios-clone/OnBudget/SharedViews.swift` (PageSelectControl) | Tab label `Text(tab.rawValue)` had no `lineLimit`. Added `.lineLimit(1)`. |
| F-S3 | `ios-clone/OnBudget/SharedViews.swift` (SegmentedPill) | Segment option label had no `lineLimit`. Added `.lineLimit(1)`. |
| F-S4 | `ios-clone/OnBudget/SharedViews.swift` (header comment) | Comment said "Top Up Budget" — corrected to "Top Up Allowance" (comment only, no behaviour). |

No other files were edited. Everything else below is **report-only** (another auditor's file, or an owner-pick).

---

## (a) One-line rule — labels / button labels / names must be one line, never wrap or clip

Checked clear: transaction rows (merchant title, amount, date — `TransactionRowView.swift:194,270,289`), `ToastBanner` (`SharedViews.swift`, `lineLimit(1)` + tail truncation), `SheetHeader` title (`lineLimit(1)` + `minimumScaleFactor(0.8)`), Actions-sheet labels (`TransactionActionsSheet.swift:660-1352`, all `lineLimit(1)` + minScale), Funds activity rows (`FundsShared.swift:884-907`), Review rows (`ReviewView.swift:1274,1308`), Home amounts (`HomeView.swift:1681-1682,1950,2122+`, `lineLimit(1)` + minScale).
Intentional exceptions (NOT findings — owner decided Nov 20, 2026 that fund names wrap rather than shrink): `HomeView.swift:2384` and `:3213`, `FundsShared.swift:1453` — fund-card titles use `lineLimit(2)` deliberately.

| # | Sev | Where | What | Proposed fix |
|---|---|---|---|---|
| A1 | Med | `OnBudget/Settings/MerchantListView.swift:283-290` | Merchant row name (`displayMerchant(entry.displayName)` + scope label) and `detailLine` have **no** `lineLimit`. A long ALL-CAPS merchant name wraps to 2 lines and grows the row. | Add `.lineLimit(1)` to both Texts. |
| A2 | Med | `OnBudget/Funds/FundsShared.swift:1083-1094` (`FundsBreakdownRow`) | Label and value have **no** `lineLimit`. Long labels ("Less Carried Debt Payment", custom fund names in "Less \<name\> Payment") wrap to 2 lines inside the breakdown. | Add `.lineLimit(1)` to label and value. (Funds agent's file — report only.) |
| A3 | Low | `OnBudget/Transactions/AddTransactionView.swift:718` | "Give to \\(charityName)" — 22pt bold, custom charity name, no `lineLimit`. A long custom name wraps. | Add `.lineLimit(1)` + `.minimumScaleFactor(0.8)`. |
| A4 | Low | `OnBudget/Transactions/AddTransactionView.swift:296-300` (`optionRow`) | Title/subtitle have no `lineLimit`. Current titles are short fixed strings, so low risk. | Add `.lineLimit(1)` to both for safety. |
| A5 | Low | `OnBudget/Transactions/TransactionRowView.swift:241-282` | Bottom badge HStack: "Transfer" / "Refunded" / state word / "· Split" have no `lineLimit` (only the event-fund label at :270 and the date at :289 do). With a long event-fund name the badges squeeze the date, which then truncates. | Add `.lineLimit(1)` to the badge Texts. |
| A6 | Low | `OnBudget/HomeView.swift:1681` | Hero amount uses `.minimumScaleFactor(0.5)` — on the narrowest phones a large amount can shrink to half size rather than truncating. By design (amount must fit), but 0.5 is the loosest floor in the app (most others are 0.7–0.85). | Owner pick: raise floor to 0.7, or leave. No change proposed unilaterally. |

## (b) Button groups — no two adjacent buttons sharing a colour or looking very similar

Checked clear (distinct treatments): Merchant editor Choose / Change Icon / Remove Icon — Outline blue / Tertiary grey / Danger soft-red (`MerchantEditorView.swift:1399-1410`); member rows grey + red `MemberActionButtonStyle` (`MembersSettingsView.swift:855-863`); Actions-sheet `TwoButtonRow` Primary + Tertiary and FundsDanger + Tertiary (`TransactionActionsSheet.swift:2065,2138`); Save Name / Save Email use the same style but are **not adjacent** (separated by the Email field, each the action below its field — `ProfileSettingsView.swift:354,367`); `TransactionsView.swift:921,929` are mutually exclusive `if/else` branches (only one renders).

| # | Sev | Where | What | Proposed fix |
|---|---|---|---|---|
| B1 | Med | `OnBudget/Funds/FundsView.swift:3764-3771` | "Create a New Expense" (Primary, solid `#2f6bff`) stacked directly above "Add Recurring Expense" (Outline, brand-blue border + blue text) — **two adjacent blues**, with near-duplicate labels. The file comment claims they "never share a treatment", but under the strengthened Nov 23 rule ("no 2 may share the same color OR look very similar") a solid-blue button above a blue-outline button reads as two blues. | Make the second button Tertiary grey (or InkOutline) and disambiguate the labels (e.g. "Tag a Charge as Recurring"). Owner pick. |
| B2 | Low | `OnBudget/Funds/ReviewView.swift:916-924` ("Same Merchant" / "Separate"), `OnBudget/Funds/ExpensesViews.swift:251-258`, `OnBudget/Settings/SettingsShared.swift:424-436` | Same Primary-solid-blue + Outline-blue pattern. This is the established "distinct outline" treatment, so it may be exactly what the owner wants — but it is the same two-blues shape as B1. | Owner pick: keep the Primary+Outline pair as the sanctioned pair, or switch secondaries to Tertiary grey / InkOutline app-wide. Do not change unilaterally. |
| B3 | Low | `OnBudget/HomeView.swift:2007,2018` | "Try Again" (Tertiary) renders **above** "Set Your Weekly Allowance" (Primary) when both conditions hold (allowance read error + never-set admin) — primary-second ordering contradicts "primary first". Rarely co-visible. | Render the Primary button first, or leave (conditional siblings, not a row). |

## (c) Greyed-out / disabled buttons — rule: only buttons that work, no greyed-out buttons

62 `.disabled(...)` sites found. Two opposite failure modes exist in one codebase:

| # | Sev | Where | What | Proposed fix |
|---|---|---|---|---|
| C1 | Med | 21 sites incl. `OnBudget/Funds/FundsShared.swift:74,106,140,183,223,259,285,336,381,414,531,564,591,733,761` (every `Funds*Button` does `.disabled(isBusy).opacity(isBusy ? 0.6 : 1.0)`), `OnBudget/Funds/ReviewView.swift:1037,1069`, `OnBudget/Settings/CSVImportView.swift:360`, `OnBudget/Transactions/TransactionExportView.swift:213`, `OnBudget/Transactions/TransactionsView.swift:1364` | The deliberate build-74 "Funds pattern": disabled buttons are **rendered dimmed to 0.6 opacity — visibly greyed-out**. Busy-dim is transient (communicates "working"), but invalid-dim is persistent: Apply / Generate / Confirm Import stay greyed-out while the input is empty/invalid, and a tap does nothing (only an error box explains why). This is in direct tension with the Nov 13 rule "no greyed-out buttons — only buttons that work". | **Owner pick required.** Either (i) keep busy-dim, replace invalid-dim with enabled buttons that show the red error toast on tap; or (ii) amend the rule to bless dimming as the in-flight/invalid signal. Do not change unilaterally — this is a behaviour/visual decision. |
| C2 | Med | `OnBudget/Funds/FundsView.swift:3702` | Recurring-expense row Button is `.disabled(!viewModel.context.isAdmin)`. Non-admins see a normal tappable-looking row that **does nothing on tap, with no feedback**. (Also a (f) dead-tap.) | Render the row as plain non-button content for non-admins, or show a red toast ("Only the admin can edit expenses."). |
| C3 | Low | Most `.disabled(isWorking)` / `.disabled(busy)` sites on `PrimaryButtonStyle` / `TertiaryButtonStyle` buttons (e.g. `OnBudget/AppShellView.swift:630` sync button, `OnBudget/AuthViews.swift:422,496,821,957,995,1215`, `OnBudget/Transactions/TransactionActionsSheet.swift:1635-2120`, `OnBudget/Transactions/AddTransactionView.swift:567,797`) | The custom button styles ignore `configuration.isEnabled`, so these disabled buttons **do not dim at all** — they look fully live while a tap is silently swallowed. Opposite of C1: same rule, two inconsistent treatments. | Pick one consistent treatment app-wide (see C1) and apply it in the shared styles. |
| C4 | Clear | `OnBudget/Settings/MerchantEditorView.swift:977,1670`, `OnBudget/Settings/MerchantListView.swift:337` | `.disabled(true)` is on **skeleton containers**, not buttons — skeletons correctly untappable. Not a violation. | — |
| C5 | Low | `OnBudget/Transactions/TrashView.swift:145` | Restore button disabled while that row is restoring (transient, plain style, no dim). Tap ignored once. Acceptable. | — |

## (d) Toasts — top, one line, slim; failures red, never green, never silent

Checked clear: `ToastBanner` (`SharedViews.swift:1430+`) is a top popup, one line (`lineLimit(1)` + tail truncation), slim (6pt vertical padding, hugging pill, 16pt side margins), auto-dismiss 4s, tap-anywhere dismiss via simultaneous gesture (the Nov 30 freeze fix — the tap catcher no longer blocks the page). `ToastManager.show` defaults to `.info` (the Nov 12 SH-P2-1 fix — plain info no longer goes green). Overlays are attached at the shell root (`AppShellView.swift:227,420`), inside every sheet/cover that fires toasts (`TransactionsView.swift:361,376,389,407` — Filters/Add/Trash/Export covers, one visible at a time), Settings (`SettingsView.swift:229`), Auth (`AuthViews.swift:282`), and the app root (`ContentView.swift:41`, disabled in `.app` phase to avoid double-render). No bottom or centred toasts found. 28 error-toast call sites (`showError` / `kind: .error`) sampled — failures consistently surface red.

| # | Sev | Where | What | Proposed fix |
|---|---|---|---|---|
| D1 | Low | `OnBudget/AppState.swift:843-856` (`registerPushToken`) | Push-registration failure is **fully silent** (`catch { // Silent: best-effort }`). If registration keeps failing, nothing anywhere surfaces it — the "delivery not yet proven" state persists invisibly. | Surface once in Settings → Notifications (or log to Activity) after repeated failures. Low — push is best-effort by design. |
| D2 | Clear | All other empty `catch {}` sites sampled (41 flagged, all read) | All documented best-effort: push-notify after success (`FundsViewModel.swift:351`, `HouseholdViews.swift:398`, `MembersSettingsView.swift:385` inner), audit write (`FundsViewModel.swift:1703`), background bank sync (`HomeView.swift:759` — hourly cron is the backstop, manual sync surfaces errors), fail-open to Plaid Link (`ConnectedAccountsView.swift:298`), icon fetch (`TransactionIconView.swift:294`), widget refresh (`WidgetBackgroundRefreshTask.swift:52`), best-effort institution map (`TransactionsViewModel.swift:1209`). No user-facing action was found that fails silently without a toast/alert/error box. (The `MembersSettingsView.swift:385` success toast initially looked unconditional — it is inside the `do` after the remove succeeds; the `catch` shows `.removeFailed`.) | — |
| D3 | Note | `OnBudget/SharedViews.swift` (`DismissableErrorBox`) | Error boxes auto-dismiss after 4s like toasts; a user looking away misses both. Per the Nov 11 rule (errors must not linger), this is compliant — recorded only. | — |

## (e) Loading — spinners, "Loading…" strings, skeletons mirroring the loaded page

Checked clear: **zero** user-facing "Loading…" strings (only `accessibilityLabel("Loading…")` labels); **zero** ProgressViews on loading screens. `LoadingView` is the branded splash (logo + rotating arc — the owner-approved branded exception, build 66). Skeleton ↔ loaded counts match on Home Recent (fitted count = loaded count, `HomeView.swift:3560+`), Transactions (10 iPhone / 16 iPad, `TransactionsView.swift:878`), Activity (page-filling via `SkeletonFill.rows`, `ActivityView.swift:378`), Review page (4 cards, `ReviewPageView.swift:113`), Funds savings (4 + 2 rows, `FundsView.swift:2267`).

| # | Sev | Where | What | Proposed fix |
|---|---|---|---|---|
| E1 | Low | `OnBudget/Settings/MerchantEditorView.swift:1392` | `ProgressView()` while an icon uploads — the **only raw spinner in the app UI**. | Replace with a `SkeletonBlock` or the button's busy label. |
| E2 | Low | `OnBudget/Settings/ConnectedAccountsView.swift:736` (2 rows), `OnBudget/Settings/MembersSettingsView.swift:752` (2 rows), `OnBudget/Settings/EmailAlertsView.swift:610` (1 row) vs the Nov 26 rule "skeletons must fill the whole visible page" | Direct tension: Nov 30 owner-approved items set **representative** counts (2 accounts / 2 members / 1 connection) because the loaded page is that short; the standing rule as written demands page-filling. Both positions are documented in the code. | Coordinator: confirm which rule governs. No code change until decided. |
| E3 | Low | `OnBudget/Settings/MerchantListView.swift:306` | Merchant skeleton is a fixed 6 rows; a household with many merchants loads a much longer list, so the skeleton under-fills. | Use `SkeletonFill.rows` (page-filling) or a representative count per the E2 decision. |
| E4 | Low | `OnBudget/SharedViews.swift:2024-2030` (`SkeletonFill.rows`) | Uses `UIScreen.main.bounds.height` — deprecated, scene-unaware; wrong in iPad multitasking / split view (skeleton count computed for the full screen, not the visible pane). | Measure with `GeometryReader` instead. Shared infra — proposed, not applied (behaviour change; needs coordinator sign-off). |

## (f) Dead buttons — empty / no-op actions, tappable rows that do nothing

Checked clear: **no** empty-action Buttons exist outside `.alert` dismiss buttons — all ~30 `Button("OK") {}` / `Button("Close", role: .cancel) {}` are standard alert dismissals, not dead buttons. No `TODO` / "coming soon" / unimplemented actions found in app code. Sheet/cover close and back buttons are all wired.

| # | Sev | Where | What | Proposed fix |
|---|---|---|---|---|
| F1 | Med | `OnBudget/Funds/FundsView.swift:3702` | Same as C2: non-admin expense row is a Button that does nothing when tapped. | See C2. |

## (g) Performance — boot, tab switches, search, delays, N+1, favicon fan-out

**Measured (test household, read-only SQL):** 1,037 transactions. Representative page query (`transactions`, household filter, `ORDER BY date DESC, created_at DESC LIMIT 100`) — **Execution Time 0.687 ms, Planning Time 5.189 ms**. The DB is fast; cost is round trips + payload, not query time. Whole-history loads (Funds refresh via `fetchAllPages`, 1000-row pages; Tzedaka mode; export) pull ~1,037 rows on this household — acceptable now, worth watching at 10k-row scale.

**Sleep inventory (all 17 sites accounted for):** search debounce 250 ms (`TransactionsViewModel.swift:966`); toast-after-dismiss 350 ms (`MerchantEditorView.swift:441`, `SettingsView.swift:360`); tour re-scroll settle 400 ms ×2 (`WalkthroughTour.swift:1391,1404`); compute-week retry backoff 500 ms (`EdgeFunctions.swift:395`); icon-fetch retry 1 s (`TransactionIconView.swift:298`); resend-countdown 1 s ticks (`AuthViews.swift:1111`); copy-confirm 2 s (`MembersSettingsView.swift:456`); toast auto-dismiss 4 s (shared `ToastStyle.autoDismissSeconds`); boot preload hold up to 1.5 s (see G9). No sleep blocks data loading except G9.

| # | Sev | Where | What | Proposed fix |
|---|---|---|---|---|
| G1 | Med | `OnBudget/AppShellView.swift:269-303` | **Home refetches fully on every return to the tab** — `Task { await homeViewModel?.refresh() }` on each `.home` activation, with no staleness guard. Each return re-runs the compute-week edge call + ~15 parallel PostgREST reads, even seconds after the last refresh. Refresh keeps last-known values on screen (no flicker), so the cost is battery / network / server, not UX. | Skip the refresh when the last successful refresh is < ~30–60 s old (mirror the Review page's 60 s guard, `FundsViewModel.refreshReview`), or refresh only when a dirty flag is set. |
| G2 | Med | `OnBudget/AppState.swift:636-646` (`enterHousehold`) | The six household reads (name → fund names → fund icons → fund prominence → fund hidden) still run **sequentially**. `boot()` was parallelised Dec 1 (`AppState.swift:575-586`, `async let` ×6) but the create/join path was missed — 5 extra serial round trips on every join. | Same `async let` pattern as `boot()`. |
| G3 | Low | `OnBudget/Transactions/TransactionsViewModel.swift:789-793` | Post-row "extras" (`loadAllowanceState` → `loadInstitutionMap` → `loadEventFunds` → `loadSplits` → `refreshRuleIcons`) run **sequentially** — 5 serial round trips per list load. Mitigated: they run in a detached extras Task, so the list itself never waits on them. | Parallelise with `async let` / `TaskGroup`. |
| G4 | Low | `OnBudget/Transactions/TransactionsViewModel.swift:1227-1243` (`refreshRuleIcons`) | Up to **10 sequential** `resolve-merchant-domain` edge calls per load (one per unknown merchant). Server caches repeats, but a fresh household pays 10 serial round trips. | Parallelise with a `TaskGroup`, keep the 10-cap. |
| G5 | Low | `OnBudget/HomeView.swift:440-446` (`eventFundsTask`) | **N+1:** one `eventFundTransactions(fundId:)` call per active fund, sequential inside the task. N is usually 1, so cheap today. | Fetch per-fund tags in parallel (`TaskGroup`) when >1 fund is active. |
| G6 | Low | `OnBudget/Transactions/TransactionsViewModel.swift:1196-1210` (`loadInstitutionMap`) | Two reads sequential (institutions, then masks) + O(n·m) `pairs.first(where:)` loop. Trivial N — hygiene only. | `async let` the two reads; build a `[itemId: name]` dict once. |
| G7 | Low | `OnBudget/Transactions/TransactionsViewModel.swift:860-905` (`fetchPageBatch` / auto-fill) | Filtered auto-fill fetches 4 pages concurrently per batch (good) but loops batches until the filter fills — a rare filter can walk many 100-row pages. | Note only; acceptable at current scale. |
| G8 | Low | `OnBudget/Transactions/TransactionIconView.swift:285-298` | Favicon fetch sleeps **1 s between retries** per icon. Rows show the monogram meanwhile, so the UI is unaffected; a failing icon just holds its loader task. | Note only. |
| G9 | Info | `OnBudget/AppState.swift:611-617` | Boot holds the splash **up to 1.5 s** polling (`while` + 100 ms sleeps) for Home to load. Deliberate owner rule (build 34 — "a bit too long" at 2 s, cut to 1.5 s). Cost: worst-case +1.5 s to launch; benefit: Home arrives ready instead of skeleton-filled. | Not a violation — recorded. |
| G10 | Info | Search / filter | Search is debounced 250 ms and filters **client-side over already-loaded rows** — no refetch per keystroke. Recompute over ≤100 rows (full history in Tzedaka mode) is trivial. No finding. | — |
| G11 | Info | Favicon fan-out | Well contained: in-memory + on-disk cache, per-session domain-lookup dedupe (`TransactionIconLookup.lookupDomain`), 10-lookup cap per load, monogram fallback while loading, rows never wait on icons. No finding. | — |
| G12 | Info | Tab-switch refetch (others) | Transactions auto-syncs on appear but throttled to once per 5 min (`TransactionsView.swift:139-145`); Funds loads once in `.task` + event-funds-only refresh on appear (`FundsView.swift:566-588`). Both fine. | — |

**Overlaps (owned elsewhere — listed only, not fixed):** Funds 15 s load — `FundsViewModel.loadReviewCore` (`FundsViewModel.swift:547-575`) awaits 9 review queues **sequentially** (restorations → held → pending duplicates → resolved duplicates → P2P → resolved P2P → pairs → split refunds → decided split refunds); the top-level `refresh()` is parallel, the core is not. Funds agent owns this. Ordering agent owns counts-as/expense ordering + auto-merge. Alignment agent owns expanded-row alignment + list scroll glitch. Blank merchant editor already fixed in 136.

## (h) Text — "budget" → "allowance", Title Case headlines, redundant explainers

Checked clear: the visible app already says "allowance" everywhere that matters — "Top Up Allowance" (`FundsRulesView.swift:1000`), "Adjust This Week's Allowance" (`:1132`, button `:957`), "Set Your Weekly Allowance" (`HomeView.swift:2013`), "Weekly Allowance Calculator" (`FundsView.swift:3035`), "Under Allowance By" (`FundsView.swift:2685`), "Over Allowance" / "Allowance Increased" (`NotificationsSettingsView.swift:130-131`). `SheetHeader` applies `TitleCase.apply` centrally (69 call sites); no headline Title Case violation found in sampled titles. No clear-cut redundant explainer found — the longest paragraphs (AuthViews reset steps, CharityIncomeForm rate note) carry instructions the title doesn't.

| # | Sev | Where | What | Proposed fix |
|---|---|---|---|---|
| H1 | Low | `ios-clone/OnBudgetKit/Sources/API/Models.swift:973` | `FundDescriptor.spending` is named **"Weekly Budget"**. Downgraded: it has **no usages** outside `Models.swift` (dead code — the displayed name is `FundSectionID.spending.displayName` = "Spending", `FundsView.swift:82-85`), and UI tests already assert "Weekly Budget" is not visible on Home. | Rename to "Weekly Allowance" (or delete the dead descriptors) for consistency. One-word change in the kit — propose, don't apply unilaterally (kit is shared; needs the coordinator's call). |
| H2 | Low | `ios-clone/OnBudgetKit/Sources/Notifications/NotificationPreferences.swift:141,153` | Kit `toggles` labels read **"Over Budget"** / **"Budget Increased"**. Downgraded: the Settings view defines its own correct labels (`NotificationsSettingsView.swift:130-131`) and the kit array appears **unused** (no call site found). | Rename the kit labels to match the view, or delete the dead array. |
| H3 | Low | Comment-only "budget" strings | `FundsRulesView.swift:971,1051-1052`, `FundsView.swift:1088,1122`, `FundsViewModel.swift:297,1159`, `PostgrestClient.swift:1171`, `WeeklyBudgetTopup.swift:5`, `OnBudgetButtons.swift:12`, `HomeView.swift:3721,4051`, `SpendingProgress.swift:14` — comments/docs only, never rendered. (The one in `SharedViews.swift`'s header comment was fixed as F-S4.) | Tidy opportunistically; not required. |

## What I could NOT verify

- **Nothing on device.** No iPhone/iPad run was possible from this session: all one-line / truncation / button-colour / skeleton-shape findings are from code reading, not rendered pixels. In particular B1/B2 (do the two blues actually read as "very similar" on screen?), A1/A2 (does the wrap actually happen at real widths?), and E2 (do the representative skeletons read as too short?) need the owner's eye on a phone.
- **No compile run** (coordinator runs it — shared concurrency group).
- **No live edge-function timing.** Server-side timings are SQL-only (0.69 ms page query); compute-week / plaid-sync / gmail-poll latencies were not measured — G1/G2 costs are round-trip counts, not measured milliseconds.
- **Toast double-render risk** was checked by attachment points only (shell root + one cover at a time); simultaneous presentation of two covers was not exercised.

## Handoff notes for the coordinator

1. **C1 is the one decision that blocks a clean sweep:** the "no greyed-out buttons" rule and the build-74 Funds pattern (dim-to-0.6) cannot both stand. Needs the owner's pick before any agent touches the 21 sites.
2. **B1/B2 likewise need the owner's eye** — Primary+Outline is the app's sanctioned pair; only he can say whether it reads as "two blues".
3. **E2 is a rule conflict, not a bug:** Nov 26 "fill the page" vs Nov 30 "representative rows" — confirm which governs before anyone re-counts skeletons.
4. Suggested fix order (effort/impact): G2 (parallelise `enterHousehold`, small + safe) → A1/A2 (two `lineLimit(1)`s) → G1 (Home staleness guard) → G3/G4 (parallelise extras + rule-icon lookups) → C2/F1 (non-admin dead row).
