package com.getstag.app.ui.calculator

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Weekly Allowance Calculator math (owner, Jan 1, 2027 —
 * Android parity with iOS CalculatorBreakdown): Tzedaka comes
 * off FIRST, spending is the residual you can afford, "Needed
 * each month" is Tzedaka + bills + savings + total spending
 * (Extra once, inside spending) — kept back is NOT needed,
 * so holding back more
 * lowers spending AND Needed. Removing Tzedaka never raises
 * Needed. Needed exceeds income only when fixed allocations
 * already exceed it (red, shortfall named, spending $0).
 * Pure logic, no network.
 */
class CalculatorLogicTest {

    // $10,000/mo income, $3,000 bills, $75/wk set-aside,
    // $50/wk savings, Regular (5% kept back), 2 people.
    private fun breakdown(charityCents: Int) = CalculatorBreakdown.make(
        monthlyIncomeCents = 1_000_000,
        charityCents = charityCents,
        monthlyChargesCents = 300_000,
        holdbackPercent = 5.0,
        setAsideWeeklyCents = 7_500,
        savingsPlanWeeklyCents = 5_000,
        householdSize = 2,
    )

    @Test
    fun `needed excludes kept back and stays under income`() {
        val result = breakdown(charityCents = 100_000) // 10% of income
        assertEquals(900_000, result.afterCharityMonthlyCents)
        // Weekly spending includes the $75 Extra portion:
        // total $1,265.39, regular $1,190.39.
        assertEquals(126_539, result.suggestedWeeklyCents)
        assertEquals(7_500, result.extraPortionWeeklyCents)
        assertEquals(119_039, result.regularWeeklyCents)
        assertEquals(548_336, result.monthlySpendingCents)
        // Needed = Tzedaka + bills + savings + total
        // spending; the $69.23/wk kept back is not needed,
        // so Needed sits ~$300/mo below income.
        assertEquals(6_923, result.keptBackWeeklyCents)
        assertEquals(970_003, result.neededMonthlyCents)
        assertTrue(result.neededMonthlyCents < 1_000_000)
        assertEquals(0, result.shortfallMonthlyCents)
    }

    @Test
    fun `removing tzedaka does not raise needed`() {
        val withCharity = breakdown(charityCents = 100_000)
        val withoutCharity = breakdown(charityCents = 0)
        // The Tzedaka money moves into affordable spending…
        assertTrue(
            withoutCharity.suggestedWeeklyCents > withCharity.suggestedWeeklyCents,
        )
        // …so Needed holds or falls instead of rising.
        assertTrue(withoutCharity.neededMonthlyCents <= withCharity.neededMonthlyCents)
        assertTrue(withoutCharity.neededMonthlyCents <= 1_000_000)
    }

    @Test
    fun `needed over income only when fixed allocations exceed it`() {
        // $2,000 income against $2,500 bills + $200 Tzedaka +
        // $75/wk Extra + $50/wk savings: spending shrinks below
        // zero, Needed stops at income, shortfall is named.
        val result = CalculatorBreakdown.make(
            monthlyIncomeCents = 200_000,
            charityCents = 20_000,
            monthlyChargesCents = 250_000,
            holdbackPercent = 5.0,
            setAsideWeeklyCents = 7_500,
            savingsPlanWeeklyCents = 5_000,
            householdSize = 1,
        )
        assertEquals(324_167, result.neededMonthlyCents)
        assertEquals(0, result.suggestedWeeklyCents)
        assertEquals(0, result.monthlySpendingCents)
        assertEquals(124_167, result.shortfallMonthlyCents)
        // Nothing to keep back from a negative remainder.
        assertEquals(0, result.keptBackWeeklyCents)
    }

    @Test
    fun `spending never negative and shortfall only over income`() {
        val cases = listOf(
            // income, charity, bills, holdback%, set-aside/wk, savings/wk
            listOf(0, 0, 100_000, 5, 0, 0),
            listOf(100_000, 10_000, 90_000, 10, 7_500, 5_000),
            listOf(500_000, 50_000, 100_000, 0, 0, 0),
            listOf(333_333, 33_333, 111_111, 7, 3_333, 2_222),
            listOf(1_000_000, 1_000_000, 0, 5, 0, 0),
        )
        for (case in cases) {
            val income = case[0]
            val result = CalculatorBreakdown.make(
                monthlyIncomeCents = income,
                charityCents = case[1],
                monthlyChargesCents = case[2],
                holdbackPercent = case[3].toDouble(),
                setAsideWeeklyCents = case[4],
                savingsPlanWeeklyCents = case[5],
                householdSize = 3,
            )
            assertTrue(result.suggestedWeeklyCents >= 0)
            if (result.neededMonthlyCents > maxOf(0, income) + 100) {
                assertTrue(result.shortfallMonthlyCents > 0)
                assertEquals(0, result.suggestedWeeklyCents)
            }
        }
    }

