package com.getstag.app.ui.tour

// Seeded demo household for the walkthrough, mirroring iOS
// ios-clone/OnBudget/Tour/DemoHousehold.swift (owner, Dec 17, 2026):
// the tour runs on sample numbers so every step spotlights a real
// element — banner, duplicate, unlinked refund, event fund, debt —
// on every phone, and the real account is never read or touched.
// This dataset is pure local data: no client, no network, no writes.
//
// Numbers reconcile the way the real ones do: $400 allowance, $50
// weekly set-aside to Extra Spending, $25 debt payment, $161.09 of
// charges with a $42 unlinked refund applied, so $205.91 is left to
// spend. Tzedaka: two $2,400 paychecks at 10% set aside $480; $145
// given ($120 on card + $25 cash), $60 pending, $275 available.

/** One seeded demo transaction. Charges positive, money in negative. */
data class DemoTransaction(
    val merchant: String,
    val amountCents: Int,
    val kind: String,
    val pending: Boolean = false,
    val excluded: Boolean = false,
    /** True only for the unlinked refund the Home banner / Review show. */
    val unlinkedRefund: Boolean = false,
)

object DemoHousehold {
    const val HOUSEHOLD_NAME = "Demo Household"
    const val USER_NAME = "Demo User"
    const val SPOUSE_NAME = "Demo Spouse"
    const val INVITE_CODE = "DEMO42"

    // Fund display names match the walkthrough wording exactly.
    const val CHARITY_NAME = "Tzedaka"
    const val EXTRA_NAME = "Extra Spending"
    const val DEBT_NAME = "Overspent (Past)"

    // This week (compute-week figures from the iOS seed).
    const val BASE_ALLOWANCE_CENTS = 40_000
    const val WEEKLY_SET_ASIDE_CENTS = 5_000
    const val DEBT_PAYMENT_CENTS = 2_500
    const val GROSS_CHARGES_CENTS = 16_109
    const val REFUND_APPLIED_CENTS = 4_200
    const val NET_CHARGES_CENTS = GROSS_CHARGES_CENTS - REFUND_APPLIED_CENTS
    const val AVAILABLE_TO_SPEND_CENTS =
        BASE_ALLOWANCE_CENTS - WEEKLY_SET_ASIDE_CENTS - DEBT_PAYMENT_CENTS - NET_CHARGES_CENTS

    // Tzedaka.
    const val CHARITY_RATE_PERCENT = 10
    const val PAYCHECK_CENTS = 240_000
    const val CHARITY_SET_ASIDE_CENTS = 48_000 // two paychecks at 10%
    const val CHARITY_GIVEN_CENTS = 14_500 // $120 card + $25 cash
    const val CHARITY_PENDING_CENTS = 6_000
    const val CHARITY_AVAILABLE_CENTS =
        CHARITY_SET_ASIDE_CENTS - CHARITY_GIVEN_CENTS - CHARITY_PENDING_CENTS

    // Funds and debt.
    const val EXTRA_BALANCE_CENTS = 12_500 // 50 + 50 + 100 - 75
    const val DEBT_BALANCE_CENTS = 18_000
    const val EVENT_FUND_NAME = "Family Trip"
    const val EVENT_FUND_CAP_CENTS = 60_000
    const val EVENT_FUND_SPENT_CENTS = 21_000
    const val EVENT_FUND_LEFT_CENTS = EVENT_FUND_CAP_CENTS - EVENT_FUND_SPENT_CENTS
    const val SURPLUS_CENTS = 3_000 // last week's leftover -> Overspent (Past)

