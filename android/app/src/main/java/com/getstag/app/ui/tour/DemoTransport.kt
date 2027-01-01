package com.getstag.app.ui.tour

import com.getstag.app.data.AuthSession
import com.getstag.app.data.AuthUser
import com.getstag.app.data.HttpRequest
import com.getstag.app.data.HttpResponse
import com.getstag.app.data.HttpTransport
import com.getstag.app.data.InMemorySessionStore
import com.getstag.app.data.SupabaseClient
import org.json.JSONArray
import org.json.JSONObject
import java.net.URLDecoder
import java.time.DayOfWeek
import java.time.LocalDate
import java.time.temporal.TemporalAdjusters

// Demo transport for the walkthrough: the REAL screens
// (Home/Transactions/Review/Funds/Settings) run unchanged against
// this in-memory transport, so the tour can never depict a screen,
// control, or number the Android app does not actually have. No
// network, no real household read or written: every request is
// answered from the seeded rows below, and writes (the demo is not
// tappable, so there should be none) are acknowledged and dropped.

object DemoHouseholdIds {
    const val HOUSEHOLD_ID = "demo-household"
    const val USER_ID = "demo-user"
    const val SPOUSE_ID = "demo-spouse"
    const val EVENT_FUND_ID = "demo-event-fund"
}

/** A SupabaseClient wired only to the demo transport. */
fun demoClient(): SupabaseClient {
    val session = AuthSession(
        accessToken = "demo-token",
        refreshToken = "demo-refresh",
        expiresAtMillis = System.currentTimeMillis() + 24 * 60 * 60 * 1000L,
        user = AuthUser(
            id = DemoHouseholdIds.USER_ID,
            email = "demo@example.com",
            userMetadata = mapOf("full_name" to DemoHousehold.USER_NAME),
        ),
    )
    return SupabaseClient(
        store = InMemorySessionStore(session),
        transport = DemoTransport(),
    )
}

class DemoTransport : HttpTransport {
    // Anchor "today" so seeded dates are always recent and never
    // before the app's Nov 1, 2026 floor.
    private val today: LocalDate =
        maxOf(LocalDate.now(), LocalDate.of(2026, 12, 20))
    private val weekStart: LocalDate =
        today.with(TemporalAdjusters.previousOrSame(DayOfWeek.SUNDAY))

    override suspend fun send(request: HttpRequest): HttpResponse {
        val url = request.url
        val path = url.substringBefore('?')
        val query = parseQuery(url.substringAfter('?', ""))
        return when {
            "/functions/v1/compute-week" in path ->
                json(200, weekResult().toString())
            "/functions/v1/" in path -> json(200, "{}")
            "/auth/v1/user" in path -> json(
                200,
                JSONObject()
                    .put("id", DemoHouseholdIds.USER_ID)
                    .put("email", "demo@example.com")
                    .put(
                        "user_metadata",
                        JSONObject().put("full_name", DemoHousehold.USER_NAME),
                    )
                    .toString(),
            )
            "/auth/v1/" in path -> json(200, "{}")
            "/rest/v1/rpc/" in path -> rpc(path.substringAfterLast('/'))
            "/rest/v1/" in path -> {
                if (request.method != "GET") {
                    json(201, "[]")
                } else {
                    val table = path.substringAfterLast('/')
                    val rows = applyQuery(tables()[table].orEmpty(), query)
                    val total = applyFilters(tables()[table].orEmpty(), query).size
                    HttpResponse(
                        200,
                        JSONArray(rows).toString(),
                        mapOf("content-range" to "0-${maxOf(rows.size - 1, 0)}/$total"),
                    )
                }
            }
            else -> json(404, "{}")
        }
    }

    private fun json(status: Int, body: String) = HttpResponse(status, body)

