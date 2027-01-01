package com.getstag.app.export

import android.content.Context
import android.content.Intent
import androidx.core.content.FileProvider
import com.getstag.app.data.MerchantDisplayResolver
import com.getstag.app.data.Transaction
import java.io.File
import java.io.FileOutputStream

/**
 * Writes one generated export file into the app cache and hands
 * it to the Android share sheet through a [FileProvider] URI —
 * the user picks save / email / print; nothing is auto-emailed
 * or auto-saved anywhere. The provider authority is
 * `<applicationId>.fileprovider` (see AndroidManifest.xml) and
 * `res/xml/file_paths.xml` exposes only `cache/exports/`.
 *
 * Call [writeExportFile] off the main thread; call
 * [shareExportFile] on it.
 */
object ExportShare {

    fun writeExportFile(
        context: Context,
        format: TransactionExportFormat,
        transactions: List<Transaction>,
        householdName: String,
        filterLine: String?,
        fundNames: Map<String, String> = emptyMap(),
        merchants: MerchantDisplayResolver? = null,
    ): File {
        val dir = File(context.cacheDir, "exports").apply { mkdirs() }
        val file = File(dir, format.fileName(transactions))
        when (format) {
            TransactionExportFormat.PDF -> {
                val statement = TransactionExport.statement(
                    transactions = transactions,
                    householdName = householdName,
                    filterLine = filterLine,
                    fundNames = fundNames,
                    merchants = merchants,
                )
                FileOutputStream(file).use { out ->
                    TransactionExportPdf.write(statement, out)
                }
            }
            TransactionExportFormat.EXCEL ->
                file.writeBytes(
                    TransactionExport.xlsxBytes(
                        transactions, fundNames, merchants,
                    ),
                )
            TransactionExportFormat.WORD -> file.writeBytes(
                TransactionExport.docxBytes(
                    transactions = transactions,
                    householdName = householdName,
                    filterLine = filterLine,
                    fundNames = fundNames,
                    merchants = merchants,
                ),
            )
        }
        return file
    }

    fun shareExportFile(
        context: Context,
        format: TransactionExportFormat,
        file: File,
    ) {
        val uri = FileProvider.getUriForFile(
            context,
            "${context.packageName}.fileprovider",
            file,
        )
        val intent = Intent(Intent.ACTION_SEND).apply {
            type = format.mimeType
            putExtra(Intent.EXTRA_STREAM, uri)
            putExtra(Intent.EXTRA_SUBJECT, file.name)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
        }
        context.startActivity(
            Intent.createChooser(intent, "Share ${format.label}"),
        )
    }
}
