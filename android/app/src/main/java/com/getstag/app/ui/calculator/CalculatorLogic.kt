package com.getstag.app.ui.calculator

import java.math.BigDecimal
import java.math.RoundingMode
import java.util.Locale
import kotlin.math.roundToInt

/**
 * Weekly Allowance Calculator math (owner, Jan 1, 2027 —
 * cross-platform parity with iOS `CalculatorBreakdown` in
 * FundsView.swift). Spending is RESIDUAL — what you can afford
 * after everything else — never an independent "need":
 *
 *   income − Tzedaka (off FIRST) − recurring bills
 *          − savings plan − kept back (Spending Style)
 *          = total spending you can afford
 *
 * The weekly spending headline INCLUDES the Extra Spending
 * set-aside (owner voice, Jan 1, 2027 — Extra is part of
 * regular spending, never counted again on top): of the
 * total, the set-aside is the Extra portion and the rest is
 * regular spending. "Needed each month" is Tzedaka + bills
 * + savings + total spending (Extra once, inside spending).
 * Kept back is NOT needed (owner, Jan 1,
 * 2027 — "the holdback isn't needed on your account"), so
 * holding back more lowers spending AND Needed. Removing
 * Tzedaka moves that money into spending, it never RAISES
 * Needed. Needed exceeds income ONLY when the fixed
 * allocations already exceed it — then it is a red problem,
 * the excess is named as a shortfall, and spending is $0.
 *
 * Weekly = monthly × 12/52, monthly = weekly × 52/12 — the one
 * month length the Calculator uses everywhere (not 4.33).
 * Pure math, no view state — pinned by CalculatorLogicTest.
 */

/** How often a calculator item repeats (raw server strings). */
enum class CalculatorFrequency(val raw: String, val displayName: String, val shortSuffix: String) {
    WEEKLY("weekly", "Weekly", "/wk"),
    MONTHLY("monthly", "Monthly", "/mo"),
    QUARTERLY("quarterly", "Quarterly", "/qtr"),
    YEARLY("yearly", "Yearly", "/yr"),
    ONE_TIME("one_time", "One-Time", "");

    /** How many of this frequency fit in one month. */
    val monthlyFactor: Double
        get() = when (this) {
            WEEKLY -> 52.0 / 12.0
            MONTHLY -> 1.0
            QUARTERLY -> 1.0 / 3.0
            YEARLY -> 1.0 / 12.0
            ONE_TIME -> 0.0
        }

    companion object {
        fun fromRaw(raw: String): CalculatorFrequency =
            entries.firstOrNull { it.raw == raw } ?: MONTHLY

        /** Frequencies an income source can be entered at. */
        val incomeChoices: List<CalculatorFrequency> =
            listOf(WEEKLY, MONTHLY, QUARTERLY, YEARLY)
    }
}

/** An amount per occurrence, as its monthly cost in cents. */
fun monthlyCents(amountCents: Int, frequency: CalculatorFrequency): Int =
    (amountCents * frequency.monthlyFactor).roundToInt()

fun monthlyCents(amountCents: Int, frequencyRaw: String): Int =
    monthlyCents(amountCents, CalculatorFrequency.fromRaw(frequencyRaw))

/**
 * Spending Style holdback presets (iOS `LifestyleHoldback`):
 * the keep-back percent is explicit on each stop so the word
 * and the number agree.
 */
enum class SpendingStyle(val raw: String, val percent: Double, val displayName: String) {
    CAREFUL("minimalist", 10.0, "Careful — keeps 10% back"),
    REGULAR("regular", 5.0, "Regular — keeps 5% back"),
    BIG_SPENDER("loose", 0.0, "Big spender — keeps 0% back"),
    CUSTOM("custom", 0.0, "Custom");

    /** "Regular · 5%" for the kept-back breakdown line. */
    fun shortLabel(holdbackPercent: Double): String {
        val name = when (this) {
            CAREFUL -> "Careful"
            REGULAR -> "Regular"
            BIG_SPENDER -> "Big spender"
            CUSTOM -> "Custom"
        }
        val pct = if (holdbackPercent == holdbackPercent.roundToInt().toDouble()) {
            "${holdbackPercent.roundToInt()}%"
        } else {
            String.format(Locale.US, "%.1f%%", holdbackPercent)
        }
        return "$name · $pct"
    }

