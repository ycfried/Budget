// OnBudgetKit — PostgrestClient.swift
//
// Typed reads (and the two member writes) over PostgREST
// (`<base>/rest/v1/<table>`), the same calls the web app makes with
// `supabase.from(…)` (live.js). Headers on every request:
//   apikey: <anon key>
//   Authorization: Bearer <user JWT>
//   Content-Type / Accept: application/json
//
// Paging (live.js:304-317, 413-426):
//   * Lists fetch `limit + 1` rows and render `limit` — the probe row
//     proves whether older rows exist ("Load More" shows only when
//     the probe row came back). `fetchPage` returns `(rows, hasMore)`.
//   * Whole-history reads (CSV dedupe, charity/savings aggregates)
//     page through in 1000-row pages (`fetchAllPages`) — a bare
//     `.limit(1000)` silently truncates any sum past 1000 rows
//     (live.js:413-426). The first page asks for the exact count,
//     so the remaining pages fetch concurrently instead of one
//     round trip at a time (speed, Dec 15, 2026).
//
// A failed page is an error, never a partial result presented as real
// numbers. An empty result is valid data, not an error.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Query model

/// A PostgREST filter. Values are rendered exactly as PostgREST
/// expects: `eq.2026-11-01`, `in.(charge,fund_charge)`,
/// `ilike.%stem%`, `is.null`.
public enum PostgrestFilter: Equatable, Sendable {
    case equal(String, String)
    case notEqual(String, String)
    case greaterThan(String, String)
    case greaterThanOrEqual(String, String)
    case lessThan(String, String)
    case lessThanOrEqual(String, String)
    case `in`(String, [String])
    case like(String, String)
    case ilike(String, String)
    case isNull(String, Bool)
    /// Disjunction: `or=(a,b,...)` — the members are ANDed with
    /// the rest of the query. Used for the P2P list filter, whose
    /// server-side form must be a SUPERSET of the client predicate
    /// (marker set OR name keyword match): the client re-filters
    /// afterwards, so over-matching is safe and under-matching
    /// would silently drop rows.
    case or([PostgrestFilter])

    var queryItem: URLQueryItem {
        switch self {
        case .equal(let column, let value):
            return URLQueryItem(name: column, value: "eq.\(value)")
        case .notEqual(let column, let value):
            return URLQueryItem(name: column, value: "neq.\(value)")
        case .greaterThan(let column, let value):
            return URLQueryItem(name: column, value: "gt.\(value)")
        case .greaterThanOrEqual(let column, let value):
            return URLQueryItem(name: column, value: "gte.\(value)")
        case .lessThan(let column, let value):
            return URLQueryItem(name: column, value: "lt.\(value)")
        case .lessThanOrEqual(let column, let value):
            return URLQueryItem(name: column, value: "lte.\(value)")
        case .in(let column, let values):
            return URLQueryItem(name: column, value: "in.(\(values.joined(separator: ",")))")
        case .like(let column, let value):
            return URLQueryItem(name: column, value: "like.\(value)")
        case .ilike(let column, let value):
            return URLQueryItem(name: column, value: "ilike.\(value)")
        case .isNull(let column, let isNull):
            // PostgREST negation is a prefix: `not.is.null`.
            // `is.not.null` is a 400 parse error (verified live
            // Dec 16, 2026 — it silently zeroed Home's linked
            // charity-refund reductions in build 170).
            return URLQueryItem(name: column, value: isNull ? "is.null" : "not.is.null")
        case .or(let filters):
            return URLQueryItem(name: "or", value: "(\(filters.compactMap(\.orOperand).joined(separator: ",")))")
        }
    }

    /// The `column.op.value` rendering of a leaf filter, for use
    /// inside an `or=(...)` group. Nested `or` is not supported.
    var orOperand: String? {
        if case .or = self { return nil }
        let item = queryItem
        guard let value = item.value else { return nil }
        return "\(item.name).\(value)"
    }

    // Convenience constructors for the household-scoped reads.
    public static func householdId(_ id: UUID) -> PostgrestFilter {
        .equal("household_id", id.uuidString)
    }

    /// Filter for a row of the `households` table itself. Its primary
    /// key is `id` — there is NO `household_id` column on that table,
    /// so `.householdId` against `households` fails with "column
    /// households.household_id does not exist" (phone feedback, Nov
    /// 11, 2026: Budget card, invite code, auto-sync toggle, Extra
    /// Fund, and the Home allowance flag all broke on this one
    /// filter). Use `.householdId` only for tables that HAVE a
    /// `household_id` column (transactions, household_members, …).
    public static func householdRow(_ id: UUID) -> PostgrestFilter {
        .equal("id", id.uuidString)
    }

    public static func onOrAfterNov1() -> PostgrestFilter {
        // The app starts Nov 1, 2026 — the list never shows pre-Nov
        // rows (live.js:747-750).
        .greaterThanOrEqual("date", "2026-11-01")
    }
}

/// A PostgREST ordering term: `order=date.desc` / `order=created_at.asc`.
public struct PostgrestOrder: Equatable, Sendable {
    public let column: String
    public let ascending: Bool

    public init(_ column: String, ascending: Bool) {
        self.column = column
        self.ascending = ascending
    }

    var value: String { "\(column).\(ascending ? "asc" : "desc")" }
}

/// A complete read query. `buildRequest` is pure so tests can assert
/// on the URL it produces without touching the network.
public struct PostgrestQuery: Equatable, Sendable {
    public let table: String
    public let columns: String
    public let filters: [PostgrestFilter]
    public let orders: [PostgrestOrder]
    /// Max rows to return (nil = server default).
    public let limit: Int?
    /// Rows to skip (used by `fetchAllPages`).
    public let offset: Int?
    /// When true, asks for an exact count (`Prefer: count=exact`) and
    /// the response's `Content-Range` header is parsed for the total.
    public let countExact: Bool

    public init(
        table: String,
        columns: String = "*",
        filters: [PostgrestFilter] = [],
        orders: [PostgrestOrder] = [],
        limit: Int? = nil,
        offset: Int? = nil,
        countExact: Bool = false
    ) {
        self.table = table
        self.columns = columns
        self.filters = filters
        self.orders = orders
        self.limit = limit
        self.offset = offset
        self.countExact = countExact
    }

    /// The `limit + 1` probe query for a list page (live.js:751-756).
    public static func page(
        table: String,
        columns: String = "*",
        filters: [PostgrestFilter] = [],
        orders: [PostgrestOrder] = [],
        limit: Int,
        offset: Int = 0
    ) -> PostgrestQuery {
        PostgrestQuery(
            table: table, columns: columns, filters: filters, orders: orders,
            limit: limit + 1, offset: offset
        )
    }

    func buildRequest(configuration: SupabaseConfiguration, accessToken: String) -> URLRequest {
        var components = URLComponents(
            url: configuration.restBaseURL.appendingPathComponent(table),
            resolvingAgainstBaseURL: false
        )!
        var items: [URLQueryItem] = [URLQueryItem(name: "select", value: columns)]
        items += filters.map(\.queryItem)
        if !orders.isEmpty {
            items.append(URLQueryItem(name: "order", value: orders.map(\.value).joined(separator: ",")))
        }
        if let limit { items.append(URLQueryItem(name: "limit", value: String(limit))) }
        if let offset { items.append(URLQueryItem(name: "offset", value: String(offset))) }
        components.queryItems = items
        var request = URLRequest(url: components.url!)
        request.httpMethod = "GET"
        request.timeoutInterval = configuration.requestTimeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(configuration.anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        if countExact {
            request.setValue("count=exact", forHTTPHeaderField: "Prefer")
        }
        return request
    }
}

// MARK: - Client

/// Typed PostgREST access. Constructed by `SupabaseClient` (which
/// supplies the token provider); screens never build one directly.
/// `Sendable` (speed, Dec 15, 2026): `fetchAllPages` fetches its
/// pages concurrently, so the client crosses task boundaries.
/// The configuration is a value type, the token provider is
/// `@Sendable` (the real one reads the session through
/// `SupabaseClient`'s lock), and the transport is thread-safe
/// (`URLSession` in production).
public struct PostgrestClient: Sendable {
    public let configuration: SupabaseConfiguration
    public let tokenProvider: @Sendable () async throws -> String
    private let transport: HTTPTransport

    public init(
        configuration: SupabaseConfiguration,
        tokenProvider: @escaping @Sendable () async throws -> String,
        transport: HTTPTransport
    ) {
        self.configuration = configuration
        self.tokenProvider = tokenProvider
        self.transport = transport
    }

    // MARK: Generic operations

    /// Run a read query and return the raw body + response. A
    /// non-2xx status throws `OnBudgetError` (a 401 becomes
    /// `.sessionExpired`). Split from decoding so
    /// `fetchAllPages` can fetch page bodies concurrently and
    /// decode them in offset order afterwards — the row type
    /// itself never has to cross a task boundary.
    private func fetchData(_ query: PostgrestQuery) async throws -> (Data, HTTPURLResponse) {
        let token = try await tokenProvider()
        let request = query.buildRequest(configuration: configuration, accessToken: token)
        let (data, response) = try await transport.send(request)
        guard (200...299).contains(response.statusCode) else {
            throw OnBudgetError.fromHTTPResponse(status: response.statusCode, data: data)
        }
        return (data, response)
    }

    private func decodeRows<T: Decodable>(_ data: Data, table: String) throws -> [T] {
        do {
            return try JSONDecoder().decode([T].self, from: data)
        } catch {
            throw OnBudgetError.decodingError("Could not read \(table).")
        }
    }

    /// Run a read query and decode the rows. A non-2xx status throws
    /// `OnBudgetError` (a 401 becomes `.sessionExpired`).
    public func fetch<T: Decodable>(_ query: PostgrestQuery) async throws -> [T] {
        let (data, _) = try await fetchData(query)
        return try decodeRows(data, table: query.table)
    }

    /// Run a read query and also return the exact total when the
    /// query asked for `countExact` (parsed from `Content-Range`:
    /// `0-49/123`). Used for the Activity count line (live.js:2247)
    /// and by `fetchAllPages` to size its concurrent page walk.
    public func fetchWithCount<T: Decodable>(_ query: PostgrestQuery) async throws -> ([T], Int?) {
        let (data, response) = try await fetchData(query)
        let rows: [T] = try decodeRows(data, table: query.table)
        var total: Int?
        if let contentRange = response.value(forHTTPHeaderField: "Content-Range"),
           let slash = contentRange.lastIndex(of: "/") {
            total = Int(contentRange[contentRange.index(after: slash)...])
        }
        return (rows, total)
    }

    /// Fetch one row (`maybeSingle` semantics, live.js:375): limit 1
    /// and take the first row, or nil when there is none. Implemented
    /// as limit-1 rather than the `Accept: object+json` form so a
    /// missing row is nil instead of a 406.
    public func fetchOne<T: Decodable>(_ query: PostgrestQuery) async throws -> T? {
        let single = PostgrestQuery(
            table: query.table, columns: query.columns, filters: query.filters,
            orders: query.orders, limit: 1, offset: query.offset, countExact: false
        )
        let rows: [T] = try await fetch(single)
        return rows.first
    }

