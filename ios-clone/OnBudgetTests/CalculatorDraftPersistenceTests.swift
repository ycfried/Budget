import XCTest
@testable import OnBudget
import OnBudgetKit

/// Calculator draft persistence (Dec 9, 2026 — N-F7): the
/// Savings-plan draft used to live only in state, so a background
/// reload re-read the last APPLIED value and silently discarded a
/// typed-but-unapplied amount, while the set-aside draft survived
/// (it persisted on change). The draft now persists on change
/// through `WeeklyBudgetCalculatorContent.persistDrafts`, like the
/// set-aside draft. These tests pin the persisted key set against
/// an isolated UserDefaults suite — the same keys `init`/`load`
/// read back — so a dropped key cannot silently reintroduce the
/// discard.
final class CalculatorDraftPersistenceTests: XCTestCase {
    private var defaults: UserDefaults!
    private var householdId: UUID!

    override func setUp() {
        super.setUp()
        defaults = UserDefaults(suiteName: "com.onbudget.tests.calculator-drafts")!
        householdId = UUID()
    }

    override func tearDown() {
        defaults.removePersistentDomain(forName: "com.onbudget.tests.calculator-drafts")
        defaults = nil
        householdId = nil
        super.tearDown()
    }

    private func key(_ field: String) -> String {
        "hb-budget-calc-\(householdId.uuidString)-\(field)"
    }

    private func persist(
        charityText: String = "", weeklySavingsText: String = "",
        savingsPlanText: String = "", lifestyle: LifestyleHoldback = .regular,
        customHoldbackText: String = "", householdSize: Int = 1
    ) {
        WeeklyBudgetCalculatorContent.persistDrafts(
            charityText: charityText, weeklySavingsText: weeklySavingsText,
            savingsPlanText: savingsPlanText, lifestyle: lifestyle,
            customHoldbackText: customHoldbackText, householdSize: householdSize,
            householdId: householdId, defaults: defaults
        )
    }

    // MARK: - The N-F7 regression

    /// The typed-but-unapplied Savings amount is in the store —
    /// a reload re-reading the stored values finds the draft, not
    /// the last applied value. Before the fix `save()` deliberately
    /// skipped this key, so the read-back was nil.
    func testSavingsPlanDraftPersists() {
        persist(savingsPlanText: "25.00")
        XCTAssertEqual(defaults.string(forKey: key("savings-plan")), "25.00")
    }

    /// The set-aside draft still persists alongside it — the fix
    /// adds the Savings key, it does not move the existing ones.
    func testSetAsideDraftStillPersists() {
        persist(weeklySavingsText: "75.00", savingsPlanText: "25.00")
        XCTAssertEqual(defaults.string(forKey: key("weekly-savings")), "75.00")
        XCTAssertEqual(defaults.string(forKey: key("savings-plan")), "25.00")
    }

    // MARK: - Round-trip

    /// Every draft survives a persist + re-read — the full key
    /// set the view's `init`/`load` reads back.
    func testAllDraftsRoundTrip() {
        persist(
            charityText: "10.00", weeklySavingsText: "75.00",
            savingsPlanText: "25.00", lifestyle: .minimalist,
            customHoldbackText: "", householdSize: 3
        )
        XCTAssertEqual(defaults.string(forKey: key("charity")), "10.00")
        XCTAssertEqual(defaults.string(forKey: key("weekly-savings")), "75.00")
        XCTAssertEqual(defaults.string(forKey: key("savings-plan")), "25.00")
        XCTAssertEqual(defaults.string(forKey: key("lifestyle")), "minimalist")
        XCTAssertEqual(defaults.string(forKey: key("custom-holdback")), "")
        XCTAssertEqual(defaults.integer(forKey: key("household-size")), 3)
    }

    /// Clearing the Savings field persists the empty draft — a
    /// reload must not resurrect the previous amount from the
    /// store (empty means $0, the Calculator's rule).
    func testClearedSavingsPlanDraftPersistsAsEmpty() {
        persist(savingsPlanText: "25.00")
        persist(savingsPlanText: "")
        XCTAssertEqual(defaults.string(forKey: key("savings-plan")), "")
    }
}
