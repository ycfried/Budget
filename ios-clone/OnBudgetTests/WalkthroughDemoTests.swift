import XCTest
@testable import OnBudget
import OnBudgetKit

/// Walkthrough demo mode (owner, Dec 17, 2026): the tour runs
/// in a seeded LOCAL demo household so every step spotlights a
/// real element — banner, duplicate, unlinked refund, event
/// fund, debt — on every phone. These tests pin: every step
/// anchored (except Welcome / page overviews / Close), steps
/// in visual page order, plain US wording, the seed contents,
/// local no-op writes, and demo exit restoring the real
/// account untouched. No network anywhere.
final class WalkthroughDemoTests: XCTestCase {

    // MARK: - Anchors + order

    func testEveryStepAnchoredExceptWelcomeOverviewsWidgetClose() {
        // Widget is text-only (owner, Dec 17, 2026): it lives
        // on the phone's Home Screen, never as a card in the
        // app, so there is nothing to spotlight.
        let unanchored: Set<TourStep> = [
            .welcome, .homePage, .widget, .transactionsPage, .fundsPage, .close,
        ]
        for step in TourStep.allCases {
            if unanchored.contains(step) {
                XCTAssertNil(step.anchor, "\(step) should have no spotlight")
            } else {
                XCTAssertNotNil(step.anchor, "\(step) must spotlight a real demo element")
            }
        }
    }

    /// Owner final order (Dec 17, 2026): Home + Calculator,
    /// Transactions + Actions + Export + Review, Funds,
    /// Settings (Connections, Profile, Household) — no page
    /// hopping.
    func testStepsGroupedByPageInVisualOrder() {
        let steps = TourStep.allCases
        func index(_ s: TourStep) -> Int { steps.firstIndex(of: s)! }
        XCTAssertEqual(steps.count, 56)
        // Home + Calculator near the beginning, before Tzedaka.
        XCTAssertLessThan(index(.homeBanners), index(.spendingNumber))
        XCTAssertLessThan(index(.weeklyCalculatorRow), index(.calcSuggestion))
        XCTAssertLessThan(index(.calcIncome), index(.calcExpenses))
        XCTAssertLessThan(index(.calcExpenses), index(.calcCharity))
        XCTAssertLessThan(index(.calcCharity), index(.calcHousehold))
        XCTAssertLessThan(index(.calcApply), index(.charityCard))
        XCTAssertLessThan(index(.charityCard), index(.widget))
        XCTAssertLessThan(index(.widget), index(.transactionsPage))
        for step in [TourStep.calcSuggestion, .calcIncome, .calcExpenses,
                     .calcCharity, .calcHousehold, .calcApply] {
            XCTAssertEqual(step.tab, .home, "\(step) belongs to Home")
            XCTAssertEqual(step.sheet, .calculator, "\(step) opens the Calculator")
        }
        // Transactions + Actions + Export + Review.
        // Visual order: header menu, Export, Review banner
        // and page, then the list row and its Actions sheet
        // (counting, Remove, Spending Fund — sheet order).
        XCTAssertLessThan(index(.searchFilters), index(.merchantRules))
        XCTAssertLessThan(index(.merchantRules), index(.export))
        XCTAssertLessThan(index(.actionsCounting), index(.actionsSplit))
        XCTAssertLessThan(index(.actionsSplit), index(.merchantEditor))
        XCTAssertLessThan(index(.merchantEditor), index(.actionsRemove))
        XCTAssertLessThan(index(.export), index(.needsReview))
        XCTAssertLessThan(index(.needsReview), index(.reviewDuplicates))
        XCTAssertLessThan(index(.reviewRefunds), index(.openRow))
        XCTAssertLessThan(index(.openRow), index(.actionsCounting))
        XCTAssertLessThan(index(.actionsCounting), index(.actionsRemove))
        XCTAssertLessThan(index(.actionsRemove), index(.actionsTagFund))
        XCTAssertLessThan(index(.actionsTagFund), index(.fundsPage))
        XCTAssertEqual(TourStep.export.sheet, .export)
        for step in [TourStep.actionsCounting, .actionsTagFund, .actionsRemove] {
            XCTAssertEqual(step.sheet, .actions)
            XCTAssertEqual(step.tab, .transactions)
        }
        // Funds in demo card order.
        XCTAssertLessThan(index(.savingsCard), index(.extraSetAside))
        XCTAssertLessThan(index(.extraSetAside), index(.savingsActions))
        XCTAssertLessThan(index(.savingsActions), index(.charityIncome))
        XCTAssertLessThan(index(.charityIncome), index(.charityRules))
        XCTAssertLessThan(index(.charityRules), index(.charityActions))
        XCTAssertLessThan(index(.charityActions), index(.debtCard))
        XCTAssertLessThan(index(.debtRule), index(.surplusChoice))
        XCTAssertLessThan(index(.surplusChoice), index(.debtActions))
        XCTAssertLessThan(index(.debtActions), index(.eventFunds))
        // The + button sits at the top of Funds.
        XCTAssertLessThan(index(.fundsPage), index(.addEventFund))
        XCTAssertLessThan(index(.addEventFund), index(.savingsCard))
        // Settings in hub order: Household, Connections,
        // Help. (No Profile / Sign Out / Delete Account step
        // — owner, Dec 17, 2026.)
        XCTAssertLessThan(index(.eventFunds), index(.householdInvite))
        XCTAssertLessThan(index(.householdInvite), index(.householdMembers))
        XCTAssertLessThan(index(.householdMembers), index(.connectBank))
        XCTAssertLessThan(index(.connectBank), index(.bankSync))
        XCTAssertLessThan(index(.bankSync), index(.connectEmail))
        XCTAssertLessThan(index(.connectEmail), index(.helpReplay))
        XCTAssertEqual(TourStep.householdInvite.settingsSubpage, .household)
        XCTAssertEqual(TourStep.householdMembers.settingsSubpage, .household)
        XCTAssertEqual(steps.last, .close)
    }

