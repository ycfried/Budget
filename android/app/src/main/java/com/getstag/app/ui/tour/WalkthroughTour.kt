package com.getstag.app.ui.tour

import android.content.Context
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.LinearProgressIndicator
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.getstag.app.ui.FundsScreen
import com.getstag.app.ui.HomeScreen
import com.getstag.app.ui.ReviewScreen
import com.getstag.app.ui.SettingsScreen
import com.getstag.app.ui.StageCard
import com.getstag.app.ui.TransactionsScreen
import com.getstag.app.ui.StageOutlineButton
import com.getstag.app.ui.StagePrimaryButton
import com.getstag.app.ui.theme.StageBrandBlue

// The walkthrough UI. It renders the REAL screens
// (Home/Transactions/Review/Funds/Settings) unchanged, running on
// the in-memory demo transport (DemoTransport), so the tour can
// never depict a screen or control Android does not have, and the
// real household is never read or touched. The demo is NOT
// tappable: every pointer event over it is consumed — only
// Back / Skip tour / Next (or Done) respond.

/** Live walkthrough state for the shell, backed by SharedPreferences. */
class WalkthroughHandle internal constructor(
    private val prefs: android.content.SharedPreferences,
    private val householdId: String,
) {
    var progress by mutableStateOf(TourProgress())
        internal set
    var offerVisible by mutableStateOf(false)
        internal set
    var enabled by mutableStateOf(true)
        internal set

    private fun markSeen() {
        prefs.edit().putBoolean(WalkthroughPrefs.seenKey(householdId), true).apply()
    }

    fun start() {
        offerVisible = false
        progress = progress.start()
    }

    /** Replay from Settings: always runs, seen flag or not. */
    fun replay() = start()

    fun next() {
        val wasActive = progress.active
        progress = progress.next()
        if (wasActive && !progress.active) markSeen()
    }

    fun back() {
        progress = progress.back()
    }

    fun skip() {
        progress = progress.end()
        markSeen()
    }

    /** "Not now" on the first-run offer: do not offer again. */
    fun dismissOffer() {
        offerVisible = false
        markSeen()
    }

    /** Off switch: suppresses the automatic first-run offer only. */
    fun setEnabled(value: Boolean) {
        enabled = value
        prefs.edit().putBoolean(WalkthroughPrefs.KEY_ENABLED, value).apply()
        if (!value) offerVisible = false
    }
}

/**
 * Remember the walkthrough for a household: first-run offer state,
 * the off switch, and tour progress. Call only once the household
 * is set (the member shell), as on iOS.
 */
@Composable
fun rememberWalkthrough(householdId: String): WalkthroughHandle {
    val context = LocalContext.current
    // Keep progress across rotation / process recreation.
    var savedIndex by rememberSaveable(householdId) { mutableStateOf(0) }
    var savedActive by rememberSaveable(householdId) { mutableStateOf(false) }
    val handle = remember(householdId) {
        val prefs = context.applicationContext.getSharedPreferences(
            WalkthroughPrefs.PREFS_NAME,
            Context.MODE_PRIVATE,
        )
        WalkthroughHandle(prefs, householdId).apply {
            enabled = prefs.getBoolean(WalkthroughPrefs.KEY_ENABLED, true)
            offerVisible = WalkthroughPrefs.shouldOfferFirstRun(
                enabled = enabled,
                seen = prefs.getBoolean(WalkthroughPrefs.seenKey(householdId), false),
            )
            if (savedActive) {
                progress = TourProgress(active = true, stepIndex = savedIndex)
                offerVisible = false
            }
        }
    }
    LaunchedEffect(handle.progress) {
        savedIndex = handle.progress.stepIndex
        savedActive = handle.progress.active
    }
    return handle
}

