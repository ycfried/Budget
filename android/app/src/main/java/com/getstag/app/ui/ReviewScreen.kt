package com.getstag.app.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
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
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.getstag.app.data.DuplicateCandidate
import com.getstag.app.data.DuplicateResolutionActions
import com.getstag.app.data.HeldRefund
import com.getstag.app.data.HeldRefundActions
import com.getstag.app.data.P2PReviewItem
import com.getstag.app.data.RefundDestinations
import com.getstag.app.data.SplitRefundReviewItem
import com.getstag.app.data.StageException
import com.getstag.app.data.SupabaseClient
import com.getstag.app.data.Transaction
import com.getstag.app.ui.theme.StageBrandBlue
import kotlinx.coroutines.launch
import java.text.NumberFormat
import java.util.Locale
import kotlin.math.abs

private fun reviewMoney(cents: Int): String {
    val text = NumberFormat.getCurrencyInstance(Locale.US).format(abs(cents) / 100.0)
    return if (cents < 0) "-$text" else text
}

@Composable
private fun ReviewPrimaryButton(
    text: String,
    enabled: Boolean = true,
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
) {
    Button(
        onClick = onClick,
        enabled = enabled,
        shape = RoundedCornerShape(12.dp),
        colors = ButtonDefaults.buttonColors(
            containerColor = StageBrandBlue,
            contentColor = Color.White,
        ),
        modifier = modifier.height(52.dp),
    ) { Text(text, fontWeight = FontWeight.SemiBold) }
}

@Composable
private fun ReviewSecondaryButton(
    text: String,
    enabled: Boolean = true,
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
) {
    OutlinedButton(
        onClick = onClick,
        enabled = enabled,
        shape = RoundedCornerShape(12.dp),
        modifier = modifier.height(52.dp),
    ) { Text(text, fontWeight = FontWeight.SemiBold) }
}

@Composable
private fun ReviewCard(content: @Composable () -> Unit) {
    Card(
        shape = RoundedCornerShape(16.dp),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface),
        modifier = Modifier
            .fillMaxWidth()
            .border(1.dp, MaterialTheme.colorScheme.outline, RoundedCornerShape(16.dp)),
    ) {
        Column(
            verticalArrangement = Arrangement.spacedBy(10.dp),
            modifier = Modifier.padding(16.dp),
        ) { content() }
    }
}

@Composable
private fun ReviewSectionTitle(text: String, count: Int) {
    Text(
        "$text ($count)",
        fontSize = 20.sp,
        fontWeight = FontWeight.Bold,
        color = MaterialTheme.colorScheme.onBackground,
    )
}

/**
 * Review: everything waiting on a decision — possible duplicates,
 * unlinked refunds (link to a purchase, or send the money to a
 * destination), held refunds, split-refund decisions and P2P method
 * questions. Settled items never reappear: every list here is the
 * server's pending queue, reloaded after each decision.
 */
