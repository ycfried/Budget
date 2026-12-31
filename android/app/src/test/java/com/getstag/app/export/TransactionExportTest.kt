package com.getstag.app.export

import com.getstag.app.data.Transaction
import com.getstag.app.data.TransactionKinds
import com.getstag.app.data.TransactionSources
import com.getstag.app.data.TransactionStates
import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import java.io.ByteArrayInputStream
import java.util.zip.ZipInputStream

/**
 * Export formats are PDF / Excel / Word only (owner, Dec 14,
 * 2026 — CSV swapped out). The .xlsx/.docx packages are real
 * OOXML zips generated with no external dependency, mirroring
 * iOS `TransactionExport.swift`: same columns, same kind-based
 * sign rule, same totals.
 */
class TransactionExportTest {

    private fun txn(
        id: String = "1",
        date: String = "2026-11-18",
        merchant: String = "Coffee & Co <Downtown>",
        amountCents: Int = 1234,
        cardSuffix: String = "1005",
        source: String = TransactionSources.PLAID,
        state: String = TransactionStates.VERIFIED,
        kind: String = TransactionKinds.CHARGE,
        excluded: Boolean = false,
    ) = Transaction(
        id = id,
        householdId = "household",
        date = date,
        merchant = merchant,
        amountCents = amountCents,
        cardSuffix = cardSuffix,
        source = source,
        state = state,
        kind = kind,
        fundAllocationCents = 0,
        excluded = excluded,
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

    private fun unzip(bytes: ByteArray): Map<String, String> {
        val parts = mutableMapOf<String, String>()
        ZipInputStream(ByteArrayInputStream(bytes)).use { zip ->
            var entry = zip.nextEntry
            while (entry != null) {
                parts[entry.name] =
                    zip.readBytes().toString(Charsets.UTF_8)
                entry = zip.nextEntry
            }
        }
        return parts
    }

    @Test
    fun `formats are PDF Excel Word and never CSV`() {
        assertEquals(
            listOf("PDF", "Excel", "Word"),
            TransactionExportFormat.entries.map { it.label },
        )
        assertEquals(
            listOf("pdf", "xlsx", "docx"),
            TransactionExportFormat.entries.map { it.extension },
        )
        for (format in TransactionExportFormat.entries) {
            assertFalse(format.label.equals("CSV", ignoreCase = true))
            assertFalse(format.extension.equals("csv", ignoreCase = true))
            assertFalse(format.mimeType.contains("csv", ignoreCase = true))
            assertFalse(
                format.fileName(listOf(txn())).endsWith(".csv"),
            )
        }
    }

    @Test
    fun `file name carries the exported date range`() {
        val rows = listOf(
            txn(id = "1", date = "2026-12-14"),
            txn(id = "2", date = "2026-11-15"),
        )
        assertEquals(
            "STAGE-Transactions-2026-11-15-to-2026-12-14.xlsx",
            TransactionExportFormat.EXCEL.fileName(rows),
        )
        assertEquals(
            "STAGE-Transactions-2026-11-18.pdf",
            TransactionExportFormat.PDF.fileName(listOf(txn())),
        )
        assertEquals(
            "STAGE-Transactions-2026-12-31.docx",
            TransactionExportFormat.WORD.fileName(
                emptyList(),
                generatedDate = "2026-12-31",
            ),
        )
    }

    @Test
    fun `sign comes from kind not the stored value`() {
        // Income stores negative cents, reads as money in.
        val income = txn(
            amountCents = -7500,
            kind = TransactionKinds.INCOME,
        )
        assertEquals(7500, TransactionExport.displaySignedCents(income))
        assertEquals("+$75.00", TransactionExport.amountText(income))
        // Transfers flip: Plaid money-out positive reads negative.
        val transferOut = txn(
            amountCents = 10000,
            kind = TransactionKinds.TRANSFER,
        )
        assertEquals(
            -10000,
            TransactionExport.displaySignedCents(transferOut),
        )
        assertEquals("-$100.00", TransactionExport.amountText(transferOut))
        // A charge keeps its stored sign and reads bare.
        assertEquals("$12.34", TransactionExport.amountText(txn()))
        assertEquals("12.34", TransactionExport.amountDecimalText(txn()))
    }

    @Test
    fun `totals split by kind and excluded rows say so`() {
        val rows = listOf(
            txn(id = "1", amountCents = 1234),
            txn(
                id = "2",
                amountCents = -7500,
                kind = TransactionKinds.INCOME,
            ),
            txn(
                id = "3",
                amountCents = 500,
                kind = TransactionKinds.CHARITY,
                excluded = true,
            ),
        )
        val totals = TransactionExport.totals(rows)
        assertEquals(7500, totals.totalInCents)
        assertEquals(1734, totals.totalOutCents)
        assertEquals(5766, totals.netCents)
        assertEquals("Charity (Excluded)", TransactionExport.kindName(rows[2]))
        assertEquals("Bank", TransactionExport.sourceName(rows[0]))
        assertEquals("Spending", TransactionExport.fundName(rows[0]))
        assertEquals("••1005", TransactionExport.cardDisplay(rows[0]))
        assertEquals(
            "Cash",
            TransactionExport.cardDisplay(txn(cardSuffix = "0000")),
        )
    }

    @Test
    fun `xlsx is a real OOXML package with a live total`() {
        val rows = listOf(
            txn(id = "1"),
            txn(
                id = "2",
                date = "2026-11-19",
                merchant = "Payroll",
                amountCents = -7500,
                kind = TransactionKinds.INCOME,
            ),
        )
        val parts = unzip(TransactionExport.xlsxBytes(rows))
        assertEquals(
            setOf(
                "[Content_Types].xml",
                "_rels/.rels",
                "xl/workbook.xml",
                "xl/_rels/workbook.xml.rels",
                "xl/styles.xml",
                "xl/worksheets/sheet1.xml",
            ),
            parts.keys,
        )
        assertTrue(
            parts.getValue("[Content_Types].xml")
                .contains("spreadsheetml.sheet.main"),
        )
        assertTrue(
            parts.getValue("xl/workbook.xml")
                .contains("name=\"Transactions\""),
        )
        val sheet = parts.getValue("xl/worksheets/sheet1.xml")
        for (header in listOf(
            "Date", "Merchant", "Amount", "Kind", "Source", "Fund", "Card",
        )) {
            assertTrue("header $header", sheet.contains(">$header<"))
        }
        // Merchant uppercased and XML-escaped; amount numeric.
        assertTrue(sheet.contains("COFFEE &amp; CO &lt;DOWNTOWN&gt;"))
        assertTrue(sheet.contains("<v>12.34</v>"))
        assertTrue(sheet.contains("<v>75.00</v>"))
        // Real Excel date serial for 2026-11-18.
        assertEquals(46344L, TransactionExport.excelDateSerial("2026-11-18"))
        assertTrue(sheet.contains("<v>46344</v>"))
        // Bold Total row: live SUM with the cached value.
        assertTrue(sheet.contains(">Total<"))
        assertTrue(sheet.contains("<f>SUM(C2:C3)</f><v>87.34</v>"))
        // Frozen header row.
        assertTrue(sheet.contains("state=\"frozen\""))
    }

    @Test
    fun `docx is a real OOXML package with the statement`() {
        val rows = listOf(
            txn(id = "1"),
            txn(
                id = "2",
                date = "2026-11-19",
                merchant = "Payroll",
                amountCents = -7500,
                kind = TransactionKinds.INCOME,
            ),
        )
        val parts = unzip(
            TransactionExport.docxBytes(
                transactions = rows,
                householdName = "Friedman Household",
                generatedDate = "2026-12-31",
                filterLine = "Search: coffee",
            ),
        )
        assertEquals(
            setOf("[Content_Types].xml", "_rels/.rels", "word/document.xml"),
            parts.keys,
        )
        assertTrue(
            parts.getValue("[Content_Types].xml")
                .contains("wordprocessingml.document.main"),
        )
        val document = parts.getValue("word/document.xml")
        assertTrue(document.contains("S T A G E"))
        assertTrue(document.contains("TRANSACTION STATEMENT"))
        assertTrue(document.contains("Friedman Household"))
        assertTrue(document.contains("Nov 18, 2026 – Nov 19, 2026"))
        assertTrue(document.contains("Search: coffee"))
        assertTrue(document.contains("Generated Dec 31, 2026"))
        for (header in listOf("Date", "Merchant", "Amount", "Kind")) {
            assertTrue("header $header", document.contains(">$header<"))
        }
        assertTrue(document.contains("COFFEE &amp; CO &lt;DOWNTOWN&gt;"))
        assertTrue(document.contains("+$75.00"))
        assertTrue(document.contains("Total In    $75.00"))
        assertTrue(document.contains("Total Out    $12.34"))
        assertTrue(document.contains("Net    +$62.66"))
        // Header row repeats on every page.
        assertTrue(document.contains("<w:tblHeader"))
    }

    @Test
    fun `statement charts need two slices`() {
        val donationsOnly = listOf(
            txn(amountCents = 500, kind = TransactionKinds.CHARITY),
        )
        assertTrue(TransactionExport.charts(donationsOnly).isEmpty())
        val mixed = listOf(
            txn(id = "1", amountCents = 1234),
            txn(
                id = "2",
                amountCents = -7500,
                kind = TransactionKinds.INCOME,
            ),
            txn(id = "3", amountCents = 500, kind = TransactionKinds.CHARITY),
        )
        val titles = TransactionExport.charts(mixed).map { it.title }
        assertEquals(
            listOf("Money In vs Out", "Spending by Kind", "Tzedaka Share"),
            titles,
        )
    }
}
