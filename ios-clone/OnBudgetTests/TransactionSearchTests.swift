import XCTest
import SwiftUI
import UIKit
@testable import OnBudget
import OnBudgetKit

/// Case-insensitive search (owner, Nov 22, 2026 — build 56:
/// "Searches shouldn't be caps lock sensitive"). The database
/// stores merchant names in ALL CAPS (e.g. "YEHOSHUA FRIEDMAN"),
/// so a case-sensitive lookup misses them. `TransactionFilters`
/// already lowercases both sides (`apply(to:)` in
/// TransactionFormatting.swift: the query is lowercased and the
/// merchant match is `tx.merchant.lowercased().contains(query)`);
/// these tests pin that behaviour so a future change cannot
/// reintroduce caps sensitivity. The bank/email dedupe merge is a
/// separate path (it normalizes with UPPER + strip
/// non-alphanumeric) and is NOT covered here — no fuzzy matching.
///
/// NOTE: `Transaction` has no public memberwise init (the app
/// decodes rows from Supabase JSON), so the fixture below decodes
/// a row from JSON instead of calling the init — the same shape
/// the app receives.
final class TransactionSearchTests: XCTestCase {
    private func txn(
        date: String = "2026-11-22",
        merchant: String,
        amount: Int = 10000,
        kind: String = "income",
        state: String = "verified",
        excluded: Bool = false,
        eventFundId: UUID? = nil
    ) throws -> OnBudgetKit.Transaction {
        var json: [String: Any] = [
            "id": UUID().uuidString,
            "household_id": UUID().uuidString,
            "date": date,
            "merchant": merchant,
            "amount_cents": amount,
            "card_suffix": "1636",
            "source": "plaid",
            "state": state,
            "kind": kind,
            "fund_allocation_cents": 0,
            "excluded": excluded,
            "exclude_reason": excluded ? "not spending" : "",
            "late": false,
            "external_id": NSNull(),
            "dedupe_hash": UUID().uuidString,
            "original_purchase_id": NSNull(),
            "pre_exclusion_state": excluded ? "verified" : NSNull(),
            "plaid_pending_transaction_id": NSNull(),
            "plaid_transaction_id": NSNull(),
            "created_at": "2026-11-22T00:00:00Z",
        ]
        if let eventFundId { json["event_fund_id"] = eventFundId.uuidString }
        let data = try JSONSerialization.data(withJSONObject: json)
        return try JSONDecoder().decode(OnBudgetKit.Transaction.self, from: data)
    }

    func testLowercaseQueryMatchesUppercaseMerchant() throws {
        // The owner's case: stored "YEHOSHUA FRIEDMAN", typed "yehoshua friedman".
        var filters = TransactionFilters()
        filters.search = "yehoshua friedman"
        let rows = [try txn(merchant: "YEHOSHUA FRIEDMAN")]
        XCTAssertEqual(filters.apply(to: rows).count, 1)
        XCTAssertEqual(filters.apply(to: rows).first?.merchant, "YEHOSHUA FRIEDMAN")
    }

    func testUppercaseQueryMatchesLowercaseMerchant() throws {
        // And vice versa: a lowercase-stored merchant matches an uppercase query.
        var filters = TransactionFilters()
        filters.search = "AVRAHAM FRIEDMAN"
        let rows = [try txn(merchant: "avraham friedman")]
        XCTAssertEqual(filters.apply(to: rows).count, 1)
        XCTAssertEqual(filters.apply(to: rows).first?.merchant, "avraham friedman")
    }

    func testMixedCaseQueryMatchesUppercaseMerchant() throws {
        // Title Case typed in the search field still finds the ALL CAPS row.
        var filters = TransactionFilters()
        filters.search = "Yehoshua Friedman"
        let rows = [try txn(merchant: "YEHOSHUA FRIEDMAN")]
        XCTAssertEqual(filters.apply(to: rows).count, 1)
    }

    func testLowercasePartialQueryMatchesBothCases() throws {
        // A lowercase substring finds every casing of the name.
        var filters = TransactionFilters()
        filters.search = "friedman"
        let rows = [
            try txn(date: "2026-11-22", merchant: "YEHOSHUA FRIEDMAN"),
            try txn(date: "2026-11-21", merchant: "avraham friedman"),
        ]
        XCTAssertEqual(filters.apply(to: rows).count, 2)
    }

    func testUnrelatedQueryStillMatchesNothing() throws {
        // Case-insensitivity must not turn the search into match-everything.
        var filters = TransactionFilters()
        filters.search = "zebra"
        let rows = [try txn(merchant: "YEHOSHUA FRIEDMAN")]
        XCTAssertEqual(filters.apply(to: rows).count, 0)
    }

    // MARK: - Search by fund name (Dec 5, 2026 — owner feedback)