    @Test
    fun `charity defaults to household rate and explicit zero stays zero`() {
        // Blank = the household rate (10% when never set).
        assertEquals(100_000, charityCents(1_000_000, "", rateBp = null))
        assertEquals(100_000, charityCents(1_000_000, "  ", rateBp = 1000))
        assertEquals(150_000, charityCents(1_000_000, "", rateBp = 1500))
        // An explicit typed 0 means $0, never the rate.
        assertEquals(0, charityCents(1_000_000, "0", rateBp = 1000))
        assertEquals(0, charityCents(1_000_000, "0.00", rateBp = null))
        // A typed amount wins over the rate.
        assertEquals(50_000, charityCents(1_000_000, "500", rateBp = 1000))
    }

    @Test
    fun `weekly and monthly convert by 12 over 52`() {
        assertEquals(23_077, CalculatorBreakdown.weeklyFromMonthly(100_000))
        assertEquals(100_000, CalculatorBreakdown.monthlyFromWeekly(23_077))
        // $160/wk is $693.33/mo, not the 4.33 approximation.
        assertEquals(69_333, monthlyCents(16_000, CalculatorFrequency.WEEKLY))
        assertEquals(30_000, monthlyCents(90_000, CalculatorFrequency.QUARTERLY))
        assertEquals(10_000, monthlyCents(120_000, CalculatorFrequency.YEARLY))
        assertEquals(0, monthlyCents(50_000, CalculatorFrequency.ONE_TIME))
        assertEquals(25_000, monthlyCents(25_000, "monthly"))
    }

    @Test
    fun `spending style holdback presets and custom fallback`() {
        assertEquals(10.0, holdbackPercent(SpendingStyle.CAREFUL, ""), 0.0)
        assertEquals(5.0, holdbackPercent(SpendingStyle.REGULAR, ""), 0.0)
        assertEquals(0.0, holdbackPercent(SpendingStyle.BIG_SPENDER, ""), 0.0)
        assertEquals(7.5, holdbackPercent(SpendingStyle.CUSTOM, "7.5"), 0.0)
        // Custom with nothing valid typed falls back to Regular.
        assertEquals(5.0, holdbackPercent(SpendingStyle.CUSTOM, ""), 0.0)
        assertEquals(5.0, holdbackPercent(SpendingStyle.CUSTOM, "abc"), 0.0)
        assertEquals("Regular · 5%", SpendingStyle.REGULAR.shortLabel(5.0))
    }

    @Test
    fun `per person splits the affordable spending`() {
        val result = breakdown(charityCents = 100_000)
        assertEquals(63_270, result.perPersonWeeklyCents)
        assertEquals("10%", result.charityPercentText)
        val noIncome = CalculatorBreakdown.make(
            monthlyIncomeCents = 0,
            charityCents = 0,
            monthlyChargesCents = 0,
            holdbackPercent = 5.0,
            setAsideWeeklyCents = 0,
            savingsPlanWeeklyCents = 0,
            householdSize = 1,
        )
        assertNull(noIncome.charityPercentText)
        assertEquals(0, noIncome.neededMonthlyCents)
    }

    @Test
    fun `more holdback lowers spending and needed`() {
        // Owner, Jan 1, 2027: "the holdback isn't needed on
        // your account" — Regular 5% -> Custom 20%.
        val regular = breakdown(charityCents = 100_000)
        val custom = CalculatorBreakdown.make(
            monthlyIncomeCents = 1_000_000,
            charityCents = 100_000,
            monthlyChargesCents = 300_000,
            holdbackPercent = 20.0,
            setAsideWeeklyCents = 7_500,
            savingsPlanWeeklyCents = 5_000,
            householdSize = 2,
        )
        assertTrue(custom.keptBackWeeklyCents > regular.keptBackWeeklyCents)
        assertTrue(custom.suggestedWeeklyCents < regular.suggestedWeeklyCents)
        assertTrue(custom.neededMonthlyCents < regular.neededMonthlyCents)
        assertEquals(0, custom.shortfallMonthlyCents)
    }

    @Test
    fun `extra set aside is a portion not on top`() {
        // Owner voice, Jan 1, 2027: raising Extra moves money
        // from regular spending into the Extra portion — total
        // spending and Needed do not move.
        val base = breakdown(charityCents = 100_000)
        val moreExtra = CalculatorBreakdown.make(
            monthlyIncomeCents = 1_000_000,
            charityCents = 100_000,
            monthlyChargesCents = 300_000,
            holdbackPercent = 5.0,
            setAsideWeeklyCents = 10_000,
            savingsPlanWeeklyCents = 5_000,
            householdSize = 2,
        )
        assertEquals(base.suggestedWeeklyCents, moreExtra.suggestedWeeklyCents)
        assertEquals(10_000, moreExtra.extraPortionWeeklyCents)
        assertEquals(base.regularWeeklyCents - 2_500, moreExtra.regularWeeklyCents)
        assertEquals(base.neededMonthlyCents, moreExtra.neededMonthlyCents)
    }
}
