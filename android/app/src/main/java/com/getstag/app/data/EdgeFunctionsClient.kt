package com.getstag.app.data

import kotlinx.coroutines.delay
import org.json.JSONObject

/**
 * Typed Supabase Edge Function invocations
 * (`POST <base>/functions/v1/<name>`), mirroring iOS
 * `EdgeFunctions.swift`. Headers: `Authorization: Bearer <user JWT>`,
 * `apikey: <anon key>`. Non-2xx throws [StageException] with the
 * server's `error` text preserved.
 *
 * Server-to-server functions are deliberately absent: plaid-webhook,
 * gmail-oauth-callback, ingest-amex-alert.
 */

// MARK: - Response models

data class PlaidLinkToken(val linkToken: String, val expiration: String?) {
    companion object {
        fun fromJson(json: JSONObject) = PlaidLinkToken(
            linkToken = json.str("link_token"),
            expiration = json.optStringOrNull("expiration"),
        )
    }
}

data class PlaidExchangeResult(
    val itemId: String?,
    val connected: Boolean,
    /** True = bank already connected; duplicate removed, past rows stay. */
    val duplicate: Boolean,
    val duplicateOf: String?,
) {
    companion object {
        fun fromJson(json: JSONObject) = PlaidExchangeResult(
            itemId = json.optStringOrNull("item_id"),
            connected = json.bool("connected"),
            duplicate = json.bool("duplicate"),
            duplicateOf = json.optStringOrNull("duplicate_of"),
        )
    }
}

data class PlaidSyncResult(
    val added: Int,
    val updated: Int,
    val reversed: Int,
    val skipped: Int,
    val skippedByReason: Map<String, Int>?,
    val minutesSincePreviousSync: Int?,
    val stale: Boolean?,
    val duplicateRemoved: List<String>?,
    val items: Int,
    val connectedItems: Int,
    val skippedDisconnected: Int?,
    val truncated: Boolean?,
    val noBankConnected: Boolean?,
) {
    companion object {
        fun fromJson(json: JSONObject) = PlaidSyncResult(
            added = json.int("added"),
            updated = json.int("updated"),
            reversed = json.int("reversed"),
            skipped = json.int("skipped"),
            skippedByReason = json.optJSONObject("skipped_by_reason")?.let { obj ->
                obj.keys().asSequence().associateWith { obj.optInt(it) }
            },
            minutesSincePreviousSync = json.intOrNull("minutes_since_previous_sync"),
            stale = json.boolOrNull("stale"),
            duplicateRemoved = json.stringList("duplicate_removed"),
            items = json.int("items"),
            connectedItems = json.int("connected_items"),
            skippedDisconnected = json.intOrNull("skipped_disconnected"),
            truncated = json.boolOrNull("truncated"),
            noBankConnected = json.boolOrNull("no_bank_connected"),
        )
    }
}

/** The 502 partial-failure body, kept whole so the UI can name the bank(s). */
data class PlaidSyncPartialFailure(
    val failedItems: List<String>,
    val failedInstitutions: List<String>,
    val result: PlaidSyncResult,
)

sealed interface PlaidSyncOutcome {
    data class Success(val result: PlaidSyncResult) : PlaidSyncOutcome
    data class Partial(val failure: PlaidSyncPartialFailure) : PlaidSyncOutcome
}

data class PlaidDisconnectResult(
    val disconnected: Boolean,
    val plaidItemId: String,
    val alreadyDisconnected: Boolean?,
) {
    companion object {
        fun fromJson(json: JSONObject) = PlaidDisconnectResult(
            disconnected = json.bool("disconnected"),
            plaidItemId = json.str("plaid_item_id"),
            alreadyDisconnected = json.boolOrNull("already_disconnected"),
        )
    }
}

data class PlaidAccountDisconnectResult(
    val disconnected: Boolean,
    val plaidAccountId: String,
    val alreadyDisconnected: Boolean?,
    /** True when it was the last active account and the item was removed. */
    val itemDisconnected: Boolean?,
) {
    companion object {
        fun fromJson(json: JSONObject) = PlaidAccountDisconnectResult(
            disconnected = json.bool("disconnected"),
            plaidAccountId = json.str("plaid_account_id"),
            alreadyDisconnected = json.boolOrNull("already_disconnected"),
            itemDisconnected = json.boolOrNull("item_disconnected"),
        )
    }
}

