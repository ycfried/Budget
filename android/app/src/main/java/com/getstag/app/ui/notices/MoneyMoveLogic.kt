package com.getstag.app.ui.notices

import com.getstag.app.data.EventFund
import com.getstag.app.data.MoneyMoveNotice
import com.getstag.app.data.RefundDestinations
import com.getstag.app.data.SurplusDestinations
import com.getstag.app.data.Transaction
import com.getstag.app.data.TransactionKinds
import com.getstag.app.data.TransactionStates
import com.getstag.app.widget.WidgetMoneyFormat
import kotlin.math.abs

/**
 * Pure Home-notice logic mirroring iOS `MoneyMoveKind` /
 * `MoneyMoveAction` / `MoneyMoveGroup` (OnBudgetKit Models.swift)
 * and `UnlinkedRefundHome` (HomeView.swift), owner Dec 15, 2026:
 * automatic money moves and unlinked refunds never happen
 * silently. No Android/Compose imports, so every rule here is
 * unit-testable on the JVM (MoneyMoveNoticeTest).
 *
 * Wording is the iOS wording verbatim: the banner/popup names the
 * amount and where the money went, in plain words.
 */

/** Raw values match the server CHECK on `money_move_notices.kind`. */
enum class MoneyMoveKind(val raw: String, val title: String, val sortOrder: Int) {
    SURPLUS("surplus", "Leftover moved", 4),
    SHORTFALL_COVER("shortfall_cover", "Shortfall covered", 3),
    DEBT_PAYMENT("debt_payment", "Debt payment taken", 1),
    SET_ASIDE("set_aside", "Set aside", 0),
    FUND_RETURN("fund_return", "Returned to Spending", 2),
    LATE_ADJUSTMENT("late_adjustment", "Late charge posted", 5),
    ;

    companion object {
        /** Null for a kind this build does not know (newer server). */
        fun fromRaw(raw: String): MoneyMoveKind? = entries.firstOrNull { it.raw == raw }
    }
}

/**
 * Where a popup action lands — the existing rule setting that
 * controls future occurrences of that move, so "change / edit /
 * stop future" is the real control, never a dead end.
 */
enum class MoneyMoveAction(val raw: String, val buttonTitle: String) {
    DEBT_RULE("debtRule", "Overspent (Past) Rule"),
    SURPLUS_DESTINATION("surplusDestination", "Change Leftover"),
    SET_ASIDE("setAside", "Set-Aside Setting"),
    EXTRA_SPENDING("extraSpending", "Extra Spending"),
    LATE_CHARGE("lateCharge", "View Charge"),
}

val MoneyMoveNotice.kindEnum: MoneyMoveKind? get() = MoneyMoveKind.fromRaw(kind)

/** Popup row title; an unknown kind still says money moved. */
val MoneyMoveNotice.title: String get() = kindEnum?.title ?: "Money moved"

/**
 * The popup sentence: what happened, the amount, from → to. The
 * week is the popup's heading, so it is not repeated per row. A
 * surplus fallback says why, like the old banner did. An unknown
 * kind (newer server) still names amount/from/to — never silent.
 */
val MoneyMoveNotice.sentence: String
    get() {
        val amount = WidgetMoneyFormat.formatCents(amountCents)
        return when (kindEnum) {
            MoneyMoveKind.SURPLUS -> {
                var text = "$amount leftover went to $toName."
                if (detail?.fellBack == true && detail?.fallbackReason == "no_debt") {
                    text += " There was no debt left to pay."
                } else if (detail?.fellBack == true &&
                    detail?.fallbackReason == "fund_gone"
                ) {
                    text += " That fund is gone, so it went to Extra Spending instead."
                }
                text
            }
            MoneyMoveKind.SHORTFALL_COVER ->
                "$amount leftover covered the Extra Spending shortfall."
            MoneyMoveKind.DEBT_PAYMENT ->
                "$amount was taken from your weekly allowance to pay debt."
            MoneyMoveKind.SET_ASIDE ->
                "$amount was set aside from your weekly allowance to Extra Spending."
            MoneyMoveKind.FUND_RETURN ->
                "$amount came back from Extra Spending to Spending."
            MoneyMoveKind.LATE_ADJUSTMENT -> {
                val charges = detail?.lateCharges
                if (charges != null && charges.size == 1) {
                    val charge = charges.first()
                    val name = charge.merchant.ifEmpty { "A charge" }.uppercase()
                    var text = "$name $amount arrived late and was posted to this week."
                    val old = detail?.oldOutgoingDebtCents
                    val new = detail?.newOutgoingDebtCents
                    if (old != null && new != null && old != new) {
                        text += " Past overspend " +
                            "${WidgetMoneyFormat.formatCents(old)} → " +
                            "${WidgetMoneyFormat.formatCents(new)}."
                    }
                    text
                } else {
                    "$amount in late charges was posted to this week."
                }
            }
            null -> "$amount moved from $fromName to $toName."
        }
    }

