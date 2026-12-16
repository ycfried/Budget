// OnBudgetKitTests — TransactionHistoryCacheTests.swift
//
// Speed (owner, Dec 15, 2026 — load only what's necessary):
//   * One shared whole-history copy across Funds / Review /
//     Transactions, with a TTL, in-flight joining, forced
//     refresh, and invalidation on mutation/sync.
//   * `fetchAllPages` fetches its pages concurrently after a
//     count-first page, preserving order and completeness.
//   * Transaction (and fund-request / savings / audit) reads
//     select exactly the columns their models decode — no `*`.
//
// Fixtures only — stub transports, no network.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import OnBudgetKit

// MARK: - Fixtures

/// Lock-guarded mutable box for @Sendable fetch closures.
private final class Box<T>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: T
    init(_ value: T) { self.value = value }
    func get() -> T { lock.lock(); defer { lock.unlock() }; return value }
    func set(_ newValue: T) { lock.lock(); value = newValue; lock.unlock() }
    @discardableResult
    func mutate<R>(_ body: (inout T) -> R) -> R {
        lock.lock(); defer { lock.unlock() }; return body(&value)
    }
}

private func makeTransaction(merchant: String, date: String = "2026-12-01", excluded: Bool = false) throws -> Transaction {
    let json: [String: Any] = [
        "id": UUID().uuidString,
        "household_id": UUID().uuidString,
        "date": date,
        "merchant": merchant,
        "amount_cents": 1000,
        "card_suffix": "1636",
        "source": "plaid",
        "state": excluded ? "excluded" : "verified",
        "kind": "charge",
        "fund_allocation_cents": 0,
        "excluded": excluded,
        "exclude_reason": excluded ? "not spending" : "",
        "late": false,
        "external_id": NSNull(),
        "dedupe_hash": UUID().uuidString,
        "original_purchase_id": NSNull(),
        "event_fund_id": NSNull(),
        "pre_exclusion_state": NSNull(),
        "plaid_pending_transaction_id": NSNull(),
        "plaid_transaction_id": NSNull(),
        "p2p_method": NSNull(),
        "logo_url": NSNull(),
        "created_at": "2026-12-01T00:00:00Z",
    ]
    let data = try JSONSerialization.data(withJSONObject: json)
    return try JSONDecoder().decode(Transaction.self, from: data)
}

// MARK: - Shared history cache

@MainActor
final class TransactionHistoryCacheTests: XCTestCase {

    func testPassiveReaderReusesFreshCopyWithinTTL() async throws {
        let clock = Box(Date(timeIntervalSince1970: 1_000_000))
        let cache = TransactionHistoryCache(ttl: 60, now: { clock.get() })
        let household = UUID()
        let fetches = Box(0)
        let fetch: @Sendable () async throws -> [Transaction] = {
            fetches.mutate { $0 += 1 }
            return [try makeTransaction(merchant: "AMAZON")]
        }
        let first = try await cache.history(householdId: household, fetch: fetch)
        clock.mutate { $0 = $0.addingTimeInterval(59) }
        let second = try await cache.history(householdId: household, fetch: fetch)
        XCTAssertEqual(fetches.get(), 1, "second passive read inside the TTL must not fetch")
        XCTAssertEqual(first.stamp, second.stamp)
        XCTAssertEqual(second.rows.map(\.merchant), ["AMAZON"])
    }

    func testPassiveReaderRefetchesAfterTTL() async throws {
        let clock = Box(Date(timeIntervalSince1970: 1_000_000))
        let cache = TransactionHistoryCache(ttl: 60, now: { clock.get() })
        let household = UUID()
        let fetches = Box(0)
        let fetch: @Sendable () async throws -> [Transaction] = {
            fetches.mutate { $0 += 1 }
            return []
        }
        _ = try await cache.history(householdId: household, fetch: fetch)
        clock.mutate { $0 = $0.addingTimeInterval(61) }
        _ = try await cache.history(householdId: household, fetch: fetch)
        XCTAssertEqual(fetches.get(), 2)
    }

    func testForceRefreshIgnoresFreshCopy() async throws {
        let cache = TransactionHistoryCache()
        let household = UUID()
        let fetches = Box(0)
        let fetch: @Sendable () async throws -> [Transaction] = {
            fetches.mutate { $0 += 1 }
            return []
        }
        _ = try await cache.history(householdId: household, fetch: fetch)
        _ = try await cache.history(householdId: household, forceRefresh: true, fetch: fetch)
        XCTAssertEqual(fetches.get(), 2, "an explicit refresh/export always reads the server")
    }