    /// One list page with the `limit + 1` probe (live.js:751-756,
    /// 888-900). Returns the page rows plus whether an older row
    /// exists (`hasMore` is true exactly when the probe row came back).
    public func fetchPage<T: Decodable>(_ query: PostgrestQuery, pageSize: Int) async throws -> (rows: [T], hasMore: Bool) {
        let probe = PostgrestQuery(
            table: query.table, columns: query.columns, filters: query.filters,
            orders: query.orders, limit: pageSize + 1, offset: query.offset, countExact: false
        )
        let rows: [T] = try await fetch(probe)
        if rows.count > pageSize {
            return (Array(rows.prefix(pageSize)), true)
        }
        return (rows, false)
    }

    /// Whole-history read in 1000-row pages, ordered so pages are
    /// stable (live.js:413-426 `fetchAllPages`). Used for CSV dedupe
    /// and for the charity/savings sums. A failed page throws — the
    /// caller must never present a partial sum as real numbers.
    ///
    /// Speed (Dec 15, 2026): the pages used to walk one round trip
    /// at a time, so a 3-page history cost 3 sequential waits on
    /// every screen that read it. The first page now asks for the
    /// exact count (`Prefer: count=exact`, parsed from
    /// `Content-Range`); with the total known, the remaining page
    /// offsets are independent, so their bodies fetch concurrently
    /// (at most `maxConcurrentPages` at once) and decode in offset
    /// order — exactly the rows the sequential walk returned, in
    /// exactly its order. Without a count header the walk falls
    /// back to the old sequential shape. Two accuracy guards keep
    /// the concurrent walk at least as complete as the sequential
    /// one: when the last fetched page is full (rows landed while
    /// the walk ran, or the total was an exact page multiple), the
    /// walk continues sequentially until a short page, so a row
    /// inserted mid-walk is never silently dropped; and any page
    /// failure throws, never a partial history.
    public func fetchAllPages<T: Decodable>(_ query: PostgrestQuery) async throws -> [T] {
        let pageSize = 1000
        func pageQuery(offset: Int, countExact: Bool) -> PostgrestQuery {
            PostgrestQuery(
                table: query.table, columns: query.columns, filters: query.filters,
                orders: query.orders, limit: pageSize, offset: offset, countExact: countExact
            )
        }
        // First page + exact total, one request.
        let (firstPage, total): ([T], Int?) = try await fetchWithCount(pageQuery(offset: 0, countExact: true))
        var all = firstPage
        if firstPage.count < pageSize { return all }

        var lastPageCount = firstPage.count
        var nextOffset = pageSize
        if let total, total > pageSize {
            // Remaining offsets, fetched concurrently in a
            // sliding window; bodies land in offset order.
            let offsets = Array(stride(from: pageSize, to: total, by: pageSize))
            let baseQuery = query
            let bodies = try await fetchPageBodiesConcurrently(offsets: offsets, pageQuery: { offset in
                PostgrestQuery(
                    table: baseQuery.table, columns: baseQuery.columns, filters: baseQuery.filters,
                    orders: baseQuery.orders, limit: pageSize, offset: offset, countExact: false
                )
            })
            for body in bodies {
                let rows: [T] = try decodeRows(body, table: query.table)
                all += rows
                lastPageCount = rows.count
            }
            nextOffset = (offsets.last ?? 0) + pageSize
        }
        // Sequential tail: no count header (the old walk, from
        // page two), or a full last page (mid-walk inserts / an
        // exact page multiple — one probe page, exactly what the
        // old walk fetched in that case too). Offsets stay
        // page-aligned, never derived from the row count, so a
        // mid-walk deletion cannot shift the tail into rows
        // already returned.
        while lastPageCount == pageSize {
            let rows: [T] = try await fetch(pageQuery(offset: nextOffset, countExact: false))
            all += rows
            lastPageCount = rows.count
            nextOffset += pageSize
        }
        return all
    }

    /// Fetch page bodies for `offsets` concurrently (at most 4 in
    /// flight — enough to hide round-trip latency without turning
    /// one screen load into a request burst), returned in the
    /// offsets' order regardless of completion order. A failed
    /// page cancels the rest and throws.
    private func fetchPageBodiesConcurrently(
        offsets: [Int],
        pageQuery: @escaping @Sendable (Int) -> PostgrestQuery
    ) async throws -> [Data] {
        let maxConcurrentPages = 4
        var bodies: [Int: Data] = [:]
        var nextIndex = 0
        try await withThrowingTaskGroup(of: (Int, Data).self) { group in
            func addNext() {
                guard nextIndex < offsets.count else { return }
                let offset = offsets[nextIndex]
                nextIndex += 1
                group.addTask {
                    let (data, _) = try await self.fetchData(pageQuery(offset))
                    return (offset, data)
                }
            }
            for _ in 0..<min(maxConcurrentPages, offsets.count) { addNext() }
            while let (offset, data) = try await group.next() {
                bodies[offset] = data
                addNext()
            }
        }
        return offsets.map { bodies[$0]! }
    }

