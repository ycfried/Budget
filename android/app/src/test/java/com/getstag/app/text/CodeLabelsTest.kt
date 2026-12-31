package com.getstag.app.text

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNotEquals
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * The Create and Join code fields must never share a label: creating
 * needs a code from STAGE, joining needs the household owner's code.
 * Identical bare "code" labels were the Dec 30, 2026 iOS confusion.
 */
class CodeLabelsTest {

    @Test
    fun `create label says the code comes from STAGE`() {
        assertEquals(
            "Invitation Code from STAGE",
            CodeLabels.CREATE_HOUSEHOLD_CODE_LABEL,
        )
    }

    @Test
    fun `join label says the code comes from the household owner`() {
        assertEquals(
            "Invite Code from Household Owner",
            CodeLabels.JOIN_HOUSEHOLD_CODE_LABEL,
        )
    }

    @Test
    fun `labels are distinct and name different issuers`() {
        assertNotEquals(
            CodeLabels.CREATE_HOUSEHOLD_CODE_LABEL,
            CodeLabels.JOIN_HOUSEHOLD_CODE_LABEL,
        )
        assertTrue(CodeLabels.CREATE_HOUSEHOLD_CODE_LABEL.contains("STAGE"))
        assertFalse(CodeLabels.CREATE_HOUSEHOLD_CODE_LABEL.contains("Household Owner"))
        assertTrue(CodeLabels.JOIN_HOUSEHOLD_CODE_LABEL.contains("Household Owner"))
        assertFalse(CodeLabels.JOIN_HOUSEHOLD_CODE_LABEL.contains("STAGE"))
    }
}
