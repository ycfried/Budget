package com.getstag.app.export

import com.getstag.app.data.MerchantDisplayResolver
import com.getstag.app.data.MerchantNameCleaning
import com.getstag.app.data.Transaction
import com.getstag.app.data.TransactionKinds
import com.getstag.app.data.TransactionSources
import com.getstag.app.data.TransactionStates
import java.io.ByteArrayOutputStream
import java.time.LocalDate
import java.time.ZoneId
import java.util.zip.ZipEntry
import java.util.zip.ZipOutputStream
import kotlin.math.abs

/**
 * Transaction export — the pure, unit-testable half, mirroring iOS
 * `OnBudgetKit/TransactionExport.swift`. Formats are PDF / Excel /
 * Word only (owner, Dec 14, 2026): there is deliberately no CSV
 * case anywhere in this file, so no UI can offer it.
 *
 * Amounts: the sign is derived from the kind rule, never copied
 * from the stored value — income rows store negative cents and
 * read as positive money in; transfers flip (Plaid stores
 * money-out positive, money-in negative); every other kind keeps
 * its stored sign. Labels are human-readable Title Case, never
 * raw enum values. Read-only: generators take the rows given and
 * never re-expand a filtered set.
 */
enum class TransactionExportFormat(
    val label: String,
    val extension: String,
    val mimeType: String,
) {
    PDF("PDF", "pdf", "application/pdf"),
    EXCEL(
        "Excel",
        "xlsx",
        "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
    ),
    WORD(
        "Word",
        "docx",
        "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
    ),
    ;

    /** "STAGE-Transactions-2026-11-15-to-2026-12-14.xlsx" — the
     * filename carries the exported set's own date range; one date
     * alone for a single day; the generated date when empty. */
    fun fileName(
        transactions: List<Transaction>,
        generatedDate: String = TransactionExport.todayString(),
    ): String {
        val dates = transactions.map { it.date }.sorted()
        val first = dates.firstOrNull()
            ?: return "STAGE-Transactions-$generatedDate.$extension"
        val last = dates.last()
        return if (first == last) {
            "STAGE-Transactions-$first.$extension"
        } else {
            "STAGE-Transactions-$first-to-$last.$extension"
        }
    }
}

/** Totals for one exported set, in cents. Direction is kind-based,
 * not sign-based — see [TransactionExport.totals]. */
data class TransactionExportTotals(
    val totalInCents: Int,
    val totalOutCents: Int,
) {
    val netCents: Int get() = totalInCents - totalOutCents
}

/** One statement row (PDF and Word draw exactly these). */
data class TransactionExportRow(
    val date: String,
    val merchant: String,
    val amount: String,
    val kind: String,
    val colorHex: String,
)

data class TransactionExportChartSlice(
    val label: String,
    val cents: Int,
    val colorHex: String,
    val amountText: String,
)

data class TransactionExportChart(
    val title: String,
    val slices: List<TransactionExportChartSlice>,
)

/** The statement content the PDF renderer / Word writer draw. */
data class TransactionExportStatement(
    val householdName: String,
    val dateRange: String,
    val generatedLine: String,
    val filterLine: String?,
    val rows: List<TransactionExportRow>,
    val totals: TransactionExportTotals,
    val totalInText: String,
    val totalOutText: String,
    val netText: String,
    val charts: List<TransactionExportChart>,
)

object TransactionExport {

    // Brand tokens (iOS DesignTokens hexes, restated — the export
    // package must not depend on the Compose theme).
    private const val STAGE_BLUE_HEX = "#0288dd"
    private const val PRIMARY_HEX = "#2f6bff"
    private const val DEEP_HEX = "#1d4ed8"
    private const val MID_HEX = "#3b82f6"
    private const val LIGHT_HEX = "#60a5fa"
    private const val INK_HEX = "#0f172a"
    private const val MUTED_HEX = "#6b7280"
    private const val TERTIARY_HEX = "#e5e7eb"
    private const val FUND_HEX = "#d97706"

