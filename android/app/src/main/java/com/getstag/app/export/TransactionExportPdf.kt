package com.getstag.app.export

import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Paint
import android.graphics.RectF
import android.graphics.Typeface
import android.graphics.pdf.PdfDocument
import java.io.OutputStream
import kotlin.math.min

/**
 * Draws a [TransactionExportStatement] as a branded STAGE
 * statement with [PdfDocument], mirroring the iOS
 * `TransactionExportPDFRenderer`: S T A G E wordmark in brand
 * blue #0288dd, household / date range / filter / generated
 * lines, a Summary section with donut charts (only charts with
 * 2+ slices; omitted entirely when none qualify), the table
 * (Date, Merchant ALL CAPS, Amount, Kind) with a banded header,
 * alternating row shading, 26pt rows, amounts and kinds in the
 * transaction colour code, footer totals under a stage-blue
 * rule (a total line only when non-zero; Net always), and a
 * page number on every page. Letter pages (612×792pt).
 */
object TransactionExportPdf {

    private const val PAGE_WIDTH = 612
    private const val PAGE_HEIGHT = 792
    private const val MARGIN = 40f
    private val CONTENT_WIDTH = PAGE_WIDTH - MARGIN * 2

    private val STAGE_BLUE = Color.rgb(0x02, 0x88, 0xDD)
    private val DEEP = Color.rgb(0x1D, 0x4E, 0xD8)
    private val INK = Color.rgb(0x0F, 0x17, 0x2A)
    private val MUTED = Color.rgb(0x6B, 0x72, 0x80)
    private val DIVIDER = Color.rgb(0xE5, 0xE7, 0xEB)
    private val BAND = Color.rgb(0xEF, 0xF6, 0xFF)

    // Table columns (x offsets from the left margin).
    private const val COL_DATE = 0f
    private const val COL_MERCHANT = 110f
    private const val COL_AMOUNT_RIGHT = 420f
    private const val COL_KIND = 435f
    private const val ROW_HEIGHT = 26f
    private const val HEADER_HEIGHT = 26f

    fun write(statement: TransactionExportStatement, out: OutputStream) {
        val document = PdfDocument()
        try {
            var pageNumber = 1
            var page = startPage(document, pageNumber)
            var canvas = page.canvas
            var y = MARGIN

            fun newPage() {
                drawPageFooter(canvas, pageNumber)
                document.finishPage(page)
                pageNumber += 1
                page = startPage(document, pageNumber)
                canvas = page.canvas
                y = MARGIN
            }

            // Branded header.
            y = drawText(
                canvas, "S · T · A · G · E", y,
                size = 20f, bold = true, color = STAGE_BLUE,
            )
            y = drawText(
                canvas, "TRANSACTION STATEMENT", y + 8f,
                size = 10f, bold = true, color = MUTED,
            )
            y = drawText(
                canvas, statement.householdName, y + 6f,
                size = 18f, bold = true, color = INK,
            )
            y = drawText(
                canvas, statement.dateRange, y + 4f,
                size = 13f, bold = false, color = MUTED,
            )
            if (statement.filterLine != null) {
                y = drawText(
                    canvas, statement.filterLine, y + 2f,
                    size = 13f, bold = true, color = STAGE_BLUE,
                )
            }
            y = drawText(
                canvas, statement.generatedLine, y + 2f,
                size = 12f, bold = false, color = MUTED,
            )
            y += 16f
            drawRule(canvas, y, STAGE_BLUE, thickness = 2.5f)
            y += 14f

            // Summary charts, when any qualify.
            if (statement.charts.isNotEmpty()) {
                val height = chartsSectionHeight(statement.charts)
                if (y + height > PAGE_HEIGHT - MARGIN) {
                    newPage()
                }
                y = drawCharts(canvas, statement.charts, y)
                y += 12f
                drawRule(canvas, y, DIVIDER, thickness = 1f)
                y += 12f
            }

            y = drawTableHeader(canvas, y)
            for ((index, row) in statement.rows.withIndex()) {
                if (y + ROW_HEIGHT > PAGE_HEIGHT - MARGIN - 80f) {
                    newPage()
                    y = drawTableHeader(canvas, y)
                }
                y = drawTableRow(canvas, row, y, index)
            }

            // Footer totals; a new page when they would not fit.
            val totalLines = mutableListOf<Triple<String, String, Int>>()
            if (statement.totals.totalInCents > 0) {
                totalLines += Triple("Total In", statement.totalInText, DEEP)
            }
            if (statement.totals.totalOutCents > 0) {
                totalLines += Triple("Total Out", statement.totalOutText, INK)
            }
            totalLines += Triple("Net", statement.netText, STAGE_BLUE)
            if (y + 8f + 12f + totalLines.size * 20f > PAGE_HEIGHT - MARGIN) {
                newPage()
            }
            y += 8f
            drawRule(canvas, y, STAGE_BLUE, thickness = 2.5f)
            y += 12f
            for ((label, value, color) in totalLines) {
                val bold = label == "Net"
                drawTextAt(
                    canvas, label, MARGIN, y,
                    size = if (bold) 13f else 12f, bold = bold, color = color,
                )
                drawTextRight(
                    canvas, value, MARGIN + COL_AMOUNT_RIGHT, y,
                    size = if (bold) 13f else 12f, bold = bold, color = color,
                )
                y += 20f
            }

            drawPageFooter(canvas, pageNumber)
            document.finishPage(page)
            document.writeTo(out)
        } finally {
            document.close()
        }
    }

