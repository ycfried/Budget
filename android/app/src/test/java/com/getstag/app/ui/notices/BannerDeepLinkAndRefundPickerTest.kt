package com.getstag.app.ui.notices

import com.getstag.app.data.MoneyMoveDetail
import com.getstag.app.data.MoneyMoveLateCharge
import com.getstag.app.data.MoneyMoveNotice
import com.getstag.app.data.Transaction
import kotlinx.coroutines.runBlocking
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Banner deep links land on the exact transaction/fund, and the
 * refund link picker searches the whole eligible history one
 * bounded page at a time (never a full-history fetch on open,
 * never a top-10 cut).
 */
class BannerDeepLinkAndRefundPickerTest {

    private var nextId = 0

    private fun notice(
        kind: String,
        detail: MoneyMoveDetail? = null,
    ): MoneyMoveNotice {
        nextId++
        return MoneyMoveNotice(
            id = "notice-$nextId",
            householdId = "household-1",
            eventKey = "$kind:2026-12-06",
            kind = kind,
            weekStart = "2026-12-06",
            amountCents = 2500,
            fromName = "From",
            toName = "To",
            detailJson = null,
            sourceId = null,
            createdAt = "2026-12-13T00:00:00Z",
            dismissedAt = null,
            detail = detail,
        )
    }

    private fun txn(
        id: String,
        merchant: String = "AMAZON",
        amount: Int = 14828,
        date: String = "2026-12-01",
        kind: String = "charge",
    ): Transaction = Transaction(
        id = id,
        householdId = "household-1",
        date = date,
        merchant = merchant,
        amountCents = amount,
        cardSuffix = "1005",
        source = "plaid",
        state = "verified",
        kind = kind,
        fundAllocationCents = 0,
        excluded = false,
        excludeReason = "",
        late = false,
        externalId = null,
        dedupeHash = "h-$id",
        originalPurchaseId = null,
        eventFundId = null,
        preExclusionState = null,
        plaidPendingTransactionId = null,
        plaidTransactionId = null,
        p2pMethod = null,
        logoUrl = null,
        createdAt = "2026-12-01T00:00:00Z",
    )

    // MARK: - Deep links

    @Test
    fun `late charge opens its exact transaction`() {
        val late = notice(
            kind = "late_adjustment",
            detail = MoneyMoveDetail(
                lateCharges = listOf(
                    MoneyMoveLateCharge(
                        id = "charge-9",
                        merchant = "MC KENZIE",
                        amountCents = 1800,
                        date = "2026-12-10",
                        kind = "charge",
                    ),
                ),
            ),
        )
        assertEquals(
            NoticeDeepLink.Transaction("charge-9"),
            late.deepLink,
        )
        val group = MoneyMoveGroup("2026-12-06", listOf(late))
        assertEquals(
            NoticeDeepLink.Transaction("charge-9"),
            group.deepLinkFor(MoneyMoveAction.LATE_CHARGE),
        )
    }

    @Test
    fun `late charge without an id lands on Debt`() {
        assertEquals(
            NoticeDeepLink.Fund(NoticeFundTarget.Debt),
            notice(kind = "late_adjustment").deepLink,
        )
    }

    @Test
    fun `fund moves land on their exact fund card`() {
        assertEquals(
            NoticeDeepLink.Fund(NoticeFundTarget.Debt),
            notice(kind = "debt_payment").deepLink,
        )
        assertEquals(
            NoticeDeepLink.Fund(NoticeFundTarget.ExtraSpending),
            notice(kind = "set_aside").deepLink,
        )
        assertEquals(
            NoticeDeepLink.Fund(NoticeFundTarget.ExtraSpending),
            notice(kind = "fund_return").deepLink,
        )
        assertEquals(
            NoticeDeepLink.Fund(NoticeFundTarget.ExtraSpending),
            notice(kind = "shortfall_cover").deepLink,
        )
    }