    private fun rpc(name: String): HttpResponse = when (name) {
        "list_household_members" -> json(
            200,
            JSONArray(
                listOf(
                    JSONObject()
                        .put("user_id", DemoHouseholdIds.USER_ID)
                        .put("display_name", DemoHousehold.USER_NAME)
                        .put("role", "admin")
                        .put("created_at", "${today.minusDays(60)}T12:00:00Z")
                        .put("email_prefix", "demo"),
                    JSONObject()
                        .put("user_id", DemoHouseholdIds.SPOUSE_ID)
                        .put("display_name", DemoHousehold.SPOUSE_NAME)
                        .put("role", "member")
                        .put("created_at", "${today.minusDays(59)}T12:00:00Z")
                        .put("email_prefix", "spouse"),
                ),
            ).toString(),
        )
        "debt_balance_cents" -> json(200, DemoHousehold.DEBT_BALANCE_CENTS.toString())
        "sync_money_move_notices" -> json(200, "0")
        else -> json(200, "{}")
    }

    private fun weekResult(): JSONObject = JSONObject()
        .put("week_start", weekStart.toString())
        .put("base_cents", DemoHousehold.BASE_ALLOWANCE_CENTS)
        .put(
            "base_available_cents",
            DemoHousehold.BASE_ALLOWANCE_CENTS -
                DemoHousehold.WEEKLY_SET_ASIDE_CENTS -
                DemoHousehold.DEBT_PAYMENT_CENTS,
        )
        .put("temp_cents", 0)
        .put("fund_returns_cents", 0)
        .put("override_cents", JSONObject.NULL)
        .put("carried_debt_cents", DemoHousehold.DEBT_BALANCE_CENTS)
        .put("debt_payment_cents", DemoHousehold.DEBT_PAYMENT_CENTS)
        .put("charges_cents", DemoHousehold.NET_CHARGES_CENTS)
        .put("available_cents", DemoHousehold.AVAILABLE_TO_SPEND_CENTS)
        .put("weekly_set_aside_cents", DemoHousehold.WEEKLY_SET_ASIDE_CENTS)
        .put("allowance_out_cents", 0)
        .put("allowance_to_fund_cents", JSONObject.NULL)
        .put("set_aside_remaining_cents", 0)
        .put("set_aside_credited_cents", DemoHousehold.WEEKLY_SET_ASIDE_CENTS)
        .put("week_locked", false)
        .put("pending_refund_excluded_cents", 0)
        .put("unlinked_excess_cents", 0)
        .put("gross_charges_cents", DemoHousehold.GROSS_CHARGES_CENTS)
        .put("refund_applied_cents", DemoHousehold.REFUND_APPLIED_CENTS)

    // MARK: Seeded tables (only what the real screens read)

    private fun txn(
        id: String,
        daysAgo: Long,
        merchant: String,
        amountCents: Int,
        kind: String,
        state: String = "verified",
        excluded: Boolean = false,
        eventFundId: String? = null,
    ): JSONObject = JSONObject()
        .put("id", id)
        .put("household_id", DemoHouseholdIds.HOUSEHOLD_ID)
        .put("date", today.minusDays(daysAgo).toString())
        .put("merchant", merchant)
        .put("amount_cents", amountCents)
        .put("card_suffix", "1234")
        .put("source", "plaid")
        .put("state", state)
        .put("kind", kind)
        .put("fund_allocation_cents", 0)
        .put("excluded", excluded)
        .put("exclude_reason", if (excluded) "Not spending" else "")
        .put("late", false)
        .put("external_id", JSONObject.NULL)
        .put("dedupe_hash", "demo-$id")
        .put("original_purchase_id", JSONObject.NULL)
        .put("event_fund_id", eventFundId ?: JSONObject.NULL)
        .put("pre_exclusion_state", JSONObject.NULL)
        .put("plaid_pending_transaction_id", JSONObject.NULL)
        .put("plaid_transaction_id", "demo-plaid-$id")
        .put("p2p_method", JSONObject.NULL)
        .put("logo_url", JSONObject.NULL)
        .put("created_at", "${today.minusDays(daysAgo)}T12:00:00Z")

