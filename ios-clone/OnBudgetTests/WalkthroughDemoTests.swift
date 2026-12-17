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

    func testEveryStepAnchoredExceptWelcomeOverviewsClose() {
        let unanchored: Set<TourStep> = [
            .welcome, .homePage, .transactionsPage, .fundsPage, .close,
        ]
        for step in TourStep.allCases {
            if unanchored.contains(step) {
                XCTAssertNil(step.anchor, "\(step) should have no spotlight")
            } else {
                XCTAssertNotNil(step.anchor, "\(step) must spotlight a real demo element")
            }
        }
    }

    func testStepsGroupedByPageInVisualOrder() {
        let steps = TourStep.allCases
        func index(_ s: TourStep) -> Int { steps.firstIndex(of: s)! }
        // Home: banner above the hero, widget preview last.
        XCTAssertLessThan(index(.homeBanners), index(.spendingNumber))
        XCTAssertLessThan(index(.charityCard), index(.widget))
        XCTAssertLessThan(index(.widget), index(.transactionsPage))
        // Transactions header/search, then banner, Review, row.
        XCTAssertLessThan(index(.searchFilters), index(.needsReview))
        XCTAssertLessThan(index(.needsReview), index(.reviewDuplicates))
        XCTAssertLessThan(index(.reviewRefunds), index(.openRow))
        XCTAssertLessThan(index(.openRow), index(.fundsPage))
        // Funds in demo card order: Spending/Calculator, Extra
        // Spending, Tzedaka, Debt, event funds below the cards.
        XCTAssertLessThan(index(.calculator), index(.savingsCard))
        XCTAssertLessThan(index(.extraSetAside), index(.savingsActions))
        XCTAssertLessThan(index(.savingsActions), index(.charityRules))
        XCTAssertLessThan(index(.charityIncome), index(.debtCard))
        XCTAssertLessThan(index(.debtRule), index(.surplusChoice))
        XCTAssertLessThan(index(.surplusChoice), index(.debtActions))
        XCTAssertLessThan(index(.debtActions), index(.eventFunds))
        XCTAssertLessThan(index(.eventFunds), index(.connectBank))
        // Calculator rows in sheet order.
        XCTAssertLessThan(index(.calcIncome), index(.calcExpenses))
        XCTAssertLessThan(index(.calcExpenses), index(.calcCharity))
        XCTAssertLessThan(index(.calcCharity), index(.calcHousehold))
        // Settings: bank card, its Sync button, email, profile, help.
        XCTAssertLessThan(index(.connectBank), index(.bankSync))
        XCTAssertLessThan(index(.bankSync), index(.connectEmail))
        XCTAssertLessThan(index(.profileSettings), index(.helpReplay))
        XCTAssertEqual(steps.last, .close)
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