    func testFundNameQueryMatchesTaggedRows() throws {
        // The owner's case: "chanukah" finds the Chanuka rows even
        // though no merchant says so. The live fund is spelled
        // "Chanuka" (no h); the query contains the fund name, so
        // the either-way match fires.
        let fundId = UUID()
        var filters = TransactionFilters()
        filters.search = "chanukah"
        let tagged = try txn(merchant: "TARGET", kind: "charge", eventFundId: fundId)
        let untagged = try txn(merchant: "WALMART", kind: "charge")
        let rows = [tagged, untagged]
        let found = filters.apply(to: rows, fundNames: [tagged.id: "Chanuka"])
        XCTAssertEqual(found.count, 1)
        XCTAssertEqual(found.first?.merchant, "TARGET")
    }

    func testFundNameQueryExactSpellingMatchesToo() throws {
        // And the fund's own spelling matches the same way.
        let fundId = UUID()
        var filters = TransactionFilters()
        filters.search = "chanuka"
        let tagged = try txn(merchant: "TARGET", kind: "charge", eventFundId: fundId)
        let found = filters.apply(to: [tagged], fundNames: [tagged.id: "Chanuka"])
        XCTAssertEqual(found.count, 1)
    }

    func testMainFundNamesMatchTheirRows() throws {
        // The main funds are search words too: an untagged charge
        // is Spending, a gift is Tzedaka, a fund charge is Extra
        // Spending.
        var filters = TransactionFilters()
        filters.search = "spending"
        let charge = try txn(merchant: "TARGET", kind: "charge")
        let gift = try txn(merchant: "TENYAD", kind: "charity")
        XCTAssertEqual(filters.apply(to: [charge, gift], fundNames: [charge.id: "Spending", gift.id: "Tzedaka"]).count, 1)
        filters.search = "tzedaka"
        XCTAssertEqual(filters.apply(to: [charge, gift], fundNames: [charge.id: "Spending", gift.id: "Tzedaka"]).count, 1)
        filters.search = "extra spending"
        let fundCharge = try txn(merchant: "TARGET", kind: "fund_charge")
        XCTAssertEqual(filters.apply(to: [charge, fundCharge], fundNames: [charge.id: "Spending", fundCharge.id: "Extra Spending"]).count, 1)
    }

    // MARK: - Search by transaction type (Dec 5, 2026 — owner feedback)

    func testTypeQueryMatchesOnlyThatKind() throws {
        // "refund" finds refunds, "payment" payments, "transfer"
        // transfers, "income" income — and nothing else.
        let rows = [
            try txn(merchant: "AMAZON", amount: -5000, kind: "refund"),
            try txn(merchant: "AMEX", kind: "payment"),
            try txn(merchant: "CHASE", kind: "transfer"),
            try txn(merchant: "CHEDER", kind: "income"),
            try txn(merchant: "TARGET", kind: "charge"),
        ]
        var filters = TransactionFilters()
        filters.search = "refund"
        XCTAssertEqual(filters.apply(to: rows).map(\.merchant), ["AMAZON"])
        filters.search = "payment"
        XCTAssertEqual(filters.apply(to: rows).map(\.merchant), ["AMEX"])
        filters.search = "transfer"
        XCTAssertEqual(filters.apply(to: rows).map(\.merchant), ["CHASE"])
        filters.search = "income"
        XCTAssertEqual(filters.apply(to: rows).map(\.merchant), ["CHEDER"])
        filters.search = "purchase"
        XCTAssertEqual(filters.apply(to: rows).map(\.merchant), ["TARGET"])
    }

    func testPluralTypeQueryMatchesKind() throws {
        // A plural still finds its kind: the query contains the
        // type word ("refunds" contains "refund").
        var filters = TransactionFilters()
        filters.search = "refunds"
        let rows = [
            try txn(merchant: "AMAZON", amount: -5000, kind: "refund"),
            try txn(merchant: "TARGET", kind: "charge"),
        ]
        XCTAssertEqual(filters.apply(to: rows).map(\.merchant), ["AMAZON"])
    }

    func testCharityQueryMatchesTzedakaRows() throws {
        // The type label for a gift reads "Tzedaka", but the user
        // types "charity" — the kind words carry the synonym.
        var filters = TransactionFilters()
        filters.search = "charity"
        let gift = try txn(merchant: "TENYAD", kind: "charity")
        let charge = try txn(merchant: "TARGET", kind: "charge")
        XCTAssertEqual(filters.apply(to: [gift, charge]).map(\.merchant), ["TENYAD"])
    }

    func testKindSearchWords() throws {
        // The words themselves: label + stored kind + synonyms.
        let gift = try txn(merchant: "TENYAD", kind: "charity")
        XCTAssertTrue(TransactionFormatting.kindSearchWords(for: gift).contains("Tzedaka"))
        XCTAssertTrue(TransactionFormatting.kindSearchWords(for: gift).contains("charity"))
        let refund = try txn(merchant: "AMAZON", kind: "refund")
        XCTAssertTrue(TransactionFormatting.kindSearchWords(for: refund).contains("Refund"))
        let cashback = try txn(merchant: "AMEX", kind: "cashback")
        XCTAssertTrue(TransactionFormatting.kindSearchWords(for: cashback).contains("cash back"))
    }

