package com.getstag.app.data

import org.json.JSONObject

/**
 * Every failure a screen can see from the backend, mirroring iOS
 * `OnBudgetError` (Errors.swift).
 *
 * Governing rule, copied from the web/iOS clients: the server's error
 * text is preserved verbatim for refusals the user can act on
 * (admin-only, week lock, "cannot restore: …"). This layer classifies
 * those messages into typed cases so screens can branch, but never
 * rewrites the message — [userMessage] returns the server text
 * unchanged, and [displayMessage] is the text a screen may SHOW
 * (raw/untrusted cases collapse to a generic plain-language line so a
 * database error can never reach the user).
 *
 * A failed read is an ERROR STATE, never a silent empty list.
 */
sealed class StageException(message: String) : Exception(message) {

    /** Exact text for the refusal; for server refusals, the server's own text. */
    open val userMessage: String get() = message ?: "Could not complete that. Try again."

    /** Text a screen may show. Untrusted cases map to a generic line. */
    val displayMessage: String
        get() = when (this) {
            is NetworkError, is ServerError, is DecodingError, is Unknown ->
                "Could not complete that. Try again."
            else -> userMessage
        }

    /** Whether tapping "Try again" can plausibly succeed unchanged. */
    val isRetryable: Boolean
        get() = when (this) {
            is NetworkOffline, is NetworkError, is TimedOut -> true
            is ServerError -> status >= 500
            else -> false
        }

    class NetworkOffline :
        StageException("You're offline. Check your connection and try again.")

    class NetworkError(detail: String) : StageException(detail)

    class TimedOut :
        StageException("The request timed out. Check your connection and try again.")

    /** No stored session, or it can no longer be refreshed. UI: sign in again. */
    class SessionExpired : StageException("Your sign-in expired")

    class Forbidden(serverMessage: String) : StageException(serverMessage)
    class AdminOnly(serverMessage: String) : StageException(serverMessage)

    /** 35-day week lock. Plain words, never the raw server refusal. */
    class WeekLocked(serverMessage: String) : StageException(serverMessage) {
        override val userMessage: String get() = PLAIN_MESSAGE
        companion object {
            const val PLAIN_MESSAGE =
                "This is in a locked week (ended more than five weeks ago), so it can't be changed here."
        }
    }

    /**
     * Closed-week guard refusal (`closed_week` in the server text).
     * The UI catches this, shows the confirm alert naming the week,
     * and retries the same call with `confirmClosedWeek = true`.
     */
    class ClosedWeek(serverMessage: String) : StageException(serverMessage)

    class InsufficientFund(serverMessage: String) : StageException(serverMessage)
    class CannotRestore(serverMessage: String) : StageException(serverMessage)
    class HeldRefundAlreadyResolved(serverMessage: String) : StageException(serverMessage)
    class RateLimited(serverMessage: String) : StageException(serverMessage)
    class NotFound(serverMessage: String) : StageException(serverMessage)
    class ValidationFailed(serverMessage: String) : StageException(serverMessage)

    /** Wrong email or password. Refine per-field via check-email-exists. */
    class InvalidCredentials : StageException("Username or password is incorrect.")

    class ServerError(val status: Int, serverMessage: String) : StageException(serverMessage)
    class DecodingError(detail: String) : StageException(detail)
    class Unknown(detail: String) : StageException(detail)

