package com.getstag.app.ui.notices

import android.content.Context
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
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
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Info
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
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
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import com.getstag.app.data.EventFund
import com.getstag.app.data.MoneyMoveNotice
import com.getstag.app.data.PostgrestFilter
import com.getstag.app.data.PostgrestOrder
import com.getstag.app.data.PostgrestQuery
import com.getstag.app.data.RefundDestinations
import com.getstag.app.data.StageException
import com.getstag.app.data.SupabaseClient
import com.getstag.app.data.Transaction
import com.getstag.app.data.TransactionKinds
import com.getstag.app.ui.StageErrorBox
import com.getstag.app.ui.StageInfoBox
import com.getstag.app.ui.stageErrorMessage
import com.getstag.app.ui.stageMoney
import com.getstag.app.ui.theme.StageBrandBlue
import java.time.LocalDate
import java.time.ZoneId
import kotlin.math.abs
import kotlinx.coroutines.async
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.launch

/**
 * Home notice banners + popups (owner, Dec 15, 2026 — no silent
 * money moves), mirroring iOS HomeView: an unlinked refund queues
 * AHEAD of the grouped money-move banner — one notice banner at a
 * time, the rest wait their turn, nothing duplicated or lost.
 * Later snoozes a refund banner for a week (the Review card
 * stays); dismissing a money-move week is persisted server-side
 * and never returns; $0 never banners (see MoneyMoveLogic).
 *
 * Best-effort like iOS: a failed notice fetch leaves the previous
 * list and never fails Home. [reloadTick] refetches with Home
 * (e.g. after a manual Sync); [onChanged] asks Home to reload its
 * figures after a refund is linked or decided.
 */