    // MARK: - Display-signed amounts

    fun displaySignedCents(transaction: Transaction): Int {
        if (transaction.amountCents == 0) return 0
        if (transaction.kind == TransactionKinds.TRANSFER) {
            return -transaction.amountCents
        }
        if (transaction.isInflow) return abs(transaction.amountCents)
        return transaction.amountCents
    }

    /** "$12.34" / "-$10.00" / "+$75.00" (money-in gets "+"). */
    fun amountText(transaction: Transaction): String {
        val signed = displaySignedCents(transaction)
        if (signed == 0) return formatCents(0)
        if (signed > 0 &&
            (transaction.isInflow || transaction.kind == TransactionKinds.TRANSFER)
        ) {
            return "+" + formatCents(signed)
        }
        return formatCents(signed)
    }

    /** Plain number for the Excel amount cell: "75.00", "-100.00". */
    fun amountDecimalText(transaction: Transaction): String =
        decimalText(displaySignedCents(transaction))

    private fun decimalText(cents: Int): String {
        val sign = if (cents < 0) "-" else ""
        val absolute = abs(cents)
        return "$sign${absolute / 100}.${(absolute % 100).toString().padStart(2, '0')}"
    }

    /** "$1,234.56" / "-$1,234.56" (iOS MoneyFormat.formatCents). */
    fun formatCents(cents: Int): String {
        val absolute = abs(cents)
        val dollars = (absolute / 100).toString()
        val grouped = StringBuilder()
        for ((index, ch) in dollars.withIndex()) {
            if (index > 0 && (dollars.length - index) % 3 == 0) grouped.append(',')
            grouped.append(ch)
        }
        val remainder = (absolute % 100).toString().padStart(2, '0')
        val sign = if (cents < 0) "-" else ""
        return "$sign\$$grouped.$remainder"
    }

    /** Net text: "+$75.00" / "-$10.00" / "$0.00". */
    fun signedNetText(cents: Int): String = when {
        cents == 0 -> formatCents(0)
        cents > 0 -> "+" + formatCents(cents)
        else -> formatCents(cents)
    }

    // MARK: - Human-readable labels (never raw enum values)

    /** An excluded row says so in the Kind column of every format. */
    fun kindName(transaction: Transaction): String =
        if (transaction.isInTrash) {
            "${kindNameForKind(transaction.kind)} (Excluded)"
        } else {
            kindNameForKind(transaction.kind)
        }

    fun kindNameForKind(kind: String): String = when (kind) {
        TransactionKinds.CHARGE -> "Charge"
        TransactionKinds.REFUND -> "Refund"
        TransactionKinds.FUND_CHARGE -> "Fund Charge"
        TransactionKinds.PAYMENT -> "Payment"
        TransactionKinds.CASHBACK -> "Cashback"
        TransactionKinds.TRANSFER -> "Transfer"
        TransactionKinds.INCOME -> "Income"
        TransactionKinds.CHARITY -> "Charity"
        TransactionKinds.EXPENSE -> "Expense"
        else -> kind.replace('_', ' ').split(' ')
            .joinToString(" ") { word ->
                word.replaceFirstChar { it.uppercase() }
            }
    }

    fun sourceName(transaction: Transaction): String =
        when (transaction.source) {
            TransactionSources.PLAID -> "Bank"
            TransactionSources.AMEX_ALERT -> "Email"
            TransactionSources.CSV -> "CSV"
            TransactionSources.MANUAL -> "Manual"
            TransactionSources.RESTORED -> "Restored"
            else -> transaction.source.replace('_', ' ')
                .replaceFirstChar { it.uppercase() }
        }

