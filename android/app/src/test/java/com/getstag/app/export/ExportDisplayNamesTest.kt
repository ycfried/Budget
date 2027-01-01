package com.getstag.app.export

import com.getstag.app.data.FundKeys
import com.getstag.app.data.MerchantAlias
import com.getstag.app.data.MerchantDisplayResolver
import com.getstag.app.data.MerchantRule
import com.getstag.app.data.Transaction
import com.getstag.app.data.TransactionKinds
import com.getstag.app.data.TransactionSources
import com.getstag.app.data.TransactionStates
import org.junit.Assert.assertEquals
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayInputStream
import java.util.zip.ZipInputStream

/**
 * Export carries the household's own names: the real household
 * name on the statement, custom fund names in the Excel Fund
 * column and the charity chart, and merchant Show-as names
 * (rule + alias tier) in every format's rows.
 */
class ExportDisplayNamesTest {

    private val fundNames = mapOf(
        FundKeys.CHARITY to "Maaser",
        FundKeys.FUND to "Trips",
        FundKeys.SPENDING to "Weekly",
    )

    private val merchants = MerchantDisplayResolver(
        rules = listOf(
            MerchantRule(
                id = "rule-1",
                householdId = "household",
                patternText = "COMCAST XFINITY",
                matchType = "exact",
                displayName = "Xfinity",
                fixedKind = null,
                p2pMethod = null,
                expenseFrequency = null,
                scopeSuffixes = null,
                iconDomain = null,
                createdAt = null,
                sourceMerchant = null,
            ),
        ),
        aliases = listOf(
            MerchantAlias(
                id = null,
                householdId = "household",
                nameA = "COMCAST",
                nameB = "COMCAST XFINITY",
                confirmedBy = null,
                createdAt = null,
            ),
        ),
    )

    private fun txn(
        id: String,
        merchant: String,
        kind: String,
        amountCents: Int = 1234,
    ) = Transaction(
        id = id,
        householdId = "household",
        date = "2026-11-18",
        merchant = merchant,
        amountCents = amountCents,
        cardSuffix = "1005",
        source = TransactionSources.PLAID,
        state = TransactionStates.VERIFIED,
        kind = kind,
        fundAllocationCents = 0,
        excluded = false,
        excludeReason = "",
        late = false,
        externalId = null,
        dedupeHash = "hash-$id",
        originalPurchaseId = null,
        eventFundId = null,
        preExclusionState = null,
        plaidPendingTransactionId = null,
        plaidTransactionId = null,
        p2pMethod = null,
        logoUrl = null,
        createdAt = "2026-11-18T00:00:00Z",
    )

    private val rows = listOf(
        // Merged bank row: alias tier must name it Xfinity.
        txn("1", "COMCAST", TransactionKinds.CHARGE),
        txn("2", "CHARIDY", TransactionKinds.CHARITY, amountCents = 5000),
        txn("3", "HOTEL", TransactionKinds.FUND_CHARGE, amountCents = 9000),
    )

    private fun unzipText(bytes: ByteArray): String {
        val text = StringBuilder()
        ZipInputStream(ByteArrayInputStream(bytes)).use { zip ->
            var entry = zip.nextEntry
            while (entry != null) {
                text.append(zip.readBytes().toString(Charsets.UTF_8))
                entry = zip.nextEntry
            }
        }
        return text.toString()
    }

    @Test
    fun `statement rows use show-as merchant and real household name`() {
        val statement = TransactionExport.statement(
            transactions = rows,
            householdName = "Friedman Family",
            fundNames = fundNames,
            merchants = merchants,
        )
        assertEquals("Friedman Family", statement.householdName)
        assertEquals("XFINITY", statement.rows[0].merchant)
        // Charity chart carries the custom fund name, not Tzedaka.
        val chartTitles = statement.charts.map { it.title }
        assertTrue(chartTitles.contains("Maaser Share"))
        val sliceLabels = statement.charts.flatMap { chart ->
            chart.slices.map { it.label }
        }
        assertTrue(sliceLabels.contains("Maaser"))
    }

    @Test
    fun `excel fund column and merchant use custom names`() {
        val sheet = unzipText(
            TransactionExport.xlsxBytes(rows, fundNames, merchants),
        )
        assertTrue(sheet.contains("XFINITY"))
        assertTrue(sheet.contains("Weekly"))
        assertTrue(sheet.contains("Maaser"))
        assertTrue(sheet.contains("Trips"))
    }

    @Test
    fun `word document uses show-as merchant and household name`() {
        val document = unzipText(
            TransactionExport.docxBytes(
                transactions = rows,
                householdName = "Friedman Family",
                fundNames = fundNames,
                merchants = merchants,
            ),
        )
        assertTrue(document.contains("Friedman Family"))
        assertTrue(document.contains("XFINITY"))
    }

    @Test
    fun `merchant display without resolver is the readable form`() {
        assertEquals(
            "MOTTI BROOK",
            TransactionExport.merchantDisplay(
                txn("9", "CASH APP*MOTTI BROOK", TransactionKinds.CHARGE),
            ),
        )
        assertEquals(
            "XFINITY",
            TransactionExport.merchantDisplay(rows[0], merchants),
        )
    }

    @Test
    fun `fund name falls back when no custom name stored`() {
        assertEquals(
            "Extra Fund",
            TransactionExport.fundName(rows[2], emptyMap()),
        )
        assertEquals(
            "Trips",
            TransactionExport.fundName(rows[2], fundNames),
        )
        assertEquals(
            "Charity",
            TransactionExport.fundName(rows[1], emptyMap()),
        )
    }
}