    func testInvalidateDropsCopy() async throws {
        let cache = TransactionHistoryCache()
        let household = UUID()
        let fetches = Box(0)
        let fetch: @Sendable () async throws -> [Transaction] = {
            fetches.mutate { $0 += 1 }
            return []
        }
        _ = try await cache.history(householdId: household, fetch: fetch)
        cache.invalidate()
        XCTAssertNil(cache.freshEntry(householdId: household))
        _ = try await cache.history(householdId: household, fetch: fetch)
        XCTAssertEqual(fetches.get(), 2, "a mutation/sync invalidation must force a refetch")
    }

    func testOtherHouseholdNeverReadsStoredCopy() async throws {
        let cache = TransactionHistoryCache()
        let fetches = Box(0)
        let fetch: @Sendable () async throws -> [Transaction] = {
            fetches.mutate { $0 += 1 }
            return []
        }
        _ = try await cache.history(householdId: UUID(), fetch: fetch)
        _ = try await cache.history(householdId: UUID(), fetch: fetch)
        XCTAssertEqual(fetches.get(), 2, "household switch must not serve the old household's rows")
    }

    func testConcurrentReadersJoinOneFetch() async throws {
        let cache = TransactionHistoryCache()
        let household = UUID()
        let fetches = Box(0)
        let fetch: @Sendable () async throws -> [Transaction] = {
            fetches.mutate { $0 += 1 }
            try await Task.sleep(nanoseconds: 100_000_000)
            return [try makeTransaction(merchant: "AMAZON")]
        }
        async let first = cache.history(householdId: household, fetch: fetch)
        async let second = cache.history(householdId: household, fetch: fetch)
        async let third = cache.history(householdId: household, forceRefresh: true, fetch: fetch)
        let stamps = try await [first.stamp, second.stamp, third.stamp]
        XCTAssertEqual(fetches.get(), 1, "Funds + Review + Transactions refreshing together cost one history fetch")
        XCTAssertEqual(Set(stamps).count, 1)
    }

    func testInvalidateDuringFlightPreventsStaleStoreAndJoin() async throws {
        let cache = TransactionHistoryCache()
        let household = UUID()
        let fetches = Box(0)
        // First fetch is slow and returns pre-mutation rows; the
        // post-invalidation fetch returns the new rows.
        let fetch: @Sendable () async throws -> [Transaction] = {
            let call = fetches.mutate { $0 += 1; return $0 }
            if call == 1 {
                try await Task.sleep(nanoseconds: 200_000_000)
                return [try makeTransaction(merchant: "BEFORE")]
            }
            return [try makeTransaction(merchant: "AFTER")]
        }
        let slowReader = Task { try await cache.history(householdId: household, fetch: fetch) }
        // Wait until the first fetch is actually in flight.
        while fetches.get() == 0 { try await Task.sleep(nanoseconds: 5_000_000) }
        cache.invalidate()
        let fresh = try await cache.history(householdId: household, fetch: fetch)
        XCTAssertEqual(fresh.rows.map(\.merchant), ["AFTER"],
                       "a reader after invalidation must not join the pre-mutation fetch")
        let slow = try await slowReader.value
        XCTAssertEqual(slow.rows.map(\.merchant), ["BEFORE"], "the original waiter still gets its answer")
        XCTAssertEqual(cache.freshEntry(householdId: household)?.rows.map(\.merchant), ["AFTER"],
                       "the unregistered fetch must not overwrite the stored copy")
        XCTAssertEqual(fetches.get(), 2)
    }

    func testFailedFetchStoresNothing() async throws {
        struct Boom: Error {}
        let cache = TransactionHistoryCache()
        let household = UUID()
        let fetches = Box(0)
        let fetch: @Sendable () async throws -> [Transaction] = {
            let call = fetches.mutate { $0 += 1; return $0 }
            if call == 1 { throw Boom() }
            return [try makeTransaction(merchant: "AMAZON")]
        }
        do {
            _ = try await cache.history(householdId: household, fetch: fetch)
            XCTFail("expected throw")
        } catch is Boom {}
        XCTAssertNil(cache.freshEntry(householdId: household))
        let retry = try await cache.history(householdId: household, fetch: fetch)
        XCTAssertEqual(retry.rows.count, 1)
        XCTAssertEqual(fetches.get(), 2)
    }
}

// MARK: - Parallel fetchAllPages

