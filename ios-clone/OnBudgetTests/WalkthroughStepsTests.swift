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
                      "Settings",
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
        XCTAssertEqual(TourStep.bankSync.settingsSubpage, .connections)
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

extension WalkthroughStepsTests {
    /// Owner, Dec 17, 2026: Export format choices sit up top
    /// with the preview underneath; Review steps say how you
    /// get there (tap the Needs Review banner); no Sign Out /
    /// Delete Account step anywhere in the tour.
    func testExportAndReviewWordingAndNoProfileStep() {
        XCTAssertTrue(TourStep.export.line.contains("up top"))
        XCTAssertTrue(TourStep.export.line.contains("preview underneath"))
        XCTAssertFalse(TourStep.export.line.contains("preview below"))
        for step in [TourStep.reviewDuplicates, .reviewRefunds] {
            XCTAssertTrue(step.line.contains("tapping the Needs Review banner"), "\(step)")
        }
        let text = TourStep.allCases.map { $0.title + " " + $0.line }.joined(separator: " ")
        XCTAssertFalse(text.contains("Sign Out"))
        XCTAssertFalse(text.contains("Delete Account"))
    }

    /// Export sheet (owner, Dec 17, 2026): controls capped at
    /// the top so the preview always keeps a bounded slice —
    /// never pushed offscreen, never filling the sheet.
    func testMerchantEditorViaActionsAndSplitStep() {
        // Editor shown via Actions only; the Merchant page is
        // mentioned as listing all merchants and rules.
        XCTAssertTrue(TourStep.merchantEditor.line.contains("Actions"))
        XCTAssertTrue(TourStep.merchantEditor.line.contains("Edit Merchant"))
        XCTAssertTrue(TourStep.merchantRules.line.contains("all your merchants and their rules"))
        XCTAssertEqual(TourStep.merchantEditor.sheet, .actions)
        XCTAssertEqual(TourStep.actionsSplit.sheet, .actions)
        XCTAssertTrue(TourStep.actionsSplit.line.contains("Spending"))
        XCTAssertTrue(TourStep.actionsSplit.line.contains("Tzedaka"))
        XCTAssertTrue(TourStep.actionsSplit.line.contains("Exclude"))
    }

    func testSearchFiltersTwoSpotlightBoxes() {
        XCTAssertEqual(TourStep.searchFilters.anchor, .searchBar)
        XCTAssertEqual(TourStep.searchFilters.secondaryAnchor, .filtersButton)
        for step in TourStep.allCases where step != .searchFilters {
            XCTAssertNil(step.secondaryAnchor, "\(step)")
        }
    }

    func testExportControlsHeightBounded() {
        // Small phone: controls capped, preview keeps room.
        XCTAssertEqual(ExportSheetLayout.controlsHeight(availableHeight: 460), 300)
        // Regular phone: near-full controls, preview remains.
        let phone = ExportSheetLayout.controlsHeight(availableHeight: 646)
        XCTAssertLessThan(phone, 646 - 120)
        // iPad: hard cap, preview gets the rest.
        XCTAssertEqual(ExportSheetLayout.controlsHeight(availableHeight: 1000), 470)
    }
}