    private fun tables(): Map<String, List<JSONObject>> {
        val hid = DemoHouseholdIds.HOUSEHOLD_ID
        val transactions = listOf(
            txn("t1", 0, "Whole Foods Market", 8_240, "charge"),
            txn("t2", 0, "Starbucks", 1_850, "charge"),
            txn("t3", 1, "CVS Pharmacy", 3_420, "charge"),
            txn("t4", 1, "Barnes & Noble", 2_599, "charge"),
            txn("t5", 1, "Amazon", -4_200, "refund"),
            txn("t6", 0, "Whole Foods Market", 2_315, "charge", state = "provisional"),
            txn("t7", 3, "ADP Payroll", -240_000, "income"),
            txn("t8", 5, "Chabad", 12_000, "charity"),
            txn("t9", 2, "United Way", 6_000, "charity", state = "provisional"),
            txn("t10", 1, "Target", 4_599, "charge"),
            txn("t11", 1, "Target", 4_599, "charge"),
            txn(
                "t12", 6, "Delta Air Lines", DemoHousehold.EVENT_FUND_SPENT_CENTS,
                "fund_charge", eventFundId = DemoHouseholdIds.EVENT_FUND_ID,
            ),
            txn("t13", 4, "The Home Depot", 7_500, "fund_charge"),
            txn("t14", 7, "Greystar", 150_000, "expense"),
            txn("t15", 2, "Chipotle", 2_400, "charge", excluded = true),
            txn("t16", 17, "ADP Payroll", -240_000, "income"),
        )
        return mapOf(
            "households" to listOf(
                JSONObject()
                    .put("id", hid)
                    .put("name", DemoHousehold.HOUSEHOLD_NAME)
                    .put("base_allowance_cents", DemoHousehold.BASE_ALLOWANCE_CENTS)
                    .put("fund_shortfall_cents", 0)
                    .put("auto_sync_enabled", true)
                    .put("created_at", "${today.minusDays(60)}T12:00:00Z")
                    .put("invite_code", DemoHousehold.INVITE_CODE)
                    .put("owner_id", DemoHouseholdIds.USER_ID)
                    .put("weekly_set_aside_cents", DemoHousehold.WEEKLY_SET_ASIDE_CENTS)
                    .put("weekly_set_aside_mode", "on")
                    .put("fund_names", JSONObject())
                    .put("fund_icons", JSONObject())
                    .put("fund_prominence", JSONObject())
                    .put("fund_hidden", JSONObject())
                    .put("surplus_destination", "debt")
                    .put("surplus_destination_fund_id", JSONObject.NULL)
                    .put("allowance_set_at", "${today.minusDays(60)}T12:00:00Z")
                    .put("large_purchase_threshold_cents", JSONObject.NULL),
            ),
            "household_members" to listOf(
                JSONObject()
                    .put("household_id", hid)
                    .put("role", "admin")
                    .put("user_id", DemoHouseholdIds.USER_ID)
                    .put("display_name", DemoHousehold.USER_NAME),
            ),
            "transactions" to transactions,
            "fund_ledger" to listOf(
                ledger("l1", "set_aside", 5_000, 14),
                ledger("l2", "set_aside", 5_000, 7),
                ledger("l3", "manual_add", 10_000, 6),
                ledger("l4", "tagged_purchase", -7_500, 4),
            ),
            "charity_income" to listOf(
                charityIncome("ci1", 3),
                charityIncome("ci2", 17),
            ),
            "charity_cash_gifts" to listOf(
                JSONObject()
                    .put("id", "cg1")
                    .put("household_id", hid)
                    .put("amount_cents", 2_500)
                    .put("gift_date", today.minusDays(4).toString())
                    .put("note", "Cash donation")
                    .put("status", "active")
                    .put("created_by", DemoHouseholdIds.USER_ID)
                    .put("created_at", "${today.minusDays(4)}T12:00:00Z"),
            ),
            "charity_settings" to listOf(
                JSONObject()
                    .put("household_id", hid)
                    .put("default_rate_bp", 1000)
                    .put("updated_at", "${today.minusDays(30)}T12:00:00Z"),
            ),
            "debt_settings" to listOf(
                JSONObject()
                    .put("household_id", hid)
                    .put("mode", "fixed")
                    .put("percent_bp", 2500)
                    .put("fixed_cents", DemoHousehold.DEBT_PAYMENT_CENTS),
            ),
            "debt_payments" to listOf(
                JSONObject()
                    .put("id", "dp1")
                    .put("household_id", hid)
                    .put("amount_cents", DemoHousehold.DEBT_PAYMENT_CENTS)
                    .put("source", "weekly")
                    .put("week_start", weekStart.minusWeeks(1).toString())
                    .put("note", "")
                    .put("created_at", "${today.minusDays(7)}T12:00:00Z"),
            ),
            "event_funds" to listOf(
                JSONObject()
                    .put("id", DemoHouseholdIds.EVENT_FUND_ID)
                    .put("household_id", hid)
                    .put("name", DemoHousehold.EVENT_FUND_NAME)
                    .put("amount_cents", DemoHousehold.EVENT_FUND_CAP_CENTS)
                    .put("duration_type", "dates")
                    .put("duration_days", JSONObject.NULL)
                    .put("starts_on", today.minusDays(14).toString())
                    .put("ends_on", today.plusDays(30).toString())
                    .put("status", "active")
                    .put("created_at", "${today.minusDays(14)}T12:00:00Z")
                    .put("kind", "event"),
            ),
            "duplicate_candidates" to listOf(
                JSONObject()
                    .put("id", "dup1")
                    .put("household_id", hid)
                    .put("canonical_transaction_id", "t10")
                    .put("duplicate_transaction_id", "t11")
                    .put("reason", "Same amount, same day")
                    .put("merchant_a", "Target — ${DemoHousehold.money(4_599)}")
                    .put("merchant_b", "Target — ${DemoHousehold.money(4_599)}")
                    .put("status", "pending")
                    .put("resolution_note", JSONObject.NULL)
                    .put("resolved_by", JSONObject.NULL)
                    .put("created_at", "${today.minusDays(1)}T12:00:00Z")
                    .put("resolved_at", JSONObject.NULL),
            ),
            "money_move_notices" to listOf(
                JSONObject()
                    .put("id", "mm1")
                    .put("household_id", hid)
                    .put("event_key", "demo-surplus")
                    .put("kind", "surplus")
                    .put("week_start", weekStart.minusWeeks(1).toString())
                    .put("amount_cents", DemoHousehold.SURPLUS_CENTS)
                    .put("from_name", "Last week")
                    .put("to_name", DemoHousehold.DEBT_NAME)
                    .put("detail", JSONObject().put("destination", "debt"))
                    .put("source_id", JSONObject.NULL)
                    .put("created_at", "${today.minusDays(1)}T12:00:00Z")
                    .put("dismissed_at", JSONObject.NULL),
            ),
            "surplus_notices" to emptyList(),
            "plaid_items_public" to listOf(
                JSONObject()
                    .put("id", "pi1")
                    .put("household_id", hid)
                    .put("plaid_item_id", "demo-item")
                    .put("institution_name", "Chase")
                    .put("institution_id", "ins_demo")
                    .put("status", "active")
                    .put("last_sync_at", "${today}T12:00:00Z")
                    .put("created_at", "${today.minusDays(60)}T12:00:00Z"),
            ),
            "merchant_rules" to emptyList(),
            "merchant_aliases" to emptyList(),
            "fund_requests" to emptyList(),
            "split_allocations" to emptyList(),
            "split_refund_review_items" to emptyList(),
            "refund_destination_decisions" to emptyList(),
            "held_refunds" to emptyList(),
            "p2p_review_items" to emptyList(),
        )
    }

