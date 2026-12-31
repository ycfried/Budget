package com.getstag.app.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.getstag.app.data.ManualTransactionInsert
import com.getstag.app.data.PostgrestFilter
import com.getstag.app.data.StageException
import com.getstag.app.data.SupabaseClient
import com.getstag.app.data.Transaction
import com.getstag.app.data.TransactionKinds
import com.getstag.app.export.ExportShare
import com.getstag.app.export.ExportTransactionsDialog
import com.getstag.app.ui.theme.StageBrandBlue
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.math.BigDecimal
import java.math.RoundingMode
import java.text.NumberFormat
import java.time.LocalDate
import java.util.Locale
import kotlin.math.abs

private const val TXN_PAGE_SIZE = 25

private fun txnMoney(cents: Int): String {
    val fmt = NumberFormat.getCurrencyInstance(Locale.US)
    val text = fmt.format(abs(cents) / 100.0)
    return if (cents < 0) "-$text" else text
}

private fun txnKindLabel(kind: String): String = when (kind) {
    TransactionKinds.CHARGE -> "Spending"
    TransactionKinds.REFUND -> "Refund"
    TransactionKinds.FUND_CHARGE -> "Extra Spending"
    TransactionKinds.PAYMENT -> "Payment"
    TransactionKinds.CASHBACK -> "Cashback"
    TransactionKinds.TRANSFER -> "Transfer"
    TransactionKinds.INCOME -> "Income"
    TransactionKinds.CHARITY -> "Tzedaka"
    TransactionKinds.EXPENSE -> "Expense"
    else -> kind.replace('_', ' ').replaceFirstChar { it.uppercase() }
}

private fun parseDollarsToCents(raw: String): Int? {
    val cleaned = raw.trim().removePrefix("$").replace(",", "")
    if (cleaned.isEmpty()) return null
    return try {
        BigDecimal(cleaned).setScale(2, RoundingMode.HALF_UP)
            .movePointRight(2).intValueExact()
    } catch (_: Exception) {
        null
    }
}

@Composable
private fun TxnPrimaryButton(
    text: String,
    enabled: Boolean = true,
    container: Color = StageBrandBlue,
    onClick: () -> Unit,
) {
    Button(
        onClick = onClick,
        enabled = enabled,
        shape = RoundedCornerShape(12.dp),
        colors = ButtonDefaults.buttonColors(
            containerColor = container,
            contentColor = Color.White,
        ),
        modifier = Modifier.fillMaxWidth().height(52.dp),
    ) { Text(text, fontWeight = FontWeight.SemiBold) }
}

@Composable
private fun TxnSecondaryButton(
    text: String,
    enabled: Boolean = true,
    onClick: () -> Unit,
) {
    OutlinedButton(
        onClick = onClick,
        enabled = enabled,
        shape = RoundedCornerShape(12.dp),
        modifier = Modifier.fillMaxWidth().height(52.dp),
    ) { Text(text, fontWeight = FontWeight.SemiBold) }
}

/**
 * Transactions: 25 rows at a time with a manual Load More (never an
 * endless auto-scroll), server-side merchant search, tap-a-row
 * actions (reclassify / exclude / delete / restore) and Add Purchase.
 * Excluded rows stay visible, marked Excluded; auto-merged email
 * shells never show. A closed-week refusal asks plainly, then
 * retries the same change confirmed.
 */
