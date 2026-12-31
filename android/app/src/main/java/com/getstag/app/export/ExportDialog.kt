package com.getstag.app.export

import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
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
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.getstag.app.data.Transaction
import com.getstag.app.ui.theme.StageBrandBlue

/**
 * Export popup: Format (PDF / Excel / Word — no CSV, owner
 * Dec 14, 2026) at the top, the live count + net, a bounded
 * preview of exactly the rows the file will contain, and Share.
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
    onShare: (TransactionExportFormat) -> Unit,
    onDismiss: () -> Unit,
) {
    var format by remember { mutableStateOf(TransactionExportFormat.PDF) }
    var notice by remember { mutableStateOf<String?>(null) }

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
                        LazyColumn(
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
                                                .merchantDisplay(txn),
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
                                onShare(format)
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
