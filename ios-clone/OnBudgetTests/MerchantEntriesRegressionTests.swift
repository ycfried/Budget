import XCTest
@testable import OnBudget
import OnBudgetKit

/// Merchant regressions (owner, Dec 20, 2026):
///
/// 1. Possibly Same Merchant paired ROSS with FRAIDA GROSSMAN —
///    "ROSS" is a raw substring of the squashed "FRAIDAGROSSMAN"
///    (g-ROSS-man), and containment was a squash substring check.
///    Containment now needs whole words: the shorter name's
///    tokens must appear in the longer name as a contiguous run
///    of whole tokens, and the shorter name must be meaningful
///    (at least 3 characters, not a bare number). The candidate
///    is app-generated, so fixing the check is the cleanup —
///    the false pair simply stops being suggested.
///
/// 2. The Merchants P2P filter listed rows taught "Not P2P":
///    `not_p2p` is a stored method value, so `p2pMethod != nil`
///    counted it. Only an actual Zelle / Cash App / Venmo /
///    PayPal method is P2P.
///
/// 3. The Merchants No Icon filter listed P2P rows: they wear
///    the Zelle / Cash App / Venmo / PayPal brand icon, but the
///    icon check resolved by bank name only, marker-blind. A
///    person taught Zelle has an icon; a person taught
///    "Not P2P" still resolves by name alone.
///
/// Pure logic, no network, no UI.
@MainActor
final class MerchantEntriesRegressionTests: XCTestCase {

    // MARK: - Helpers

    private func entry(_ bankName: String, rules: [MerchantRule] = []) -> MerchantEntry {
        MerchantEntry(
            displayName: bankName,
            bankName: bankName,
            originalBankName: bankName,
            rules: rules,
            aliases: []
        )
    }

    private func rule(
        pattern: String,
        display: String,
        p2pMethod: String?
    ) throws -> MerchantRule {
        var json: [String: Any] = [
            "id": UUID().uuidString,
            "household_id": UUID().uuidString,
            "pattern_text": pattern,
            "match_type": "exact",
            "display_name": display,
            "source_merchant": pattern,
        ]
        if let p2pMethod { json["p2p_method"] = p2pMethod }
        let data = try JSONSerialization.data(withJSONObject: json)
        return try JSONDecoder().decode(MerchantRule.self, from: data)
    }

    /// An entry for a person-like bank name taught one method.
    private func taughtEntry(_ bankName: String, method: String?) throws -> MerchantEntry {
        entry(bankName, rules: [try rule(pattern: bankName, display: bankName, p2pMethod: method)])
    }

    private func candidates(_ names: [String]) -> [MerchantPairCandidate] {
        MerchantEntries.candidates(
            entries: names.map { entry($0) },
            aliases: [],
            separations: []
        )
    }

    private func filteredNames(_ entries: [MerchantEntry], filter: MerchantListViewModel.Filter) -> [String] {
        let viewModel = MerchantListViewModel(
            context: SettingsContext(client: SupabaseClient(), householdId: UUID(), isAdmin: true),
            showToast: { _, _ in }
        )
        viewModel.entries = entries
        viewModel.filter = filter
        return viewModel.filteredEntries.map(\.displayName)
    }

    // MARK: - 1. Possibly Same Merchant: whole words only

    func testRossInsideGrossmanIsNotAPair() {
        // The owner's false pair: ROSS the store, FRAIDA
        // GROSSMAN the person. "ROSS" is letters inside
        // "GROSSMAN", not one of its words.
        XCTAssertTrue(candidates(["ROSS", "FRAIDA GROSSMAN"]).isEmpty)
        // Same trap without the first name.
        XCTAssertTrue(candidates(["ROSS", "GROSSMAN"]).isEmpty)
    }