    /** Recognized merchants only, as on iOS — no generic monograms. */
    val transactions: List<DemoTransaction> = listOf(
        DemoTransaction("Whole Foods Market", 8_240, "charge"),
        DemoTransaction("Starbucks", 1_850, "charge"),
        DemoTransaction("CVS Pharmacy", 3_420, "charge"),
        DemoTransaction("Barnes & Noble", 2_599, "charge"),
        DemoTransaction("Amazon", -4_200, "refund", unlinkedRefund = true),
        DemoTransaction("Whole Foods Market", 2_315, "charge", pending = true),
        DemoTransaction("ADP Payroll", -PAYCHECK_CENTS, "income"),
        DemoTransaction("Chabad", 12_000, "charity"),
        DemoTransaction("United Way", 6_000, "charity", pending = true),
        // The possible duplicate pair Review asks about.
        DemoTransaction("Target", 4_599, "charge"),
        DemoTransaction("Target", 4_599, "charge"),
        DemoTransaction("Delta Air Lines", EVENT_FUND_SPENT_CENTS, "fund_charge"),
        DemoTransaction("The Home Depot", 7_500, "fund_charge"),
        DemoTransaction("Greystar", 150_000, "expense"),
        DemoTransaction("Chipotle", 2_400, "charge", excluded = true),
    )

    val members: List<Pair<String, String>> = listOf(
        USER_NAME to "Admin",
        SPOUSE_NAME to "Member",
    )

    /** "$205.91"; negative "-$42.00". Integer cents, never a float. */
    fun money(cents: Int): String {
        val sign = if (cents < 0) "-" else ""
        val abs = kotlin.math.abs(cents)
        val dollars = abs / 100
        val grouped = dollars.toString().reversed().chunked(3)
            .joinToString(",").reversed()
        return "$sign$$grouped.${(abs % 100).toString().padStart(2, '0')}"
    }
}

/** One rendered demo element: a card/row the tour can spotlight. */
data class DemoElement(val key: String, val title: String, val body: String)

/**
 * The demo layout: which elements each page / full-size popup shows,
 * in visual order. The Compose tour renders exactly these elements,
 * so a unit test can pin that every step's highlight is on screen —
 * the Android form of iOS WalkthroughDemoTests.
 */
object DemoLayout {
    private fun el(key: String, title: String, body: String) = DemoElement(key, title, body)

    private val home = listOf(
        el(
            "homeBanner", "Money moved",
            "Last week's leftover ${DemoHousehold.money(DemoHousehold.SURPLUS_CENTS)} " +
                "went to ${DemoHousehold.DEBT_NAME}. A ${DemoHousehold.money(4_200)} " +
                "Amazon refund needs a home.",
        ),
        el(
            "spendingHero", "Spending",
            "${DemoHousehold.money(DemoHousehold.AVAILABLE_TO_SPEND_CENTS)} left to spend " +
                "this week of ${DemoHousehold.money(DemoHousehold.BASE_ALLOWANCE_CENTS)}.",
        ),
        el(
            "charityCard", DemoHousehold.CHARITY_NAME,
            "${DemoHousehold.money(DemoHousehold.CHARITY_AVAILABLE_CENTS)} available to give.",
        ),
        el("recentRow", "Recent", "Whole Foods Market  ${DemoHousehold.money(8_240)}"),
    )

    private val weekly = listOf(
        el(
            "weeklyNumbers", "This Week",
            "Allowance ${DemoHousehold.money(DemoHousehold.BASE_ALLOWANCE_CENTS)} · " +
                "Set aside ${DemoHousehold.money(DemoHousehold.WEEKLY_SET_ASIDE_CENTS)} · " +
                "${DemoHousehold.DEBT_NAME} payment " +
                "${DemoHousehold.money(DemoHousehold.DEBT_PAYMENT_CENTS)} · " +
                "Spent ${DemoHousehold.money(DemoHousehold.NET_CHARGES_CENTS)} · " +
                "Left ${DemoHousehold.money(DemoHousehold.AVAILABLE_TO_SPEND_CENTS)}",
        ),
        el("weeklyAdjust", "Adjust This Week's Allowance", "This week only."),
        el("weeklySetNew", "Set New Allowance", "Every week from now on."),
        el("weeklyCalcRow", "Weekly Allowance Calculator", "Work it out from income and expenses."),
    )