    private fun startPage(
        document: PdfDocument,
        pageNumber: Int,
    ): PdfDocument.Page {
        val info = PdfDocument.PageInfo.Builder(
            PAGE_WIDTH, PAGE_HEIGHT, pageNumber,
        ).create()
        return document.startPage(info)
    }

    private fun paint(size: Float, bold: Boolean, color: Int): Paint =
        Paint(Paint.ANTI_ALIAS_FLAG).apply {
            textSize = size
            typeface = if (bold) Typeface.DEFAULT_BOLD else Typeface.DEFAULT
            this.color = color
        }

    /** Draws one line at the left margin; returns the y below it. */
    private fun drawText(
        canvas: Canvas,
        text: String,
        y: Float,
        size: Float,
        bold: Boolean,
        color: Int,
    ): Float {
        drawTextAt(canvas, text, MARGIN, y, size, bold, color)
        return y + size * 1.25f
    }

    /** [y] is the top of the line; baseline sits one text-size down. */
    private fun drawTextAt(
        canvas: Canvas,
        text: String,
        x: Float,
        y: Float,
        size: Float,
        bold: Boolean,
        color: Int,
    ) {
        canvas.drawText(text, x, y + size, paint(size, bold, color))
    }

    private fun drawTextRight(
        canvas: Canvas,
        text: String,
        rightX: Float,
        y: Float,
        size: Float,
        bold: Boolean,
        color: Int,
    ) {
        val p = paint(size, bold, color)
        canvas.drawText(text, rightX - p.measureText(text), y + size, p)
    }

    private fun drawRule(
        canvas: Canvas,
        y: Float,
        color: Int,
        thickness: Float,
    ) {
        val p = Paint().apply {
            this.color = color
            strokeWidth = thickness
        }
        canvas.drawLine(MARGIN, y, MARGIN + CONTENT_WIDTH, y, p)
    }

    private fun drawPageFooter(canvas: Canvas, pageNumber: Int) {
        val text = "Page $pageNumber"
        val p = paint(10f, bold = false, color = MUTED)
        canvas.drawText(
            text,
            (PAGE_WIDTH - p.measureText(text)) / 2f,
            PAGE_HEIGHT - 28f,
            p,
        )
    }

    // MARK: - Table

    private fun drawTableHeader(canvas: Canvas, y: Float): Float {
        val band = Paint().apply { color = BAND }
        canvas.drawRect(
            MARGIN, y, MARGIN + CONTENT_WIDTH, y + HEADER_HEIGHT, band,
        )
        val textY = y + 6f
        drawTextAt(canvas, "DATE", MARGIN + COL_DATE + 6f, textY, 10f, true, MUTED)
        drawTextAt(
            canvas, "MERCHANT", MARGIN + COL_MERCHANT, textY, 10f, true, MUTED,
        )
        drawTextRight(
            canvas, "AMOUNT", MARGIN + COL_AMOUNT_RIGHT, textY, 10f, true, MUTED,
        )
        drawTextAt(canvas, "KIND", MARGIN + COL_KIND, textY, 10f, true, MUTED)
        return y + HEADER_HEIGHT
    }

    private fun drawTableRow(
        canvas: Canvas,
        row: TransactionExportRow,
        y: Float,
        index: Int,
    ): Float {
        if (index % 2 == 1) {
            val shade = Paint().apply { color = Color.rgb(0xF8, 0xFA, 0xFC) }
            canvas.drawRect(
                MARGIN, y, MARGIN + CONTENT_WIDTH, y + ROW_HEIGHT, shade,
            )
        }
        val rowColor = parseHex(row.colorHex)
        val textY = y + 7f
        drawTextAt(canvas, row.date, MARGIN + COL_DATE + 6f, textY, 11f, false, INK)
        val merchantPaint = paint(11f, bold = false, color = INK)
        val merchantMax = COL_AMOUNT_RIGHT - COL_MERCHANT - 70f
        canvas.drawText(
            ellipsize(row.merchant, merchantPaint, merchantMax),
            MARGIN + COL_MERCHANT,
            textY + 11f,
            merchantPaint,
        )
        drawTextRight(
            canvas, row.amount, MARGIN + COL_AMOUNT_RIGHT, textY,
            11f, false, rowColor,
        )
        val kindPaint = paint(11f, bold = false, color = rowColor)
        canvas.drawText(
            ellipsize(row.kind, kindPaint, CONTENT_WIDTH - COL_KIND),
            MARGIN + COL_KIND,
            textY + 11f,
            kindPaint,
        )
        return y + ROW_HEIGHT
    }