/** The rule setting that controls future occurrences, if any. */
val MoneyMoveNotice.action: MoneyMoveAction
    get() = when (kindEnum) {
        MoneyMoveKind.SURPLUS, MoneyMoveKind.SHORTFALL_COVER ->
            MoneyMoveAction.SURPLUS_DESTINATION
        MoneyMoveKind.DEBT_PAYMENT -> MoneyMoveAction.DEBT_RULE
        MoneyMoveKind.SET_ASIDE -> MoneyMoveAction.SET_ASIDE
        MoneyMoveKind.FUND_RETURN -> MoneyMoveAction.EXTRA_SPENDING
        MoneyMoveKind.LATE_ADJUSTMENT -> MoneyMoveAction.LATE_CHARGE
        // Unknown kind: Funds is where every money rule lives.
        null -> MoneyMoveAction.EXTRA_SPENDING
    }

/** The first late charge's transaction id (late kind only). */
val MoneyMoveNotice.firstLateChargeId: String?
    get() = detail?.lateCharges?.firstOrNull()?.id

/**
 * The exact Funds card a banner deep link lands on. [key] is the
 * stable card identity the Funds list scrolls to and highlights —
 * never a display name (names are household-customizable).
 */
sealed interface NoticeFundTarget {
    val key: String

    data object Tzedaka : NoticeFundTarget {
        override val key: String = "tzedaka"
    }

    data object ExtraSpending : NoticeFundTarget {
        override val key: String = "extra_spending"
    }

    data object Debt : NoticeFundTarget {
        override val key: String = "debt"
    }

    data class EventFund(val fundId: String) : NoticeFundTarget {
        override val key: String = "event:$fundId"
    }
}

/**
 * Where tapping through a Home notice lands: the exact
 * transaction (opened + highlighted in Transactions) or the exact
 * fund card (scrolled to + highlighted in Funds) — never just the
 * tab, which read as a dead tap (iOS jumpToTransaction/openFund).
 */
sealed interface NoticeDeepLink {
    data class Transaction(val transactionId: String) : NoticeDeepLink
    data class Fund(val target: NoticeFundTarget) : NoticeDeepLink
}

/** The exact place one money move belongs. */
val MoneyMoveNotice.deepLink: NoticeDeepLink
    get() = when (kindEnum) {
        // View Charge lands ON the late charge itself; with no
        // charge id recorded, Debt is where its effect lives.
        MoneyMoveKind.LATE_ADJUSTMENT -> firstLateChargeId
            ?.takeIf { it.isNotBlank() }
            ?.let { NoticeDeepLink.Transaction(it) }
            ?: NoticeDeepLink.Fund(NoticeFundTarget.Debt)
        MoneyMoveKind.DEBT_PAYMENT ->
            NoticeDeepLink.Fund(NoticeFundTarget.Debt)
        MoneyMoveKind.SET_ASIDE, MoneyMoveKind.FUND_RETURN,
        MoneyMoveKind.SHORTFALL_COVER,
        -> NoticeDeepLink.Fund(NoticeFundTarget.ExtraSpending)
        MoneyMoveKind.SURPLUS -> NoticeDeepLink.Fund(surplusFundTarget)
        // Unknown kind: Funds is where every money rule lives.
        null -> NoticeDeepLink.Fund(NoticeFundTarget.ExtraSpending)
    }