    /// Overview steps show the page BRIGHT (owner, Dec 17,
    /// 2026): no dim at all. Spotlight steps dim only outside
    /// the cutout.
    func testOverviewStepsDoNotDim() {
        for step in TourStep.allCases {
            XCTAssertEqual(step.dimsBackground, step.anchor != nil, "\(step)")
        }
        for overview in [TourStep.welcome, .homePage, .widget, .transactionsPage, .fundsPage, .close] {
            XCTAssertFalse(overview.dimsBackground, "\(overview) must stay bright")
        }
    }

    /// Buttons audit (owner, Dec 17, 2026): every action
    /// step's anchor is the button group itself, pinned here
    /// so an anchor cannot drift back to a whole card.
    func testButtonStepsAnchorTheirButtons() {
        let expected: [TourStep: TourAnchor] = [
            .charityActions: .charityActions,
            .savingsActions: .savingsActions,
            .extraSetAside: .extraSetAside,
            .charityRules: .charityRules,
            .debtRule: .debtRule,
            .debtActions: .debtActions,
            .surplusChoice: .surplusChoice,
            .weeklyCalculatorRow: .weeklyCalcRow,
            .connectBank: .bankConnection,
            .bankSync: .bankSyncButton,
            .connectEmail: .emailAlerts,
            .searchFilters: .searchBar,
            .merchantRules: .merchantsChip,
            .export: .exportChoices,
            .actionsSplit: .actionsSplitFields,
            .merchantEditor: .merchantEditorFields,
            .actionsCounting: .actionsCounting,
            .actionsTagFund: .actionsTagFund,
            .actionsRemove: .actionsRemove,
            .addEventFund: .addEventFund,
            .householdInvite: .householdInvite,
            .householdMembers: .householdMembers,
            .openRow: .firstRow,
        ]
        for (step, anchor) in expected {
            XCTAssertEqual(step.anchor, anchor, "\(step)")
        }
        XCTAssertEqual(TourStep.openRow.scrollAnchor, .transactionsList)
        // Add Purchase button itself is the highlight target.
        XCTAssertEqual(TourStep.addPurchase.anchor, .addPurchase)
        XCTAssertEqual(TourStep.addDonation.anchor, .addDonation)
        XCTAssertEqual(TourStep.addIncome.anchor, .addIncome)
    }

    /// First-row spotlight never overlaps the next row; the
    /// charity/debt fallback pad stays (Dec 17, 2026).
    func testFirstRowSpotlightPadding() {
        XCTAssertEqual(TourAnchor.firstRow.fallbackBottomPad, 0)
        XCTAssertEqual(TourAnchor.firstRow.spotlightPadding, 4)
        XCTAssertEqual(TourAnchor.charityRules.fallbackBottomPad, 12)
        XCTAssertEqual(TourAnchor.debtRule.fallbackBottomPad, 12)
        XCTAssertEqual(TourAnchor.charityActions.spotlightPadding, 10)
    }

