package com.getstag.app.text

/**
 * The two code fields must never share a label. Creating a household
 * needs an invitation code issued by STAGE; joining an existing
 * household needs the invite code from that household's owner. Both
 * fields asking for a bare "code" is the exact confusion found on
 * iOS (Dec 30, 2026) — these constants are the single source for the
 * labels so Create and Join cannot drift back together.
 *
 * UI code should reference these constants rather than re-typing the
 * strings; CodeLabelsTest pins the wording.
 */
object CodeLabels {
    /** Create-household field label (code issued by STAGE). */
    const val CREATE_HOUSEHOLD_CODE_LABEL = "Invitation Code from STAGE"

    /** Join-household field label (code from the household owner). */
    const val JOIN_HOUSEHOLD_CODE_LABEL = "Invite Code from Household Owner"
}