    companion object {
        fun fromRaw(raw: String?): SpendingStyle =
            entries.firstOrNull { it.raw == raw } ?: REGULAR
    }
}

/**
 * The holdback in effect: the picked style's preset — except
 * Custom, which reads its own % field and falls back to
 * Regular 5% until a valid % is typed (iOS behaviour).
 */
fun holdbackPercent(style: SpendingStyle, customPercentText: String): Double =
    if (style == SpendingStyle.CUSTOM) {
        parsePercent(customPercentText) ?: SpendingStyle.REGULAR.percent
    } else {
        style.percent
    }

/**
 * Expected Tzedaka for the month, in cents. Blank means "use
 * my rate" — the household charity rate, 10% (1000 bp) when
 * never set — while an explicit typed 0 stays $0 (owner,
 * Jan 1, 2027). Unparseable text is $0, as on iOS.
 */
fun charityCents(monthlyIncomeCents: Int, overrideText: String, rateBp: Int?): Int {
    if (overrideText.isBlank()) {
        val bp = rateBp ?: 1000
        return (monthlyIncomeCents.toDouble() * bp / 10000.0).roundToInt()
    }
    return parseDollarsToCents(overrideText) ?: 0
}

/** Parses a typed dollar amount ("1,234.56", "$75") to cents. */
fun parseDollarsToCents(raw: String): Int? {
    val cleaned = raw.trim().removePrefix("$").replace(",", "")
    if (cleaned.isEmpty()) return null
    return try {
        BigDecimal(cleaned).setScale(2, RoundingMode.HALF_UP)
            .movePointRight(2).intValueExact()
    } catch (_: Exception) {
        null
    }
}

/** Parses a typed percent ("7", "7.5%"); null when invalid. */
fun parsePercent(raw: String): Double? {
    val cleaned = raw.trim().removeSuffix("%").trim()
    if (cleaned.isEmpty()) return null
    val value = cleaned.toDoubleOrNull() ?: return null
    return if (value in 0.0..100.0) value else null
}

/**
 * Every figure the Calculator shows, derived in ONE place from
 * the same inputs and the same formula as iOS. The rows
 * reconcile top-to-bottom in presentation order: Income,
 * Tzedaka, Left after Tzedaka, recurring bills, savings plan,
 * kept back, Spending you can afford (incl. Extra portion).
 */