@Composable
fun TransactionsScreen(client: SupabaseClient, householdId: String) {
    val scope = rememberCoroutineScope()
    var rows by remember(householdId) { mutableStateOf<List<Transaction>>(emptyList()) }
    // Server rows fetched so far (before hiding auto-merged shells) —
    // this, not rows.size, is the next page's offset.
    var fetchedCount by remember(householdId) { mutableStateOf(0) }
    var hasMore by remember(householdId) { mutableStateOf(false) }
    var loading by remember(householdId) { mutableStateOf(true) }
    var loadingMore by remember(householdId) { mutableStateOf(false) }
    var error by remember(householdId) { mutableStateOf<String?>(null) }
    var message by remember(householdId) { mutableStateOf<String?>(null) }
    var query by remember(householdId) { mutableStateOf("") }
    var selected by remember(householdId) { mutableStateOf<Transaction?>(null) }
    var showAdd by remember(householdId) { mutableStateOf(false) }
    // Export popup state: null rows = the full filtered set is
    // still loading (the list only holds 25-row pages, so export
    // fetches every matching row — never just the loaded page).
    var showExport by remember(householdId) { mutableStateOf(false) }
    var exportRows by remember(householdId) {
        mutableStateOf<List<Transaction>?>(null)
    }
    var exportError by remember(householdId) { mutableStateOf<String?>(null) }
    var exportGenerating by remember(householdId) { mutableStateOf(false) }
    val context = LocalContext.current
    var busy by remember(householdId) { mutableStateOf(false) }
    // Set when the server refuses with the closed-week guard: the
    // confirm dialog re-runs this with confirmClosedWeek = true.
    var closedWeekRetry by remember(householdId) {
        mutableStateOf<(suspend () -> Unit)?>(null)
    }

    fun searchFilters(q: String): List<PostgrestFilter> {
        val clean = q.trim().filterNot { it in "%_*(),\\" }
        return if (clean.isEmpty()) emptyList()
        else listOf(PostgrestFilter.ILike("merchant", "%$clean%"))
    }

    suspend fun loadFirstPage() {
        loading = true
        error = null
        try {
            val page = client.postgrest.transactionsPage(
                householdId = householdId,
                pageSize = TXN_PAGE_SIZE,
                offset = 0,
                serverFilters = searchFilters(query),
            )
            rows = page.rows.filterNot { it.isAutoMergedShell }
            fetchedCount = page.rows.size
            hasMore = page.hasMore
        } catch (e: Exception) {
            error = StageException.displayMessageFor(e)
        } finally {
            loading = false
        }
    }

    suspend fun loadMore() {
        if (loadingMore || !hasMore) return
        loadingMore = true
        try {
            val page = client.postgrest.transactionsPage(
                householdId = householdId,
                pageSize = TXN_PAGE_SIZE,
                offset = fetchedCount,
                serverFilters = searchFilters(query),
            )
            val known = rows.map { it.id }.toSet()
            fetchedCount += page.rows.size
            rows = rows + page.rows.filterNot { it.isAutoMergedShell || it.id in known }
            hasMore = page.hasMore
        } catch (e: Exception) {
            error = StageException.displayMessageFor(e)
        } finally {
            loadingMore = false
        }
    }

    suspend fun fetchAllForExport() {
        exportRows = null
        exportError = null
        try {
            val all = mutableListOf<Transaction>()
            val seen = mutableSetOf<String>()
            var offset = 0
            while (true) {
                val page = client.postgrest.transactionsPage(
                    householdId = householdId,
                    pageSize = 100,
                    offset = offset,
                    serverFilters = searchFilters(query),
                )
                offset += page.rows.size
                for (row in page.rows) {
                    if (!row.isAutoMergedShell && seen.add(row.id)) all += row
                }
                if (!page.hasMore || page.rows.isEmpty()) break
            }
            exportRows = all
        } catch (e: Exception) {
            exportError = StageException.displayMessageFor(e)
        }
    }

    // First load, then debounced search reloads.
    var firstQuery by remember(householdId) { mutableStateOf(true) }
    LaunchedEffect(householdId) { loadFirstPage() }
    LaunchedEffect(query) {
        if (firstQuery) {
            firstQuery = false
            return@LaunchedEffect
        }
        delay(400)
        loadFirstPage()
    }

    fun runAction(successMessage: String, action: suspend (Boolean) -> Unit) {
        if (busy) return
        busy = true
        message = null
        scope.launch {
            try {
                action(false)
                selected = null
                message = successMessage
                loadFirstPage()
            } catch (e: StageException.ClosedWeek) {
                closedWeekRetry = {
                    action(true)
                    selected = null
                    message = successMessage
                    loadFirstPage()
                }
            } catch (e: Exception) {
                error = StageException.displayMessageFor(e)
            } finally {
                busy = false
            }
        }
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
            .padding(horizontal = 16.dp),
    ) {
        Spacer(Modifier.height(16.dp))
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(
                "Transactions",
                fontSize = 28.sp,
                fontWeight = FontWeight.Bold,
                color = MaterialTheme.colorScheme.onBackground,
                modifier = Modifier.weight(1f),
            )
            TextButton(onClick = { scope.launch { loadFirstPage() } }, enabled = !loading) {
                Text("Refresh")
            }
        }
        Spacer(Modifier.height(12.dp))
        OutlinedTextField(
            value = query,
            onValueChange = { query = it },
            label = { Text("Search") },
            placeholder = { Text("Merchant name") },
            singleLine = true,
            shape = RoundedCornerShape(12.dp),
            modifier = Modifier.fillMaxWidth(),
        )
        Spacer(Modifier.height(12.dp))
        Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            Box(Modifier.weight(1f)) {
                TxnPrimaryButton("Add Purchase", enabled = !busy) {
                    showAdd = true
                }
            }
            Box(Modifier.weight(1f)) {
                // Outlined, not blue — adjacent buttons never share
                // a colour.
                TxnSecondaryButton("Export", enabled = !busy) {
                    showExport = true
                    scope.launch { fetchAllForExport() }
                }
            }
        }
        message?.let {
            Spacer(Modifier.height(10.dp))
            Text(it, color = MaterialTheme.colorScheme.primary, fontWeight = FontWeight.SemiBold)
        }
        error?.let {
            Spacer(Modifier.height(10.dp))
            Text(it, color = MaterialTheme.colorScheme.error, fontWeight = FontWeight.SemiBold)
            Spacer(Modifier.height(8.dp))
            TxnSecondaryButton("Try Again") { scope.launch { loadFirstPage() } }
        }
        Spacer(Modifier.height(12.dp))

        when {
            loading && rows.isEmpty() -> Box(
                Modifier.fillMaxSize(),
                contentAlignment = Alignment.Center,
            ) { CircularProgressIndicator(color = StageBrandBlue) }

            rows.isEmpty() && error == null -> Box(
                Modifier.fillMaxSize(),
                contentAlignment = Alignment.Center,
            ) {
                Text(
                    if (query.isBlank()) "No transactions yet."
                    else "No transactions match \"${query.trim()}\".",
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }

            else -> LazyColumn(
                verticalArrangement = Arrangement.spacedBy(10.dp),
                modifier = Modifier.fillMaxSize(),
            ) {
                items(rows, key = { it.id }) { txn ->
                    TransactionRow(txn) { selected = txn }
                }
                if (hasMore) {
                    item {
                        Column {
                            TxnSecondaryButton(
                                if (loadingMore) "Loading…" else "Load More",
                                enabled = !loadingMore,
                            ) { scope.launch { loadMore() } }
                            Spacer(Modifier.height(20.dp))
                        }
                    }
                } else {
                    item { Spacer(Modifier.height(20.dp)) }
                }
            }
        }
    }

    if (showExport) {
        ExportTransactionsDialog(
            rows = exportRows,
            error = exportError,
            filterLine = query.trim().takeIf { it.isNotEmpty() }
                ?.let { "Search: $it" },
            generating = exportGenerating,
            onShare = { format ->
                val rowsToExport = exportRows.orEmpty()
                if (!exportGenerating && rowsToExport.isNotEmpty()) {
                    exportGenerating = true
                    val filterLine = query.trim()
                        .takeIf { it.isNotEmpty() }
                        ?.let { "Search: $it" }
                    scope.launch {
                        try {
                            val file = withContext(Dispatchers.IO) {
                                ExportShare.writeExportFile(
                                    context = context,
                                    format = format,
                                    transactions = rowsToExport,
                                    // The screen is not given the
                                    // household name; iOS falls back
                                    // to "Household" the same way.
                                    householdName = "Household",
                                    filterLine = filterLine,
                                )
                            }
                            ExportShare.shareExportFile(context, format, file)
                        } catch (e: Exception) {
                            exportError = StageException.displayMessageFor(e)
                        } finally {
                            exportGenerating = false
                        }
                    }
                }
            },
            onDismiss = { if (!exportGenerating) showExport = false },
        )
    }

    selected?.let { txn ->
        TransactionActionsDialog(
            txn = txn,
            busy = busy,
            onDismiss = { if (!busy) selected = null },
            onReclassify = { kind, reason ->
                if (kind == TransactionKinds.CHARITY) {
                    runAction("Marked as Tzedaka.") {
                        client.rpcs.markTransactionCharity(txn.id)
                    }
                } else {
                    runAction("Changed to ${txnKindLabel(kind)}.") { confirm ->
                        client.rpcs.reclassifyTransaction(txn.id, kind, reason, confirm)
                    }
                }
            },
            onExclude = { reason ->
                runAction("Excluded.") { confirm ->
                    client.rpcs.excludeTransaction(txn.id, reason, confirm)
                }
            },
            onRestore = {
                runAction("Restored.") { confirm ->
                    client.rpcs.restoreTransaction(txn.id, confirm)
                }
            },
            onDelete = {
                runAction("Deleted.") { client.rpcs.deleteTransaction(txn.id) }
            },
        )
    }

    if (showAdd) {
        AddPurchaseDialog(
            busy = busy,
            onDismiss = { if (!busy) showAdd = false },
            onSave = { merchant, amountCents, date, cardSuffix ->
                if (busy) return@AddPurchaseDialog
                busy = true
                scope.launch {
                    try {
                        client.postgrest.insertTransactions(
                            listOf(
                                ManualTransactionInsert(
                                    householdId = householdId,
                                    date = date,
                                    rawMerchant = merchant,
                                    amountCents = amountCents,
                                    cardSuffix = cardSuffix,
                                ),
                            ),
                        )
                        showAdd = false
                        message = "Purchase added."
                        loadFirstPage()
                    } catch (e: Exception) {
                        error = StageException.displayMessageFor(e)
                    } finally {
                        busy = false
                    }
                }
            },
        )
    }

    closedWeekRetry?.let { retry ->
        AlertDialog(
            onDismissRequest = { closedWeekRetry = null },
            title = { Text("This week is already closed") },
            text = {
                Text(
                    "This transaction is in a week that has already closed. " +
                        "Changing it will recalculate that week and carry the " +
                        "corrected figures forward. Continue?",
                )
            },
            confirmButton = {
                Button(
                    onClick = {
                        closedWeekRetry = null
                        busy = true
                        scope.launch {
                            try {
                                retry()
                            } catch (e: Exception) {
                                error = StageException.displayMessageFor(e)
                            } finally {
                                busy = false
                            }
                        }
                    },
                    shape = RoundedCornerShape(12.dp),
                    colors = ButtonDefaults.buttonColors(
                        containerColor = StageBrandBlue,
                        contentColor = Color.White,
                    ),
                    modifier = Modifier.height(52.dp),
                ) { Text("Continue") }
            },
            dismissButton = {
                OutlinedButton(
                    onClick = { closedWeekRetry = null },
                    shape = RoundedCornerShape(12.dp),
                    modifier = Modifier.height(52.dp),
                ) { Text("Cancel") }
            },
        )
    }
}