    /** The fund the row belongs to, under its current display name
     * when the caller supplies one; "—" for kinds in no fund. */
    fun fundName(
        transaction: Transaction,
        fundNames: Map<String, String> = emptyMap(),
    ): String = when (transaction.kind) {
        TransactionKinds.CHARGE ->
            displayFundName("spending", "Spending", fundNames)
        TransactionKinds.FUND_CHARGE ->
            displayFundName("fund", "Extra Fund", fundNames)
        TransactionKinds.CHARITY ->
            displayFundName("charity", "Charity", fundNames)
        else -> "—"
    }

    private fun displayFundName(
        key: String,
        fallback: String,
        fundNames: Map<String, String>,
    ): String {
        val custom = fundNames[key]?.trim()
        return if (custom.isNullOrEmpty()) fallback else custom
    }

    /** Merchant as the statement shows it: the household's
     * Show-as name (merchant rule / alias tier) when a resolver
     * is supplied, else the readable form — ALL CAPS, every
     * kind, transfers included, never a derived "Transfer from"
     * title (iOS merchantDisplay). */
    fun merchantDisplay(
        transaction: Transaction,
        merchants: MerchantDisplayResolver? = null,
    ): String =
        (merchants?.displayName(transaction.merchant, transaction.cardSuffix)
            ?: MerchantNameCleaning.readable(transaction.merchant))
            .trim().uppercase()

    /** "••1005"; cash / no card ("0000") reads "Cash". */
    fun cardDisplay(transaction: Transaction): String =
        if (transaction.cardSuffix == "0000") "Cash"
        else "••${transaction.cardSuffix}"

    // MARK: - Excel (.xlsx)

    /**
     * A real Office Open XML .xlsx generated in-app with no
     * external dependency: one sheet "Transactions", bold
     * brand-blue header (frozen, repeated as print titles),
     * fitted column widths, real Excel dates, numeric currency
     * amounts, excluded rows in grey, and a bold Total row whose
     * amount is a live SUM formula with the value cached.
     */
    fun xlsxBytes(
        transactions: List<Transaction>,
        fundNames: Map<String, String> = emptyMap(),
        merchants: MerchantDisplayResolver? = null,
    ): ByteArray {
        val headers = listOf(
            "Date", "Merchant", "Amount", "Kind", "Source", "Fund", "Card",
        )
        val rows = transactions.map { transaction ->
            listOf(
                transaction.date,
                merchantDisplay(transaction, merchants),
                amountDecimalText(transaction),
                kindName(transaction),
                sourceName(transaction),
                fundName(transaction, fundNames),
                cardDisplay(transaction),
            )
        }
        val parts = listOf(
            "[Content_Types].xml" to """
                <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
                <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/><Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/></Types>
                """.trimIndent(),
            "_rels/.rels" to """
                <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
                <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>
                """.trimIndent(),
            "xl/workbook.xml" to """
                <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
                <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="Transactions" sheetId="1" r:id="rId1"/></sheets><definedNames><definedName name="_xlnm.Print_Titles" localSheetId="0">Transactions!${'$'}1:${'$'}1</definedName></definedNames><calcPr fullCalcOnLoad="1"/></workbook>
                """.trimIndent(),
            "xl/_rels/workbook.xml.rels" to """
                <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
                <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/><Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/></Relationships>
                """.trimIndent(),
            "xl/styles.xml" to XLSX_STYLES_XML,
            "xl/worksheets/sheet1.xml" to
                xlsxSheetXml(headers, rows, transactions),
        )
        return zipParts(parts)
    }

