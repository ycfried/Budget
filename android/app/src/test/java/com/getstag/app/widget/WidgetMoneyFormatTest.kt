package com.getstag.app.widget

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Test

/** Pins the exact money format: cents always shown, thousands
 *  grouped, minus before the $. The widget figure must match
 *  Home/Funds character-for-character. */
class WidgetMoneyFormatTest {

    @Test
    fun `zero is a real cached zero`() {
        assertEquals("$0.00", WidgetMoneyFormat.formatCents(0))
    }

    @Test
    fun `cents are always shown and zero-padded`() {
        assertEquals("$0.01", WidgetMoneyFormat.formatCents(1))
        assertEquals("$0.05", WidgetMoneyFormat.formatCents(5))
        assertEquals("$0.50", WidgetMoneyFormat.formatCents(50))
        assertEquals("$0.99", WidgetMoneyFormat.formatCents(99))
        assertEquals("$1.00", WidgetMoneyFormat.formatCents(100))
        assertEquals("$12.34", WidgetMoneyFormat.formatCents(1234))
        assertEquals("$400.00", WidgetMoneyFormat.formatCents(40_000))
    }

    @Test
    fun `thousands are grouped`() {
        assertEquals("$999.99", WidgetMoneyFormat.formatCents(99_999))
        assertEquals("$1,000.00", WidgetMoneyFormat.formatCents(100_000))
        assertEquals("$1,234.56", WidgetMoneyFormat.formatCents(123_456))
        assertEquals("$12,345.67", WidgetMoneyFormat.formatCents(1_234_567))
        assertEquals("$1,234,567.89", WidgetMoneyFormat.formatCents(123_456_789))
    }

    @Test
    fun `negative puts the minus before the dollar sign`() {
        assertEquals("-$0.01", WidgetMoneyFormat.formatCents(-1))
        assertEquals("-$12.34", WidgetMoneyFormat.formatCents(-1234))
        assertEquals("-$1,261.00", WidgetMoneyFormat.formatCents(-126_100))
    }

    @Test
    fun `int extremes do not overflow`() {
        assertEquals("$21,474,836.47", WidgetMoneyFormat.formatCents(Int.MAX_VALUE))
        assertEquals("-$21,474,836.48", WidgetMoneyFormat.formatCents(Int.MIN_VALUE))
    }
}

/** A missing cache must never render as $0.00. */
class WidgetTextTest {

    @Test
    fun `labels are spending first tzedaka second`() {
        assertEquals("Spending left", WidgetText.SPENDING_LABEL)
        assertEquals("Tzedaka available", WidgetText.TZEDAKA_LABEL)
    }

    @Test
    fun `no cache shows a dash not zero`() {
        val empty = WidgetSnapshot()
        assertEquals("—", WidgetText.spendingAmount(empty))
        assertEquals("—", WidgetText.tzedakaAmount(empty))
        assertFalse(empty.hasValues)
        assertEquals("Open STAGE to see your budget", WidgetText.hint(empty))
    }

    @Test
    fun `cached zero shows zero not a dash`() {
        val zero = WidgetSnapshot(spendingLeftCents = 0, tzedakaAvailableCents = 0)
        assertEquals("$0.00", WidgetText.spendingAmount(zero))
        assertEquals("$0.00", WidgetText.tzedakaAmount(zero))
        assertEquals("Tap to open STAGE", WidgetText.hint(zero))
    }

    @Test
    fun `one missing figure does not hide the other`() {
        val partial = WidgetSnapshot(spendingLeftCents = 25_000)
        assertEquals("$250.00", WidgetText.spendingAmount(partial))
        assertEquals("—", WidgetText.tzedakaAmount(partial))
        assertEquals("Tap to open STAGE", WidgetText.hint(partial))
    }

    @Test
    fun `negative spending formats as overspent`() {
        val over = WidgetSnapshot(spendingLeftCents = -4_234, tzedakaAvailableCents = 10_050)
        assertEquals("-$42.34", WidgetText.spendingAmount(over))
        assertEquals("$100.50", WidgetText.tzedakaAmount(over))
    }
}
