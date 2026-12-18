import XCTest
@testable import OnBudget

/// Full app walkthrough (owner, Dec 16, 2026 — Abi can't
/// figure out how to use it all): every topic has a plain
/// step, in page order, with a title and progress. Pure
/// logic, no network, no mutation.
final class WalkthroughStepsTests: XCTestCase {

    func testEveryStepHasTitleAndPlainLine() {
        for step in TourStep.allCases {
            XCTAssertFalse(step.title.isEmpty, "\(step) title")
            XCTAssertGreaterThan(step.line.count, 30, "\(step) line")
        }
    }

    func testCoversWholeApp() {
        let text = TourStep.allCases.map { $0.title + " " + $0.line }.joined(separator: " ")
        for topic in ["widget", "Extra Spending", "event fund", "Search", "Filters",
                      "duplicate", "Refund", "Merchant", "Weekly Allowance", "debt",
                      "Set-Aside", "Tzedaka", "income", "Connect your bank", "Sync",
                      "Profile", "Delete Account", "Settings",
                      "Overspent (Past)", "PDF", "Excel", "Word", "preview",
                      "Split", "Exclude", "Tag", "Edit Merchant", "recurring",
                      "invite code", "Share", "Admin", "Members", "Calculator"] {
            XCTAssertTrue(text.localizedCaseInsensitiveContains(topic), "missing \(topic)")
        }
    }

    func testPageOrderAndSettingsSections() {
        let steps = TourStep.allCases
        XCTAssertEqual(steps.first, .welcome)
        XCTAssertEqual(steps.last, .close)
        func index(_ s: TourStep) -> Int { steps.firstIndex(of: s)! }
        // Owner final order (Dec 17, 2026): Home+Calculator,
        // Transactions+Actions+Export+Review, Funds, Settings.
        XCTAssertLessThan(index(.calcApply), index(.charityCard))
        XCTAssertLessThan(index(.widget), index(.transactionsPage))
        XCTAssertLessThan(index(.export), index(.actionsCounting))
        XCTAssertLessThan(index(.reviewRefunds), index(.fundsPage))
        XCTAssertLessThan(index(.addEventFund), index(.savingsCard))
        XCTAssertLessThan(index(.profileSettings), index(.householdInvite))
        XCTAssertEqual(TourStep.bankSync.settingsSubpage, .connections)
        XCTAssertEqual(TourStep.profileSettings.settingsSubpage, .profile)
        XCTAssertEqual(TourStep.helpReplay.settingsSubpage, .app)
        XCTAssertEqual(TourStep.helpReplay.sheet, .settings)
    }

    @MainActor
    func testProgressAndNavigationState() {
        let tour = TourState()
        tour.start()
        XCTAssertTrue(tour.isActive)
        XCTAssertEqual(tour.stepNumber, 1)
        XCTAssertEqual(tour.steps.count, TourStep.allCases.count)
        tour.end()
        XCTAssertFalse(tour.isActive)
    }
}