/**
 * A surplus move's destination fund, from the notice detail. A
 * fund-gone fallback actually landed in Extra Spending, whatever
 * destination was chosen; an event-fund destination with no fund
 * id cannot land exactly, so Extra Spending (its fallback home).
 */
private val MoneyMoveNotice.surplusFundTarget: NoticeFundTarget
    get() {
        if (detail?.fellBack == true && detail?.fallbackReason == "fund_gone") {
            return NoticeFundTarget.ExtraSpending
        }
        return when (detail?.destination) {
            SurplusDestinations.DEBT -> NoticeFundTarget.Debt
            SurplusDestinations.TZEDAKA -> NoticeFundTarget.Tzedaka
            SurplusDestinations.EVENT_FUND -> detail?.destinationFundId
                ?.takeIf { it.isNotBlank() }
                ?.let { NoticeFundTarget.EventFund(it) }
                ?: NoticeFundTarget.ExtraSpending
            else -> NoticeFundTarget.ExtraSpending
        }
    }

/** An unlinked refund's deep link is the refund row itself. */
fun refundDeepLink(refund: Transaction): NoticeDeepLink =
    NoticeDeepLink.Transaction(refund.id)

/**
 * Index of a focused fund card in the Funds list, whose layout is
 * Tzedaka, Extra Spending, [Fund Requests], Debt, [Event Funds
 * header, each event fund]. Null when the exact event fund is no
 * longer in the list (deleted since the notice) — the caller
 * says so plainly instead of landing on a wrong card.
 */
fun focusedFundCardIndex(
    focusKey: String,
    hasFundRequests: Boolean,
    eventFundIds: List<String>,
): Int? {
    val requestsSlot = if (hasFundRequests) 1 else 0
    return when {
        focusKey == NoticeFundTarget.Tzedaka.key -> 0
        focusKey == NoticeFundTarget.ExtraSpending.key -> 1
        focusKey == NoticeFundTarget.Debt.key -> 2 + requestsSlot
        focusKey.startsWith("event:") -> {
            val fundIndex = eventFundIds.indexOf(focusKey.removePrefix("event:"))
            if (fundIndex < 0) {
                null
            } else {
                // +1 for the Event Funds header above the cards.
                3 + requestsSlot + 1 + fundIndex
            }
        }
        else -> null
    }
}

/**
 * One week's automatic moves, grouped: routine weekly moves
 * (set-aside, debt payment) happen every week, so Home shows ONE
 * banner per week and the popup lists every move. Newest week
 * first; dismissing a group dismisses every notice in it, and the
 * next week (if any) shows next.
 */
data class MoneyMoveGroup(
    val weekStart: String,
    val notices: List<MoneyMoveNotice>,
) {
    /** Banner title: one move names itself; several say so. */
    val bannerTitle: String
        get() = if (notices.size == 1) {
            notices.first().sentence
        } else {
            "Money moved automatically"
        }

    /** Banner detail: the week, and how many moves. */
    val bannerDetail: String
        get() {
            val week = "Week of ${formatNoticeDay(weekStart)}"
            return if (notices.size == 1) {
                week
            } else {
                "${notices.size} moves · $week · Tap to see them"
            }
        }

    /** Popup heading. */
    val popupTitle: String get() = "Week of ${formatNoticeDay(weekStart)}"

    /**
     * The distinct rule actions for this group, in move order —
     * one button per setting, never duplicates.
     */
    val actions: List<MoneyMoveAction>
        get() = notices.map { it.action }.distinct()

    /**
     * The exact landing for a popup action: the first move that
     * produced that action decides — a late charge opens its own
     * transaction, a surplus opens the fund it actually went to.
     */
    fun deepLinkFor(action: MoneyMoveAction): NoticeDeepLink =
        notices.firstOrNull { it.action == action }?.deepLink
            ?: NoticeDeepLink.Fund(NoticeFundTarget.ExtraSpending)

    companion object {
        /**
         * Group undismissed, non-$0 notices by week, newest week
         * first, moves in [MoneyMoveKind.sortOrder] inside a week.
         * Dismissed and $0 rows never group — dismissal is
         * respected (dismissed weeks never return) and $0 moves
         * are never noticed, even if a stray row exists.
         */
        fun groups(from: List<MoneyMoveNotice>): List<MoneyMoveGroup> =
            from.filter { it.dismissedAt == null && it.amountCents != 0 }
                .groupBy { it.weekStart }
                .entries
                .sortedByDescending { it.key }
                .map { (week, notices) ->
                    MoneyMoveGroup(
                        weekStart = week,
                        notices = notices.sortedWith(
                            compareBy(
                                { it.kindEnum?.sortOrder ?: Int.MAX_VALUE },
                                { it.eventKey },
                            ),
                        ),
                    )
                }
    }
}

