package com.getstag.app.data

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test

/**
 * Pins the invite-only wording. The server's plain sentences are
 * shown EXACTLY (StageError.kt); if the server wording changes,
 * these tests fail loudly instead of the app silently collapsing a
 * refusal the user could act on into a generic failure.
 */
class CreateHouseholdInvitationTest {

    @Test
    fun `invite-only line names STAGE as the issuer`() {
        assertEquals(
            "STAGE is invite-only. Only people invited by STAGE can create a household. " +
                "Enter your invitation code from STAGE.",
            CreateHouseholdInvitation.INVITE_ONLY_LINE,
        )
    }

    @Test
    fun `empty code message`() {
        assertEquals("Enter your invitation code.", CreateHouseholdInvitation.EMPTY_CODE_MESSAGE)
        assertEquals(
            "Could not create household. Try again.",
            CreateHouseholdInvitation.GENERIC_FAILURE_MESSAGE,
        )
    }

    @Test
    fun `server plain messages are pinned exactly`() {
        assertEquals(
            listOf(
                "STAGE is invite-only. Enter an invitation code to create a household.",
                "That invitation code is not valid.",
                "That invitation code has already been used.",
                "That invitation code has expired.",
                "That invitation code is no longer active.",
                "That invitation code was issued for a different email.",
            ),
            CreateHouseholdInvitation.plainMessages,
        )
    }

    @Test
    fun `every server refusal is recognised verbatim`() {
        for (message in CreateHouseholdInvitation.plainMessages) {
            assertEquals(message, CreateHouseholdInvitation.plainMessageMatching(message))
            // Surrounding whitespace from the wire must not break the match.
            assertEquals(message, CreateHouseholdInvitation.plainMessageMatching("  $message\n"))
        }
    }

    @Test
    fun `unknown or reworded refusals do not match`() {
        assertNull(CreateHouseholdInvitation.plainMessageMatching(""))
        assertNull(CreateHouseholdInvitation.plainMessageMatching("That code is not valid."))
        assertNull(
            CreateHouseholdInvitation.plainMessageMatching(
                "That invitation code is not valid. Please try again.",
            ),
        )
    }

    @Test
    fun `code is trimmed only hyphens and case untouched`() {
        assertEquals("AB12-CD34", CreateHouseholdInvitation.trimmedCode("  AB12-CD34  "))
        assertEquals("ab12 cd34", CreateHouseholdInvitation.trimmedCode("\tab12 cd34\n"))
        assertEquals("", CreateHouseholdInvitation.trimmedCode("   "))
    }

    @Test
    fun `blank code fails locally before any call`() {
        assertEquals(
            "Enter your invitation code.",
            CreateHouseholdInvitation.validationError(""),
        )
        assertEquals(
            "Enter your invitation code.",
            CreateHouseholdInvitation.validationError("   "),
        )
        assertNull(CreateHouseholdInvitation.validationError(" AB12 "))
    }

    @Test
    fun `known refusal is shown exactly unknown collapses to generic`() {
        assertEquals(
            "That invitation code has expired.",
            CreateHouseholdInvitation.displayMessageFor(
                StageException.ValidationFailed("That invitation code has expired."),
            ),
        )
        assertEquals(
            CreateHouseholdInvitation.GENERIC_FAILURE_MESSAGE,
            CreateHouseholdInvitation.displayMessageFor(
                StageException.ValidationFailed("duplicate key value violates unique constraint"),
            ),
        )
        assertEquals(
            CreateHouseholdInvitation.GENERIC_FAILURE_MESSAGE,
            CreateHouseholdInvitation.displayMessageFor(RuntimeException("boom")),
        )
    }

    @Test
    fun `classifier keeps invitation refusals as validation failures`() {
        // Whatever HTTP status wraps it, the plain sentence survives.
        for (status in listOf<Int?>(null, 400, 403, 422, 500)) {
            val error = StageException.classifyServerMessage(
                "That invitation code was issued for a different email.",
                status,
            )
            assertTrue(error is StageException.ValidationFailed)
            assertEquals(
                "That invitation code was issued for a different email.",
                error.displayMessage,
            )
        }
    }
}