data class WebhookRegisterItemResult(
    val item: String,
    val institution: String?,
    val ok: Boolean,
    val error: String?,
)

data class WebhookRegisterResult(
    val webhookUrl: String?,
    val enabled: Boolean,
    val results: List<WebhookRegisterItemResult>,
) {
    companion object {
        fun fromJson(json: JSONObject) = WebhookRegisterResult(
            webhookUrl = json.optStringOrNull("webhook_url"),
            enabled = json.bool("enabled"),
            results = (json.optJSONArray("results")?.objects() ?: emptyList()).map {
                WebhookRegisterItemResult(
                    item = it.str("item"),
                    institution = it.optStringOrNull("institution"),
                    ok = it.bool("ok"),
                    error = it.optStringOrNull("error"),
                )
            },
        )
    }
}

data class GmailOAuthStartResult(val authUrl: String) {
    companion object {
        fun fromJson(json: JSONObject) = GmailOAuthStartResult(json.str("auth_url"))
    }
}

data class GmailPollConnectionError(val connectionId: String, val error: String)

data class GmailPollResult(
    val connections: Int,
    val checked: Int,
    val stored: Int,
    val duplicates: Int,
    val quarantined: Int,
    val unparseable: Int,
    /** Per-connection failures arrive here with NO top-level error. */
    val errors: List<GmailPollConnectionError>,
    val minutesSincePreviousPoll: Int?,
    val stale: Boolean?,
) {
    val firstError: GmailPollConnectionError? get() = errors.firstOrNull()
    val needsReauthorization: Boolean
        get() = errors.any { "reauthorization" in it.error.lowercase() }

    companion object {
        fun fromJson(json: JSONObject) = GmailPollResult(
            connections = json.int("connections"),
            checked = json.int("checked"),
            stored = json.int("stored"),
            duplicates = json.int("duplicates"),
            quarantined = json.int("quarantined"),
            unparseable = json.int("unparseable"),
            errors = (json.optJSONArray("errors")?.objects() ?: emptyList()).map {
                GmailPollConnectionError(
                    connectionId = it.str("connection_id"),
                    error = it.str("error"),
                )
            },
            minutesSincePreviousPoll = json.intOrNull("minutes_since_previous_poll"),
            stale = json.boolOrNull("stale"),
        )
    }
}

data class GmailDisconnectResult(val disconnected: Boolean, val connectionId: String) {
    companion object {
        fun fromJson(json: JSONObject) = GmailDisconnectResult(
            disconnected = json.bool("disconnected"),
            connectionId = json.str("connection_id"),
        )
    }
}

data class DeleteAccountResult(val deleted: Boolean, val step: String?) {
    companion object {
        fun fromJson(json: JSONObject) = DeleteAccountResult(
            deleted = json.bool("deleted"),
            step = json.optStringOrNull("step"),
        )
    }
}

// MARK: - Client