    private fun ledger(id: String, kind: String, cents: Int, daysAgo: Long) =
        JSONObject()
            .put("id", id)
            .put("household_id", DemoHouseholdIds.HOUSEHOLD_ID)
            .put("kind", kind)
            .put("amount_cents", cents)
            .put("week_start", weekStart.minusDays(daysAgo).toString())
            .put("request_id", JSONObject.NULL)
            .put("note", "")
            .put("created_by", DemoHouseholdIds.USER_ID)
            .put("created_at", "${today.minusDays(daysAgo)}T12:00:00Z")

    private fun charityIncome(id: String, daysAgo: Long) = JSONObject()
        .put("id", id)
        .put("household_id", DemoHouseholdIds.HOUSEHOLD_ID)
        .put("source_label", "Paycheck")
        .put("amount_cents", DemoHousehold.PAYCHECK_CENTS)
        .put("income_date", today.minusDays(daysAgo).toString())
        .put("rate_bp", 1000)
        .put("status", "active")
        .put("replaces_id", JSONObject.NULL)
        .put("note", "")
        .put("created_by", DemoHouseholdIds.USER_ID)
        .put("created_at", "${today.minusDays(daysAgo)}T12:00:00Z")
        .put("transaction_id", JSONObject.NULL)

    // MARK: Minimal PostgREST query evaluation (eq/neq/gt/gte/lt/lte/
    // in/ilike/is.null/not.is.null/or, order, limit, offset)

