package com.getstag.app.data

import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import org.json.JSONArray
import org.json.JSONObject

/**
 * Typed reads (and the member writes) over PostgREST
 * (`<base>/rest/v1/<table>`), mirroring iOS `PostgrestClient.swift`
 * table-for-table, column-for-column. Headers on every request:
 * `apikey: <anon key>`, `Authorization: Bearer <user JWT>`.
 *
 * Paging: lists fetch `limit + 1` rows and render `limit` — the probe
 * row proves whether older rows exist ([fetchPage]). Whole-history
 * reads page through in 1000-row pages ([fetchAllPages]) so a sum
 * never silently truncates at 1000 rows. A failed page throws; an
 * empty result is valid data, not an error.
 */

/** A PostgREST filter, rendered exactly as PostgREST expects. */
sealed class PostgrestFilter {
    internal abstract fun queryItem(): Pair<String, String>
    internal open fun orOperand(): String? {
        val (name, value) = queryItem()
        return "$name.$value"
    }

    data class Equal(val column: String, val value: String) : PostgrestFilter() {
        override fun queryItem() = column to "eq.$value"
    }

    data class NotEqual(val column: String, val value: String) : PostgrestFilter() {
        override fun queryItem() = column to "neq.$value"
    }

    data class GreaterThan(val column: String, val value: String) : PostgrestFilter() {
        override fun queryItem() = column to "gt.$value"
    }

    data class GreaterThanOrEqual(val column: String, val value: String) : PostgrestFilter() {
        override fun queryItem() = column to "gte.$value"
    }

    data class LessThan(val column: String, val value: String) : PostgrestFilter() {
        override fun queryItem() = column to "lt.$value"
    }

    data class LessThanOrEqual(val column: String, val value: String) : PostgrestFilter() {
        override fun queryItem() = column to "lte.$value"
    }

    data class In(val column: String, val values: List<String>) : PostgrestFilter() {
        override fun queryItem() = column to "in.(${values.joinToString(",")})"
    }

    data class Like(val column: String, val value: String) : PostgrestFilter() {
        override fun queryItem() = column to "like.$value"
    }

    data class ILike(val column: String, val value: String) : PostgrestFilter() {
        override fun queryItem() = column to "ilike.$value"
    }

    data class IsNull(val column: String, val isNull: Boolean) : PostgrestFilter() {
        // PostgREST negation is a prefix: `not.is.null`.
        // `is.not.null` is a 400 parse error.
        override fun queryItem() = column to if (isNull) "is.null" else "not.is.null"
    }

    /** Disjunction: `or=(a,b,…)`; members are ANDed with the rest. */
    data class Or(val filters: List<PostgrestFilter>) : PostgrestFilter() {
        override fun queryItem() =
            "or" to "(${filters.mapNotNull { it.orOperand() }.joinToString(",")})"

        override fun orOperand(): String? = null // nested or unsupported
    }

    companion object {
        /** For tables WITH a `household_id` column. */
        fun householdId(id: String) = Equal("household_id", id)

        /**
         * For a row of `households` itself — its key is `id`; there is
         * NO `household_id` column on that table.
         */
        fun householdRow(id: String) = Equal("id", id)

        /** The app starts Nov 1, 2026 — never show pre-Nov rows. */
        fun onOrAfterNov1() = GreaterThanOrEqual("date", "2026-11-01")
    }
}

data class PostgrestOrder(val column: String, val ascending: Boolean) {
    internal val value: String get() = "$column.${if (ascending) "asc" else "desc"}"

    companion object {
        fun asc(column: String) = PostgrestOrder(column, true)
        fun desc(column: String) = PostgrestOrder(column, false)
    }
}

data class PostgrestQuery(
    val table: String,
    val columns: String = "*",
    val filters: List<PostgrestFilter> = emptyList(),
    val orders: List<PostgrestOrder> = emptyList(),
    val limit: Int? = null,
    val offset: Int? = null,
    /** Ask for an exact total (`Prefer: count=exact`, Content-Range). */
    val countExact: Boolean = false,
) {
    internal fun url(config: SupabaseConfig): String {
        val query = ArrayList<Pair<String, String>>()
        query += "select" to columns
        for (filter in filters) query += filter.queryItem()
        if (orders.isNotEmpty()) query += "order" to orders.joinToString(",") { it.value }
        if (limit != null) query += "limit" to limit.toString()
        if (offset != null) query += "offset" to offset.toString()
        return buildUrl("${config.restBaseUrl}/$table", query)
    }
}

/** One list page plus whether an older row exists (probe-row result). */
data class Page<T>(val rows: List<T>, val hasMore: Boolean)