    /// Tooltip placement (Dec 17, 2026): below when it fits,
    /// above when below does not, clamped fully inside the
    /// container for a tall sheet target — never clipped.
    func testTooltipPlacementNeverClips() {
        // Below fits.
        XCTAssertEqual(
            TourTooltipPlacement.cardTop(containerHeight: 800, target: CGRect(x: 0, y: 100, width: 300, height: 60), cardHeight: 160, bottomInset: 0),
            184)
        // Below does not fit, above does.
        XCTAssertEqual(
            TourTooltipPlacement.cardTop(containerHeight: 800, target: CGRect(x: 0, y: 650, width: 300, height: 60), cardHeight: 160, bottomInset: 0),
            466)
        // Tall target in a sheet (Connections): clamped inside.
        let top = TourTooltipPlacement.cardTop(
            containerHeight: 700, target: CGRect(x: 0, y: 80, width: 500, height: 520),
            cardHeight: 170, bottomInset: 0)
        XCTAssertGreaterThanOrEqual(top, 8)
        XCTAssertLessThanOrEqual(top + 170, 700 - 8)
        // Overview: bottom of the container.
        XCTAssertEqual(
            TourTooltipPlacement.cardTop(containerHeight: 800, target: nil, cardHeight: 160, bottomInset: 0),
            632)
    }

    /// Tour sheets open expanded full size (Dec 17, 2026).
    func testTourSheetPresentation() {
        XCTAssertEqual(TourSheetPresentation.detents(isTourSheet: true), [.large])
        XCTAssertEqual(TourSheetPresentation.detents(isTourSheet: false), [.medium, .large])
    }

    // MARK: - Wording (plain US English)

    func testPlainUSWording() {
        let text = TourStep.allCases
            .map { $0.title + " " + $0.line }
            .joined(separator: " ")
            .lowercased()
        for banned in ["paycheque", "maths", "organisation", "organise",
                       "colour", "favourite", "behaviour", "cheque",
                       "money to giving", "add money to giving",
                       "giving rate", "giving actions"] {
            XCTAssertFalse(text.contains(banned), "British/awkward wording: \(banned)")
        }
        // The owner's naming: Add to Tzedaka, paycheck, Tzedaka.
        XCTAssertTrue(text.contains("add to tzedaka"))
        XCTAssertTrue(text.contains("paycheck"))
        XCTAssertTrue(text.contains("tzedaka"))
        XCTAssertTrue(text.contains("demo household"))
        // Widget step: text only, no fake in-app preview.
        XCTAssertNil(TourStep.widget.anchor)
        XCTAssertFalse(TourStep.widget.dimsBackground)
        XCTAssertTrue(TourStep.widget.line.contains("Home Screen"))
        XCTAssertFalse(TourStep.widget.line.lowercased().contains("preview"))
    }

    // MARK: - Seed contents through the real client queries

