package com.getstag.app.export

import android.graphics.Bitmap
import android.graphics.Color as AndroidColor
import android.graphics.pdf.PdfRenderer
import android.os.ParcelFileDescriptor
import androidx.compose.foundation.Image
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.getstag.app.data.MerchantDisplayResolver
import com.getstag.app.data.Transaction
import com.getstag.app.ui.theme.StageBrandBlue
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File

/**
 * Export popup: Format (PDF / Excel / Word — no CSV, owner
 * Dec 14, 2026) at the top, the live count + net, a preview of
 * exactly what the file will contain, and Share.
 *
 * PDF preview is the real thing: the export file is generated
 * (off the main thread, only when PDF is selected) and its pages
 * are rendered in-app with [PdfRenderer] — what is previewed is
 * byte-for-byte the file Share sends, because Share reuses that
 * same generated file. Rendering is capped at [PDF_PREVIEW_PAGES]
 * pages so a long statement cannot exhaust memory; the file
 * itself always carries every page. Excel/Word preview the
 * exact rows (Show-as merchant names included) the file holds.
 *
 * [rows] is null while the full filtered set loads; [error]
 * carries a load/generate failure in plain words. Share stays
 * tappable with nothing to export and says why (no greyed-out
 * dead button); duplicate taps while generating are ignored by
 * the caller's busy guard.
 */
