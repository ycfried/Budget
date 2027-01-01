package com.getstag.app.ui

import androidx.compose.foundation.background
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
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Sync
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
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
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.getstag.app.data.PlaidSyncOutcome
import com.getstag.app.data.PostgrestFilter
import com.getstag.app.data.PostgrestQuery
import com.getstag.app.data.SplitDestinations
import com.getstag.app.data.SupabaseClient
import com.getstag.app.data.Transaction
import com.getstag.app.data.TransactionKinds
import com.getstag.app.data.TransactionStates
import com.getstag.app.data.WeekResult
import com.getstag.app.ui.notices.HomeNoticesSection
import com.getstag.app.ui.notices.NoticeDeepLink
import com.getstag.app.ui.theme.StageBrandBlue
import com.getstag.app.widget.StageWidgetProvider
import java.time.LocalDate
import java.time.format.DateTimeFormatter
import java.util.Locale
import kotlin.math.abs
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch

private data class CharityFigures(
    val availableCents: Int,
    val givenCents: Int,
    val pendingCents: Int,
)

/** Last good Home load per household: tab returns render instantly
 * from cache while a fresh load runs behind it (skeleton only on a
 * cold first load, never a freeze or a blank flash). */
private object HomeCache {
    @Volatile var householdId: String? = null
    @Volatile var data: HomeData? = null
}

private data class HomeData(
    val week: WeekResult?,
    val weekError: String?,
    val charity: CharityFigures?,
    val charityError: String?,
    val extraAvailableCents: Int?,
    val extraShortfallCents: Int,
    val extraError: String?,
    val recent: List<Transaction>?,
    val recentError: String?,
)

/**
 * Home: weekly spending is the star, Tzedaka second, Extra Spending
 * quiet. Week figures come from the server (`compute-week`) and are
 * displayed, never recomputed on device. A failed read is an error
 * card with Try Again — never a silent $0.
 */