/// Thread-safe stub: records offsets, peak concurrency, and
/// serves `total` numbered rows in 1000-row pages.
private final class PagingStubTransport: HTTPTransport, @unchecked Sendable {
    let total: Int
    let includeCount: Bool
    let failOffset: Int?
    private let lock = NSLock()
    private(set) var offsets: [Int] = []
    private(set) var countRequests = 0
    private var active = 0
    private(set) var peakActive = 0

    init(total: Int, includeCount: Bool = true, failOffset: Int? = nil) {
        self.total = total
        self.includeCount = includeCount
        self.failOffset = failOffset
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let offset = Int(items.first(where: { $0.name == "offset" })?.value ?? "0") ?? 0
        lock.lock()
        offsets.append(offset)
        if request.value(forHTTPHeaderField: "Prefer") == "count=exact" { countRequests += 1 }
        active += 1
        peakActive = max(peakActive, active)
        lock.unlock()
        // Hold each page briefly so concurrent pages overlap.
        try await Task.sleep(nanoseconds: 50_000_000)
        lock.lock()
        active -= 1
        lock.unlock()
        if offset == failOffset {
            let response = HTTPURLResponse(url: request.url!, statusCode: 500, httpVersion: nil, headerFields: nil)!
            return (Data("{}".utf8), response)
        }
        let end = min(offset + 1000, total)
        let rows = offset < end ? (offset..<end).map { ["n": $0] } : []
        let data = try JSONSerialization.data(withJSONObject: rows)
        var headers: [String: String]?
        if includeCount {
            headers = ["Content-Range": "\(offset)-\(max(offset, end - 1))/\(total)"]
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: headers)!
        return (data, response)
    }
}

final class FetchAllPagesParallelTests: XCTestCase {
    private struct Row: Decodable { let n: Int }

    private func client(_ transport: PagingStubTransport) -> PostgrestClient {
        PostgrestClient(
            configuration: testConfiguration(),
            tokenProvider: testTokenProvider(),
            transport: transport
        )
    }

    private var query: PostgrestQuery {
        PostgrestQuery(
            table: "transactions", columns: "n",
            orders: [PostgrestOrder("created_at", ascending: true)]
        )
    }

    func testPagesFetchConcurrentlyAndOrderIsPreserved() async throws {
        let transport = PagingStubTransport(total: 4500)
        let rows: [Row] = try await client(transport).fetchAllPages(query)
        XCTAssertEqual(rows.map(\.n), Array(0..<4500), "exactly the sequential walk's rows, in its order")
        XCTAssertEqual(Set(transport.offsets), [0, 1000, 2000, 3000, 4000])
        XCTAssertEqual(transport.offsets.count, 5, "count-first: no probe page past the known total")
        XCTAssertEqual(transport.countRequests, 1, "only the first page asks for the exact count")
        XCTAssertGreaterThanOrEqual(transport.peakActive, 2, "pages must overlap, not walk one round trip at a time")
    }

    func testSinglePageHistoryCostsOneRequest() async throws {
        let transport = PagingStubTransport(total: 214)
        let rows: [Row] = try await client(transport).fetchAllPages(query)
        XCTAssertEqual(rows.count, 214)
        XCTAssertEqual(transport.offsets, [0])
    }

    func testExactPageMultipleStillProbesForMidWalkInserts() async throws {
        // Total is an exact multiple: the last page is full, so
        // one probe page confirms nothing landed mid-walk — the
        // same request the old sequential walk made here.
        let transport = PagingStubTransport(total: 2000)
        let rows: [Row] = try await client(transport).fetchAllPages(query)
        XCTAssertEqual(rows.map(\.n), Array(0..<2000))
        XCTAssertEqual(Set(transport.offsets), [0, 1000, 2000])
    }

    func testMissingCountHeaderFallsBackToSequentialWalk() async throws {
        let transport = PagingStubTransport(total: 2500, includeCount: false)
        let rows: [Row] = try await client(transport).fetchAllPages(query)
        XCTAssertEqual(rows.map(\.n), Array(0..<2500))
        XCTAssertEqual(transport.offsets, [0, 1000, 2000], "no count header: the old offset walk, in order")
    }

    func testFailedPageThrowsNeverPartial() async throws {
        let transport = PagingStubTransport(total: 3500, failOffset: 2000)
        do {
            let _: [Row] = try await client(transport).fetchAllPages(query)
            XCTFail("expected throw")
        } catch {
            // Any page failure fails the whole history.
        }
    }
}

// MARK: - Narrow selects

final class NarrowSelectTests: XCTestCase {