@Composable
fun ReviewScreen(client: SupabaseClient, householdId: String) {
    val scope = rememberCoroutineScope()
    var duplicates by remember(householdId) { mutableStateOf<List<DuplicateCandidate>>(emptyList()) }
    var refunds by remember(householdId) { mutableStateOf<List<Transaction>>(emptyList()) }
    var held by remember(householdId) { mutableStateOf<List<HeldRefund>>(emptyList()) }
    var splitRefunds by remember(householdId) {
        mutableStateOf<List<SplitRefundReviewItem>>(emptyList())
    }
    var p2pItems by remember(householdId) { mutableStateOf<List<P2PReviewItem>>(emptyList()) }
    // Merchant/amount lookup for held/split/P2P rows, from refund +
    // purchase rows already loaded for the refund queue.
    var txnById by remember(householdId) { mutableStateOf<Map<String, Transaction>>(emptyMap()) }
    var loading by remember(householdId) { mutableStateOf(true) }
    var error by remember(householdId) { mutableStateOf<String?>(null) }
    var message by remember(householdId) { mutableStateOf<String?>(null) }
    var busyId by remember(householdId) { mutableStateOf<String?>(null) }
    var linkFor by remember(householdId) { mutableStateOf<Transaction?>(null) }
    var closedWeekRetry by remember(householdId) {
        mutableStateOf<(suspend () -> Unit)?>(null)
    }

    suspend fun load() {
        loading = true
        error = null
        try {
            duplicates = client.postgrest.pendingDuplicateCandidates(householdId)
            val allRefunds = client.postgrest.refundRows(householdId)
            // Unlinked = not in Trash and not linked to a purchase.
            // Linked refunds are settled and stay out of Review.
            refunds = allRefunds.filter { !it.isInTrash && it.originalPurchaseId == null }
            held = client.postgrest.heldRefunds(householdId)
                .filter { it.status == "held" || it.status == "pending" }
            splitRefunds = client.postgrest.pendingSplitRefundReviewItems(householdId)
            p2pItems = client.postgrest.pendingP2PReviewItems(householdId)
            val purchases = client.postgrest.purchaseRowsForRefundReview(householdId)
            txnById = (allRefunds + purchases).associateBy { it.id }
        } catch (e: Exception) {
            error = StageException.displayMessageFor(e)
        } finally {
            loading = false
        }
    }

    LaunchedEffect(householdId) { load() }

    fun run(id: String, successMessage: String, action: suspend (Boolean) -> Unit) {
        if (busyId != null) return
        busyId = id
        message = null
        scope.launch {
            try {
                action(false)
                message = successMessage
                load()
            } catch (e: StageException.ClosedWeek) {
                closedWeekRetry = {
                    action(true)
                    message = successMessage
                    load()
                }
            } catch (e: Exception) {
                error = StageException.displayMessageFor(e)
            } finally {
                busyId = null
            }
        }
    }

    val totalPending = duplicates.size + refunds.size + held.size +
        splitRefunds.size + p2pItems.size

    Column(
        modifier = Modifier
            .fillMaxSize()
            .background(MaterialTheme.colorScheme.background)
            .padding(horizontal = 16.dp),
    ) {
        Spacer(Modifier.height(16.dp))
        Row(verticalAlignment = Alignment.CenterVertically) {
            Text(
                "Review",
                fontSize = 28.sp,
                fontWeight = FontWeight.Bold,
                color = MaterialTheme.colorScheme.onBackground,
                modifier = Modifier.weight(1f),
            )
            TextButton(onClick = { scope.launch { load() } }, enabled = !loading) {
                Text("Refresh")
            }
        }
        message?.let {
            Spacer(Modifier.height(8.dp))
            Text(it, color = MaterialTheme.colorScheme.primary, fontWeight = FontWeight.SemiBold)
        }
        error?.let {
            Spacer(Modifier.height(8.dp))
            Text(it, color = MaterialTheme.colorScheme.error, fontWeight = FontWeight.SemiBold)
            Spacer(Modifier.height(8.dp))
            ReviewSecondaryButton("Try Again", modifier = Modifier.fillMaxWidth()) {
                scope.launch { load() }
            }
        }
        Spacer(Modifier.height(12.dp))

        when {
            loading && totalPending == 0 -> Box(
                Modifier.fillMaxSize(),
                contentAlignment = Alignment.Center,
            ) { CircularProgressIndicator(color = StageBrandBlue) }

            totalPending == 0 && error == null -> Box(
                Modifier.fillMaxSize(),
                contentAlignment = Alignment.Center,
            ) {
                Text(
                    "Nothing to review. You're all caught up.",
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }

            else -> LazyColumn(
                verticalArrangement = Arrangement.spacedBy(12.dp),
                modifier = Modifier.fillMaxSize(),
            ) {
                if (duplicates.isNotEmpty()) {
                    item { ReviewSectionTitle("Possible Duplicates", duplicates.size) }
                    items(duplicates.size, key = { "dup-${duplicates[it].id}" }) { index ->
                        val candidate = duplicates[index]
                        ReviewCard {
                            Text(
                                "Are these the same charge?",
                                fontWeight = FontWeight.SemiBold,
                                color = MaterialTheme.colorScheme.onSurface,
                            )
                            Text(
                                candidate.merchantA,
                                color = MaterialTheme.colorScheme.onSurface,
                            )
                            Text(
                                candidate.merchantB,
                                color = MaterialTheme.colorScheme.onSurface,
                            )
                            if (candidate.reason.isNotBlank()) {
                                Text(
                                    candidate.reason,
                                    fontSize = 13.sp,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                                ReviewPrimaryButton(
                                    "Same Charge",
                                    enabled = busyId == null,
                                    modifier = Modifier.weight(1f),
                                ) {
                                    run(candidate.id, "Merged into one charge.") { confirm ->
                                        client.rpcs.resolveDuplicateCandidate(
                                            candidateId = candidate.id,
                                            action = DuplicateResolutionActions.MERGE,
                                            note = "",
                                            rememberAlias = false,
                                            confirmClosedWeek = confirm,
                                        )
                                    }
                                }
                                ReviewSecondaryButton(
                                    "Keep Both",
                                    enabled = busyId == null,
                                    modifier = Modifier.weight(1f),
                                ) {
                                    run(candidate.id, "Kept both charges.") { confirm ->
                                        client.rpcs.resolveDuplicateCandidate(
                                            candidateId = candidate.id,
                                            action = DuplicateResolutionActions.SEPARATE,
                                            note = "",
                                            rememberAlias = false,
                                            confirmClosedWeek = confirm,
                                        )
                                    }
                                }
                            }
                        }
                    }
                }

                if (refunds.isNotEmpty()) {
                    item { ReviewSectionTitle("Refunds", refunds.size) }
                    items(refunds.size, key = { "refund-${refunds[it].id}" }) { index ->
                        val refund = refunds[index]
                        ReviewCard {
                            Row {
                                Column(Modifier.weight(1f)) {
                                    Text(
                                        refund.merchant,
                                        fontWeight = FontWeight.SemiBold,
                                        color = MaterialTheme.colorScheme.onSurface,
                                    )
                                    Text(
                                        refund.date +
                                            if (refund.isPendingRefund) " · Pending" else "",
                                        fontSize = 13.sp,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                }
                                Text(
                                    reviewMoney(refund.amountCents),
                                    fontWeight = FontWeight.Bold,
                                    color = MaterialTheme.colorScheme.primary,
                                )
                            }
                            Text(
                                "Link it to the purchase it refunds, or send the money to:",
                                fontSize = 13.sp,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                            ReviewPrimaryButton(
                                "Link to a Purchase",
                                enabled = busyId == null,
                                modifier = Modifier.fillMaxWidth(),
                            ) { linkFor = refund }
                            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                                ReviewSecondaryButton(
                                    "Spending",
                                    enabled = busyId == null,
                                    modifier = Modifier.weight(1f),
                                ) {
                                    run(refund.id, "Refund sent to Spending.") { confirm ->
                                        client.rpcs.decideRefundDestination(
                                            refund.id,
                                            RefundDestinations.SPENDING,
                                            confirmClosedWeek = confirm,
                                        )
                                    }
                                }
                                ReviewSecondaryButton(
                                    "Tzedaka",
                                    enabled = busyId == null,
                                    modifier = Modifier.weight(1f),
                                ) {
                                    run(refund.id, "Refund sent to Tzedaka.") { confirm ->
                                        client.rpcs.decideRefundDestination(
                                            refund.id,
                                            RefundDestinations.TZEDAKA,
                                            confirmClosedWeek = confirm,
                                        )
                                    }
                                }
                            }
                            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                                ReviewSecondaryButton(
                                    "Extra Spending",
                                    enabled = busyId == null,
                                    modifier = Modifier.weight(1f),
                                ) {
                                    run(refund.id, "Refund sent to Extra Spending.") { confirm ->
                                        client.rpcs.decideRefundDestination(
                                            refund.id,
                                            RefundDestinations.EXTRA_SPENDING,
                                            confirmClosedWeek = confirm,
                                        )
                                    }
                                }
                                ReviewSecondaryButton(
                                    "Debt",
                                    enabled = busyId == null,
                                    modifier = Modifier.weight(1f),
                                ) {
                                    run(refund.id, "Refund sent to Debt.") { confirm ->
                                        client.rpcs.decideRefundDestination(
                                            refund.id,
                                            RefundDestinations.DEBT,
                                            confirmClosedWeek = confirm,
                                        )
                                    }
                                }
                            }
                        }
                    }
                }

                if (held.isNotEmpty()) {
                    item { ReviewSectionTitle("Held Refunds", held.size) }
                    items(held.size, key = { "held-${held[it].id}" }) { index ->
                        val item = held[index]
                        val refund = txnById[item.refundTransactionId]
                        ReviewCard {
                            Text(
                                refund?.merchant ?: "Refund",
                                fontWeight = FontWeight.SemiBold,
                                color = MaterialTheme.colorScheme.onSurface,
                            )
                            Text(
                                "${reviewMoney(item.heldCents)} held" +
                                    (refund?.let { " · ${it.date}" } ?: ""),
                                fontSize = 13.sp,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                                ReviewPrimaryButton(
                                    "Release",
                                    enabled = busyId == null,
                                    modifier = Modifier.weight(1f),
                                ) {
                                    run(item.id, "Held refund released.") {
                                        client.rpcs.resolveHeldRefund(
                                            item.id, HeldRefundActions.RELEASE, "",
                                        )
                                    }
                                }
                                ReviewSecondaryButton(
                                    "Write Off",
                                    enabled = busyId == null,
                                    modifier = Modifier.weight(1f),
                                ) {
                                    run(item.id, "Held refund written off.") {
                                        client.rpcs.resolveHeldRefund(
                                            item.id, HeldRefundActions.WRITE_OFF, "",
                                        )
                                    }
                                }
                            }
                        }
                    }
                }

                if (splitRefunds.isNotEmpty()) {
                    item { ReviewSectionTitle("Split Refunds", splitRefunds.size) }
                    items(splitRefunds.size, key = { "split-${splitRefunds[it].id}" }) { index ->
                        val item = splitRefunds[index]
                        val refund = txnById[item.refundTransactionId]
                        ReviewCard {
                            Text(
                                refund?.merchant ?: "Split purchase refund",
                                fontWeight = FontWeight.SemiBold,
                                color = MaterialTheme.colorScheme.onSurface,
                            )
                            Text(
                                "${reviewMoney(item.amountCents)} — where should it go?",
                                fontSize = 13.sp,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                                ReviewPrimaryButton(
                                    "Spending",
                                    enabled = busyId == null,
                                    modifier = Modifier.weight(1f),
                                ) {
                                    run(item.id, "Split refund sent to Spending.") {
                                        client.rpcs.decideSplitRefundReview(
                                            item.id, RefundDestinations.SPENDING,
                                        )
                                    }
                                }
                                ReviewSecondaryButton(
                                    "Tzedaka",
                                    enabled = busyId == null,
                                    modifier = Modifier.weight(1f),
                                ) {
                                    run(item.id, "Split refund sent to Tzedaka.") {
                                        client.rpcs.decideSplitRefundReview(
                                            item.id, RefundDestinations.TZEDAKA,
                                        )
                                    }
                                }
                            }
                        }
                    }
                }

                if (p2pItems.isNotEmpty()) {
                    item { ReviewSectionTitle("How Was This Paid?", p2pItems.size) }
                    items(p2pItems.size, key = { "p2p-${p2pItems[it].id}" }) { index ->
                        val item = p2pItems[index]
                        val txn = txnById[item.transactionId]
                        ReviewCard {
                            Text(
                                txn?.merchant ?: "Payment",
                                fontWeight = FontWeight.SemiBold,
                                color = MaterialTheme.colorScheme.onSurface,
                            )
                            if (txn != null) {
                                Text(
                                    "${reviewMoney(txn.amountCents)} · ${txn.date}",
                                    fontSize = 13.sp,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                )
                            }
                            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                                ReviewPrimaryButton(
                                    "Zelle",
                                    enabled = busyId == null,
                                    modifier = Modifier.weight(1f),
                                ) {
                                    run(item.id, "Marked as Zelle.") {
                                        client.rpcs.resolveP2PReviewItem(item.id, "zelle")
                                    }
                                }
                                ReviewSecondaryButton(
                                    "Cash App",
                                    enabled = busyId == null,
                                    modifier = Modifier.weight(1f),
                                ) {
                                    run(item.id, "Marked as Cash App.") {
                                        client.rpcs.resolveP2PReviewItem(item.id, "cash_app")
                                    }
                                }
                            }
                            Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                                ReviewSecondaryButton(
                                    "Venmo",
                                    enabled = busyId == null,
                                    modifier = Modifier.weight(1f),
                                ) {
                                    run(item.id, "Marked as Venmo.") {
                                        client.rpcs.resolveP2PReviewItem(item.id, "venmo")
                                    }
                                }
                                ReviewSecondaryButton(
                                    "PayPal",
                                    enabled = busyId == null,
                                    modifier = Modifier.weight(1f),
                                ) {
                                    run(item.id, "Marked as PayPal.") {
                                        client.rpcs.resolveP2PReviewItem(item.id, "paypal")
                                    }
                                }
                            }
                        }
                    }
                }

                item { Spacer(Modifier.height(20.dp)) }
            }
        }
    }

    linkFor?.let { refund ->
        LinkRefundDialog(
            client = client,
            householdId = householdId,
            refund = refund,
            onDismiss = { linkFor = null },
            onLink = { purchase ->
                linkFor = null
                run(refund.id, "Refund linked to ${purchase.merchant}.") { confirm ->
                    client.rpcs.linkRefund(refund.id, purchase.id, confirm)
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
                    "This is in a week that has already closed. Continuing will " +
                        "recalculate that week and carry the corrected figures " +
                        "forward. Continue?",
                )
            },
            confirmButton = {
                Button(
                    onClick = {
                        closedWeekRetry = null
                        scope.launch {
                            try {
                                retry()
                            } catch (e: Exception) {
                                error = StageException.displayMessageFor(e)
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
private fun LinkRefundDialog(
    client: SupabaseClient,
    householdId: String,
    refund: Transaction,
    onDismiss: () -> Unit,
    onLink: (Transaction) -> Unit,
) {
    var candidates by remember(refund.id) { mutableStateOf<List<Transaction>>(emptyList()) }
    var loading by remember(refund.id) { mutableStateOf(true) }
    var error by remember(refund.id) { mutableStateOf<String?>(null) }

    LaunchedEffect(refund.id) {
        try {
            // Same-merchant candidates first (stem = first word);
            // fall back to any purchase of the same amount.
            val stem = refund.merchant.trim().split(Regex("\\s+")).firstOrNull()
            var found = client.postgrest.refundLinkCandidates(
                householdId = householdId,
                refundDate = refund.date,
                merchantStem = stem,
                amountCents = abs(refund.amountCents),
            )
            if (found.isEmpty()) {
                found = client.postgrest.refundLinkCandidates(
                    householdId = householdId,
                    refundDate = refund.date,
                    merchantStem = stem,
                )
            }
            if (found.isEmpty()) {
                found = client.postgrest.refundLinkCandidates(
                    householdId = householdId,
                    refundDate = refund.date,
                    merchantStem = null,
                    amountCents = abs(refund.amountCents),
                )
            }
            candidates = found.filterNot { it.isInTrash }
        } catch (e: Exception) {
            error = StageException.displayMessageFor(e)
        } finally {
            loading = false
        }
    }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Link Refund") },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(10.dp)) {
                Text(
                    "${refund.merchant} · ${reviewMoney(refund.amountCents)} · ${refund.date}",
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                when {
                    loading -> CircularProgressIndicator(color = StageBrandBlue)
                    error != null -> Text(
                        error!!,
                        color = MaterialTheme.colorScheme.error,
                    )
                    candidates.isEmpty() -> Text(
                        "No matching purchase found. You can send this refund " +
                            "to Spending, Tzedaka, Extra Spending or Debt instead.",
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    else -> candidates.take(10).forEach { purchase ->
                        ReviewSecondaryButton(
                            "${purchase.merchant} · ${reviewMoney(purchase.amountCents)}" +
                                " · ${purchase.date}",
                            modifier = Modifier.fillMaxWidth(),
                        ) { onLink(purchase) }
                    }
                }
            }
        },
        confirmButton = {},
        dismissButton = {
            TextButton(onClick = onDismiss) { Text("Cancel") }
        },
    )
}