/** First-run offer: a full-size popup, Start vs Not now. */
@Composable
fun WalkthroughOffer(onStart: () -> Unit, onNotNow: () -> Unit) {
    Surface(
        modifier = Modifier.fillMaxSize(),
        color = MaterialTheme.colorScheme.background,
    ) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .statusBarsPadding()
                .navigationBarsPadding()
                .padding(24.dp),
            verticalArrangement = Arrangement.Center,
        ) {
            Text(
                text = "Welcome to STAGE",
                fontSize = 26.sp,
                fontWeight = FontWeight.Bold,
                color = MaterialTheme.colorScheme.onBackground,
            )
            Spacer(Modifier.height(12.dp))
            Text(
                text = "Take a quick tour in a demo household with sample " +
                    "numbers, so you can see everything. Your own account " +
                    "is untouched, and you can skip at any point.",
                fontSize = 16.sp,
                color = MaterialTheme.colorScheme.onBackground,
            )
            Spacer(Modifier.height(24.dp))
            // Two options, two colours: solid brand blue vs outline.
            StagePrimaryButton(text = "Start Tutorial", onClick = onStart)
            Spacer(Modifier.height(12.dp))
            StageOutlineButton(text = "Not Now", onClick = onNotNow)
            Spacer(Modifier.height(16.dp))
            Text(
                text = "You can replay it any time from Settings, under App Walkthrough.",
                fontSize = 14.sp,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}

/**
 * Settings card: the off switch plus Replay Tutorial. Rendered by
 * the shell under the Settings page (SettingsScreen itself is not
 * modified); it can move into that screen unchanged later.
 */
@Composable
fun WalkthroughSettingsCard(
    enabled: Boolean,
    onEnabledChange: (Boolean) -> Unit,
    onReplay: () -> Unit,
) {
    StageCard {
        Text(
            text = "App Walkthrough",
            fontSize = 17.sp,
            fontWeight = FontWeight.Bold,
            color = MaterialTheme.colorScheme.onSurface,
        )
        Spacer(Modifier.height(6.dp))
        Text(
            text = "The tutorial runs in a demo household. Your own " +
                "account is untouched.",
            fontSize = 14.sp,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Spacer(Modifier.height(12.dp))
        Row(
            modifier = Modifier.fillMaxWidth(),
            verticalAlignment = Alignment.CenterVertically,
        ) {
            Text(
                text = "Offer on first open",
                fontSize = 15.sp,
                color = MaterialTheme.colorScheme.onSurface,
                modifier = Modifier.weight(1f),
            )
            Switch(checked = enabled, onCheckedChange = onEnabledChange)
        }
        Spacer(Modifier.height(12.dp))
        StagePrimaryButton(text = "Replay Tutorial", onClick = onReplay)
    }
}

/** The tour itself: the real screen for the step + the step card. */
@Composable
fun WalkthroughOverlay(
    progress: TourProgress,
    onNext: () -> Unit,
    onBack: () -> Unit,
    onSkip: () -> Unit,
) {
    val step = progress.currentStep
    // One demo client for the whole tour: screens load instantly
    // from the in-memory transport and keep their state per page.
    val demo = remember { demoClient() }
    Surface(
        modifier = Modifier.fillMaxSize(),
        color = MaterialTheme.colorScheme.background,
    ) {
        Column(
            modifier = Modifier
                .fillMaxSize()
                .statusBarsPadding()
                .navigationBarsPadding(),
        ) {
            // Demo area: not tappable. All pointer events are
            // consumed here so nothing on the real screen can fire.
            Box(
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth()
                    .pointerInput(Unit) {
                        awaitPointerEventScope {
                            while (true) {
                                awaitPointerEvent().changes.forEach { it.consume() }
                            }
                        }
                    },
            ) {
                when (step.page) {
                    TourPage.Home -> HomeScreen(
                        client = demo,
                        householdId = DemoHouseholdIds.HOUSEHOLD_ID,
                    )
                    TourPage.Transactions -> TransactionsScreen(
                        client = demo,
                        householdId = DemoHouseholdIds.HOUSEHOLD_ID,
                    )
                    TourPage.Review -> ReviewScreen(
                        client = demo,
                        householdId = DemoHouseholdIds.HOUSEHOLD_ID,
                    )
                    TourPage.Funds -> FundsScreen(
                        client = demo,
                        householdId = DemoHouseholdIds.HOUSEHOLD_ID,
                    )
                    TourPage.Settings -> SettingsScreen(
                        client = demo,
                        householdId = DemoHouseholdIds.HOUSEHOLD_ID,
                        onSignOut = {},
                    )
                }
            }
            TourStepCard(progress, onNext, onBack, onSkip)
        }
    }
}

@Composable
private fun TourStepCard(
    progress: TourProgress,
    onNext: () -> Unit,
    onBack: () -> Unit,
    onSkip: () -> Unit,
) {
    val step = progress.currentStep
    Surface(
        modifier = Modifier.fillMaxWidth(),
        color = MaterialTheme.colorScheme.surface,
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
        shadowElevation = 8.dp,
    ) {
        Column(modifier = Modifier.padding(20.dp)) {
            LinearProgressIndicator(
                progress = { progress.stepNumber.toFloat() / progress.stepCount },
                color = StageBrandBlue,
                trackColor = MaterialTheme.colorScheme.surfaceVariant,
                modifier = Modifier.fillMaxWidth(),
            )
            Spacer(Modifier.height(10.dp))
            Text(
                text = "Step ${progress.stepNumber} of ${progress.stepCount}",
                fontSize = 13.sp,
                fontWeight = FontWeight.SemiBold,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            Spacer(Modifier.height(4.dp))
            Text(
                text = step.title,
                fontSize = 20.sp,
                fontWeight = FontWeight.Bold,
                color = MaterialTheme.colorScheme.onSurface,
            )
            Spacer(Modifier.height(6.dp))
            Text(
                text = step.line,
                fontSize = 16.sp,
                color = MaterialTheme.colorScheme.onSurface,
            )
            Spacer(Modifier.height(16.dp))
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                // Three options, three treatments: plain text,
                // blue outline, solid brand blue.
                TextButton(onClick = onSkip) {
                    Text(
                        text = "Skip tour",
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        fontWeight = FontWeight.SemiBold,
                    )
                }
                Box(modifier = Modifier.weight(1f)) {
                    StageOutlineButton(
                        text = "Back",
                        onClick = onBack,
                        enabled = !progress.isFirst,
                    )
                }
                Box(modifier = Modifier.weight(1f)) {
                    StagePrimaryButton(text = progress.nextLabel, onClick = onNext)
                }
            }
        }
    }
}

