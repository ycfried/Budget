package com.getstag.app.widget

/**
 * Pure-Kotlin widget model + money formatting (no Android imports, so
 * it is unit-testable on the JVM — see WidgetMoneyFormatTest).
 *
 * The widget shows exactly two figures, in this order, always:
 * Spending left (the star) and Tzedaka available (second). Extra
 * Spending is deliberately not on the widget.
 *
 * A null figure means "the app has not cached a value yet" and must
 * render as [WidgetText.NO_VALUE] — never as $0.00. A missing/failed
 * read dressed up as zero is the one lie this widget must not tell;
 * a real cached zero still shows $0.00.
 */
data class WidgetSnapshot(
    val spendingLeftCents: Int? = null,
    val tzedakaAvailableCents: Int? = null,
    /** Epoch millis when the app wrote the cache; 0 = never written. */
    val updatedAtMillis: Long = 0L,
) {
    val hasValues: Boolean
        get() = spendingLeftCents != null || tzedakaAvailableCents != null
}

object WidgetText {
    const val SPENDING_LABEL = "Spending left"
    const val TZEDAKA_LABEL = "Tzedaka available"
    const val NO_VALUE = "—"
    const val OPEN_APP_HINT = "Open STAGE to see your budget"
    const val TAP_HINT = "Tap to open STAGE"

    fun spendingAmount(snapshot: WidgetSnapshot): String =
        snapshot.spendingLeftCents?.let(WidgetMoneyFormat::formatCents) ?: NO_VALUE

    fun tzedakaAmount(snapshot: WidgetSnapshot): String =
        snapshot.tzedakaAvailableCents?.let(WidgetMoneyFormat::formatCents) ?: NO_VALUE

    fun hint(snapshot: WidgetSnapshot): String =
        if (snapshot.hasValues) TAP_HINT else OPEN_APP_HINT
}

/**
 * Money is signed integer cents everywhere in STAGE (see Models.kt).
 * Format is fixed and locale-independent so the widget, tests, and
 * any future surface agree character-for-character:
 * `$0.00`, `$12.34`, `$1,234.56`, `-$12.34` (minus before the $).
 * Cents are always shown — the widget figure must match Home/Funds
 * exactly, not a rounded whole-dollar version of it.
 */
object WidgetMoneyFormat {
    fun formatCents(cents: Int): String {
        // Widen first so Int.MIN_VALUE negates safely.
        val total = cents.toLong()
        val sign = if (total < 0) "-" else ""
        val abs = if (total < 0) -total else total
        val dollars = abs / 100
        val remainder = (abs % 100).toInt()
        val centsPart = if (remainder < 10) "0$remainder" else remainder.toString()
        return "$sign\$${groupThousands(dollars)}.$centsPart"
    }

    private fun groupThousands(value: Long): String {
        val digits = value.toString()
        if (digits.length <= 3) return digits
        val out = StringBuilder()
        var index = digits.length % 3
        if (index > 0) out.append(digits, 0, index)
        while (index < digits.length) {
            if (out.isNotEmpty()) out.append(',')
            out.append(digits, index, index + 3)
            index += 3
        }
        return out.toString()
    }
}