    // Styles: 1 = header (bold white on brand blue #0288dd),
    // 2 = date, 3 = currency, 4 = total label (bold),
    // 5 = total currency (bold), 6 = excluded text (grey),
    // 7 = excluded date, 8 = excluded currency (grey).
    private val XLSX_STYLES_XML = """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><numFmts count="3"><numFmt numFmtId="164" formatCode="yyyy-mm-dd"/><numFmt numFmtId="165" formatCode="${'$'}#,##0.00;[Red]-${'$'}#,##0.00"/><numFmt numFmtId="166" formatCode="${'$'}#,##0.00;-${'$'}#,##0.00"/></numFmts><fonts count="4"><font><sz val="11"/><name val="Calibri"/></font><font><b/><sz val="11"/><color rgb="FFFFFFFF"/><name val="Calibri"/></font><font><b/><sz val="11"/><name val="Calibri"/></font><font><sz val="11"/><color rgb="FF6B7280"/><name val="Calibri"/></font></fonts><fills count="3"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill><fill><patternFill patternType="solid"><fgColor rgb="FF0288DD"/><bgColor rgb="FF0288DD"/></patternFill></fill></fills><borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders><cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs><cellXfs count="9"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/><xf numFmtId="0" fontId="1" fillId="2" borderId="0" xfId="0" applyFont="1" applyFill="1"/><xf numFmtId="164" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/><xf numFmtId="165" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/><xf numFmtId="0" fontId="2" fillId="0" borderId="0" xfId="0" applyFont="1"/><xf numFmtId="165" fontId="2" fillId="0" borderId="0" xfId="0" applyNumberFormat="1" applyFont="1"/><xf numFmtId="0" fontId="3" fillId="0" borderId="0" xfId="0" applyFont="1"/><xf numFmtId="164" fontId="3" fillId="0" borderId="0" xfId="0" applyNumberFormat="1" applyFont="1"/><xf numFmtId="166" fontId="3" fillId="0" borderId="0" xfId="0" applyNumberFormat="1" applyFont="1"/></cellXfs><cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles></styleSheet>
        """.trimIndent()

    private fun xlsxSheetXml(
        headers: List<String>,
        rows: List<List<String>>,
        transactions: List<Transaction>,
    ): String {
        val minimums = listOf(12, 18, 14, 10, 10, 10, 10)
        val maximums = listOf(12, 44, 16, 24, 12, 22, 10)
        val widths = headers.indices.map { index ->
            maxOf(minimums[index], headers[index].length + 2)
        }.toMutableList()
        for (row in rows) {
            for (index in headers.indices) {
                if (index != 2) {
                    widths[index] = maxOf(widths[index], row[index].length + 2)
                }
            }
        }
        val cols = headers.indices.joinToString("") { index ->
            val width = minOf(maximums[index], widths[index])
            "<col min=\"${index + 1}\" max=\"${index + 1}\" " +
                "width=\"$width\" customWidth=\"1\"/>"
        }

        fun textCell(ref: String, value: String, style: Int? = null): String {
            val styleAttribute = if (style != null) " s=\"$style\"" else ""
            return "<c r=\"$ref\"$styleAttribute t=\"inlineStr\"><is>" +
                "<t xml:space=\"preserve\">${xmlEscaped(value)}</t></is></c>"
        }
        val letters = listOf("A", "B", "C", "D", "E", "F", "G")

        val sheetRows = StringBuilder()
        val headerCells = headers.indices.joinToString("") { index ->
            textCell("${letters[index]}1", headers[index], style = 1)
        }
        sheetRows.append("<row r=\"1\">$headerCells</row>")
        for ((offset, row) in rows.withIndex()) {
            val rowNumber = offset + 2
            val excluded = transactions.getOrNull(offset)?.isInTrash == true
            val cells = StringBuilder()
            val serial = excelDateSerial(row[0])
            if (serial != null) {
                cells.append(
                    "<c r=\"A$rowNumber\" s=\"${if (excluded) 7 else 2}\">" +
                        "<v>$serial</v></c>",
                )
            } else {
                cells.append(
                    textCell("A$rowNumber", row[0], if (excluded) 6 else null),
                )
            }
            cells.append(
                textCell("B$rowNumber", row[1], if (excluded) 6 else null),
            )
            cells.append(
                "<c r=\"C$rowNumber\" s=\"${if (excluded) 8 else 3}\">" +
                    "<v>${row[2]}</v></c>",
            )
            for (index in 3 until headers.size) {
                cells.append(
                    textCell(
                        "${letters[index]}$rowNumber",
                        row[index],
                        if (excluded) 6 else null,
                    ),
                )
            }
            sheetRows.append("<row r=\"$rowNumber\">$cells</row>")
        }
        // Total row: live SUM over the amount column, value cached.
        val totalRow = rows.size + 2
        val totalCents = transactions.sumOf { displaySignedCents(it) }
        val formula =
            if (rows.isEmpty()) "" else "<f>SUM(C2:C${rows.size + 1})</f>"
        sheetRows.append(
            "<row r=\"$totalRow\">" +
                textCell("B$totalRow", "Total", style = 4) +
                "<c r=\"C$totalRow\" s=\"5\">$formula" +
                "<v>${decimalText(totalCents)}</v></c></row>",
        )

        return """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetPr><pageSetUpPr fitToPage="1"/></sheetPr><sheetViews><sheetView workbookViewId="0"><pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/><selection pane="bottomLeft" activeCell="A2" sqref="A2"/></sheetView></sheetViews><cols>$cols</cols><sheetData>$sheetRows</sheetData><pageSetup orientation="portrait" fitToWidth="1" fitToHeight="0"/></worksheet>
            """.trimIndent()
    }