    // MARK: - Fund filter (Dec 5, 2026 — Item C, Half 1)

    func testEventFundFilterMatchesOnlyThatFund() throws {
        // Matching is eventFundId == the fund's id: one fund's rows
        // only, whatever their merchants say.
        let chanuka = UUID()
        let other = UUID()
        var filters = TransactionFilters()
        filters.eventFundId = chanuka
        filters.eventFundName = "Chanuka"
        let rows = [
            try txn(merchant: "TARGET", kind: "charge", eventFundId: chanuka),
            try txn(merchant: "WALMART", kind: "charge", eventFundId: other),
            try txn(merchant: "AMAZON", kind: "charge"),
        ]
        XCTAssertEqual(filters.apply(to: rows).map(\.merchant), ["TARGET"])
    }

    func testEventFundFilterComposesWithState() throws {
        // A state-ish status composes with a fund filter.
        let fundId = UUID()
        var filters = TransactionFilters()
        filters.eventFundId = fundId
        filters.status = .pending
        let pending = try txn(merchant: "TARGET", kind: "charge", state: "provisional", eventFundId: fundId)
        let posted = try txn(merchant: "WALMART", kind: "charge", eventFundId: fundId)
        XCTAssertEqual(filters.apply(to: [pending, posted]).map(\.merchant), ["TARGET"])
    }

    func testSpendingStatusStillExcludesFundTaggedRows() throws {
        // Regression pin (Dec 1, 2026): a fund-tagged charge counts
        // against its fund, not weekly spending — the Spending
        // filter must not pick it up, and the fund filter is the way
        // to see it.
        let fundId = UUID()
        var filters = TransactionFilters()
        filters.status = .spending
        let tagged = try txn(merchant: "TARGET", kind: "charge", eventFundId: fundId)
        let plain = try txn(merchant: "WALMART", kind: "charge")
        XCTAssertEqual(filters.apply(to: [tagged, plain]).map(\.merchant), ["WALMART"])
        filters.status = .all
        filters.eventFundId = fundId
        XCTAssertEqual(filters.apply(to: [tagged, plain]).map(\.merchant), ["TARGET"])
    }

    func testFundRowsStayVisibleUnderAll() throws {
        // An ended fund's rows stay under All — only its filter
        // entry drops off.
        let fundId = UUID()
        let filters = TransactionFilters()
        let tagged = try txn(merchant: "TARGET", kind: "charge", eventFundId: fundId)
        XCTAssertEqual(filters.apply(to: [tagged]).count, 1)
    }

    func testFundChipAndClear() throws {
        // The fund filter drives the active state and carries its
        // own chip, labelled with the fund's name; clearing the chip
        // clears the filter.
        var filters = TransactionFilters()
        XCTAssertFalse(filters.isSearchOrFilterActive)
        filters.eventFundId = UUID()
        filters.eventFundName = "Chanuka"
        XCTAssertTrue(filters.isSearchOrFilterActive)
        XCTAssertEqual(filters.activeChips.map { $0.key }, ["fund"])
        XCTAssertEqual(filters.activeChips.map { $0.label }, ["Chanuka"])
        filters.clearChip("fund")
        XCTAssertNil(filters.eventFundId)
        XCTAssertNil(filters.eventFundName)
        XCTAssertFalse(filters.isSearchOrFilterActive)
    }

    func testShownTotalIsPlainSumOfShownRows() throws {
        // Owner, Dec 14, 2026: the header Total is the signed
        // sum of all shown rows — fund-tagged charges included,
        // whatever the filter. (It used to be net spending
        // only, which read $0 over fund rows and transfers.)
        let fundId = UUID()
        let rows = [
            try txn(merchant: "TARGET", amount: 10000, kind: "charge", eventFundId: fundId),
            try txn(merchant: "WALMART", amount: 5000, kind: "charge", eventFundId: fundId),
        ]
        XCTAssertEqual(TransactionFilters.shownTotal(for: rows), 15000)
    }

    // MARK: - Owner, Dec 14, 2026: "avraham" must not flag CHABAD