class EdgeFunctionsClient internal constructor(
    private val config: SupabaseConfig,
    private val tokenProvider: suspend () -> String,
    private val transport: HttpTransport,
) {
    /** Raw invoke: status + body, unclassified (plaid-sync 502 needs it). */
    suspend fun invokeData(name: String, body: JSONObject): HttpResponse {
        val token = tokenProvider()
        return transport.send(
            HttpRequest(
                method = "POST",
                url = "${config.functionsBaseUrl}/$name",
                headers = mapOf(
                    "Content-Type" to "application/json",
                    "apikey" to config.anonKey,
                    "Authorization" to "Bearer $token",
                ),
                body = body.toString(),
            ),
        )
    }

    /** Invoke and return the JSON object body; non-2xx throws. */
    suspend fun invoke(name: String, body: JSONObject): JSONObject {
        val response = invokeData(name, body)
        if (!response.isSuccess) {
            throw StageException.fromHttpResponse(response.status, response.body)
        }
        return response.body.toJsonObjectOrNull()
            ?: throw StageException.DecodingError("Could not read the result of $name.")
    }

    /**
     * Invoke WITHOUT a session token (apikey only). Only for
     * [checkEmailExists] — at sign-in failure there is no session.
     */
    suspend fun invokeUnauthenticated(name: String, body: JSONObject): JSONObject {
        val response = transport.send(
            HttpRequest(
                method = "POST",
                url = "${config.functionsBaseUrl}/$name",
                headers = mapOf(
                    "Content-Type" to "application/json",
                    "apikey" to config.anonKey,
                ),
                body = body.toString(),
            ),
        )
        if (!response.isSuccess) {
            throw StageException.fromHttpResponse(response.status, response.body)
        }
        return response.body.toJsonObjectOrNull()
            ?: throw StageException.DecodingError("Could not read the result of $name.")
    }

    // MARK: Week

    /**
     * `compute-week` — server-authoritative week figures. Sends ONLY
     * household_id (+ optional Sunday week_start). One automatic
     * retry on transient errors (network/timeout/5xx): it is a pure
     * read, so one blip never surfaces as an error card.
     */
    suspend fun computeWeek(householdId: String, weekStart: String? = null): WeekResult {
        val body = jsonBody("household_id" to householdId)
        if (weekStart != null) body.put("week_start", weekStart)
        return try {
            WeekResult.fromJson(invoke("compute-week", body))
        } catch (e: StageException) {
            if (!isTransient(e)) throw e
            delay(500)
            WeekResult.fromJson(invoke("compute-week", body))
        }
    }

    private fun isTransient(error: StageException): Boolean = when (error) {
        is StageException.NetworkOffline,
        is StageException.NetworkError,
        is StageException.TimedOut,
        -> true
        is StageException.ServerError -> error.status >= 500
        else -> false
    }

    /** `week-close` — close any due weeks. Admin only; no-op returns 0. */
    suspend fun weekClose(householdId: String): WeekCloseResult =
        WeekCloseResult.fromJson(
            invoke("week-close", jsonBody("household_id" to householdId)),
        )

    // MARK: Plaid (bank)

    /**
     * `plaid-link` — create a Plaid Link token. Admin only.
     * [daysRequested] is the historical backfill preset (1–730);
     * null = server default (90 days).
     */
    suspend fun plaidLink(householdId: String, daysRequested: Int? = null): PlaidLinkToken {
        val body = jsonBody("household_id" to householdId)
        if (daysRequested != null) body.put("days_requested", daysRequested)
        return PlaidLinkToken.fromJson(invoke("plaid-link", body))
    }

    /** `plaid-exchange` — finish a Link flow. Admin only. */
    suspend fun plaidExchange(
        householdId: String,
        publicToken: String,
        institutionName: String?,
    ): PlaidExchangeResult = PlaidExchangeResult.fromJson(
        invoke(
            "plaid-exchange",
            jsonBody(
                "household_id" to householdId,
                "public_token" to publicToken,
                "institution_name" to institutionName,
            ),
        ),
    )

    /** `plaid-sync` — pull transactions for every connected item. Admin only. */
    suspend fun plaidSync(householdId: String): PlaidSyncResult = PlaidSyncResult.fromJson(
        invoke("plaid-sync", jsonBody("household_id" to householdId)),
    )

    /**
     * Like [plaidSync], but a 502 partial failure returns
     * [PlaidSyncOutcome.Partial] with counts + failed bank names
     * instead of throwing. [forceRefresh] (explicit manual Sync)
     * asks the server to make Plaid pull fresh bank data first;
     * automatic/open syncs leave it false (Plaid rate-limits refresh).
     */
    suspend fun plaidSyncAllowingPartialFailure(
        householdId: String,
        forceRefresh: Boolean = false,
    ): PlaidSyncOutcome {
        val response = invokeData(
            "plaid-sync",
            jsonBody("household_id" to householdId, "force_refresh" to forceRefresh),
        )
        if (response.isSuccess) {
            val json = response.body.toJsonObjectOrNull()
                ?: throw StageException.DecodingError("Could not read the result of plaid-sync.")
            return PlaidSyncOutcome.Success(PlaidSyncResult.fromJson(json))
        }
        if (response.status == 502) {
            val json = response.body.toJsonObjectOrNull()
            if (json != null && json.has("added")) {
                return PlaidSyncOutcome.Partial(
                    PlaidSyncPartialFailure(
                        failedItems = json.stringList("failed_items") ?: emptyList(),
                        failedInstitutions = json.stringList("failed_institutions")
                            ?: emptyList(),
                        result = PlaidSyncResult.fromJson(json),
                    ),
                )
            }
        }
        throw StageException.fromHttpResponse(response.status, response.body)
    }

    suspend fun plaidDisconnect(householdId: String, plaidItemId: String): PlaidDisconnectResult =
        PlaidDisconnectResult.fromJson(
            invoke(
                "plaid-disconnect",
                jsonBody("household_id" to householdId, "plaid_item_id" to plaidItemId),
            ),
        )

    suspend fun plaidAccountDisconnect(
        householdId: String,
        plaidItemId: String,
        plaidAccountId: String,
    ): PlaidAccountDisconnectResult = PlaidAccountDisconnectResult.fromJson(
        invoke(
            "plaid-account-disconnect",
            jsonBody(
                "household_id" to householdId,
                "plaid_item_id" to plaidItemId,
                "plaid_account_id" to plaidAccountId,
            ),
        ),
    )

    /**
     * `plaid-webhook-register` — automatic sync on/off. Admin only.
     * A partial failure stores NOTHING: leave the switch where it was.
     */
    suspend fun plaidWebhookRegister(
        householdId: String,
        enabled: Boolean,
    ): WebhookRegisterResult = WebhookRegisterResult.fromJson(
        invoke(
            "plaid-webhook-register",
            jsonBody("household_id" to householdId, "enabled" to enabled),
        ),
    )

    // MARK: Gmail (email alerts)

    /**
     * `gmail-oauth-start` — begin Google OAuth. Admin only. A 409
     * ("multiple admin households: pass household_id…") means the
     * caller must retry naming a household. Open [GmailOAuthStartResult.authUrl]
     * in the browser.
     */
    suspend fun gmailOAuthStart(
        householdId: String? = null,
        client: String? = null,
    ): GmailOAuthStartResult {
        val body = JSONObject()
        if (householdId != null) body.put("household_id", householdId)
        if (client != null) body.put("client", client)
        return GmailOAuthStartResult.fromJson(invoke("gmail-oauth-start", body))
    }

    /** `gmail-poll` — check email now. Admin only; read [GmailPollResult.errors]. */
    suspend fun gmailPoll(householdId: String): GmailPollResult = GmailPollResult.fromJson(
        invoke("gmail-poll", jsonBody("household_id" to householdId)),
    )

    suspend fun gmailDisconnect(
        householdId: String,
        connectionId: String,
    ): GmailDisconnectResult = GmailDisconnectResult.fromJson(
        invoke(
            "gmail-disconnect",
            jsonBody("household_id" to householdId, "connection_id" to connectionId),
        ),
    )

    // MARK: Account & auth helpers

    /**
     * `delete-account` — deletes the user and, when the caller is
     * the last member, the household too. Prefer
     * [SupabaseClient.deleteAccount], which also signs out locally.
     * The UI must confirm twice before calling either.
     */
    suspend fun deleteAccount(): DeleteAccountResult =
        DeleteAccountResult.fromJson(invoke("delete-account", JSONObject()))

    /**
     * `check-email-exists` — does an auth account exist for this
     * email? Unauthenticated by necessity (called after a failed
     * sign-in). Failure throws; the caller falls back to the generic
     * sign-in message.
     */
    suspend fun checkEmailExists(email: String): Boolean =
        invokeUnauthenticated("check-email-exists", jsonBody("email" to email))
            .bool("exists")

    /**
     * `register-push-token` — upsert (or with [unregister], delete)
     * this device's push token. [environment] is 'sandbox' |
     * 'production'. NOTE: the server currently hardcodes
     * platform='ios' (register-push-token/index.ts) — Android push
     * needs a server change before FCM tokens can register here.
     */
    suspend fun registerPushToken(
        householdId: String,
        deviceToken: String,
        environment: String = "production",
        unregister: Boolean = false,
    ): JSONObject = invoke(
        "register-push-token",
        jsonBody(
            "household_id" to householdId,
            "device_token" to deviceToken,
            "environment" to environment,
            "unregister" to unregister,
        ),
    )
}