@Composable
private fun TransactionRow(txn: Transaction, onClick: () -> Unit) {
    val muted = MaterialTheme.colorScheme.onSurfaceVariant
    Card(
        shape = RoundedCornerShape(16.dp),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface),
        modifier = Modifier
            .fillMaxWidth()
            .border(1.dp, MaterialTheme.colorScheme.outline, RoundedCornerShape(16.dp))
            .clickable { onClick() },
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier.padding(16.dp),
        ) {
            // Monogram tile (no logo loading in v1 — a wrong logo is
            // worse than a monogram).
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier
                    .size(44.dp)
                    .background(
                        MaterialTheme.colorScheme.primaryContainer,
                        RoundedCornerShape(12.dp),
                    ),
            ) {
                Text(
                    txn.merchant.trim().firstOrNull()?.uppercase() ?: "?",
                    fontWeight = FontWeight.Bold,
                    color = MaterialTheme.colorScheme.onPrimaryContainer,
                )
            }
            Spacer(Modifier.size(12.dp))
            Column(Modifier.weight(1f)) {
                Text(
                    txn.merchant,
                    fontWeight = FontWeight.SemiBold,
                    color = if (txn.isInTrash) muted else MaterialTheme.colorScheme.onSurface,
                )
                val details = buildList {
                    add(txn.date)
                    add(txnKindLabel(txn.kind))
                    if (txn.cardSuffix.isNotBlank() && txn.cardSuffix != "0000") {
                        add("•• ${txn.cardSuffix}")
                    }
                    txn.p2pMethod?.let { add(it.replace('_', ' ')) }
                    if (txn.state == "provisional") add("Pending")
                    if (txn.isInTrash) add("Excluded")
                }.joinToString(" · ")
                Text(details, fontSize = 13.sp, color = muted)
            }
            Text(
                txnMoney(txn.amountCents),
                fontWeight = FontWeight.Bold,
                color = when {
                    txn.isInTrash -> muted
                    txn.isInflow -> MaterialTheme.colorScheme.primary
                    else -> MaterialTheme.colorScheme.onSurface
                },
            )
        }
    }
}