    @MainActor
    func testDemoSeedHasEveryElementTheTourPointsAt() async throws {
        let (client, _) = DemoHousehold.makeClient()
        let hh = DemoSeed.householdId

        let week = try await client.functions.computeWeek(householdId: hh)
        XCTAssertEqual(week.baseCents, 40000)
        XCTAssertEqual(week.carriedDebtCents, 18000)
        XCTAssertEqual(week.availableCents, 20591)
        XCTAssertEqual(week.weeklySetAsideCents, 5000)

        let (rows, _) = try await client.postgrest.transactionsPage(householdId: hh)
        XCTAssertGreaterThan(rows.count, 15)
        XCTAssertTrue(rows.contains { $0.kind == .income }, "paycheck")
        XCTAssertTrue(rows.contains { $0.kind == .charity }, "Tzedaka gift")
        XCTAssertTrue(rows.contains {
            $0.kind == .refund && $0.originalPurchaseId == nil
        }, "unlinked refund for the Home banner + Review")
        XCTAssertTrue(rows.contains {
            $0.kind == .refund && $0.originalPurchaseId != nil
        }, "linked refund for Decided")

        let notices = try await client.postgrest.moneyMoveNotices(householdId: hh)
        XCTAssertEqual(Set(notices.map(\.kind)), [.surplus, .debtPayment, .setAside])

        let duplicates = try await client.postgrest.pendingDuplicateCandidates(householdId: hh)
        XCTAssertEqual(duplicates.count, 1)

        let funds = try await client.postgrest.eventFunds(householdId: hh)
        XCTAssertTrue(funds.contains { $0.name == "Family Trip" && $0.status == "active" })
        XCTAssertTrue(funds.contains { $0.isSavings }, "Extra Spending fund row")

        let rules = try await client.postgrest.merchantRules(householdId: hh)
        XCTAssertFalse(rules.isEmpty)

        let expenses = try await client.postgrest.recurringExpenses(householdId: hh)
        XCTAssertGreaterThanOrEqual(expenses.count, 3)

        let income = try await client.postgrest.calculatorIncome(householdId: hh)
        XCTAssertFalse(income.isEmpty)

        let charity = try await client.postgrest.activeCharityIncome(householdId: hh)
        XCTAssertEqual(charity.reduce(0) { $0 + $1.committedCents }, 48000)

        let debt = try await client.postgrest.debtSettings(householdId: hh)
        XCTAssertEqual(debt?.mode, .fixed)
        XCTAssertEqual(debt?.fixedCents, 2500)

        let items = try await client.postgrest.plaidItems(householdId: hh)
        XCTAssertEqual(items.count, 1)
        let email = try await client.postgrest.emailConnections(householdId: hh)
        XCTAssertEqual(email.count, 1)

        // Demo fund names match the walkthrough wording
        // everywhere (owner, Dec 17, 2026).
        XCTAssertEqual(DemoSeed.fundNames["charity"], "Tzedaka")
        XCTAssertEqual(DemoSeed.fundNames["fund"], "Extra Spending")
        XCTAssertEqual(DemoSeed.fundNames["debt"], "Overspent (Past)")
        for notice in notices {
            XCTAssertNotEqual(notice.toName, "Debt")
        }
        XCTAssertTrue(notices.contains { $0.toName == "Overspent (Past)" })

        // Household invite + members for the sharing steps.
        let invite = try await client.postgrest.inviteCode(householdId: hh)
        XCTAssertEqual(invite, "DEMO42")
        let members = try await client.rpcs.listHouseholdMembers()
        XCTAssertEqual(members.count, 2)
        XCTAssertTrue(members.contains { $0.role == .admin })
        XCTAssertTrue(members.contains { $0.role == .member })
    }

    /// Recognized demo merchants (owner, Dec 17, 2026): every
    /// demo transaction is a real brand with a curated logo
    /// domain and a seeded logo_url — no generic Fresh Market /
    /// Corner Cafe / Gas Station monograms anywhere in demo.
    func testDemoMerchantsAreRecognizedWithRealLogos() {
        let dataset = DemoDataset()
        let rows = dataset.tables["transactions"] ?? []
        XCTAssertFalse(rows.isEmpty)
        let generic = ["FRESH MARKET", "CORNER CAFE", "CITY PHARMACY",
                       "THE BOOKSTORE", "AIRLINE TICKETS", "HOME STORE",
                       "GAS STATION", "WORK LUNCH", "LOCAL TZEDAKA FUND",
                       "PAYCHECK — WORK", "RENT"]
        for row in rows {
            let merchant = row["merchant"] as? String ?? ""
            XCTAssertFalse(generic.contains(merchant), "generic demo merchant: \(merchant)")
            let domain = TransactionIconLookup.merchantDomain(for: merchant)
            XCTAssertNotNil(domain, "no curated logo domain for demo merchant \(merchant)")
            let logo = row["logo_url"] as? String ?? ""
            XCTAssertTrue(logo.contains(domain ?? "\u{0}"),
                          "demo logo_url for \(merchant) should carry \(domain ?? "nil")")
        }
        let rules = dataset.tables["merchant_rules"] ?? []
        XCTAssertFalse(rules.isEmpty)
        for rule in rules {
            XCTAssertNotNil(rule["icon_domain"] as? String,
                            "demo merchant rule without icon domain: \(rule)")
        }
        let institution = dataset.tables["plaid_items_public"]?.first?["institution_name"] as? String
        XCTAssertEqual(institution, "Chase")
    }