    /** Excel date serial (days since 1899-12-30, including Excel's
     * 1900 leap-year bug). Null for a non-ISO date. */
    fun excelDateSerial(isoDate: String): Long? {
        val date = try {
            LocalDate.parse(isoDate)
        } catch (_: Exception) {
            return null
        }
        return date.toEpochDay() - LocalDate.of(1899, 12, 30).toEpochDay()
    }

    // MARK: - Word (.docx)

    /**
     * A real Office Open XML .docx with no external dependency,
     * carrying the same statement content as the PDF: STAGE
     * header, household, date range, filter line, generated date,
     * a formatted table (Date, Merchant, Amount, Kind) with a
     * brand-blue header row, then Total In / Total Out / Net.
     */
    fun docxBytes(
        transactions: List<Transaction>,
        householdName: String,
        generatedDate: String = todayString(),
        filterLine: String? = null,
        fundNames: Map<String, String> = emptyMap(),
        merchants: MerchantDisplayResolver? = null,
    ): ByteArray {
        val statement = statement(
            transactions = transactions,
            householdName = householdName,
            generatedDate = generatedDate,
            filterLine = filterLine,
            fundNames = fundNames,
            merchants = merchants,
        )
        val parts = listOf(
            "[Content_Types].xml" to """
                <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
                <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>
                """.trimIndent(),
            "_rels/.rels" to """
                <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
                <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>
                """.trimIndent(),
            "word/document.xml" to docxDocumentXml(statement),
        )
        return zipParts(parts)
    }