@Composable
fun HomeScreen(
    client: SupabaseClient,
    householdId: String,
    onOpenTransactions: () -> Unit = {},
    onOpenFunds: () -> Unit = {},
    onOpenReview: () -> Unit = {},
    onDeepLink: (NoticeDeepLink) -> Unit = {},
) {
    var data by remember(householdId) {
        mutableStateOf(
            if (HomeCache.householdId == householdId) HomeCache.data else null,
        )
    }
    var reloadTick by remember(householdId) { mutableIntStateOf(0) }
    var syncing by remember { mutableStateOf(false) }
    var syncMessage by remember { mutableStateOf<String?>(null) }
    var syncIsError by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val context = androidx.compose.ui.platform.LocalContext.current

    LaunchedEffect(householdId, reloadTick) {
        val fresh = loadHome(client, householdId)
        // Only replace what is on screen with a load that actually
        // got its core figures; a failed refresh keeps the cached
        // numbers instead of blanking Home to error cards.
        if (fresh.week != null || data == null) {
            data = fresh
            HomeCache.householdId = householdId
            HomeCache.data = fresh
        }
        val loaded = data
        if (loaded?.week != null && loaded.charity != null) {
            StageWidgetProvider.writeCache(
                context,
                loaded.week.availableCents,
                loaded.charity.availableCents,
            )
        }
    }

    fun sync() {
        if (syncing) return
        syncing = true
        syncMessage = null
        scope.launch {
            try {
                // Manual Sync forces Plaid to pull fresh bank data.
                when (val outcome = client.functions.plaidSyncAllowingPartialFailure(
                    householdId,
                    forceRefresh = true,
                )) {
                    is PlaidSyncOutcome.Success -> {
                        val result = outcome.result
                        syncIsError = false
                        syncMessage = when {
                            result.noBankConnected == true ->
                                "No bank is connected yet. Connect one in Settings."
                            result.added > 0 ->
                                "Synced — ${result.added} new " +
                                    if (result.added == 1) "transaction." else "transactions."
                            else -> "Synced — nothing new."
                        }
                    }
                    is PlaidSyncOutcome.Partial -> {
                        val banks = outcome.failure.failedInstitutions
                            .filter { it.isNotBlank() }
                        syncIsError = true
                        syncMessage = if (banks.isEmpty()) {
                            "Sync partly failed. Some bank data may be missing — try again."
                        } else {
                            "Sync partly failed for ${banks.joinToString(", ")}. " +
                                "Some bank data may be missing — try again."
                        }
                    }
                }
                reloadTick++
                // Plaid rows can land a little after the sync reply;
                // recheck twice so Home catches up on its own.
                launch {
                    delay(12_000)
                    reloadTick++
                    delay(18_000)
                    reloadTick++
                }
            } catch (e: Exception) {
                syncIsError = true
                syncMessage = stageErrorMessage(e)
            } finally {
                syncing = false
            }
        }
    }

    Column(
        modifier = Modifier
            .fillMaxSize()
            .verticalScroll(rememberScrollState())
            .padding(horizontal = 20.dp, vertical = 12.dp),
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .widthIn(max = 640.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    text = "This Week",
                    fontSize = 22.sp,
                    fontWeight = FontWeight.Bold,
                    color = MaterialTheme.colorScheme.onBackground,
                    modifier = Modifier.weight(1f),
                )
                OutlinedButton(
                    onClick = { sync() },
                    enabled = !syncing,
                    shape = StageCornerShape,
                    modifier = Modifier.height(44.dp),
                ) {
                    if (syncing) {
                        CircularProgressIndicator(
                            strokeWidth = 2.dp,
                            modifier = Modifier.size(16.dp),
                        )
                    } else {
                        Icon(
                            imageVector = Icons.Filled.Sync,
                            contentDescription = null,
                            modifier = Modifier.size(18.dp),
                        )
                    }
                    Spacer(Modifier.size(8.dp))
                    Text(
                        text = if (syncing) "Syncing…" else "Sync",
                        fontWeight = FontWeight.SemiBold,
                    )
                }
            }
            syncMessage?.let { text ->
                Spacer(Modifier.height(12.dp))
                if (syncIsError) {
                    StageErrorBox(text) { syncMessage = null }
                } else {
                    StageInfoBox(text) { syncMessage = null }
                }
            }
            Spacer(Modifier.height(16.dp))

            // Notice banner (owner, Dec 15, 2026 — no silent money
            // moves): an unlinked refund first, else the week's
            // grouped automatic moves, above the cards. Best-effort
            // and independent of the card load below — a failed
            // notice read never blanks Home, and the Review card
            // stays whatever Later/dismiss does here.
            HomeNoticesSection(
                client = client,
                householdId = householdId,
                reloadTick = reloadTick,
                hasDebt = (data?.week?.carriedDebtCents ?: 0) > 0,
                onDeepLink = onDeepLink,
                onChanged = { reloadTick++ },
            )

            val current = data
            if (current == null) {
                HomeSkeleton()
            } else {
                // 1. Weekly spending — the star.
                when {
                    current.week != null -> WeekCard(current.week)
                    else -> SectionError(
                        title = "Weekly Spending",
                        message = current.weekError ?: "Could not load this week.",
                        onRetry = { reloadTick++ },
                    )
                }
                Spacer(Modifier.height(16.dp))

                // 2. Tzedaka — second, always visible.
                when {
                    current.charity != null -> TzedakaCard(
                        figures = current.charity,
                        onClick = onOpenFunds,
                    )
                    else -> SectionError(
                        title = "Tzedaka",
                        message = current.charityError ?: "Could not load Tzedaka.",
                        onRetry = { reloadTick++ },
                    )
                }
                Spacer(Modifier.height(12.dp))

                // 3. Extra Spending — quiet, one line.
                when {
                    current.extraAvailableCents != null -> ExtraSpendingRow(
                        availableCents = current.extraAvailableCents,
                        shortfallCents = current.extraShortfallCents,
                        onClick = onOpenFunds,
                    )
                    else -> SectionError(
                        title = "Extra Spending",
                        message = current.extraError
                            ?: "Could not load Extra Spending.",
                        onRetry = { reloadTick++ },
                    )
                }
                Spacer(Modifier.height(24.dp))

                // Recent transactions.
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        text = "Recent",
                        fontSize = 18.sp,
                        fontWeight = FontWeight.Bold,
                        color = MaterialTheme.colorScheme.onBackground,
                        modifier = Modifier.weight(1f),
                    )
                    TextButton(onClick = onOpenTransactions) {
                        Text(
                            text = "See All",
                            fontWeight = FontWeight.SemiBold,
                            color = MaterialTheme.colorScheme.primary,
                        )
                    }
                }
                Spacer(Modifier.height(8.dp))
                when {
                    current.recent != null -> RecentList(current.recent)
                    else -> SectionError(
                        title = "Recent",
                        message = current.recentError
                            ?: "Could not load recent transactions.",
                        onRetry = { reloadTick++ },
                    )
                }
                Spacer(Modifier.height(16.dp))
                TextButton(
                    onClick = onOpenReview,
                    modifier = Modifier.align(Alignment.CenterHorizontally),
                ) {
                    Text(
                        text = "Review",
                        fontWeight = FontWeight.SemiBold,
                        color = MaterialTheme.colorScheme.primary,
                    )
                }
                Spacer(Modifier.height(24.dp))
            }
        }
    }
}