    /// Insert rows and return the inserted rows (`Prefer:
    /// return=representation`). The member insert policy allows only
    /// `source` manual/csv with `state` provisional for transactions
    /// (`02-rls-hardening.sql`) — anything else fails server-side.
    public func insert<T: Encodable, R: Decodable>(
        table: String,
        rows: [T],
        returningColumns: String = "id"
    ) async throws -> [R] {
        let token = try await tokenProvider()
        var components = URLComponents(
            url: configuration.restBaseURL.appendingPathComponent(table),
            resolvingAgainstBaseURL: false
        )!
        components.queryItems = [URLQueryItem(name: "select", value: returningColumns)]
        var request = URLRequest(url: components.url!)
        request.httpMethod = "POST"
        request.timeoutInterval = configuration.requestTimeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(configuration.anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("return=representation", forHTTPHeaderField: "Prefer")
        do {
            request.httpBody = try JSONEncoder().encode(rows)
        } catch {
            throw OnBudgetError.unknown("Could not encode the rows to save.")
        }
        let (data, response) = try await transport.send(request)
        guard (200...299).contains(response.statusCode) else {
            throw OnBudgetError.fromHTTPResponse(status: response.statusCode, data: data)
        }
        do {
            return try JSONDecoder().decode([R].self, from: data)
        } catch {
            throw OnBudgetError.decodingError("Could not read the saved rows.")
        }
    }

    /// Delete rows matching the filters (`Prefer: return=minimal`,
    /// no body back). The RLS policy on the table decides who may
    /// delete what — the caller never checks roles itself. Build 69
    /// (owner, Nov 24, 2026): the Calculator income store deletes
    /// rows directly (a calculator income row has no side effects,
    /// unlike a transaction reclassification, so no RPC is needed).
    public func delete(table: String, filters: [PostgrestFilter]) async throws {
        let token = try await tokenProvider()
        var components = URLComponents(
            url: configuration.restBaseURL.appendingPathComponent(table),
            resolvingAgainstBaseURL: false
        )!
        components.queryItems = filters.map(\.queryItem)
        var request = URLRequest(url: components.url!)
        request.httpMethod = "DELETE"
        request.timeoutInterval = configuration.requestTimeoutSeconds
        request.setValue(configuration.anonKey, forHTTPHeaderField: "apikey")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("return=minimal", forHTTPHeaderField: "Prefer")
        let (_, response) = try await transport.send(request)
        guard (200...299).contains(response.statusCode) else {
            throw OnBudgetError.fromHTTPResponse(status: response.statusCode, data: Data())
        }
    }

    // MARK: - Typed reads (columns match live.js exactly)

    /// The signed-in user's own membership row (live.js:374-376).
    /// A read failure here is surfaced, never silently treated as
    /// "no household" (the Nov 1 stuck-screen bug).
    public func loadMembership(userId: UUID) async throws -> HouseholdMembership? {
        try await fetchOne(PostgrestQuery(
            table: "household_members",
            columns: "household_id,role",
            filters: [.equal("user_id", userId.uuidString)],
            limit: 1
        ))
    }

    /// The household row's name (live.js:458).
    public func householdName(householdId: UUID) async throws -> String? {
        // All non-optional Household fields: decoding a full
        // Household from a "name"-only select fails (missing keys
        // are decoding errors, not nils) — fixed Nov 9, 2026.
        let row: Household? = try await fetchOne(PostgrestQuery(
            table: "households",
            columns: "id,name,base_allowance_cents,fund_shortfall_cents,auto_sync_enabled,created_at",
            filters: [.householdRow(householdId)]
        ))
        return row?.name
    }

    /// The household's custom fund names (build 37 — fund rename,
    /// owner Nov 16, 2026): `households.fund_names`, a map from fund
    /// key (spending / fund / charity / debt) to the custom name as
    /// typed. Only keys that differ from the default are stored; a
    /// missing key means the default name. Returns [:] when the
    /// column is absent (migration not applied yet) or the row
    /// cannot be read — the caller falls back to the defaults, so
    /// the app never breaks on an unapplied migration.
    public func householdFundNames(householdId: UUID) async throws -> [String: String] {
        struct Row: Decodable { let fundNames: [String: String]?; enum CodingKeys: String, CodingKey { case fundNames = "fund_names" } }
        let row: Row? = try await fetchOne(PostgrestQuery(
            table: "households",
            columns: "fund_names",
            filters: [.householdRow(householdId)]
        ))
        return row?.fundNames ?? [:]
    }

    /// Custom fund icons (build 41 — mirrors householdFundNames):
    /// the household's `fund_icons` map (fund key → SF Symbol
    /// name). Missing/empty means the default icon. Degrades to
    /// [:] when the column/RPC is not applied yet.
    public func householdFundIcons(householdId: UUID) async throws -> [String: String] {
        struct Row: Decodable { let fundIcons: [String: String]?; enum CodingKeys: String, CodingKey { case fundIcons = "fund_icons" } }
        let row: Row? = try await fetchOne(PostgrestQuery(
            table: "households",
            columns: "fund_icons",
            filters: [.householdRow(householdId)]
        ))
        return row?.fundIcons ?? [:]
    }

    /// Home prominences (build 46 — mirrors householdFundIcons):
    /// the household's `fund_prominence` map (fund key → "hero" /
    /// "card" / "quiet"). Missing/empty means the default
    /// prominence for that fund (the simpler-Home mockup layout).
    /// Degrades to [:] when the column is not applied yet.
    public func householdFundProminence(householdId: UUID) async throws -> [String: String] {
        struct Row: Decodable { let fundProminence: [String: String]?; enum CodingKeys: String, CodingKey { case fundProminence = "fund_prominence" } }
        let row: Row? = try await fetchOne(PostgrestQuery(
            table: "households",
            columns: "fund_prominence",
            filters: [.householdRow(householdId)]
        ))
        return row?.fundProminence ?? [:]
    }

    /// Which funds are hidden from Home (build 47 — owner, Nov
    /// 19, 2026): `households.fund_hidden`, a map from fund key
    /// to true. Only Savings ("fund") and Overspent (Past)
    /// ("debt") can be hidden; Spending and Tzedaka are built in
    /// and always show. [:] when the migration is not applied
    /// yet (every fund shows).
    public func householdFundHidden(householdId: UUID) async throws -> [String: Bool] {
        struct Row: Decodable { let fundHidden: [String: Bool]?; enum CodingKeys: String, CodingKey { case fundHidden = "fund_hidden" } }
        let row: Row? = try await fetchOne(PostgrestQuery(
            table: "households",
            columns: "fund_hidden",
            filters: [.householdRow(householdId)]
        ))
        return row?.fundHidden ?? [:]
    }

    /// The household's weekly set-aside for the Extra Spending
    /// fund (owner, Dec 1, 2026 — §3.9): `households
    /// .weekly_set_aside_cents`, the amount week-close credits
    /// when the new week opens. 0 when the column is missing (the
    /// migration not applied yet) or unset — no set-aside.
    public func householdWeeklySetAsideCents(householdId: UUID) async throws -> Int {
        struct Row: Decodable { let weeklySetAsideCents: Int?; enum CodingKeys: String, CodingKey { case weeklySetAsideCents = "weekly_set_aside_cents" } }
        let row: Row? = try await fetchOne(PostgrestQuery(
            table: "households",
            columns: "weekly_set_aside_cents",
            filters: [.householdRow(householdId)]
        ))
        return row?.weeklySetAsideCents ?? 0
    }

    /// The set-aside on/off mode (`households.weekly_set_aside_mode`,
    /// owner, Dec 3, 2026 — set-aside redesign, Model B): 'on' | 'off',
    /// DEFAULT 'on' server-side. Nil when the row has no value yet —
    /// the caller reads nil as 'on' (the live $75 stays active). A
    /// missing column (migration not yet applied) THROWS, like the
    /// cents read above — the caller wraps in try? and reads 'on'.
    public func householdWeeklySetAsideMode(householdId: UUID) async throws -> String? {
        struct Row: Decodable { let weeklySetAsideMode: String?; enum CodingKeys: String, CodingKey { case weeklySetAsideMode = "weekly_set_aside_mode" } }
        let row: Row? = try await fetchOne(PostgrestQuery(
            table: "households",
            columns: "weekly_set_aside_mode",
            filters: [.householdRow(householdId)]
        ))
        return row?.weeklySetAsideMode
    }

    /// Where the remainder of a week-close surplus goes when it
    /// releases (owner, Dec 9, 2026 — surplus destination):
    /// `households.surplus_destination` ('debt' |
    /// 'extra_spending' | 'tzedaka' | 'event_fund', DEFAULT
    /// 'debt') and `households.surplus_destination_fund_id`
    /// (set iff destination is 'event_fund'). A missing column
    /// (migration not yet applied) THROWS, like the set-aside
    /// mode read above — the caller wraps in try? and reads debt.
    public func householdSurplusDestination(householdId: UUID) async throws -> (destination: String?, fundId: UUID?) {
        struct Row: Decodable {
            let surplusDestination: String?
            let surplusDestinationFundId: UUID?
            enum CodingKeys: String, CodingKey {
                case surplusDestination = "surplus_destination"
                case surplusDestinationFundId = "surplus_destination_fund_id"
            }
        }
        let row: Row? = try await fetchOne(PostgrestQuery(
            table: "households",
            columns: "surplus_destination,surplus_destination_fund_id",
            filters: [.householdRow(householdId)]
        ))
        return (row?.surplusDestination, row?.surplusDestinationFundId)
    }

    /// Whether a `week_closes` row exists for (household, week_start)
    /// (owner, Dec 3, 2026 — closed-week guard, v1): the pre-check
    /// half of "closed". Fault-tolerant — a failed read (no row, no
    /// table) is false, never an error: the guard simply does not
    /// fire, and the server's `closed_week` reply is the backstop.
    public func weekCloseExists(householdId: UUID, weekStart: String) async -> Bool {
        struct Row: Decodable { let weekStart: String; enum CodingKeys: String, CodingKey { case weekStart = "week_start" } }
        let row: Row? = try? await fetchOne(PostgrestQuery(
            table: "week_closes",
            columns: "week_start",
            filters: [.householdId(householdId), .equal("week_start", weekStart)]
        ))
        return row != nil
    }

    /// Base allowance + whether it was ever explicitly set
    /// (live.js:566-583). `allowanceSetAt == nil` means the $375 is
    /// the schema default, not a choice.
    public func householdAllowance(householdId: UUID) async throws -> (baseAllowanceCents: Int?, allowanceExplicitlySet: Bool) {
        struct AllowanceRow: Decodable {
            let baseAllowanceCents: Int?
            let allowanceSetAt: String?
            enum CodingKeys: String, CodingKey {
                case baseAllowanceCents = "base_allowance_cents"
                case allowanceSetAt = "allowance_set_at"
            }
        }
        let row: AllowanceRow? = try await fetchOne(PostgrestQuery(
            table: "households",
            columns: "base_allowance_cents,allowance_set_at",
            filters: [.householdRow(householdId)]
        ))
        return (row?.baseAllowanceCents, row?.allowanceSetAt != nil)
    }

    /// The household's large-purchase threshold, in cents (Nov 16,
    /// 2026 — the Spending fund setting). A separate read from the
    /// allowance, so a missing column (migration not yet applied)
    /// fails only this read: the caller treats nil as the $100
    /// default and the Funds page keeps working.
    public func householdLargePurchaseThreshold(householdId: UUID) async throws -> Int? {
        struct ThresholdRow: Decodable {
            let largePurchaseThresholdCents: Int?
            enum CodingKeys: String, CodingKey {
                case largePurchaseThresholdCents = "large_purchase_threshold_cents"
            }
        }
        let row: ThresholdRow? = try await fetchOne(PostgrestQuery(
            table: "households",
            columns: "large_purchase_threshold_cents",
            filters: [.householdRow(householdId)]
        ))
        return row?.largePurchaseThresholdCents
    }

    /// The signed-in user's notification preferences for a household
    /// (Nov 16, 2026). Nil when the user has never saved a row — the
    /// caller treats that as all on.
    public func notificationPreferences(householdId: UUID, userId: UUID) async throws -> NotificationPreferences? {
        try await fetchOne(PostgrestQuery(
            table: "notification_preferences",
            columns: "notifications_enabled,week_closed,new_week,over_budget,new_purchase,new_income,new_charity,monthly_statement,member_joined,member_left,gmail_expiring,fund_request,needs_review,large_purchase,bank_broken,budget_increased",
            filters: [.equal("household_id", householdId.uuidString), .equal("user_id", userId.uuidString)],
            limit: 1
        ))
    }

    /// Whether automatic sync is on, the server truth
    /// (`households.auto_sync_enabled`, live.js:1354).
    public func autoSyncEnabled(householdId: UUID) async throws -> Bool {
        struct Row: Decodable {
            let autoSyncEnabled: Bool?
            enum CodingKeys: String, CodingKey { case autoSyncEnabled = "auto_sync_enabled" }
        }
        let row: Row? = try await fetchOne(PostgrestQuery(
            table: "households",
            columns: "auto_sync_enabled",
            filters: [.householdRow(householdId)]
        ))
        return row?.autoSyncEnabled == true
    }

    /// The household's invite code (admin only in the UI; live.js:3261).
    public func inviteCode(householdId: UUID) async throws -> String? {
        struct Row: Decodable { let inviteCode: String?; enum CodingKeys: String, CodingKey { case inviteCode = "invite_code" } }
        let row: Row? = try await fetchOne(PostgrestQuery(
            table: "households",
            columns: "invite_code",
            filters: [.householdRow(householdId)]
        ))
        return row?.inviteCode
    }

    /// The household's owner id (`households.owner_id`, the creator —
    /// owner decision, Nov 11, 2026). Nil when the household has no
    /// owner recorded (backfill gap) or the row cannot be read.
    public func householdOwnerId(householdId: UUID) async throws -> UUID? {
        struct Row: Decodable { let ownerId: UUID?; enum CodingKeys: String, CodingKey { case ownerId = "owner_id" } }
        let row: Row? = try await fetchOne(PostgrestQuery(
            table: "households",
            columns: "owner_id",
            filters: [.householdRow(householdId)]
        ))
        return row?.ownerId
    }

    /// The household's fund shortfall (live.js:1611).
    public func fundShortfallCents(householdId: UUID) async throws -> Int {
        struct Row: Decodable { let fundShortfallCents: Int?; enum CodingKeys: String, CodingKey { case fundShortfallCents = "fund_shortfall_cents" } }
        let row: Row? = try await fetchOne(PostgrestQuery(
            table: "households",
            columns: "fund_shortfall_cents",
            filters: [.householdRow(householdId)]
        ))
        return row?.fundShortfallCents ?? 0
    }

    /// The household's names for a set of ids (admin-household picker,
    /// live.js:2948).
    public func householdNames(ids: [UUID]) async throws -> [Household] {
        guard !ids.isEmpty else { return [] }
        // All non-optional Household fields (same latent bug as
        // householdName: "id,name" cannot decode a full Household).
        return try await fetch(PostgrestQuery(
            table: "households",
            columns: "id,name,base_allowance_cents,fund_shortfall_cents,auto_sync_enabled,created_at",
            filters: [.in("id", ids.map(\.uuidString))]
        ))
    }

    /// The admin households the caller belongs to (Gmail picker,
    /// live.js:2940-2942).
    public func adminMemberships(userId: UUID) async throws -> [HouseholdMembership] {
        try await fetch(PostgrestQuery(
            table: "household_members",
            columns: "household_id,role",
            filters: [.equal("user_id", userId.uuidString), .equal("role", "admin")]
        ))
    }

    // MARK: Transactions

    /// One page of the Transactions list (live.js:751-756): the
    /// model's columns (`Transaction.selectColumns`, no `*`),
    /// household-scoped, `date >= 2026-11-01`, date desc, with the
    /// probe row. Callers filter client-side by state/kind/search —
    /// the server list is the whole household history page.
    /// The `id desc` tiebreaker (Nov 18, 2026 — second "Load More"
    /// failure): many rows share a `date`, so `date desc` alone is
    /// a nondeterministic order and offset pages shift rows between
    /// fetches. The unique tiebreaker makes every page stable.
    ///
    /// `serverFilters` (speed, Nov 30, 2026): the discrete part of
    /// the list's filters, pushed to the server so a filtered page
    /// comes back already full of matching rows — the old
    /// client-side-only filtering made the auto-fill loop fetch up
    /// to 9 sequential pages when a filter matched 1–2 rows per
    /// page. The server filter MUST be a superset of the client
    /// predicate (the caller re-filters with `filters.apply(to:)`,
    /// so over-matching is safe and under-matching would silently
    /// drop rows). Search is never pushed down — its matching
    /// (merchant/date/amount/digits) has no server equivalent.
    public func transactionsPage(householdId: UUID, pageSize: Int = 100, offset: Int = 0, serverFilters: [PostgrestFilter] = []) async throws -> (rows: [Transaction], hasMore: Bool) {
        try await fetchPage(
            PostgrestQuery(
                table: "transactions",
                columns: Transaction.selectColumns,
                filters: [.householdId(householdId), .onOrAfterNov1()] + serverFilters,
                // Build 48 (owner, Nov 19, 2026 — newest first):
                // the tie-break is created_at, not id. `id` is a
                // random UUID, so same-date rows arrived in random
                // order and a just-added row landed anywhere inside
                // its date group; created_at desc puts the newest
                // row first, matching the client sort — and it keeps
                // pagination honest (page 1 really is the newest
                // rows, so a just-added row is in it, at the top).
                orders: [PostgrestOrder("date", ascending: false), PostgrestOrder("created_at", ascending: false)],
                offset: offset
            ),
            pageSize: pageSize
        )
    }

    /// Trashed rows, whole history (Dec 3, 2026 — T-11): the
    /// Trash sheet used to read only the loaded pages, so a row
    /// trashed before the user ever tapped Load More never
    /// appeared. `fetchAllPages` with the same excluded OR the
    /// list filter uses (`excluded` OR `state` = excluded), date
    /// desc with the `created_at` desc tiebreaker, same as
    /// `transactionsPage`.
    public func trashedTransactions(householdId: UUID) async throws -> [Transaction] {
        try await fetchAllPages(PostgrestQuery(
            table: "transactions",
            columns: Transaction.selectColumns,
            filters: [.householdId(householdId), .onOrAfterNov1(), .or([
                .equal("excluded", "true"),
                .equal("state", "excluded"),
            ])],
            orders: [PostgrestOrder("date", ascending: false), PostgrestOrder("created_at", ascending: false)]
        ))
    }

    /// Whole-history transactions for export (build 45, Nov 18,
    /// 2026): every row for the household, date desc with the
    /// `created_at` desc tiebreaker (same Nov 19 ordering fix as
    /// `transactionsPage`), via `fetchAllPages` — the list page
    /// only ever holds the rows loaded so far (25 at a time), and
    /// an export of the loaded page alone would silently miss the
    /// rows the user never tapped Load More for. The caller filters
    /// client-side afterwards (filtered scope) or not at all
    /// (Export all). A failed page throws — a partial export must
    /// never present itself as the whole history.
    ///
    /// `kind` (speed, Nov 30, 2026): when set, only that kind is
    /// fetched — the Tzedaka list needs charity rows only, and
    /// pulling the whole history for them wastes most of the
    /// payload. The caller still re-filters client-side, so the
    /// server filter only ever narrows to a superset of what the
    /// caller keeps.
    public func allTransactions(householdId: UUID, kind: TransactionKind? = nil) async throws -> [Transaction] {
        var filters: [PostgrestFilter] = [.householdId(householdId), .onOrAfterNov1()]
        if let kind { filters.append(.equal("kind", kind.rawValue)) }
        return try await fetchAllPages(PostgrestQuery(
            table: "transactions",
            columns: Transaction.selectColumns,
            filters: filters,
            orders: [PostgrestOrder("date", ascending: false), PostgrestOrder("created_at", ascending: false)]
        ))
    }

    /// Distinct raw merchant names for the household (build 99 —
    /// Merchant Rules: the "Choose a Merchant" popup and the
    /// "Known Icons" section both need the merchant list without
    /// pulling whole transaction rows). Only the `merchant`
    /// column is fetched, in 1000-row pages; the names are
    /// deduped and sorted client-side (PostgREST has no DISTINCT
    /// in this client). Same Nov 1 floor as `allTransactions`.
    /// A failed page throws — a partial merchant list must never
    /// present itself as the whole set.
    public func distinctMerchants(householdId: UUID) async throws -> [String] {
        struct MerchantRow: Decodable { let merchant: String }
        let rows: [MerchantRow] = try await fetchAllPages(PostgrestQuery(
            table: "transactions",
            columns: "merchant",
            filters: [.householdId(householdId), .onOrAfterNov1()],
            orders: [PostgrestOrder("merchant", ascending: true)]
        ))
        let names = rows.map(\.merchant).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        return Array(Set(names)).sorted()
    }

    /// One week's transactions, server-side date-range filtered
    /// (build 53, audit C6): only the rows dated fromDate...toDate
    /// are pulled. The Spending-card week view used to fetch the
    /// WHOLE history (`allTransactions`) to show one week — the
    /// same whole-history principle as the Tzedaka $37 fix, but
    /// applied at the wrong layer: the server can filter by date,
    /// so it should. The export path keeps `allTransactions` —
    /// that one genuinely needs the whole history.
    public func transactionsInDateRange(householdId: UUID, fromDate: String, toDate: String) async throws -> [Transaction] {
        try await fetchAllPages(PostgrestQuery(
            table: "transactions",
            columns: Transaction.selectColumns,
            filters: [
                .householdId(householdId), .onOrAfterNov1(),
                .greaterThanOrEqual("date", fromDate), .lessThanOrEqual("date", toDate),
            ],
            orders: [PostgrestOrder("date", ascending: false), PostgrestOrder("created_at", ascending: false)]
        ))
    }

    /// Refunds dated on/after `fromDate` (build 53, audit C6): a
    /// refund posts in the week AFTER its purchase, so the week's
    /// rows alone would miss it — and the week's total would stop
    /// netting a charge its refund already covered. The week fetch
    /// pulls these in alongside the week's rows; the netting
    /// (WeekTransactionsNetting) only counts refunds linked to a
    /// shown charge, so the extras are harmless. Refunds are rare,
    /// so this is a small second read, not a second history.
    public func refundsFromDate(householdId: UUID, fromDate: String) async throws -> [Transaction] {
        try await fetchAllPages(PostgrestQuery(
            table: "transactions",
            columns: Transaction.selectColumns,
            filters: [
                .householdId(householdId), .equal("kind", "refund"),
                .greaterThanOrEqual("date", fromDate),
            ],
            orders: [PostgrestOrder("date", ascending: false), PostgrestOrder("created_at", ascending: false)]
        ))
    }

    /// Whole-history dedupe rows for CSV import (live.js:2468-2470):
    /// merchant, amount, date, suffix, ordered by created_at asc.
    /// `id asc` tiebreaker: `fetchAllPages` walks by offset, so the
    /// order must be total (same Nov 18, 2026 fix as transactionsPage).
    public func transactionsForCSVDedupe(householdId: UUID) async throws -> [TransactionDedupeRow] {
        try await fetchAllPages(PostgrestQuery(
            table: "transactions",
            columns: "merchant,amount_cents,date,card_suffix",
            filters: [.householdId(householdId)],
            orders: [PostgrestOrder("created_at", ascending: true), PostgrestOrder("id", ascending: true)]
        ))
    }

    /// The possible-duplicate check before a manual add (live.js:2744-2746):
    /// same merchant + amount + date, limit 1. Returns true when such
    /// a row exists — the caller asks the user before adding anyway.
    public func hasPossibleDuplicate(householdId: UUID, merchant: String, amountCents: Int, date: String) async throws -> Bool {
        struct Row: Decodable {
            let merchant: String
            let amountCents: Int
            let date: String
            enum CodingKeys: String, CodingKey {
                case merchant, date
                case amountCents = "amount_cents"
            }
        }
        let rows: [Row] = try await fetch(PostgrestQuery(
            table: "transactions",
            columns: "merchant,amount_cents,date",
            filters: [
                .householdId(householdId),
                .equal("merchant", merchant),
                .equal("amount_cents", String(amountCents)),
                .equal("date", date),
            ],
            limit: 1
        ))
        return !rows.isEmpty
    }

    /// The linked purchase's merchant / amount / date for the unlink
    /// sheet (live.js:3867).
    public func linkedPurchaseSummary(purchaseId: UUID) async throws -> (merchant: String, amountCents: Int, date: String)? {
        struct Row: Decodable {
            let merchant: String
            let amountCents: Int
            let date: String
            enum CodingKeys: String, CodingKey {
                case merchant, date
                case amountCents = "amount_cents"
            }
        }
        let row: Row? = try await fetchOne(PostgrestQuery(
            table: "transactions",
            columns: "merchant,amount_cents,date",
            filters: [.equal("id", purchaseId.uuidString)]
        ))
        guard let row else { return nil }
        return (row.merchant, row.amountCents, row.date)
    }

    /// Candidate purchases for linking a refund by hand. Owner,
    /// Dec 15, 2026: the picker is no longer a limited same-merchant
    /// list — it pages the WHOLE history (no 90-day window, no
    /// same-card restriction) with a Same merchant / All merchants
    /// toggle, search, and exact-amount candidates pinned first.
    /// Charges/fund_charges on or before the refund date, not
    /// excluded/reversed, newest first. `merchantStem` nil means
    /// all merchants; `amountCents` pins the exact-amount fetch;
    /// `limit`/`offset` page (the caller probes with limit + 1).
    public func refundLinkCandidates(
        householdId: UUID,
        refundDate: String,
        merchantStem: String?,
        amountCents: Int? = nil,
        limit: Int = 20,
        offset: Int = 0
    ) async throws -> [Transaction] {
        var filters: [PostgrestFilter] = [
            .householdId(householdId),
            .in("kind", ["charge", "fund_charge", "charity", "expense"]),
            .lessThanOrEqual("date", refundDate),
            .notEqual("excluded", "true"),
            .notEqual("state", "excluded"),
            .notEqual("state", "reversed"),
        ]
        if let stem = merchantStem, !stem.isEmpty {
            filters.append(.ilike("merchant", "%\(stem)%"))
        }
        if let amountCents {
            filters.append(.equal("amount_cents", String(amountCents)))
        }
        return try await fetch(PostgrestQuery(
            table: "transactions",
            // All non-optional Transaction fields: the previous
            // "id,merchant,amount_cents,date" select could not decode
            // full Transaction rows (fixed Nov 9, 2026; the
            // Transactions view model no longer works around it).
            columns: "id,household_id,date,merchant,amount_cents,card_suffix,source,state,kind,fund_allocation_cents,excluded,exclude_reason,late,dedupe_hash,created_at",
            filters: filters,
            orders: [PostgrestOrder("date", ascending: false), PostgrestOrder("id", ascending: false)],
            limit: limit,
            offset: offset
        ))
    }

    /// Refund rows for the Refund Links review (live.js:2053-2055):
    /// refunds on/after Nov 1. Selects `Transaction.selectColumns`
    /// — every field the model decodes (a list missing a
    /// non-optional field cannot decode at all, Nov 9, 2026), and
    /// nothing it does not read. The caller pairs them with
    /// purchases and filters client-side.
    public func refundRows(householdId: UUID) async throws -> [Transaction] {
        try await fetch(PostgrestQuery(
            table: "transactions",
            columns: Transaction.selectColumns,
            filters: [.householdId(householdId), .equal("kind", "refund"), .onOrAfterNov1()],
            orders: [PostgrestOrder("date", ascending: false), PostgrestOrder("id", ascending: false)]
        ))
    }

    /// Purchase rows for the Refund Links review (live.js:2077-2079).
    /// Same select list as `refundRows` above.
    public func purchaseRowsForRefundReview(householdId: UUID) async throws -> [Transaction] {
        try await fetch(PostgrestQuery(
            table: "transactions",
            columns: Transaction.selectColumns,
            filters: [.householdId(householdId), .in("kind", ["charge", "fund_charge", "charity", "expense"]), .onOrAfterNov1()],
            orders: [PostgrestOrder("date", ascending: false), PostgrestOrder("id", ascending: false)]
        ))
    }

    /// Linked-refund amounts for the review (live.js:2087-2088):
    /// original_purchase_id + amount for linked refunds.
    public func linkedRefundAmounts(householdId: UUID) async throws -> [(purchaseId: UUID, amountCents: Int)] {
        struct Row: Decodable {
            let originalPurchaseId: UUID?
            let amountCents: Int
            enum CodingKeys: String, CodingKey {
                case originalPurchaseId = "original_purchase_id"
                case amountCents = "amount_cents"
            }
        }
        let rows: [Row] = try await fetch(PostgrestQuery(
            table: "transactions",
            columns: "original_purchase_id,amount_cents",
            filters: [.householdId(householdId), .equal("kind", "refund")]
        ))
        return rows.compactMap { row in
            guard let purchaseId = row.originalPurchaseId else { return nil }
            return (purchaseId, row.amountCents)
        }
    }

    // MARK: Fund requests & ledger

    /// Fund requests, newest first, max 50 (live.js:1206-1208).
    public func fundRequests(householdId: UUID) async throws -> [FundRequest] {
        try await fetch(PostgrestQuery(
            table: "fund_requests",
            columns: FundRequest.selectColumns,
            filters: [.householdId(householdId)],
            orders: [PostgrestOrder("created_at", ascending: false)],
            limit: 50
        ))
    }

    /// Create a fund request (live.js:3845-3848, 4703-4706).
    /// Members may create them; `requested_by` must be the caller.
    public func createFundRequest(
        householdId: UUID,
        requestedBy: UUID,
        amountCents: Int,
        note: String,
        transactionId: UUID?
    ) async throws -> UUID {
        struct Insert: Encodable {
            let householdId: UUID
            let requestedBy: UUID
            let amountCents: Int
            let note: String
            let status = "pending"
            let transactionId: UUID?
            enum CodingKeys: String, CodingKey {
                case householdId = "household_id"
                case requestedBy = "requested_by"
                case amountCents = "amount_cents"
                case note, status
                case transactionId = "transaction_id"
            }
        }
        struct InsertedId: Decodable { let id: UUID }
        let inserted: [InsertedId] = try await insert(
            table: "fund_requests",
            rows: [Insert(
                householdId: householdId, requestedBy: requestedBy,
                amountCents: amountCents, note: note, transactionId: transactionId
            )],
            returningColumns: "id"
        )
        guard let id = inserted.first?.id else {
            throw OnBudgetError.decodingError("Could not read the saved fund request.")
        }
        return id
    }

    /// Event spending funds for the household (owner, Nov 28, 2026
    /// — core; supabase/event-funds.sql). Every row, newest first —
    /// the client filters to active funds itself (isActive(asOf:)),
    /// so an ended fund still loads for the "stays as it was"
    /// history. Fault-tolerant at the call site: the table does not
    /// exist until the SQL lands, so callers must treat a failure
    /// as "no event funds yet", never as a page error.
    public func eventFunds(householdId: UUID) async throws -> [EventFund] {
        try await fetch(PostgrestQuery(
            table: "event_funds",
            columns: "id,household_id,name,amount_cents,duration_type,duration_days,starts_on,ends_on,status,created_at,kind",
            filters: [.householdId(householdId)],
            orders: [PostgrestOrder("created_at", ascending: false)]
        ))
    }

    /// The transactions tagged to one event fund, for its Spent
    /// figure (EventFund.spentCents over these rows + their linked
    /// refunds — the refunds themselves are not tagged, so the
    /// caller also needs the household's refunds; FundsViewModel
    /// loads them from the transactions already in memory where
    /// it can, and falls back to this fetch). Newest first.
    public func eventFundTransactions(fundId: UUID) async throws -> [Transaction] {
        try await fetchAllPages(PostgrestQuery(
            table: "transactions",
            columns: Transaction.selectColumns,
            filters: [.equal("event_fund_id", fundId.uuidString)],
            orders: [PostgrestOrder("date", ascending: false), PostgrestOrder("created_at", ascending: false)]
        ))
    }

    /// Set-aside snapshots (Dec 3, 2026 — FD-A8): one row per
    /// week the set-aside was in effect, frozen by week-close.
    /// Members can read their own household's rows (RLS policy
    /// "members read own set-aside snapshots"). Best-effort for
    /// the caller — a missing table on an old server throws and
    /// the Week Breakdown falls back to the pre-FD-A8 recovery.
    public func setAsideWeekSnapshots(householdId: UUID) async throws -> [SetAsideWeekSnapshot] {
        try await fetch(PostgrestQuery(
            table: "set_aside_week_snapshots",
            columns: "household_id,week_start,set_aside_cents,mode",
            filters: [.householdId(householdId)]
        ))
    }

    /// Fund ledger kinds + amounts (live.js:1609). The select must
    /// include every non-optional `FundLedgerEntry` field
    /// (household_id, note) — a narrower select fails decoding
    /// (found by the Auth+Home builder, Nov 9, 2026). Whole
    /// history (Dec 3, 2026 — FD-A6): the old bare fetch stopped
    /// at PostgREST's default 1000 rows, so the fund Available
    /// (a sum over this ledger) silently understated past 1000
    /// rows. `fetchAllPages` walks in 1000-row pages; the
    /// `created_at desc, id desc` order keeps the pages stable,
    /// same as the savings ledger.
    public func fundLedger(householdId: UUID) async throws -> [FundLedgerEntry] {
        try await fetchAllPages(PostgrestQuery(
            table: "fund_ledger",
            columns: "id,household_id,kind,amount_cents,week_start,request_id,note,created_by,created_at",
            filters: [.householdId(householdId)],
            orders: [PostgrestOrder("created_at", ascending: false), PostgrestOrder("id", ascending: false)]
        ))
    }

    /// Surplus releases (live.js:1610, 2173-2175). Same rule as
    /// fundLedger: all non-optional `SurplusRelease` fields are
    /// selected (household_id, week_start, release_date).
    public func surplusReleases(householdId: UUID) async throws -> [SurplusRelease] {
        try await fetch(PostgrestQuery(
            table: "surplus_releases",
            columns: "id,household_id,week_start,surplus_cents,release_date,status,released_cents,created_at,closed_at",
            filters: [.householdId(householdId)]
        ))
    }

    /// Fund top-ups for the history view (live.js:1668-1670).
    /// Whole history (Dec 3, 2026 — FD-A6: the old bare fetch
    /// stopped at PostgREST's default 1000 rows with no cap
    /// notice). The select must include every non-optional
    /// `FundTopup` field (household_id, client_key) — a narrower
    /// select fails decoding (same class as the five reads fixed
    /// Nov 9, 2026) — AND `status`: it is optional in the model,
    /// so a missing key decodes as nil and `isPending` (status ==
    /// "pending") is always false. Build 43 (owner, Nov 17,
    /// 2026 — the $650 live bug): `status` was missing here, so
    /// `pendingTopupsCents` was always 0 and a pending top-up
    /// read Pending $0.00 even though the Funds-view wiring was
    /// correct. No client-side patch on top — this select is the
    /// root-cause fix, and it cannot double-count: it only lets
    /// the existing pending sum see rows the server already
    /// returns.
    public func fundTopups(householdId: UUID) async throws -> [FundTopup] {
        try await fetchAllPages(PostgrestQuery(
            table: "fund_topups",
            columns: "id,household_id,client_key,amount_cents,shortfall_covered_cents,fund_added_cents,shortfall_after_cents,note,created_by,created_at,status",
            filters: [.householdId(householdId)],
            orders: [PostgrestOrder("created_at", ascending: false), PostgrestOrder("id", ascending: false)]
        ))
    }

    // MARK: Savings (read-only)

    /// Whole-history savings ledger, newest first (live.js:1282-1285).
    /// `id desc` tiebreaker: `fetchAllPages` walks by offset, so the
    /// order must be total (same Nov 18, 2026 fix as transactionsPage).
    public func savingsLedger(householdId: UUID) async throws -> [SavingsLedgerEntry] {
        try await fetchAllPages(PostgrestQuery(
            table: "savings_ledger",
            columns: SavingsLedgerEntry.selectColumns,
            filters: [.householdId(householdId)],
            orders: [PostgrestOrder("created_at", ascending: false), PostgrestOrder("id", ascending: false)]
        ))
    }

    // MARK: Bank & email connections

    /// Plaid items via the public view (live.js:1315-1317).
    /// Selects every non-optional `PlaidItemPublic` field
    /// (household_id was missing and broke decoding — found by the
    /// Auth+Home builder, Nov 9, 2026).
    public func plaidItems(householdId: UUID) async throws -> [PlaidItemPublic] {
        try await fetch(PostgrestQuery(
            table: "plaid_items_public",
            columns: "id,household_id,plaid_item_id,institution_name,institution_id,status,last_sync_at,created_at",
            filters: [.householdId(householdId)],
            orders: [PostgrestOrder("created_at", ascending: false)]
        ))
    }

    /// Active Plaid items only (duplicate-warning check, live.js:2798-2799).
    /// Same rule as plaidItems: every non-optional `PlaidItemPublic`
    /// field is selected (id, household_id, status, created_at) — the
    /// previous two-column select failed decoding (same class as the
    /// five reads fixed Nov 9, 2026).
    public func activePlaidItems(householdId: UUID) async throws -> [PlaidItemPublic] {
        try await fetch(PostgrestQuery(
            table: "plaid_items_public",
            columns: "id,household_id,plaid_item_id,institution_name,institution_id,status,last_sync_at,created_at",
            filters: [.householdId(householdId), .equal("status", "active")]
        ))
    }

    /// Plaid accounts for a set of items (live.js:1322-1324). The
    /// select must include every non-optional `PlaidAccount` field
    /// (id, household_id) — the previous select failed decoding
    /// (same class as the five reads fixed Nov 9, 2026).
    public func plaidAccounts(itemIds: [String]) async throws -> [PlaidAccount] {
        guard !itemIds.isEmpty else { return [] }
        return try await fetch(PostgrestQuery(
            table: "plaid_accounts",
            columns: "id,household_id,plaid_item_id,plaid_account_id,name,mask,type,subtype,disconnected_at,created_at,updated_at",
            filters: [.in("plaid_item_id", itemIds)]
        ))
    }

    /// Account nicknames (live.js:1332-1333). A missing table/grant
    /// fails soft in the web app (nicknames just don't show); callers
    /// that want that behaviour should catch and continue.
    public func accountNicknames(householdId: UUID) async throws -> [AccountNickname] {
        try await fetch(PostgrestQuery(
            table: "account_nicknames",
            columns: "household_id,plaid_item_id,plaid_account_id,card_suffix,nickname",
            filters: [.householdId(householdId)]
        ))
    }

    /// Institution names for the mask → institution map
    /// (live.js:146-151).
    public func plaidItemInstitutions(householdId: UUID) async throws -> [(itemId: String, institutionName: String?)] {
        struct Row: Decodable {
            let plaidItemId: String
            let institutionName: String?
            enum CodingKeys: String, CodingKey {
                case plaidItemId = "plaid_item_id"
                case institutionName = "institution_name"
            }
        }
        let rows: [Row] = try await fetch(PostgrestQuery(
            table: "plaid_items_public",
            columns: "plaid_item_id,institution_name",
            filters: [.householdId(householdId)]
        ))
        return rows.map { ($0.plaidItemId, $0.institutionName) }
    }

    /// Account masks for the same map (live.js:149-150).
    public func plaidAccountMasks(itemIds: [String]) async throws -> [(itemId: String, mask: String?)] {
        struct Row: Decodable {
            let plaidItemId: String
            let mask: String?
            enum CodingKeys: String, CodingKey {
                case plaidItemId = "plaid_item_id"
                case mask
            }
        }
        guard !itemIds.isEmpty else { return [] }
        let rows: [Row] = try await fetch(PostgrestQuery(
            table: "plaid_accounts",
            columns: "plaid_item_id,mask",
            filters: [.in("plaid_item_id", itemIds)]
        ))
        return rows.map { ($0.plaidItemId, $0.mask) }
    }

    /// Teller enrollments via the public view (institution,
    /// status, last synced — never the access token). The view
    /// is server-owned and still landing, so the select is `*`
    /// and `TellerEnrollmentPublic` decodes tolerantly: naming
    /// columns here would 400 the whole list if the view spells
    /// one differently. A missing view (server not deployed yet)
    /// throws — the caller shows the plain not-set-up state and
    /// the Plaid card above is unaffected.
    public func tellerEnrollments(householdId: UUID) async throws -> [TellerEnrollmentPublic] {
        // No server order either (same reason): newest first is
        // applied client-side when the view carries created_at.
        let rows: [TellerEnrollmentPublic] = try await fetch(PostgrestQuery(
            table: "teller_enrollments_public",
            columns: "*",
            filters: [.householdId(householdId)]
        ))
        return rows.sorted { ($0.createdAt ?? "") > ($1.createdAt ?? "") }
    }

    /// Email connections via the public view (live.js:1551-1552).
    /// The select must include `household_id`: the model declares it
    /// non-optional, and a missing key is a decoding error, not a
    /// nil — the list failed to load entirely ("Could not load email
    /// connections.", phone feedback, Nov 11, 2026) even though the
    /// view returns the column and the manual Check Email flow works.
    public func emailConnections(householdId: UUID) async throws -> [EmailConnectionPublic] {
        try await fetch(PostgrestQuery(
            table: "email_connections_public",
            columns: "id,household_id,provider,email_address,status,last_poll_at,last_error,created_at,connected_at",
            filters: [.householdId(householdId)]
        ))
    }

    /// Unprocessed webhook events for auto-sync (live.js:3007-3013).
    /// Returns true when at least one verified event is waiting.
    public func hasPendingWebhookEvent(itemIds: [String]) async throws -> Bool {
        guard !itemIds.isEmpty else { return false }
        let rows: [WebhookEvent] = try await fetch(PostgrestQuery(
            table: "webhook_events",
            // All non-optional WebhookEvent fields: an "id"-only
            // select cannot decode (missing webhook_code/processed).
            columns: "id,webhook_code,processed",
            filters: [.in("plaid_item_id", itemIds), .equal("processed", "false")],
            limit: 1
        ))
        return !rows.isEmpty
    }

    // MARK: Charity

    /// Active charity income rows, whole history (live.js:1700-1702).
    public func activeCharityIncome(householdId: UUID) async throws -> [CharityIncome] {
        try await fetchAllPages(PostgrestQuery(
            table: "charity_income",
            // All non-optional CharityIncome fields: the previous
            // "amount_cents,rate_bp" select failed decoding (found
            // by the Auth+Home builder, Nov 9, 2026). transaction_id
            // is included too (build 55): the charity feed hides an
            // accrual whose linked transaction is excluded.
            columns: "id,household_id,source_label,amount_cents,income_date,rate_bp,status,replaces_id,note,created_by,created_at,transaction_id",
            filters: [.householdId(householdId), .equal("status", "active")],
            orders: [PostgrestOrder("created_at", ascending: true), PostgrestOrder("id", ascending: true)]
        ))
    }

    /// All charity income rows for the history view, newest first,
    /// whole history (Dec 3, 2026 — FD-A6: the old limit-50 read
    /// silently truncated the feed past 50 rows, with no cap
    /// notice. `fetchAllPages` walks in 1000-row pages; the `id
    /// desc` tiebreaker keeps the pages stable, same as the
    /// savings ledger). Same rule as activeCharityIncome: every
    /// non-optional `CharityIncome` field is selected
    /// (household_id) — the previous select failed decoding (same
    /// class as the five reads fixed Nov 9, 2026).
    public func charityIncomeHistory(householdId: UUID) async throws -> [CharityIncome] {
        try await fetchAllPages(PostgrestQuery(
            table: "charity_income",
            columns: "id,household_id,source_label,amount_cents,income_date,rate_bp,status,replaces_id,note,created_by,created_at,transaction_id",
            filters: [.householdId(householdId)],
            orders: [PostgrestOrder("income_date", ascending: false), PostgrestOrder("id", ascending: false)]
        ))
    }

    /// Active cash gifts for the charity summary + history feed
    /// (build 40, Nov 16, 2026): cash given off-card, recorded on
    /// the charity fund — NOT transaction rows. The caller adds
    /// their sum to Given. Newest first, max 50.
    public func charityCashGifts(householdId: UUID) async throws -> [CharityCashGift] {
        try await fetch(PostgrestQuery(
            table: "charity_cash_gifts",
            columns: "id,household_id,amount_cents,gift_date,note,status,created_by,created_at",
            filters: [.householdId(householdId), .equal("status", "active")],
            orders: [PostgrestOrder("gift_date", ascending: false)],
            limit: 50
        ))
    }

    /// One-time "Top Up Budget" grants for one week (build 43,
    /// item 21, Nov 17, 2026): rows of `weekly_budget_topups`
    /// (`supabase/weekly-budget-topups.sql`), one per grant, oldest
    /// first. The caller sums `amountCents` for the "Top Ups" line
    /// of the Spending breakdown. Throws when the table does not
    /// exist yet (the SQL not applied live); the caller treats that
    /// as $0, never a failed card — same fault-tolerant pattern as
    /// the cash-gifts read above.
    public func weeklyBudgetTopups(householdId: UUID, weekStart: String) async throws -> [WeeklyBudgetTopup] {
        try await fetch(PostgrestQuery(
            table: "weekly_budget_topups",
            columns: "id,household_id,week_start,amount_cents,created_by,created_at",
            filters: [.householdId(householdId), .equal("week_start", weekStart)],
            orders: [PostgrestOrder("created_at", ascending: true)]
        ))
    }

    /// The household's charity default rate (live.js:1703-1704).
    /// Selects household_id too: `CharitySettings.householdId` is
    /// non-optional, so the previous select failed decoding (found
    /// by the Auth+Home builder, Nov 9, 2026).
    public func charitySettings(householdId: UUID) async throws -> CharitySettings? {
        try await fetchOne(PostgrestQuery(
            table: "charity_settings",
            columns: "household_id,default_rate_bp,updated_at",
            filters: [.householdId(householdId)]
        ))
    }

    /// The household's Carried Debt repayment rule (build 29).
    /// Nil when no row exists (a new household before the backfill)
    /// — the caller defaults to the 25% rule. Throws when the table
    /// does not exist yet (the SQL not applied); the caller treats
    /// that as the old server and shows the old debt display.
    public func debtSettings(householdId: UUID) async throws -> DebtRule? {
        try await fetchOne(PostgrestQuery(
            table: "debt_settings",
            columns: "household_id,mode,percent_bp,fixed_cents",
            filters: [.householdId(householdId)]
        ))
    }

    /// Verified charity gift amounts, whole history (live.js:1705-1707).
    /// The caller sums these for Given; pending gifts are read via
    /// `transactionsPage` and filtered client-side.
    public func verifiedCharityGiftAmounts(householdId: UUID) async throws -> [Int] {
        struct Row: Decodable { let amountCents: Int; enum CodingKeys: String, CodingKey { case amountCents = "amount_cents" } }
        let rows: [Row] = try await fetchAllPages(PostgrestQuery(
            table: "transactions",
            columns: "amount_cents",
            filters: [
                .householdId(householdId),
                .equal("kind", "charity"),
                .equal("state", "verified"),
                .equal("excluded", "false"),
                .onOrAfterNov1(),
            ],
            orders: [PostgrestOrder("created_at", ascending: true), PostgrestOrder("id", ascending: true)]
        ))
        return rows.map(\.amountCents)
    }

    /// Provisional charity gift amounts, whole history (build 50,
    /// Nov 20, 2026 — Tzedaka $37 fix). The mirror of
    /// `verifiedCharityGiftAmounts` for pending gifts. Home used to
    /// derive Pending from the 100-row `transactionsPage`, which
    /// silently drops provisional gifts once they age out of the
    /// page — the same staleness that made Home's Given miss the
    /// two Nov 3 verified gifts ($37.00) and read Available
    /// $982.32 instead of $945.32. Aggregates must come from
    /// whole-history queries, never the capped page.
    public func provisionalCharityGiftAmounts(householdId: UUID) async throws -> [Int] {
        struct Row: Decodable { let amountCents: Int; enum CodingKeys: String, CodingKey { case amountCents = "amount_cents" } }
        let rows: [Row] = try await fetchAllPages(PostgrestQuery(
            table: "transactions",
            columns: "amount_cents",
            filters: [
                .householdId(householdId),
                .equal("kind", "charity"),
                .equal("state", "provisional"),
                .equal("excluded", "false"),
                .onOrAfterNov1(),
            ],
            orders: [PostgrestOrder("created_at", ascending: true), PostgrestOrder("id", ascending: true)]
        ))
        return rows.map(\.amountCents)
    }


    /// Linked-refund reductions for Tzedaka (owner, Dec 16,
    /// 2026): charity gifts + refunds linked to a purchase,
    /// whole history, reduced by the shared CharityRefundMath
    /// so Home and the widget net exactly what Funds nets.
    public func charityRefundReductions(householdId: UUID) async throws -> (givenCents: Int, pendingCents: Int) {
        async let gifts: [Transaction] = fetchAllPages(PostgrestQuery(
            table: "transactions", columns: Transaction.selectColumns,
            filters: [.householdId(householdId), .equal("kind", "charity"),
                      .equal("excluded", "false"), .onOrAfterNov1()],
            orders: [PostgrestOrder("created_at", ascending: true), PostgrestOrder("id", ascending: true)]))
        async let refunds: [Transaction] = fetchAllPages(PostgrestQuery(
            table: "transactions", columns: Transaction.selectColumns,
            filters: [.householdId(householdId), .equal("kind", "refund"),
                      .equal("excluded", "false"), .isNull("original_purchase_id", false)],
            orders: [PostgrestOrder("created_at", ascending: true), PostgrestOrder("id", ascending: true)]))
        return CharityRefundMath.reductions(transactions: try await gifts + refunds)
    }

    // MARK: Duplicates, restoration, history

    /// Pending duplicate candidates (live.js:1877-1878), newest
    /// first so "first 20" + Show More paginate a defined set
    /// (F-P2-6).
    public func pendingDuplicateCandidates(householdId: UUID) async throws -> [DuplicateCandidate] {
        try await fetch(PostgrestQuery(
            table: "duplicate_candidates",
            columns: "id,household_id,canonical_transaction_id,duplicate_transaction_id,reason,merchant_a,merchant_b,status,created_at",
            filters: [.householdId(householdId), .equal("status", "pending")],
            orders: [PostgrestOrder("created_at", ascending: false)]
        ))
    }

    /// Resolved duplicate candidates (live.js:2001-2002), newest
    /// first (F-P2-6).
    public func resolvedDuplicateCandidates(householdId: UUID) async throws -> [DuplicateCandidate] {
        try await fetch(PostgrestQuery(
            table: "duplicate_candidates",
            columns: "id,household_id,canonical_transaction_id,duplicate_transaction_id,reason,merchant_a,merchant_b,status,created_at,resolved_at",
            filters: [.householdId(householdId), .notEqual("status", "pending")],
            orders: [PostgrestOrder("resolved_at", ascending: false), PostgrestOrder("created_at", ascending: false)]
        ))
    }

    /// Decided merchant-rule conflicts (owner, Dec 2, 2026 —
    /// Review tabs): Keep Both and Merged pairs, newest decided
    /// first, for the Decided tab. Same shape as
    /// `resolvedDuplicateCandidates` — the detect RPC only ever
    /// returns the pending flags.
    public func resolvedMerchantRuleConflicts(householdId: UUID) async throws -> [MerchantRuleConflict] {
        try await fetch(PostgrestQuery(
            table: "merchant_rule_conflicts",
            columns: "id,household_id,rule_a_id,rule_b_id,reason,status,created_at,resolved_at",
            filters: [.householdId(householdId), .notEqual("status", "pending")],
            orders: [PostgrestOrder("resolved_at", ascending: false), PostgrestOrder("created_at", ascending: false)]
        ))
    }

    /// Pending P2P review items (owner, Nov 30, 2026 — P2P review
    /// queue, layer 2): payments that look like person-to-person
    /// transfers, flagged once at ingest for a human tap. Oldest
    /// first — the queue clears in the order the payments arrived.
    /// RLS: household members can read their own household's items.
    public func pendingP2PReviewItems(householdId: UUID) async throws -> [P2PReviewItem] {
        try await fetch(PostgrestQuery(
            table: "p2p_review_items",
            columns: "id,household_id,transaction_id,status,resolved_method,created_at,resolved_at",
            filters: [.householdId(householdId), .equal("status", "pending")],
            orders: [PostgrestOrder("created_at", ascending: true)]
        ))
    }

    /// Resolved P2P review items (owner, Nov 30, 2026 — Decided
    /// Payments): the answers already given, newest first, so the
    /// Review page can list them and let the admin change one.
    /// RLS: same members-read policy as the pending fetch.
    public func resolvedP2PReviewItems(householdId: UUID) async throws -> [P2PReviewItem] {
        try await fetch(PostgrestQuery(
            table: "p2p_review_items",
            columns: "id,household_id,transaction_id,status,resolved_method,created_at,resolved_at",
            filters: [.householdId(householdId), .equal("status", "resolved")],
            orders: [PostgrestOrder("resolved_at", ascending: false), PostgrestOrder("created_at", ascending: false)]
        ))
    }

    // MARK: Split transactions (owner, Dec 1, 2026)

    /// Every split part in the household (owner, Dec 1, 2026 —
    /// Purchases & Tzedaka only). Whole-household, oldest first —
    /// the parts are few (one split is two rows), so the full
    /// list is the lookup every screen shares. Best-effort in
    /// the caller: the table does not exist until the server
    /// half lands, so a failed read means no splits, never a
    /// failed page. Grouped by transaction id by the caller.
    public func splitAllocations(householdId: UUID) async throws -> [SplitAllocation] {
        try await fetchAllPages(PostgrestQuery(
            table: "split_allocations",
            columns: "id,transaction_id,household_id,destination,amount_cents,sort_order,created_at",
            filters: [.householdId(householdId)],
            orders: [PostgrestOrder("created_at", ascending: true), PostgrestOrder("sort_order", ascending: true)]
        ))
    }

    /// Pending split-refund review items (owner, Dec 1, 2026):
    /// refunds on split charges awaiting a human tap — which part
    /// the refund comes off. Oldest first, same as the P2P queue.
    public func pendingSplitRefundReviewItems(householdId: UUID) async throws -> [SplitRefundReviewItem] {
        try await fetch(PostgrestQuery(
            table: "split_refund_review_items",
            columns: "id,household_id,refund_transaction_id,split_transaction_id,amount_cents,status,decided_destination,decided_at,created_at",
            filters: [.householdId(householdId), .equal("status", "pending")],
            orders: [PostgrestOrder("created_at", ascending: true)]
        ))
    }

    /// Decided split-refund review items (owner, Dec 1, 2026):
    /// the answers already given, newest first — the Review page
    /// lists them read-only (re-deciding is not in the server
    /// contract). Same members-read policy as the pending fetch.
    public func decidedSplitRefundReviewItems(householdId: UUID) async throws -> [SplitRefundReviewItem] {
        try await fetch(PostgrestQuery(
            table: "split_refund_review_items",
            columns: "id,household_id,refund_transaction_id,split_transaction_id,amount_cents,status,decided_destination,decided_at,created_at",
            filters: [.householdId(householdId), .equal("status", "decided")],
            orders: [PostgrestOrder("decided_at", ascending: false), PostgrestOrder("created_at", ascending: false)]
        ))
    }

    /// Refund destination decisions (owner, Dec 9, 2026 — refund
    /// choose-category): where each dismissed refund's money went.
    /// Newest first — the Review page lists them read-only in the
    /// Decided tab (decisions are final). Members-read, like the
    /// split decisions.
    public func refundDestinationDecisions(householdId: UUID) async throws -> [RefundDestinationDecision] {
        try await fetch(PostgrestQuery(
            table: "refund_destination_decisions",
            columns: "id,household_id,refund_id,destination,fund_id,decided_by,decided_at",
            filters: [.householdId(householdId)],
            // Dec 18, 2026: no created_at on this table — ordering
            // by it made PostgREST reject the whole read, so
            // decided refunds resurfaced as pending in Review.
            orders: [PostgrestOrder("decided_at", ascending: false)]
        ))
    }

    /// Merchant aliases (live.js:2068).
    public func merchantAliases(householdId: UUID) async throws -> [MerchantAlias] {
        try await fetch(PostgrestQuery(
            table: "merchant_aliases",
            columns: "household_id,name_a,name_b",
            filters: [.householdId(householdId)]
        ))
    }

    /// Merchant separations (merchant-separations.sql): pairs the
    /// owner answered "Separate" on in the Possibly Same Merchant
    /// Review section. RLS: household members can read their own
    /// household's rows.
    public func merchantSeparations(householdId: UUID) async throws -> [MerchantSeparation] {
        try await fetch(PostgrestQuery(
            table: "merchant_separations",
            columns: "household_id,name_a,name_b,decided_at",
            filters: [.householdId(householdId)]
        ))
    }

    /// Merchant name rules (build 30, `merchant_rules`), ordered
    /// by display name. RLS: household members can read their own
    /// household's rules. `p2p_method` is selected since the
    /// Merchants redesign (owner, Nov 30, 2026) — the editor and
    /// the Review chips read and write the same field, so both
    /// places must see it. `scope_suffixes` is selected since the
    /// merchant-editor rethink (owner, Dec 1, 2026) — the scope
    /// the rule applies to, nil for all accounts. The column lands
    /// with the server half of that rethink; until it does,
    /// selecting it fails the whole fetch, so the read retries
    /// once without it and treats scopes as nil (all accounts).
    /// A real failure fails twice and throws the second error.
    public func merchantRules(householdId: UUID) async throws -> [MerchantRule] {
        do {
            return try await fetch(PostgrestQuery(
                table: "merchant_rules",
                columns: "id,household_id,pattern_text,match_type,display_name,fixed_kind,p2p_method,scope_suffixes,icon_domain,created_at,source_merchant",
                filters: [.householdId(householdId)],
                orders: [PostgrestOrder("display_name", ascending: true)]
            ))
        } catch {
            return try await fetch(PostgrestQuery(
                table: "merchant_rules",
                columns: "id,household_id,pattern_text,match_type,display_name,fixed_kind,p2p_method,created_at,source_merchant",
                filters: [.householdId(householdId)],
                orders: [PostgrestOrder("display_name", ascending: true)]
            ))
        }
    }

    /// The server-side curated merchant → domain list (owner,
    /// Dec 1, 2026 — merchant icons): famous merchants and
    /// their official sites, extendable without an app release.
    /// Global reference data — no household filter. Small table,
    /// fetched whole and cached in the app.
    public func curatedMerchantDomains() async throws -> [CuratedMerchantDomain] {
        try await fetch(PostgrestQuery(
            table: "curated_merchant_domains",
            columns: "keyword,domain",
            orders: [PostgrestOrder("keyword", ascending: true)]
        ))
    }

    /// The internet lookup's FOUND rows (owner, Dec 1, 2026 —
    /// merchant icons): merchants the server already resolved
    /// to a domain, so the app shows their icon at once without
    /// calling the lookup again. Negatives are not fetched —
    /// the server cache answers those, and the app dedupes
    /// per session.
    public func foundMerchantDomainLookups() async throws -> [FoundMerchantDomainLookup] {
        try await fetch(PostgrestQuery(
            table: "merchant_domain_lookups",
            columns: "merchant_key,domain",
            filters: [.equal("status", "found")]
        ))
    }

    /// The card suffixes that carry this merchant's charge (owner,
    /// Dec 1, 2026 — merchant-editor rethink): the distinct
    /// `card_suffix` values on the household's rows wearing any of
    /// these merchant names, Nov 1 onward — the same row universe
    /// `distinctMerchants` reads. The scope picker lists exactly
    /// these accounts; a suffix no row ever wore is never offered.
    /// Best-effort in the caller: a failed read hides the picker,
    /// never the editor.
    public func cardSuffixesForMerchant(householdId: UUID, merchantNames: [String]) async throws -> [String] {
        struct SuffixRow: Decodable {
            let cardSuffix: String
            enum CodingKeys: String, CodingKey { case cardSuffix = "card_suffix" }
        }
        let names = merchantNames
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !names.isEmpty else { return [] }
        let rows: [SuffixRow] = try await fetchAllPages(PostgrestQuery(
            table: "transactions",
            columns: "card_suffix",
            filters: [.householdId(householdId), .onOrAfterNov1(), .or(names.map { .equal("merchant", $0) })],
            orders: [PostgrestOrder("card_suffix", ascending: true)]
        ))
        return Array(Set(rows.map(\.cardSuffix))).sorted()
    }

    /// Recurring expenses (build 67, `recurring_expenses`), ordered
    /// by name. RLS: household members can read their own
    /// household's rows. The caller hides rows whose linked
    /// transaction is trashed (excluded) — an excluded expense
    /// keeps its row, and restoring the transaction brings it back.
    public func recurringExpenses(householdId: UUID) async throws -> [RecurringExpense] {
        try await fetch(PostgrestQuery(
            table: "recurring_expenses",
            columns: "id,household_id,transaction_id,name,amount_cents,frequency,created_at",
            filters: [.householdId(householdId)],
            orders: [PostgrestOrder("name", ascending: true)]
        ))
    }

    // MARK: Calculator income (shared household store)

    /// The household's Calculator income rows (build 69, owner
    /// Nov 24, 2026 — "Calculator should be per household"):
    /// the Expected Income sources, oldest first, from the shared
    /// `calculator_income` table — every member sees the same
    /// income on every device. Empty when nothing is entered yet.
    public func calculatorIncome(householdId: UUID) async throws -> [CalculatorIncomeRow] {
        try await fetch(PostgrestQuery(
            table: "calculator_income",
            columns: "id,household_id,name,amount_cents,frequency,created_at",
            filters: [.householdId(householdId)],
            orders: [PostgrestOrder("created_at", ascending: true), PostgrestOrder("id", ascending: true)]
        ))
    }

    /// Add one income source to the shared store. Any household
    /// member may add (the Calculator is for all roles — the
    /// income is a shared household input). Returns the inserted
    /// row, with its server id.
    public func insertCalculatorIncome(
        householdId: UUID,
        name: String,
        amountCents: Int,
        frequency: String
    ) async throws -> CalculatorIncomeRow {
        struct Insert: Encodable {
            let householdId: UUID
            let name: String
            let amountCents: Int
            let frequency: String
            enum CodingKeys: String, CodingKey {
                case householdId = "household_id"
                case name
                case amountCents = "amount_cents"
                case frequency
            }
        }
        let inserted: [CalculatorIncomeRow] = try await insert(
            table: "calculator_income",
            rows: [Insert(householdId: householdId, name: name, amountCents: amountCents, frequency: frequency)],
            returningColumns: "id,household_id,name,amount_cents,frequency,created_at"
        )
        guard let row = inserted.first else {
            throw OnBudgetError.decodingError("Could not read the saved income.")
        }
        return row
    }

    /// Delete one income source from the shared store. Any
    /// household member may delete (same rule as insert).
    public func deleteCalculatorIncome(id: UUID) async throws {
        try await delete(table: "calculator_income", filters: [.equal("id", id.uuidString)])
    }

    /// Refund-link dismissals (live.js:2074).
    public func refundLinkDismissals(householdId: UUID) async throws -> [RefundLinkDismissal] {
        try await fetch(PostgrestQuery(
            table: "refund_link_dismissals",
            columns: "household_id,refund_id,purchase_id",
            filters: [.householdId(householdId)]
        ))
    }

    /// Undismissed late-charge notices, newest first, max 10
    /// (server/late-charge-notice): a transaction arrived after a
    /// week first closed and the recompute moved that week's
    /// totals. Best-effort on Home — a failed fetch leaves no
    /// banner rather than failing Home.
    public func lateChargeNotices(householdId: UUID) async throws -> [LateChargeNotice] {
        try await fetch(PostgrestQuery(
            table: "late_charge_notices",
            columns: "id,household_id,week_start,old_outgoing_debt_cents,new_outgoing_debt_cents,old_surplus_cents,new_surplus_cents,debt_payment_before_cents,debt_payment_after_cents,late_charges,created_at,dismissed_at",
            filters: [.householdId(householdId), .isNull("dismissed_at", true)],
            orders: [PostgrestOrder("created_at", ascending: false)],
            limit: 10
        ))
    }

    /// Surplus notices, newest first (owner, Dec 9, 2026 —
    /// surplus destination): one per released week. ALL rows,
    /// dismissed or not — the Tzedaka credit sums the tzedaka
    /// notices including dismissed ones (dismissal only hides the
    /// banner; the credit must survive it). Best-effort on the
    /// callers — a failed fetch credits $0 rather than failing
    /// the charity section (the table does not exist until the
    /// server half lands).
    public func surplusNotices(householdId: UUID) async throws -> [SurplusNotice] {
        try await fetch(PostgrestQuery(
            table: "surplus_notices",
            columns: "id,household_id,week_start,surplus_cents,amount_cents,shortfall_cents,destination,destination_fund_id,destination_name,fell_back,fallback_reason,dismissed_at,created_at",
            filters: [.householdId(householdId)],
            orders: [PostgrestOrder("created_at", ascending: false)]
        ))
    }

    /// Undismissed surplus notices, newest first, max 10 (owner,
    /// Dec 9, 2026 — surplus destination): the Home banner reads
    /// these — one banner per released week until it is dismissed.
    /// Same shape as `lateChargeNotices` above.
    public func undismissedSurplusNotices(householdId: UUID) async throws -> [SurplusNotice] {
        try await fetch(PostgrestQuery(
            table: "surplus_notices",
            columns: "id,household_id,week_start,surplus_cents,amount_cents,shortfall_cents,destination,destination_fund_id,destination_name,fell_back,fallback_reason,dismissed_at,created_at",
            filters: [.householdId(householdId), .isNull("dismissed_at", true)],
            orders: [PostgrestOrder("created_at", ascending: false)],
            limit: 10
        ))
    }

    /// Undismissed automatic money-move notices, newest week
    /// first, max 50 (owner, Dec 15, 2026 — no silent moves).
    /// Home groups them by week into one banner/popup. Call
    /// `syncMoneyMoveNotices` first so the rows are derived from
    /// the latest source rows. Best-effort on Home.
    public func moneyMoveNotices(householdId: UUID) async throws -> [MoneyMoveNotice] {
        try await fetch(PostgrestQuery(
            table: "money_move_notices",
            columns: "id,household_id,event_key,kind,week_start,amount_cents,from_name,to_name,detail,source_id,created_at,dismissed_at",
            filters: [.householdId(householdId), .isNull("dismissed_at", true)],
            orders: [PostgrestOrder("week_start", ascending: false),
                     PostgrestOrder("created_at", ascending: false)],
            limit: 50
        ))
    }

    /// Restoration entries, newest first, max 100 (live.js:1817-1819).
    public func restorationEntries(householdId: UUID) async throws -> [RestorationEntry] {
        try await fetch(PostgrestQuery(
            table: "restoration_entries",
            columns: "household_id,week_start,refund_transaction_id,restored_surplus_cents,debt_reduction_cents,fund_credit_cents,created_at",
            filters: [.householdId(householdId)],
            orders: [PostgrestOrder("created_at", ascending: false)],
            limit: 100
        ))
    }

    /// Held refunds, newest first, max 100 (live.js:1820-1822).
    public func heldRefunds(householdId: UUID) async throws -> [HeldRefund] {
        try await fetch(PostgrestQuery(
            table: "held_refunds",
            columns: "id,household_id,refund_transaction_id,held_cents,status,resolution_note,created_at",
            filters: [.householdId(householdId)],
            orders: [PostgrestOrder("created_at", ascending: false)],
            limit: 100
        ))
    }

    /// Debt payments (Carried Debt fund, build 29): every payment
    /// toward the carried debt, newest first, whole history (Dec 3,
    /// 2026 — FD-A6: the old limit-100 read silently truncated the
    /// Debt activity AND the Week Breakdown, which sums these rows
    /// — past 100 payments the breakdown mis-added. `fetchAllPages`
    /// walks in 1000-row pages; the `id desc` tiebreaker keeps the
    /// pages stable, same as the savings ledger). The Debt
    /// section's activity list shows these (all sources) alongside
    /// the audit rows for rule changes.
    public func debtPayments(householdId: UUID) async throws -> [DebtPayment] {
        try await fetchAllPages(PostgrestQuery(
            table: "debt_payments",
            columns: "id,household_id,amount_cents,source,week_start,note,created_at",
            filters: [.householdId(householdId)],
            orders: [PostgrestOrder("created_at", ascending: false), PostgrestOrder("id", ascending: false)]
        ))
    }

    /// Manual debt adjustments, newest first (build 41 — Add/Set
    /// debt). The Activity feed reads these directly, like the
    /// payments above. Fault-tolerant at the call site: the table
    /// does not exist until add-set-debt.sql is applied. Whole
    /// history (Dec 3, 2026 — FD-A6, same truncation as
    /// debtPayments: the breakdown sums these rows too).
    public func debtAdjustments(householdId: UUID) async throws -> [DebtAdjustment] {
        try await fetchAllPages(PostgrestQuery(
            table: "debt_adjustments",
            columns: "id,household_id,amount_cents,balance_after_cents,kind,week_start,note,created_at",
            filters: [.householdId(householdId)],
            orders: [PostgrestOrder("created_at", ascending: false), PostgrestOrder("id", ascending: false)]
        ))
    }

    /// Week closes for Past Weeks (live.js:2170-2172).
    public func weekCloses(householdId: UUID) async throws -> [WeekClose] {
        try await fetch(PostgrestQuery(
            table: "week_closes",
            // All non-optional WeekClose fields: the previous select
            // omitted household_id and could not decode.
            columns: "household_id,week_start,surplus_cents,outgoing_debt_cents",
            filters: [.householdId(householdId)]
        ))
    }

    /// Surplus releases for Past Weeks (live.js:2173-2175).
    public func surplusReleasesForHistory(householdId: UUID) async throws -> [SurplusRelease] {
        try await fetch(PostgrestQuery(
            table: "surplus_releases",
            // All non-optional SurplusRelease fields: the previous
            // select omitted household_id and release_date and could
            // not decode.
            columns: "household_id,week_start,surplus_cents,release_date,status,released_cents",
            filters: [.householdId(householdId)]
        ))
    }

    /// Audit log page (live.js:2241-2243). With a date filter the
    /// web app fetches 1000; without one it pages `auditLimit` (50)
    /// with Load More. Returns rows + exact total when countable.
    public func auditLogPage(
        householdId: UUID,
        limit: Int,
        from fromDate: String? = nil,
        to toDate: String? = nil
    ) async throws -> (rows: [AuditLogEntry], total: Int?) {
        var filters: [PostgrestFilter] = [.householdId(householdId)]
        if let fromDate { filters.append(.greaterThanOrEqual("created_at", fromDate)) }
        if let toDate { filters.append(.lessThanOrEqual("created_at", toDate)) }
        return try await fetchWithCount(PostgrestQuery(
            table: "audit_log",
            columns: AuditLogEntry.selectColumns,
            filters: filters,
            // `id desc` tiebreaker: Load More grows `limit` and
            // re-reads from the top, so a non-unique `created_at`
            // order can shuffle the prefix between taps (same
            // Nov 18, 2026 fix as transactionsPage).
            orders: [PostgrestOrder("created_at", ascending: false), PostgrestOrder("id", ascending: false)],
            limit: limit,
            countExact: true
        ))
    }

    /// Append an audit row (live.js:396-401). A blocked insert is
    /// logged, never fatal to the action it describes — callers
    /// should catch and continue.
    public func appendAudit(_ entry: AuditLogInsert) async throws {
        struct InsertedId: Decodable { let id: UUID }
        let _: [InsertedId] = try await insert(table: "audit_log", rows: [entry], returningColumns: "id")
    }

    // MARK: Writes (member inserts)

    /// Insert manual purchases (live.js:2750-2756) and CSV rows
    /// (live.js:2512-2518). Returns the inserted ids.
    public func insertTransactions(_ rows: [ManualTransactionInsert]) async throws -> [UUID] {
        struct InsertedId: Decodable { let id: UUID }
        let inserted: [InsertedId] = try await insert(table: "transactions", rows: rows, returningColumns: "id")
        return inserted.map(\.id)
    }

    public func insertCSVTransactions(_ rows: [CSVTransactionInsert]) async throws -> [UUID] {
        struct InsertedId: Decodable { let id: UUID }
        let inserted: [InsertedId] = try await insert(table: "transactions", rows: rows, returningColumns: "id")
        return inserted.map(\.id)
    }
}
