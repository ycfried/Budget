package com.getstag.app.ui.notices

import com.getstag.app.data.EventFund
import com.getstag.app.data.MoneyMoveDetail
import com.getstag.app.data.MoneyMoveLateCharge
import com.getstag.app.data.MoneyMoveNotice
import com.getstag.app.data.Transaction
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Automatic money movement notices (owner, Dec 15, 2026 — no
 * silent moves), mirroring iOS MoneyMoveNoticeTests +
 * UnlinkedRefundHomeTests: grouping by week, wording naming
 * amount/destination, $0/dismissed suppression, popup action
 * routing, refund eligibility, and Later snoozing a week while
 * Review keeps the card. Pure logic, no network.
 */
class MoneyMoveNoticeTest {

    private var nextId = 0

    private fun notice(
        kind: String,
        week: String = "2026-12-06",
        amount: Int,
        from: String,
        to: String,
        detail: MoneyMoveDetail? = null,
        dismissedAt: String? = null,
    ): MoneyMoveNotice {
        nextId++
        return MoneyMoveNotice(
            id = "notice-$nextId",
            householdId = "household-1",
            eventKey = "$kind:$week:$amount",
            kind = kind,
            weekStart = week,
            amountCents = amount,
            fromName = from,
            toName = to,
            detailJson = null,
            sourceId = null,
            createdAt = "2026-12-13T00:00:00Z",
            dismissedAt = dismissedAt,
            detail = detail,
        )
    }

    private fun fullWeek(): List<MoneyMoveNotice> = listOf(
        notice(
            kind = "surplus", amount = 3000,
            from = "Weekly leftover", to = "Extra Spending",
            detail = MoneyMoveDetail(
                destination = "extra_spending",
                surplusCents = 5000, shortfallCents = 2000,
            ),
        ),
        notice(
            kind = "shortfall_cover", amount = 2000,
            from = "Weekly leftover", to = "Extra Spending shortfall",
        ),
        notice(
            kind = "debt_payment", amount = 2500,
            from = "Weekly allowance", to = "Debt",
        ),
        notice(
            kind = "set_aside", week = "2026-12-13", amount = 7500,
            from = "Weekly allowance", to = "Extra Spending",
        ),
        notice(
            kind = "fund_return", week = "2026-12-13", amount = 1200,
            from = "Extra Spending", to = "Spending",
        ),
        notice(
            kind = "late_adjustment", amount = 1800,
            from = "Closed week", to = "Debt and allowance",
            detail = MoneyMoveDetail(
                oldOutgoingDebtCents = 1000,
                newOutgoingDebtCents = 2800,
                lateCharges = listOf(
                    MoneyMoveLateCharge(
                        id = "charge-1", merchant = "MC KENZIE",
                        amountCents = 1800, date = "2026-12-10",
                        kind = "charge",
                    ),
                ),
            ),
        ),
    )

    // MARK: - Grouping

    /** One banner per week, newest first, every move listed. */
    @Test
    fun `groups by week newest first`() {
        val groups = MoneyMoveGroup.groups(fullWeek())
        assertEquals(listOf("2026-12-13", "2026-12-06"), groups.map { it.weekStart })
        assertEquals(
            listOf(MoneyMoveKind.SET_ASIDE, MoneyMoveKind.FUND_RETURN),
            groups[0].notices.map { it.kindEnum },
        )
        assertEquals(
            listOf(
                MoneyMoveKind.DEBT_PAYMENT,
                MoneyMoveKind.SHORTFALL_COVER,
                MoneyMoveKind.SURPLUS,
                MoneyMoveKind.LATE_ADJUSTMENT,
            ),
            groups[1].notices.map { it.kindEnum },
        )
        assertEquals("Money moved automatically", groups[1].bannerTitle)
        assertEquals(
            "4 moves · Week of Dec 6, 2026 · Tap to see them",
            groups[1].bannerDetail,
        )
        assertEquals("Week of Dec 6, 2026", groups[1].popupTitle)
    }

    /** A single move names itself on the banner, with its week. */
    @Test
    fun `single move banner names amount destination and week`() {
        val groups = MoneyMoveGroup.groups(
            listOf(
                notice(
                    kind = "set_aside", amount = 7500,
                    from = "Weekly allowance", to = "Extra Spending",
                ),
            ),
        )
        assertEquals(1, groups.size)
        assertEquals(
            "$75.00 was set aside from your weekly allowance to Extra Spending.",
            groups[0].bannerTitle,
        )
        assertEquals("Week of Dec 6, 2026", groups[0].bannerDetail)
    }