    companion object {
        /** Display-safe message for any throwable — never a raw exception string. */
        fun displayMessageFor(error: Throwable): String =
            (error as? StageException)?.displayMessage ?: "Could not complete that. Try again."

        /**
         * Classify a server refusal message (RPC raise text, Edge
         * Function `error`, PostgREST `message`), preserving it verbatim.
         */
        fun classifyServerMessage(message: String, status: Int? = null): StageException {
            // Invitation-code refusals: the server's plain sentences are
            // shown EXACTLY, whatever HTTP status wraps them.
            CreateHouseholdInvitation.plainMessageMatching(message)?.let {
                return ValidationFailed(it)
            }
            val lower = message.lowercase()
            if ("admin only" in lower) return AdminOnly(message)
            if ("week is locked" in lower) return WeekLocked(message)
            if ("closed_week" in lower) return ClosedWeek(message)
            if ("cannot restore: no prior state recorded" in lower) return CannotRestore(message)
            if ("held refund already resolved" in lower) return HeldRefundAlreadyResolved(message)
            if ("insufficient fund" in lower) return InsufficientFund(message)
            if ("too many failed join attempts" in lower) return RateLimited(message)
            if ("not authenticated" in lower) return SessionExpired()
            // Session-dead signals BEFORE "not found": GoTrue's
            // "Invalid Refresh Token: Refresh Token Not Found" is a dead session.
            if (isSessionExpiredMessage(message)) return SessionExpired()
            if ("not found" in lower) return NotFound(message)
            if (status != null) {
                return when (status) {
                    401 -> SessionExpired()
                    403 -> Forbidden(message)
                    404 -> NotFound(message)
                    400, 422 -> ValidationFailed(message)
                    429 -> RateLimited(message)
                    else -> ServerError(status, message)
                }
            }
            return ValidationFailed(message)
        }

        fun isSessionExpiredMessage(message: String): Boolean {
            val lower = message.lowercase()
            return "jwt expired" in lower || "invalid jwt" in lower ||
                "pgrst301" in lower || "unauthorized" in lower ||
                "token expired" in lower || "invalid_grant" in lower ||
                "refresh token not found" in lower || "refresh token expired" in lower
        }

        /** PostgREST `{code,message,…}` or Edge Function `{error,…}` body. */
        fun fromHttpResponse(status: Int, body: String): StageException {
            val json = body.toJsonObjectOrNull()
            val message = json?.optStringOrNull("message")?.takeIf { it.isNotEmpty() }
            if (message != null) {
                if (status == 401 || json.optStringOrNull("code") == "PGRST301" ||
                    isSessionExpiredMessage(message)
                ) return SessionExpired()
                return classifyServerMessage(message, status)
            }
            val error = json?.optStringOrNull("error")?.takeIf { it.isNotEmpty() }
            if (error != null) {
                if (status == 401 || isSessionExpiredMessage(error)) return SessionExpired()
                return classifyServerMessage(error, status)
            }
            if (status == 401) return SessionExpired()
            if (status == 403) return Forbidden("The request was refused.")
            // Plain language only — never a raw "Request failed (400)."
            return ServerError(status, "Could not complete the request. Try again.")
        }

        /** GoTrue body: `{error, error_description}` or `{msg}` / `{message}`. */
        fun fromAuthResponse(status: Int, body: String): StageException {
            val json = body.toJsonObjectOrNull()
            if (json != null) {
                val message = json.optStringOrNull("error_description")
                    ?: json.optStringOrNull("error")
                    ?: json.optStringOrNull("msg")
                    ?: json.optStringOrNull("message")
                    ?: ""
                if (message.isNotEmpty()) {
                    // invalid_grant on the password grant = wrong
                    // email/password. Check FIRST: the session-expired
                    // signals also match the code.
                    if (json.optStringOrNull("error") == "invalid_grant" ||
                        "invalid login credentials" in message.lowercase()
                    ) return InvalidCredentials()
                    if (status == 401 || isSessionExpiredMessage(message)) return SessionExpired()
                    return classifyServerMessage(message, status)
                }
            }
            if (status == 401) return SessionExpired()
            return ServerError(status, "Could not complete the request. Try again.")
        }
    }
}

/**
 * Invite-only household creation (Dec 30, 2026): creating a household
 * needs an invitation code from STAGE — `create_household(p_name,
 * p_invitation_code)`. Joining an existing household needs only the
 * household owner's invite code, as before. The server refuses with
 * one of [plainMessages]; the app shows that sentence EXACTLY.
 */
object CreateHouseholdInvitation {
    const val INVITE_ONLY_LINE =
        "STAGE is invite-only. Only people invited by STAGE can create a household. Enter your invitation code from STAGE."
    const val EMPTY_CODE_MESSAGE = "Enter your invitation code."
    const val GENERIC_FAILURE_MESSAGE = "Could not create household. Try again."

    val plainMessages: List<String> = listOf(
        "STAGE is invite-only. Enter an invitation code to create a household.",
        "That invitation code is not valid.",
        "That invitation code has already been used.",
        "That invitation code has expired.",
        "That invitation code is no longer active.",
        "That invitation code was issued for a different email.",
    )

    /** The code as sent: trimmed only — the server normalizes hyphens/spaces. */
    fun trimmedCode(raw: String): String = raw.trim()

    /** Local check before any call; null means the code may be sent. */
    fun validationError(rawCode: String): String? =
        if (trimmedCode(rawCode).isEmpty()) EMPTY_CODE_MESSAGE else null

    fun plainMessageMatching(message: String): String? =
        plainMessages.firstOrNull { it == message.trim() }

    /** Exact text the Create Household panel shows for a failed create. */
    fun displayMessageFor(error: Throwable): String {
        val validation = error as? StageException.ValidationFailed ?: return GENERIC_FAILURE_MESSAGE
        return plainMessageMatching(validation.userMessage) ?: GENERIC_FAILURE_MESSAGE
    }
}

/**
 * Per-field sign-in wording: a wrong username says the username is
 * incorrect, a wrong password says the password is. The server check
 * (`check-email-exists`) distinguishes them; null = check could not
 * run, fall back to the generic message, never guess a field.
 */
object SignInErrorMessage {
    fun invalidCredentials(emailExists: Boolean?): String = when (emailExists) {
        true -> "Password is incorrect."
        false -> "Username is incorrect."
        null -> "Username or password is incorrect."
    }
}

internal fun String.toJsonObjectOrNull(): JSONObject? =
    try {
        if (isBlank()) null else JSONObject(this)
    } catch (_: Exception) {
        null
    }
