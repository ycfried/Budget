package com.getstag.app.ui.tour

// Seeded demo numbers for the walkthrough. The tour renders the
// REAL screens on the in-memory DemoTransport seeded with these
// figures — banner, duplicate, unlinked refund, event fund, debt —
// and the real account is never read or touched.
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