@Composable
fun HomeNoticesSection(
    client: SupabaseClient,
    householdId: String,
    reloadTick: Int,
    hasDebt: Boolean,
    onOpenFunds: () -> Unit,
    onOpenTransactions: () -> Unit,
    onChanged: () -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()

    var moneyNotices by remember(householdId) {
        mutableStateOf<List<MoneyMoveNotice>>(emptyList())
    }
    var unlinkedRefunds by remember(householdId) {
        mutableStateOf<List<Transaction>>(emptyList())
    }
    var activeEventFunds by remember(householdId) {
        mutableStateOf<List<EventFund>>(emptyList())
    }
    var snoozes by remember(householdId) {
        mutableStateOf(readSnoozes(context, householdId))
    }
    var popupGroup by remember(householdId) { mutableStateOf<MoneyMoveGroup?>(null) }
    var popupRefund by remember(householdId) { mutableStateOf<Transaction?>(null) }
    var busy by remember(householdId) { mutableStateOf(false) }
    var message by remember(householdId) { mutableStateOf<String?>(null) }
    var error by remember(householdId) { mutableStateOf<String?>(null) }
    var popupError by remember(householdId) { mutableStateOf<String?>(null) }
    var closedWeekRetry by remember(householdId) {
        mutableStateOf<(() -> Unit)?>(null)
    }

    LaunchedEffect(householdId, reloadTick) {
        loadNotices(client, householdId).let { loaded ->
            loaded.moneyNotices?.let { moneyNotices = it }
            loaded.unlinkedRefunds?.let { unlinkedRefunds = it }
            loaded.activeEventFunds?.let { activeEventFunds = it }
        }
    }

    fun snooze(refund: Transaction) {
        val updated = snoozes + (refund.id to UnlinkedRefundHome.snoozedUntil(
            System.currentTimeMillis(),
        ))
        snoozes = updated
        writeSnoozes(context, householdId, updated)
    }

    fun dismissGroup(group: MoneyMoveGroup) {
        if (busy) return
        val ids = group.notices.map { it.id }.toSet()
        val removed = moneyNotices.filter { it.id in ids }
        if (removed.isEmpty()) return
        busy = true
        error = null
        moneyNotices = moneyNotices.filter { it.id !in ids }
        popupGroup = null
        scope.launch {
            try {
                client.rpcs.dismissMoneyMoveNotices(ids.toList())
            } catch (_: Exception) {
                // Dismissal did not save: the banner comes back —
                // a notice is never hidden without the server
                // recording it, so it cannot silently return later
                // as a "new" move either.
                moneyNotices = (moneyNotices + removed).distinctBy { it.id }
                error = "Could not dismiss the notice. Try again."
            } finally {
                busy = false
            }
        }
    }

    // A failed decide puts the refund back where it was — the
    // banner (and the Review card, which never left) stay until
    // the choice actually saves.
    fun restoreUnlinkedRefund(refund: Transaction, index: Int) {
        if (unlinkedRefunds.any { it.id == refund.id }) return
        val restored = unlinkedRefunds.toMutableList()
        restored.add(index.coerceIn(0, restored.size), refund)
        unlinkedRefunds = restored
    }

    fun decideDestination(
        refund: Transaction,
        option: RefundDestinationOption,
        confirmClosedWeek: Boolean = false,
    ) {
        if (busy) return
        busy = true
        error = null
        popupError = null
        val index = unlinkedRefunds.indexOfFirst { it.id == refund.id }
        unlinkedRefunds = unlinkedRefunds.filter { it.id != refund.id }
        popupRefund = null
        scope.launch {
            try {
                client.rpcs.decideRefundDestination(
                    refundId = refund.id,
                    destination = option.destination,
                    fundId = option.fundId,
                    confirmClosedWeek = confirmClosedWeek,
                )
                val label = when (option.destination) {
                    RefundDestinations.DEBT -> "Overspent (Past)"
                    else -> option.label
                }
                message = "Refund goes to $label."
                onChanged()
            } catch (e: StageException.ClosedWeek) {
                restoreUnlinkedRefund(refund, index)
                closedWeekRetry = {
                    decideDestination(refund, option, confirmClosedWeek = true)
                }
            } catch (_: Exception) {
                restoreUnlinkedRefund(refund, index)
                error = "Could not save that choice. Try again."
            } finally {
                busy = false
            }
        }
    }

    fun linkRefund(
        refund: Transaction,
        purchase: Transaction,
        confirmClosedWeek: Boolean = false,
    ) {
        if (busy) return
        busy = true
        popupError = null
        scope.launch {
            try {
                client.rpcs.linkRefund(refund.id, purchase.id, confirmClosedWeek)
                unlinkedRefunds = unlinkedRefunds.filter { it.id != refund.id }
                popupRefund = null
                message = "Refund linked to ${purchase.merchant}."
                onChanged()
            } catch (e: StageException.ClosedWeek) {
                closedWeekRetry = {
                    linkRefund(refund, purchase, confirmClosedWeek = true)
                }
            } catch (_: Exception) {
                popupError = "Could not link that refund. Try again."
            } finally {
                busy = false
            }
        }
    }

    val refundBanner = UnlinkedRefundHome.bannerRefund(
        eligible = unlinkedRefunds,
        snoozedUntilMillis = snoozes,
        nowMillis = System.currentTimeMillis(),
    )
    val moneyGroups = remember(moneyNotices) { MoneyMoveGroup.groups(moneyNotices) }

    Column(modifier = Modifier.fillMaxWidth()) {
        message?.let { text ->
            StageInfoBox(text) { message = null }
            Spacer(Modifier.height(12.dp))
        }
        error?.let { text ->
            StageErrorBox(text) { error = null }
            Spacer(Modifier.height(12.dp))
        }
        when {
            refundBanner != null -> {
                NoticeBanner(
                    title = UnlinkedRefundHome.bannerTitle(
                        refundBanner,
                        unlinkedRefunds.size,
                    ),
                    detail = UnlinkedRefundHome.BANNER_DETAIL,
                    dismissDescription = "Later. Hide this notice for a week.",
                    onOpen = {
                        popupError = null
                        popupRefund = refundBanner
                    },
                    onDismiss = { snooze(refundBanner) },
                )
                Spacer(Modifier.height(16.dp))
            }
            moneyGroups.isNotEmpty() -> {
                val group = moneyGroups.first()
                NoticeBanner(
                    title = group.bannerTitle,
                    detail = group.bannerDetail,
                    dismissDescription = "Dismiss this notice.",
                    onOpen = { popupGroup = group },
                    onDismiss = { dismissGroup(group) },
                )
                Spacer(Modifier.height(16.dp))
            }
        }
    }

    popupGroup?.let { group ->
        MoneyMovePopup(
            group = group,
            busy = busy,
            onAction = { action ->
                popupGroup = null
                when (action) {
                    // Debt card rules and Extra Spending rules both
                    // live on Funds in the Android shell; a late
                    // charge opens Transactions. (No jump-to-one-
                    // transaction route exists in the shell yet.)
                    MoneyMoveAction.LATE_CHARGE -> onOpenTransactions()
                    else -> onOpenFunds()
                }
            },
            onDismissGroup = { dismissGroup(group) },
            onClose = { popupGroup = null },
        )
    }

    popupRefund?.let { refund ->
        UnlinkedRefundPopup(
            client = client,
            householdId = householdId,
            refund = refund,
            totalCount = unlinkedRefunds.size,
            activeEventFunds = activeEventFunds,
            hasDebt = hasDebt,
            busy = busy,
            error = popupError,
            onLinkTo = { purchase -> linkRefund(refund, purchase) },
            onDecideDestination = { option -> decideDestination(refund, option) },
            onLater = {
                snooze(refund)
                popupRefund = null
            },
            onClose = { popupRefund = null },
        )
    }

    closedWeekRetry?.let { retry ->
        NoticeDialogShell(
            title = "This week is already closed",
            onClose = { closedWeekRetry = null },
        ) {
            Text(
                text = "This is in a week that has already closed. " +
                    "Continuing will recalculate that week and carry " +
                    "the corrected figures forward. Continue?",
                fontSize = 15.sp,
                color = MaterialTheme.colorScheme.onSurface,
            )
            Spacer(Modifier.height(16.dp))
            NoticePopupButton(
                title = "Continue",
                index = 0,
                enabled = !busy,
            ) {
                closedWeekRetry = null
                retry()
            }
            Spacer(Modifier.height(12.dp))
            NoticePopupButton(
                title = "Cancel",
                index = 1,
                enabled = !busy,
            ) { closedWeekRetry = null }
        }
    }
}

