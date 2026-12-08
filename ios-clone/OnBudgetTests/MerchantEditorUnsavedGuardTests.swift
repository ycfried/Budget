import XCTest
@testable import OnBudget
import OnBudgetKit

/// Unsaved-changes guard on the Merchant editor (owner, Dec 8,
/// 2026 — the KAHANS rename: the editor closed on X with
/// "KAHANS" typed and the edit vanished silently, no warning,
/// no toast). The guard's predicate is
/// `MerchantEditorViewModel.isDirty`: it must be true exactly
/// when the form differs from the loaded state in a way Save
/// would actually write — and false for a retype of the same
/// name (any case, extra spaces) or a frequency picked while
/// the kind is not Expense. The view wiring (X / swipe-down
/// → confirm; clean → close at once) rides on this predicate,
/// so pinning it pins the guard.
@MainActor
final class MerchantEditorUnsavedGuardTests: XCTestCase {
    private func makeViewModel() -> MerchantEditorViewModel {
        MerchantEditorViewModel(
            client: SupabaseClient(),
            householdId: UUID(),
            bankName: "KAHANS SUPERETTE",
            transaction: nil,
            fromTransaction: false,
            showToast: { _, _ in },
            onSaved: {},
            onRemoved: {}
        )
    }

    private func rule(
        pattern: String = "KAHANS SUPERETTE",
        matchType: String = "exact",
        display: String = "KAHANS",
        fixedKind: String? = "expense",
        p2pMethod: String? = "zelle",
        frequency: String? = "monthly",
        scope: [String]? = ["1005"],
        icon: String? = "kahanakosher.com"
    ) throws -> MerchantRule {
        var json: [String: Any] = [
            "id": UUID().uuidString,
            "household_id": UUID().uuidString,
            "pattern_text": pattern,
            "match_type": matchType,
            "display_name": display,
            "source_merchant": "KAHANS SUPERETTE",
        ]
        if let fixedKind { json["fixed_kind"] = fixedKind }
        if let p2pMethod { json["p2p_method"] = p2pMethod }
        if let frequency { json["expense_frequency"] = frequency }
        if let scope { json["scope_suffixes"] = scope }
        if let icon { json["icon_domain"] = icon }
        let data = try JSONSerialization.data(withJSONObject: json)
        return try JSONDecoder().decode(MerchantRule.self, from: data)
    }

    private func entry(rules: [MerchantRule] = []) -> MerchantEntry {
        MerchantEntry(
            displayName: rules.first?.displayName ?? "KAHANS SUPERETTE",
            bankName: "KAHANS SUPERETTE",
            originalBankName: "KAHANS SUPERETTE",
            rules: rules,
            aliases: []
        )
    }

    /// A view model loaded from the entry — the form at its
    /// saved state, so isDirty starts false.
    private func loadedViewModel(rules: [MerchantRule] = []) throws -> MerchantEditorViewModel {
        let viewModel = makeViewModel()
        viewModel.entry = entry(rules: rules)
        viewModel.resetFormFromEntry()
        XCTAssertFalse(viewModel.isDirty, "a just-loaded form is clean")
        return viewModel
    }

    func testFreshEditorIsNotDirty() {
        XCTAssertFalse(makeViewModel().isDirty)
    }

    /// The owner's case: no rule yet, bank name loaded, rename
    /// typed — dirty; the bank name retyped (any case, extra
    /// spaces) — clean again.
    func testRenameFromBankNameIsDirty() throws {
        let viewModel = try loadedViewModel()
        viewModel.displayName = "KAHANS"
        XCTAssertTrue(viewModel.isDirty, "typing a new name is dirty")
        viewModel.displayName = "KAHANS SUPERETTE"
        XCTAssertFalse(viewModel.isDirty)
        viewModel.displayName = "kahans superette"
        XCTAssertFalse(viewModel.isDirty, "the same name in another case is not dirty")
        viewModel.displayName = "KAHANS SUPERETTE "
        XCTAssertFalse(viewModel.isDirty, "a trailing space is not dirty")
    }

    func testMatchTypeAndWords() throws {
        let includesRule = try rule(
            pattern: "KAHANS SUPERETTE",
            matchType: "includes",
            fixedKind: nil, p2pMethod: nil, frequency: nil, scope: nil, icon: nil
        )
        let viewModel = try loadedViewModel(rules: [includesRule])
        XCTAssertEqual(viewModel.matchType, "includes")
        XCTAssertEqual(viewModel.matchWords, "KAHANS SUPERETTE")
        viewModel.matchWords = "KAHANS"
        XCTAssertTrue(viewModel.isDirty, "narrowing the match words is dirty")
        viewModel.matchWords = "KAHANS SUPERETTE"
        XCTAssertFalse(viewModel.isDirty)
        viewModel.matchType = "exact"
        XCTAssertTrue(viewModel.isDirty, "changing the match type is dirty")
        viewModel.matchType = "includes"
        XCTAssertFalse(viewModel.isDirty)
    }

    func testKindAndFrequency() throws {
        let viewModel = try loadedViewModel(rules: [try rule()])
        viewModel.expenseFrequency = .weekly
        XCTAssertTrue(viewModel.isDirty, "changing the expense frequency is dirty")
        viewModel.expenseFrequency = .monthly
        XCTAssertFalse(viewModel.isDirty)
        viewModel.fixedKind = "charity"
        XCTAssertTrue(viewModel.isDirty, "changing the kind is dirty")
        viewModel.fixedKind = "expense"
        XCTAssertFalse(viewModel.isDirty)
    }

    /// A frequency picked while the kind is not Expense is not
    /// dirty — Save stores nil there, so nothing would be lost.
    func testFrequencyWithoutExpenseKindIsNotDirty() throws {
        let viewModel = try loadedViewModel(rules: [try rule(fixedKind: nil, frequency: nil)])
        viewModel.expenseFrequency = .weekly
        XCTAssertFalse(viewModel.isDirty, "a frequency with no Expense kind is stored as nil")
        viewModel.fixedKind = "expense"
        XCTAssertTrue(viewModel.isDirty, "picking Expense with a frequency is dirty")
    }

    func testMethodScopeAndIcon() throws {
        let viewModel = try loadedViewModel(rules: [try rule()])
        // Loaded: method Zelle, scope 1005, icon kahanakosher.com.
        viewModel.selectedMethod = .venmo
        XCTAssertTrue(viewModel.isDirty, "changing the payment method is dirty")
        viewModel.selectedMethod = .zelle
        XCTAssertFalse(viewModel.isDirty)
        viewModel.scopeSuffixes = ["1005", "1636"]
        XCTAssertTrue(viewModel.isDirty, "widening the scope is dirty")
        viewModel.scopeSuffixes = ["1005"]
        XCTAssertFalse(viewModel.isDirty)
        viewModel.website = ""
        XCTAssertTrue(viewModel.isDirty, "clearing the website clears the icon, which is dirty")
        viewModel.website = "kahanakosher.com"
        XCTAssertFalse(viewModel.isDirty)
        viewModel.website = "https://www.kahanakosher.com/path"
        XCTAssertFalse(viewModel.isDirty, "the same domain in another form is not dirty")
        viewModel.website = ""
        viewModel.iconDomain = "upload-slug"
        XCTAssertTrue(viewModel.isDirty, "an uploaded icon differs from the loaded domain")
        viewModel.website = "kahanakosher.com"
        viewModel.iconDomain = "kahanakosher.com"
        XCTAssertFalse(viewModel.isDirty)
    }
}
