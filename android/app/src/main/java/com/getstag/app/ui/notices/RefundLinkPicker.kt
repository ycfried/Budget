package com.getstag.app.ui.notices

import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.getstag.app.data.SupabaseClient
import com.getstag.app.data.Transaction
import com.getstag.app.ui.stageErrorMessage
import com.getstag.app.ui.stageMoney
import com.getstag.app.ui.theme.StageBrandBlue
import kotlin.math.abs
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

/**
 * The refund link picker, shared by Review and the Home refund
 * popup: search the whole eligible history (merchant, amount, or
 * date) on the server, one page at a time with Load More.
 *
 * Opening fetches only the first suggested page (exact amount,
 * same merchant, then that merchant) — never the full history.
 * Typing is debounced; a stale response can never overwrite a
 * newer search (generation guard). Tapping a row calls [onPick];
 * any confirm step is the caller's.
 */
@Composable
fun RefundLinkPicker(
    client: SupabaseClient,
    householdId: String,
    refund: Transaction,
    busy: Boolean,
    onPick: (Transaction) -> Unit,
) {
    val scope = rememberCoroutineScope()
    var searchText by remember(refund.id) { mutableStateOf("") }
    var appliedSearch by remember(refund.id) { mutableStateOf("") }
    var browseAll by remember(refund.id) { mutableStateOf(false) }
    var candidates by remember(refund.id) {
        mutableStateOf<List<Transaction>>(emptyList())
    }
    var paging by remember(refund.id) {
        mutableStateOf(RefundLinkPagingState())
    }
    var hasMore by remember(refund.id) { mutableStateOf(false) }
    var loading by remember(refund.id) { mutableStateOf(true) }
    var loadingMore by remember(refund.id) { mutableStateOf(false) }
    var error by remember(refund.id) { mutableStateOf<String?>(null) }
    var generation by remember(refund.id) { mutableIntStateOf(0) }

    val searching = browseAll || appliedSearch.isNotEmpty()
    val stem = remember(refund.id, refund.merchant) {
        RefundLinkPickerLogic.merchantStem(refund.merchant)
    }

    suspend fun fetchPage(step: RefundLinkFetch): List<Transaction> =
        when (step.kind) {
            RefundLinkFetchKind.EXACT -> client.postgrest.refundLinkCandidates(
                householdId = householdId,
                refundDate = refund.date,
                merchantStem = stem,
                amountCents = abs(refund.amountCents),
                limit = step.limit,
                offset = step.offset,
            )
            RefundLinkFetchKind.GENERAL -> client.postgrest.refundLinkCandidates(
                householdId = householdId,
                refundDate = refund.date,
                merchantStem = stem,
                limit = step.limit,
                offset = step.offset,
            )
            RefundLinkFetchKind.SEARCH -> if (browseAll) {
                client.postgrest.refundLinkCandidates(
                    householdId = householdId,
                    refundDate = refund.date,
                    merchantStem = null,
                    limit = step.limit,
                    offset = step.offset,
                )
            } else {
                client.postgrest.refundLinkCandidates(
                    householdId = householdId,
                    refundDate = refund.date,
                    merchantStem = null,
                    limit = step.limit,
                    offset = step.offset,
                    searchText = appliedSearch,
                    searchAmountCents =
                        RefundLinkPickerLogic.searchAmountCents(appliedSearch),
                    searchDate = RefundLinkPickerLogic.searchDate(appliedSearch),
                )
            }
        }

    fun loadFirstPage() {
        val gen = ++generation
        loading = true
        loadingMore = false
        error = null
        scope.launch {
            try {
                val page = loadRefundLinkPage(
                    state = RefundLinkPagingState(),
                    searching = searching,
                ) { step -> fetchPage(step) }
                if (gen != generation) return@launch
                candidates = page.rows
                paging = page.state
                hasMore = page.hasMore
            } catch (e: Exception) {
                if (gen != generation) return@launch
                candidates = emptyList()
                hasMore = false
                error = stageErrorMessage(e)
            } finally {
                if (gen == generation) loading = false
            }
        }
    }

    fun loadMore() {
        if (loading || loadingMore || !hasMore) return
        val gen = generation
        loadingMore = true
        error = null
        scope.launch {
            try {
                val page = loadRefundLinkPage(
                    state = paging,
                    searching = searching,
                ) { step -> fetchPage(step) }
                if (gen != generation) return@launch
                candidates = candidates + page.rows
                paging = page.state
                hasMore = page.hasMore
            } catch (e: Exception) {
                if (gen != generation) return@launch
                error = stageErrorMessage(e)
            } finally {
                if (gen == generation) loadingMore = false
            }
        }
    }

    // Debounce typing into one server search; clearing the field
    // returns to the suggested page. The first (blank) load runs
    // immediately — opening the picker never waits on the debounce.
    LaunchedEffect(refund.id, searchText) {
        val sanitized = RefundLinkPickerLogic.sanitizeSearch(searchText)
        if (sanitized != appliedSearch) {
            delay(RefundLinkPickerLogic.DEBOUNCE_MS)
            browseAll = false
            appliedSearch = sanitized
        }
    }
    LaunchedEffect(refund.id, appliedSearch, browseAll) { loadFirstPage() }

    Column(modifier = Modifier.fillMaxWidth()) {
        OutlinedTextField(
            value = searchText,
            onValueChange = { searchText = it },
            label = { Text("Search purchases") },
            placeholder = { Text("Merchant, amount, or date") },
            singleLine = true,
            shape = RoundedCornerShape(12.dp),
            modifier = Modifier.fillMaxWidth(),
        )
        Spacer(Modifier.height(6.dp))
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                text = when {
                    browseAll -> "All purchases, newest first"
                    appliedSearch.isNotEmpty() ->
                        "Searching your whole history"
                    else -> "Suggested — exact amount first"
                },
                fontSize = 13.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.weight(1f),
            )
            if (!searching) {
                TextButton(
                    onClick = { browseAll = true },
                    enabled = !busy,
                ) {
                    Text(
                        text = "Show all purchases",
                        fontWeight = FontWeight.SemiBold,
                        color = MaterialTheme.colorScheme.primary,
                    )
                }
            }
        }
        Spacer(Modifier.height(6.dp))
        when {
            loading -> Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(vertical = 16.dp),
                contentAlignment = Alignment.Center,
            ) {
                CircularProgressIndicator(color = StageBrandBlue)
            }
            error != null && candidates.isEmpty() -> Column {
                Text(
                    text = error!!,
                    fontSize = 15.sp,
                    color = MaterialTheme.colorScheme.error,
                )
                Spacer(Modifier.height(8.dp))
                OutlinedButton(
                    onClick = { loadFirstPage() },
                    shape = RoundedCornerShape(12.dp),
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(52.dp),
                ) {
                    Text("Try Again", fontWeight = FontWeight.SemiBold)
                }
            }
            candidates.isEmpty() -> Text(
                text = if (searching) {
                    "No purchases match. Try another search."
                } else {
                    "No matching purchase found. Search your whole " +
                        "history above, or show all purchases."
                },
                fontSize = 15.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            else -> LazyColumn(
                verticalArrangement = Arrangement.spacedBy(10.dp),
                modifier = Modifier
                    .fillMaxWidth()
                    .heightIn(max = 420.dp),
            ) {
                items(candidates, key = { it.id }) { purchase ->
                    RefundLinkCandidateRow(
                        refund = refund,
                        purchase = purchase,
                        enabled = !busy,
                    ) { onPick(purchase) }
                }
            }
        }
        if (error != null && candidates.isNotEmpty()) {
            Spacer(Modifier.height(8.dp))
            Text(
                text = error!!,
                fontSize = 14.sp,
                color = MaterialTheme.colorScheme.error,
            )
        }
        if (!loading && candidates.isNotEmpty()) {
            Spacer(Modifier.height(10.dp))
            Text(
                text = "Showing ${candidates.size}" +
                    if (hasMore) " — more in your history" else "",
                fontSize = 13.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            if (hasMore) {
                Spacer(Modifier.height(8.dp))
                OutlinedButton(
                    onClick = { loadMore() },
                    enabled = !busy && !loadingMore,
                    shape = RoundedCornerShape(12.dp),
                    modifier = Modifier
                        .fillMaxWidth()
                        .height(52.dp),
                ) {
                    if (loadingMore) {
                        CircularProgressIndicator(
                            strokeWidth = 2.dp,
                            modifier = Modifier.size(18.dp),
                        )
                        Spacer(Modifier.size(8.dp))
                    }
                    Text(
                        text = if (loadingMore) "Loading…" else "Load More",
                        fontWeight = FontWeight.SemiBold,
                    )
                }
            }
        }
    }
}

