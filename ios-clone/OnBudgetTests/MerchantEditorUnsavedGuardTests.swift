import XCTest
import SwiftUI
import UIKit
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

    /// Scope picker accounts (owner, Dec 14, 2026): every
    /// connected account is offered — including cards this
    /// merchant has never appeared on — disconnected accounts
    /// are not, and a scoped suffix with no connected account
    /// still shows so it can be un-picked.
    func testScopeAccountsListEveryConnectedCard() throws {
        func decode<T: Decodable>(_ json: [String: Any], as type: T.Type) throws -> T {
            try JSONDecoder().decode(T.self, from: JSONSerialization.data(withJSONObject: json))
        }
        let item = try decode([
            "id": UUID().uuidString, "household_id": UUID().uuidString,
            "plaid_item_id": "item-1", "institution_name": "American Express",
            "status": "active", "created_at": "2026-11-01T00:00:00Z",
        ], as: PlaidItemPublic.self)
        func account(mask: String, name: String, disconnected: Bool = false) throws -> PlaidAccount {
            var json: [String: Any] = [
                "id": UUID().uuidString, "household_id": UUID().uuidString,
                "plaid_item_id": "item-1", "plaid_account_id": "acct-\(mask)",
                "name": name, "mask": mask, "type": "credit",
            ]
            if disconnected { json["disconnected_at"] = "2026-12-01T00:00:00Z" }
            return try decode(json, as: PlaidAccount.self)
        }
        let built = MerchantScopeAccount.build(
            items: [item],
            accounts: [
                try account(mask: "1636", name: "Rewards Checking"),
                try account(mask: "1005", name: "Gold Card"),
                try account(mask: "9999", name: "Old Card", disconnected: true),
            ],
            nicknames: [],
            extraSuffixes: ["1636", "7777"]
        )
        XCTAssertEqual(Set(built.map(\.suffix)), ["1636", "1005", "7777"])
        XCTAssertEqual(built.first { $0.suffix == "1005" }?.label, "Gold Card")
        XCTAssertEqual(built.first { $0.suffix == "1005" }?.institutionName, "American Express")
        XCTAssertEqual(built.first { $0.suffix == "7777" }?.label, "Card")
    }

    /// Picking a card scopes the save payload to that suffix;
    /// unpicking the last card returns to all accounts (nil),
    /// never an empty scope that would match nothing.
    func testToggleScopePayload() throws {
        let viewModel = try loadedViewModel(rules: [try rule(scope: nil)])
        XCTAssertNil(viewModel.scopeSuffixes, "all accounts is nil scope")
        viewModel.toggleScope("1636")
        XCTAssertEqual(viewModel.scopeSuffixes, ["1636"])
        XCTAssertTrue(viewModel.isDirty, "scoping to one card is a saveable change")
        viewModel.toggleScope("1005")
        XCTAssertEqual(viewModel.scopeSuffixes, ["1005", "1636"], "multi-select, sorted")
        viewModel.toggleScope("1636")
        viewModel.toggleScope("1005")
        XCTAssertNil(viewModel.scopeSuffixes, "unpicking the last card is all accounts again")
        XCTAssertFalse(viewModel.isDirty)
    }

    /// REGRESSION (owner, Dec 14, 2026 — "it doesn't allow you
    /// to set it for a specific account/card anymore"): the
    /// Applies-to section must render with even ONE account.
    /// The old gate required more than one merchant-carrying
    /// suffix, so this exact case hid the picker. This test
    /// would have caught the original break.
    func testScopeSectionAlwaysShowsWithOneAccount() throws {
        let viewModel = try loadedViewModel()
        XCTAssertFalse(viewModel.showsScopeSection, "no accounts and no scope: nothing to pick")
        viewModel.availableAccounts = [
            MerchantScopeAccount(suffix: "1636", label: "Rewards Checking", institutionName: "American Express")
        ]
        XCTAssertTrue(viewModel.showsScopeSection, "one account is enough to scope to it")
        viewModel.availableAccounts = []
        viewModel.scopeSuffixes = ["1636"]
        XCTAssertTrue(viewModel.showsScopeSection, "a set scope always shows, so it can be cleared")
    }

    /// Editing a scoped rule prefills its scope, and the save
    /// payload carries exactly those suffixes; the verify
    /// check accepts that stored value and rejects any other.
    func testScopedRulePrefillsAndSavePayloadPersistsScope() throws {
        let viewModel = try loadedViewModel(rules: [try rule(scope: ["1636"])])
        XCTAssertEqual(viewModel.scopeSuffixes, ["1636"], "scope prefills from the rule")
        XCTAssertEqual(viewModel.scopeSaveValue, ["1636"], "save sends p_scope_suffixes")
        XCTAssertFalse(
            MerchantEditorViewModel.scopeMismatch(saved: ["1636"], sent: viewModel.scopeSaveValue),
            "stored scope matching the sent scope verifies"
        )
        XCTAssertTrue(
            MerchantEditorViewModel.scopeMismatch(saved: nil, sent: viewModel.scopeSaveValue),
            "a save that dropped the scope is caught by verify"
        )
        XCTAssertTrue(
            MerchantEditorViewModel.scopeMismatch(saved: ["1005"], sent: viewModel.scopeSaveValue),
            "a save that scoped to the wrong card is caught by verify"
        )
    }

    /// All-accounts save clears a stored scope: payload nil,
    /// dirty against the loaded scoped rule, verify accepts
    /// only a stored nil.
    func testAllAccountsSaveClearsScope() throws {
        let viewModel = try loadedViewModel(rules: [try rule(scope: ["1636"])])
        viewModel.scopeSuffixes = nil
        XCTAssertNil(viewModel.scopeSaveValue, "all accounts sends nil, clearing the stored scope")
        XCTAssertTrue(viewModel.isDirty, "clearing a scope is a saveable change")
        XCTAssertFalse(MerchantEditorViewModel.scopeMismatch(saved: nil, sent: nil))
        XCTAssertTrue(
            MerchantEditorViewModel.scopeMismatch(saved: ["1636"], sent: nil),
            "a stale stored scope after an all-accounts save is caught"
        )
    }
}