    private fun ellipsize(text: String, paint: Paint, maxWidth: Float): String {
        if (paint.measureText(text) <= maxWidth) return text
        val count = paint.breakText(text, true, maxWidth, null)
        return if (count <= 1) "…" else text.take(count - 1) + "…"
    }

    private fun parseHex(hex: String): Int {
        val cleaned = hex.removePrefix("#")
        val value = cleaned.toLongOrNull(16) ?: return INK
        return Color.rgb(
            ((value shr 16) and 0xFF).toInt(),
            ((value shr 8) and 0xFF).toInt(),
            (value and 0xFF).toInt(),
        )
    }

    // MARK: - Summary donut charts

    private const val DONUT_DIAMETER = 84f
    private const val CHART_TITLE_HEIGHT = 18f
    private const val LEGEND_LINE_HEIGHT = 15f

    private fun chartsSectionHeight(
        charts: List<TransactionExportChart>,
    ): Float {
        val maxSlices = charts.maxOfOrNull { it.slices.size } ?: 0
        val legendHeight = maxSlices * LEGEND_LINE_HEIGHT
        return 24f + CHART_TITLE_HEIGHT +
            maxOf(DONUT_DIAMETER, legendHeight) + 8f
    }

    private fun drawCharts(
        canvas: Canvas,
        charts: List<TransactionExportChart>,
        startY: Float,
    ): Float {
        var y = drawText(canvas, "Summary", startY, 14f, true, INK)
        y += 10f
        val columnWidth = CONTENT_WIDTH / charts.size
        for ((index, chart) in charts.withIndex()) {
            val columnX = MARGIN + index * columnWidth
            val titlePaint = paint(11f, bold = true, color = INK)
            val title = ellipsize(chart.title, titlePaint, columnWidth - 8f)
            canvas.drawText(
                title,
                columnX + (columnWidth - titlePaint.measureText(title)) / 2f,
                y + 11f,
                titlePaint,
            )
            val chartTop = y + CHART_TITLE_HEIGHT
            drawDonut(
                canvas, chart,
                centerX = columnX + DONUT_DIAMETER / 2f + 4f,
                centerY = chartTop + DONUT_DIAMETER / 2f,
            )
            drawLegend(
                canvas, chart,
                x = columnX + DONUT_DIAMETER + 12f,
                y = chartTop,
                width = columnWidth - DONUT_DIAMETER - 16f,
            )
        }
        val maxSlices = charts.maxOfOrNull { it.slices.size } ?: 0
        return y + CHART_TITLE_HEIGHT +
            maxOf(DONUT_DIAMETER, maxSlices * LEGEND_LINE_HEIGHT) + 8f
    }

    private fun drawDonut(
        canvas: Canvas,
        chart: TransactionExportChart,
        centerX: Float,
        centerY: Float,
    ) {
        val total = chart.slices.sumOf { it.cents }
        if (total <= 0) return
        val radius = DONUT_DIAMETER / 2f
        val bounds = RectF(
            centerX - radius, centerY - radius,
            centerX + radius, centerY + radius,
        )
        var startAngle = -90f
        for (slice in chart.slices) {
            val sweep = 360f * slice.cents / total
            val wedge = Paint(Paint.ANTI_ALIAS_FLAG).apply {
                color = parseHex(slice.colorHex)
                style = Paint.Style.FILL
            }
            canvas.drawArc(bounds, startAngle, sweep, true, wedge)
            startAngle += sweep
        }
        // Punch the donut hole.
        val hole = Paint(Paint.ANTI_ALIAS_FLAG).apply { color = Color.WHITE }
        canvas.drawCircle(centerX, centerY, radius * 0.58f, hole)
    }

    private fun drawLegend(
        canvas: Canvas,
        chart: TransactionExportChart,
        x: Float,
        y: Float,
        width: Float,
    ) {
        var lineY = y
        for (slice in chart.slices) {
            val swatch = Paint().apply { color = parseHex(slice.colorHex) }
            canvas.drawRect(x, lineY + 2f, x + 9f, lineY + 11f, swatch)
            val labelPaint = paint(10f, bold = false, color = INK)
            val label = ellipsize(
                "${slice.label} ${slice.amountText}",
                labelPaint,
                min(width - 14f, width),
            )
            canvas.drawText(label, x + 14f, lineY + 11f, labelPaint)
            lineY += LEGEND_LINE_HEIGHT
        }
    }
}