/** "2026-12-06" → "Dec 6, 2026" (iOS `MoneyFormat.fmtLong`). */
fun formatNoticeDay(yyyyMmDd: String): String {
    val parts = yyyyMmDd.split("-")
    if (parts.size != 3) return yyyyMmDd
    val year = parts[0].toIntOrNull() ?: return yyyyMmDd
    val month = parts[1].toIntOrNull() ?: return yyyyMmDd
    val day = parts[2].toIntOrNull() ?: return yyyyMmDd
    val names = listOf(
        "Jan", "Feb", "Mar", "Apr", "May", "Jun",
        "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
    )
    if (month !in 1..12 || day !in 1..31) return yyyyMmDd
    return "${names[month - 1]} $day, $year"
}

/**
 * Popup button treatments in order — solid blue, ink outline,
 * blue outline, slate outline, deep outline — so no two adjacent
 * buttons (Dismiss / Later included) ever share a colour
 * (standing button rule; a two-option popup's buttons differ).
 * The Compose layer maps each treatment to theme colours; the
 * sequence itself is pinned here so it can be tested.
 */
enum class NoticeButtonTreatment {
    SOLID_BLUE,
    INK_OUTLINE,
    BLUE_OUTLINE,
    SLATE_OUTLINE,
    DEEP_OUTLINE,
}

fun noticeButtonTreatment(index: Int): NoticeButtonTreatment =
    NoticeButtonTreatment.entries[
        ((index % NoticeButtonTreatment.entries.size) +
            NoticeButtonTreatment.entries.size) %
            NoticeButtonTreatment.entries.size
    ]

/**
 * Unlinked-refund Home notice (owner, Dec 15, 2026): an unlinked
 * refund silently netting against the week's charges must surface
 * on Home, not only in Review. The banner names the refund; the
 * popup offers Link to Purchase, Choose Where It Goes, or Later.
 * Later snoozes the banner for a week, never permanently: the
 * refund stays in Review and the banner returns until it is
 * linked or decided.
 */
object UnlinkedRefundHome {
    const val SNOOZE_DAYS = 7
    const val SNOOZE_MILLIS = SNOOZE_DAYS * 24L * 60L * 60L * 1000L

    const val BANNER_DETAIL =
        "It is covering this week's spending until you link it or " +
            "choose where it goes. Tap to decide."

    /**
     * Refunds that still need an answer: live, unlinked, not
     * decided to a destination, newest first. Auto-merged shells
     * never count (backend only). $0 never banners.
     */
    fun eligible(
        refunds: List<Transaction>,
        decidedRefundIds: Set<String>,
    ): List<Transaction> = refunds.filter {
        it.kind == TransactionKinds.REFUND && it.amountCents < 0 &&
            it.originalPurchaseId == null && !it.excluded &&
            it.state != TransactionStates.EXCLUDED &&
            it.state != TransactionStates.REVERSED &&
            !it.isAutoMergedShell && it.id !in decidedRefundIds
    }.sortedWith(
        compareByDescending<Transaction> { it.date }.thenBy { it.id },
    )