    /**
     * $0 moves are never noticed and dismissed notices never
     * return — even if a stray row reaches the app.
     */
    @Test
    fun `zero and dismissed never group`() {
        val groups = MoneyMoveGroup.groups(
            listOf(
                notice(
                    kind = "debt_payment", amount = 0,
                    from = "Weekly allowance", to = "Debt",
                ),
                notice(
                    kind = "set_aside", amount = 7500,
                    from = "Weekly allowance", to = "Extra Spending",
                    dismissedAt = "2026-12-14T00:00:00Z",
                ),
            ),
        )
        assertTrue(groups.isEmpty())
    }

    /** A dismissed week leaves the next week to show. */
    @Test
    fun `dismissed week reveals next week only`() {
        val groups = MoneyMoveGroup.groups(
            listOf(
                notice(
                    kind = "set_aside", week = "2026-12-13", amount = 7500,
                    from = "Weekly allowance", to = "Extra Spending",
                    dismissedAt = "2026-12-14T00:00:00Z",
                ),
                notice(
                    kind = "set_aside", week = "2026-12-06", amount = 7500,
                    from = "Weekly allowance", to = "Extra Spending",
                ),
            ),
        )
        assertEquals(listOf("2026-12-06"), groups.map { it.weekStart })
    }

    // MARK: - Wording

    @Test
    fun `sentences name amount from and to`() {
        val byKind = fullWeek().associateBy { it.kindEnum }
        assertEquals(
            "$30.00 leftover went to Extra Spending.",
            byKind[MoneyMoveKind.SURPLUS]?.sentence,
        )
        assertEquals(
            "$20.00 leftover covered the Extra Spending shortfall.",
            byKind[MoneyMoveKind.SHORTFALL_COVER]?.sentence,
        )
        assertEquals(
            "$25.00 was taken from your weekly allowance to pay debt.",
            byKind[MoneyMoveKind.DEBT_PAYMENT]?.sentence,
        )
        assertEquals(
            "$12.00 came back from Extra Spending to Spending.",
            byKind[MoneyMoveKind.FUND_RETURN]?.sentence,
        )
        assertEquals(
            "MC KENZIE $18.00 arrived late and was posted to this week. " +
                "Past overspend $10.00 → $28.00.",
            byKind[MoneyMoveKind.LATE_ADJUSTMENT]?.sentence,
        )
    }

    @Test
    fun `surplus fallback says why`() {
        val fellBack = notice(
            kind = "surplus", amount = 3000,
            from = "Weekly leftover", to = "Extra Spending",
            detail = MoneyMoveDetail(
                destination = "extra_spending",
                fellBack = true, fallbackReason = "no_debt",
            ),
        )
        assertEquals(
            "$30.00 leftover went to Extra Spending. " +
                "There was no debt left to pay.",
            fellBack.sentence,
        )
        val fundGone = notice(
            kind = "surplus", amount = 3000,
            from = "Weekly leftover", to = "Extra Spending",
            detail = MoneyMoveDetail(
                destination = "extra_spending",
                fellBack = true, fallbackReason = "fund_gone",
            ),
        )
        assertEquals(
            "$30.00 leftover went to Extra Spending. That fund is " +
                "gone, so it went to Extra Spending instead.",
            fundGone.sentence,
        )
    }

    /** A kind this build does not know still banners, in plain words. */
    @Test
    fun `unknown kind still names amount from and to`() {
        val unknown = notice(
            kind = "some_future_move", amount = 1234,
            from = "Weekly allowance", to = "Extra Spending",
        )
        assertEquals("Money moved", unknown.title)
        assertEquals(
            "$12.34 moved from Weekly allowance to Extra Spending.",
            unknown.sentence,
        )
        assertEquals(1, MoneyMoveGroup.groups(listOf(unknown)).size)
    }

    // MARK: - Popup actions