private data class LoadedNotices(
    val moneyNotices: List<MoneyMoveNotice>?,
    val unlinkedRefunds: List<Transaction>?,
    val activeEventFunds: List<EventFund>?,
)

/**
 * Best-effort notice reads, in parallel (iOS Home tail): sync
 * derives any new money-move notices first (idempotent, $0
 * suppressed, dismissal never resurrects), then read the
 * undismissed ones; unlinked refunds need the destination
 * decisions too, so a decided refund never banners. A failed
 * read is null here and the caller keeps the previous list —
 * never a silent empty that would hide a real notice.
 */
private suspend fun loadNotices(
    client: SupabaseClient,
    householdId: String,
): LoadedNotices = coroutineScope {
    val money = async {
        runCatching { client.rpcs.syncMoneyMoveNotices(householdId) }
        runCatching { client.postgrest.moneyMoveNotices(householdId) }.getOrNull()
    }
    val refunds = async {
        runCatching {
            val rows = client.postgrest.fetch(
                PostgrestQuery(
                    table = "transactions",
                    columns = Transaction.SELECT_COLUMNS,
                    filters = listOf(
                        PostgrestFilter.householdId(householdId),
                        PostgrestFilter.Equal("kind", TransactionKinds.REFUND),
                        PostgrestFilter.IsNull("original_purchase_id", true),
                        PostgrestFilter.Equal("excluded", "false"),
                    ),
                    orders = listOf(PostgrestOrder.desc("date")),
                    limit = 50,
                ),
                Transaction::fromJson,
            )
            val decided = client.postgrest.refundDestinationDecisions(householdId)
                .map { it.refundId }
                .toSet()
            UnlinkedRefundHome.eligible(rows, decided)
        }.getOrNull()
    }
    val funds = async {
        runCatching {
            val today = LocalDate.now(ZoneId.of("America/New_York")).toString()
            client.postgrest.eventFunds(householdId)
                .filter { isActiveEventFund(it, today) }
        }.getOrNull()
    }
    LoadedNotices(money.await(), refunds.await(), funds.await())
}