@Composable
private fun TransactionActionsDialog(
    txn: Transaction,
    busy: Boolean,
    onDismiss: () -> Unit,
    onReclassify: (kind: String, reason: String) -> Unit,
    onExclude: (reason: String) -> Unit,
    onRestore: () -> Unit,
    onDelete: () -> Unit,
) {
    var showKinds by remember(txn.id) { mutableStateOf(false) }
    var confirmDelete by remember(txn.id) { mutableStateOf(false) }
    var reason by remember(txn.id) { mutableStateOf("") }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(txn.merchant) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Text(
                    "${txnMoney(txn.amountCents)} · ${txn.date} · ${txnKindLabel(txn.kind)}" +
                        if (txn.isInTrash) " · Excluded" else "",
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                when {
                    confirmDelete -> {
                        Text("Delete this transaction permanently?")
                        TxnPrimaryButton(
                            "Delete",
                            enabled = !busy,
                            container = MaterialTheme.colorScheme.error,
                        ) { onDelete() }
                        TxnSecondaryButton("Keep It", enabled = !busy) {
                            confirmDelete = false
                        }
                    }

                    showKinds -> {
                        Text("Change to:", fontWeight = FontWeight.SemiBold)
                        OutlinedTextField(
                            value = reason,
                            onValueChange = { reason = it },
                            label = { Text("Reason (optional)") },
                            singleLine = true,
                            shape = RoundedCornerShape(12.dp),
                            modifier = Modifier.fillMaxWidth(),
                        )
                        (TransactionKinds.RECLASSIFIABLE + TransactionKinds.CHARITY)
                            .filter { it != txn.kind }
                            .forEach { kind ->
                                TxnSecondaryButton(txnKindLabel(kind), enabled = !busy) {
                                    onReclassify(kind, reason.trim())
                                }
                            }
                        TextButton(onClick = { showKinds = false }) { Text("Back") }
                    }

                    else -> {
                        TxnPrimaryButton("Reclassify", enabled = !busy) { showKinds = true }
                        if (txn.isInTrash) {
                            TxnSecondaryButton("Restore", enabled = !busy) { onRestore() }
                        } else {
                            TxnSecondaryButton("Exclude", enabled = !busy) {
                                onExclude(reason.trim())
                            }
                        }
                        OutlinedButton(
                            onClick = { confirmDelete = true },
                            enabled = !busy,
                            shape = RoundedCornerShape(12.dp),
                            colors = ButtonDefaults.outlinedButtonColors(
                                contentColor = MaterialTheme.colorScheme.error,
                            ),
                            modifier = Modifier.fillMaxWidth().height(52.dp),
                        ) { Text("Delete", fontWeight = FontWeight.SemiBold) }
                    }
                }
            }
        },
        confirmButton = {},
        dismissButton = {
            TextButton(onClick = onDismiss, enabled = !busy) { Text("Close") }
        },
    )
}

