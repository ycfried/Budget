package com.getstag.app.ui.tour

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotNull
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Walkthrough parity with iOS WalkthroughDemoTests /
 * WalkthroughStepsTests: 56 steps grouped by page in visual order,
 * every spotlight step's demo element actually rendered, seeded
 * demo numbers reconciling, plain US wording, and the
 * first-run / skip / replay / off-switch rules.
 */
class WalkthroughTourTest {

    private val steps = WalkthroughSteps.all
    private fun index(id: String) = steps.indexOfFirst { it.id == id }

    @Test
    fun `56 steps grouped by page in visual order, no page hopping`() {
        assertEquals(56, steps.size)
        assertEquals("welcome", steps.first().id)
        assertEquals("close", steps.last().id)
        // Home + Calculator, then Transactions, Funds, Settings.
        assertTrue(index("homeBanners") < index("spendingNumber"))
        assertTrue(index("weeklyCalculatorRow") < index("calcSuggestion"))
        assertTrue(index("calcIncome") < index("calcExpenses"))
        assertTrue(index("calcExpenses") < index("calcCharity"))
        assertTrue(index("calcCharity") < index("calcHousehold"))
        assertTrue(index("calcApply") < index("charityCard"))
        assertTrue(index("charityCard") < index("widget"))
        assertTrue(index("widget") < index("transactionsPage"))
        assertTrue(index("searchFilters") < index("merchantRules"))
        assertTrue(index("merchantRules") < index("export"))
        assertTrue(index("export") < index("needsReview"))
        assertTrue(index("needsReview") < index("reviewDuplicates"))
        assertTrue(index("reviewRefunds") < index("openRow"))
        assertTrue(index("openRow") < index("actionsCounting"))
        assertTrue(index("actionsCounting") < index("actionsSplit"))
        assertTrue(index("actionsSplit") < index("merchantEditor"))
        assertTrue(index("merchantEditor") < index("actionsRemove"))
        assertTrue(index("actionsRemove") < index("actionsTagFund"))
        assertTrue(index("actionsTagFund") < index("fundsPage"))
        assertTrue(index("fundsPage") < index("addEventFund"))
        assertTrue(index("addEventFund") < index("savingsCard"))
        assertTrue(index("savingsCard") < index("extraSetAside"))
        assertTrue(index("extraSetAside") < index("savingsActions"))
        assertTrue(index("savingsActions") < index("charityIncome"))
        assertTrue(index("charityIncome") < index("charityRules"))
        assertTrue(index("charityRules") < index("charityActions"))
        assertTrue(index("charityActions") < index("debtCard"))
        assertTrue(index("debtRule") < index("surplusChoice"))
        assertTrue(index("surplusChoice") < index("debtActions"))
        assertTrue(index("debtActions") < index("eventFunds"))
        assertTrue(index("eventFunds") < index("householdInvite"))
        assertTrue(index("householdInvite") < index("householdMembers"))
        assertTrue(index("householdMembers") < index("connectBank"))
        assertTrue(index("connectBank") < index("bankSync"))
        assertTrue(index("bankSync") < index("connectEmail"))
        assertTrue(index("connectEmail") < index("helpReplay"))
        // Each page's steps are contiguous (Settings presents over).
        val pages = steps.map { it.page }
        assertEquals(
            listOf(
                TourPage.Home, TourPage.Transactions, TourPage.Funds,
                TourPage.Settings, TourPage.Home,
            ),
            pages.fold(mutableListOf<TourPage>()) { acc, page ->
                if (acc.lastOrNull() != page) acc.add(page)
                acc
            },
        )
    }

    @Test
    fun `only welcome overviews widget and close have no spotlight`() {
        val unanchored = setOf(
            "welcome", "homePage", "widget", "transactionsPage", "fundsPage", "close",
        )
        for (step in steps) {
            if (step.id in unanchored) {
                assertNull("${step.id} should show the whole page", step.highlight)
                assertFalse("${step.id} must stay bright", step.dimsBackground)
            } else {
                assertNotNull("${step.id} must spotlight a demo element", step.highlight)
                assertTrue(step.dimsBackground)
            }
        }
    }

    @Test
    fun `every spotlight target is rendered on its demo page or popup`() {
        for (step in steps) {
            val visible = DemoLayout.visibleElements(step).map { it.key }
            step.highlight?.let {
                assertTrue("${step.id}: $it not visible in $visible", it in visible)
            }
            step.secondaryHighlight?.let {
                assertTrue("${step.id}: $it not visible in $visible", it in visible)
            }
        }
        // Search + Filters spotlights two separate boxes, as on iOS.
        val search = WalkthroughSteps.byId("searchFilters")!!
        assertEquals("searchBar", search.highlight)
        assertEquals("filtersButton", search.secondaryHighlight)
    }