// Later snoozes: per household, client-side, never permanent.
private const val SNOOZE_PREFS = "stage_home_notices"

private fun snoozeKey(householdId: String) =
    "hb-home-unlinked-refund-snoozed-$householdId"

private fun readSnoozes(context: Context, householdId: String): Map<String, Long> =
    UnlinkedRefundHome.decodeSnoozes(
        context.getSharedPreferences(SNOOZE_PREFS, Context.MODE_PRIVATE)
            .getString(snoozeKey(householdId), null),
    )

private fun writeSnoozes(
    context: Context,
    householdId: String,
    snoozes: Map<String, Long>,
) {
    context.getSharedPreferences(SNOOZE_PREFS, Context.MODE_PRIVATE)
        .edit()
        .putString(snoozeKey(householdId), UnlinkedRefundHome.encodeSnoozes(snoozes))
        .apply()
}

// ---------------------------------------------------------------------------
// Banner + popup building blocks
// ---------------------------------------------------------------------------

/**
 * One notice banner: title + plain detail naming the amount and
 * where the money went, chevron to open the popup, X to
 * dismiss/snooze. Info blue, not error red: nothing failed.
 */
@Composable
private fun NoticeBanner(
    title: String,
    detail: String,
    dismissDescription: String,
    onOpen: () -> Unit,
    onDismiss: () -> Unit,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(12.dp))
            .background(MaterialTheme.colorScheme.primaryContainer)
            .border(
                1.dp,
                MaterialTheme.colorScheme.primary.copy(alpha = 0.35f),
                RoundedCornerShape(12.dp),
            )
            .padding(12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Row(
            modifier = Modifier
                .weight(1f)
                .clickable { onOpen() }
                .semantics { contentDescription = "$title. $detail" },
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = title,
                    fontSize = 14.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.primary,
                )
                Spacer(Modifier.height(4.dp))
                Text(
                    text = detail,
                    fontSize = 13.sp,
                    color = MaterialTheme.colorScheme.onSurface,
                )
            }
            Icon(
                imageVector = Icons.Filled.ChevronRight,
                contentDescription = null,
                tint = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.size(28.dp),
            )
        }
        IconButton(
            onClick = onDismiss,
            modifier = Modifier
                .size(40.dp)
                .semantics { contentDescription = dismissDescription },
        ) {
            Icon(
                imageVector = Icons.Filled.Close,
                contentDescription = dismissDescription,
                tint = MaterialTheme.colorScheme.onSurfaceVariant,
                modifier = Modifier.size(20.dp),
            )
        }
    }
}

