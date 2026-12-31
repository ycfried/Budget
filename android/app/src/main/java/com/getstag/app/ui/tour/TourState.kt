package com.getstag.app.ui.tour

// Walkthrough state machine + first-run / off-switch rules, kept
// pure (no Android, no Compose) so unit tests pin them the way iOS
// WalkthroughStepsTests pins TourState.
//
// Rules mirrored from iOS: the tour shows once on first entry after
// sign-up AND the household is set, is skippable at any point, and
// is re-playable from Settings ("Replay Tutorial"). The seen flag
// is per household per device, so a new family member on their own
// device gets the tour once, and a new household gets it once too.
// The off switch (Settings) suppresses only the automatic
// first-run offer; Replay always works by hand.

/** Where the tour is. Inactive tours sit back at the first step. */
data class TourProgress(val active: Boolean = false, val stepIndex: Int = 0) {
    val stepCount: Int get() = WalkthroughSteps.all.size
    val currentStep: TourStep
        get() = WalkthroughSteps.all[stepIndex.coerceIn(0, stepCount - 1)]
    val stepNumber: Int get() = stepIndex.coerceIn(0, stepCount - 1) + 1
    val isFirst: Boolean get() = stepIndex <= 0
    val isLast: Boolean get() = stepIndex >= stepCount - 1

    /** Primary button label: Next, or Done on the Close step. */
    val nextLabel: String get() = if (isLast) "Done" else "Next"

    fun start(): TourProgress = TourProgress(active = true, stepIndex = 0)

    /** Advance; Next on the last step ends the tour. */
    fun next(): TourProgress =
        if (!active || isLast) end() else copy(stepIndex = stepIndex + 1)

    /** Back never leaves the tour and never goes before Welcome. */
    fun back(): TourProgress =
        if (!active || isFirst) this else copy(stepIndex = stepIndex - 1)

    /** Skip tour / Done: end and reset, like iOS TourState.end(). */
    fun end(): TourProgress = TourProgress(active = false, stepIndex = 0)
}

object WalkthroughPrefs {
    const val PREFS_NAME = "stage_walkthrough"
    const val KEY_ENABLED = "walkthrough_enabled"

    /** Per-household seen key (per device, as on iOS). */
    fun seenKey(householdId: String): String = "walkthrough_seen_$householdId"

    /**
     * Offer the tour on first entry only when it is switched on and
     * this household has not seen (or skipped) it on this device.
     */
    fun shouldOfferFirstRun(enabled: Boolean, seen: Boolean): Boolean =
        enabled && !seen
}