    /**
     * The refund the banner shows: the newest eligible one whose
     * snooze has run out. Snoozing one reveals the next; after a
     * week it returns — Later is never permanent.
     */
    fun bannerRefund(
        eligible: List<Transaction>,
        snoozedUntilMillis: Map<String, Long>,
        nowMillis: Long,
    ): Transaction? = eligible.firstOrNull {
        (snoozedUntilMillis[it.id] ?: Long.MIN_VALUE) <= nowMillis
    }

    fun bannerTitle(refund: Transaction, totalCount: Int): String {
        val amount = WidgetMoneyFormat.formatCents(abs(refund.amountCents))
        val merchant = refund.merchant.ifBlank { "Refund" }
        return if (totalCount > 1) {
            "$totalCount refunds need a home — $merchant $amount first"
        } else {
            "Refund needs a home — $merchant $amount"
        }
    }

    /** Later = snooze a week from now. */
    fun snoozedUntil(nowMillis: Long): Long = nowMillis + SNOOZE_MILLIS

    /**
     * Snooze map as one stored string, `id:epochMillis` pairs
     * sorted by id (the iOS UserDefaults shape). Malformed pairs
     * are dropped, never crash the banner.
     */
    fun encodeSnoozes(snoozedUntilMillis: Map<String, Long>): String =
        snoozedUntilMillis.entries.sortedBy { it.key }
            .joinToString(",") { "${it.key}:${it.value}" }

    fun decodeSnoozes(raw: String?): Map<String, Long> {
        if (raw.isNullOrEmpty()) return emptyMap()
        val out = LinkedHashMap<String, Long>()
        for (pair in raw.split(",")) {
            val parts = pair.split(":")
            if (parts.size == 2 && parts[0].isNotEmpty()) {
                parts[1].toLongOrNull()?.let { out[parts[0]] = it }
            }
        }
        return out
    }
}

/** One row of the Choose Where It Goes picker. */
data class RefundDestinationOption(
    val destination: String,
    val fundId: String?,
    val label: String,
    val effectNote: String,
)

/**
 * The destination picker rows (iOS `RefundDestinationPickerSheet`):
 * Spending, Tzedaka, Extra Spending, each active event fund by
 * name, and Pay Overspent (Past) only when there is debt — never
 * greyed. Each row names the money effect in plain words.
 */
fun refundDestinationOptions(
    activeEventFunds: List<EventFund>,
    hasDebt: Boolean,
): List<RefundDestinationOption> = buildList {
    add(
        RefundDestinationOption(
            destination = RefundDestinations.SPENDING,
            fundId = null,
            label = "Spending",
            effectNote = "Counts against this week's spending, as today",
        ),
    )
    add(
        RefundDestinationOption(
            destination = RefundDestinations.TZEDAKA,
            fundId = null,
            label = "Tzedaka",
            effectNote = "Goes back to Tzedaka",
        ),
    )
    add(
        RefundDestinationOption(
            destination = RefundDestinations.EXTRA_SPENDING,
            fundId = null,
            label = "Extra Spending",
            effectNote = "Goes to Extra Spending",
        ),
    )
    for (fund in activeEventFunds) {
        add(
            RefundDestinationOption(
                destination = RefundDestinations.EVENT_FUND,
                fundId = fund.id,
                label = fund.name,
                effectNote = "Goes to that event fund",
            ),
        )
    }
    if (hasDebt) {
        add(
            RefundDestinationOption(
                destination = RefundDestinations.DEBT,
                fundId = null,
                label = "Pay Overspent (Past)",
                effectNote = "Pays down Overspent (Past)",
            ),
        )
    }
}

/**
 * True while an event fund is live (iOS `EventFund.isActive`):
 * status 'active', not the Savings fund, end date not passed.
 * `today` is `YYYY-MM-DD` — ISO dates compare lexicographically.
 */
fun isActiveEventFund(fund: EventFund, today: String): Boolean {
    if (fund.kind == "savings") return false
    if (fund.status != "active") return false
    val ends = fund.endsOn ?: return true
    return ends >= today
}