    @Test
    fun `popup steps walk through full-size sheets`() {
        fun sheet(id: String) = WalkthroughSteps.byId(id)!!.sheet
        for (id in listOf("weeklyNumbers", "weekClose", "weeklyAdjust", "weeklySetNew", "weeklyCalculatorRow")) {
            assertEquals(TourSheet.Weekly, sheet(id))
        }
        for (id in listOf("calcSuggestion", "calcIncome", "calcExpenses", "calcCharity", "calcHousehold", "calcApply")) {
            assertEquals(TourSheet.Calculator, sheet(id))
        }
        for (id in listOf("addPurchase", "addDonation", "addIncome")) {
            assertEquals(TourSheet.Add, sheet(id))
        }
        assertEquals(TourSheet.Export, sheet("export"))
        for (id in listOf("actionsCounting", "actionsSplit", "merchantEditor", "actionsRemove", "actionsTagFund")) {
            assertEquals(TourSheet.Actions, sheet(id))
        }
        assertEquals(TourSheet.Review, sheet("reviewDuplicates"))
        assertEquals(TourSheet.Review, sheet("reviewRefunds"))
        for (id in listOf("householdInvite", "householdMembers", "connectBank", "bankSync", "connectEmail", "helpReplay")) {
            assertEquals(TourSheet.Settings, sheet(id))
            assertNotNull(DemoLayout.sheetTitle(sheet(id)))
        }
    }

    @Test
    fun `seeded demo numbers reconcile like the real ones`() {
        assertEquals(40_000, DemoHousehold.BASE_ALLOWANCE_CENTS)
        assertEquals(20_591, DemoHousehold.AVAILABLE_TO_SPEND_CENTS)
        assertEquals(
            DemoHousehold.BASE_ALLOWANCE_CENTS -
                DemoHousehold.WEEKLY_SET_ASIDE_CENTS -
                DemoHousehold.DEBT_PAYMENT_CENTS -
                DemoHousehold.NET_CHARGES_CENTS,
            DemoHousehold.AVAILABLE_TO_SPEND_CENTS,
        )
        assertEquals(48_000, DemoHousehold.CHARITY_SET_ASIDE_CENTS)
        assertEquals(27_500, DemoHousehold.CHARITY_AVAILABLE_CENTS)
        assertEquals(12_500, DemoHousehold.EXTRA_BALANCE_CENTS)
        assertEquals(18_000, DemoHousehold.DEBT_BALANCE_CENTS)
        assertEquals(39_000, DemoHousehold.EVENT_FUND_LEFT_CENTS)
        // Every element the tour points at exists in the seed.
        val txns = DemoHousehold.transactions
        assertTrue(txns.any { it.kind == "income" })
        assertTrue(txns.any { it.kind == "charity" })
        assertTrue(txns.any { it.unlinkedRefund })
        assertEquals(2, txns.count { it.merchant == "Target" && it.amountCents == 4_599 })
        assertTrue(txns.any { it.excluded })
        assertTrue(txns.any { it.pending })
        assertEquals("Tzedaka", DemoHousehold.CHARITY_NAME)
        assertEquals("Extra Spending", DemoHousehold.EXTRA_NAME)
        assertEquals("Overspent (Past)", DemoHousehold.DEBT_NAME)
        assertEquals("DEMO42", DemoHousehold.INVITE_CODE)
        assertEquals(2, DemoHousehold.members.size)
        assertEquals("$205.91", DemoHousehold.money(20_591))
        assertEquals("-$42.00", DemoHousehold.money(-4_200))
        assertEquals("$2,400.00", DemoHousehold.money(240_000))
    }

    @Test
    fun `plain US wording with the owner's naming`() {
        val text = steps.joinToString(" ") { "${it.title} ${it.line}" }.lowercase()
        for (banned in listOf(
            "paycheque", "maths", "organisation", "organise", "colour",
            "favourite", "behaviour", "cheque", "money to giving",
            "giving rate", "giving actions",
        )) {
            assertFalse("British/awkward wording: $banned", text.contains(banned))
        }
        assertTrue(text.contains("add to tzedaka"))
        assertTrue(text.contains("paycheck"))
        assertTrue(text.contains("demo household"))
        assertTrue(text.contains("your own account is untouched"))
    }

    @Test
    fun `progress next back skip and done`() {
        var progress = TourProgress().start()
        assertTrue(progress.active)
        assertEquals(1, progress.stepNumber)
        assertTrue(progress.isFirst)
        assertEquals("Next", progress.nextLabel)
        // Back on Welcome stays put.
        assertEquals(0, progress.back().stepIndex)
        progress = progress.next()
        assertEquals(2, progress.stepNumber)
        assertEquals(0, progress.back().stepIndex)
        // Walk to the end: last step says Done, Next ends the tour.
        repeat(steps.size) { progress = progress.next() }
        assertFalse(progress.active)
        assertEquals(0, progress.stepIndex)
        val last = TourProgress(active = true, stepIndex = steps.size - 1)
        assertTrue(last.isLast)
        assertEquals("Done", last.nextLabel)
        assertFalse(last.next().active)
        // Skip from anywhere ends and resets.
        val skipped = TourProgress(active = true, stepIndex = 20).end()
        assertFalse(skipped.active)
        assertEquals(0, skipped.stepIndex)
    }

    @Test
    fun `first-run offer respects seen flag and off switch`() {
        assertTrue(WalkthroughPrefs.shouldOfferFirstRun(enabled = true, seen = false))
        assertFalse(WalkthroughPrefs.shouldOfferFirstRun(enabled = true, seen = true))
        assertFalse(WalkthroughPrefs.shouldOfferFirstRun(enabled = false, seen = false))
        assertFalse(WalkthroughPrefs.shouldOfferFirstRun(enabled = false, seen = true))
        // Seen is per household: a new household gets the tour once.
        assertTrue(
            WalkthroughPrefs.seenKey("household-a") !=
                WalkthroughPrefs.seenKey("household-b"),
        )
    }
}