    func testAvrahamDoesNotMatchChabad() throws {
        // The owner's screenshot: search "avraham" returned
        // CHABAD GIRLS HIGH SCHOOL with a single "A" lit up.
        var filters = TransactionFilters()
        filters.search = "avraham"
        let chabad = try txn(date: TransactionFormatting.nyTodayString(),
                             merchant: "CHABAD GIRLS HIGH SCHOOL", amount: 500, kind: "charity")
        let avraham = try txn(merchant: "AVRAHAM FRIEDMAN", amount: 100000, kind: "transfer")
        XCTAssertEqual(filters.apply(to: [chabad, avraham]).map(\.merchant), ["AVRAHAM FRIEDMAN"])
        // No highlight ranges anywhere on the CHABAD row —
        // not the merchant, not the "Today" date label.
        XCTAssertTrue(SearchMatch.highlightRanges(in: "CHABAD GIRLS HIGH SCHOOL", query: "avraham").isEmpty)
        XCTAssertTrue(SearchMatch.highlightRanges(in: "Today", query: "avraham").isEmpty)
        XCTAssertTrue(SearchMatch.highlightRanges(in: "Dec 4", query: "avraham").isEmpty)
    }

    func testDateLabelIsNeverASearchMatch() throws {
        // "today" / "dec" must not match a row through its
        // rendered date label.
        var filters = TransactionFilters()
        let chabad = try txn(date: TransactionFormatting.nyTodayString(),
                             merchant: "CHABAD GIRLS HIGH SCHOOL", amount: 500, kind: "charity")
        filters.search = "today"
        XCTAssertEqual(filters.apply(to: [chabad]).count, 0)
        filters.search = "dec"
        XCTAssertEqual(filters.apply(to: [chabad]).count, 0)
    }

    func testPartialAndReorderedWordsMatch() throws {
        var filters = TransactionFilters()
        let avraham = try txn(merchant: "AVRAHAM FRIEDMAN", kind: "transfer")
        filters.search = "avra"
        XCTAssertEqual(filters.apply(to: [avraham]).count, 1)
        filters.search = "friedman avraham"
        XCTAssertEqual(filters.apply(to: [avraham]).count, 1)
        // Every word must match: one stray word kills it.
        filters.search = "avraham zebra"
        XCTAssertEqual(filters.apply(to: [avraham]).count, 0)
    }

    func testCardSuffixSearchStillWorks() throws {
        var filters = TransactionFilters()
        filters.search = "1636"
        let row = try txn(merchant: "TARGET", kind: "charge")
        XCTAssertEqual(filters.apply(to: [row]).count, 1)
    }

    func testHighlightRangesAreActualSubstrings() {
        let text = "AVRAHAM FRIEDMAN"
        let partial = SearchMatch.highlightRanges(in: text, query: "avra")
        XCTAssertEqual(partial.map { String(text[$0]) }, ["AVRA"])
        let both = SearchMatch.highlightRanges(in: text, query: "friedman avraham")
        XCTAssertEqual(both.map { String(text[$0]) }, ["AVRAHAM", "FRIEDMAN"])
        // Whole-label allowance: "chanukah" lights "Chanuka".
        let fund = SearchMatch.highlightRanges(in: "Chanuka", query: "chanukah")
        XCTAssertEqual(fund.map { String("Chanuka"[$0]) }, ["Chanuka"])
        // Bare number lights the formatted number run.
        let amount = SearchMatch.highlightRanges(in: "$7,000.00", query: "7000")
        XCTAssertEqual(amount.map { String("$7,000.00"[$0]) }, ["7,000.00"])
    }

    func testHighlightColoursAreBrightInBothModes() {
        // Owner, Dec 14, 2026: bright amber + dark ink, same
        // in Light and Dark Mode (no dark patch).
        XCTAssertEqual(TransactionFormatting.searchHighlightBackgroundHex, "#facc15")
        XCTAssertEqual(TransactionFormatting.searchHighlightForegroundHex, "#111827")
    }

    // MARK: - Owner, Dec 14, 2026: matches behind Load More

    @MainActor
    private func makeViewModel() -> TransactionsViewModel {
        let client = SupabaseClient(store: InMemorySessionStore(), transport: SearchStubTransport())
        let viewModel = TransactionsViewModel(client: client, householdId: UUID(), isAdmin: true)
        // Deterministic start: no persisted sort/month/card
        // filters, no shared whole-history cache from other tests.
        viewModel.filters = TransactionFilters()
        viewModel.historyCache = TransactionHistoryCache()
        return viewModel
    }

    @MainActor
    func testFewMatchesAcrossHistoryAllShowWithoutLoadMore() throws {
        // 4 matches spread across history, only 1 on the
        // loaded page: all 4 show, no Load More, and the
        // count/total cover all 4.
        let matches = try (0..<4).map { i in
            try txn(date: "2026-11-2\(i)", merchant: "AVRAHAM FRIEDMAN", amount: 1000, kind: "charge")
        }
        let chabad = try txn(merchant: "CHABAD GIRLS HIGH SCHOOL", amount: 500, kind: "charity")
        let viewModel = makeViewModel()
        viewModel.adoptLoadedPageForTesting([matches[0], chabad], hasMore: true)
        viewModel.adoptSearchCorpus(matches + [chabad])
        viewModel.filters.search = "avraham"
        XCTAssertEqual(viewModel.shownTransactions.count, 4)
        XCTAssertFalse(viewModel.showsLoadMore)
        XCTAssertEqual(viewModel.countLine, "4 transactions · Total $40.00")
    }