/** Full-size popup shell: scrolls, never clips its buttons. */
@Composable
private fun NoticeDialogShell(
    title: String,
    onClose: () -> Unit,
    content: @Composable () -> Unit,
) {
    Dialog(onDismissRequest = onClose) {
        Surface(
            shape = RoundedCornerShape(16.dp),
            color = MaterialTheme.colorScheme.surface,
            modifier = Modifier
                .widthIn(max = 560.dp)
                .fillMaxWidth(),
        ) {
            Column(
                modifier = Modifier
                    .heightIn(max = 720.dp)
                    .verticalScroll(rememberScrollState())
                    .padding(horizontal = 24.dp, vertical = 20.dp),
            ) {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Text(
                        text = title,
                        fontSize = 20.sp,
                        fontWeight = FontWeight.Bold,
                        color = MaterialTheme.colorScheme.onSurface,
                        modifier = Modifier.weight(1f),
                    )
                    IconButton(onClick = onClose, modifier = Modifier.size(40.dp)) {
                        Icon(
                            imageVector = Icons.Filled.Close,
                            contentDescription = "Close",
                            tint = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
                Spacer(Modifier.height(12.dp))
                content()
            }
        }
    }
}

private data class NoticeButtonColors(
    val foreground: Color,
    val background: Color,
    val border: Color,
)

/**
 * Button treatments in order — solid brand blue, ink outline,
 * blue outline, slate outline, deep outline — so no two adjacent
 * buttons ever share a colour. Solid fill is always the fixed
 * brand blue with white text, never the pale dark-mode primary.
 */
@Composable
private fun noticeButtonColors(index: Int): NoticeButtonColors =
    when (noticeButtonTreatment(index)) {
        NoticeButtonTreatment.SOLID_BLUE -> NoticeButtonColors(
            foreground = Color.White,
            background = StageBrandBlue,
            border = StageBrandBlue,
        )
        NoticeButtonTreatment.INK_OUTLINE -> NoticeButtonColors(
            foreground = MaterialTheme.colorScheme.onSurface,
            background = MaterialTheme.colorScheme.surface,
            border = MaterialTheme.colorScheme.onSurface,
        )
        NoticeButtonTreatment.BLUE_OUTLINE -> NoticeButtonColors(
            foreground = MaterialTheme.colorScheme.primary,
            background = MaterialTheme.colorScheme.surface,
            border = MaterialTheme.colorScheme.primary,
        )
        NoticeButtonTreatment.SLATE_OUTLINE -> NoticeButtonColors(
            foreground = MaterialTheme.colorScheme.onSurfaceVariant,
            background = MaterialTheme.colorScheme.surface,
            border = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        NoticeButtonTreatment.DEEP_OUTLINE -> NoticeButtonColors(
            foreground = MaterialTheme.colorScheme.tertiary,
            background = MaterialTheme.colorScheme.surface,
            border = MaterialTheme.colorScheme.tertiary,
        )
    }

@Composable
private fun NoticePopupButton(
    title: String,
    index: Int,
    enabled: Boolean = true,
    onClick: () -> Unit,
) {
    val colors = noticeButtonColors(index)
    Button(
        onClick = onClick,
        enabled = enabled,
        shape = RoundedCornerShape(12.dp),
        border = BorderStroke(1.dp, colors.border),
        colors = ButtonDefaults.buttonColors(
            containerColor = colors.background,
            contentColor = colors.foreground,
            disabledContainerColor = colors.background.copy(alpha = 0.45f),
            disabledContentColor = colors.foreground.copy(alpha = 0.6f),
        ),
        modifier = Modifier
            .fillMaxWidth()
            .height(52.dp),
    ) {
        Text(
            text = title,
            fontSize = 16.sp,
            fontWeight = FontWeight.SemiBold,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
        )
    }
}

/**
 * The Money Moved popup: the week's moves, each naming its amount
 * and from → to, then one button per rule setting that controls
 * future occurrences, then Dismiss. Closing with the X keeps the
 * banner; Dismiss hides the week for good. Changing a rule
 * applies going forward — it never undoes a move that already
 * happened, and the popup says so.
 */
@Composable
private fun MoneyMovePopup(
    group: MoneyMoveGroup,
    busy: Boolean,
    onAction: (MoneyMoveAction) -> Unit,
    onDismissGroup: () -> Unit,
    onClose: () -> Unit,
) {
    NoticeDialogShell(title = "Money Moved", onClose = onClose) {
        Text(
            text = group.popupTitle,
            fontSize = 17.sp,
            fontWeight = FontWeight.Bold,
            color = MaterialTheme.colorScheme.onSurface,
        )
        Spacer(Modifier.height(12.dp))
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(12.dp))
                .background(MaterialTheme.colorScheme.surface)
                .border(
                    1.dp,
                    MaterialTheme.colorScheme.outlineVariant,
                    RoundedCornerShape(12.dp),
                )
                .padding(horizontal = 16.dp, vertical = 6.dp),
        ) {
            group.notices.forEachIndexed { index, notice ->
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(vertical = 10.dp),
                ) {
                    Icon(
                        imageVector = Icons.Filled.Info,
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.primary,
                        modifier = Modifier
                            .padding(top = 2.dp)
                            .size(18.dp),
                    )
                    Spacer(Modifier.size(8.dp))
                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            text = notice.title,
                            fontSize = 15.sp,
                            fontWeight = FontWeight.SemiBold,
                            color = MaterialTheme.colorScheme.onSurface,
                        )
                        Text(
                            text = notice.sentence,
                            fontSize = 15.sp,
                            color = MaterialTheme.colorScheme.onSurface,
                        )
                        Text(
                            text = "${notice.fromName} → ${notice.toName}",
                            fontSize = 13.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    Spacer(Modifier.size(8.dp))
                    Text(
                        text = stageMoney(notice.amountCents),
                        fontSize = 15.sp,
                        fontWeight = FontWeight.SemiBold,
                        color = MaterialTheme.colorScheme.onSurface,
                    )
                }
                if (index < group.notices.size - 1) {
                    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                }
            }
        }
        Spacer(Modifier.height(12.dp))
        Text(
            text = "These moves already happened. Changing a setting " +
                "below applies from now on — it does not undo them.",
            fontSize = 13.sp,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Spacer(Modifier.height(16.dp))
        Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
            group.actions.forEachIndexed { index, action ->
                NoticePopupButton(
                    title = action.buttonTitle,
                    index = index,
                    enabled = !busy,
                ) { onAction(action) }
            }
            NoticePopupButton(
                title = "Dismiss",
                index = group.actions.size,
                enabled = !busy,
            ) { onDismissGroup() }
        }
    }
}