// ---------------------------------------------------------------------------
// Cards
// ---------------------------------------------------------------------------

@Composable
private fun WeekCard(week: WeekResult) {
    val available = week.availableCents
    val spent = week.chargesCents
    val capacity = spent + available
    val fraction = if (capacity > 0) {
        (spent.toFloat() / capacity.toFloat()).coerceIn(0f, 1f)
    } else {
        0f
    }
    Box(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(16.dp))
            .background(StageBrandBlue)
            .padding(20.dp),
    ) {
        Column {
            Text(
                text = "Left to spend this week",
                fontSize = 15.sp,
                color = Color.White.copy(alpha = 0.85f),
            )
            Spacer(Modifier.height(4.dp))
            Text(
                text = stageMoney(available),
                fontSize = 44.sp,
                fontWeight = FontWeight.Bold,
                color = if (available < 0) Color(0xFFFECACA) else Color.White,
            )
            Spacer(Modifier.height(14.dp))
            LinearProgressIndicator(
                progress = { fraction },
                color = Color.White,
                trackColor = Color.White.copy(alpha = 0.3f),
                modifier = Modifier
                    .fillMaxWidth()
                    .height(8.dp)
                    .clip(RoundedCornerShape(4.dp)),
            )
            Spacer(Modifier.height(14.dp))
            Row(modifier = Modifier.fillMaxWidth()) {
                WeekFigure(
                    label = "Spent",
                    value = stageMoney(spent),
                    modifier = Modifier.weight(1f),
                )
                WeekFigure(
                    label = "Allowance",
                    value = stageMoney(week.baseAvailableCents),
                    modifier = Modifier.weight(1f),
                )
                if ((week.debtPaymentCents ?: 0) > 0) {
                    WeekFigure(
                        label = "Debt payment",
                        value = stageMoney(week.debtPaymentCents ?: 0),
                        modifier = Modifier.weight(1f),
                    )
                }
            }
            val gross = week.grossChargesCents
            val refund = week.refundAppliedCents
            if (gross != null && refund != null && refund > 0) {
                Spacer(Modifier.height(10.dp))
                Text(
                    text = "Spent ${stageMoney(gross)} · Refunds −${stageMoney(refund)}" +
                        " · Net ${stageMoney(spent)}",
                    fontSize = 13.sp,
                    color = Color.White.copy(alpha = 0.85f),
                )
            }
            if (week.weeklySetAsideCents > 0) {
                Spacer(Modifier.height(6.dp))
                Text(
                    text = "Includes ${stageMoney(week.weeklySetAsideCents)} " +
                        "set aside for Extra Spending.",
                    fontSize = 13.sp,
                    color = Color.White.copy(alpha = 0.85f),
                )
            }
            Spacer(Modifier.height(6.dp))
            Text(
                text = "Week of ${formatDay(week.weekStart)}",
                fontSize = 13.sp,
                color = Color.White.copy(alpha = 0.7f),
            )
        }
    }
}

@Composable
private fun WeekFigure(label: String, value: String, modifier: Modifier = Modifier) {
    Column(modifier = modifier) {
        Text(
            text = label,
            fontSize = 13.sp,
            color = Color.White.copy(alpha = 0.85f),
        )
        Text(
            text = value,
            fontSize = 17.sp,
            fontWeight = FontWeight.SemiBold,
            color = Color.White,
        )
    }
}