@Composable
fun ExportTransactionsDialog(
    rows: List<Transaction>?,
    error: String?,
    filterLine: String?,
    generating: Boolean,
    householdName: String,
    fundNames: Map<String, String> = emptyMap(),
    merchants: MerchantDisplayResolver? = null,
    onShare: (TransactionExportFormat, File?) -> Unit,
    onDismiss: () -> Unit,
) {
    var format by remember { mutableStateOf(TransactionExportFormat.PDF) }
    var notice by remember { mutableStateOf<String?>(null) }
    val context = LocalContext.current

    // Generated-PDF preview state. [pdfPreviewKey] identifies the
    // exact inputs the preview was built from; switching format
    // away and back reuses it instead of regenerating.
    var pdfPreviewKey by remember { mutableStateOf<String?>(null) }
    var pdfPreviewFile by remember { mutableStateOf<File?>(null) }
    var pdfPreviewPages by remember {
        mutableStateOf<List<ImageBitmap>>(emptyList())
    }
    var pdfPreviewTotalPages by remember { mutableStateOf(0) }
    var pdfPreviewLoading by remember { mutableStateOf(false) }
    var pdfPreviewError by remember { mutableStateOf<String?>(null) }

    val previewKey = if (rows.isNullOrEmpty()) {
        null
    } else {
        "${System.identityHashCode(rows)}|$householdName|$filterLine|" +
            "${fundNames.hashCode()}|${System.identityHashCode(merchants)}"
    }
    LaunchedEffect(format, previewKey) {
        if (format != TransactionExportFormat.PDF || previewKey == null ||
            previewKey == pdfPreviewKey
        ) {
            return@LaunchedEffect
        }
        val rowsToPreview = rows ?: return@LaunchedEffect
        pdfPreviewLoading = true
        pdfPreviewError = null
        try {
            val (file, pages, totalPages) = withContext(Dispatchers.IO) {
                val generated = ExportShare.writeExportFile(
                    context = context,
                    format = TransactionExportFormat.PDF,
                    transactions = rowsToPreview,
                    householdName = householdName,
                    filterLine = filterLine,
                    fundNames = fundNames,
                    merchants = merchants,
                )
                val (bitmaps, count) = renderPdfPreviewPages(generated)
                Triple(generated, bitmaps, count)
            }
            pdfPreviewFile = file
            pdfPreviewPages = pages
            pdfPreviewTotalPages = totalPages
            pdfPreviewKey = previewKey
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            pdfPreviewFile = null
            pdfPreviewPages = emptyList()
            pdfPreviewTotalPages = 0
            pdfPreviewError =
                "Could not preview the PDF — Share will still create it."
        } finally {
            pdfPreviewLoading = false
        }
    }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Export Transactions") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                Text(
                    "Format",
                    fontSize = 14.sp,
                    fontWeight = FontWeight.SemiBold,
                )
                // Three formats, three colours — no two adjacent
                // buttons share a colour, selected or not.
                Row(
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    for (candidate in TransactionExportFormat.entries) {
                        val color = when (candidate) {
                            TransactionExportFormat.PDF -> StageBrandBlue
                            TransactionExportFormat.EXCEL ->
                                Color(0xFF1E7B34)
                            TransactionExportFormat.WORD ->
                                Color(0xFF5B3DF5)
                        }
                        if (candidate == format) {
                            Button(
                                onClick = { format = candidate },
                                shape = RoundedCornerShape(12.dp),
                                colors = ButtonDefaults.buttonColors(
                                    containerColor = color,
                                    contentColor = Color.White,
                                ),
                                modifier = Modifier
                                    .weight(1f)
                                    .height(48.dp),
                            ) {
                                Text(
                                    candidate.label,
                                    fontWeight = FontWeight.SemiBold,
                                )
                            }
                        } else {
                            OutlinedButton(
                                onClick = { format = candidate },
                                shape = RoundedCornerShape(12.dp),
                                colors = ButtonDefaults.outlinedButtonColors(
                                    contentColor = color,
                                ),
                                modifier = Modifier
                                    .weight(1f)
                                    .height(48.dp),
                            ) {
                                Text(
                                    candidate.label,
                                    fontWeight = FontWeight.SemiBold,
                                )
                            }
                        }
                    }
                }
                Text(
                    when (format) {
                        TransactionExportFormat.PDF ->
                            "Branded statement with charts."
                        TransactionExportFormat.EXCEL ->
                            "Formatted spreadsheet, opens in Excel or Sheets."
                        TransactionExportFormat.WORD ->
                            "Formatted document, opens in Word or Docs."
                    },
                    fontSize = 13.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                if (filterLine != null) {
                    Text(
                        filterLine,
                        fontSize = 13.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = StageBrandBlue,
                    )
                }

                when {
                    error != null -> Text(
                        error,
                        color = MaterialTheme.colorScheme.error,
                        fontWeight = FontWeight.SemiBold,
                    )

                    rows == null -> Box(
                        Modifier
                            .fillMaxWidth()
                            .height(120.dp),
                        contentAlignment = Alignment.Center,
                    ) {
                        CircularProgressIndicator(color = StageBrandBlue)
                    }

                    rows.isEmpty() -> Text(
                        "No transactions match the current filters — " +
                            "change the filters or clear them.",
                        fontSize = 13.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )

                    else -> {
                        val totals = TransactionExport.totals(rows)
                        Text(
                            "${rows.size} transactions · Net " +
                                TransactionExport.formatCents(totals.netCents),
                            fontSize = 13.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            modifier = Modifier.align(Alignment.CenterHorizontally),
                        )
                        Text(
                            "Preview",
                            fontSize = 14.sp,
                            fontWeight = FontWeight.SemiBold,
                        )
                        if (format == TransactionExportFormat.PDF) {
                            PdfPreview(
                                pages = pdfPreviewPages,
                                totalPages = pdfPreviewTotalPages,
                                loading = pdfPreviewLoading,
                                error = pdfPreviewError,
                            )
                        } else LazyColumn(
                            modifier = Modifier
                                .fillMaxWidth()
                                .heightIn(max = 260.dp)
                                .border(
                                    1.dp,
                                    MaterialTheme.colorScheme.outline,
                                    RoundedCornerShape(12.dp),
                                )
                                .padding(horizontal = 14.dp),
                        ) {
                            items(rows, key = { it.id }) { txn ->
                                Row(
                                    verticalAlignment =
                                        Alignment.CenterVertically,
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .padding(vertical = 8.dp),
                                ) {
                                    Column(Modifier.weight(1f)) {
                                        Text(
                                            TransactionExport
                                                .merchantDisplay(txn, merchants),
                                            fontSize = 15.sp,
                                            fontWeight = FontWeight.SemiBold,
                                            maxLines = 1,
                                        )
                                        Text(
                                            TransactionExport
                                                .fmtLong(txn.date) +
                                                " · " +
                                                TransactionExport
                                                    .cardDisplay(txn) +
                                                if (txn.isInTrash) {
                                                    " · Excluded"
                                                } else {
                                                    ""
                                                },
                                            fontSize = 13.sp,
                                            color = MaterialTheme
                                                .colorScheme
                                                .onSurfaceVariant,
                                            maxLines = 1,
                                        )
                                    }
                                    Spacer(Modifier.padding(horizontal = 6.dp))
                                    Text(
                                        TransactionExport.amountText(txn),
                                        fontSize = 15.sp,
                                        fontWeight = FontWeight.SemiBold,
                                        maxLines = 1,
                                    )
                                }
                            }
                        }
                    }
                }

                notice?.let {
                    Text(
                        it,
                        color = MaterialTheme.colorScheme.error,
                        fontWeight = FontWeight.SemiBold,
                    )
                }
                Button(
                    onClick = {
                        when {
                            generating -> Unit
                            rows == null -> notice =
                                "Still loading transactions — " +
                                    "try again in a moment."
                            rows.isEmpty() -> notice =
                                "Nothing matches those filters."
                            else -> {
                                notice = null
                                // PDF: share the exact file that
                                // was previewed, when it is ready.
                                onShare(
                                    format,
                                    if (format ==
                                        TransactionExportFormat.PDF &&
                                        previewKey == pdfPreviewKey
                                    ) {
                                        pdfPreviewFile
                                    } else {
                                        null
                                    },
                                )
                            }
                        }
                    },
                    shape = RoundedCornerShape(12.dp),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = StageBrandBlue,
                        contentColor = Color.White,
                    ),
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(52.dp),
                ) {
                    Text(
                        if (generating) {
                            "Preparing your file…"
                        } else {
                            "Share ${format.label}"
                        },
                        fontWeight = FontWeight.SemiBold,
                    )
                }
            }
        },
        confirmButton = {},
        dismissButton = {
            TextButton(onClick = onDismiss) { Text("Close") }
        },
    )
}