    @MainActor
    func testMatchesBeyondPageMaximumShowLoadMore() async throws {
        // 60 matches across the whole history: exactly the
        // first 25 render, Load More appears, and the header
        // says so — "Showing 25 of 60" with the Total summing
        // only the rendered rows (owner, Dec 17, 2026: the
        // header must never claim rows the page does not
        // render). Each manual tap reveals the next 25 and
        // the header grows with it (then the button hides).
        let matches = try (0..<60).map { _ in
            try txn(merchant: "AVRAHAM FRIEDMAN", amount: 1000, kind: "charge")
        }
        let viewModel = makeViewModel()
        viewModel.adoptLoadedPageForTesting(Array(matches.prefix(50)), hasMore: true)
        viewModel.adoptSearchCorpus(matches)
        viewModel.filters.search = "avraham"
        XCTAssertEqual(viewModel.shownTransactions.count, 25)
        XCTAssertTrue(viewModel.showsLoadMore)
        XCTAssertEqual(viewModel.countLine, "Showing 25 of 60 transactions · Total $250.00")
        await viewModel.loadMore()
        XCTAssertEqual(viewModel.shownTransactions.count, 50)
        XCTAssertEqual(viewModel.countLine, "Showing 50 of 60 transactions · Total $500.00")
        await viewModel.loadMore()
        XCTAssertEqual(viewModel.shownTransactions.count, 60)
        XCTAssertEqual(viewModel.countLine, "60 transactions · Total $600.00")
        XCTAssertFalse(viewModel.showsLoadMore)
    }

    // MARK: - Owner, Dec 14, 2026: Total sums all shown rows

    @MainActor
    func testAvrahamSearchTotalIncludesExcludedRows() throws {
        // The owner's screenshot: search "avraham" shows six
        // transfer rows — +$1,000 today, +$100 excluded,
        // +$1,000, +$1,000, +$1,000 excluded, +$1,000 excluded
        // — and the header read "6 transactions · Total $0.00"
        // because the old total counted net spending only.
        // Money in is stored negative, so the signed sum is
        // -510000, reading "+$5,100.00".
        let rows = [
            try txn(date: "2026-12-14", merchant: "AVRAHAM FRIEDMAN", amount: -100000, kind: "transfer"),
            try txn(date: "2026-12-09", merchant: "AVRAHAM FRIEDMAN", amount: -10000, kind: "transfer", state: "excluded", excluded: true),
            try txn(date: "2026-12-04", merchant: "AVRAHAM FRIEDMAN", amount: -100000, kind: "transfer"),
            try txn(date: "2026-11-29", merchant: "AVRAHAM FRIEDMAN", amount: -100000, kind: "transfer"),
            try txn(date: "2026-11-20", merchant: "AVRAHAM FRIEDMAN", amount: -100000, kind: "transfer", state: "excluded", excluded: true),
            try txn(date: "2026-11-15", merchant: "AVRAHAM FRIEDMAN", amount: -100000, kind: "transfer", state: "excluded", excluded: true),
        ]
        let viewModel = makeViewModel()
        viewModel.adoptLoadedPageForTesting(rows, hasMore: false)
        viewModel.adoptSearchCorpus(rows)
        viewModel.filters.search = "avraham"
        XCTAssertEqual(viewModel.shownTransactions.count, 6)
        XCTAssertEqual(viewModel.countLine, "6 transactions · Total +$5,100.00")
    }

    func testShownTotalSignsAcrossKinds() throws {
        // Spending keeps its sign (stored positive, total
        // positive); income is money in (stored negative);
        // a mixed list nets the visible amounts.
        let spending = [
            try txn(merchant: "WALMART", amount: 10000, kind: "charge"),
            try txn(merchant: "TARGET", amount: 5000, kind: "charge"),
        ]
        XCTAssertEqual(TransactionFilters.shownTotal(for: spending), 15000)
        let income = [
            try txn(merchant: "CHEDER", amount: -200000, kind: "income"),
            try txn(merchant: "CHEDER", amount: -100000, kind: "income"),
        ]
        XCTAssertEqual(TransactionFilters.shownTotal(for: income), -300000)
        let mixed = spending + income + [
            try txn(merchant: "WALMART", amount: -2000, kind: "refund"),
            try txn(merchant: "TOIREM", amount: 100, kind: "charity"),
        ]
        // 15000 - 300000 - 2000 + 100
        XCTAssertEqual(TransactionFilters.shownTotal(for: mixed), -286900)
    }
    // MARK: - Owner, Dec 15–16, 2026: 25-row cap, manual Load More only