class PostgrestClient internal constructor(
    private val config: SupabaseConfig,
    private val tokenProvider: suspend () -> String,
    private val transport: HttpTransport,
) {
    // MARK: Generic operations

    private suspend fun fetchData(query: PostgrestQuery): HttpResponse {
        val token = tokenProvider()
        val headers = mutableMapOf(
            "Accept" to "application/json",
            "apikey" to config.anonKey,
            "Authorization" to "Bearer $token",
        )
        if (query.countExact) headers["Prefer"] = "count=exact"
        val response = transport.send(HttpRequest("GET", query.url(config), headers))
        if (!response.isSuccess) {
            throw StageException.fromHttpResponse(response.status, response.body)
        }
        return response
    }

    private fun decodeRows(body: String, table: String): List<JSONObject> = try {
        JSONArray(body).objects()
    } catch (_: Exception) {
        throw StageException.DecodingError("Could not read $table.")
    }

    /** Raw rows for a query. Non-2xx throws [StageException]. */
    suspend fun fetchRows(query: PostgrestQuery): List<JSONObject> =
        decodeRows(fetchData(query).body, query.table)

    suspend fun <T> fetch(query: PostgrestQuery, map: (JSONObject) -> T): List<T> =
        fetchRows(query).map(map)

    /** Rows plus the exact total when [PostgrestQuery.countExact] was set. */
    suspend fun <T> fetchWithCount(
        query: PostgrestQuery,
        map: (JSONObject) -> T,
    ): Pair<List<T>, Int?> {
        val response = fetchData(query)
        val rows = decodeRows(response.body, query.table).map(map)
        val total = response.headers["content-range"]
            ?.substringAfterLast('/', "")
            ?.toIntOrNull()
        return rows to total
    }

    /** maybeSingle semantics: first row, or null when there is none. */
    suspend fun <T> fetchOne(query: PostgrestQuery, map: (JSONObject) -> T): T? =
        fetch(query.copy(limit = 1, countExact = false), map).firstOrNull()

    /** One list page with the `limit + 1` probe. */
    suspend fun <T> fetchPage(
        query: PostgrestQuery,
        pageSize: Int,
        map: (JSONObject) -> T,
    ): Page<T> {
        val rows = fetch(query.copy(limit = pageSize + 1, countExact = false), map)
        return if (rows.size > pageSize) {
            Page(rows.take(pageSize), hasMore = true)
        } else {
            Page(rows, hasMore = false)
        }
    }

    /**
     * Whole-history read in 1000-row pages. The first page asks for
     * the exact count so remaining pages fetch concurrently (max 4 in
     * flight) and decode in offset order; without a count header the
     * walk is sequential. A full last page continues sequentially so
     * a row inserted mid-walk is never silently dropped. Any page
     * failure throws — never a partial history.
     */
    suspend fun <T> fetchAllPages(query: PostgrestQuery, map: (JSONObject) -> T): List<T> {
        val pageSize = 1000
        fun pageQuery(offset: Int, countExact: Boolean) =
            query.copy(limit = pageSize, offset = offset, countExact = countExact)

        val (firstPage, total) = fetchWithCount(pageQuery(0, countExact = true), map)
        if (firstPage.size < pageSize) return firstPage

        val all = ArrayList(firstPage)
        var lastPageCount = firstPage.size
        var nextOffset = pageSize
        if (total != null && total > pageSize) {
            val offsets = (pageSize until total step pageSize).toList()
            val bodies = fetchPageBodiesConcurrently(offsets) { offset ->
                pageQuery(offset, countExact = false)
            }
            for (body in bodies) {
                val rows = decodeRows(body, query.table).map(map)
                all += rows
                lastPageCount = rows.size
            }
            nextOffset = offsets.last() + pageSize
        }
        while (lastPageCount == pageSize) {
            val rows = fetch(pageQuery(nextOffset, countExact = false), map)
            all += rows
            lastPageCount = rows.size
            nextOffset += pageSize
        }
        return all
    }

    private suspend fun fetchPageBodiesConcurrently(
        offsets: List<Int>,
        pageQuery: (Int) -> PostgrestQuery,
    ): List<String> = coroutineScope {
        val maxConcurrent = 4
        val bodies = HashMap<Int, String>()
        var index = 0
        while (index < offsets.size) {
            val chunk = offsets.subList(index, minOf(index + maxConcurrent, offsets.size))
            val deferred = chunk.map { offset ->
                async { offset to fetchData(pageQuery(offset)).body }
            }
            for (d in deferred) {
                val (offset, body) = d.await()
                bodies[offset] = body
            }
            index += chunk.size
        }
        offsets.map { bodies.getValue(it) }
    }

    /**
     * Insert rows, returning the inserted rows
     * (`Prefer: return=representation`). RLS decides who may insert
     * what — e.g. transactions only as manual/csv + provisional.
     */
    suspend fun insert(
        table: String,
        rows: List<JSONObject>,
        returningColumns: String = "id",
    ): List<JSONObject> {
        val token = tokenProvider()
        val url = buildUrl(
            "${config.restBaseUrl}/$table",
            listOf("select" to returningColumns),
        )
        val body = JSONArray().also { arr -> for (row in rows) arr.put(row) }.toString()
        val response = transport.send(
            HttpRequest(
                method = "POST",
                url = url,
                headers = mapOf(
                    "Content-Type" to "application/json",
                    "Accept" to "application/json",
                    "apikey" to config.anonKey,
                    "Authorization" to "Bearer $token",
                    "Prefer" to "return=representation",
                ),
                body = body,
            ),
        )
        if (!response.isSuccess) {
            throw StageException.fromHttpResponse(response.status, response.body)
        }
        return try {
            JSONArray(response.body).objects()
        } catch (_: Exception) {
            throw StageException.DecodingError("Could not read the saved rows.")
        }
    }

    suspend fun delete(table: String, filters: List<PostgrestFilter>) {
        val token = tokenProvider()
        val url = buildUrl(
            "${config.restBaseUrl}/$table",
            filters.map { it.queryItem() },
        )
        val response = transport.send(
            HttpRequest(
                method = "DELETE",
                url = url,
                headers = mapOf(
                    "apikey" to config.anonKey,
                    "Authorization" to "Bearer $token",
                    "Prefer" to "return=minimal",
                ),
            ),
        )
        if (!response.isSuccess) {
            throw StageException.fromHttpResponse(response.status, response.body)
        }
    }

    // MARK: Household & membership

    /**
     * The signed-in user's own membership row. A read failure is
     * surfaced, never silently treated as "no household".
     */
    suspend fun loadMembership(userId: String): HouseholdMembership? = fetchOne(
        PostgrestQuery(
            table = "household_members",
            columns = "household_id,role",
            filters = listOf(PostgrestFilter.Equal("user_id", userId)),
            limit = 1,
        ),
        HouseholdMembership::fromJson,
    )

    suspend fun adminMemberships(userId: String): List<HouseholdMembership> = fetch(
        PostgrestQuery(
            table = "household_members",
            columns = "household_id,role",
            filters = listOf(
                PostgrestFilter.Equal("user_id", userId),
                PostgrestFilter.Equal("role", HouseholdRoles.ADMIN),
            ),
        ),
        HouseholdMembership::fromJson,
    )

    suspend fun household(householdId: String): Household? = fetchOne(
        PostgrestQuery(
            table = "households",
            columns = Household.SELECT_COLUMNS,
            filters = listOf(PostgrestFilter.householdRow(householdId)),
        ),
        Household::fromJson,
    )

    suspend fun householdName(householdId: String): String? = household(householdId)?.name

    suspend fun households(ids: List<String>): List<Household> {
        if (ids.isEmpty()) return emptyList()
        return fetch(
            PostgrestQuery(
                table = "households",
                columns = Household.SELECT_COLUMNS,
                filters = listOf(PostgrestFilter.In("id", ids)),
            ),
            Household::fromJson,
        )
    }

    private suspend fun householdColumn(householdId: String, column: String): JSONObject? =
        fetchOne(
            PostgrestQuery(
                table = "households",
                columns = column,
                filters = listOf(PostgrestFilter.householdRow(householdId)),
            ),
        ) { it }

    /** Custom fund names (fund key → name); missing key = default name. */
    suspend fun householdFundNames(householdId: String): Map<String, String> =
        householdColumn(householdId, "fund_names")?.stringMap("fund_names") ?: emptyMap()

    /**
     * Household name + custom fund names in ONE narrow query
     * (name, fund_names) — the display-names cache's household
     * half, so screens never fetch the full household row or two
     * separate columns just to label things. Null = no row.
     */
    suspend fun householdDisplayInfo(
        householdId: String,
    ): Pair<String?, Map<String, String>>? {
        val row = fetchOne(
            PostgrestQuery(
                table = "households",
                columns = "name,fund_names",
                filters = listOf(PostgrestFilter.householdRow(householdId)),
            ),
        ) { it } ?: return null
        return row.optStringOrNull("name") to row.stringMap("fund_names")
    }

    /** Custom fund icons (fund key → icon name); missing = default. */
    suspend fun householdFundIcons(householdId: String): Map<String, String> =
        householdColumn(householdId, "fund_icons")?.stringMap("fund_icons") ?: emptyMap()

    suspend fun householdFundProminence(householdId: String): Map<String, String> =
        householdColumn(householdId, "fund_prominence")?.stringMap("fund_prominence") ?: emptyMap()

    suspend fun householdFundHidden(householdId: String): Map<String, Boolean> =
        householdColumn(householdId, "fund_hidden")?.boolMap("fund_hidden") ?: emptyMap()

    suspend fun householdWeeklySetAsideCents(householdId: String): Int =
        householdColumn(householdId, "weekly_set_aside_cents")
            ?.intOrNull("weekly_set_aside_cents") ?: 0

    suspend fun householdWeeklySetAsideMode(householdId: String): String? =
        householdColumn(householdId, "weekly_set_aside_mode")
            ?.optStringOrNull("weekly_set_aside_mode")

    /** (destination, fundId) for week-close surplus. */
    suspend fun householdSurplusDestination(householdId: String): Pair<String?, String?> {
        val row = fetchOne(
            PostgrestQuery(
                table = "households",
                columns = "surplus_destination,surplus_destination_fund_id",
                filters = listOf(PostgrestFilter.householdRow(householdId)),
            ),
        ) { it }
        return row?.optStringOrNull("surplus_destination") to
            row?.optStringOrNull("surplus_destination_fund_id")
    }

    suspend fun weekCloseExists(householdId: String, weekStart: String): Boolean = try {
        fetchOne(
            PostgrestQuery(
                table = "week_closes",
                columns = "week_start",
                filters = listOf(
                    PostgrestFilter.householdId(householdId),
                    PostgrestFilter.Equal("week_start", weekStart),
                ),
            ),
        ) { it } != null
    } catch (_: StageException) {
        false
    }

    /** (baseAllowanceCents, allowanceExplicitlySet). */
    suspend fun householdAllowance(householdId: String): Pair<Int?, Boolean> {
        val row = fetchOne(
            PostgrestQuery(
                table = "households",
                columns = "base_allowance_cents,allowance_set_at",
                filters = listOf(PostgrestFilter.householdRow(householdId)),
            ),
        ) { it }
        return row?.intOrNull("base_allowance_cents") to
            (row?.optStringOrNull("allowance_set_at") != null)
    }

    suspend fun householdLargePurchaseThreshold(householdId: String): Int? =
        householdColumn(householdId, "large_purchase_threshold_cents")
            ?.intOrNull("large_purchase_threshold_cents")

    suspend fun autoSyncEnabled(householdId: String): Boolean =
        householdColumn(householdId, "auto_sync_enabled")?.bool("auto_sync_enabled") ?: false

    /** The household owner's join code (owner-only read server-side). */
    suspend fun inviteCode(householdId: String): String? =
        householdColumn(householdId, "invite_code")?.optStringOrNull("invite_code")

    suspend fun householdOwnerId(householdId: String): String? =
        householdColumn(householdId, "owner_id")?.optStringOrNull("owner_id")

    suspend fun fundShortfallCents(householdId: String): Int =
        householdColumn(householdId, "fund_shortfall_cents")
            ?.intOrNull("fund_shortfall_cents") ?: 0

    suspend fun notificationPreferences(
        householdId: String,
        userId: String,
    ): NotificationPreferences? = fetchOne(
        PostgrestQuery(
            table = "notification_preferences",
            columns = NotificationPreferences.SELECT_COLUMNS,
            filters = listOf(
                PostgrestFilter.Equal("household_id", householdId),
                PostgrestFilter.Equal("user_id", userId),
            ),
            limit = 1,
        ),
        NotificationPreferences::fromJson,
    )

    // MARK: Transactions

    suspend fun transactionsPage(
        householdId: String,
        pageSize: Int = 100,
        offset: Int = 0,
        serverFilters: List<PostgrestFilter> = emptyList(),
    ): Page<Transaction> = fetchPage(
        PostgrestQuery(
            table = "transactions",
            columns = Transaction.SELECT_COLUMNS,
            filters = listOf(
                PostgrestFilter.householdId(householdId),
                PostgrestFilter.onOrAfterNov1(),
            ) + serverFilters,
            orders = listOf(
                PostgrestOrder.desc("date"),
                PostgrestOrder.desc("created_at"),
            ),
            offset = offset,
        ),
        pageSize,
        Transaction::fromJson,
    )

    suspend fun trashedTransactions(householdId: String): List<Transaction> = fetchAllPages(
        PostgrestQuery(
            table = "transactions",
            columns = Transaction.SELECT_COLUMNS,
            filters = listOf(
                PostgrestFilter.householdId(householdId),
                PostgrestFilter.onOrAfterNov1(),
                PostgrestFilter.Or(
                    listOf(
                        PostgrestFilter.Equal("excluded", "true"),
                        PostgrestFilter.Equal("state", TransactionStates.EXCLUDED),
                    ),
                ),
            ),
            orders = listOf(PostgrestOrder.desc("date"), PostgrestOrder.desc("created_at")),
        ),
        Transaction::fromJson,
    )

    suspend fun allTransactions(householdId: String, kind: String? = null): List<Transaction> {
        val filters = mutableListOf(
            PostgrestFilter.householdId(householdId),
            PostgrestFilter.onOrAfterNov1(),
        )
        if (kind != null) filters += PostgrestFilter.Equal("kind", kind)
        return fetchAllPages(
            PostgrestQuery(
                table = "transactions",
                columns = Transaction.SELECT_COLUMNS,
                filters = filters,
                orders = listOf(PostgrestOrder.desc("date"), PostgrestOrder.desc("created_at")),
            ),
            Transaction::fromJson,
        )
    }

    suspend fun distinctMerchants(householdId: String): List<String> {
        val rows = fetchAllPages(
            PostgrestQuery(
                table = "transactions",
                columns = "merchant",
                filters = listOf(
                    PostgrestFilter.householdId(householdId),
                    PostgrestFilter.onOrAfterNov1(),
                ),
                orders = listOf(PostgrestOrder.asc("merchant")),
            ),
        ) { it.str("merchant") }
        return rows.distinct()
    }

    suspend fun transactionsInDateRange(
        householdId: String,
        fromDate: String,
        toDate: String,
    ): List<Transaction> = fetchAllPages(
        PostgrestQuery(
            table = "transactions",
            columns = Transaction.SELECT_COLUMNS,
            filters = listOf(
                PostgrestFilter.householdId(householdId),
                PostgrestFilter.onOrAfterNov1(),
                PostgrestFilter.GreaterThanOrEqual("date", fromDate),
                PostgrestFilter.LessThanOrEqual("date", toDate),
            ),
            orders = listOf(PostgrestOrder.desc("date"), PostgrestOrder.desc("created_at")),
        ),
        Transaction::fromJson,
    )

    suspend fun refundsFromDate(householdId: String, fromDate: String): List<Transaction> =
        fetchAllPages(
            PostgrestQuery(
                table = "transactions",
                columns = Transaction.SELECT_COLUMNS,
                filters = listOf(
                    PostgrestFilter.householdId(householdId),
                    PostgrestFilter.Equal("kind", TransactionKinds.REFUND),
                    PostgrestFilter.GreaterThanOrEqual("date", fromDate),
                ),
                orders = listOf(PostgrestOrder.desc("date"), PostgrestOrder.desc("created_at")),
            ),
            Transaction::fromJson,
        )

    suspend fun transactionsForCsvDedupe(householdId: String): List<TransactionDedupeRow> =
        fetchAllPages(
            PostgrestQuery(
                table = "transactions",
                columns = "merchant,amount_cents,date,card_suffix",
                filters = listOf(PostgrestFilter.householdId(householdId)),
                orders = listOf(PostgrestOrder.asc("created_at"), PostgrestOrder.asc("id")),
            ),
            TransactionDedupeRow::fromJson,
        )

    suspend fun hasPossibleDuplicate(
        householdId: String,
        merchant: String,
        amountCents: Int,
        date: String,
    ): Boolean = fetch(
        PostgrestQuery(
            table = "transactions",
            columns = "merchant,amount_cents,date",
            filters = listOf(
                PostgrestFilter.householdId(householdId),
                PostgrestFilter.Equal("merchant", merchant),
                PostgrestFilter.Equal("amount_cents", amountCents.toString()),
                PostgrestFilter.Equal("date", date),
            ),
            limit = 1,
        ),
    ) { it }.isNotEmpty()

    /** (merchant, amountCents, date) of a linked purchase, or null. */
    suspend fun linkedPurchaseSummary(purchaseId: String): Triple<String, Int, String>? {
        val row = fetchOne(
            PostgrestQuery(
                table = "transactions",
                columns = "merchant,amount_cents,date",
                filters = listOf(PostgrestFilter.Equal("id", purchaseId)),
            ),
        ) { it } ?: return null
        return Triple(row.str("merchant"), row.int("amount_cents"), row.str("date"))
    }

    /**
     * Exact transactions by id, chunked so a long id list never
     * becomes an over-long URL. Empty in, empty out, no query —
     * callers that only need the rows a queue references never
     * pull the whole history to find them.
     */
    suspend fun transactionsByIds(
        householdId: String,
        ids: List<String>,
    ): List<Transaction> {
        val distinct = ids.filter { it.isNotBlank() }.distinct()
        if (distinct.isEmpty()) return emptyList()
        val rows = mutableListOf<Transaction>()
        for (chunk in distinct.chunked(100)) {
            rows += fetch(
                PostgrestQuery(
                    table = "transactions",
                    columns = Transaction.SELECT_COLUMNS,
                    filters = listOf(
                        PostgrestFilter.householdId(householdId),
                        PostgrestFilter.In("id", chunk),
                    ),
                ),
                Transaction::fromJson,
            )
        }
        return rows
    }

    /**
     * Purchase candidates a refund could link to. Returns the iOS
     * column subset — fields outside it parse as defaults.
     *
     * One paginated page only ([limit]/[offset]); eligibility is
     * the server query's: charge/fund/charity/expense, positive
     * amount, on/before the refund, never Trash/reversed.
     * [searchText] (already sanitized by the picker) searches the
     * WHOLE eligible history by merchant, amount, or date and
     * overrides [merchantStem]/[amountCents]; with none of them
     * set this is browse-all, newest first.
     */
    suspend fun refundLinkCandidates(
        householdId: String,
        refundDate: String,
        merchantStem: String?,
        amountCents: Int? = null,
        limit: Int = 20,
        offset: Int = 0,
        searchText: String? = null,
        searchAmountCents: List<Int> = emptyList(),
        searchDate: String? = null,
    ): List<Transaction> {
        val filters = mutableListOf(
            PostgrestFilter.householdId(householdId),
            PostgrestFilter.In(
                "kind",
                listOf(
                    TransactionKinds.CHARGE,
                    TransactionKinds.FUND_CHARGE,
                    TransactionKinds.CHARITY,
                    TransactionKinds.EXPENSE,
                ),
            ),
            PostgrestFilter.LessThanOrEqual("date", refundDate),
            PostgrestFilter.GreaterThan("amount_cents", "0"),
            PostgrestFilter.NotEqual("excluded", "true"),
            PostgrestFilter.NotEqual("state", TransactionStates.EXCLUDED),
            PostgrestFilter.NotEqual("state", TransactionStates.REVERSED),
        )
        if (!searchText.isNullOrEmpty()) {
            val operands = mutableListOf<PostgrestFilter>(
                PostgrestFilter.ILike("merchant", "%$searchText%"),
            )
            // One eq per amount: an in.(…) list's commas would
            // fight the or=(…) operand separators.
            for (cents in searchAmountCents) {
                operands += PostgrestFilter.Equal(
                    "amount_cents",
                    cents.toString(),
                )
            }
            if (!searchDate.isNullOrEmpty()) {
                operands += PostgrestFilter.Equal("date", searchDate)
            }
            filters += PostgrestFilter.Or(operands)
        } else {
            if (!merchantStem.isNullOrEmpty()) {
                filters += PostgrestFilter.ILike("merchant", "%$merchantStem%")
            }
            if (amountCents != null) {
                filters += PostgrestFilter.Equal(
                    "amount_cents",
                    amountCents.toString(),
                )
            }
        }
        return fetch(
            PostgrestQuery(
                table = "transactions",
                columns = "id,household_id,date,merchant,amount_cents,card_suffix,source," +
                    "state,kind,fund_allocation_cents,excluded,exclude_reason,late," +
                    "dedupe_hash,created_at",
                filters = filters,
                orders = listOf(PostgrestOrder.desc("date"), PostgrestOrder.desc("id")),
                limit = limit,
                offset = offset,
            ),
            Transaction::fromJson,
        )
    }

    suspend fun refundRows(householdId: String): List<Transaction> = fetch(
        PostgrestQuery(
            table = "transactions",
            columns = Transaction.SELECT_COLUMNS,
            filters = listOf(
                PostgrestFilter.householdId(householdId),
                PostgrestFilter.Equal("kind", TransactionKinds.REFUND),
                PostgrestFilter.onOrAfterNov1(),
            ),
            orders = listOf(PostgrestOrder.desc("date"), PostgrestOrder.desc("id")),
        ),
        Transaction::fromJson,
    )

    suspend fun purchaseRowsForRefundReview(householdId: String): List<Transaction> = fetch(
        PostgrestQuery(
            table = "transactions",
            columns = Transaction.SELECT_COLUMNS,
            filters = listOf(
                PostgrestFilter.householdId(householdId),
                PostgrestFilter.In(
                    "kind",
                    listOf(
                        TransactionKinds.CHARGE,
                        TransactionKinds.FUND_CHARGE,
                        TransactionKinds.CHARITY,
                        TransactionKinds.EXPENSE,
                    ),
                ),
                PostgrestFilter.onOrAfterNov1(),
            ),
            orders = listOf(PostgrestOrder.desc("date"), PostgrestOrder.desc("id")),
        ),
        Transaction::fromJson,
    )

    /** (purchaseId, refundAmountCents) for every linked refund. */
    suspend fun linkedRefundAmounts(householdId: String): List<Pair<String, Int>> {
        val rows = fetch(
            PostgrestQuery(
                table = "transactions",
                columns = "original_purchase_id,amount_cents",
                filters = listOf(
                    PostgrestFilter.householdId(householdId),
                    PostgrestFilter.Equal("kind", TransactionKinds.REFUND),
                ),
            ),
        ) { it }
        return rows.mapNotNull { row ->
            row.optStringOrNull("original_purchase_id")?.let { it to row.int("amount_cents") }
        }
    }

    suspend fun insertTransactions(rows: List<ManualTransactionInsert>): List<String> =
        insert("transactions", rows.map { it.toJson() }).map { it.str("id") }

    suspend fun insertCsvTransactions(rows: List<CsvTransactionInsert>): List<String> =
        insert("transactions", rows.map { it.toJson() }).map { it.str("id") }

    // MARK: Funds

    suspend fun fundRequests(householdId: String): List<FundRequest> = fetch(
        PostgrestQuery(
            table = "fund_requests",
            columns = FundRequest.SELECT_COLUMNS,
            filters = listOf(PostgrestFilter.householdId(householdId)),
            orders = listOf(PostgrestOrder.desc("created_at")),
            limit = 50,
        ),
        FundRequest::fromJson,
    )

    suspend fun createFundRequest(
        householdId: String,
        requestedBy: String,
        amountCents: Int,
        note: String,
        transactionId: String?,
    ): String {
        val inserted = insert(
            table = "fund_requests",
            rows = listOf(
                jsonBody(
                    "household_id" to householdId,
                    "requested_by" to requestedBy,
                    "amount_cents" to amountCents,
                    "note" to note,
                    "status" to "pending",
                    "transaction_id" to transactionId,
                ),
            ),
        )
        return inserted.firstOrNull()?.optStringOrNull("id")
            ?: throw StageException.DecodingError("Could not read the saved fund request.")
    }

    suspend fun eventFunds(householdId: String): List<EventFund> = fetch(
        PostgrestQuery(
            table = "event_funds",
            columns = EventFund.SELECT_COLUMNS,
            filters = listOf(PostgrestFilter.householdId(householdId)),
            orders = listOf(PostgrestOrder.desc("created_at")),
        ),
        EventFund::fromJson,
    )

    suspend fun eventFundTransactions(fundId: String): List<Transaction> = fetchAllPages(
        PostgrestQuery(
            table = "transactions",
            columns = Transaction.SELECT_COLUMNS,
            filters = listOf(PostgrestFilter.Equal("event_fund_id", fundId)),
            orders = listOf(PostgrestOrder.desc("date"), PostgrestOrder.desc("created_at")),
        ),
        Transaction::fromJson,
    )

    suspend fun setAsideWeekSnapshots(householdId: String): List<SetAsideWeekSnapshot> = fetch(
        PostgrestQuery(
            table = "set_aside_week_snapshots",
            columns = "household_id,week_start,set_aside_cents,mode",
            filters = listOf(PostgrestFilter.householdId(householdId)),
        ),
        SetAsideWeekSnapshot::fromJson,
    )

    suspend fun fundLedger(householdId: String): List<FundLedgerEntry> = fetchAllPages(
        PostgrestQuery(
            table = "fund_ledger",
            columns = "id,household_id,kind,amount_cents,week_start,request_id,note," +
                "created_by,created_at",
            filters = listOf(PostgrestFilter.householdId(householdId)),
            orders = listOf(PostgrestOrder.desc("created_at"), PostgrestOrder.desc("id")),
        ),
        FundLedgerEntry::fromJson,
    )

    suspend fun surplusReleases(householdId: String): List<SurplusRelease> = fetch(
        PostgrestQuery(
            table = "surplus_releases",
            columns = "id,household_id,week_start,surplus_cents,release_date,status," +
                "released_cents,created_at,closed_at",
            filters = listOf(PostgrestFilter.householdId(householdId)),
        ),
        SurplusRelease::fromJson,
    )

    suspend fun surplusReleasesForHistory(householdId: String): List<SurplusRelease> = fetch(
        PostgrestQuery(
            table = "surplus_releases",
            columns = "household_id,week_start,surplus_cents,release_date,status,released_cents",
            filters = listOf(PostgrestFilter.householdId(householdId)),
        ),
        SurplusRelease::fromJson,
    )

    suspend fun fundTopups(householdId: String): List<FundTopup> = fetchAllPages(
        PostgrestQuery(
            table = "fund_topups",
            columns = "id,household_id,client_key,amount_cents,shortfall_covered_cents," +
                "fund_added_cents,shortfall_after_cents,note,created_by,created_at,status",
            filters = listOf(PostgrestFilter.householdId(householdId)),
            orders = listOf(PostgrestOrder.desc("created_at"), PostgrestOrder.desc("id")),
        ),
        FundTopup::fromJson,
    )

    suspend fun savingsLedger(householdId: String): List<SavingsLedgerEntry> = fetchAllPages(
        PostgrestQuery(
            table = "savings_ledger",
            columns = SavingsLedgerEntry.SELECT_COLUMNS,
            filters = listOf(PostgrestFilter.householdId(householdId)),
            orders = listOf(PostgrestOrder.desc("created_at"), PostgrestOrder.desc("id")),
        ),
        SavingsLedgerEntry::fromJson,
    )

    suspend fun weeklyBudgetTopups(
        householdId: String,
        weekStart: String,
    ): List<WeeklyBudgetTopup> = fetch(
        PostgrestQuery(
            table = "weekly_budget_topups",
            columns = "id,household_id,week_start,amount_cents,created_by,created_at",
            filters = listOf(
                PostgrestFilter.householdId(householdId),
                PostgrestFilter.Equal("week_start", weekStart),
            ),
            orders = listOf(PostgrestOrder.asc("created_at")),
        ),
        WeeklyBudgetTopup::fromJson,
    )

    suspend fun weekCloses(householdId: String): List<WeekClose> = fetch(
        PostgrestQuery(
            table = "week_closes",
            columns = "household_id,week_start,surplus_cents,outgoing_debt_cents",
            filters = listOf(PostgrestFilter.householdId(householdId)),
        ),
        WeekClose::fromJson,
    )

    // MARK: Charity & debt

    suspend fun activeCharityIncome(householdId: String): List<CharityIncome> = fetchAllPages(
        PostgrestQuery(
            table = "charity_income",
            columns = CharityIncome.SELECT_COLUMNS,
            filters = listOf(
                PostgrestFilter.householdId(householdId),
                PostgrestFilter.Equal("status", "active"),
            ),
            orders = listOf(PostgrestOrder.asc("created_at"), PostgrestOrder.asc("id")),
        ),
        CharityIncome::fromJson,
    )

    suspend fun charityIncomeHistory(householdId: String): List<CharityIncome> = fetchAllPages(
        PostgrestQuery(
            table = "charity_income",
            columns = CharityIncome.SELECT_COLUMNS,
            filters = listOf(PostgrestFilter.householdId(householdId)),
            orders = listOf(PostgrestOrder.desc("income_date"), PostgrestOrder.desc("id")),
        ),
        CharityIncome::fromJson,
    )

    suspend fun charityCashGifts(householdId: String): List<CharityCashGift> = fetch(
        PostgrestQuery(
            table = "charity_cash_gifts",
            columns = "id,household_id,amount_cents,gift_date,note,status,created_by,created_at",
            filters = listOf(
                PostgrestFilter.householdId(householdId),
                PostgrestFilter.Equal("status", "active"),
            ),
            orders = listOf(PostgrestOrder.desc("gift_date")),
            limit = 50,
        ),
        CharityCashGift::fromJson,
    )

    suspend fun charitySettings(householdId: String): CharitySettings? = fetchOne(
        PostgrestQuery(
            table = "charity_settings",
            columns = "household_id,default_rate_bp,updated_at",
            filters = listOf(PostgrestFilter.householdId(householdId)),
        ),
        CharitySettings::fromJson,
    )

    suspend fun debtSettings(householdId: String): DebtRule? = fetchOne(
        PostgrestQuery(
            table = "debt_settings",
            columns = "household_id,mode,percent_bp,fixed_cents",
            filters = listOf(PostgrestFilter.householdId(householdId)),
        ),
        DebtRule::fromJson,
    )

    private suspend fun charityGiftAmounts(householdId: String, state: String): List<Int> =
        fetchAllPages(
            PostgrestQuery(
                table = "transactions",
                columns = "amount_cents",
                filters = listOf(
                    PostgrestFilter.householdId(householdId),
                    PostgrestFilter.Equal("kind", TransactionKinds.CHARITY),
                    PostgrestFilter.Equal("state", state),
                    PostgrestFilter.Equal("excluded", "false"),
                    PostgrestFilter.onOrAfterNov1(),
                ),
                orders = listOf(PostgrestOrder.asc("created_at"), PostgrestOrder.asc("id")),
            ),
        ) { it.int("amount_cents") }

    suspend fun verifiedCharityGiftAmounts(householdId: String): List<Int> =
        charityGiftAmounts(householdId, TransactionStates.VERIFIED)

    suspend fun provisionalCharityGiftAmounts(householdId: String): List<Int> =
        charityGiftAmounts(householdId, TransactionStates.PROVISIONAL)

    suspend fun debtPayments(householdId: String): List<DebtPayment> = fetchAllPages(
        PostgrestQuery(
            table = "debt_payments",
            columns = "id,household_id,amount_cents,source,week_start,note,created_at",
            filters = listOf(PostgrestFilter.householdId(householdId)),
            orders = listOf(PostgrestOrder.desc("created_at"), PostgrestOrder.desc("id")),
        ),
        DebtPayment::fromJson,
    )

    suspend fun debtAdjustments(householdId: String): List<DebtAdjustment> = fetchAllPages(
        PostgrestQuery(
            table = "debt_adjustments",
            columns = "id,household_id,amount_cents,balance_after_cents,kind,week_start," +
                "note,created_at",
            filters = listOf(PostgrestFilter.householdId(householdId)),
            orders = listOf(PostgrestOrder.desc("created_at"), PostgrestOrder.desc("id")),
        ),
        DebtAdjustment::fromJson,
    )

    // MARK: Review queues

    suspend fun pendingDuplicateCandidates(householdId: String): List<DuplicateCandidate> =
        fetch(
            PostgrestQuery(
                table = "duplicate_candidates",
                columns = "id,household_id,canonical_transaction_id,duplicate_transaction_id," +
                    "reason,merchant_a,merchant_b,status,created_at",
                filters = listOf(
                    PostgrestFilter.householdId(householdId),
                    PostgrestFilter.Equal("status", "pending"),
                ),
                orders = listOf(PostgrestOrder.desc("created_at")),
            ),
            DuplicateCandidate::fromJson,
        )

    suspend fun resolvedDuplicateCandidates(householdId: String): List<DuplicateCandidate> =
        fetch(
            PostgrestQuery(
                table = "duplicate_candidates",
                columns = "id,household_id,canonical_transaction_id,duplicate_transaction_id," +
                    "reason,merchant_a,merchant_b,status,created_at,resolved_at",
                filters = listOf(
                    PostgrestFilter.householdId(householdId),
                    PostgrestFilter.NotEqual("status", "pending"),
                ),
                orders = listOf(
                    PostgrestOrder.desc("resolved_at"),
                    PostgrestOrder.desc("created_at"),
                ),
            ),
            DuplicateCandidate::fromJson,
        )

    suspend fun resolvedMerchantRuleConflicts(householdId: String): List<MerchantRuleConflict> =
        fetch(
            PostgrestQuery(
                table = "merchant_rule_conflicts",
                columns = "id,household_id,rule_a_id,rule_b_id,reason,status,created_at,resolved_at",
                filters = listOf(
                    PostgrestFilter.householdId(householdId),
                    PostgrestFilter.NotEqual("status", "pending"),
                ),
                orders = listOf(
                    PostgrestOrder.desc("resolved_at"),
                    PostgrestOrder.desc("created_at"),
                ),
            ),
            MerchantRuleConflict::fromJson,
        )

    suspend fun pendingP2PReviewItems(householdId: String): List<P2PReviewItem> = fetch(
        PostgrestQuery(
            table = "p2p_review_items",
            columns = P2PReviewItem.SELECT_COLUMNS,
            filters = listOf(
                PostgrestFilter.householdId(householdId),
                PostgrestFilter.Equal("status", "pending"),
            ),
            orders = listOf(PostgrestOrder.asc("created_at")),
        ),
        P2PReviewItem::fromJson,
    )

    suspend fun resolvedP2PReviewItems(householdId: String): List<P2PReviewItem> = fetch(
        PostgrestQuery(
            table = "p2p_review_items",
            columns = P2PReviewItem.SELECT_COLUMNS,
            filters = listOf(
                PostgrestFilter.householdId(householdId),
                PostgrestFilter.Equal("status", "resolved"),
            ),
            orders = listOf(PostgrestOrder.desc("resolved_at"), PostgrestOrder.desc("created_at")),
        ),
        P2PReviewItem::fromJson,
    )

    suspend fun splitAllocations(householdId: String): List<SplitAllocation> = fetchAllPages(
        PostgrestQuery(
            table = "split_allocations",
            columns = SplitAllocation.SELECT_COLUMNS,
            filters = listOf(PostgrestFilter.householdId(householdId)),
            orders = listOf(PostgrestOrder.asc("created_at"), PostgrestOrder.asc("sort_order")),
        ),
        SplitAllocation::fromJson,
    )

    suspend fun pendingSplitRefundReviewItems(
        householdId: String,
    ): List<SplitRefundReviewItem> = fetch(
        PostgrestQuery(
            table = "split_refund_review_items",
            columns = SplitRefundReviewItem.SELECT_COLUMNS,
            filters = listOf(
                PostgrestFilter.householdId(householdId),
                PostgrestFilter.Equal("status", "pending"),
            ),
            orders = listOf(PostgrestOrder.asc("created_at")),
        ),
        SplitRefundReviewItem::fromJson,
    )

    suspend fun decidedSplitRefundReviewItems(
        householdId: String,
    ): List<SplitRefundReviewItem> = fetch(
        PostgrestQuery(
            table = "split_refund_review_items",
            columns = SplitRefundReviewItem.SELECT_COLUMNS,
            filters = listOf(
                PostgrestFilter.householdId(householdId),
                PostgrestFilter.Equal("status", "decided"),
            ),
            orders = listOf(PostgrestOrder.desc("decided_at"), PostgrestOrder.desc("created_at")),
        ),
        SplitRefundReviewItem::fromJson,
    )

    suspend fun refundDestinationDecisions(
        householdId: String,
    ): List<RefundDestinationDecision> = fetch(
        PostgrestQuery(
            table = "refund_destination_decisions",
            columns = "id,household_id,refund_id,destination,fund_id,decided_by,decided_at",
            filters = listOf(PostgrestFilter.householdId(householdId)),
            orders = listOf(PostgrestOrder.desc("decided_at")),
        ),
        RefundDestinationDecision::fromJson,
    )

    suspend fun refundLinkDismissals(householdId: String): List<RefundLinkDismissal> = fetch(
        PostgrestQuery(
            table = "refund_link_dismissals",
            columns = "household_id,refund_id,purchase_id",
            filters = listOf(PostgrestFilter.householdId(householdId)),
        ),
        RefundLinkDismissal::fromJson,
    )

    suspend fun heldRefunds(householdId: String): List<HeldRefund> = fetch(
        PostgrestQuery(
            table = "held_refunds",
            columns = "id,household_id,refund_transaction_id,held_cents,status," +
                "resolution_note,created_at",
            filters = listOf(PostgrestFilter.householdId(householdId)),
            orders = listOf(PostgrestOrder.desc("created_at")),
            limit = 100,
        ),
        HeldRefund::fromJson,
    )

    // MARK: Notices

    suspend fun lateChargeNotices(householdId: String): List<LateChargeNotice> = fetch(
        PostgrestQuery(
            table = "late_charge_notices",
            columns = LateChargeNotice.SELECT_COLUMNS,
            filters = listOf(
                PostgrestFilter.householdId(householdId),
                PostgrestFilter.IsNull("dismissed_at", true),
            ),
            orders = listOf(PostgrestOrder.desc("created_at")),
            limit = 10,
        ),
        LateChargeNotice::fromJson,
    )

    suspend fun surplusNotices(householdId: String): List<SurplusNotice> = fetch(
        PostgrestQuery(
            table = "surplus_notices",
            columns = SurplusNotice.SELECT_COLUMNS,
            filters = listOf(PostgrestFilter.householdId(householdId)),
            orders = listOf(PostgrestOrder.desc("created_at")),
        ),
        SurplusNotice::fromJson,
    )

    suspend fun undismissedSurplusNotices(householdId: String): List<SurplusNotice> = fetch(
        PostgrestQuery(
            table = "surplus_notices",
            columns = SurplusNotice.SELECT_COLUMNS,
            filters = listOf(
                PostgrestFilter.householdId(householdId),
                PostgrestFilter.IsNull("dismissed_at", true),
            ),
            orders = listOf(PostgrestOrder.desc("created_at")),
            limit = 10,
        ),
        SurplusNotice::fromJson,
    )

    suspend fun moneyMoveNotices(householdId: String): List<MoneyMoveNotice> = fetch(
        PostgrestQuery(
            table = "money_move_notices",
            columns = MoneyMoveNotice.SELECT_COLUMNS,
            filters = listOf(
                PostgrestFilter.householdId(householdId),
                PostgrestFilter.IsNull("dismissed_at", true),
            ),
            orders = listOf(PostgrestOrder.desc("week_start"), PostgrestOrder.desc("created_at")),
            limit = 50,
        ),
        MoneyMoveNotice::fromJson,
    )

    suspend fun restorationEntries(householdId: String): List<RestorationEntry> = fetch(
        PostgrestQuery(
            table = "restoration_entries",
            columns = "household_id,week_start,refund_transaction_id,restored_surplus_cents," +
                "debt_reduction_cents,fund_credit_cents,created_at",
            filters = listOf(PostgrestFilter.householdId(householdId)),
            orders = listOf(PostgrestOrder.desc("created_at")),
            limit = 100,
        ),
        RestorationEntry::fromJson,
    )

    // MARK: Merchants, expenses, calculator

    suspend fun merchantAliases(householdId: String): List<MerchantAlias> = fetch(
        PostgrestQuery(
            table = "merchant_aliases",
            columns = "household_id,name_a,name_b",
            filters = listOf(PostgrestFilter.householdId(householdId)),
        ),
        MerchantAlias::fromJson,
    )

    suspend fun merchantSeparations(householdId: String): List<MerchantSeparation> = fetch(
        PostgrestQuery(
            table = "merchant_separations",
            columns = "household_id,name_a,name_b,decided_at",
            filters = listOf(PostgrestFilter.householdId(householdId)),
        ),
        MerchantSeparation::fromJson,
    )

    suspend fun merchantRules(householdId: String): List<MerchantRule> = try {
        fetch(
            PostgrestQuery(
                table = "merchant_rules",
                columns = "id,household_id,pattern_text,match_type,display_name,fixed_kind," +
                    "p2p_method,scope_suffixes,icon_domain,created_at,source_merchant",
                filters = listOf(PostgrestFilter.householdId(householdId)),
                orders = listOf(PostgrestOrder.asc("display_name")),
            ),
            MerchantRule::fromJson,
        )
    } catch (_: StageException) {
        // Older schema without scope_suffixes/icon_domain columns.
        fetch(
            PostgrestQuery(
                table = "merchant_rules",
                columns = "id,household_id,pattern_text,match_type,display_name,fixed_kind," +
                    "p2p_method,created_at,source_merchant",
                filters = listOf(PostgrestFilter.householdId(householdId)),
                orders = listOf(PostgrestOrder.asc("display_name")),
            ),
            MerchantRule::fromJson,
        )
    }

    suspend fun curatedMerchantDomains(): List<CuratedMerchantDomain> = fetch(
        PostgrestQuery(
            table = "curated_merchant_domains",
            columns = "keyword,domain",
            orders = listOf(PostgrestOrder.asc("keyword")),
        ),
        CuratedMerchantDomain::fromJson,
    )

    suspend fun foundMerchantDomainLookups(): List<FoundMerchantDomainLookup> = fetch(
        PostgrestQuery(
            table = "merchant_domain_lookups",
            columns = "merchant_key,domain",
            filters = listOf(PostgrestFilter.Equal("status", "found")),
        ),
        FoundMerchantDomainLookup::fromJson,
    )

    suspend fun cardSuffixesForMerchant(
        householdId: String,
        merchantNames: List<String>,
    ): List<String> {
        if (merchantNames.isEmpty()) return emptyList()
        val rows = fetchAllPages(
            PostgrestQuery(
                table = "transactions",
                columns = "card_suffix",
                filters = listOf(
                    PostgrestFilter.householdId(householdId),
                    PostgrestFilter.onOrAfterNov1(),
                    PostgrestFilter.Or(
                        merchantNames.map { PostgrestFilter.Equal("merchant", it) },
                    ),
                ),
                orders = listOf(PostgrestOrder.asc("card_suffix")),
            ),
        ) { it.str("card_suffix") }
        return rows.distinct()
    }

    suspend fun recurringExpenses(householdId: String): List<RecurringExpense> = fetch(
        PostgrestQuery(
            table = "recurring_expenses",
            columns = RecurringExpense.SELECT_COLUMNS,
            filters = listOf(PostgrestFilter.householdId(householdId)),
            orders = listOf(PostgrestOrder.asc("name")),
        ),
        RecurringExpense::fromJson,
    )

    suspend fun calculatorIncome(householdId: String): List<CalculatorIncomeRow> = fetch(
        PostgrestQuery(
            table = "calculator_income",
            columns = CalculatorIncomeRow.SELECT_COLUMNS,
            filters = listOf(PostgrestFilter.householdId(householdId)),
            orders = listOf(PostgrestOrder.asc("created_at"), PostgrestOrder.asc("id")),
        ),
        CalculatorIncomeRow::fromJson,
    )

    suspend fun insertCalculatorIncome(
        householdId: String,
        name: String,
        amountCents: Int,
        frequency: String,
    ): CalculatorIncomeRow {
        val inserted = insert(
            table = "calculator_income",
            rows = listOf(
                jsonBody(
                    "household_id" to householdId,
                    "name" to name,
                    "amount_cents" to amountCents,
                    "frequency" to frequency,
                ),
            ),
            returningColumns = CalculatorIncomeRow.SELECT_COLUMNS,
        )
        return inserted.firstOrNull()?.let(CalculatorIncomeRow::fromJson)
            ?: throw StageException.DecodingError("Could not read the saved income.")
    }

    suspend fun deleteCalculatorIncome(id: String) {
        delete("calculator_income", listOf(PostgrestFilter.Equal("id", id)))
    }

    // MARK: Bank & email connections

    suspend fun plaidItems(householdId: String): List<PlaidItemPublic> = fetch(
        PostgrestQuery(
            table = "plaid_items_public",
            columns = PlaidItemPublic.SELECT_COLUMNS,
            filters = listOf(PostgrestFilter.householdId(householdId)),
            orders = listOf(PostgrestOrder.desc("created_at")),
        ),
        PlaidItemPublic::fromJson,
    )

    suspend fun activePlaidItems(householdId: String): List<PlaidItemPublic> = fetch(
        PostgrestQuery(
            table = "plaid_items_public",
            columns = PlaidItemPublic.SELECT_COLUMNS,
            filters = listOf(
                PostgrestFilter.householdId(householdId),
                PostgrestFilter.Equal("status", "active"),
            ),
        ),
        PlaidItemPublic::fromJson,
    )

    suspend fun plaidAccounts(itemIds: List<String>): List<PlaidAccount> {
        if (itemIds.isEmpty()) return emptyList()
        return fetch(
            PostgrestQuery(
                table = "plaid_accounts",
                columns = PlaidAccount.SELECT_COLUMNS,
                filters = listOf(PostgrestFilter.In("plaid_item_id", itemIds)),
            ),
            PlaidAccount::fromJson,
        )
    }

    suspend fun accountNicknames(householdId: String): List<AccountNickname> = fetch(
        PostgrestQuery(
            table = "account_nicknames",
            columns = "household_id,plaid_item_id,plaid_account_id,card_suffix,nickname",
            filters = listOf(PostgrestFilter.householdId(householdId)),
        ),
        AccountNickname::fromJson,
    )

    /** (plaidItemId, institutionName) pairs. */
    suspend fun plaidItemInstitutions(householdId: String): List<Pair<String, String?>> =
        fetch(
            PostgrestQuery(
                table = "plaid_items_public",
                columns = "plaid_item_id,institution_name",
                filters = listOf(PostgrestFilter.householdId(householdId)),
            ),
        ) { it.str("plaid_item_id") to it.optStringOrNull("institution_name") }

    /** (plaidItemId, mask) pairs. */
    suspend fun plaidAccountMasks(itemIds: List<String>): List<Pair<String, String?>> {
        if (itemIds.isEmpty()) return emptyList()
        return fetch(
            PostgrestQuery(
                table = "plaid_accounts",
                columns = "plaid_item_id,mask",
                filters = listOf(PostgrestFilter.In("plaid_item_id", itemIds)),
            ),
        ) { it.str("plaid_item_id") to it.optStringOrNull("mask") }
    }

    suspend fun emailConnections(householdId: String): List<EmailConnectionPublic> = fetch(
        PostgrestQuery(
            table = "email_connections_public",
            columns = EmailConnectionPublic.SELECT_COLUMNS,
            filters = listOf(PostgrestFilter.householdId(householdId)),
        ),
        EmailConnectionPublic::fromJson,
    )

    suspend fun hasPendingWebhookEvent(itemIds: List<String>): Boolean {
        if (itemIds.isEmpty()) return false
        return fetch(
            PostgrestQuery(
                table = "webhook_events",
                columns = "id,webhook_code,processed",
                filters = listOf(
                    PostgrestFilter.In("plaid_item_id", itemIds),
                    PostgrestFilter.Equal("processed", "false"),
                ),
                limit = 1,
            ),
        ) { it }.isNotEmpty()
    }

    // MARK: Audit

    /** (rows, exactTotal) newest first, optionally date-bounded. */
    suspend fun auditLogPage(
        householdId: String,
        limit: Int,
        fromDate: String? = null,
        toDate: String? = null,
    ): Pair<List<AuditLogEntry>, Int?> {
        val filters = mutableListOf<PostgrestFilter>(PostgrestFilter.householdId(householdId))
        if (fromDate != null) filters += PostgrestFilter.GreaterThanOrEqual("created_at", fromDate)
        if (toDate != null) filters += PostgrestFilter.LessThanOrEqual("created_at", toDate)
        return fetchWithCount(
            PostgrestQuery(
                table = "audit_log",
                columns = AuditLogEntry.SELECT_COLUMNS,
                filters = filters,
                orders = listOf(PostgrestOrder.desc("created_at"), PostgrestOrder.desc("id")),
                limit = limit,
                countExact = true,
            ),
            AuditLogEntry::fromJson,
        )
    }

    suspend fun appendAudit(entry: JSONObject) {
        insert("audit_log", listOf(entry))
    }
}