private enum class RefundPopupView { MAIN, CHOOSE, LINK }

/**
 * The unlinked-refund popup: what the refund is, what it is doing
 * to the week's numbers, and the three ways out — Link to
 * Purchase, Choose Where It Goes (Spending / Tzedaka / Extra
 * Spending / event fund / Pay Overspent (Past) when there is
 * debt), or Later (snooze a week; the Review card stays).
 * Buttons same size, adjacent colours always differ.
 */
@Composable
private fun UnlinkedRefundPopup(
    client: SupabaseClient,
    householdId: String,
    refund: Transaction,
    totalCount: Int,
    activeEventFunds: List<EventFund>,
    hasDebt: Boolean,
    busy: Boolean,
    error: String?,
    onLinkTo: (Transaction) -> Unit,
    onDecideDestination: (RefundDestinationOption) -> Unit,
    onLater: () -> Unit,
    onClose: () -> Unit,
) {
    var view by remember(refund.id) { mutableStateOf(RefundPopupView.MAIN) }
    var candidates by remember(refund.id) { mutableStateOf<List<Transaction>>(emptyList()) }
    var candidatesLoading by remember(refund.id) { mutableStateOf(false) }
    var candidatesError by remember(refund.id) { mutableStateOf<String?>(null) }
    var confirmPurchase by remember(refund.id) { mutableStateOf<Transaction?>(null) }

    LaunchedEffect(refund.id, view) {
        if (view != RefundPopupView.LINK) return@LaunchedEffect
        candidatesLoading = true
        candidatesError = null
        try {
            // Same-merchant candidates first (stem = first word);
            // fall back to any purchase of the same amount. The
            // candidate rules themselves are the server query's
            // (charge/fund/charity/expense, on/before the refund,
            // never Trash/reversed) — no unrelated bigger-purchase
            // fallback beyond the same-amount read.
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
            candidatesError = stageErrorMessage(e)
        } finally {
            candidatesLoading = false
        }
    }

    NoticeDialogShell(
        title = when (view) {
            RefundPopupView.MAIN -> "Refund Needs a Home"
            RefundPopupView.CHOOSE -> "Where Should It Go?"
            RefundPopupView.LINK -> "Link Refund"
        },
        onClose = onClose,
    ) {
        error?.let { text ->
            StageErrorBox(text) { }
            Spacer(Modifier.height(12.dp))
        }
        when (view) {
            RefundPopupView.MAIN -> {
                Row(
                    modifier = Modifier.fillMaxWidth(),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    Column(modifier = Modifier.weight(1f)) {
                        Text(
                            text = refund.merchant.ifBlank { "Refund" },
                            fontSize = 17.sp,
                            fontWeight = FontWeight.Bold,
                            color = MaterialTheme.colorScheme.onSurface,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                        Text(
                            text = formatNoticeDay(refund.date) +
                                if (refund.cardSuffix.isEmpty()) {
                                    ""
                                } else {
                                    " · ••${refund.cardSuffix}"
                                },
                            fontSize = 13.sp,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    Text(
                        text = "+${stageMoney(abs(refund.amountCents))}",
                        fontSize = 17.sp,
                        fontWeight = FontWeight.Bold,
                        color = MaterialTheme.colorScheme.primary,
                    )
                }
                Spacer(Modifier.height(12.dp))
                Text(
                    text = "This refund is not linked to a purchase, so " +
                        "it is covering this week's spending. Link it " +
                        "to the purchase it came from, or choose where " +
                        "the money goes — either way it stops quietly " +
                        "covering charges.",
                    fontSize = 15.sp,
                    color = MaterialTheme.colorScheme.onSurface,
                )
                if (totalCount > 1) {
                    Spacer(Modifier.height(8.dp))
                    Text(
                        text = "${totalCount - 1} more unlinked " +
                            "refund${if (totalCount - 1 == 1) "" else "s"} " +
                            "after this one — each gets its own turn " +
                            "here and in Review.",
                        fontSize = 13.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
                Spacer(Modifier.height(16.dp))
                Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    NoticePopupButton(
                        title = "Link to Purchase",
                        index = 0,
                        enabled = !busy,
                    ) { view = RefundPopupView.LINK }
                    NoticePopupButton(
                        title = "Choose Where It Goes",
                        index = 1,
                        enabled = !busy,
                    ) { view = RefundPopupView.CHOOSE }
                    NoticePopupButton(
                        title = "Later",
                        index = 2,
                        enabled = !busy,
                    ) { onLater() }
                }
                Spacer(Modifier.height(12.dp))
                Text(
                    text = "Later hides this for a week. The refund " +
                        "stays in Review until you link it or choose " +
                        "where it goes.",
                    fontSize = 13.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }

            RefundPopupView.CHOOSE -> {
                Text(
                    text = "Where should " +
                        "${stageMoney(abs(refund.amountCents))} go?",
                    fontSize = 15.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = MaterialTheme.colorScheme.onSurface,
                )
                Spacer(Modifier.height(4.dp))
                Text(
                    text = "This refund stays unlinked — pick where " +
                        "the money goes. You can change it later from " +
                        "Manage Refund.",
                    fontSize = 13.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Spacer(Modifier.height(16.dp))
                Column(verticalArrangement = Arrangement.spacedBy(12.dp)) {
                    refundDestinationOptions(activeEventFunds, hasDebt)
                        .forEachIndexed { index, option ->
                            NoticeChoiceRow(
                                title = option.label,
                                note = option.effectNote,
                                index = index,
                                enabled = !busy,
                            ) { onDecideDestination(option) }
                        }
                }
                Spacer(Modifier.height(8.dp))
                TextButton(
                    onClick = { view = RefundPopupView.MAIN },
                    enabled = !busy,
                ) {
                    Text(
                        text = "‹ Back",
                        fontWeight = FontWeight.SemiBold,
                        color = MaterialTheme.colorScheme.primary,
                    )
                }
            }

            RefundPopupView.LINK -> {
                Text(
                    text = "${refund.merchant.ifBlank { "Refund" }} · " +
                        "+${stageMoney(abs(refund.amountCents))} · " +
                        formatNoticeDay(refund.date),
                    fontSize = 13.sp,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Spacer(Modifier.height(12.dp))
                when {
                    candidatesLoading -> Box(
                        modifier = Modifier
                            .fillMaxWidth()
                            .padding(vertical = 16.dp),
                        contentAlignment = Alignment.Center,
                    ) {
                        CircularProgressIndicator(color = StageBrandBlue)
                    }
                    candidatesError != null -> Text(
                        text = candidatesError!!,
                        fontSize = 15.sp,
                        color = MaterialTheme.colorScheme.error,
                    )
                    candidates.isEmpty() -> Text(
                        text = "No matching purchase found. You can " +
                            "choose where this refund goes instead, " +
                            "or leave it in Review.",
                        fontSize = 15.sp,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                    else -> Column(
                        verticalArrangement = Arrangement.spacedBy(12.dp),
                    ) {
                        candidates.take(10).forEachIndexed { index, purchase ->
                            NoticeChoiceRow(
                                title = purchase.merchant.ifBlank { "Purchase" },
                                note = "${stageMoney(purchase.amountCents)} · " +
                                    formatNoticeDay(purchase.date) +
                                    if (purchase.cardSuffix.isEmpty()) {
                                        ""
                                    } else {
                                        " · ••${purchase.cardSuffix}"
                                    },
                                trailing = "Link",
                                index = index,
                                enabled = !busy,
                            ) { confirmPurchase = purchase }
                        }
                    }
                }
                Spacer(Modifier.height(8.dp))
                TextButton(
                    onClick = { view = RefundPopupView.MAIN },
                    enabled = !busy,
                ) {
                    Text(
                        text = "‹ Back",
                        fontWeight = FontWeight.SemiBold,
                        color = MaterialTheme.colorScheme.primary,
                    )
                }
            }
        }
    }

    confirmPurchase?.let { purchase ->
        NoticeDialogShell(
            title = "Link Refund",
            onClose = { confirmPurchase = null },
        ) {
            Text(
                text = "Link this +${stageMoney(abs(refund.amountCents))} " +
                    "refund from ${refund.merchant.ifBlank { "this merchant" }} " +
                    "to ${purchase.merchant.ifBlank { "this purchase" }} " +
                    "${stageMoney(purchase.amountCents)}?",
                fontSize = 15.sp,
                color = MaterialTheme.colorScheme.onSurface,
            )
            Spacer(Modifier.height(16.dp))
            NoticePopupButton(
                title = "Link Refund",
                index = 0,
                enabled = !busy,
            ) {
                confirmPurchase = null
                onLinkTo(purchase)
            }
            Spacer(Modifier.height(12.dp))
            NoticePopupButton(
                title = "Cancel",
                index = 1,
                enabled = !busy,
            ) { confirmPurchase = null }
        }
    }
}

/**
 * A picker row (destination or link candidate): label + plain
 * note, coloured by the same adjacent-differ sequence as the
 * popup buttons so neighbouring choices never share a colour.
 */
@Composable
private fun NoticeChoiceRow(
    title: String,
    note: String,
    index: Int,
    enabled: Boolean = true,
    trailing: String? = null,
    onClick: () -> Unit,
) {
    val colors = noticeButtonColors(index)
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(12.dp))
            .background(
                if (enabled) colors.background else colors.background.copy(alpha = 0.45f),
            )
            .border(1.dp, colors.border, RoundedCornerShape(12.dp))
            .clickable(enabled = enabled) { onClick() }
            .padding(horizontal = 16.dp, vertical = 12.dp),
        verticalAlignment = Alignment.CenterVertically,
    ) {
        Column(modifier = Modifier.weight(1f)) {
            Text(
                text = title,
                fontSize = 16.sp,
                fontWeight = FontWeight.SemiBold,
                color = colors.foreground,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
            Text(
                text = note,
                fontSize = 13.sp,
                color = colors.foreground.copy(alpha = 0.75f),
            )
        }
        if (trailing != null) {
            Spacer(Modifier.size(8.dp))
            Text(
                text = trailing,
                fontSize = 14.sp,
                fontWeight = FontWeight.SemiBold,
                color = colors.foreground,
            )
        }
    }
}