    /// The real list view over a stub-backed view model, so a
    /// test can build the row view for every shown transaction
    /// exactly as `listContent`'s ForEach does.
    @MainActor
    private func makeTransactionsView(viewModel: TransactionsViewModel) -> TransactionsView {
        let client = SupabaseClient(store: InMemorySessionStore(), transport: SearchStubTransport())
        return TransactionsView(
            viewModel: viewModel,
            appState: AppViewModel(client: client),
            reviewViewModel: FundsViewModel(context: FundsContext(
                client: client, householdId: UUID(), role: .admin, userId: UUID())))
    }

    /// Build 166 regression pin: every shown transaction must
    /// build a REAL row view. The Dec 15 first-row-identity fix
    /// left `let row = TransactionRowView(...)` as the only
    /// statement of an `@ViewBuilder` body, which builds
    /// `EmptyView` — header, Review banner and Load More all
    /// correct, zero rows on screen, compile green. A view-model
    /// count assertion alone cannot catch that; the row type can.
    @MainActor
    private func assertShownRowsRenderRealRowViews(
        _ view: TransactionsView, _ viewModel: TransactionsViewModel,
        file: StaticString = #filePath, line: UInt = #line
    ) {
        XCTAssertFalse(viewModel.shownTransactions.isEmpty,
                       "a loaded list must show rows", file: file, line: line)
        for (index, transaction) in viewModel.shownTransactions.enumerated() {
            let rowType = String(describing: type(of: view.transactionRow(
                transaction, isFirst: index == 0,
                duplicateIds: [], refundedIds: [])))
            XCTAssertTrue(rowType.contains("TransactionRowView"),
                          "row \(index) built \(rowType), not a TransactionRowView",
                          file: file, line: line)
            XCTAssertFalse(rowType.contains("EmptyView"),
                           "row \(index) built EmptyView — the build 166 empty list",
                           file: file, line: line)
        }
    }

    @MainActor
    func testAccumulatedPagesRenderCappedAt25() async throws {
        // 214 accumulated rows render the FIRST 25 (no offset);
        // the header reads "Showing 25 of 214" and its Total
        // sums only those 25 (owner, Dec 17, 2026); a manual Load More
        // tap (the only way the list grows — no auto-load)
        // reveals the next 25 from cache, no fetch; a tab-switch
        // return (capVisibleRows, the view's onAppear call)
        // re-caps to a still-visible 25 and Load More works
        // again from there.
        let rows = try (0..<214).map { _ in
            try txn(merchant: "WALMART", amount: 100, kind: "charge")
        }
        let viewModel = makeViewModel()
        let view = makeTransactionsView(viewModel: viewModel)
        viewModel.adoptLoadedPageForTesting(rows, hasMore: true)
        XCTAssertEqual(viewModel.allMatches.count, 214)
        XCTAssertEqual(viewModel.shownTransactions.map(\.id),
                       Array(rows.prefix(25)).map(\.id))
        XCTAssertEqual(viewModel.countLine, "Showing 25 of 214 transactions · Total $25.00")
        XCTAssertTrue(viewModel.showsLoadMore)
        assertShownRowsRenderRealRowViews(view, viewModel)

        await viewModel.loadMore()
        XCTAssertEqual(viewModel.shownTransactions.map(\.id),
                       Array(rows.prefix(50)).map(\.id))
        XCTAssertEqual(viewModel.countLine, "Showing 50 of 214 transactions · Total $50.00")
        XCTAssertTrue(viewModel.showsLoadMore)
        assertShownRowsRenderRealRowViews(view, viewModel)

        // Tab return: rows visible again at the cap, never empty.
        viewModel.capVisibleRows()
        XCTAssertEqual(viewModel.shownTransactions.map(\.id),
                       Array(rows.prefix(25)).map(\.id))
        XCTAssertEqual(viewModel.countLine, "Showing 25 of 214 transactions · Total $25.00")
        XCTAssertTrue(viewModel.showsLoadMore)
        assertShownRowsRenderRealRowViews(view, viewModel)

        await viewModel.loadMore()
        XCTAssertEqual(viewModel.shownTransactions.count, 50)
        assertShownRowsRenderRealRowViews(view, viewModel)
    }

    @MainActor
    func testOwnerVideo108HeaderStillRendersRows() async throws {
        // Build 166 owner video (Dec 15, 2026): header "108
        // transactions", "4 things need
        // review" banner and a Load More button at the top —
        // and NO rows. The header/banner/button read
        // allMatches/shownTransactions, which were correct; the
        // row builder returned EmptyView. Pin the whole state:
        // Load More offered, 25 real rows rendered (50 after
        // Load More), and — owner, Dec 17, 2026 — a header
        // that says "Showing 25 of 108" with the Total summing
        // only the rendered rows, never the full set.
        var rows = try (0..<107).map { _ in
            try txn(merchant: "CHEDER", amount: -6000, kind: "income")
        }
        rows.append(try txn(merchant: "CHEDER", amount: -7649, kind: "income"))
        let viewModel = makeViewModel()
        let view = makeTransactionsView(viewModel: viewModel)
        viewModel.adoptLoadedPageForTesting(rows, hasMore: true)
        XCTAssertEqual(viewModel.allMatches.count, 108)
        XCTAssertEqual(viewModel.countLine, "Showing 25 of 108 transactions · Total +$1,500.00")
        XCTAssertEqual(viewModel.shownTransactions.count, 25)
        XCTAssertTrue(viewModel.showsLoadMore)
        assertShownRowsRenderRealRowViews(view, viewModel)

        await viewModel.loadMore()
        XCTAssertEqual(viewModel.shownTransactions.count, 50)
        XCTAssertEqual(viewModel.countLine, "Showing 50 of 108 transactions · Total +$3,000.00")
        assertShownRowsRenderRealRowViews(view, viewModel)
    }