    private fun docxDocumentXml(statement: TransactionExportStatement): String {
        fun paragraph(
            text: String,
            size: Int,
            bold: Boolean = false,
            color: String = "0F172A",
            alignment: String? = null,
            spaceAfter: Int = 60,
        ): String {
            val alignmentXml =
                if (alignment != null) "<w:jc w:val=\"$alignment\"/>" else ""
            val boldXml = if (bold) "<w:b/>" else ""
            return "<w:p><w:pPr>$alignmentXml" +
                "<w:spacing w:after=\"$spaceAfter\"/></w:pPr>" +
                "<w:r><w:rPr>$boldXml<w:color w:val=\"$color\"/>" +
                "<w:sz w:val=\"$size\"/></w:rPr>" +
                "<w:t xml:space=\"preserve\">${xmlEscaped(text)}</w:t>" +
                "</w:r></w:p>"
        }

        fun cell(
            text: String,
            width: Int,
            bold: Boolean = false,
            color: String = "0F172A",
            shading: String? = null,
            alignment: String? = null,
        ): String {
            val shadingXml = if (shading != null) {
                "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"$shading\"/>"
            } else {
                ""
            }
            return "<w:tc><w:tcPr><w:tcW w:w=\"$width\" w:type=\"dxa\"/>" +
                "$shadingXml</w:tcPr>" +
                paragraph(
                    text, size = 20, bold = bold, color = color,
                    alignment = alignment, spaceAfter = 0,
                ) +
                "</w:tc>"
        }

        val widths = listOf(1800, 4200, 1800, 1800)
        val headerLabels = listOf("Date", "Merchant", "Amount", "Kind")
        val tableRows = StringBuilder()
        val header = headerLabels.indices.joinToString("") { index ->
            cell(
                headerLabels[index],
                width = widths[index],
                bold = true,
                color = "FFFFFF",
                shading = "0288DD",
                alignment = if (index == 2) "right" else null,
            )
        }
        tableRows.append(
            "<w:tr><w:trPr><w:tblHeader w:val=\"true\"/></w:trPr>$header</w:tr>",
        )
        for (row in statement.rows) {
            val amountColor =
                row.colorHex.removePrefix("#").uppercase()
            tableRows.append(
                "<w:tr>" +
                    cell(row.date, widths[0]) +
                    cell(row.merchant, widths[1]) +
                    cell(row.amount, widths[2], color = amountColor, alignment = "right") +
                    cell(row.kind, widths[3], color = amountColor) +
                    "</w:tr>",
            )
        }
        val borders = listOf(
            "top", "left", "bottom", "right", "insideH", "insideV",
        ).joinToString("") { edge ->
            "<w:$edge w:val=\"single\" w:sz=\"4\" w:space=\"0\" " +
                "w:color=\"E5E7EB\"/>"
        }
        val grid = widths.joinToString("") { "<w:gridCol w:w=\"$it\"/>" }
        val table = "<w:tbl><w:tblPr><w:tblW w:w=\"${widths.sum()}\" " +
            "w:type=\"dxa\"/><w:tblBorders>$borders</w:tblBorders></w:tblPr>" +
            "<w:tblGrid>$grid</w:tblGrid>$tableRows</w:tbl>"

        val body = StringBuilder()
        body.append(
            paragraph("S T A G E", size = 36, bold = true, color = "0288DD", spaceAfter = 40),
        )
        body.append(
            paragraph("TRANSACTION STATEMENT", size = 20, bold = true, color = "6B7280", spaceAfter = 120),
        )
        body.append(paragraph(statement.householdName, size = 36, bold = true))
        body.append(
            paragraph(statement.dateRange, size = 26, color = "6B7280", spaceAfter = 40),
        )
        if (statement.filterLine != null) {
            body.append(
                paragraph(
                    statement.filterLine, size = 26, bold = true,
                    color = "0288DD", spaceAfter = 40,
                ),
            )
        }
        body.append(
            paragraph(statement.generatedLine, size = 24, color = "6B7280", spaceAfter = 240),
        )
        body.append(table)
        body.append(paragraph("", size = 20, spaceAfter = 120))
        if (statement.totals.totalInCents > 0) {
            body.append(
                paragraph(
                    "Total In    ${statement.totalInText}",
                    size = 24, color = "1D4ED8", spaceAfter = 40,
                ),
            )
        }
        if (statement.totals.totalOutCents > 0) {
            body.append(
                paragraph(
                    "Total Out    ${statement.totalOutText}",
                    size = 24, spaceAfter = 40,
                ),
            )
        }
        body.append(
            paragraph(
                "Net    ${statement.netText}",
                size = 26, bold = true, color = "0288DD", spaceAfter = 40,
            ),
        )

        return """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>$body<w:sectPr><w:pgSz w:w="12240" w:h="15840"/><w:pgMar w:top="720" w:right="720" w:bottom="720" w:left="720"/></w:sectPr></w:body></w:document>
            """.trimIndent()
    }

    // MARK: - Totals, colours, charts