/** Pages rendered for the in-app preview; the file has them all. */
private const val PDF_PREVIEW_PAGES = 8

/** Preview render width in px — crisp in the popup, bounded memory. */
private const val PDF_PREVIEW_WIDTH_PX = 720

@Composable
private fun PdfPreview(
    pages: List<ImageBitmap>,
    totalPages: Int,
    loading: Boolean,
    error: String?,
) {
    when {
        loading && pages.isEmpty() -> Box(
            Modifier
                .fillMaxWidth()
                .height(160.dp),
            contentAlignment = Alignment.Center,
        ) {
            Column(horizontalAlignment = Alignment.CenterHorizontally) {
                CircularProgressIndicator(color = StageBrandBlue)
                Spacer(Modifier.height(8.dp))
                Text(
                    "Preparing PDF preview…",
                    fontSize = 13.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }

        error != null && pages.isEmpty() -> Text(
            error,
            fontSize = 13.sp,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )

        pages.isEmpty() -> Text(
            "PDF preview will appear here.",
            fontSize = 13.sp,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )

        else -> Column {
            LazyColumn(
                verticalArrangement = Arrangement.spacedBy(10.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(max = 340.dp)
                    .border(
                        1.dp,
                        MaterialTheme.colorScheme.outline,
                        RoundedCornerShape(12.dp),
                    )
                    .padding(10.dp),
            ) {
                items(pages.size) { index ->
                    val page = pages[index]
                    Image(
                        bitmap = page,
                        contentDescription =
                            "PDF page ${index + 1} of $totalPages",
                        contentScale = ContentScale.FillWidth,
                        modifier = Modifier
                            .fillMaxWidth()
                            .aspectRatio(
                                page.width.toFloat() / page.height.toFloat(),
                            )
                            .border(
                                1.dp,
                                MaterialTheme.colorScheme.outline,
                                RoundedCornerShape(4.dp),
                            ),
                    )
                }
            }
            Spacer(Modifier.height(6.dp))
            Text(
                if (totalPages > pages.size) {
                    "Showing ${pages.size} of $totalPages pages — " +
                        "the file has every page."
                } else {
                    "$totalPages ${if (totalPages == 1) "page" else "pages"}"
                },
                fontSize = 13.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.align(Alignment.CenterHorizontally),
            )
        }
    }
}

/**
 * Render the first [PDF_PREVIEW_PAGES] pages of the generated
 * [file] with [PdfRenderer]. Call off the main thread. Returns
 * the page bitmaps and the file's true page count.
 */
private fun renderPdfPreviewPages(
    file: File,
): Pair<List<ImageBitmap>, Int> {
    val descriptor = ParcelFileDescriptor.open(
        file, ParcelFileDescriptor.MODE_READ_ONLY,
    )
    try {
        val renderer = PdfRenderer(descriptor)
        try {
            val totalPages = renderer.pageCount
            val pages = mutableListOf<ImageBitmap>()
            for (index in 0 until minOf(totalPages, PDF_PREVIEW_PAGES)) {
                val page = renderer.openPage(index)
                try {
                    val width = PDF_PREVIEW_WIDTH_PX
                    val height = (width.toFloat() * page.height / page.width)
                        .toInt().coerceAtLeast(1)
                    val bitmap = Bitmap.createBitmap(
                        width, height, Bitmap.Config.ARGB_8888,
                    )
                    bitmap.eraseColor(AndroidColor.WHITE)
                    page.render(
                        bitmap, null, null,
                        PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY,
                    )
                    pages += bitmap.asImageBitmap()
                } finally {
                    page.close()
                }
            }
            return pages to totalPages
        } finally {
            renderer.close()
        }
    } finally {
        descriptor.close()
    }
}