    /// Host the REAL list content in a ScrollView, exactly as
    /// the page does, and return the scroll view's rendered
    /// content height. This is the pin builds 166/167 lacked:
    /// every view-model count and row-type assertion above
    /// passed while the device rendered a thin bar with zero
    /// rows. Only a laid-out height catches a container that
    /// collapses (EmptyView rows, a zero-height stack, a
    /// branch that builds nothing).
    @MainActor
    private func hostedListContentHeight(_ view: TransactionsView, windowHeight: CGFloat = 844) -> CGFloat {
        let host = UIHostingController(rootView: ScrollView { view.listContent.padding() })
        let window = UIWindow(frame: CGRect(x: 0, y: 0, width: 390, height: windowHeight))
        window.rootViewController = host
        window.makeKeyAndVisible()
        host.view.frame = window.bounds
        host.view.layoutIfNeeded()
        func findScrollView(_ candidate: UIView) -> UIScrollView? {
            if let scrollView = candidate as? UIScrollView { return scrollView }
            for subview in candidate.subviews {
                if let found = findScrollView(subview) { return found }
            }
            return nil
        }
        let height = findScrollView(host.view)?.contentSize.height ?? 0
        window.isHidden = true
        window.rootViewController = nil
        return height
    }

    @MainActor
    func testHostedListRendersFullRowHeight() async throws {
        // Build 167 owner screenshot (Dec 16, 2026): "108
        // transactions · Total +$6,240.28", 6-things-review
        // banner, Load More — and zero rows, the list a thin
        // bar. The row-builder fix (8946f6d) was in the build
        // and the row-type pin above passed; the container
        // still collapsed on device. Pin the rendered height:
        // 25 capped rows at ~68pt each (40pt icon/text column
        // + 28pt vertical padding) plus dividers is ~1,700pt
        // of scroll content — never a thin bar (~24pt of
        // dividers, the build 166/167 shape).
        let rows = try (0..<108).map { _ in
            try txn(merchant: "CHEDER", amount: -6000, kind: "income")
        }
        let viewModel = makeViewModel()
        let view = makeTransactionsView(viewModel: viewModel)
        viewModel.adoptLoadedPageForTesting(rows, hasMore: true)
        XCTAssertEqual(viewModel.shownTransactions.count, 25)
        XCTAssertTrue(viewModel.showsLoadMore)

        // The list must stay a LAZY stack (build 165's
        // container): off-screen rows are deferred, so the
        // first render builds one page, not the whole history.
        let listType = String(describing: type(of: view.listContent))
        XCTAssertTrue(listType.contains("LazyVStack"),
                      "listContent built \(listType), not a LazyVStack")

        let cappedHeight = hostedListContentHeight(view)
        XCTAssertGreaterThan(cappedHeight, 1200,
                             "25 shown rows rendered \(cappedHeight)pt of scroll content — the build 166/167 thin bar")
        XCTAssertLessThan(cappedHeight, 2300,
                          "initial render is \(cappedHeight)pt — more than the first 25 rows rendered (50 would be ~3,400pt)")

        // No auto-append (owner, Dec 16, 2026): host the list
        // in a window tall enough that EVERY rendered row —
        // including the last — is on screen. With the removed
        // infinite-scroll onAppear this grew the cap
        // 25→50→75… on entry; now hosting/scrolling to the
        // bottom changes nothing. Give any (wrongly) scheduled
        // loadMore task a beat to land first.
        _ = hostedListContentHeight(view, windowHeight: 5000)
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(viewModel.matchLimit, 25,
                       "hosting the full list grew the cap — an auto-load trigger is back")
        XCTAssertEqual(viewModel.shownTransactions.count, 25)

        // Manual Load More appends exactly the next 25, and
        // hosting that grown list fully on screen still does
        // not auto-append a third page.
        await viewModel.loadMore()
        XCTAssertEqual(viewModel.matchLimit, 50)
        XCTAssertEqual(viewModel.shownTransactions.count, 50)
        let grownHeight = hostedListContentHeight(view, windowHeight: 5000)
        XCTAssertGreaterThan(grownHeight, cappedHeight + 1000,
                             "50 shown rows rendered \(grownHeight)pt vs \(cappedHeight)pt at 25 — Load More rows are not rendering")
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(viewModel.shownTransactions.count, 50,
                       "hosting the grown list auto-appended — manual Load More only")
    }