@Composable
private fun TzedakaCard(figures: CharityFigures, onClick: () -> Unit) {
    // Percent given = given ÷ (given + available), uncapped; a
    // negative available (given ahead) shows red, past 100%.
    val denominator = figures.givenCents + figures.availableCents
    val percent = when {
        denominator > 0 -> figures.givenCents * 100.0 / denominator
        figures.givenCents > 0 -> 100.0
        else -> 0.0
    }
    val fraction = when {
        denominator > 0 ->
            (figures.givenCents.toFloat() / denominator.toFloat()).coerceIn(0f, 1f)
        figures.givenCents > 0 -> 1f
        else -> 0f
    }
    StageCard(modifier = Modifier.clickable { onClick() }) {
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                text = "Tzedaka",
                fontSize = 18.sp,
                fontWeight = FontWeight.Bold,
                color = MaterialTheme.colorScheme.onSurface,
                modifier = Modifier.weight(1f),
            )
            Text(
                text = "${formatPercent(percent)} given",
                fontSize = 14.sp,
                fontWeight = FontWeight.SemiBold,
                color = if (figures.availableCents < 0) {
                    MaterialTheme.colorScheme.error
                } else {
                    MaterialTheme.colorScheme.primary
                },
            )
        }
        Spacer(Modifier.height(6.dp))
        Text(
            text = stageMoney(figures.availableCents),
            fontSize = 32.sp,
            fontWeight = FontWeight.Bold,
            color = if (figures.availableCents < 0) {
                MaterialTheme.colorScheme.error
            } else {
                MaterialTheme.colorScheme.onSurface
            },
        )
        Text(
            text = "available to give",
            fontSize = 14.sp,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Spacer(Modifier.height(12.dp))
        LinearProgressIndicator(
            progress = { fraction },
            color = StageBrandBlue,
            trackColor = MaterialTheme.colorScheme.surfaceVariant,
            modifier = Modifier
                .fillMaxWidth()
                .height(8.dp)
                .clip(RoundedCornerShape(4.dp)),
        )
        Spacer(Modifier.height(12.dp))
        Row(modifier = Modifier.fillMaxWidth()) {
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = "Given",
                    fontSize = 13.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Text(
                    text = stageMoney(figures.givenCents),
                    fontSize = 16.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.onSurface,
                )
            }
            if (figures.pendingCents != 0) {
                Column(modifier = Modifier.weight(1f)) {
                    Text(
                        text = "Pending",
                        fontSize = 13.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    Text(
                        text = stageMoney(figures.pendingCents),
                        fontSize = 16.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = MaterialTheme.colorScheme.onSurface,
                    )
                }
            }
        }
    }
}

@Composable
private fun ExtraSpendingRow(
    availableCents: Int,
    shortfallCents: Int,
    onClick: () -> Unit,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(16.dp))
            .background(MaterialTheme.colorScheme.surface)
            .clickable { onClick() }
            .padding(horizontal = 20.dp, vertical = 14.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = "Extra Spending",
                fontSize = 15.sp,
                fontWeight = FontWeight.SemiBold,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            if (shortfallCents > 0) {
                Text(
                    text = "${stageMoney(shortfallCents)} shortfall to cover first",
                    fontSize = 13.sp,
                    color = MaterialTheme.colorScheme.error,
                )
            }
        }
        Text(
            text = stageMoney(availableCents),
            fontSize = 17.sp,
            fontWeight = FontWeight.SemiBold,
            color = MaterialTheme.colorScheme.onSurface,
        )
    }
}