    /// Capture the select list a read sends, answering `[]`.
    private func selectSent(by read: (PostgrestClient) async throws -> Void) async throws -> String {
        let transport = StubTransport(handler: { _ in StubTransport.json([Any]()) })
        let client = PostgrestClient(
            configuration: testConfiguration(),
            tokenProvider: testTokenProvider(),
            transport: transport
        )
        try await read(client)
        let items = URLComponents(url: transport.requests[0].url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        return items.first(where: { $0.name == "select" })?.value ?? ""
    }

    func testTransactionReadsSelectModelColumnsNotStar() async throws {
        let household = UUID()
        let selects = try await [
            selectSent { _ = try await $0.transactionsPage(householdId: household) },
            selectSent { _ = try await $0.allTransactions(householdId: household) },
            selectSent { _ = try await $0.trashedTransactions(householdId: household) },
            selectSent { _ = try await $0.refundRows(householdId: household) },
            selectSent { _ = try await $0.purchaseRowsForRefundReview(householdId: household) },
            selectSent { _ = try await $0.eventFundTransactions(fundId: UUID()) },
            selectSent { _ = try await $0.transactionsInDateRange(householdId: household, fromDate: "2026-12-01", toDate: "2026-12-07") },
            selectSent { _ = try await $0.refundsFromDate(householdId: household, fromDate: "2026-12-01") },
        ]
        for select in selects {
            XCTAssertEqual(select, Transaction.selectColumns)
            XCTAssertFalse(select.contains("client_key"), "unread columns must not ship on every row")
        }
    }

    func testOtherStarReadsSelectModelColumns() async throws {
        let household = UUID()
        let fundSelect = try await selectSent { _ = try await $0.fundRequests(householdId: household) }
        XCTAssertEqual(fundSelect, FundRequest.selectColumns)
        let savingsSelect = try await selectSent { _ = try await $0.savingsLedger(householdId: household) }
        XCTAssertEqual(savingsSelect, SavingsLedgerEntry.selectColumns)
        let auditSelect = try await selectSent { _ = try await $0.auditLogPage(householdId: household, limit: 50) }
        XCTAssertEqual(auditSelect, AuditLogEntry.selectColumns)
    }

    /// The select list must carry every field the app reads —
    /// dropping an optional decodes as nil and silently changes
    /// behaviour (refund links, fund tags, restore, dedupe
    /// identity, P2P/logo icons).
    func testTransactionSelectColumnsCoverEveryModelField() {
        let columns = Set(Transaction.selectColumns.split(separator: ",").map(String.init))
        let expected: Set<String> = [
            "id", "household_id", "date", "merchant", "amount_cents", "card_suffix",
            "source", "state", "kind", "fund_allocation_cents", "excluded",
            "exclude_reason", "late", "external_id", "dedupe_hash",
            "original_purchase_id", "event_fund_id", "pre_exclusion_state",
            "plaid_pending_transaction_id", "plaid_transaction_id",
            "p2p_method", "logo_url", "created_at",
        ]
        XCTAssertEqual(columns, expected)
    }

    /// A row carrying exactly the selected columns decodes with
    /// every optional intact.
    func testTransactionDecodesFromExactlySelectedColumns() throws {
        let purchaseId = UUID()
        let fundId = UUID()
        let json = """
        {"id":"\(UUID().uuidString)","household_id":"\(UUID().uuidString)",
         "date":"2026-12-01","merchant":"AMAZON","amount_cents":-500,
         "card_suffix":"1636","source":"plaid","state":"verified","kind":"refund",
         "fund_allocation_cents":0,"excluded":false,"exclude_reason":"","late":false,
         "external_id":"ext-1","dedupe_hash":"h",
         "original_purchase_id":"\(purchaseId.uuidString)",
         "event_fund_id":"\(fundId.uuidString)",
         "pre_exclusion_state":null,"plaid_pending_transaction_id":"pend-1",
         "plaid_transaction_id":"plaid-1","p2p_method":"zelle",
         "logo_url":"https://example.com/logo.png","created_at":"2026-12-01T00:00:00Z"}
        """
        let row = try JSONDecoder().decode(Transaction.self, from: Data(json.utf8))
        XCTAssertEqual(row.originalPurchaseId, purchaseId)
        XCTAssertEqual(row.eventFundId, fundId)
        XCTAssertEqual(row.plaidTransactionId, "plaid-1")
        XCTAssertEqual(row.p2pMethod, "zelle")
        XCTAssertEqual(row.logoUrl, "https://example.com/logo.png")
    }
}