    @MainActor
    func testFilterMatchesWholeHistoryButRenders25ThenManualPages() async throws {
        // Owner, Dec 16, 2026: search/filter matching still
        // covers the WHOLE history, but the render is capped
        // at exactly 25 first; each manual Load More appends
        // exactly 25; the button hides when nothing remains.
        let rows = try (0..<60).map { _ in
            try txn(merchant: "WALMART", amount: 100, kind: "charge")
        }
        let viewModel = makeViewModel()
        viewModel.adoptLoadedPageForTesting(Array(rows.prefix(25)), hasMore: true)
        viewModel.adoptSearchCorpus(rows)
        viewModel.filters.status = .spending
        XCTAssertEqual(viewModel.allMatches.count, 60,
                       "filter must match across the whole history, not just the loaded page")
        XCTAssertEqual(viewModel.shownTransactions.count, 25)
        XCTAssertEqual(viewModel.matchLimit, 25)
        XCTAssertTrue(viewModel.showsLoadMore)

        await viewModel.loadMore()
        XCTAssertEqual(viewModel.shownTransactions.count, 50)
        XCTAssertTrue(viewModel.showsLoadMore)

        await viewModel.loadMore()
        XCTAssertEqual(viewModel.shownTransactions.count, 60)
        XCTAssertFalse(viewModel.showsLoadMore,
                       "Load More must hide once every match is rendered")

        await viewModel.loadMore()
        XCTAssertEqual(viewModel.shownTransactions.count, 60,
                       "Load More with nothing left is a no-op")
    }

    @MainActor
    func testLoadMoreHiddenWhenNothingToExtend() throws {
        let viewModel = makeViewModel()
        // Empty result: never offers Load More, even with
        // older rows unloaded (owner, Dec 5, 2026).
        viewModel.adoptLoadedPageForTesting([], hasMore: true)
        XCTAssertFalse(viewModel.showsLoadMore)
        // Everything already rendered and no older rows.
        let rows = try (0..<10).map { _ in
            try txn(merchant: "WALMART", amount: 100, kind: "charge")
        }
        viewModel.adoptLoadedPageForTesting(rows, hasMore: false)
        XCTAssertEqual(viewModel.shownTransactions.count, 10)
        XCTAssertFalse(viewModel.showsLoadMore)
    }

    /// Grow a view model's render cap to 75 the manual way, as
    /// a user paging deep into a list would.
    @MainActor
    private func growCapTo75(_ viewModel: TransactionsViewModel) async throws {
        let rows = try (0..<214).map { _ in
            try txn(merchant: "WALMART", amount: 100, kind: "charge")
        }
        viewModel.adoptLoadedPageForTesting(rows, hasMore: true)
        await viewModel.loadMore()
        await viewModel.loadMore()
        XCTAssertEqual(viewModel.matchLimit, 75)
        XCTAssertEqual(viewModel.shownTransactions.count, 75)
    }

    @MainActor
    func testWeekTzedakaAndFundHandoffsResetCapTo25() async throws {
        // Owner, Dec 16, 2026 ("starts with too many rows"):
        // entering a week / Tzedaka / fund list after paging
        // deep in the plain list used to carry the grown cap
        // into the new list's first render — those handoffs
        // never reset it. Each must start at exactly 25.
        let weekViewModel = makeViewModel()
        try await growCapTo75(weekViewModel)
        await weekViewModel.applyWeekFilter(weekStart: "2026-12-13")
        XCTAssertEqual(weekViewModel.matchLimit, 25,
                       "week list must render 25 first")

        let tzedakaViewModel = makeViewModel()
        try await growCapTo75(tzedakaViewModel)
        await tzedakaViewModel.applyTzedakaFilter()
        XCTAssertEqual(tzedakaViewModel.matchLimit, 25,
                       "Tzedaka list must render 25 first")

        let fundViewModel = makeViewModel()
        try await growCapTo75(fundViewModel)
        await fundViewModel.applyFundFilter(.spending)
        XCTAssertEqual(fundViewModel.matchLimit, 25,
                       "fund list must render 25 first")
    }

    @MainActor
    func testRefreshInPlaceKeepsGrownCap() async throws {
        // The deliberate exception: a refresh over a loaded
        // list (pull-to-refresh, auto-sync trailing load,
        // post-mutation reload) must not collapse a list the
        // user paged deep into — only initial entries re-cap.
        let viewModel = makeViewModel()
        try await growCapTo75(viewModel)
        await viewModel.load()
        XCTAssertEqual(viewModel.matchLimit, 75)
    }
}

private final class SearchStubTransport: HTTPTransport, @unchecked Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!
        return (Data("[]".utf8), response)
    }
}
