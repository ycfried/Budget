package com.getstag.app.ui

import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.isSystemInDarkTheme
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.AccountBalanceWallet
import androidx.compose.material.icons.filled.FactCheck
import androidx.compose.material.icons.filled.Home
import androidx.compose.material.icons.filled.List
import androidx.compose.material.icons.filled.Logout
import androidx.compose.material.icons.filled.Person
import androidx.compose.material.icons.filled.Settings
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.NavigationBar
import androidx.compose.material3.NavigationBarItem
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.OutlinedTextFieldDefaults
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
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
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.VisualTransformation
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.getstag.app.data.HouseholdMembership
import com.getstag.app.data.StageException
import com.getstag.app.data.SupabaseClient
import com.getstag.app.ui.notices.NoticeDeepLink
import com.getstag.app.ui.theme.StageBrandBlue
import com.getstag.app.ui.theme.StageInk
import com.getstag.app.ui.tour.WalkthroughOffer
import com.getstag.app.ui.tour.WalkthroughOverlay
import com.getstag.app.ui.tour.WalkthroughSettingsCard
import com.getstag.app.ui.tour.TourProgress
import com.getstag.app.ui.tour.rememberWalkthrough
import java.text.NumberFormat
import java.util.Locale
import kotlinx.coroutines.launch

// ---------------------------------------------------------------------------
// Shared controls (part 1). Solid fills are always the fixed brand blue
// #2F6BFF with white text — never the pale dark-mode primary — and no
// button is pill-shaped: every control uses a 12dp corner radius.
// ---------------------------------------------------------------------------

internal val StageCornerShape = RoundedCornerShape(12.dp)