@Composable
private fun RefundLinkCandidateRow(
    refund: Transaction,
    purchase: Transaction,
    enabled: Boolean,
    onClick: () -> Unit,
) {
    val note = buildList {
        if (RefundLinkPickerLogic.isExactAmount(refund, purchase)) {
            add("Exact amount")
        }
        add(stageMoney(purchase.amountCents))
        add(formatNoticeDay(purchase.date))
        if (purchase.cardSuffix.isNotEmpty() &&
            purchase.cardSuffix != "0000"
        ) {
            add("••${purchase.cardSuffix}")
        }
    }.joinToString(" · ")
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(12.dp))
            .border(
                1.dp,
                MaterialTheme.colorScheme.outline,
                RoundedCornerShape(12.dp),
            )
            .clickable(enabled = enabled) { onClick() }
            .padding(horizontal = 16.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = purchase.merchant.ifBlank { "Purchase" },
                fontSize = 16.sp,
                fontWeight = FontWeight.SemiBold,
                color = MaterialTheme.colorScheme.onSurface,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            Text(
                text = note,
                fontSize = 13.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        Spacer(Modifier.size(8.dp))
        Text(
            text = "Link",
            fontSize = 14.sp,
            fontWeight = FontWeight.SemiBold,
            color = MaterialTheme.colorScheme.primary,
        )
    }
}
