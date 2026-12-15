import XCTest
import SwiftUI
import UIKit
@testable import OnBudget
import OnBudgetKit

/// Excluded rows show in the Transactions list (owner, Dec 9,
/// 2026 — "Excluded transactions should still show up on
/// transactions list.. just should be clear that they are
/// excluded.."). Under All, trash rows appear in the list,
/// marked by the row itself: the state slot reads "Excluded"
/// (`stateWord`) and the amount renders in the Excluded grey
/// (#6b7280, `amountDisplay`). The list total is the signed
/// sum of all shown rows, excluded included (owner, Dec 14,
/// 2026), so count and total cover the same rows. Every other
/// status keeps
/// the old guard; the Excluded filter still shows trash only;
/// the P2P exception still holds.
///
/// NOTE: `Transaction` has no public memberwise init (the app
/// decodes rows from Supabase JSON), so the fixture below decodes
/// a row from JSON instead of calling the init — the same shape
/// the app receives (see TransactionSearchTests).
final class ExcludedRowsInListTests: XCTestCase {
    private func txn(
        date: String = "2026-12-09",
        merchant: String,
        amount: Int = 10000,
        kind: String = "charge",
        state: String = "verified",
        excluded: Bool = false,
        p2pMethod: String? = nil,
        source: String = "plaid",
        excludeReason: String? = nil
    ) throws -> OnBudgetKit.Transaction {
        var json: [String: Any] = [
            "id": UUID().uuidString,
            "household_id": UUID().uuidString,
            "date": date,
            "merchant": merchant,
            "amount_cents": amount,
            "card_suffix": "1636",
            "source": source,
            "state": state,
            "kind": kind,
            "fund_allocation_cents": 0,
            "excluded": excluded,
            "exclude_reason": excludeReason ?? (excluded ? "not spending" : ""),
            "late": false,
            "external_id": NSNull(),
            "dedupe_hash": "h-\(merchant)-\(amount)-\(excluded)",
            "original_purchase_id": NSNull(),
            "pre_exclusion_state": excluded ? "verified" : NSNull(),
            "plaid_pending_transaction_id": NSNull(),
            "plaid_transaction_id": NSNull(),
            "created_at": "2026-12-09T00:00:00Z",
        ]
        if let p2pMethod { json["p2p_method"] = p2pMethod }
        let data = try JSONSerialization.data(withJSONObject: json)
        return try JSONDecoder().decode(OnBudgetKit.Transaction.self, from: data)
    }

    /// Resolve a SwiftUI Color to its "#rrggbb" hex (sRGB) —
    /// same helper as LeanDesignTests.
    private func hex(of color: Color) -> String? {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        guard UIColor(color).getRed(&r, green: &g, blue: &b, alpha: &a) else { return nil }
        return String(format: "#%02x%02x%02x", Int(round(r * 255)), Int(round(g * 255)), Int(round(b * 255)))
    }

    func testExcludedRowAppearsUnderAll() throws {
        // The owner's case: a live charge and an excluded charge,
        // no status filter — both show, and the count the line
        // shows (shown.count) includes the excluded row.
        let live = try txn(merchant: "SION'S BAKERY", amount: 2988)
        let trashed = try txn(merchant: "OLD GROCER", amount: 10000, state: "excluded", excluded: true)
        XCTAssertTrue(trashed.isInTrash)
        let rows = TransactionFilters().apply(to: [live, trashed])
        XCTAssertEqual(rows.count, 2)
        XCTAssertTrue(rows.contains { $0.id == trashed.id })
        XCTAssertTrue(rows.contains { $0.id == live.id })
    }

    func testExcludedRowMarkedExcluded() throws {
        // Unmistakable: the state slot reads "Excluded" (not
        // "Posted"/"Pending") and the amount is the Excluded
        // grey #6b7280 — the same marking the Trash rows wear.
        let trashed = try txn(merchant: "OLD GROCER", amount: 10000, state: "excluded", excluded: true)
        XCTAssertEqual(TransactionFormatting.stateWord(for: trashed), "Excluded")
        XCTAssertEqual(hex(of: TransactionFormatting.amountDisplay(for: trashed).color), "#6b7280")
        // Contrast: a live posted charge reads "Posted" in ink.
        let live = try txn(merchant: "SION'S BAKERY", amount: 2988)
        XCTAssertEqual(TransactionFormatting.stateWord(for: live), "Posted")
        XCTAssertEqual(hex(of: TransactionFormatting.amountDisplay(for: live).color), "#0f172a")
    }