    private val calculator = listOf(
        el(
            "calcSuggestion", "Suggested Weekly Allowance",
            DemoHousehold.money(DemoHousehold.BASE_ALLOWANCE_CENTS),
        ),
        el(
            "calcIncome", "Expected Income",
            "Paycheck ${DemoHousehold.money(480_000)} a month.",
        ),
        el(
            "calcExpenses", "Recurring Expenses",
            "Rent ${DemoHousehold.money(150_000)} · Electric ${DemoHousehold.money(12_000)} · " +
                "Phone ${DemoHousehold.money(8_000)} · Insurance ${DemoHousehold.money(15_000)}",
        ),
        el(
            "calcCharity", DemoHousehold.CHARITY_NAME,
            "${DemoHousehold.CHARITY_RATE_PERCENT}% of income is set aside.",
        ),
        el("calcHousehold", "Household and Lifestyle", "2 people · Comfortable."),
    )

    private val transactions = listOf(
        el("addButton", "+ Add", "Purchase, donation, or income."),
        el("searchBar", "Search", "Search your whole history."),
        el("filtersButton", "Filters", "Week, kind, card, or fund."),
        el("merchantsChip", "⋯ More", "Merchant Names and Export live here."),
        el(
            "needsReviewBanner", "Needs Review",
            "A possible duplicate and a refund to place.",
        ),
        el(
            "firstRow", "Whole Foods Market",
            "${DemoHousehold.money(8_240)} · Everyday Card · This week",
        ),
        el("secondRow", "Starbucks", "${DemoHousehold.money(1_850)} · Everyday Card"),
    )

    private val add = listOf(
        el("addPurchase", "Purchase", "What you bought, and how much it cost."),
        el("addDonation", "Donation", "A gift you gave in cash."),
        el("addIncome", "Record Income", "Money that came in, like a paycheck."),
    )

    private val export = listOf(
        el("exportChoices", "Format", "PDF · Excel · Word"),
        el("exportPreview", "Preview", "Exactly what the file will contain."),
    )

    private val review = listOf(
        el(
            "reviewDuplicates", "Possible Duplicates",
            "Target ${DemoHousehold.money(4_599)} twice, same day. Same Purchase or Separate?",
        ),
        el(
            "reviewRefunds", "Refunds",
            "Amazon ${DemoHousehold.money(-4_200)} is unlinked. Choose where the money goes.",
        ),
    )

    private val actions = listOf(
        el(
            "actionsCounting", "Counts As",
            "Purchase · Income · ${DemoHousehold.CHARITY_NAME} · Expense · Split · Edit Merchant",
        ),
        el(
            "actionsSplitFields", "Split",
            "${DemoHousehold.CHARITY_NAME} amount · Exclude amount · the rest is Spending.",
        ),
        el(
            "merchantEditorFields", "Merchant Rule",
            "Name: Whole Foods Market · Show as: Whole Foods Market · Icon",
        ),
        el("actionsRemove", "Remove", "Exclude, or Delete to the Trash."),
        el(
            "actionsTagFund", "Spending Fund",
            "Regular Spending · ${DemoHousehold.EXTRA_NAME} · ${DemoHousehold.EVENT_FUND_NAME}",
        ),
    )