@Composable
private fun AddPurchaseDialog(
    busy: Boolean,
    onDismiss: () -> Unit,
    onSave: (merchant: String, amountCents: Int, date: String, cardSuffix: String) -> Unit,
) {
    var merchant by remember { mutableStateOf("") }
    var amount by remember { mutableStateOf("") }
    var date by remember { mutableStateOf(LocalDate.now().toString()) }
    var card by remember { mutableStateOf("") }
    var validation by remember { mutableStateOf<String?>(null) }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Add Purchase") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                OutlinedTextField(
                    value = merchant,
                    onValueChange = { merchant = it },
                    label = { Text("Merchant") },
                    singleLine = true,
                    shape = RoundedCornerShape(12.dp),
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = amount,
                    onValueChange = { amount = it },
                    label = { Text("Amount") },
                    placeholder = { Text("0.00") },
                    singleLine = true,
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal),
                    shape = RoundedCornerShape(12.dp),
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = date,
                    onValueChange = { date = it },
                    label = { Text("Date (YYYY-MM-DD)") },
                    singleLine = true,
                    shape = RoundedCornerShape(12.dp),
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = card,
                    onValueChange = { card = it.filter { c -> c.isDigit() }.take(4) },
                    label = { Text("Card last 4 (optional)") },
                    singleLine = true,
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Number),
                    shape = RoundedCornerShape(12.dp),
                    modifier = Modifier.fillMaxWidth(),
                )
                validation?.let {
                    Text(it, color = MaterialTheme.colorScheme.error)
                }
            }
        },
        confirmButton = {
            Button(
                onClick = {
                    val cents = parseDollarsToCents(amount)
                    val parsedDate = try {
                        LocalDate.parse(date.trim()).toString()
                    } catch (_: Exception) {
                        null
                    }
                    validation = when {
                        merchant.isBlank() -> "Enter the merchant."
                        cents == null || cents <= 0 -> "Enter an amount above $0."
                        parsedDate == null -> "Enter the date as YYYY-MM-DD."
                        card.isNotEmpty() && card.length != 4 ->
                            "Card last 4 must be 4 digits, or leave it blank."
                        else -> null
                    }
                    if (validation == null && cents != null && parsedDate != null) {
                        onSave(
                            merchant.trim(),
                            cents,
                            parsedDate,
                            card.ifEmpty { "0000" },
                        )
                    }
                },
                enabled = !busy,
                shape = RoundedCornerShape(12.dp),
                colors = ButtonDefaults.buttonColors(
                    containerColor = StageBrandBlue,
                    contentColor = Color.White,
                ),
                modifier = Modifier.height(52.dp),
            ) { Text("Add") }
        },
        dismissButton = {
            OutlinedButton(
                onClick = onDismiss,
                enabled = !busy,
                shape = RoundedCornerShape(12.dp),
                modifier = Modifier.height(52.dp),
            ) { Text("Cancel") }
        },
    )
}