    @Test
    fun `surplus lands where it actually went`() {
        fun surplus(detail: MoneyMoveDetail) =
            notice(kind = "surplus", detail = detail).deepLink

        assertEquals(
            NoticeDeepLink.Fund(NoticeFundTarget.Tzedaka),
            surplus(MoneyMoveDetail(destination = "tzedaka")),
        )
        assertEquals(
            NoticeDeepLink.Fund(NoticeFundTarget.Debt),
            surplus(MoneyMoveDetail(destination = "debt")),
        )
        assertEquals(
            NoticeDeepLink.Fund(NoticeFundTarget.EventFund("fund-7")),
            surplus(
                MoneyMoveDetail(
                    destination = "event_fund",
                    destinationFundId = "fund-7",
                ),
            ),
        )
        // Event fund gone: the money fell back to Extra Spending.
        assertEquals(
            NoticeDeepLink.Fund(NoticeFundTarget.ExtraSpending),
            surplus(
                MoneyMoveDetail(
                    destination = "event_fund",
                    destinationFundId = "fund-7",
                    fellBack = true,
                    fallbackReason = "fund_gone",
                ),
            ),
        )
        // No fund id recorded: cannot land exactly.
        assertEquals(
            NoticeDeepLink.Fund(NoticeFundTarget.ExtraSpending),
            surplus(MoneyMoveDetail(destination = "event_fund")),
        )
    }

    @Test
    fun `group action uses the move that produced it`() {
        val group = MoneyMoveGroup(
            weekStart = "2026-12-06",
            notices = listOf(
                notice(kind = "debt_payment"),
                notice(
                    kind = "surplus",
                    detail = MoneyMoveDetail(destination = "tzedaka"),
                ),
            ),
        )
        assertEquals(
            NoticeDeepLink.Fund(NoticeFundTarget.Debt),
            group.deepLinkFor(MoneyMoveAction.DEBT_RULE),
        )
        assertEquals(
            NoticeDeepLink.Fund(NoticeFundTarget.Tzedaka),
            group.deepLinkFor(MoneyMoveAction.SURPLUS_DESTINATION),
        )
    }

    @Test
    fun `refund deep link is the refund row`() {
        val refund = txn(id = "refund-1", amount = -14828, kind = "refund")
        assertEquals(
            NoticeDeepLink.Transaction("refund-1"),
            refundDeepLink(refund),
        )
    }

    @Test
    fun `fund card index matches the Funds layout`() {
        val eventIds = listOf("fund-a", "fund-b")
        assertEquals(0, focusedFundCardIndex("tzedaka", false, eventIds))
        assertEquals(1, focusedFundCardIndex("extra_spending", true, eventIds))
        assertEquals(2, focusedFundCardIndex("debt", false, eventIds))
        assertEquals(3, focusedFundCardIndex("debt", true, eventIds))
        // Header slot sits above the event cards.
        assertEquals(4, focusedFundCardIndex("event:fund-a", false, eventIds))
        assertEquals(6, focusedFundCardIndex("event:fund-b", true, eventIds))
        assertNull(focusedFundCardIndex("event:gone", false, eventIds))
        assertNull(focusedFundCardIndex("nope", false, eventIds))
    }

    // MARK: - Picker search planning

    @Test
    fun `search text is sanitized for the server query`() {
        assertEquals(
            "AMAZON MKTPLACE",
            RefundLinkPickerLogic.sanitizeSearch("  AMAZON%_*(MKTPLACE),\\ "),
        )
        assertEquals("AMAZON", RefundLinkPickerLogic.merchantStem("AMAZON MKTPLACE"))
        assertNull(RefundLinkPickerLogic.merchantStem("   "))
    }