    private val funds = listOf(
        el("addEventFund", "+ Add New Fund", "Name, cap, and dates."),
        el(
            "spendingCard", "Spending",
            "${DemoHousehold.money(DemoHousehold.AVAILABLE_TO_SPEND_CENTS)} left this week.",
        ),
        el(
            "savingsCard", DemoHousehold.EXTRA_NAME,
            "${DemoHousehold.money(DemoHousehold.EXTRA_BALANCE_CENTS)} for a specific " +
                "purchase, or a week that goes over.",
        ),
        el(
            "extraSetAside", "Weekly Set-Aside",
            "On · ${DemoHousehold.money(DemoHousehold.WEEKLY_SET_ASIDE_CENTS)} a week.",
        ),
        el("savingsActions", "Add Money · Take Money Out", "Any time."),
        el(
            "charityBreakdown", DemoHousehold.CHARITY_NAME,
            "Available ${DemoHousehold.money(DemoHousehold.CHARITY_AVAILABLE_CENTS)} · " +
                "Given ${DemoHousehold.money(DemoHousehold.CHARITY_GIVEN_CENTS)} · " +
                "Pending ${DemoHousehold.money(DemoHousehold.CHARITY_PENDING_CENTS)}",
        ),
        el(
            "charityRules", "Default ${DemoHousehold.CHARITY_NAME} Rate",
            "${DemoHousehold.CHARITY_RATE_PERCENT}% — set 0% to pause.",
        ),
        el(
            "charityActions",
            "Add to ${DemoHousehold.CHARITY_NAME} · Record a Donation",
            "Extra in, or a cash gift out.",
        ),
        el(
            "debtCard", DemoHousehold.DEBT_NAME,
            "${DemoHousehold.money(DemoHousehold.DEBT_BALANCE_CENTS)} still owed " +
                "from past weeks.",
        ),
        el(
            "debtRule", "Payment Rule",
            "Fixed ${DemoHousehold.money(DemoHousehold.DEBT_PAYMENT_CENTS)} a week, " +
                "before you spend.",
        ),
        el(
            "surplusChoice", "Leftover at Week Close",
            "Goes to ${DemoHousehold.DEBT_NAME}.",
        ),
        el(
            "debtActions", "Pay Down · Adjust",
            "From ${DemoHousehold.EXTRA_NAME} or this week's allowance.",
        ),
        el(
            "eventFundCard", DemoHousehold.EVENT_FUND_NAME,
            "${DemoHousehold.money(DemoHousehold.EVENT_FUND_LEFT_CENTS)} left of " +
                "${DemoHousehold.money(DemoHousehold.EVENT_FUND_CAP_CENTS)}.",
        ),
    )

    private val settings = listOf(
        el(
            "householdInvite", "Household Invite Code",
            "${DemoHousehold.INVITE_CODE} · Copy · Share",
        ),
        el(
            "householdMembers", "Members",
            DemoHousehold.members.joinToString(" · ") { "${it.first} (${it.second})" },
        ),
        el("bankConnection", "Bank Connection", "Chase · Connected"),
        el("bankSyncButton", "Sync", "Last synced 10 minutes ago."),
        el("emailAlerts", "Email Alerts", "Gmail · Connected (optional)"),
        el(
            "helpCard", "App Walkthrough",
            "Replay Tutorial — it always runs in the demo household.",
        ),
    )

    /** Every element the step's page/popup can show, in visual order. */
    fun elementsFor(step: TourStep): List<DemoElement> = when (step.sheet) {
        TourSheet.Weekly -> weekly
        TourSheet.Calculator -> calculator
        TourSheet.Add -> add
        TourSheet.Export -> export
        TourSheet.Actions -> actions
        TourSheet.Review -> review
        TourSheet.Settings -> settings
        TourSheet.None -> when (step.page) {
            TourPage.Home -> home
            TourPage.Transactions -> transactions
            TourPage.Funds -> funds
            TourPage.Settings -> settings
        }
    }

    /**
     * The elements actually rendered for a step: the whole page when
     * it fits, otherwise a window around the highlighted element so
     * the spotlight target is always on screen (Funds has 13 cards).
     */
    fun visibleElements(step: TourStep, maxVisible: Int = 6): List<DemoElement> {
        val all = elementsFor(step)
        if (all.size <= maxVisible) return all
        val focus = all.indexOfFirst {
            it.key == step.highlight || it.key == step.secondaryHighlight
        }
        if (focus < 0) return all.take(maxVisible)
        val start = (focus - maxVisible / 2).coerceIn(0, all.size - maxVisible)
        return all.subList(start, start + maxVisible)
    }

    /** Popup title for sheet steps; null on plain pages. */
    fun sheetTitle(sheet: TourSheet): String? = when (sheet) {
        TourSheet.None -> null
        TourSheet.Weekly -> "Weekly Allowance"
        TourSheet.Calculator -> "Weekly Allowance Calculator"
        TourSheet.Add -> "Add"
        TourSheet.Export -> "Export"
        TourSheet.Actions -> "Actions"
        TourSheet.Review -> "Review"
        TourSheet.Settings -> "Settings"
    }
}