    /** Each move routes to the rule that controls future ones. */
    @Test
    fun `action routing`() {
        val groups = MoneyMoveGroup.groups(fullWeek())
        assertEquals(
            listOf(MoneyMoveAction.SET_ASIDE, MoneyMoveAction.EXTRA_SPENDING),
            groups[0].actions,
        )
        assertEquals(
            listOf(
                MoneyMoveAction.DEBT_RULE,
                MoneyMoveAction.SURPLUS_DESTINATION,
                MoneyMoveAction.LATE_CHARGE,
            ),
            groups[1].actions,
        )
        assertEquals("Overspent (Past) Rule", MoneyMoveAction.DEBT_RULE.buttonTitle)
        assertEquals("Change Leftover", MoneyMoveAction.SURPLUS_DESTINATION.buttonTitle)
        assertEquals("Set-Aside Setting", MoneyMoveAction.SET_ASIDE.buttonTitle)
        assertEquals("Extra Spending", MoneyMoveAction.EXTRA_SPENDING.buttonTitle)
        assertEquals("View Charge", MoneyMoveAction.LATE_CHARGE.buttonTitle)
    }

    @Test
    fun `late charge id for routing`() {
        val late = fullWeek().first { it.kindEnum == MoneyMoveKind.LATE_ADJUSTMENT }
        assertEquals("charge-1", late.firstLateChargeId)
    }

    /**
     * Standing button rule: no two adjacent popup buttons share a
     * colour, Dismiss/Later included — and a two-option popup's
     * buttons always differ.
     */
    @Test
    fun `adjacent popup buttons never share a treatment`() {
        for (index in 0 until 12) {
            assertNotEquals(
                noticeButtonTreatment(index),
                noticeButtonTreatment(index + 1),
            )
        }
        assertEquals(NoticeButtonTreatment.SOLID_BLUE, noticeButtonTreatment(0))
        assertNotEquals(noticeButtonTreatment(0), noticeButtonTreatment(1))
    }
}

class UnlinkedRefundHomeTest {

    private var nextId = 0

    private fun txn(
        date: String = "2026-12-14",
        merchant: String = "AMAZON",
        amount: Int = -14828,
        kind: String = "refund",
        state: String = "verified",
        excluded: Boolean = false,
        excludeReason: String = "",
        originalPurchaseId: String? = null,
    ): Transaction {
        nextId++
        return Transaction(
            id = "txn-$nextId",
            householdId = "household-1",
            date = date,
            merchant = merchant,
            amountCents = amount,
            cardSuffix = "1005",
            source = "plaid",
            state = state,
            kind = kind,
            fundAllocationCents = 0,
            excluded = excluded,
            excludeReason = excludeReason,
            late = false,
            externalId = null,
            dedupeHash = "h$nextId",
            originalPurchaseId = originalPurchaseId,
            eventFundId = null,
            preExclusionState = null,
            plaidPendingTransactionId = null,
            plaidTransactionId = null,
            p2pMethod = null,
            logoUrl = null,
            createdAt = "2026-12-15T00:00:00Z",
        )
    }

    @Test
    fun `eligible excludes decided linked excluded reversed zero and charges`() {
        val live = txn()
        val decided = txn(date = "2026-12-13", amount = -500)
        val linked = txn(date = "2026-12-12", amount = -600, originalPurchaseId = "p1")
        val excluded = txn(date = "2026-12-11", amount = -700, excluded = true)
        val reversed = txn(date = "2026-12-11", amount = -700, state = "reversed")
        val zero = txn(date = "2026-12-11", amount = 0)
        val charge = txn(date = "2026-12-10", amount = 800, kind = "charge")
        val shell = txn(
            date = "2026-12-10", amount = -900, excluded = true,
            excludeReason = "Auto-merged into bank row 123",
        )
        val result = UnlinkedRefundHome.eligible(
            refunds = listOf(decided, linked, excluded, reversed, zero, charge, shell, live),
            decidedRefundIds = setOf(decided.id),
        )
        assertEquals(listOf(live.id), result.map { it.id })
    }

    @Test
    fun `eligible is newest first`() {
        val older = txn(date = "2026-12-13", merchant = "WALMART", amount = -2000)
        val newer = txn(date = "2026-12-14")
        val result = UnlinkedRefundHome.eligible(
            refunds = listOf(older, newer),
            decidedRefundIds = emptySet(),
        )
        assertEquals(listOf(newer.id, older.id), result.map { it.id })
    }

