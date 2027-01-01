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
import androidx.compose.foundation.lazy.rememberLazyListState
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
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.getstag.app.data.DebtPayment
import com.getstag.app.data.DebtRule
import com.getstag.app.data.EventFund
import com.getstag.app.data.FundLedgerEntry
import com.getstag.app.data.FundKeys
import com.getstag.app.data.FundRequest
import com.getstag.app.data.HouseholdDisplayNames
import com.getstag.app.data.HouseholdDisplayNamesCache
import com.getstag.app.data.StageException
import com.getstag.app.data.SupabaseClient
import com.getstag.app.ui.notices.focusedFundCardIndex
import com.getstag.app.ui.theme.StageBrandBlue
import kotlinx.coroutines.launch
import java.math.BigDecimal
import java.math.RoundingMode
import java.text.NumberFormat
import java.time.LocalDate
import java.util.Locale
import java.util.UUID
import kotlin.math.abs
import kotlin.math.roundToInt

private fun fundsMoney(cents: Int): String {
    val text = NumberFormat.getCurrencyInstance(Locale.US).format(abs(cents) / 100.0)
    return if (cents < 0) "-$text" else text
}

private fun fundsParseDollars(raw: String): Int? {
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
private fun FundsPrimaryButton(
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
private fun FundsSecondaryButton(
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
private fun FundsCard(
    title: String,
    highlighted: Boolean = false,
    content: @Composable () -> Unit,
) {
    Card(
        shape = RoundedCornerShape(16.dp),
        colors = CardDefaults.cardColors(
            containerColor = if (highlighted) {
                MaterialTheme.colorScheme.primaryContainer
            } else {
                MaterialTheme.colorScheme.surface
            },
        ),
        modifier = Modifier
            .fillMaxWidth()
            .border(
                if (highlighted) 2.dp else 1.dp,
                if (highlighted) {
                    MaterialTheme.colorScheme.primary
                } else {
                    MaterialTheme.colorScheme.outline
                },
                RoundedCornerShape(16.dp),
            ),
    ) {
        Column(
            verticalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier.padding(16.dp),
        ) {
            Text(
                title,
                fontSize = 20.sp,
                fontWeight = FontWeight.Bold,
                color = MaterialTheme.colorScheme.onSurface,
            )
            content()
        }
    }
}

@Composable
private fun FundsFigure(label: String, cents: Int, big: Boolean = false) {
    Row(verticalAlignment = Alignment.CenterVertically) {
        Text(
            label,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.weight(1f),
        )
        Text(
            fundsMoney(cents),
            fontSize = if (big) 28.sp else 16.sp,
            fontWeight = FontWeight.Bold,
            color = if (cents < 0) MaterialTheme.colorScheme.error
            else MaterialTheme.colorScheme.onSurface,
        )
    }
}

private enum class FundsDialog { NONE, INCOME, CASH_GIFT, ADD_FUND, PAY_DEBT }

/**
 * Funds: Tzedaka, Extra Spending, Debt and event funds, all from
 * server rows. Figures are display aggregations over what the
 * server recorded (charity income at its locked rate, gift rows,
 * the fund ledger, the debt-balance RPC) — nothing here recomputes
 * week math.
 *
 * A banner deep link arrives as [focusedFundKey]: that exact card
 * is scrolled into view and highlighted, then consumed once.
 */
@Composable
fun FundsScreen(
    client: SupabaseClient,
    householdId: String,
    focusedFundKey: String? = null,
    onFocusedFundConsumed: () -> Unit = {},
) {
    val scope = rememberCoroutineScope()
    var loading by remember(householdId) { mutableStateOf(true) }
    var error by remember(householdId) { mutableStateOf<String?>(null) }
    var message by remember(householdId) { mutableStateOf<String?>(null) }
    var busy by remember(householdId) { mutableStateOf(false) }
    var dialog by remember(householdId) { mutableStateOf(FundsDialog.NONE) }
    var showCalculator by remember(householdId) { mutableStateOf(false) }
    // Deep-link focus, captured once on entry (the shell clears
    // its copy as soon as this screen consumes it).
    val initialFocusKey = remember(householdId) { focusedFundKey }
    var highlightedFundKey by remember(householdId) {
        mutableStateOf(initialFocusKey)
    }
    var scrolledToFocus by remember(householdId) { mutableStateOf(false) }
    val listState = rememberLazyListState()

    // Tzedaka
    var charityRateBp by remember(householdId) { mutableStateOf(1000) }
    var committedCents by remember(householdId) { mutableStateOf(0) }
    var givenCents by remember(householdId) { mutableStateOf(0) }
    // Extra Spending
    var fundBalanceCents by remember(householdId) { mutableStateOf(0) }
    var shortfallCents by remember(householdId) { mutableStateOf(0) }
    var setAsideCents by remember(householdId) { mutableStateOf(0) }
    var setAsideMode by remember(householdId) { mutableStateOf<String?>(null) }
    var ledger by remember(householdId) { mutableStateOf<List<FundLedgerEntry>>(emptyList()) }
    var fundRequests by remember(householdId) { mutableStateOf<List<FundRequest>>(emptyList()) }
    // Debt
    var debtCents by remember(householdId) { mutableStateOf(0) }
    var debtRule by remember(householdId) { mutableStateOf<DebtRule?>(null) }
    var debtPayments by remember(householdId) { mutableStateOf<List<DebtPayment>>(emptyList()) }
    // Custom fund names (households.fund_names), cached process-wide.
    var displayNames by remember(householdId) {
        mutableStateOf(HouseholdDisplayNames.EMPTY)
    }
    val charityName = displayNames.fundName(FundKeys.CHARITY, "Tzedaka")
    val extraName = displayNames.fundName(FundKeys.FUND, "Extra Spending")
    val debtName = displayNames.fundName(FundKeys.DEBT, "Debt")
    // Event funds: fund -> spent cents
    var eventFunds by remember(householdId) {
        mutableStateOf<List<Pair<EventFund, Int>>>(emptyList())
    }

    suspend fun load(forceNamesRefresh: Boolean = false) {
        loading = true
        error = null
        // Names load alongside (cached; never blocks the figures
        // and a name failure keeps the defaults — see the cache).
        scope.launch {
            displayNames = HouseholdDisplayNamesCache.load(
                client, householdId, forceNamesRefresh,
            )
        }
        try {
            val settings = client.postgrest.charitySettings(householdId)
            charityRateBp = settings?.defaultRateBp ?: 1000
            val income = client.postgrest.activeCharityIncome(householdId)
            committedCents = income.sumOf {
                (it.amountCents.toLong() * it.rateBp / 10000L).toInt()
            }
            val verified = client.postgrest.verifiedCharityGiftAmounts(householdId)
            val provisional = client.postgrest.provisionalCharityGiftAmounts(householdId)
            val cashGifts = client.postgrest.charityCashGifts(householdId)
            givenCents = verified.sum() + provisional.sum() +
                cashGifts.sumOf { it.amountCents }

            ledger = client.postgrest.fundLedger(householdId)
            fundBalanceCents = ledger.sumOf { it.amountCents }
            shortfallCents = client.postgrest.fundShortfallCents(householdId)
            setAsideCents = client.postgrest.householdWeeklySetAsideCents(householdId)
            setAsideMode = client.postgrest.householdWeeklySetAsideMode(householdId)
            fundRequests = client.postgrest.fundRequests(householdId)
                .filter { it.status == "pending" }

            debtCents = client.rpcs.debtBalanceCents(householdId)
            debtRule = client.postgrest.debtSettings(householdId)
            debtPayments = client.postgrest.debtPayments(householdId)

            val funds = client.postgrest.eventFunds(householdId)
            eventFunds = funds.map { fund ->
                val spent = client.postgrest.eventFundTransactions(fund.id)
                    .filter { !it.isInTrash }
                    .sumOf { it.amountCents }
                fund to spent
            }
        } catch (e: Exception) {
            error = StageException.displayMessageFor(e)
        } finally {
            loading = false
        }
    }

    LaunchedEffect(householdId) {
        if (initialFocusKey != null) onFocusedFundConsumed()
        load()
    }
    // Land ON the deep-linked fund card once its data is in.
    LaunchedEffect(loading, eventFunds, fundRequests) {
        val key = highlightedFundKey ?: return@LaunchedEffect
        if (loading || scrolledToFocus || error != null) return@LaunchedEffect
        val index = focusedFundCardIndex(
            focusKey = key,
            hasFundRequests = fundRequests.isNotEmpty(),
            eventFundIds = eventFunds.map { it.first.id },
        )
        if (index == null) {
            scrolledToFocus = true
            message = "That fund is no longer here."
        } else {
            scrolledToFocus = true
            listState.animateScrollToItem(index)
        }
    }

    fun run(successMessage: String, action: suspend () -> Unit) {
        if (busy) return
        busy = true
        message = null
        scope.launch {
            try {
                action()
                dialog = FundsDialog.NONE
                message = successMessage
                load()
            } catch (e: Exception) {
                error = StageException.displayMessageFor(e)
            } finally {
                busy = false
            }
        }
    }

    // The Weekly Allowance Calculator opens over Funds, like the
    // iOS sheet; closing reloads so a set-aside changed there
    // shows here at once.
    if (showCalculator) {
        CalculatorScreen(
            client = client,
            householdId = householdId,
            charityName = charityName,
            extraName = extraName,
        ) {
            showCalculator = false
            scope.launch { load() }
        }
        return
    }

    val availableCents = committedCents - givenCents
    val percentGiven = if (committedCents > 0) {
        (givenCents.toDouble() / committedCents * 100).roundToInt()
    } else {
        0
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
                "Funds",
                fontSize = 28.sp,
                fontWeight = FontWeight.Bold,
                color = MaterialTheme.colorScheme.onBackground,
                modifier = Modifier.weight(1f),
            )
            TextButton(
                onClick = { scope.launch { load(forceNamesRefresh = true) } },
                enabled = !loading,
            ) {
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
            FundsSecondaryButton("Try Again", modifier = Modifier.fillMaxWidth()) {
                scope.launch { load() }
            }
        }
        Spacer(Modifier.height(12.dp))
        FundsPrimaryButton(
            "Weekly Allowance Calculator",
            modifier = Modifier.fillMaxWidth(),
        ) { showCalculator = true }
        Spacer(Modifier.height(12.dp))

        if (loading && committedCents == 0 && fundBalanceCents == 0 && debtCents == 0) {
            Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                CircularProgressIndicator(color = StageBrandBlue)
            }
        } else {
            LazyColumn(
                state = listState,
                verticalArrangement = Arrangement.spacedBy(12.dp),
                modifier = Modifier.fillMaxSize(),
            ) {
                item(key = "tzedaka") {
                    FundsCard(
                        charityName,
                        highlighted = highlightedFundKey == "tzedaka",
                    ) {
                        FundsFigure("Available to give", availableCents, big = true)
                        FundsFigure("Given", givenCents)
                        FundsFigure("Committed", committedCents)
                        Text(
                            "${charityRateBp / 100.0}% of income · $percentGiven% given",
                            fontSize = 13.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                            FundsPrimaryButton(
                                "Record Income",
                                enabled = !busy,
                                modifier = Modifier.weight(1f),
                            ) { dialog = FundsDialog.INCOME }
                            FundsSecondaryButton(
                                "Record Cash Gift",
                                enabled = !busy,
                                modifier = Modifier.weight(1f),
                            ) { dialog = FundsDialog.CASH_GIFT }
                        }
                    }
                }

                item(key = "extra_spending") {
                    FundsCard(
                        extraName,
                        highlighted = highlightedFundKey == "extra_spending",
                    ) {
                        FundsFigure("Available", fundBalanceCents, big = true)
                        if (setAsideCents > 0) {
                            Text(
                                "Set aside ${fundsMoney(setAsideCents)} a week" +
                                    if (setAsideMode == "off") " (paused)" else "",
                                fontSize = 13.sp,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                        if (shortfallCents > 0) {
                            Text(
                                "Shortfall: ${fundsMoney(shortfallCents)}",
                                fontWeight = FontWeight.SemiBold,
                                color = MaterialTheme.colorScheme.error,
                            )
                        }
                        FundsPrimaryButton(
                            "Add Money",
                            enabled = !busy,
                            modifier = Modifier.fillMaxWidth(),
                        ) { dialog = FundsDialog.ADD_FUND }
                        ledger.take(5).forEach { entry ->
                            Row {
                                Text(
                                    entry.note.ifBlank {
                                        entry.kind.replace('_', ' ')
                                            .replaceFirstChar { it.uppercase() }
                                    },
                                    fontSize = 13.sp,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    modifier = Modifier.weight(1f),
                                )
                                Text(
                                    fundsMoney(entry.amountCents),
                                    fontSize = 13.sp,
                                    color = MaterialTheme.colorScheme.onSurface,
                                )
                            }
                        }
                    }
                }

                if (fundRequests.isNotEmpty()) {
                    item {
                        FundsCard("Fund Requests") {
                            fundRequests.forEach { request ->
                                Text(
                                    "${fundsMoney(request.amountCents)}" +
                                        if (request.note.isNotBlank()) " · ${request.note}" else "",
                                    color = MaterialTheme.colorScheme.onSurface,
                                )
                                Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                                    FundsPrimaryButton(
                                        "Approve",
                                        enabled = !busy,
                                        modifier = Modifier.weight(1f),
                                    ) {
                                        run("Fund request approved.") {
                                            client.rpcs.approveAndAllocate(
                                                request.id, request.amountCents, null,
                                            )
                                        }
                                    }
                                    FundsSecondaryButton(
                                        "Decline",
                                        enabled = !busy,
                                        modifier = Modifier.weight(1f),
                                    ) {
                                        run("Fund request declined.") {
                                            client.rpcs.declineFundRequest(request.id)
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                item(key = "debt") {
                    FundsCard(
                        debtName,
                        highlighted = highlightedFundKey == "debt",
                    ) {
                        FundsFigure(debtName, debtCents, big = true)
                        debtRule?.let { rule ->
                            Text(
                                when (rule.mode) {
                                    DebtRule.MODE_PERCENT ->
                                        "Repaying ${rule.percentBp / 100.0}% of the weekly " +
                                            "allowance each week"
                                    DebtRule.MODE_FIXED ->
                                        "Repaying ${fundsMoney(rule.fixedCents)} a week"
                                    DebtRule.MODE_ALL -> "Repaying all of it each week"
                                    DebtRule.MODE_OFF -> "Weekly repayment is off"
                                    else -> ""
                                },
                                fontSize = 13.sp,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                        if (debtCents > 0) {
                            FundsPrimaryButton(
                                "Pay From $extraName",
                                enabled = !busy,
                                modifier = Modifier.fillMaxWidth(),
                            ) { dialog = FundsDialog.PAY_DEBT }
                        }
                        debtPayments.take(5).forEach { payment ->
                            Row {
                                Text(
                                    payment.note.ifBlank { "Payment" } +
                                        " · week of ${payment.weekStart}",
                                    fontSize = 13.sp,
                                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    modifier = Modifier.weight(1f),
                                )
                                Text(
                                    fundsMoney(payment.amountCents),
                                    fontSize = 13.sp,
                                    color = MaterialTheme.colorScheme.onSurface,
                                )
                            }
                        }
                    }
                }

                if (eventFunds.isNotEmpty()) {
                    item {
                        Text(
                            "Event Funds",
                            fontSize = 20.sp,
                            fontWeight = FontWeight.Bold,
                            color = MaterialTheme.colorScheme.onBackground,
                        )
                    }
                    items(eventFunds.size, key = { eventFunds[it].first.id }) { index ->
                        val (fund, spent) = eventFunds[index]
                        FundsCard(
                            fund.name,
                            highlighted =
                                highlightedFundKey == "event:${fund.id}",
                        ) {
                            FundsFigure("Remaining", fund.amountCents - spent, big = true)
                            FundsFigure("Fund amount", fund.amountCents)
                            FundsFigure("Spent", spent)
                            Text(
                                buildString {
                                    append(fund.status.replaceFirstChar { it.uppercase() })
                                    append(" · from ${fund.startsOn}")
                                    fund.endsOn?.let { append(" to $it") }
                                },
                                fontSize = 13.sp,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                            )
                        }
                    }
                }

                item { Spacer(Modifier.height(20.dp)) }
            }
        }
    }

    when (dialog) {
        FundsDialog.NONE -> Unit
        FundsDialog.INCOME -> FundsAmountDialog(
            title = "Record Income",
            labelField = "Source",
            confirmText = "Record",
            busy = busy,
            onDismiss = { dialog = FundsDialog.NONE },
        ) { label, cents ->
            run("Income recorded.") {
                client.rpcs.recordCharityIncome(
                    householdId = householdId,
                    amountCents = cents,
                    incomeDate = LocalDate.now().toString(),
                    sourceLabel = label.ifBlank { "Income" },
                    rateBp = null,
                    note = "",
                )
            }
        }
        FundsDialog.CASH_GIFT -> FundsAmountDialog(
            title = "Record Cash Gift",
            labelField = "Note (optional)",
            confirmText = "Record",
            busy = busy,
            onDismiss = { dialog = FundsDialog.NONE },
        ) { label, cents ->
            run("Cash gift recorded.") {
                client.rpcs.recordCharityCashGift(
                    householdId = householdId,
                    amountCents = cents,
                    giftDate = LocalDate.now().toString(),
                    note = label,
                )
            }
        }
        FundsDialog.ADD_FUND -> FundsAmountDialog(
            title = "Add Money to $extraName",
            labelField = "Note (optional)",
            confirmText = "Add",
            busy = busy,
            onDismiss = { dialog = FundsDialog.NONE },
        ) { label, cents ->
            run("Money added to $extraName.") {
                client.rpcs.addFundMoney(
                    householdId = householdId,
                    amountCents = cents,
                    note = label,
                    clientKey = UUID.randomUUID().toString(),
                    confirmed = true,
                )
            }
        }
        FundsDialog.PAY_DEBT -> FundsAmountDialog(
            title = "Pay $debtName From $extraName",
            labelField = "Note (optional)",
            confirmText = "Pay",
            busy = busy,
            onDismiss = { dialog = FundsDialog.NONE },
        ) { label, cents ->
            run("$debtName payment made.") {
                client.rpcs.payDebtFromFund(householdId, cents, label, null)
            }
        }
    }
}

@Composable
private fun FundsAmountDialog(
    title: String,
    labelField: String,
    confirmText: String,
    busy: Boolean,
    onDismiss: () -> Unit,
    onConfirm: (label: String, amountCents: Int) -> Unit,
) {
    var label by remember { mutableStateOf("") }
    var amount by remember { mutableStateOf("") }
    var validation by remember { mutableStateOf<String?>(null) }

    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(title) },
        text = {
            Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                OutlinedTextField(
                    value = label,
                    onValueChange = { label = it },
                    label = { Text(labelField) },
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
                validation?.let { Text(it, color = MaterialTheme.colorScheme.error) }
            }
        },
        confirmButton = {
            Button(
                onClick = {
                    val cents = fundsParseDollars(amount)
                    if (cents == null || cents <= 0) {
                        validation = "Enter an amount above $0."
                    } else {
                        onConfirm(label.trim(), cents)
                    }
                },
                enabled = !busy,
                shape = RoundedCornerShape(12.dp),
                colors = ButtonDefaults.buttonColors(
                    containerColor = StageBrandBlue,
                    contentColor = Color.White,
                ),
                modifier = Modifier.height(52.dp),
            ) { Text(confirmText) }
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