@Composable
private fun RecentList(rows: List<Transaction>) {
    if (rows.isEmpty()) {
        StageCard {
            Text(
                text = "No transactions yet.",
                fontSize = 15.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        return
    }
    StageCard {
        rows.forEachIndexed { index, txn ->
            if (index > 0) {
                HorizontalDivider(
                    color = MaterialTheme.colorScheme.outlineVariant,
                    modifier = Modifier.padding(vertical = 10.dp),
                )
            }
            RecentRow(txn)
        }
    }
}

@Composable
private fun RecentRow(txn: Transaction) {
    val moneyIn = txn.isInflow
    val amountText = when {
        moneyIn -> "+${stageMoney(abs(txn.amountCents))}"
        txn.amountCents < 0 -> "+${stageMoney(abs(txn.amountCents))}"
        else -> stageMoney(txn.amountCents)
    }
    Row(
        modifier = Modifier.fillMaxWidth(),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = txn.merchant.ifBlank { "Transaction" },
                fontSize = 15.sp,
                fontWeight = FontWeight.SemiBold,
                color = MaterialTheme.colorScheme.onSurface,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            val detail = buildList {
                add(formatDay(txn.date))
                if (txn.state == TransactionStates.PROVISIONAL) add("Pending")
                if (txn.isInTrash) add("Excluded")
                if (txn.kind == TransactionKinds.CHARITY) add("Tzedaka")
            }.joinToString(" · ")
            Text(
                text = detail,
                fontSize = 13.sp,
                color = if (txn.isInTrash) {
                    MaterialTheme.colorScheme.error
                } else {
                    MaterialTheme.colorScheme.onSurfaceVariant
                },
            )
        }
        Text(
            text = amountText,
            fontSize = 15.sp,
            fontWeight = FontWeight.SemiBold,
            color = when {
                txn.isInTrash -> MaterialTheme.colorScheme.onSurfaceVariant
                moneyIn || txn.amountCents < 0 -> Color(0xFF16A34A)
                else -> MaterialTheme.colorScheme.onSurface
            },
        )
    }
}

@Composable
private fun SectionError(title: String, message: String, onRetry: () -> Unit) {
    StageCard {
        Text(
            text = title,
            fontSize = 18.sp,
            fontWeight = FontWeight.Bold,
            color = MaterialTheme.colorScheme.onSurface,
        )
        Spacer(Modifier.height(10.dp))
        StageErrorBox(message) { }
        Spacer(Modifier.height(12.dp))
        StageOutlineButton(text = "Try Again", onClick = onRetry)
    }
}

@Composable
private fun HomeSkeleton() {
    Column(verticalArrangement = Arrangement.spacedBy(16.dp)) {
        repeat(3) { index ->
            Box(
                modifier = Modifier
                    .fillMaxWidth()
                    .height(if (index == 0) 190.dp else 130.dp)
                    .clip(RoundedCornerShape(16.dp))
                    .background(MaterialTheme.colorScheme.surfaceVariant),
            )
        }
    }
}

// ---------------------------------------------------------------------------
// Loading. Each section fails on its own — one broken read never
// blanks the rest of Home, and never reads as $0.
// ---------------------------------------------------------------------------

private suspend fun loadHome(client: SupabaseClient, householdId: String): HomeData =
    coroutineScope {
        val week = async {
            runCatching { client.functions.computeWeek(householdId) }
        }
        val charity = async {
            runCatching { loadCharity(client, householdId) }
        }
        val extra = async {
            runCatching {
                val ledger = client.postgrest.fundLedger(householdId)
                val shortfall = client.postgrest.fundShortfallCents(householdId)
                // Fund available is the ledger sum (iOS FundSummary).
                ledger.sumOf { it.amountCents } to shortfall
            }
        }
        val recent = async {
            runCatching {
                client.postgrest.transactionsPage(householdId, pageSize = 25)
                    .rows
                    // Excluded rows show, marked Excluded; only
                    // auto-merged email shells stay hidden.
                    .filter { !it.isAutoMergedShell }
                    .take(6)
            }
        }

        val weekResult = week.await()
        val charityResult = charity.await()
        val extraResult = extra.await()
        val recentResult = recent.await()
        HomeData(
            week = weekResult.getOrNull(),
            weekError = weekResult.exceptionOrNull()?.let { stageErrorMessage(it) },
            charity = charityResult.getOrNull(),
            charityError = charityResult.exceptionOrNull()?.let { stageErrorMessage(it) },
            extraAvailableCents = extraResult.getOrNull()?.first,
            extraShortfallCents = extraResult.getOrNull()?.second ?: 0,
            extraError = extraResult.exceptionOrNull()?.let { stageErrorMessage(it) },
            recent = recentResult.getOrNull(),
            recentError = recentResult.exceptionOrNull()?.let { stageErrorMessage(it) },
        )
    }

/**
 * Tzedaka figures, same derivation as iOS Home/Funds so Home, Funds,
 * and the widget agree: committed = active income at each row's own
 * rate; given = verified gifts + cash gifts + split Tzedaka parts,
 * less linked charity refunds; pending likewise for provisional.
 * Available = committed − given − pending + refund/surplus credits
 * decided back to Tzedaka. The split/credit parts are best-effort
 * (a failed read adds $0, as on iOS); the core reads fail the card.
 */
private suspend fun loadCharity(
    client: SupabaseClient,
    householdId: String,
): CharityFigures = coroutineScope {
    val income = async { client.postgrest.activeCharityIncome(householdId) }
    val givenAmounts = async { client.postgrest.verifiedCharityGiftAmounts(householdId) }
    val pendingAmounts = async {
        client.postgrest.provisionalCharityGiftAmounts(householdId)
    }
    val cashGifts = async {
        runCatching { client.postgrest.charityCashGifts(householdId) }
            .getOrDefault(emptyList())
    }
    val extras = async { loadCharityExtras(client, householdId) }
    val charityRefunds = async { loadCharityRefundReductions(client, householdId) }

    val committed = income.await()
        .filter { it.status == "active" }
        .sumOf { ((it.amountCents.toLong() * it.rateBp) + 5_000) / 10_000 }
        .toInt()
    val cash = cashGifts.await().sumOf { it.amountCents }
    val (splitGiven, splitPending, refundCredit, surplusCredit) = extras.await()
    val (refundGiven, refundPending) = charityRefunds.await()
    val given = givenAmounts.await().sum() + cash + splitGiven - refundGiven
    val pending = pendingAmounts.await().sum() + splitPending - refundPending
    CharityFigures(
        availableCents = committed - given - pending + refundCredit + surplusCredit,
        givenCents = given,
        pendingCents = pending,
    )
}

private data class CharityExtras(
    val splitGiven: Int,
    val splitPending: Int,
    val refundCredit: Int,
    val surplusCredit: Int,
)

/** Split Tzedaka parts + credits decided back to Tzedaka. Best effort. */
private suspend fun loadCharityExtras(
    client: SupabaseClient,
    householdId: String,
): CharityExtras {
    var refundCredit = 0
    try {
        val decisions = client.postgrest.refundDestinationDecisions(householdId)
        val ids = decisions
            .filter { it.destination == "tzedaka" }
            .map { it.refundId }
        if (ids.isNotEmpty()) {
            val rows = client.postgrest.fetch(
                PostgrestQuery(
                    table = "transactions",
                    columns = Transaction.SELECT_COLUMNS,
                    filters = listOf(PostgrestFilter.In("id", ids)),
                ),
                Transaction::fromJson,
            )
            refundCredit = rows
                .filter { !it.isInTrash && it.state != TransactionStates.REVERSED }
                .sumOf { abs(it.amountCents) }
        }
    } catch (_: Exception) {
        // Best effort: no credit.
    }

    var surplusCredit = 0
    try {
        surplusCredit = client.postgrest.surplusNotices(householdId)
            .filter { it.destination == "tzedaka" }
            .sumOf { it.amountCents }
    } catch (_: Exception) {
        // Best effort: no credit.
    }

    var splitGiven = 0
    var splitPending = 0
    try {
        val splits = client.postgrest.splitAllocations(householdId)
        if (splits.isNotEmpty()) {
            val byTransaction = splits.groupBy { it.transactionId }
            val parents = client.postgrest.fetch(
                PostgrestQuery(
                    table = "transactions",
                    columns = Transaction.SELECT_COLUMNS,
                    filters = listOf(
                        PostgrestFilter.In("id", byTransaction.keys.toList()),
                    ),
                ),
                Transaction::fromJson,
            )
            for (parent in parents) {
                if (parent.isInTrash ||
                    parent.state == TransactionStates.REVERSED ||
                    parent.date < "2026-11-01"
                ) {
                    continue
                }
                val cents = byTransaction[parent.id].orEmpty()
                    .filter { it.destination == SplitDestinations.TZEDAKA }
                    .sumOf { it.amountCents }
                if (cents <= 0) continue
                when (parent.state) {
                    TransactionStates.VERIFIED -> splitGiven += cents
                    TransactionStates.PROVISIONAL -> splitPending += cents
                }
            }
            // A split refund decided back to Tzedaka reduces the
            // split gift it came from, capped at the Tzedaka part.
            try {
                val decided = client.postgrest.decidedSplitRefundReviewItems(householdId)
                val parentById = parents.associateBy { it.id }
                for (item in decided) {
                    if (item.decidedDestination != "tzedaka") continue
                    val purchase = parentById[item.splitTransactionId] ?: continue
                    if (purchase.isInTrash ||
                        purchase.state == TransactionStates.REVERSED ||
                        purchase.date < "2026-11-01"
                    ) {
                        continue
                    }
                    val tzedakaPart = byTransaction[item.splitTransactionId].orEmpty()
                        .filter { it.destination == SplitDestinations.TZEDAKA }
                        .sumOf { it.amountCents }
                    val reduction = minOf(item.amountCents, tzedakaPart)
                    when (purchase.state) {
                        TransactionStates.VERIFIED -> splitGiven -= reduction
                        TransactionStates.PROVISIONAL -> splitPending -= reduction
                    }
                }
            } catch (_: Exception) {
                // Best effort.
            }
        }
    } catch (_: Exception) {
        // Best effort: split parts read as $0 rather than failing
        // the whole Tzedaka card (the iOS pattern).
    }
    return CharityExtras(splitGiven, splitPending, refundCredit, surplusCredit)
}

/** Linked refunds against charity gifts reduce Given/Pending. Best effort.
 * Narrow columns, both reads in parallel: this runs on every Home
 * open and must never pull full rows for the whole history. */
private suspend fun loadCharityRefundReductions(
    client: SupabaseClient,
    householdId: String,
): Pair<Int, Int> = try {
    coroutineScope {
        val giftsDeferred = async {
            client.postgrest.fetchAllPages(
                PostgrestQuery(
                    table = "transactions",
                    columns = "id,date,amount_cents,state,excluded",
                    filters = listOf(
                        PostgrestFilter.householdId(householdId),
                        PostgrestFilter.Equal("kind", TransactionKinds.CHARITY),
                        PostgrestFilter.Equal("excluded", "false"),
                        PostgrestFilter.onOrAfterNov1(),
                    ),
                ),
            ) { it }
        }
        val refundsDeferred = async {
            client.postgrest.fetchAllPages(
                PostgrestQuery(
                    table = "transactions",
                    columns = "amount_cents,state,excluded,original_purchase_id",
                    filters = listOf(
                        PostgrestFilter.householdId(householdId),
                        PostgrestFilter.Equal("kind", TransactionKinds.REFUND),
                        PostgrestFilter.Equal("excluded", "false"),
                        PostgrestFilter.IsNull("original_purchase_id", false),
                    ),
                ),
            ) { it }
        }
        val gifts = giftsDeferred.await()
        val refunds = refundsDeferred.await()
        val refundByPurchase = mutableMapOf<String, Int>()
        for (row in refunds) {
            if (row.optBoolean("excluded") ||
                row.optString("state") == TransactionStates.REVERSED
            ) {
                continue
            }
            val purchaseId = row.optString("original_purchase_id")
                .takeIf { it.isNotEmpty() && it != "null" } ?: continue
            refundByPurchase[purchaseId] =
                (refundByPurchase[purchaseId] ?: 0) +
                abs(row.optInt("amount_cents"))
        }
        var given = 0
        var pending = 0
        for (gift in gifts) {
            if (gift.optBoolean("excluded") ||
                gift.optString("date") < "2026-11-01"
            ) {
                continue
            }
            val back = minOf(
                refundByPurchase[gift.optString("id")] ?: 0,
                gift.optInt("amount_cents"),
            )
            when (gift.optString("state")) {
                TransactionStates.VERIFIED -> given += back
                TransactionStates.PROVISIONAL -> pending += back
            }
        }
        given to pending
    }
} catch (_: Exception) {
    0 to 0
}

private fun formatDay(yyyyMmDd: String): String = try {
    LocalDate.parse(yyyyMmDd)
        .format(DateTimeFormatter.ofPattern("MMM d, yyyy", Locale.US))
} catch (_: Exception) {
    yyyyMmDd
}

private fun formatPercent(percent: Double): String =
    if (percent == percent.toLong().toDouble()) {
        "${percent.toLong()}%"
    } else {
        String.format(Locale.US, "%.1f%%", percent)
    }