    func testExcludedFilterStillShowsOnlyTrash() throws {
        // Build 140, intact: the Excluded status filter shows
        // trash rows only — the live row stays out.
        let live = try txn(merchant: "SION'S BAKERY", amount: 2988)
        let trashed = try txn(merchant: "OLD GROCER", amount: 10000, state: "excluded", excluded: true)
        var filters = TransactionFilters()
        filters.status = .excluded
        let rows = filters.apply(to: [live, trashed])
        XCTAssertEqual(rows.count, 1)
        XCTAssertEqual(rows.first?.id, trashed.id)
    }

    func testOtherStatusesStillHideTrash() throws {
        // Only All relaxes the guard: under Spending (and any
        // other non-Excluded status) a trashed row stays hidden.
        let live = try txn(merchant: "SION'S BAKERY", amount: 2988)
        let trashed = try txn(merchant: "OLD GROCER", amount: 10000, state: "excluded", excluded: true)
        var spending = TransactionFilters()
        spending.status = .spending
        XCTAssertEqual(spending.apply(to: [live, trashed]).map(\.id), [live.id])
        var pending = TransactionFilters()
        pending.status = .pending
        let livePending = try txn(merchant: "SION'S BAKERY", amount: 2988, state: "provisional")
        XCTAssertEqual(pending.apply(to: [livePending, trashed]).map(\.id), [livePending.id])
    }

    func testListTotalIncludesExcludedRows() throws {
        // Owner, Dec 14, 2026: the header Total is the signed
        // sum of ALL shown rows, excluded included — a list
        // total, not a spending-math total. A $50 live charge,
        // a $100 excluded charge, and a $20 excluded refund
        // (stored negative, money in) total $130.
        let live = try txn(merchant: "SION'S BAKERY", amount: 5000)
        let trashedCharge = try txn(merchant: "OLD GROCER", amount: 10000, state: "excluded", excluded: true)
        let trashedRefund = try txn(merchant: "OLD GROCER", amount: -2000, kind: "refund", state: "excluded", excluded: true)
        let shown = TransactionFilters().apply(to: [live, trashedCharge, trashedRefund])
        XCTAssertEqual(shown.count, 3)
        XCTAssertEqual(TransactionFilters.shownTotal(for: shown), 13000)
    }

    func testExcludedFilterTotalSumsExcludedRows() throws {
        // The Excluded filter's total sums the excluded rows it
        // shows (owner, Dec 14, 2026) — never $0 over visible
        // money.
        let live = try txn(merchant: "SION'S BAKERY", amount: 5000)
        let trashedA = try txn(merchant: "OLD GROCER", amount: 10000, state: "excluded", excluded: true)
        let trashedB = try txn(merchant: "OLD BAKER", amount: 2500, state: "excluded", excluded: true)
        var filters = TransactionFilters()
        filters.status = .excluded
        let shown = filters.apply(to: [live, trashedA, trashedB])
        XCTAssertEqual(shown.count, 2)
        XCTAssertEqual(TransactionFilters.shownTotal(for: shown), 12500)
    }

    func testP2PExceptionStillHolds() throws {
        // Owner, Nov 29, 2026, intact: under the P2P filter an
        // excluded P2P payment still shows; an excluded non-P2P
        // charge stays hidden.
        let trashedP2P = try txn(merchant: "CHAYA GREENBERG", amount: 1800, kind: "payment", state: "excluded", excluded: true, p2pMethod: "zelle")
        let trashedCharge = try txn(merchant: "OLD GROCER", amount: 10000, state: "excluded", excluded: true)
        let liveP2P = try txn(merchant: "ELLA SELLEI", amount: 2000, kind: "payment", p2pMethod: "zelle")
        var filters = TransactionFilters()
        filters.p2pOnly = true
        let rows = filters.apply(to: [trashedP2P, trashedCharge, liveP2P])
        XCTAssertEqual(Set(rows.map(\.id)), [trashedP2P.id, liveP2P.id])
    }