/** Primary action: brand-blue solid fill, white text, 52dp tall. */
@Composable
internal fun StagePrimaryButton(
    text: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    busy: Boolean = false,
) {
    Button(
        onClick = onClick,
        enabled = enabled && !busy,
        shape = StageCornerShape,
        colors = ButtonDefaults.buttonColors(
            containerColor = StageBrandBlue,
            contentColor = Color.White,
            disabledContainerColor = StageBrandBlue.copy(alpha = 0.45f),
            disabledContentColor = Color.White,
        ),
        contentPadding = PaddingValues(horizontal = 18.dp, vertical = 14.dp),
        modifier = modifier
            .fillMaxWidth()
            .height(52.dp),
    ) {
        if (busy) {
            CircularProgressIndicator(
                color = Color.White,
                strokeWidth = 2.dp,
                modifier = Modifier.size(20.dp),
            )
            Spacer(Modifier.size(10.dp))
        }
        Text(text, fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
    }
}

/** Secondary action: blue outline on surface, visually distinct from primary. */
@Composable
internal fun StageOutlineButton(
    text: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
) {
    OutlinedButton(
        onClick = onClick,
        enabled = enabled,
        shape = StageCornerShape,
        colors = ButtonDefaults.outlinedButtonColors(
            contentColor = MaterialTheme.colorScheme.primary,
        ),
        contentPadding = PaddingValues(horizontal = 18.dp, vertical = 14.dp),
        modifier = modifier
            .fillMaxWidth()
            .height(52.dp),
    ) {
        Text(text, fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
    }
}

/** Destructive action: solid red fill, white text. */
@Composable
internal fun StageDangerButton(
    text: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
    busy: Boolean = false,
) {
    Button(
        onClick = onClick,
        enabled = enabled && !busy,
        shape = StageCornerShape,
        colors = ButtonDefaults.buttonColors(
            containerColor = Color(0xFFDC2626),
            contentColor = Color.White,
            disabledContainerColor = Color(0xFFDC2626).copy(alpha = 0.45f),
            disabledContentColor = Color.White,
        ),
        contentPadding = PaddingValues(horizontal = 18.dp, vertical = 14.dp),
        modifier = modifier
            .fillMaxWidth()
            .height(52.dp),
    ) {
        if (busy) {
            CircularProgressIndicator(
                color = Color.White,
                strokeWidth = 2.dp,
                modifier = Modifier.size(20.dp),
            )
            Spacer(Modifier.size(10.dp))
        }
        Text(text, fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
    }
}

/** Sign Out treatment: soft-red fill, red text — distinct from Delete. */
@Composable
internal fun StageSignOutButton(
    text: String,
    onClick: () -> Unit,
    modifier: Modifier = Modifier,
    enabled: Boolean = true,
) {
    val dark = isSystemInDarkTheme()
    Button(
        onClick = onClick,
        enabled = enabled,
        shape = StageCornerShape,
        colors = ButtonDefaults.buttonColors(
            containerColor = if (dark) Color(0xFF450A0A) else Color(0xFFFEF2F2),
            contentColor = if (dark) Color(0xFFF87171) else Color(0xFFDC2626),
        ),
        contentPadding = PaddingValues(horizontal = 18.dp, vertical = 14.dp),
        modifier = modifier
            .fillMaxWidth()
            .height(52.dp),
    ) {
        Text(text, fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
    }
}

/**
 * Labelled form field. Typed ink is explicit — white in dark mode,
 * brand ink in light mode — so password text can never render black
 * on a dark field (the Dec 30, 2026 device bug).
 */
@Composable
internal fun StageFormField(
    label: String,
    value: String,
    onValueChange: (String) -> Unit,
    modifier: Modifier = Modifier,
    placeholder: String = label,
    keyboardOptions: KeyboardOptions = KeyboardOptions.Default,
    visualTransformation: VisualTransformation = VisualTransformation.None,
    trailingIcon: @Composable (() -> Unit)? = null,
    enabled: Boolean = true,
    singleLine: Boolean = true,
) {
    val ink = if (isSystemInDarkTheme()) Color.White else StageInk
    Column(modifier = modifier.fillMaxWidth()) {
        Text(
            text = label,
            fontSize = 14.sp,
            fontWeight = FontWeight.Bold,
            color = MaterialTheme.colorScheme.onSurface,
        )
        Spacer(Modifier.height(6.dp))
        OutlinedTextField(
            value = value,
            onValueChange = onValueChange,
            placeholder = {
                Text(placeholder, color = MaterialTheme.colorScheme.onSurfaceVariant)
            },
            singleLine = singleLine,
            enabled = enabled,
            keyboardOptions = keyboardOptions,
            visualTransformation = visualTransformation,
            trailingIcon = trailingIcon,
            shape = StageCornerShape,
            colors = OutlinedTextFieldDefaults.colors(
                focusedTextColor = ink,
                unfocusedTextColor = ink,
                disabledTextColor = ink.copy(alpha = 0.6f),
                cursorColor = MaterialTheme.colorScheme.primary,
                focusedBorderColor = MaterialTheme.colorScheme.primary,
                unfocusedBorderColor = MaterialTheme.colorScheme.outline,
                focusedContainerColor = MaterialTheme.colorScheme.surface,
                unfocusedContainerColor = MaterialTheme.colorScheme.surface,
                disabledContainerColor = MaterialTheme.colorScheme.surface,
            ),
            modifier = Modifier.fillMaxWidth(),
        )
    }
}

/**
 * Two-option segmented control (Sign In | Create Account,
 * Create Household | Join Household). The selected segment is the
 * brand-blue solid fill with white text; the unselected segment is a
 * plain surface — the two options are tellable apart by colour alone.
 */
@Composable
internal fun StageSegmentedTabs(
    options: List<String>,
    selectedIndex: Int,
    onSelect: (Int) -> Unit,
    modifier: Modifier = Modifier,
) {
    Row(
        modifier = modifier
            .fillMaxWidth()
            .clip(StageCornerShape)
            .background(MaterialTheme.colorScheme.surfaceVariant)
            .border(1.dp, MaterialTheme.colorScheme.outline, StageCornerShape)
            .padding(4.dp),
        horizontalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        options.forEachIndexed { index, label ->
            val selected = index == selectedIndex
            Box(
                modifier = Modifier
                    .weight(1f)
                    .height(44.dp)
                    .clip(RoundedCornerShape(9.dp))
                    .background(if (selected) StageBrandBlue else Color.Transparent)
                    .clickable { onSelect(index) },
                contentAlignment = Alignment.Center,
            ) {
                Text(
                    text = label,
                    fontSize = 15.sp,
                    fontWeight = FontWeight.SemiBold,
                    color = if (selected) {
                        Color.White
                    } else {
                        MaterialTheme.colorScheme.onSurfaceVariant
                    },
                    textAlign = TextAlign.Center,
                    modifier = Modifier.padding(horizontal = 6.dp),
                )
            }
        }
    }
}

/** Red error box; tapping dismisses it. */
@Composable
internal fun StageErrorBox(message: String, onDismiss: () -> Unit) {
    Box(
        modifier = Modifier
            .fillMaxWidth()
            .clip(StageCornerShape)
            .background(MaterialTheme.colorScheme.errorContainer)
            .clickable { onDismiss() }
            .padding(horizontal = 14.dp, vertical = 12.dp),
    ) {
        Text(
            text = message,
            fontSize = 14.sp,
            color = MaterialTheme.colorScheme.onErrorContainer,
        )
    }
}

/** Neutral info box (confirmations, sync results). */
@Composable
internal fun StageInfoBox(message: String, onDismiss: (() -> Unit)? = null) {
    Box(
        modifier = Modifier
            .fillMaxWidth()
            .clip(StageCornerShape)
            .background(MaterialTheme.colorScheme.primaryContainer)
            .then(if (onDismiss != null) Modifier.clickable { onDismiss() } else Modifier)
            .padding(horizontal = 14.dp, vertical = 12.dp),
    ) {
        Text(
            text = message,
            fontSize = 14.sp,
            color = MaterialTheme.colorScheme.onPrimaryContainer,
        )
    }
}

/** White/dark card with the app border and 16dp corners. */
@Composable
internal fun StageCard(
    modifier: Modifier = Modifier,
    content: @Composable () -> Unit,
) {
    Surface(
        modifier = modifier.fillMaxWidth(),
        shape = RoundedCornerShape(16.dp),
        color = MaterialTheme.colorScheme.surface,
        border = androidx.compose.foundation.BorderStroke(
            1.dp,
            MaterialTheme.colorScheme.outlineVariant,
        ),
    ) {
        Column(modifier = Modifier.padding(20.dp)) { content() }
    }
}

/** "$1,234.56"; negative "-$1,234.56". Integer cents in, never a float. */
internal fun stageMoney(cents: Int): String {
    val format = NumberFormat.getCurrencyInstance(Locale.US)
    return format.format(cents / 100.0)
}

/** Display-safe text for any failure — never a raw exception string. */
internal fun stageErrorMessage(error: Throwable): String =
    StageException.displayMessageFor(error)

// ---------------------------------------------------------------------------
// App shell: auth gate -> membership routing -> tabs / pages.
// ---------------------------------------------------------------------------

private enum class StagePage { Home, Transactions, Funds, Review, Settings }

private sealed interface MembershipState {
    data object Loading : MembershipState
    data class Failed(val message: String) : MembershipState
    data object None : MembershipState
    data class Member(val householdId: String, val role: String) : MembershipState
}

@Composable
fun StageApp(demoTourStep: Int? = null) {
    if (demoTourStep != null) {
        // Screenshot/demo mode (debug only, gated in MainActivity):
        // seeded walkthrough, no account, no network.
        var progress by remember {
            mutableStateOf(TourProgress(active = true, stepIndex = demoTourStep))
        }
        if (progress.active) {
            WalkthroughOverlay(
                progress = progress,
                onNext = { progress = progress.next() },
                onBack = { progress = progress.back() },
                onSkip = { progress = progress.end() },
            )
            return
        }
    }
    val context = LocalContext.current
    val client = remember { SupabaseClient(context.applicationContext) }
    val session by client.sessionState.collectAsState()
    val scope = rememberCoroutineScope()

    if (session == null) {
        AuthScreens(client = client)
        return
    }

    val userId = session!!.user.id
    var membership by remember(userId) {
        mutableStateOf<MembershipState>(MembershipState.Loading)
    }
    var reloadTick by remember(userId) { mutableIntStateOf(0) }

    LaunchedEffect(userId, reloadTick) {
        // Keep the current screen on a reload; only the first load
        // (or a load after an error) shows the loading state.
        if (membership !is MembershipState.Member) {
            membership = MembershipState.Loading
        }
        try {
            val row: HouseholdMembership? = client.postgrest.loadMembership(userId)
            membership = if (row == null) {
                MembershipState.None
            } else {
                MembershipState.Member(row.householdId, row.role)
            }
        } catch (e: StageException.SessionExpired) {
            // Dead session: clear it and fall back to sign-in.
            client.signOut()
        } catch (e: Exception) {
            // A failed membership read is an error state with Retry —
            // never silently "no household" (the user may already
            // belong to one whose read just failed).
            if (membership !is MembershipState.Member) {
                membership = MembershipState.Failed(stageErrorMessage(e))
            }
        }
    }

    when (val state = membership) {
        MembershipState.Loading -> Box(
            modifier = Modifier.fillMaxSize(),
            contentAlignment = Alignment.Center,
        ) {
            CircularProgressIndicator(color = MaterialTheme.colorScheme.primary)
        }

        is MembershipState.Failed -> Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(24.dp),
            verticalArrangement = Arrangement.Center,
        ) {
            Text(
                text = "Your Household",
                fontSize = 22.sp,
                fontWeight = FontWeight.Bold,
                color = MaterialTheme.colorScheme.onBackground,
            )
            Spacer(Modifier.height(12.dp))
            StageErrorBox(state.message) { }
            Spacer(Modifier.height(16.dp))
            StagePrimaryButton(text = "Try Again", onClick = { reloadTick++ })
            Spacer(Modifier.height(12.dp))
            StageSignOutButton(
                text = "Sign Out",
                onClick = { scope.launch { client.signOut() } },
            )
        }

        MembershipState.None -> HouseholdScreen(
            client = client,
            onHouseholdReady = { householdId, role ->
                membership = MembershipState.Member(householdId, role)
            },
        )

        is MembershipState.Member -> MemberShell(
            client = client,
            householdId = state.householdId,
        )
    }
}

@Composable
private fun MemberShell(client: SupabaseClient, householdId: String) {
    // Walkthrough (seeded demo): first-run offer once the household
    // is set, Replay + off switch in Settings. See ui/tour/.
    val walkthrough = rememberWalkthrough(householdId)
    var page by remember(householdId) { mutableStateOf(StagePage.Home) }
    // Banner deep-link focus: the exact transaction to open +
    // highlight, or the exact fund card to scroll to + highlight.
    // The destination screen consumes it once, so a later manual
    // tab tap never reopens a stale target.
    var focusedTransactionId by remember(householdId) {
        mutableStateOf<String?>(null)
    }
    var focusedFundKey by remember(householdId) {
        mutableStateOf<String?>(null)
    }
    fun openDeepLink(link: NoticeDeepLink) {
        when (link) {
            is NoticeDeepLink.Transaction -> {
                focusedFundKey = null
                focusedTransactionId = link.transactionId
                page = StagePage.Transactions
            }
            is NoticeDeepLink.Fund -> {
                focusedTransactionId = null
                focusedFundKey = link.target.key
                page = StagePage.Funds
            }
        }
    }
    fun openPageManually(target: StagePage) {
        focusedTransactionId = null
        focusedFundKey = null
        page = target
    }
    var profileOpen by remember { mutableStateOf(false) }
    val scope = rememberCoroutineScope()
    val user = client.currentUser
    val displayName = user?.displayName?.trim()?.takeIf { it.isNotEmpty() }
    val initials = (displayName ?: user?.email ?: "?")
        .split(' ', '@')
        .filter { it.isNotEmpty() }
        .take(2)
        .joinToString("") { it.first().uppercase() }
        .ifEmpty { "?" }

    val title = when (page) {
        StagePage.Home -> "S.T.A.G.E."
        StagePage.Transactions -> "Transactions"
        StagePage.Funds -> "Funds"
        StagePage.Review -> "Review"
        StagePage.Settings -> "Settings"
    }
    val isTab = page == StagePage.Home ||
        page == StagePage.Transactions ||
        page == StagePage.Funds

    Box(modifier = Modifier.fillMaxSize()) {
    Scaffold(
        topBar = {
            Surface(color = MaterialTheme.colorScheme.background) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 8.dp, vertical = 6.dp),
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    if (!isTab) {
                        IconButton(onClick = { page = StagePage.Home }) {
                            Icon(
                                imageVector = Icons.AutoMirrored.Filled.ArrowBack,
                                contentDescription = "Back",
                                tint = MaterialTheme.colorScheme.onBackground,
                            )
                        }
                    } else {
                        Spacer(Modifier.size(12.dp))
                    }
                    Text(
                        text = title,
                        fontSize = 20.sp,
                        fontWeight = FontWeight.Bold,
                        color = if (page == StagePage.Home) {
                            MaterialTheme.colorScheme.primary
                        } else {
                            MaterialTheme.colorScheme.onBackground
                        },
                        modifier = Modifier.weight(1f),
                    )
                    Box {
                        Box(
                            modifier = Modifier
                                .size(40.dp)
                                .clip(RoundedCornerShape(12.dp))
                                .background(StageBrandBlue)
                                .clickable { profileOpen = true },
                            contentAlignment = Alignment.Center,
                        ) {
                            if (initials == "?") {
                                Icon(
                                    imageVector = Icons.Filled.Person,
                                    contentDescription = "Profile",
                                    tint = Color.White,
                                )
                            } else {
                                Text(
                                    text = initials,
                                    color = Color.White,
                                    fontSize = 15.sp,
                                    fontWeight = FontWeight.Bold,
                                )
                            }
                        }
                        DropdownMenu(
                            expanded = profileOpen,
                            onDismissRequest = { profileOpen = false },
                            modifier = Modifier.widthIn(min = 220.dp),
                        ) {
                            Column(
                                modifier = Modifier.padding(
                                    horizontal = 16.dp,
                                    vertical = 10.dp,
                                ),
                            ) {
                                if (displayName != null) {
                                    Text(
                                        text = displayName,
                                        fontSize = 15.sp,
                                        fontWeight = FontWeight.SemiBold,
                                        color = MaterialTheme.colorScheme.onSurface,
                                    )
                                }
                                user?.email?.let { email ->
                                    Text(
                                        text = email,
                                        fontSize = 13.sp,
                                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                                    )
                                }
                            }
                            HorizontalDivider()
                            DropdownMenuItem(
                                text = { Text("Review") },
                                leadingIcon = {
                                    Icon(Icons.Filled.FactCheck, contentDescription = null)
                                },
                                onClick = {
                                    profileOpen = false
                                    page = StagePage.Review
                                },
                            )
                            DropdownMenuItem(
                                text = { Text("Settings") },
                                leadingIcon = {
                                    Icon(Icons.Filled.Settings, contentDescription = null)
                                },
                                onClick = {
                                    profileOpen = false
                                    page = StagePage.Settings
                                },
                            )
                            HorizontalDivider()
                            DropdownMenuItem(
                                text = {
                                    Text(
                                        "Sign Out",
                                        color = MaterialTheme.colorScheme.error,
                                        fontWeight = FontWeight.SemiBold,
                                    )
                                },
                                leadingIcon = {
                                    Icon(
                                        Icons.Filled.Logout,
                                        contentDescription = null,
                                        tint = MaterialTheme.colorScheme.error,
                                    )
                                },
                                onClick = {
                                    profileOpen = false
                                    scope.launch { client.signOut() }
                                },
                            )
                        }
                    }
                }
            }
        },
        bottomBar = {
            NavigationBar(containerColor = MaterialTheme.colorScheme.surface) {
                StageTabItem(
                    label = "Home",
                    icon = Icons.Filled.Home,
                    selected = page == StagePage.Home,
                    onClick = { openPageManually(StagePage.Home) },
                )
                StageTabItem(
                    label = "Transactions",
                    icon = Icons.Filled.List,
                    selected = page == StagePage.Transactions,
                    onClick = { openPageManually(StagePage.Transactions) },
                )
                StageTabItem(
                    label = "Funds",
                    icon = Icons.Filled.AccountBalanceWallet,
                    selected = page == StagePage.Funds,
                    onClick = { openPageManually(StagePage.Funds) },
                )
            }
        },
    ) { padding ->
        Box(
            modifier = Modifier
                .fillMaxSize()
                .padding(padding),
        ) {
            when (page) {
                StagePage.Home -> HomeScreen(
                    client = client,
                    householdId = householdId,
                    onOpenTransactions = { page = StagePage.Transactions },
                    onOpenFunds = { page = StagePage.Funds },
                    onOpenReview = { page = StagePage.Review },
                    onDeepLink = { link -> openDeepLink(link) },
                )
                StagePage.Transactions -> TransactionsScreen(
                    client = client,
                    householdId = householdId,
                    focusedTransactionId = focusedTransactionId,
                    onFocusedTransactionConsumed = {
                        focusedTransactionId = null
                    },
                )
                StagePage.Funds -> FundsScreen(
                    client = client,
                    householdId = householdId,
                    focusedFundKey = focusedFundKey,
                    onFocusedFundConsumed = { focusedFundKey = null },
                )
                StagePage.Review -> ReviewScreen(
                    client = client,
                    householdId = householdId,
                )
                StagePage.Settings -> Column(modifier = Modifier.fillMaxSize()) {
                    Box(modifier = Modifier.weight(1f)) {
                        SettingsScreen(
                            client = client,
                            householdId = householdId,
                            onSignOut = { scope.launch { client.signOut() } },
                        )
                    }
                    Box(modifier = Modifier.padding(horizontal = 16.dp, vertical = 12.dp)) {
                        WalkthroughSettingsCard(
                            enabled = walkthrough.enabled,
                            onEnabledChange = { walkthrough.setEnabled(it) },
                            onReplay = { walkthrough.replay() },
                        )
                    }
                }
            }
        }
    }
    // Full-screen above the shell (tabs included): the demo is not
    // tappable, only Back / Skip tour / Next respond.
    if (walkthrough.progress.active) {
        WalkthroughOverlay(
            progress = walkthrough.progress,
            onNext = { walkthrough.next() },
            onBack = { walkthrough.back() },
            onSkip = { walkthrough.skip() },
        )
    } else if (walkthrough.offerVisible) {
        WalkthroughOffer(
            onStart = { walkthrough.start() },
            onNotNow = { walkthrough.dismissOffer() },
        )
    }
    }
}

@Composable
private fun androidx.compose.foundation.layout.RowScope.StageTabItem(
    label: String,
    icon: ImageVector,
    selected: Boolean,
    onClick: () -> Unit,
) {
    NavigationBarItem(
        selected = selected,
        onClick = onClick,
        icon = { Icon(icon, contentDescription = label) },
        label = { Text(label, fontSize = 12.sp) },
    )
}