/// Save bar layout (owner, Dec 20, 2026 — Save overlapped the
/// Choose / Upload buttons). The bar used to ride a bottom
/// safeAreaInset OVER the editor's ScrollView, so the scroll
/// area ran underneath it and scrolled content sat under Save.
/// The bar is now a row in the layout under the scroll area:
/// hosted at a real iPhone sheet size, the scroll view's frame
/// must end above the bar's reserved height — Save alone
/// (~52pt + padding), and Save + Remove Rule when a rule
/// exists (~128pt) — never at the sheet's bottom edge.
@MainActor
final class MerchantEditorSaveBarLayoutTests: XCTestCase {

    private func loadedViewModel(withRule: Bool) throws -> MerchantEditorViewModel {
        let viewModel = MerchantEditorViewModel(
            client: SupabaseClient(),
            householdId: UUID(),
            bankName: "ROSS STORES",
            transaction: nil,
            fromTransaction: false,
            showToast: { _, _ in },
            onSaved: {},
            onRemoved: {}
        )
        var rules: [MerchantRule] = []
        if withRule {
            let json: [String: Any] = [
                "id": UUID().uuidString,
                "household_id": UUID().uuidString,
                "pattern_text": "ROSS STORES",
                "match_type": "exact",
                "display_name": "ROSS",
                "source_merchant": "ROSS STORES",
            ]
            let data = try JSONSerialization.data(withJSONObject: json)
            rules = [try JSONDecoder().decode(MerchantRule.self, from: data)]
        }
        viewModel.entry = MerchantEntry(
            displayName: "ROSS",
            bankName: "ROSS STORES",
            originalBankName: "ROSS STORES",
            rules: rules,
            aliases: []
        )
        viewModel.displayName = "ROSS"
        viewModel.isLoading = false
        return viewModel
    }

    /// The editor's scroll-view frame in window coordinates,
    /// hosted at an iPhone sheet size (390×700).
    private func hostedScrollFrame(withRule: Bool) throws -> CGRect {
        let host = UIHostingController(
            rootView: MerchantEditorView(viewModel: try loadedViewModel(withRule: withRule)))
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: 700))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = window.bounds
        host.view.layoutIfNeeded()
        var scrollViews: [UIScrollView] = []
        func collect(_ candidate: UIView) {
            if let scrollView = candidate as? UIScrollView {
                scrollViews.append(scrollView)
            }
            candidate.subviews.forEach(collect)
        }
        collect(host.view)
        // The form's scroll view is the tall one (text fields
        // carry small internal scroll views of their own).
        let form = scrollViews.max { $0.frame.height < $1.frame.height }
        let frame = form.map { $0.convert($0.bounds, to: window) } ?? .zero
        window.isHidden = true
        window.rootViewController = nil
        return frame
    }

    func testScrollAreaEndsAboveSaveBar() throws {
        let frame = try hostedScrollFrame(withRule: false)
        XCTAssertGreaterThan(frame.height, 300,
            "editor scroll area collapsed to \(frame.height)pt")
        XCTAssertLessThanOrEqual(frame.maxY, 700 - 60,
            "scroll area runs to \(frame.maxY)pt of 700 — under the Save bar")
    }

    func testScrollAreaEndsAboveSaveAndRemoveRuleBar() throws {
        let frame = try hostedScrollFrame(withRule: true)
        XCTAssertGreaterThan(frame.height, 300,
            "editor scroll area collapsed to \(frame.height)pt")
        XCTAssertLessThanOrEqual(frame.maxY, 700 - 115,
            "scroll area runs to \(frame.maxY)pt of 700 — under the Save + Remove Rule bar")
    }
}