    func testWholeWordContainmentStillPairs() {
        // ROSS as a whole word of the longer name still pairs.
        XCTAssertEqual(candidates(["ROSS", "ROSS STORES"]).count, 1)
        // A contiguous run of whole words, at the start…
        XCTAssertEqual(candidates(["SEVEN MILE", "SEVEN MILE MARKET"]).count, 1)
        // …and at the end.
        XCTAssertEqual(candidates(["MILE MARKET", "SEVEN MILE MARKET"]).count, 1)
        // A short but meaningful name (3 characters) still pairs.
        XCTAssertEqual(candidates(["CVS", "CVS PHARMACY"]).count, 1)
    }

    func testContainmentNeedsOrderAndMeaningfulLength() {
        // The same words out of order are not containment.
        XCTAssertTrue(candidates(["MARKET SEVEN", "SEVEN MILE MARKET"]).isEmpty)
        // Under 3 characters is not meaningful, even whole-word.
        XCTAssertTrue(candidates(["BP", "BP GAS"]).isEmpty)
        // A bare store number is not a name.
        XCTAssertTrue(candidates(["1042", "MARKET 1042"]).isEmpty)
    }

    func testStoreNumberAndDotComPairsUnchanged() {
        // The other suggestion shapes keep working.
        XCTAssertEqual(candidates(["SEVEN MILE MARKET", "SEVEN MILE MARKET #1042"]).count, 1)
        XCTAssertEqual(candidates(["AMAZON", "AMAZON.COM"]).count, 1)
    }

    // MARK: - 2. P2P filter: actual methods only

    func testP2PFilterExcludesNotP2PRows() throws {
        let entries = try [
            taughtEntry("FRAIDA GROSSMAN", method: "not_p2p"),
            taughtEntry("ELLA SELLEI", method: "zelle"),
            taughtEntry("CHONI MARASOW", method: "cash_app"),
            taughtEntry("MOTTI BROOK", method: "venmo"),
            taughtEntry("JOSEPH SUFRIN", method: "paypal"),
            taughtEntry("MENACHEM KAMINKER", method: nil),
        ]
        XCTAssertEqual(
            filteredNames(entries, filter: .p2p),
            ["ELLA SELLEI", "CHONI MARASOW", "MOTTI BROOK", "JOSEPH SUFRIN"])
    }

    func testIsP2POnlyForActualMethods() throws {
        for method in ["zelle", "cash_app", "venmo", "paypal"] {
            XCTAssertTrue(try taughtEntry("ELLA SELLEI", method: method).isP2P, method)
        }
        XCTAssertFalse(try taughtEntry("FRAIDA GROSSMAN", method: "not_p2p").isP2P)
        XCTAssertFalse(try taughtEntry("MENACHEM KAMINKER", method: nil).isP2P)
        XCTAssertFalse(entry("MENACHEM KAMINKER").isP2P)
    }

    // MARK: - 3. No Icon filter: P2P brand icons count

    func testNoIconFilterExcludesP2PRowsWithBrandIcons() throws {
        let entries = try [
            taughtEntry("ELLA SELLEI", method: "zelle"),
            taughtEntry("CHONI MARASOW", method: "cash_app"),
            taughtEntry("MOTTI BROOK", method: "venmo"),
            taughtEntry("JOSEPH SUFRIN", method: "paypal"),
            taughtEntry("FRAIDA GROSSMAN", method: "not_p2p"),
            taughtEntry("MENACHEM KAMINKER", method: nil),
        ]
        // The four brand-icon rows have icons and stay out;
        // Not P2P and untaught person names have none.
        XCTAssertEqual(
            filteredNames(entries, filter: .noIcon),
            ["FRAIDA GROSSMAN", "MENACHEM KAMINKER"])
    }

    func testHasIconCountsP2PBrandButNotNotP2P() throws {
        for method in ["zelle", "cash_app", "venmo", "paypal"] {
            XCTAssertTrue(try taughtEntry("ELLA SELLEI", method: method).hasIcon, method)
        }
        XCTAssertFalse(try taughtEntry("FRAIDA GROSSMAN", method: "not_p2p").hasIcon)
        XCTAssertFalse(try taughtEntry("MENACHEM KAMINKER", method: nil).hasIcon)
        // A curated merchant icon still counts, method or not.
        XCTAssertTrue(entry("AMAZON").hasIcon)
    }
}

