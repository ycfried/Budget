package com.getstag.app.ui

import android.content.Context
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
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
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
import com.getstag.app.data.CalculatorIncomeRow
import com.getstag.app.data.RecurringExpense
import com.getstag.app.data.StageException
import com.getstag.app.data.SupabaseClient
import com.getstag.app.ui.calculator.CalculatorBreakdown
import com.getstag.app.ui.calculator.CalculatorFrequency
import com.getstag.app.ui.calculator.SpendingStyle
import com.getstag.app.ui.calculator.charityCents
import com.getstag.app.ui.calculator.holdbackPercent
import com.getstag.app.ui.calculator.monthlyCents
import com.getstag.app.ui.calculator.parseDollarsToCents
import com.getstag.app.ui.calculator.parsePercent
import com.getstag.app.ui.theme.StageBrandBlue
import kotlinx.coroutines.launch
import java.text.NumberFormat
import java.util.Locale
import kotlin.math.abs
import kotlin.math.roundToInt

private fun calcMoney(cents: Int): String {
    val text = NumberFormat.getCurrencyInstance(Locale.US).format(abs(cents) / 100.0)
    return if (cents < 0) "-$text" else text
}

/** Whole dollars for the headline figures, as on iOS. */
private fun calcWholeDollars(cents: Int): String {
    val dollars = (cents / 100.0).roundToInt()
    val text = NumberFormat.getCurrencyInstance(Locale.US).apply {
        maximumFractionDigits = 0
    }.format(abs(dollars))
    return if (dollars < 0) "-$text" else text
}

private fun calcDollarsText(cents: Int): String =
    String.format(Locale.US, "%.2f", cents / 100.0)

@Composable
private fun CalcPrimaryButton(
    text: String,
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
) {
    Button(
        onClick = onClick,
        shape = RoundedCornerShape(12.dp),
        colors = ButtonDefaults.buttonColors(
            containerColor = StageBrandBlue,
            contentColor = Color.White,
        ),
        modifier = modifier.height(52.dp),
    ) { Text(text, fontWeight = FontWeight.SemiBold) }
}

@Composable
private fun CalcSecondaryButton(
    text: String,
    modifier: Modifier = Modifier,
    onClick: () -> Unit,
) {
    OutlinedButton(
        onClick = onClick,
        shape = RoundedCornerShape(12.dp),
        modifier = modifier.height(52.dp),
    ) { Text(text, fontWeight = FontWeight.SemiBold) }
}

@Composable
private fun CalcCard(content: @Composable () -> Unit) {
    Card(
        shape = RoundedCornerShape(16.dp),
        colors = CardDefaults.cardColors(
            containerColor = MaterialTheme.colorScheme.surface,
        ),
        modifier = Modifier
            .fillMaxWidth()
            .border(1.dp, MaterialTheme.colorScheme.outline, RoundedCornerShape(16.dp)),
    ) {
        Column(
            verticalArrangement = Arrangement.spacedBy(8.dp),
            modifier = Modifier.padding(16.dp),
        ) { content() }
    }
}

@Composable
private fun CalcSectionTitle(title: String) {
    Text(
        title,
        fontSize = 17.sp,
        fontWeight = FontWeight.Bold,
        color = MaterialTheme.colorScheme.onSurface,
    )
}

@Composable
private fun CalcMuted(text: String) {
    Text(
        text,
        fontSize = 14.sp,
        color = MaterialTheme.colorScheme.onSurfaceVariant,
    )
}

private data class CalcDetail(
    val label: String,
    val weeklyCents: Int,
    val monthlyCents: Int,
    val explanation: String,
)