data class CalculatorBreakdown(
    val monthlyIncomeCents: Int,
    val charityCents: Int,
    val monthlyChargesCents: Int,
    /** Income minus Tzedaka, before bills/spending. */
    val afterCharityMonthlyCents: Int,
    val monthlyRemainderCents: Int,
    val leftoverWeeklyCents: Int,
    val setAsideWeeklyCents: Int,
    val savingsPlanWeeklyCents: Int,
    val keptBackWeeklyCents: Int,
    /** Total weekly spending incl. the Extra set-aside portion. */
    val suggestedWeeklyCents: Int,
    val perPersonWeeklyCents: Int,
    val monthlySpendingCents: Int,
    /**
     * What the month needs — Tzedaka + bills + savings +
     * total spending (Extra once, inside spending). Kept
     * back excluded: it is not needed.
     */
    val neededMonthlyCents: Int,
    /**
     * How far the allocations before spending exceed income
     * each month (0 when they fit). Named plainly in the UI;
     * spending shrinks first.
     */
    val shortfallMonthlyCents: Int,
) {
    /** The Extra portion inside the weekly total. */
    val extraPortionWeeklyCents: Int
        get() = minOf(setAsideWeeklyCents, suggestedWeeklyCents)

    /** Regular weekly spending: total minus its Extra portion. */
    val regularWeeklyCents: Int
        get() = suggestedWeeklyCents - extraPortionWeeklyCents

    val incomeWeeklyCents: Int get() = weeklyFromMonthly(monthlyIncomeCents)
    val charityWeeklyCents: Int get() = weeklyFromMonthly(charityCents)
    val chargesWeeklyCents: Int get() = weeklyFromMonthly(monthlyChargesCents)
    val afterCharityWeeklyCents: Int get() = weeklyFromMonthly(afterCharityMonthlyCents)

    /** The charity amount as a percent of income; null with no income. */
    val charityPercentText: String?
        get() {
            if (monthlyIncomeCents <= 0) return null
            val pct = charityCents.toDouble() / monthlyIncomeCents * 100.0
            return if (pct == pct.roundToInt().toDouble()) {
                "${pct.roundToInt()}%"
            } else {
                String.format(Locale.US, "%.1f%%", pct)
            }
        }

    companion object {
        /** Monthly -> weekly (×12/52), the Calculator's one conversion. */
        fun weeklyFromMonthly(cents: Int): Int =
            (cents * 12.0 / 52.0).roundToInt()

        /** Weekly -> monthly (×52/12). */
        fun monthlyFromWeekly(cents: Int): Int =
            (cents * 52.0 / 12.0).roundToInt()

        fun make(
            monthlyIncomeCents: Int,
            charityCents: Int,
            monthlyChargesCents: Int,
            holdbackPercent: Double,
            setAsideWeeklyCents: Int,
            savingsPlanWeeklyCents: Int,
            householdSize: Int,
        ): CalculatorBreakdown {
            val remainder = monthlyIncomeCents - charityCents - monthlyChargesCents
            val leftoverWeekly = weeklyFromMonthly(remainder)
            val afterHoldback =
                (leftoverWeekly * (1.0 - holdbackPercent / 100.0)).roundToInt()
            val keptBack = maxOf(0, leftoverWeekly - afterHoldback)
            // Total affordable spending floors at $0 (owner,
            // Jan 1, 2027) — never negative. The Extra
            // set-aside is NOT subtracted: it is a portion OF
            // this total, not on top of it.
            val suggested = maxOf(0, afterHoldback - savingsPlanWeeklyCents)
            val perPerson = if (householdSize > 0) {
                (suggested.toDouble() / householdSize).roundToInt()
            } else {
                suggested
            }
            val monthlySpending = monthlyFromWeekly(maxOf(0, suggested))
            // Needed = Tzedaka + bills + savings plan + total
            // spending, Extra counted ONCE inside spending.
            // Only when the total cannot cover the fixed Extra
            // set-aside does the uncovered Extra stand alone
            // (the red shortfall case). Kept back excluded.
            val spendingAllocMonthly =
                monthlyFromWeekly(maxOf(suggested, setAsideWeeklyCents))
            val allocationsMonthly = spendingAllocMonthly + monthlyChargesCents +
                charityCents +
                monthlyFromWeekly(savingsPlanWeeklyCents)
            // Needed > income ONLY when fixed allocations
            // exceed income (spending floored at $0) — then it
            // is a red problem, shortfall named. <=$1 excess
            // is rounding.
            val excess = allocationsMonthly - maxOf(0, monthlyIncomeCents)
            val needed = if (excess > 100) allocationsMonthly
                else minOf(allocationsMonthly, maxOf(0, monthlyIncomeCents))
            val shortfall = if (excess > 100) excess else 0
            return CalculatorBreakdown(
                monthlyIncomeCents = monthlyIncomeCents,
                charityCents = charityCents,
                monthlyChargesCents = monthlyChargesCents,
                afterCharityMonthlyCents = monthlyIncomeCents - charityCents,
                monthlyRemainderCents = remainder,
                leftoverWeeklyCents = leftoverWeekly,
                setAsideWeeklyCents = setAsideWeeklyCents,
                savingsPlanWeeklyCents = savingsPlanWeeklyCents,
                keptBackWeeklyCents = keptBack,
                suggestedWeeklyCents = suggested,
                perPersonWeeklyCents = perPerson,
                monthlySpendingCents = monthlySpending,
                neededMonthlyCents = needed,
                shortfallMonthlyCents = shortfall,
            )
        }
    }
}