    /// Demo sync timestamps are relative to open time, so the
    /// stale-sync warning never shows (owner, Dec 17, 2026 —
    /// the seed used today 12:00Z, 7am EST, stale by 10am).
    func testDemoSyncTimestampsAreRecent() {
        for hour in [0, 7, 12, 18, 23] {
            var components = DateComponents()
            components.year = 2026; components.month = 12; components.day = 17
            components.hour = hour
            let now = Calendar(identifier: .gregorian).date(from: components)!
            let dataset = DemoDataset(now: now)
            let tables = dataset.tables
            let item = tables["plaid_items_public"]?.first
            let sync = item?["last_sync_at"] as? String
            XCTAssertNotNil(sync)
            let parsed = ISO8601DateFormatter().date(from: sync!)
            XCTAssertNotNil(parsed)
            XCTAssertLessThan(now.timeIntervalSince(parsed!), 180 * 60,
                              "bank sync stale at hour \(hour)")
            let email = tables["email_connections_public"]?.first
            let poll = email?["last_poll_at"] as? String
            XCTAssertNotNil(poll)
            let pollDate = ISO8601DateFormatter().date(from: poll!)
            XCTAssertLessThan(now.timeIntervalSince(pollDate!), 180 * 60)
        }
    }

    /// Writes in demo are local no-ops: they succeed, and the
    /// seed reads back unchanged afterwards.
    @MainActor
    func testDemoWritesAreLocalNoOps() async throws {
        let (client, transport) = DemoHousehold.makeClient()
        let hh = DemoSeed.householdId
        _ = try await client.rpcs.setBaseAllowance(pHouseholdId: hh, pCents: 1)
        _ = try await client.rpcs.dismissMoneyMoveNotices(pNoticeIds: [UUID()])
        let allowance = try await client.postgrest.householdAllowance(householdId: hh)
        XCTAssertEqual(allowance.baseAllowanceCents, 40000)
        let notices = try await client.postgrest.moneyMoveNotices(householdId: hh)
        XCTAssertEqual(notices.count, 3)
        XCTAssertFalse(transport.requestPaths.isEmpty)
    }

    /// The stub honors filters / order / limit like PostgREST,
    /// so each screen's own query returns the right rows.
    @MainActor
    func testDemoTransportFilters() async throws {
        let (client, _) = DemoHousehold.makeClient()
        let refunds: [Transaction] = try await client.postgrest.fetch(PostgrestQuery(
            table: "transactions", columns: Transaction.selectColumns,
            filters: [.householdId(DemoSeed.householdId),
                      .equal("kind", "refund"),
                      .isNull("original_purchase_id", true)],
            orders: [PostgrestOrder("date", ascending: false)], limit: 50))
        XCTAssertEqual(refunds.count, 1)
        XCTAssertEqual(refunds.first?.merchant, "AMAZON")
    }

    // MARK: - Enter / exit restores the real account

    @MainActor
    func testEnterExitDemoRestoresRealState() {
        let realTransport = DemoTransport() // any local stub; never called for real data
        let realClient = SupabaseClient(store: InMemorySessionStore(), transport: realTransport)
        let realHousehold = UUID()
        realClient.restoreSession(AuthSession(
            accessToken: "real", refreshToken: "real", tokenType: "bearer",
            expiresAt: Date().addingTimeInterval(3600),
            user: AuthUser(id: UUID(), email: "real@example.com")))
        let appState = AppViewModel(client: realClient)
        appState.householdId = realHousehold
        appState.role = .admin
        appState.householdName = "Real Household"
        appState.fundNames = ["charity": "My Tzedaka"]
        appState.selectedTab = .funds
        let realHome = HomeViewModel(
            client: realClient, appState: appState, householdId: realHousehold)
        appState.homeViewModel = realHome

        appState.enterDemoMode()
        XCTAssertTrue(appState.isDemoMode)
        XCTAssertEqual(appState.householdId, DemoSeed.householdId)
        XCTAssertEqual(appState.householdName, DemoSeed.householdName)
        XCTAssertTrue(appState.activeClient !== realClient)
        XCTAssertTrue(appState.homeViewModel !== realHome)
        XCTAssertEqual(appState.fundNames, DemoSeed.fundNames)
        // Seen flag still belongs to the real household.
        XCTAssertFalse(appState.tourSeen)

        appState.exitDemoMode()
        XCTAssertFalse(appState.isDemoMode)
        XCTAssertEqual(appState.householdId, realHousehold)
        XCTAssertEqual(appState.householdName, "Real Household")
        XCTAssertEqual(appState.fundNames, ["charity": "My Tzedaka"])
        XCTAssertEqual(appState.selectedTab, .funds)
        XCTAssertTrue(appState.homeViewModel === realHome)
        XCTAssertTrue(appState.activeClient === realClient)
        XCTAssertNil(appState.demoClient)
    }
}