    /** Total in / out / net. Direction is decided by KIND: a
     * charge displays bare "$12.34" but is still money out. */
    fun totals(transactions: List<Transaction>): TransactionExportTotals {
        var totalIn = 0
        var totalOut = 0
        for (transaction in transactions) {
            val signed = displaySignedCents(transaction)
            when {
                transaction.isInflow -> totalIn += abs(signed)
                transaction.kind == TransactionKinds.TRANSFER -> {
                    if (signed > 0) totalIn += signed
                    else if (signed < 0) totalOut += -signed
                }
                signed != 0 -> totalOut += abs(signed)
            }
        }
        return TransactionExportTotals(totalIn, totalOut)
    }

    /** Row colour from the app's colour code: money-in deep blue,
     * Charity primary blue, transfers/excluded muted grey, zero
     * ink, everything else Spending ink. */
    fun rowColorHex(transaction: Transaction): String {
        if (transaction.excluded ||
            transaction.state == TransactionStates.EXCLUDED
        ) {
            return MUTED_HEX
        }
        if (transaction.amountCents == 0) return INK_HEX
        when (transaction.kind) {
            TransactionKinds.CHARITY -> return PRIMARY_HEX
            TransactionKinds.TRANSFER -> return MUTED_HEX
        }
        if (transaction.isInflow) return DEEP_HEX
        return INK_HEX
    }

    private fun chartColorHex(kind: String): String = when (kind) {
        TransactionKinds.CHARGE -> INK_HEX
        TransactionKinds.CHARITY -> PRIMARY_HEX
        TransactionKinds.PAYMENT -> MUTED_HEX
        TransactionKinds.FUND_CHARGE -> FUND_HEX
        TransactionKinds.TRANSFER -> MID_HEX
        TransactionKinds.EXPENSE -> INK_HEX
        else -> LIGHT_HEX
    }

    /**
     * Summary charts from the same transactions as the table:
     * Money In vs Out; Money Out by kind; Tzedaka's share. A
     * chart appears only with 2+ slices (a 100% donut reads as
     * ugly); slices biggest first.
     */
    fun charts(
        transactions: List<Transaction>,
        fundNames: Map<String, String> = emptyMap(),
    ): List<TransactionExportChart> {
        // The charity fund under its custom name when the
        // household renamed it ("Tzedaka" is the chart default).
        val charityName = displayFundName("charity", "Tzedaka", fundNames)
        val totals = totals(transactions)
        val result = mutableListOf<TransactionExportChart>()

        val inOut = mutableListOf<TransactionExportChartSlice>()
        if (totals.totalInCents > 0) {
            inOut += TransactionExportChartSlice(
                "Money In", totals.totalInCents, DEEP_HEX,
                formatCents(totals.totalInCents),
            )
        }
        if (totals.totalOutCents > 0) {
            inOut += TransactionExportChartSlice(
                "Money Out", totals.totalOutCents, INK_HEX,
                formatCents(totals.totalOutCents),
            )
        }
        if (inOut.size >= 2) {
            result += TransactionExportChart("Money In vs Out", inOut)
        }

        val byKind = mutableMapOf<String, Int>()
        for (transaction in transactions) {
            val signed = displaySignedCents(transaction)
            val outCents = when {
                transaction.isInflow -> continue
                transaction.kind == TransactionKinds.TRANSFER -> {
                    if (signed >= 0) continue else -signed
                }
                signed == 0 -> continue
                else -> abs(signed)
            }
            byKind[transaction.kind] =
                (byKind[transaction.kind] ?: 0) + outCents
        }
        val kindSlices = byKind.entries
            .filter { it.value > 0 }
            .sortedByDescending { it.value }
            .map { (kind, cents) ->
                TransactionExportChartSlice(
                    if (kind == TransactionKinds.CHARITY) {
                        charityName
                    } else {
                        kindNameForKind(kind)
                    },
                    cents, chartColorHex(kind),
                    formatCents(cents),
                )
            }
        if (kindSlices.size >= 2) {
            result += TransactionExportChart("Spending by Kind", kindSlices)
        }

        val charityCents = byKind[TransactionKinds.CHARITY] ?: 0
        if (totals.totalOutCents > 0 && charityCents > 0) {
            val rest = totals.totalOutCents - charityCents
            if (rest > 0) {
                result += TransactionExportChart(
                    "$charityName Share",
                    listOf(
                        TransactionExportChartSlice(
                            charityName, charityCents, PRIMARY_HEX,
                            formatCents(charityCents),
                        ),
                        TransactionExportChartSlice(
                            "Everything Else", rest, TERTIARY_HEX,
                            formatCents(rest),
                        ),
                    ),
                )
            }
        }
        return result
    }