    func testExcludedPlusP2PShowsOnlyExcludedP2P() throws {
        // A1 (audit, Dec 14, 2026): Excluded status + P2P
        // toggle — only excluded P2P rows show; the live P2P
        // row and the excluded non-P2P charge stay out.
        let trashedP2P = try txn(merchant: "CHAYA GREENBERG", amount: 1800, kind: "payment", state: "excluded", excluded: true, p2pMethod: "zelle")
        let trashedCharge = try txn(merchant: "OLD GROCER", amount: 10000, state: "excluded", excluded: true)
        let liveP2P = try txn(merchant: "ELLA SELLEI", amount: 2000, kind: "payment", p2pMethod: "zelle")
        var filters = TransactionFilters()
        filters.status = .excluded
        filters.p2pOnly = true
        let rows = filters.apply(to: [trashedP2P, trashedCharge, liveP2P])
        XCTAssertEqual(rows.map(\.id), [trashedP2P.id])
    }

    func testZeroExcludedAmountReadsGreyNotInk() throws {
        // A6 (audit, Dec 14, 2026): a $0 excluded row is
        // Excluded grey; a $0 live row stays ink.
        let trashedZero = try txn(merchant: "OLD GROCER", amount: 0, state: "excluded", excluded: true)
        XCTAssertEqual(TransactionFormatting.amountDisplay(for: trashedZero).text, "$0.00")
        XCTAssertEqual(hex(of: TransactionFormatting.amountDisplay(for: trashedZero).color), "#6b7280")
        let liveZero = try txn(merchant: "SION'S BAKERY", amount: 0)
        XCTAssertEqual(hex(of: TransactionFormatting.amountDisplay(for: liveZero).color), "#0f172a")
    }

    func testSearchFindsExcludedRowUnderAll() throws {
        // The relaxed guard composes with search: a trashed row
        // is findable by name under All, like any live row.
        let live = try txn(merchant: "SION'S BAKERY", amount: 2988)
        let trashed = try txn(merchant: "OLD GROCER", amount: 10000, state: "excluded", excluded: true)
        var filters = TransactionFilters()
        filters.search = "grocer"
        let rows = filters.apply(to: [live, trashed])
        XCTAssertEqual(rows.map(\.id), [trashed.id])
    }

    // MARK: - Auto-merged shells are backend only (owner, Dec 14, 2026)

    private func shell(merchant: String = "GUNTRY CLUB OF MARYLAND", amount: Int = 2700) throws -> OnBudgetKit.Transaction {
        try txn(
            merchant: merchant, amount: amount, state: "excluded", excluded: true,
            source: "amex_alert",
            excludeReason: "Auto-merged into bank row 9f75424b (GUNTRY MARYLAND); same purchase, email alert kept as evidence, not deleted."
        )
    }

    func testAutoMergedShellHiddenEverywhere() throws {
        // All, search, the Excluded filter, and P2P: the shell
        // never shows. The bank row and a user-excluded row do.
        let bank = try txn(merchant: "GUNTRY MARYLAND", amount: 2700)
        let merged = try shell()
        let userExcluded = try txn(merchant: "OLD GROCER", amount: 10000, state: "excluded", excluded: true)
        XCTAssertTrue(merged.isAutoMergedShell)
        XCTAssertFalse(userExcluded.isAutoMergedShell)

        let all = TransactionFilters().apply(to: [bank, merged, userExcluded])
        XCTAssertEqual(Set(all.map(\.id)), [bank.id, userExcluded.id])

        var search = TransactionFilters()
        search.search = "guntry"
        XCTAssertEqual(search.apply(to: [bank, merged]).map(\.id), [bank.id])

        var excludedFilter = TransactionFilters()
        excludedFilter.status = .excluded
        XCTAssertEqual(excludedFilter.apply(to: [bank, merged, userExcluded]).map(\.id), [userExcluded.id])

        var p2p = TransactionFilters()
        p2p.p2pOnly = true
        let p2pShell = try txn(
            merchant: "CHAYA GREENBERG", amount: 1800, kind: "payment",
            state: "excluded", excluded: true, p2pMethod: "zelle", source: "amex_alert",
            excludeReason: "Auto-merged into bank row abc; same purchase, email alert kept as evidence, not deleted."
        )
        XCTAssertTrue(p2p.apply(to: [p2pShell]).isEmpty)
    }

    func testAutoMergedShellExcludedFromCountAndTotal() throws {
        let bank = try txn(merchant: "GUNTRY MARYLAND", amount: 2700)
        let merged = try shell()
        let shown = TransactionFilters().apply(to: [bank, merged])
        XCTAssertEqual(shown.count, 1)
        XCTAssertEqual(TransactionFilters.shownTotal(for: shown), 2700)
        // Even handed in directly, the total never counts the
        // shell — only the bank row's $27.
        XCTAssertEqual(
            TransactionFilters.shownTotal(for: [bank, merged]), 2700)
    }