    @Test
    fun `banner title names merchant amount and count`() {
        val refund = txn()
        assertEquals(
            "Refund needs a home — AMAZON $148.28",
            UnlinkedRefundHome.bannerTitle(refund, totalCount = 1),
        )
        assertEquals(
            "3 refunds need a home — AMAZON $148.28 first",
            UnlinkedRefundHome.bannerTitle(refund, totalCount = 3),
        )
        assertEquals(
            "It is covering this week's spending until you link it or " +
                "choose where it goes. Tap to decide.",
            UnlinkedRefundHome.BANNER_DETAIL,
        )
    }

    /** Later snoozes a week, never permanently; next refund shows. */
    @Test
    fun `snooze hides for a week then returns`() {
        val first = txn()
        val second = txn(date = "2026-12-13", merchant = "WALMART", amount = -2000)
        val now = 1_766_000_000_000L
        val snoozed = mapOf(first.id to UnlinkedRefundHome.snoozedUntil(now))
        assertEquals(now + 7L * 24 * 60 * 60 * 1000, snoozed[first.id])
        assertEquals(
            second.id,
            UnlinkedRefundHome.bannerRefund(listOf(first, second), snoozed, now)?.id,
        )
        val later = now + 7L * 24 * 60 * 60 * 1000 + 1
        assertEquals(
            first.id,
            UnlinkedRefundHome.bannerRefund(listOf(first, second), snoozed, later)?.id,
        )
    }

    @Test
    fun `snooze storage round trips and drops malformed pairs`() {
        val map = mapOf("b-id" to 2000L, "a-id" to 1000L)
        assertEquals("a-id:1000,b-id:2000", UnlinkedRefundHome.encodeSnoozes(map))
        assertEquals(map, UnlinkedRefundHome.decodeSnoozes("a-id:1000,b-id:2000"))
        assertEquals(
            mapOf("a-id" to 1000L),
            UnlinkedRefundHome.decodeSnoozes("junk,a-id:1000,x:notanumber,:5"),
        )
        assertTrue(UnlinkedRefundHome.decodeSnoozes(null).isEmpty())
        assertTrue(UnlinkedRefundHome.decodeSnoozes("").isEmpty())
    }

    // MARK: - Choose Where It Goes

    private fun fund(
        id: String = "fund-1",
        name: String = "Trip",
        status: String = "active",
        endsOn: String? = null,
        kind: String = "event",
    ) = EventFund(
        id = id,
        householdId = "household-1",
        name = name,
        amountCents = 50_000,
        durationType = "fixed",
        durationDays = null,
        startsOn = "2026-12-01",
        endsOn = endsOn,
        status = status,
        createdAt = null,
        kind = kind,
    )

    @Test
    fun `destination options name amount destinations in order`() {
        val options = refundDestinationOptions(
            activeEventFunds = listOf(fund()),
            hasDebt = true,
        )
        assertEquals(
            listOf("Spending", "Tzedaka", "Extra Spending", "Trip", "Pay Overspent (Past)"),
            options.map { it.label },
        )
        assertEquals(
            listOf("spending", "tzedaka", "extra_spending", "event_fund", "debt"),
            options.map { it.destination },
        )
        assertEquals("fund-1", options[3].fundId)
        assertNull(options[0].fundId)
        assertEquals(
            "Counts against this week's spending, as today",
            options[0].effectNote,
        )
        assertEquals("Pays down Overspent (Past)", options[4].effectNote)
    }

    /** Debt shows only when there is debt — never greyed. */
    @Test
    fun `no debt option when no debt`() {
        val options = refundDestinationOptions(
            activeEventFunds = emptyList(),
            hasDebt = false,
        )
        assertEquals(
            listOf("Spending", "Tzedaka", "Extra Spending"),
            options.map { it.label },
        )
    }

    @Test
    fun `active event fund excludes savings ended and expired`() {
        val today = "2026-12-15"
        assertTrue(isActiveEventFund(fund(), today))
        assertTrue(isActiveEventFund(fund(endsOn = "2026-12-15"), today))
        assertFalse(isActiveEventFund(fund(endsOn = "2026-12-14"), today))
        assertFalse(isActiveEventFund(fund(status = "ended"), today))
        assertFalse(isActiveEventFund(fund(kind = "savings"), today))
    }
}
