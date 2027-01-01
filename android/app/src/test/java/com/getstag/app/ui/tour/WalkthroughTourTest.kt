package com.getstag.app.ui.tour

import com.getstag.app.data.HttpRequest
import kotlinx.coroutines.runBlocking
import org.json.JSONArray
import org.json.JSONObject
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Walkthrough over the REAL screens on the demo transport: steps
 * describe only features Android actually has, grouped by page,
 * seeded numbers reconcile, and the transport answers every table
 * the screens read without any network.
 */
class WalkthroughTourTest {

    private val steps = WalkthroughSteps.all
    private fun index(id: String) = steps.indexOfFirst { it.id == id }

    @Test
    fun `steps grouped by page in visual order, no page hopping`() {
        assertEquals("welcome", steps.first().id)
        assertEquals("close", steps.last().id)
        assertTrue(index("homeBanners") < index("spendingNumber"))
        assertTrue(index("charityCard") < index("widget"))
        assertTrue(index("widget") < index("transactionsPage"))
        assertTrue(index("export") < index("openRow"))
        assertTrue(index("reviewDuplicates") < index("reviewRefunds"))
        assertTrue(index("fundsPage") < index("eventFunds"))
        assertTrue(index("householdInvite") < index("connectBank"))
        val pages = steps.map { it.page }
        assertEquals(
            listOf(
                TourPage.Home, TourPage.Transactions, TourPage.Review,
                TourPage.Funds, TourPage.Settings, TourPage.Home,
            ),
            pages.fold(mutableListOf<TourPage>()) { acc, page ->
                if (acc.lastOrNull() != page) acc.add(page)
                acc
            },
        )
    }

    @Test
    fun `no iOS-only features are described`() {
        val text = steps.joinToString(" ") { "${it.title} ${it.line}" }.lowercase()
        for (absent in listOf(
            "calculator", "weekly allowance popup", "merchant editor",
            "email alerts", "split", "add an event fund", "paycheque",
            "maths", "organisation",
        )) {
            assertFalse("tour must not claim: $absent", text.contains(absent))
        }
        assertTrue(text.contains("demo household"))
        assertTrue(text.contains("your own account is untouched"))
        assertTrue(text.contains("tzedaka"))
    }

    @Test
    fun `seeded demo numbers reconcile like the real ones`() {
        assertEquals(40_000, DemoHousehold.BASE_ALLOWANCE_CENTS)
        assertEquals(20_591, DemoHousehold.AVAILABLE_TO_SPEND_CENTS)
        assertEquals(48_000, DemoHousehold.CHARITY_SET_ASIDE_CENTS)
        assertEquals(27_500, DemoHousehold.CHARITY_AVAILABLE_CENTS)
        assertEquals(12_500, DemoHousehold.EXTRA_BALANCE_CENTS)
        assertEquals(18_000, DemoHousehold.DEBT_BALANCE_CENTS)
        assertEquals(39_000, DemoHousehold.EVENT_FUND_LEFT_CENTS)
        assertEquals("$205.91", DemoHousehold.money(20_591))
        assertEquals("-$42.00", DemoHousehold.money(-4_200))
    }

    @Test
    fun `demo transport seeds the real screens`() = runBlocking {
        val transport = DemoTransport()
        suspend fun get(path: String): JSONArray {
            val response = transport.send(
                HttpRequest("GET", "https://demo.invalid/rest/v1/$path"),
            )
            assertEquals(200, response.status)
            return JSONArray(response.body)
        }
        // Transactions page, newest first, paginated.
        val page = get("transactions?select=*&household_id=eq.demo-household&order=date.desc&limit=25&offset=0")
        assertTrue(page.length() >= 15)
        // Refund queue filter: unlinked refund only.
        val refunds = get("transactions?select=*&kind=eq.refund&original_purchase_id=is.null&excluded=eq.false")
        assertEquals(1, refunds.length())
        assertEquals("Amazon", refunds.getJSONObject(0).getString("merchant"))
        // Charity gifts by kind+state (Home/Funds figures).
        val gifts = get("transactions?select=amount_cents&kind=eq.charity&state=eq.verified&excluded=eq.false")
        assertEquals(1, gifts.length())
        // Duplicate + banner + event fund + bank all seeded.
        assertEquals(1, get("duplicate_candidates?select=*&status=eq.pending").length())
        assertEquals(1, get("money_move_notices?select=*").length())
        assertEquals(1, get("event_funds?select=*").length())
        assertEquals(1, get("plaid_items_public?select=*").length())
        // Fund ledger sums to the Extra Spending balance.
        val ledger = get("fund_ledger?select=*")
        var sum = 0
        for (i in 0 until ledger.length()) {
            sum += ledger.getJSONObject(i).getInt("amount_cents")
        }
        assertEquals(DemoHousehold.EXTRA_BALANCE_CENTS, sum)
        // compute-week function returns the seeded week.
        val week = transport.send(
            HttpRequest("POST", "https://demo.invalid/functions/v1/compute-week", body = "{}"),
        )
        assertEquals(
            DemoHousehold.AVAILABLE_TO_SPEND_CENTS,
            JSONObject(week.body).getInt("available_cents"),
        )
        // Members RPC + debt RPC.
        val members = transport.send(
            HttpRequest("POST", "https://demo.invalid/rest/v1/rpc/list_household_members", body = "{}"),
        )
        assertEquals(2, JSONArray(members.body).length())
        val debt = transport.send(
            HttpRequest("POST", "https://demo.invalid/rest/v1/rpc/debt_balance_cents", body = "{}"),
        )
        assertEquals(DemoHousehold.DEBT_BALANCE_CENTS.toString(), debt.body)
        // Writes are acknowledged and dropped, never networked.
        val write = transport.send(
            HttpRequest("POST", "https://demo.invalid/rest/v1/transactions", body = "{}"),
        )
        assertTrue(write.isSuccess)
    }

    @Test
    fun `progress next back skip and done`() {
        var progress = TourProgress().start()
        assertTrue(progress.active)
        assertEquals(1, progress.stepNumber)
        assertTrue(progress.isFirst)
        assertEquals("Next", progress.nextLabel)
        assertEquals(0, progress.back().stepIndex)
        progress = progress.next()
        assertEquals(2, progress.stepNumber)
        assertEquals(0, progress.back().stepIndex)
        repeat(steps.size) { progress = progress.next() }
        assertFalse(progress.active)
        assertEquals(0, progress.stepIndex)
        val last = TourProgress(active = true, stepIndex = steps.size - 1)
        assertTrue(last.isLast)
        assertEquals("Done", last.nextLabel)
        assertFalse(last.next().active)
        val skipped = TourProgress(active = true, stepIndex = 5).end()
        assertFalse(skipped.active)
        assertEquals(0, skipped.stepIndex)
    }

    @Test
    fun `first-run offer respects seen flag and off switch`() {
        assertTrue(WalkthroughPrefs.shouldOfferFirstRun(enabled = true, seen = false))
        assertFalse(WalkthroughPrefs.shouldOfferFirstRun(enabled = true, seen = true))
        assertFalse(WalkthroughPrefs.shouldOfferFirstRun(enabled = false, seen = false))
        assertFalse(WalkthroughPrefs.shouldOfferFirstRun(enabled = false, seen = true))
        assertTrue(
            WalkthroughPrefs.seenKey("household-a") !=
                WalkthroughPrefs.seenKey("household-b"),
        )
    }
}