    @Test
    fun `amount and date searches parse like iOS`() {
        assertEquals(
            listOf(14828),
            RefundLinkPickerLogic.searchAmountCents("$148.28"),
        )
        assertEquals(
            listOf(14828),
            RefundLinkPickerLogic.searchAmountCents("148.28"),
        )
        assertEquals(
            listOf(14800, 148),
            RefundLinkPickerLogic.searchAmountCents("148"),
        )
        assertEquals(
            emptyList<Int>(),
            RefundLinkPickerLogic.searchAmountCents("amazon"),
        )
        assertEquals(
            "2026-12-01",
            RefundLinkPickerLogic.searchDate("2026-12-01"),
        )
        assertNull(RefundLinkPickerLogic.searchDate("2026-13-40"))
        assertNull(RefundLinkPickerLogic.searchDate("amazon"))
    }

    // MARK: - Picker paging

    /**
     * A fake server stream: rows sliced by limit/offset exactly as
     * PostgREST would, recording every fetch so the test can prove
     * no fetch ever asks for more than one page + probe.
     */
    private class FakeServer(
        val exact: List<Transaction> = emptyList(),
        val general: List<Transaction> = emptyList(),
        val search: List<Transaction> = emptyList(),
    ) {
        val fetches = mutableListOf<RefundLinkFetch>()

        suspend fun fetch(step: RefundLinkFetch): List<Transaction> {
            fetches += step
            val stream = when (step.kind) {
                RefundLinkFetchKind.EXACT -> exact
                RefundLinkFetchKind.GENERAL -> general
                RefundLinkFetchKind.SEARCH -> search
            }
            return stream.drop(step.offset).take(step.limit)
        }
    }

    @Test
    fun `suggested page is exact first, bounded, and paginates`() = runBlocking {
        val exact = (1..30).map { txn(id = "exact-$it") }
        // General contains the exact rows again plus older ones.
        val general = exact + (1..30).map { txn(id = "older-$it", amount = 500) }
        val server = FakeServer(exact = exact, general = general)

        val page1 = loadRefundLinkPage(RefundLinkPagingState(), searching = false) {
            server.fetch(it)
        }
        assertEquals(RefundLinkPickerLogic.PAGE_SIZE, page1.rows.size)
        assertEquals("exact-1", page1.rows.first().id)
        assertTrue(page1.hasMore)
        // Opening fetched one bounded page, not the whole history.
        assertTrue(
            server.fetches.all {
                it.limit <= RefundLinkPickerLogic.PAGE_SIZE + 1
            },
        )

        val page2 = loadRefundLinkPage(page1.state, searching = false) {
            server.fetch(it)
        }
        assertEquals(RefundLinkPickerLogic.PAGE_SIZE, page2.rows.size)
        // Remaining exact rows first, then general, no duplicates.
        assertEquals("exact-26", page2.rows.first().id)
        val shown = (page1.rows + page2.rows).map { it.id }
        assertEquals(shown.size, shown.distinct().size)
        assertTrue(page2.hasMore)

        val page3 = loadRefundLinkPage(page2.state, searching = false) {
            server.fetch(it)
        }
        val all = shown + page3.rows.map { it.id }
        assertEquals(60, all.distinct().size)
        assertFalse(page3.hasMore)
    }

    @Test
    fun `search pages through the whole history`() = runBlocking {
        val hits = (1..60).map { txn(id = "hit-$it", merchant = "TARGET") }
        val server = FakeServer(search = hits)

        var state = RefundLinkPagingState()
        val shown = mutableListOf<String>()
        repeat(3) {
            val page = loadRefundLinkPage(state, searching = true) {
                server.fetch(it)
            }
            shown += page.rows.map { row -> row.id }
            state = page.state
            assertEquals(it < 2, page.hasMore)
        }
        assertEquals(60, shown.distinct().size)
        assertEquals(listOf(0, 25, 50), server.fetches.map { it.offset })
        assertTrue(
            server.fetches.all {
                it.limit == RefundLinkPickerLogic.PAGE_SIZE + 1
            },
        )
    }

    @Test
    fun `empty suggested streams end cleanly`() = runBlocking {
        val server = FakeServer()
        val page = loadRefundLinkPage(RefundLinkPagingState(), searching = false) {
            server.fetch(it)
        }
        assertTrue(page.rows.isEmpty())
        assertFalse(page.hasMore)
    }
}