@Composable
private fun BreakdownRow(detail: CalcDetail, bold: Boolean = false, onTap: () -> Unit) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .fillMaxWidth()
            .clickable { onTap() }
            .padding(vertical = 6.dp),
    ) {
        Text(
            detail.label,
            fontSize = if (bold) 16.sp else 15.sp,
            fontWeight = if (bold) FontWeight.Bold else FontWeight.Normal,
            color = if (bold) {
                MaterialTheme.colorScheme.onSurface
            } else {
                MaterialTheme.colorScheme.onSurfaceVariant
            },
            modifier = Modifier.weight(1f),
        )
        Text(
            "${calcMoney(detail.weeklyCents)}/wk",
            fontSize = if (bold) 16.sp else 15.sp,
            fontWeight = if (bold) FontWeight.Bold else FontWeight.SemiBold,
            color = when {
                detail.weeklyCents < 0 && bold -> MaterialTheme.colorScheme.error
                bold -> MaterialTheme.colorScheme.primary
                else -> MaterialTheme.colorScheme.onSurface
            },
        )
        Text(
            "  ›",
            fontSize = 16.sp,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

/**
 * Weekly Allowance Calculator (owner, Jan 1, 2027 — Android
 * parity with the iOS sheet in FundsView.swift). Reached from
 * Funds. Spending is what you can afford after Tzedaka (off
 * first), recurring bills, the Extra Spending set-aside, the
 * savings plan and the Spending Style holdback; "Needed each
 * month" is all of those plus that spending, reconciling to
 * income and never above it. This only suggests an amount —
 * the allowance itself never changes here.
 *
 * Income rows are the shared household `calculator_income`
 * rows; recurring bills are the tagged `recurring_expenses`;
 * the Tzedaka default is the household charity rate; the
 * set-aside is the household's weekly set-aside (Apply writes
 * it, as on iOS). The remaining inputs (Tzedaka override,
 * household size, Spending Style, savings plan) are per-device,
 * stored per household like iOS UserDefaults.
 */
@Composable
fun CalculatorScreen(
    client: SupabaseClient,
    householdId: String,
    charityName: String,
    extraName: String,
    onClose: () -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val prefs = remember(householdId) {
        context.getSharedPreferences("stage_calculator", Context.MODE_PRIVATE)
    }
    fun prefKey(name: String) = "$householdId-$name"

    var loading by remember(householdId) { mutableStateOf(true) }
    var error by remember(householdId) { mutableStateOf<String?>(null) }
    var message by remember(householdId) { mutableStateOf<String?>(null) }
    var busy by remember(householdId) { mutableStateOf(false) }

    var incomeRows by remember(householdId) {
        mutableStateOf<List<CalculatorIncomeRow>>(emptyList())
    }
    var expenses by remember(householdId) {
        mutableStateOf<List<RecurringExpense>>(emptyList())
    }
    var charityRateBp by remember(householdId) { mutableStateOf<Int?>(null) }
    var savedSetAsideCents by remember(householdId) { mutableStateOf(0) }
    var savedSetAsideOn by remember(householdId) { mutableStateOf(true) }

    // Per-device inputs, restored per household (iOS UserDefaults).
    var charityText by remember(householdId) {
        mutableStateOf(prefs.getString(prefKey("charity"), "") ?: "")
    }
    var savingsPlanText by remember(householdId) {
        mutableStateOf(prefs.getString(prefKey("savings-plan"), "") ?: "")
    }
    var style by remember(householdId) {
        mutableStateOf(SpendingStyle.fromRaw(prefs.getString(prefKey("lifestyle"), null)))
    }
    var customHoldbackText by remember(householdId) {
        mutableStateOf(prefs.getString(prefKey("custom-holdback"), "") ?: "")
    }
    var householdSize by remember(householdId) {
        mutableStateOf(prefs.getInt(prefKey("household-size"), 1).coerceAtLeast(1))
    }
    // Set-aside editor drafts; the breakdown previews the pending
    // selection live, the stored value changes only on Apply.
    var setAsideText by remember(householdId) { mutableStateOf("") }
    var setAsideOn by remember(householdId) { mutableStateOf(true) }
    var setAsideEdited by remember(householdId) { mutableStateOf(false) }

    var incomeName by remember(householdId) { mutableStateOf("") }
    var incomeAmount by remember(householdId) { mutableStateOf("") }
    var incomeFrequency by remember(householdId) {
        mutableStateOf(CalculatorFrequency.MONTHLY)
    }
    var detail by remember(householdId) { mutableStateOf<CalcDetail?>(null) }

    suspend fun load() {
        loading = true
        error = null
        try {
            incomeRows = client.postgrest.calculatorIncome(householdId)
            expenses = client.postgrest.recurringExpenses(householdId)
            charityRateBp = client.postgrest.charitySettings(householdId)?.defaultRateBp
            savedSetAsideCents =
                client.postgrest.householdWeeklySetAsideCents(householdId)
            savedSetAsideOn =
                client.postgrest.householdWeeklySetAsideMode(householdId) != "off"
            if (!setAsideEdited) {
                setAsideText = calcDollarsText(savedSetAsideCents)
                setAsideOn = savedSetAsideOn
            }
        } catch (e: Exception) {
            error = StageException.displayMessageFor(e)
        } finally {
            loading = false
        }
    }

    LaunchedEffect(householdId) { load() }

    fun run(successMessage: String, action: suspend () -> Unit) {
        if (busy) return
        busy = true
        message = null
        error = null
        scope.launch {
            try {
                action()
                message = successMessage
                load()
            } catch (e: Exception) {
                error = StageException.displayMessageFor(e)
            } finally {
                busy = false
            }
        }
    }

    val monthlyIncomeCents = incomeRows.sumOf {
        monthlyCents(it.amountCents, it.frequency)
    }
    val monthlyChargesCents = expenses.sumOf {
        monthlyCents(it.amountCents, it.frequency)
    }
    val expectedCharityCents = charityCents(monthlyIncomeCents, charityText, charityRateBp)
    val holdback = holdbackPercent(style, customHoldbackText)
    val setAsideWeeklyCents = if (setAsideOn) {
        parseDollarsToCents(setAsideText) ?: 0
    } else {
        0
    }
    val savingsPlanWeeklyCents = parseDollarsToCents(savingsPlanText) ?: 0
    val breakdown = CalculatorBreakdown.make(
        monthlyIncomeCents = monthlyIncomeCents,
        charityCents = expectedCharityCents,
        monthlyChargesCents = monthlyChargesCents,
        holdbackPercent = holdback,
        setAsideWeeklyCents = setAsideWeeklyCents,
        savingsPlanWeeklyCents = savingsPlanWeeklyCents,
        householdSize = householdSize,
    )
    val hasItems = incomeRows.isNotEmpty() || expenses.isNotEmpty()
    val ratePercentText = ((charityRateBp ?: 1000) / 100.0).let {
        if (it == it.roundToInt().toDouble()) "${it.roundToInt()}%" else "$it%"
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
                "Weekly Allowance Calculator",
                fontSize = 24.sp,
                fontWeight = FontWeight.Bold,
                color = MaterialTheme.colorScheme.onBackground,
                modifier = Modifier.weight(1f),
            )
            CalcSecondaryButton("Close") { onClose() }
        }
        message?.let {
            Spacer(Modifier.height(8.dp))
            Text(it, color = MaterialTheme.colorScheme.primary, fontWeight = FontWeight.SemiBold)
        }
        error?.let {
            Spacer(Modifier.height(8.dp))
            Text(it, color = MaterialTheme.colorScheme.error, fontWeight = FontWeight.SemiBold)
            Spacer(Modifier.height(8.dp))
            CalcPrimaryButton("Try Again", modifier = Modifier.fillMaxWidth()) {
                scope.launch { load() }
            }
        }
        Spacer(Modifier.height(12.dp))

        if (loading && !hasItems) {
            Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                CircularProgressIndicator(color = StageBrandBlue)
            }
            return@Column
        }
        // A failed read never renders as $0 figures.
        if (error != null && !hasItems && charityRateBp == null) {
            CalcMuted("Your numbers couldn't load — try again above.")
            return@Column
        }

        Column(
            verticalArrangement = Arrangement.spacedBy(12.dp),
            modifier = Modifier
                .fillMaxSize()
                .verticalScroll(rememberScrollState()),
        ) {
            // The one answer: spending you can afford.
            CalcCard {
                Text(
                    "You can spend",
                    fontSize = 15.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                if (hasItems) {
                    Text(
                        "${calcWholeDollars(maxOf(0, breakdown.suggestedWeeklyCents))} a week",
                        fontSize = 36.sp,
                        fontWeight = FontWeight.Bold,
                        color = MaterialTheme.colorScheme.primary,
                    )
                    Text(
                        "About ${calcWholeDollars(maxOf(0, breakdown.perPersonWeeklyCents))} each, " +
                            "for $householdSize ${if (householdSize == 1) "person" else "people"}",
                        fontSize = 15.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    if (breakdown.setAsideWeeklyCents > 0 &&
                        breakdown.suggestedWeeklyCents > 0
                    ) {
                        CalcMuted(
                            "Includes ${calcMoney(breakdown.extraPortionWeeklyCents)}/wk " +
                                "set aside for $extraName",
                        )
                    }
                    if (breakdown.suggestedWeeklyCents <= 0) {
                        CalcMuted(
                            "That leaves nothing for the week — add your expected income " +
                                "below, or reduce the recurring expenses, the set-aside, " +
                                "or the planned savings.",
                        )
                    }
                } else {
                    CalcMuted(
                        "Add your expected income below — the suggestion appears here " +
                            "once income and expenses are in.",
                    )
                }
            }

            if (hasItems) {
                // Where the income goes; never more than income.
                CalcCard {
                    Text(
                        "Needed each month",
                        fontSize = 15.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    Text(
                        calcWholeDollars(breakdown.neededMonthlyCents),
                        fontSize = 36.sp,
                        fontWeight = FontWeight.Bold,
                        color = if (breakdown.shortfallMonthlyCents > 0) {
                            MaterialTheme.colorScheme.error
                        } else {
                            MaterialTheme.colorScheme.onSurface
                        },
                    )
                    CalcMuted(
                        "$charityName + bills + savings + spending (incl. $extraName)",
                    )
                    if (breakdown.shortfallMonthlyCents > 0) {
                        Text(
                            "Short by ${calcMoney(breakdown.shortfallMonthlyCents)} a month — " +
                                "$charityName, bills, $extraName and savings are " +
                                "more than your income, so spending is $0.",
                            fontWeight = FontWeight.SemiBold,
                            color = MaterialTheme.colorScheme.error,
                        )
                    }
                }

                CalcCard {
                    CalcSectionTitle("How We Got There")
                    BreakdownRow(
                        CalcDetail(
                            "Income",
                            breakdown.incomeWeeklyCents,
                            breakdown.monthlyIncomeCents,
                            "Your expected income each month, split into weeks.",
                        ),
                    ) {
                        detail = CalcDetail(
                            "Income",
                            breakdown.incomeWeeklyCents,
                            breakdown.monthlyIncomeCents,
                            "Your expected income each month, split into weeks.",
                        )
                    }
                    val charityDetail = CalcDetail(
                        charityName,
                        -breakdown.charityWeeklyCents,
                        -breakdown.charityCents,
                        breakdown.charityPercentText?.let {
                            "Expected $charityName — $it of income each month, split into weeks."
                        } ?: "Expected $charityName each month, split into weeks.",
                    )
                    BreakdownRow(charityDetail) { detail = charityDetail }
                    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                    val leftDetail = CalcDetail(
                        "Left after $charityName",
                        breakdown.afterCharityWeeklyCents,
                        breakdown.afterCharityMonthlyCents,
                        "Income minus $charityName — $charityName comes off first. " +
                            "Bills and spending come out of what is left.",
                    )
                    BreakdownRow(leftDetail) { detail = leftDetail }
                    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                    val billsDetail = CalcDetail(
                        "Recurring bills",
                        -breakdown.chargesWeeklyCents,
                        -breakdown.monthlyChargesCents,
                        "Your recurring bills each month, split into weeks.",
                    )
                    BreakdownRow(billsDetail) { detail = billsDetail }
                    val savingsDetail = CalcDetail(
                        "Savings plan",
                        -breakdown.savingsPlanWeeklyCents,
                        -CalculatorBreakdown.monthlyFromWeekly(
                            breakdown.savingsPlanWeeklyCents,
                        ),
                        "Your planned savings each week.",
                    )
                    BreakdownRow(savingsDetail) { detail = savingsDetail }
                    val keptDetail = CalcDetail(
                        "Kept back (${style.shortLabel(holdback)})",
                        -breakdown.keptBackWeeklyCents,
                        -CalculatorBreakdown.monthlyFromWeekly(breakdown.keptBackWeeklyCents),
                        "Kept back for surprises by your Spending Style.",
                    )
                    BreakdownRow(keptDetail) { detail = keptDetail }
                    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                    val spendingDetail = CalcDetail(
                        "Spending you can afford",
                        breakdown.suggestedWeeklyCents,
                        CalculatorBreakdown.monthlyFromWeekly(breakdown.suggestedWeeklyCents),
                        "Income, minus $charityName, bills, savings and " +
                            "kept back — what is left is the spending you can afford, " +
                            "including the $extraName set-aside. " +
                            "This only suggests an amount — your allowance does not change.",
                    )
                    BreakdownRow(spendingDetail, bold = true) { detail = spendingDetail }
                    if (breakdown.setAsideWeeklyCents > 0) {
                        val portionDetail = CalcDetail(
                            "Of that, $extraName set aside",
                            breakdown.extraPortionWeeklyCents,
                            CalculatorBreakdown.monthlyFromWeekly(
                                breakdown.extraPortionWeeklyCents,
                            ),
                            "Part of the weekly spending above, set aside for " +
                                "$extraName — not counted again on top.",
                        )
                        BreakdownRow(portionDetail) { detail = portionDetail }
                        val regularDetail = CalcDetail(
                            "Regular spending",
                            breakdown.regularWeeklyCents,
                            CalculatorBreakdown.monthlyFromWeekly(
                                breakdown.regularWeeklyCents,
                            ),
                            "The weekly spending above, minus the $extraName portion.",
                        )
                        BreakdownRow(regularDetail) { detail = regularDetail }
                    }
                }
            }

            CalcCard {
                CalcSectionTitle("Your Numbers")

                // Expected income: shared household rows.
                Text(
                    "Expected income · ${calcMoney(monthlyIncomeCents)}/mo",
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.onSurface,
                )
                if (incomeRows.isEmpty()) {
                    CalcMuted("No expected income yet — add your first source below.")
                }
                incomeRows.forEach { row ->
                    val frequency = CalculatorFrequency.fromRaw(row.frequency)
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Column(modifier = Modifier.weight(1f)) {
                            Text(row.name, color = MaterialTheme.colorScheme.onSurface)
                            CalcMuted(
                                "${calcMoney(row.amountCents)}${frequency.shortSuffix} · " +
                                    "${calcMoney(monthlyCents(row.amountCents, frequency))}/mo",
                            )
                        }
                        Button(
                            onClick = {
                                run("Income removed.") {
                                    client.postgrest.deleteCalculatorIncome(row.id)
                                }
                            },
                            shape = RoundedCornerShape(12.dp),
                            colors = ButtonDefaults.buttonColors(
                                containerColor = MaterialTheme.colorScheme.error,
                                contentColor = Color.White,
                            ),
                            modifier = Modifier.height(44.dp),
                        ) { Text("Remove", fontWeight = FontWeight.SemiBold) }
                    }
                }
                OutlinedTextField(
                    value = incomeName,
                    onValueChange = { incomeName = it },
                    label = { Text("Income name") },
                    placeholder = { Text("Salary") },
                    singleLine = true,
                    shape = RoundedCornerShape(12.dp),
                    modifier = Modifier.fillMaxWidth(),
                )
                OutlinedTextField(
                    value = incomeAmount,
                    onValueChange = { incomeAmount = it },
                    label = { Text("Amount") },
                    placeholder = { Text("0.00") },
                    singleLine = true,
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal),
                    shape = RoundedCornerShape(12.dp),
                    modifier = Modifier.fillMaxWidth(),
                )
                Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                    CalculatorFrequency.incomeChoices.forEach { choice ->
                        if (choice == incomeFrequency) {
                            Button(
                                onClick = { incomeFrequency = choice },
                                shape = RoundedCornerShape(12.dp),
                                colors = ButtonDefaults.buttonColors(
                                    containerColor = StageBrandBlue,
                                    contentColor = Color.White,
                                ),
                                modifier = Modifier
                                    .weight(1f)
                                    .height(48.dp),
                            ) { Text(choice.displayName, fontSize = 13.sp) }
                        } else {
                            OutlinedButton(
                                onClick = { incomeFrequency = choice },
                                shape = RoundedCornerShape(12.dp),
                                modifier = Modifier
                                    .weight(1f)
                                    .height(48.dp),
                            ) { Text(choice.displayName, fontSize = 13.sp) }
                        }
                    }
                }
                CalcPrimaryButton(
                    if (busy) "Working…" else "Add Income",
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    val cents = parseDollarsToCents(incomeAmount)
                    when {
                        incomeName.isBlank() -> message = "Give the income a name first."
                        cents == null || cents <= 0 ->
                            message = "Enter an amount above $0."
                        else -> run("Income added.") {
                            client.postgrest.insertCalculatorIncome(
                                householdId = householdId,
                                name = incomeName.trim(),
                                amountCents = cents,
                                frequency = incomeFrequency.raw,
                            )
                            incomeName = ""
                            incomeAmount = ""
                        }
                    }
                }

                HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)

                // Recurring bills: the tagged expenses list.
                Text(
                    "Recurring expenses · ${calcMoney(monthlyChargesCents)}/mo",
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.onSurface,
                )
                if (expenses.isEmpty()) {
                    CalcMuted("No recurring bills tagged yet.")
                }
                expenses.forEach { expense ->
                    val frequency = CalculatorFrequency.fromRaw(expense.frequency)
                    Row(verticalAlignment = Alignment.CenterVertically) {
                        Text(
                            expense.name,
                            color = MaterialTheme.colorScheme.onSurface,
                            modifier = Modifier.weight(1f),
                        )
                        CalcMuted(
                            "${calcMoney(expense.amountCents)}${frequency.shortSuffix} · " +
                                "${calcMoney(monthlyCents(expense.amountCents, frequency))}/mo",
                        )
                    }
                }

                HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)

                // Expected Tzedaka: blank = household rate, 0 = $0.
                Text(
                    "Expected $charityName · ${calcMoney(expectedCharityCents)}/mo",
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.onSurface,
                )
                OutlinedTextField(
                    value = charityText,
                    onValueChange = {
                        charityText = it
                        prefs.edit().putString(prefKey("charity"), it).apply()
                    },
                    label = { Text("Amount a month (optional)") },
                    placeholder = { Text("Leave blank for your rate") },
                    singleLine = true,
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal),
                    shape = RoundedCornerShape(12.dp),
                    modifier = Modifier.fillMaxWidth(),
                )
                CalcMuted(
                    "Blank uses your $ratePercentText rate. Type 0 for no $charityName. " +
                        "$charityName comes off first, before bills and spending.",
                )

                HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)

                // Household size: scales the per-person figure only.
                Text(
                    "Household size",
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.onSurface,
                )
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    CalcSecondaryButton("−", modifier = Modifier.weight(1f)) {
                        householdSize = (householdSize - 1).coerceAtLeast(1)
                        prefs.edit().putInt(prefKey("household-size"), householdSize).apply()
                    }
                    Text(
                        "$householdSize ${if (householdSize == 1) "person" else "people"}",
                        fontWeight = FontWeight.SemiBold,
                        color = MaterialTheme.colorScheme.onSurface,
                    )
                    CalcPrimaryButton("+", modifier = Modifier.weight(1f)) {
                        householdSize += 1
                        prefs.edit().putInt(prefKey("household-size"), householdSize).apply()
                    }
                }

                HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)

                // Spending Style holdback.
                Text(
                    "Spending style",
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.onSurface,
                )
                SpendingStyle.entries.forEach { option ->
                    if (option == style) {
                        CalcPrimaryButton(option.displayName, modifier = Modifier.fillMaxWidth()) {
                            style = option
                            prefs.edit().putString(prefKey("lifestyle"), option.raw).apply()
                        }
                    } else {
                        CalcSecondaryButton(option.displayName, modifier = Modifier.fillMaxWidth()) {
                            style = option
                            prefs.edit().putString(prefKey("lifestyle"), option.raw).apply()
                        }
                    }
                }
                if (style == SpendingStyle.CUSTOM) {
                    OutlinedTextField(
                        value = customHoldbackText,
                        onValueChange = {
                            customHoldbackText = it
                            prefs.edit().putString(prefKey("custom-holdback"), it).apply()
                        },
                        label = { Text("Keep back (%)") },
                        placeholder = { Text("5") },
                        singleLine = true,
                        keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal),
                        shape = RoundedCornerShape(12.dp),
                        modifier = Modifier.fillMaxWidth(),
                    )
                    if (customHoldbackText.isNotBlank() &&
                        parsePercent(customHoldbackText) == null
                    ) {
                        Text(
                            "Enter a percent from 0 to 100 — until then, Regular 5% is used.",
                            color = MaterialTheme.colorScheme.error,
                        )
                    }
                }
                CalcMuted(
                    "Keeps back ${calcMoney(breakdown.keptBackWeeklyCents)} a week " +
                        "for surprises.",
                )

                HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)

                // Extra Spending set-aside: preview live, Apply saves.
                Text(
                    "Set aside for $extraName",
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.onSurface,
                )
                Row(verticalAlignment = Alignment.CenterVertically) {
                    Text(
                        if (setAsideOn) "On" else "Off — paused",
                        color = MaterialTheme.colorScheme.onSurface,
                        modifier = Modifier.weight(1f),
                    )
                    Switch(
                        checked = setAsideOn,
                        onCheckedChange = {
                            setAsideOn = it
                            setAsideEdited = true
                        },
                    )
                }
                OutlinedTextField(
                    value = setAsideText,
                    onValueChange = {
                        setAsideText = it
                        setAsideEdited = true
                    },
                    label = { Text("Amount a week") },
                    placeholder = { Text("0.00") },
                    singleLine = true,
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal),
                    shape = RoundedCornerShape(12.dp),
                    modifier = Modifier.fillMaxWidth(),
                )
                CalcMuted(
                    "This comes off your weekly allowance and goes to $extraName. " +
                        "Changes start next week.",
                )
                CalcPrimaryButton(
                    if (busy) "Working…" else "Apply Set-Aside",
                    modifier = Modifier.fillMaxWidth(),
                ) {
                    val cents = parseDollarsToCents(setAsideText)
                    when {
                        cents == null || cents < 0 ->
                            message = "Enter an amount of $0 or more."
                        cents == savedSetAsideCents && setAsideOn == savedSetAsideOn ->
                            message = "That's already the set-aside."
                        else -> run("Set-aside saved — it starts next week.") {
                            client.rpcs.setWeeklySetAside(
                                householdId = householdId,
                                cents = cents,
                                mode = if (setAsideOn) "on" else "off",
                            )
                            setAsideEdited = false
                        }
                    }
                }

                HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)

                // Savings plan: planning only, per-device.
                Text(
                    "Savings plan · ${calcMoney(savingsPlanWeeklyCents)}/wk",
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.onSurface,
                )
                OutlinedTextField(
                    value = savingsPlanText,
                    onValueChange = {
                        savingsPlanText = it
                        prefs.edit().putString(prefKey("savings-plan"), it).apply()
                    },
                    label = { Text("Amount a week") },
                    placeholder = { Text("0.00") },
                    singleLine = true,
                    keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Decimal),
                    shape = RoundedCornerShape(12.dp),
                    modifier = Modifier.fillMaxWidth(),
                )
                CalcMuted("Planned savings each week. This only plans — no money moves.")
            }

            CalcMuted(
                "We start with your monthly income, take off $charityName and " +
                    "recurring bills, then split what's left into weeks. Savings " +
                    "and your Spending Style come off that. The weekly spending " +
                    "includes the $extraName set-aside — part of spending, not " +
                    "extra on top. This only suggests an amount — your allowance " +
                    "doesn't change.",
            )
            Spacer(Modifier.height(20.dp))
        }
    }

    detail?.let { shown ->
        AlertDialog(
            onDismissRequest = { detail = null },
            title = { Text(shown.label) },
            text = {
                Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                    Row(horizontalArrangement = Arrangement.spacedBy(16.dp)) {
                        Column(modifier = Modifier.weight(1f)) {
                            CalcMuted("Each Week")
                            Text(
                                calcMoney(shown.weeklyCents),
                                fontSize = 24.sp,
                                fontWeight = FontWeight.Bold,
                                color = if (shown.weeklyCents < 0) {
                                    MaterialTheme.colorScheme.error
                                } else {
                                    MaterialTheme.colorScheme.primary
                                },
                            )
                        }
                        Column(modifier = Modifier.weight(1f)) {
                            CalcMuted("Each Month")
                            Text(
                                calcMoney(shown.monthlyCents),
                                fontSize = 24.sp,
                                fontWeight = FontWeight.Bold,
                                color = MaterialTheme.colorScheme.onSurface,
                            )
                        }
                    }
                    CalcMuted(shown.explanation)
                }
            },
            confirmButton = {
                CalcPrimaryButton("Close") { detail = null }
            },
        )
    }
}