    private fun parseQuery(raw: String): List<Pair<String, String>> =
        raw.split('&').filter { it.isNotEmpty() }.map {
            val name = it.substringBefore('=')
            val value = it.substringAfter('=', "")
            URLDecoder.decode(name, "UTF-8") to URLDecoder.decode(value, "UTF-8")
        }

    private fun applyQuery(
        rows: List<JSONObject>,
        query: List<Pair<String, String>>,
    ): List<JSONObject> {
        var result = applyFilters(rows, query)
        query.firstOrNull { it.first == "order" }?.second?.let { order ->
            for (part in order.split(',').reversed()) {
                val column = part.substringBefore('.')
                val ascending = !part.endsWith(".desc")
                result = result.sortedWith { a, b ->
                    val cmp = compareValues(
                        a.opt(column)?.toString() ?: "",
                        b.opt(column)?.toString() ?: "",
                    )
                    if (ascending) cmp else -cmp
                }
            }
        }
        val offset = query.firstOrNull { it.first == "offset" }?.second?.toIntOrNull() ?: 0
        val limit = query.firstOrNull { it.first == "limit" }?.second?.toIntOrNull()
        result = result.drop(offset)
        if (limit != null) result = result.take(limit)
        return result
    }

    private fun applyFilters(
        rows: List<JSONObject>,
        query: List<Pair<String, String>>,
    ): List<JSONObject> {
        var result = rows
        for ((name, value) in query) {
            if (name in setOf("select", "order", "limit", "offset")) continue
            result = if (name == "or") {
                val operands = value.removeSurrounding("(", ")").split(',')
                result.filter { row -> operands.any { matches(row, it) } }
            } else {
                result.filter { row -> matches(row, "$name.$value") }
            }
        }
        return result
    }

    /** One `column.operator.value` operand. */
    private fun matches(row: JSONObject, operand: String): Boolean {
        val firstDot = operand.indexOf('.')
        if (firstDot < 0) return true
        val column = operand.substring(0, firstDot)
        var rest = operand.substring(firstDot + 1)
        var negate = false
        if (rest.startsWith("not.")) {
            negate = true
            rest = rest.removePrefix("not.")
        }
        val op = rest.substringBefore('.')
        val value = rest.substringAfter('.', "")
        val cell = row.opt(column)
        val cellText = if (cell == null || cell == JSONObject.NULL) null else cell.toString()
        val result = when (op) {
            "eq" -> cellText == value
            "neq" -> cellText != value
            "gt" -> cellText != null && cellText > value
            "gte" -> cellText != null && cellText >= value
            "lt" -> cellText != null && cellText < value
            "lte" -> cellText != null && cellText <= value
            "in" -> cellText != null &&
                cellText in value.removeSurrounding("(", ")").split(',')
            "ilike", "like" -> cellText != null &&
                cellText.contains(value.trim('%'), ignoreCase = true)
            "is" -> (value == "null") == (cellText == null)
            else -> true
        }
        return if (negate) !result else result
    }
}