    func testAutoMergedShellLabeledMergedNotExcluded() throws {
        let merged = try shell()
        XCTAssertEqual(TransactionFormatting.stateWord(for: merged), "Merged")
        let userExcluded = try txn(merchant: "OLD GROCER", amount: 10000, state: "excluded", excluded: true)
        XCTAssertEqual(TransactionFormatting.stateWord(for: userExcluded), "Excluded")
    }

    // MARK: - Home Recent Transactions (owner, Dec 14, 2026)

    func testHomeRecentShowsExcludedHidesMergedShell() throws {
        // Owner: "The home page doesn't show excluded
        // transactions.. it should.. the only transactions that
        // shouldn't be visible are deleted or merged
        // transactions." KEHOT case: $501.31 pending charity +
        // $161.73 excluded, same day — both on Home, in order;
        // the merged shell never appears.
        let pending = try txn(merchant: "KEHOT PUBLICATION SOCIETY", amount: 50131, kind: "charity", state: "provisional")
        let excluded = try txn(
            merchant: "KEHOT PUBLICATION SOCIETY", amount: 16173,
            state: "excluded", excluded: true, excludeReason: "Hey Teves")
        let merged = try shell()
        let rows = HomeViewModel.recentRows(from: [pending, excluded, merged])
        XCTAssertEqual(rows.map(\.id), [pending.id, excluded.id])
        // Marked exactly as on Transactions: Excluded + grey.
        XCTAssertEqual(TransactionFormatting.stateWord(for: excluded), "Excluded")
        XCTAssertEqual(hex(of: TransactionFormatting.amountDisplay(for: excluded).color), "#6b7280")
    }

    func testHomeRecentDedupesByHashLikeTransactions() throws {
        // A5 (audit, Dec 14, 2026): two rows with one
        // dedupe_hash (same fixture merchant + amount) show
        // once on Home, exactly as on Transactions.
        let first = try txn(merchant: "AMAZON", amount: 953)
        let duplicate = try txn(merchant: "AMAZON", amount: 953)
        XCTAssertEqual(first.dedupeHash, duplicate.dedupeHash)
        let rows = HomeViewModel.recentRows(from: [first, duplicate])
        XCTAssertEqual(rows.count, 1)
    }

    func testHomeRecentKeepsLiveRowsUntouched() throws {
        let live = try txn(merchant: "SION'S BAKERY", amount: 2988)
        let reversed = try txn(merchant: "OLD CHARGE", amount: 1000, state: "reversed")
        XCTAssertEqual(
            HomeViewModel.recentRows(from: [live, reversed]).map(\.id),
            [live.id, reversed.id])
    }

    func testChargeNeverAppearsUnderCharityFilter() throws {
        // Owner, Dec 15, 2026: THE SEFORIM NOOK $20.67 pending
        // charge appeared under Tzedaka gifts. The row is a
        // plain charge (no rule, no split) — the charity and
        // tzedaka filters must never match it, while a real
        // gift beside it still shows.
        let charge = try txn(
            date: "2026-12-15",
            merchant: "THE SEFORIM NOOK JUDAICA SPOT JUDA",
            amount: 2067, kind: "charge", state: "provisional",
            source: "amex_alert"
        )
        let gift = try txn(
            date: "2026-12-14", merchant: "KEHOT PUBLICATION SOCIETY",
            amount: 50131, kind: "charity", state: "provisional"
        )
        var charity = TransactionFilters()
        charity.status = .charity
        XCTAssertEqual(charity.apply(to: [charge, gift]).map(\.id), [gift.id])
        var tzedaka = TransactionFilters()
        tzedaka.status = .tzedaka
        XCTAssertEqual(tzedaka.apply(to: [charge, gift]).map(\.id), [gift.id])
    }

    func testEmptyReasonEmailRowStaysUserExcluded() throws {
        // Older email rows with no reason: nothing proves a
        // merge, so they stay visible as user-excluded.
        let old = try txn(
            merchant: "SOME SHUL", amount: 700, state: "excluded", excluded: true,
            source: "amex_alert", excludeReason: ""
        )
        XCTAssertFalse(old.isAutoMergedShell)
        XCTAssertEqual(TransactionFilters().apply(to: [old]).map(\.id), [old.id])
        XCTAssertEqual(TransactionFormatting.stateWord(for: old), "Excluded")
    }
}