    // MARK: - Dates + statement model

    /** Today as `YYYY-MM-DD` in New York (iOS todayString). */
    fun todayString(): String =
        LocalDate.now(ZoneId.of("America/New_York")).toString()

    private val MONTH_SHORT = listOf(
        "Jan", "Feb", "Mar", "Apr", "May", "Jun",
        "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
    )

    /** "Nov 18, 2026" (iOS MoneyFormat.fmtLong); input unchanged
     * when it is not a plain ISO date. */
    fun fmtLong(isoDate: String): String {
        val date = try {
            LocalDate.parse(isoDate.take(10))
        } catch (_: Exception) {
            return isoDate
        }
        return "${MONTH_SHORT[date.monthValue - 1]} ${date.dayOfMonth}, ${date.year}"
    }

    /** "Nov 1, 2026 – Nov 18, 2026", one date, or
     * "All Transactions" when empty. */
    fun dateRangeLabel(transactions: List<Transaction>): String {
        val dates = transactions.map { it.date }.sorted()
        val first = dates.firstOrNull() ?: return "All Transactions"
        val last = dates.last()
        return if (first == last) {
            fmtLong(first)
        } else {
            "${fmtLong(first)} – ${fmtLong(last)}"
        }
    }

    /** The statement the PDF renderer / Word writer draw. Rows
     * keep the order given. */
    fun statement(
        transactions: List<Transaction>,
        householdName: String,
        generatedDate: String = todayString(),
        filterLine: String? = null,
        fundNames: Map<String, String> = emptyMap(),
        merchants: MerchantDisplayResolver? = null,
    ): TransactionExportStatement {
        val totals = totals(transactions)
        return TransactionExportStatement(
            householdName = householdName,
            dateRange = dateRangeLabel(transactions),
            generatedLine = "Generated ${fmtLong(generatedDate)}",
            filterLine = filterLine,
            rows = transactions.map { transaction ->
                TransactionExportRow(
                    date = fmtLong(transaction.date),
                    merchant = merchantDisplay(transaction, merchants),
                    amount = amountText(transaction),
                    kind = kindName(transaction),
                    colorHex = rowColorHex(transaction),
                )
            },
            totals = totals,
            totalInText = formatCents(totals.totalInCents),
            totalOutText = formatCents(totals.totalOutCents),
            netText = signedNetText(totals.netCents),
            charts = charts(transactions, fundNames),
        )
    }

    // MARK: - Zip package

    /** Minimal OOXML zip package. Fixed entry timestamps keep the
     * output deterministic; every reader (Excel, Sheets, Word,
     * Docs, Numbers, Pages) accepts deflated entries. */
    private fun zipParts(parts: List<Pair<String, String>>): ByteArray {
        val buffer = ByteArrayOutputStream()
        ZipOutputStream(buffer).use { zip ->
            for ((name, contents) in parts) {
                val entry = ZipEntry(name)
                // 1980-01-01, the earliest DOS date.
                entry.time = 315_532_800_000L
                zip.putNextEntry(entry)
                zip.write(contents.toByteArray(Charsets.UTF_8))
                zip.closeEntry()
            }
        }
        return buffer.toByteArray()
    }

    private fun xmlEscaped(value: String): String = value
        .replace("&", "&amp;")
        .replace("<", "&lt;")
        .replace(">", "&gt;")
        .replace("\"", "&quot;")
}