/// Remove Icon on an auto icon (owner, Dec 20, 2026): one tap
/// in the editor, no network, no bucket delete gating it, and
/// the merchant — under both names rows wear — shows the
/// monogram until the user chooses an icon again. The list
/// entry reads icon-less at once (No Icon filter sync).
extension MerchantEntriesRegressionTests {
    func testEditorRemoveAutoIconSuppressesBothNames() async throws {
        defer {
            TransactionIconLookup.clearIconSuppressed(forMerchant: "ROSS STORES")
            TransactionIconLookup.clearIconSuppressed(forMerchant: "ROSS")
            TransactionIconLookup.clearPickedIconDomain(forMerchant: "ROSS STORES")
        }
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
        viewModel.entry = entry("ROSS STORES")
        viewModel.displayName = "ROSS"
        XCTAssertTrue(viewModel.hasRemovableIcon)
        XCTAssertEqual(TransactionIconLookup.merchantDomain(for: "ROSS STORES"), "rossstores.com")

        await viewModel.removeIcon()

        XCTAssertNil(TransactionIconLookup.merchantDomain(for: "ROSS STORES"))
        XCTAssertNil(TransactionIconLookup.merchantDomain(for: "ROSS"))
        XCTAssertNil(TransactionIconLookup.iconURL(for: "ROSS STORES"))
        XCTAssertFalse(viewModel.hasRemovableIcon)
        // The Merchants list entry syncs immediately: icon-less
        // now, so it joins No Icon without a reload.
        XCTAssertFalse(entry("ROSS STORES").hasIcon)
        XCTAssertEqual(filteredNames([entry("ROSS STORES")], filter: .noIcon), ["ROSS STORES"])
    }
}

/// P2P wrappers (owner, Dec 20, 2026): CASH APP*PERSON /
/// VENMO*PERSON / PAYPAL*PERSON display the person, carry the
/// method and brand icon, and the merchant entry is the
/// person — before any rule exists. The bare service is a
/// different merchant (Dec 5 ruling) and never pairs with
/// the person.
extension MerchantEntriesRegressionTests {
    func testWrapperEntryIsThePersonWithMethodAndIcon() {
        let entries = MerchantEntries.build(
            merchants: ["CASH APP*MOTTI BROOK", "VENMO*ELLA SELLEI", "PAYPAL*JOSEPH SUFRIN"],
            rules: [],
            aliases: []
        )
        XCTAssertEqual(entries.map(\.displayName),
                       ["ELLA SELLEI", "JOSEPH SUFRIN", "MOTTI BROOK"])
        let motti = entries.first { $0.displayName == "MOTTI BROOK" }
        XCTAssertEqual(motti?.bankName, "CASH APP*MOTTI BROOK")
        XCTAssertEqual(motti?.p2pMethod, "cash_app")
        XCTAssertEqual(motti?.isP2P, true)
        XCTAssertEqual(motti?.hasIcon, true)
        XCTAssertEqual(motti?.detailLine, "Cash App · No rule yet")
        // Filters agree: in P2P, out of No Icon.
        XCTAssertEqual(filteredNames(entries, filter: .p2p).count, 3)
        XCTAssertTrue(filteredNames(entries, filter: .noIcon).isEmpty)
    }

    func testWrapperDisplayAndNoFalsePair() {
        XCTAssertEqual(
            TransactionFormatting.displayMerchant("CASH APP*MOTTI BROOK"),
            "MOTTI BROOK")
        XCTAssertEqual(
            TransactionFormatting.displayMerchant("VENMO*ELLA SELLEI"),
            "ELLA SELLEI")
        // Bare service vs person: Separate, never a pair.
        XCTAssertTrue(candidates(["CASH APP", "CASH APP*MOTTI BROOK"]).isEmpty)
        // Same person, two methods: not a spelling pair.
        XCTAssertTrue(candidates(["VENMO*MOTTI BROOK", "CASH APP*MOTTI BROOK"]).isEmpty)
    }
}
