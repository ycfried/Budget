package com.getstag.app.data

import org.json.JSONObject
import java.security.MessageDigest
import java.util.UUID

/**
 * Row models mirroring iOS `Models.swift`. Dates stay `YYYY-MM-DD`
 * strings and timestamps ISO-8601 strings — no timezone conversion is
 * ever applied to a stored date. Money is signed integer cents.
 *
 * Kind/state/source/role are raw server strings (the iOS enums decode
 * unknown kinds tolerantly too); use the constant objects below
 * instead of string literals.
 */

object TransactionKinds {
    const val CHARGE = "charge"
    const val REFUND = "refund"
    const val FUND_CHARGE = "fund_charge"
    const val PAYMENT = "payment"
    const val CASHBACK = "cashback"
    const val TRANSFER = "transfer"
    const val INCOME = "income"
    const val CHARITY = "charity"
    const val EXPENSE = "expense"

    /** Money-in kinds: the KIND, not the stored sign, decides colour. */
    val MONEY_IN = setOf(INCOME, REFUND, CASHBACK)

    /** Kinds offered in Reclassify (charity routes to mark-as-charity). */
    val RECLASSIFIABLE = listOf(
        CHARGE, REFUND, FUND_CHARGE, TRANSFER, PAYMENT, CASHBACK, INCOME, EXPENSE,
    )
}

object TransactionStates {
    const val PROVISIONAL = "provisional" // pending
    const val VERIFIED = "verified"       // posted
    const val EXCLUDED = "excluded"       // trash
    const val REVERSED = "reversed"
}

object TransactionSources {
    const val CSV = "csv"
    const val AMEX_ALERT = "amex_alert"
    const val PLAID = "plaid"
    const val MANUAL = "manual"
    const val RESTORED = "restored"
}

object HouseholdRoles {
    // Stored role is only admin/member; "owner" is a display role
    // derived from households.owner_id, never returned by the server.
    const val OWNER = "owner"
    const val ADMIN = "admin"
    const val MEMBER = "member"
}

object SplitDestinations {
    const val SPENDING = "spending"
    const val TZEDAKA = "tzedaka"
    const val EXCLUDED = "excluded"
}

object RefundDestinations {
    const val SPENDING = "spending"
    const val TZEDAKA = "tzedaka"
    const val EXTRA_SPENDING = "extra_spending"
    const val EVENT_FUND = "event_fund"
    const val DEBT = "debt"
}

object SurplusDestinations {
    const val DEBT = "debt"
    const val EXTRA_SPENDING = "extra_spending"
    const val TZEDAKA = "tzedaka"
    const val EVENT_FUND = "event_fund"
}

object ExpenseFrequencies {
    const val WEEKLY = "weekly"
    const val MONTHLY = "monthly"
    const val QUARTERLY = "quarterly"
    const val YEARLY = "yearly"
    const val ONE_TIME = "one_time"
}

// MARK: - Auth

data class AuthUser(
    val id: String,
    val email: String?,
    /** String-valued user_metadata only (full_name / name live here). */
    val userMetadata: Map<String, String> = emptyMap(),
) {
    val displayName: String? get() = userMetadata["full_name"] ?: userMetadata["name"]

    fun toJson(): JSONObject = jsonBody(
        "id" to id,
        "email" to email,
        "user_metadata" to userMetadata,
    )

    companion object {
        fun fromJson(json: JSONObject): AuthUser = AuthUser(
            id = json.str("id"),
            email = json.optStringOrNull("email"),
            userMetadata = json.stringMap("user_metadata"),
        )
    }
}

/** A GoTrue session. [expiresAtMillis] is epoch millis. */
data class AuthSession(
    val accessToken: String,
    val refreshToken: String,
    val tokenType: String = "bearer",
    val expiresAtMillis: Long,
    val user: AuthUser,
) {
    val isExpired: Boolean get() = System.currentTimeMillis() >= expiresAtMillis

    fun needsRefresh(leewayMillis: Long): Boolean =
        System.currentTimeMillis() + leewayMillis >= expiresAtMillis

    fun toJson(): JSONObject = jsonBody(
        "access_token" to accessToken,
        "refresh_token" to refreshToken,
        "token_type" to tokenType,
        "expires_at" to expiresAtMillis / 1000,
        "user" to user.toJson(),
    )

    companion object {
        /** Null when the body carries no session (sign-up awaiting confirmation). */
        fun fromJsonOrNull(json: JSONObject): AuthSession? {
            val access = json.optStringOrNull("access_token")?.takeIf { it.isNotEmpty() }
                ?: return null
            val refresh = json.optStringOrNull("refresh_token") ?: return null
            val userJson = json.optJSONObject("user") ?: return null
            val expiresAtMillis = when {
                json.longOrNull("expires_at") != null -> json.longOrNull("expires_at")!! * 1000
                json.longOrNull("expires_in") != null ->
                    System.currentTimeMillis() + json.longOrNull("expires_in")!! * 1000
                // No expiry advertised: treat as already stale so the
                // next call refreshes rather than trusting it.
                else -> System.currentTimeMillis()
            }
            return AuthSession(
                accessToken = access,
                refreshToken = refresh,
                tokenType = json.str("token_type", "bearer"),
                expiresAtMillis = expiresAtMillis,
                user = AuthUser.fromJson(userJson),
            )
        }
    }
}

/** Sign-up outcome: a session, or email confirmation still pending. */
sealed interface SignUpOutcome {
    data class SignedIn(val session: AuthSession) : SignUpOutcome
    data object NeedsConfirmation : SignUpOutcome
}

// MARK: - Transactions

data class Transaction(
    val id: String,
    val householdId: String,
    /** `YYYY-MM-DD`. */
    val date: String,
    val merchant: String,
    /** Signed integer cents. A refund is negative. */
    val amountCents: Int,
    /** Last 4 of the card, or "0000" for cash / no card. */
    val cardSuffix: String,
    val source: String,
    val state: String,
    val kind: String,
    /** Cents of this charge covered by the Extra Fund (0 when none). */
    val fundAllocationCents: Int,
    val excluded: Boolean,
    val excludeReason: String,
    val late: Boolean,
    val externalId: String?,
    val dedupeHash: String,
    /** The purchase this refund is linked to, if any. */
    val originalPurchaseId: String?,
    /** Event fund this purchase is tagged to, if any. */
    val eventFundId: String?,
    val preExclusionState: String?,
    val plaidPendingTransactionId: String?,
    val plaidTransactionId: String?,
    /** Server-stamped P2P method: zelle | paypal | venmo | cash_app. */
    val p2pMethod: String?,
    /** Plaid merchant logo URL (https only counts; see [plaidLogoUrl]). */
    val logoUrl: String?,
    val createdAt: String,
) {
    val isInTrash: Boolean get() = excluded || state == TransactionStates.EXCLUDED

    /**
     * Auto-merged email shell: backend only — never shows in
     * Transactions, Trash, or Home, and Restore is never offered.
     */
    val isAutoMergedShell: Boolean
        get() = isInTrash && excludeReason.startsWith("Auto-merged into bank row")

    val isPendingRefund: Boolean
        get() = kind == TransactionKinds.REFUND && state == TransactionStates.PROVISIONAL

    val isInflow: Boolean get() = kind in TransactionKinds.MONEY_IN

    /** Counts toward Purchases (callers filter Trash out first). */
    val countsAsPurchase: Boolean
        get() = kind == TransactionKinds.CHARGE &&
            state != TransactionStates.REVERSED && eventFundId == null

    val plaidLogoUrl: String?
        get() = logoUrl?.trim()?.takeIf { it.startsWith("https://") }

    companion object {
        /** Exactly the columns this model reads — never `*`. */
        const val SELECT_COLUMNS =
            "id,household_id,date,merchant,amount_cents,card_suffix,source,state,kind," +
                "fund_allocation_cents,excluded,exclude_reason,late,external_id,dedupe_hash," +
                "original_purchase_id,event_fund_id,pre_exclusion_state," +
                "plaid_pending_transaction_id,plaid_transaction_id,p2p_method,logo_url,created_at"

        fun fromJson(json: JSONObject): Transaction = Transaction(
            id = json.str("id"),
            householdId = json.str("household_id"),
            date = json.str("date"),
            merchant = json.str("merchant"),
            amountCents = json.int("amount_cents"),
            cardSuffix = json.str("card_suffix"),
            source = json.str("source"),
            state = json.str("state"),
            kind = json.str("kind"),
            fundAllocationCents = json.int("fund_allocation_cents"),
            excluded = json.bool("excluded"),
            excludeReason = json.str("exclude_reason"),
            late = json.bool("late"),
            externalId = json.optStringOrNull("external_id"),
            dedupeHash = json.str("dedupe_hash"),
            originalPurchaseId = json.optStringOrNull("original_purchase_id"),
            eventFundId = json.optStringOrNull("event_fund_id"),
            preExclusionState = json.optStringOrNull("pre_exclusion_state"),
            plaidPendingTransactionId = json.optStringOrNull("plaid_pending_transaction_id"),
            plaidTransactionId = json.optStringOrNull("plaid_transaction_id"),
            p2pMethod = json.optStringOrNull("p2p_method"),
            logoUrl = json.optStringOrNull("logo_url"),
            createdAt = json.str("created_at"),
        )
    }
}

data class TransactionDedupeRow(
    val merchant: String,
    val amountCents: Int,
    val date: String,
    val cardSuffix: String,
) {
    companion object {
        fun fromJson(json: JSONObject) = TransactionDedupeRow(
            merchant = json.str("merchant"),
            amountCents = json.int("amount_cents"),
            date = json.str("date"),
            cardSuffix = json.str("card_suffix"),
        )
    }
}

internal fun sha256Hex(text: String): String =
    MessageDigest.getInstance("SHA-256").digest(text.toByteArray(Charsets.UTF_8))
        .joinToString("") { "%02x".format(it) }

/**
 * A hand-entered purchase. Inserts are source=manual,
 * state=provisional, kind=charge (RLS-constrained to exactly that).
 * The dedupe hash carries a fresh nonce so two genuinely identical
 * manual purchases never share a hash.
 */
class ManualTransactionInsert(
    val householdId: String,
    val date: String,
    rawMerchant: String,
    val amountCents: Int,
    val cardSuffix: String,
) {
    val merchant: String = rawMerchant.trim().uppercase()
    val dedupeHash: String =
        sha256Hex("$date|${this.merchant}|$amountCents|$cardSuffix|${UUID.randomUUID()}")

    fun toJson(): JSONObject = jsonBody(
        "household_id" to householdId,
        "date" to date,
        "merchant" to merchant,
        "amount_cents" to amountCents,
        "card_suffix" to cardSuffix,
        "source" to TransactionSources.MANUAL,
        "state" to TransactionStates.PROVISIONAL,
        "kind" to TransactionKinds.CHARGE,
        "dedupe_hash" to dedupeHash,
    )
}

class CsvTransactionInsert(
    val householdId: String,
    val date: String,
    val merchant: String,
    val amountCents: Int,
    val cardSuffix: String,
    val kind: String,
) {
    val dedupeHash: String =
        sha256Hex("$date|${merchant.uppercase()}|$amountCents|$cardSuffix|${UUID.randomUUID()}")

    fun toJson(): JSONObject = jsonBody(
        "household_id" to householdId,
        "date" to date,
        "merchant" to merchant,
        "amount_cents" to amountCents,
        "card_suffix" to cardSuffix,
        "source" to TransactionSources.CSV,
        "state" to TransactionStates.PROVISIONAL,
        "kind" to kind,
        "dedupe_hash" to dedupeHash,
    )
}

// MARK: - Household & membership

data class Household(
    val id: String,
    val name: String,
    val baseAllowanceCents: Int,
    val fundShortfallCents: Int,
    val autoSyncEnabled: Boolean,
    val inviteCode: String?,
    /** Null = no admin has ever explicitly set an allowance. */
    val allowanceSetAt: String?,
    val createdAt: String,
) {
    companion object {
        const val SELECT_COLUMNS =
            "id,name,base_allowance_cents,fund_shortfall_cents,auto_sync_enabled,created_at"

        fun fromJson(json: JSONObject) = Household(
            id = json.str("id"),
            name = json.str("name"),
            baseAllowanceCents = json.int("base_allowance_cents"),
            fundShortfallCents = json.int("fund_shortfall_cents"),
            autoSyncEnabled = json.bool("auto_sync_enabled"),
            inviteCode = json.optStringOrNull("invite_code"),
            allowanceSetAt = json.optStringOrNull("allowance_set_at"),
            createdAt = json.str("created_at"),
        )
    }
}

data class HouseholdMembership(
    val householdId: String,
    /** admin | member (owner is display-only, from households.owner_id). */
    val role: String,
    val userId: String? = null,
    val displayName: String? = null,
) {
    val isAdmin: Boolean get() = role == HouseholdRoles.ADMIN

    companion object {
        fun fromJson(json: JSONObject) = HouseholdMembership(
            householdId = json.str("household_id"),
            role = json.str("role"),
            userId = json.optStringOrNull("user_id"),
            displayName = json.optStringOrNull("display_name"),
        )
    }
}

/** One row of the `list_household_members()` RPC. No full email, ever. */
data class MemberListRow(
    val userId: String,
    val displayName: String?,
    val role: String,
    val createdAt: String,
    val emailPrefix: String?,
) {
    /** Stored name, own auth-metadata name, email prefix, fallback. */
    fun resolvedDisplayName(ownMetadataName: String? = null, isOwnRow: Boolean = false): String {
        displayName?.trim()?.takeIf { it.isNotEmpty() }?.let { return it }
        if (isOwnRow) ownMetadataName?.trim()?.takeIf { it.isNotEmpty() }?.let { return it }
        emailPrefix?.trim()?.takeIf { it.isNotEmpty() }?.let { return it }
        return "Household member"
    }

    companion object {
        fun fromJson(json: JSONObject) = MemberListRow(
            userId = json.str("user_id"),
            displayName = json.optStringOrNull("display_name"),
            role = json.str("role"),
            createdAt = json.str("created_at"),
            emailPrefix = json.optStringOrNull("email_prefix"),
        )
    }
}

// MARK: - Week figures (server-authoritative — display, never recompute)

data class WeekResult(
    val weekStart: String,
    val baseCents: Int?,
    val baseAvailableCents: Int,
    val tempCents: Int,
    val fundReturnsCents: Int,
    val overrideCents: Int?,
    val carriedDebtCents: Int,
    val debtPaymentCents: Int?,
    val chargesCents: Int,
    /** May be negative. */
    val availableCents: Int,
    val weeklySetAsideCents: Int,
    val allowanceOutCents: Int,
    val allowanceToFundCents: Int?,
    val setAsideRemainingCents: Int?,
    val setAsideCreditedCents: Int?,
    val weekLocked: Boolean,
    val pendingRefundExcludedCents: Int,
    val unlinkedExcessCents: Int,
    val grossChargesCents: Int?,
    val refundAppliedCents: Int?,
) {
    companion object {
        fun fromJson(json: JSONObject) = WeekResult(
            weekStart = json.str("week_start"),
            baseCents = json.intOrNull("base_cents"),
            baseAvailableCents = json.int("base_available_cents"),
            tempCents = json.int("temp_cents"),
            fundReturnsCents = json.int("fund_returns_cents"),
            overrideCents = json.intOrNull("override_cents"),
            carriedDebtCents = json.int("carried_debt_cents"),
            debtPaymentCents = json.intOrNull("debt_payment_cents"),
            chargesCents = json.int("charges_cents"),
            availableCents = json.int("available_cents"),
            weeklySetAsideCents = json.int("weekly_set_aside_cents"),
            allowanceOutCents = json.int("allowance_out_cents"),
            allowanceToFundCents = json.intOrNull("allowance_to_fund_cents"),
            setAsideRemainingCents = json.intOrNull("set_aside_remaining_cents"),
            setAsideCreditedCents = json.intOrNull("set_aside_credited_cents"),
            weekLocked = json.bool("week_locked"),
            pendingRefundExcludedCents = json.int("pending_refund_excluded_cents"),
            unlinkedExcessCents = json.int("unlinked_excess_cents"),
            grossChargesCents = json.intOrNull("gross_charges_cents"),
            refundAppliedCents = json.intOrNull("refund_applied_cents"),
        )
    }
}

data class WeekCloseResult(
    val weeksClosed: Int,
    val releases: Int,
    val heldLegacy: Int,
    val restorations: Int,
    val heldRefundsCreated: Int,
    val fundAvailableCents: Int,
    val shortfallCents: Int,
    val pendingLateAdjustmentCents: Int,
) {
    companion object {
        fun fromJson(json: JSONObject) = WeekCloseResult(
            weeksClosed = json.int("weeks_closed"),
            releases = json.int("releases"),
            heldLegacy = json.int("held_legacy"),
            restorations = json.int("restorations"),
            heldRefundsCreated = json.int("held_refunds_created"),
            fundAvailableCents = json.int("fund_available_cents"),
            shortfallCents = json.int("shortfall_cents"),
            pendingLateAdjustmentCents = json.int("pending_late_adjustment_cents"),
        )
    }
}

data class WeekClose(
    val id: String?,
    val householdId: String,
    val weekStart: String,
    val surplusCents: Int,
    val outgoingDebtCents: Int,
    val outgoingCreditCents: Int?,
    val baseAllowanceCents: Int?,
    val tempIncreaseCents: Int?,
    val lateAdjustmentCents: Int?,
    val debtPaymentCents: Int?,
    val createdAt: String?,
) {
    companion object {
        fun fromJson(json: JSONObject) = WeekClose(
            id = json.optStringOrNull("id"),
            householdId = json.str("household_id"),
            weekStart = json.str("week_start"),
            surplusCents = json.int("surplus_cents"),
            outgoingDebtCents = json.int("outgoing_debt_cents"),
            outgoingCreditCents = json.intOrNull("outgoing_credit_cents"),
            baseAllowanceCents = json.intOrNull("base_allowance_cents"),
            tempIncreaseCents = json.intOrNull("temp_increase_cents"),
            lateAdjustmentCents = json.intOrNull("late_adjustment_cents"),
            debtPaymentCents = json.intOrNull("debt_payment_cents"),
            createdAt = json.optStringOrNull("created_at"),
        )
    }
}

// MARK: - Funds

data class FundRequest(
    val id: String,
    val householdId: String,
    val transactionId: String?,
    val requestedBy: String,
    val amountCents: Int,
    val note: String,
    val status: String,
    val remainderCents: Int,
    val decidedBy: String?,
    val decidedAt: String?,
    val createdAt: String,
) {
    companion object {
        const val SELECT_COLUMNS =
            "id,household_id,transaction_id,requested_by,amount_cents,note,status," +
                "remainder_cents,decided_by,decided_at,created_at"

        fun fromJson(json: JSONObject) = FundRequest(
            id = json.str("id"),
            householdId = json.str("household_id"),
            transactionId = json.optStringOrNull("transaction_id"),
            requestedBy = json.str("requested_by"),
            amountCents = json.int("amount_cents"),
            note = json.str("note"),
            status = json.str("status"),
            remainderCents = json.int("remainder_cents"),
            decidedBy = json.optStringOrNull("decided_by"),
            decidedAt = json.optStringOrNull("decided_at"),
            createdAt = json.str("created_at"),
        )
    }
}

data class EventFund(
    val id: String,
    val householdId: String,
    val name: String,
    val amountCents: Int,
    val durationType: String,
    val durationDays: Int?,
    val startsOn: String,
    val endsOn: String?,
    val status: String,
    val createdAt: String?,
    val kind: String,
) {
    companion object {
        const val SELECT_COLUMNS =
            "id,household_id,name,amount_cents,duration_type,duration_days,starts_on," +
                "ends_on,status,created_at,kind"

        fun fromJson(json: JSONObject) = EventFund(
            id = json.str("id"),
            householdId = json.str("household_id"),
            name = json.str("name"),
            amountCents = json.int("amount_cents"),
            durationType = json.str("duration_type"),
            durationDays = json.intOrNull("duration_days"),
            startsOn = json.str("starts_on"),
            endsOn = json.optStringOrNull("ends_on"),
            status = json.str("status"),
            createdAt = json.optStringOrNull("created_at"),
            kind = json.str("kind"),
        )
    }
}

data class FundLedgerEntry(
    val id: String?,
    val householdId: String,
    val kind: String,
    val amountCents: Int,
    val weekStart: String?,
    val requestId: String?,
    val note: String,
    val createdBy: String?,
    val createdAt: String?,
) {
    companion object {
        fun fromJson(json: JSONObject) = FundLedgerEntry(
            id = json.optStringOrNull("id"),
            householdId = json.str("household_id"),
            kind = json.str("kind"),
            amountCents = json.int("amount_cents"),
            weekStart = json.optStringOrNull("week_start"),
            requestId = json.optStringOrNull("request_id"),
            note = json.str("note"),
            createdBy = json.optStringOrNull("created_by"),
            createdAt = json.optStringOrNull("created_at"),
        )
    }
}

data class FundTopup(
    val id: String?,
    val householdId: String,
    val clientKey: String,
    val amountCents: Int,
    val shortfallCoveredCents: Int,
    val fundAddedCents: Int,
    val shortfallAfterCents: Int,
    val note: String,
    val createdBy: String?,
    val createdAt: String?,
    val status: String?,
) {
    companion object {
        fun fromJson(json: JSONObject) = FundTopup(
            id = json.optStringOrNull("id"),
            householdId = json.str("household_id"),
            clientKey = json.str("client_key"),
            amountCents = json.int("amount_cents"),
            shortfallCoveredCents = json.int("shortfall_covered_cents"),
            fundAddedCents = json.int("fund_added_cents"),
            shortfallAfterCents = json.int("shortfall_after_cents"),
            note = json.str("note"),
            createdBy = json.optStringOrNull("created_by"),
            createdAt = json.optStringOrNull("created_at"),
            status = json.optStringOrNull("status"),
        )
    }
}

data class AddFundMoneyResult(
    val amountCents: Int,
    val shortfallCoveredCents: Int,
    val fundAddedCents: Int,
    val shortfallAfterCents: Int,
    val replayed: Boolean,
    val status: String?,
) {
    companion object {
        fun fromJson(json: JSONObject) = AddFundMoneyResult(
            amountCents = json.int("amount_cents"),
            shortfallCoveredCents = json.int("shortfall_covered_cents"),
            fundAddedCents = json.int("fund_added_cents"),
            shortfallAfterCents = json.int("shortfall_after_cents"),
            replayed = json.bool("replayed"),
            status = json.optStringOrNull("status"),
        )
    }
}

data class SavingsLedgerEntry(
    val id: String?,
    val householdId: String,
    val kind: String,
    val amountCents: Int,
    val actualBalanceCents: Int?,
    val attestedBy: String?,
    val note: String,
    val createdAt: String?,
) {
    companion object {
        const val SELECT_COLUMNS =
            "id,household_id,kind,amount_cents,actual_balance_cents,attested_by,note,created_at"

        fun fromJson(json: JSONObject) = SavingsLedgerEntry(
            id = json.optStringOrNull("id"),
            householdId = json.str("household_id"),
            kind = json.str("kind"),
            amountCents = json.int("amount_cents"),
            actualBalanceCents = json.intOrNull("actual_balance_cents"),
            attestedBy = json.optStringOrNull("attested_by"),
            note = json.str("note"),
            createdAt = json.optStringOrNull("created_at"),
        )
    }
}

data class SetAsideWeekSnapshot(
    val householdId: String,
    val weekStart: String,
    val setAsideCents: Int,
    val mode: String,
) {
    companion object {
        fun fromJson(json: JSONObject) = SetAsideWeekSnapshot(
            householdId = json.str("household_id"),
            weekStart = json.str("week_start"),
            setAsideCents = json.int("set_aside_cents"),
            mode = json.str("mode"),
        )
    }
}

data class SurplusRelease(
    val id: String?,
    val householdId: String,
    val weekStart: String,
    val surplusCents: Int,
    val releaseDate: String,
    val status: String,
    val releasedCents: Int,
    val createdAt: String?,
    val closedAt: String?,
) {
    companion object {
        fun fromJson(json: JSONObject) = SurplusRelease(
            id = json.optStringOrNull("id"),
            householdId = json.str("household_id"),
            weekStart = json.str("week_start"),
            surplusCents = json.int("surplus_cents"),
            releaseDate = json.str("release_date"),
            status = json.str("status"),
            releasedCents = json.int("released_cents"),
            createdAt = json.optStringOrNull("created_at"),
            closedAt = json.optStringOrNull("closed_at"),
        )
    }
}

data class WeeklyBudgetTopup(
    val id: String,
    val householdId: String,
    val weekStart: String,
    val amountCents: Int,
    val createdBy: String?,
    val createdAt: String?,
) {
    companion object {
        fun fromJson(json: JSONObject) = WeeklyBudgetTopup(
            id = json.str("id"),
            householdId = json.str("household_id"),
            weekStart = json.str("week_start"),
            amountCents = json.int("amount_cents"),
            createdBy = json.optStringOrNull("created_by"),
            createdAt = json.optStringOrNull("created_at"),
        )
    }
}

// MARK: - Charity (Tzedaka) & debt

data class CharitySettings(
    val householdId: String,
    val defaultRateBp: Int,
    val updatedAt: String?,
) {
    companion object {
        fun fromJson(json: JSONObject) = CharitySettings(
            householdId = json.str("household_id"),
            defaultRateBp = json.int("default_rate_bp"),
            updatedAt = json.optStringOrNull("updated_at"),
        )
    }
}

data class CharityIncome(
    val id: String,
    val householdId: String,
    val sourceLabel: String,
    val amountCents: Int,
    val incomeDate: String,
    val rateBp: Int,
    val status: String,
    val replacesId: String?,
    val note: String,
    val createdBy: String?,
    val createdAt: String?,
    val transactionId: String?,
) {
    companion object {
        const val SELECT_COLUMNS =
            "id,household_id,source_label,amount_cents,income_date,rate_bp,status," +
                "replaces_id,note,created_by,created_at,transaction_id"

        fun fromJson(json: JSONObject) = CharityIncome(
            id = json.str("id"),
            householdId = json.str("household_id"),
            sourceLabel = json.str("source_label"),
            amountCents = json.int("amount_cents"),
            incomeDate = json.str("income_date"),
            rateBp = json.int("rate_bp"),
            status = json.str("status"),
            replacesId = json.optStringOrNull("replaces_id"),
            note = json.str("note"),
            createdBy = json.optStringOrNull("created_by"),
            createdAt = json.optStringOrNull("created_at"),
            transactionId = json.optStringOrNull("transaction_id"),
        )
    }
}

data class CharityCashGift(
    val id: String,
    val householdId: String,
    val amountCents: Int,
    val giftDate: String,
    val note: String,
    val status: String,
    val createdBy: String?,
    val createdAt: String?,
) {
    companion object {
        fun fromJson(json: JSONObject) = CharityCashGift(
            id = json.str("id"),
            householdId = json.str("household_id"),
            amountCents = json.int("amount_cents"),
            giftDate = json.str("gift_date"),
            note = json.str("note"),
            status = json.str("status"),
            createdBy = json.optStringOrNull("created_by"),
            createdAt = json.optStringOrNull("created_at"),
        )
    }
}

data class CharityIncomeResult(val incomeId: String, val rateBp: Int, val committedCents: Int) {
    companion object {
        fun fromJson(json: JSONObject) = CharityIncomeResult(
            incomeId = json.str("income_id"),
            rateBp = json.int("rate_bp"),
            committedCents = json.int("committed_cents"),
        )
    }
}

data class CharityCashGiftResult(val giftId: String, val givenCents: Int, val remainingCents: Int) {
    companion object {
        fun fromJson(json: JSONObject) = CharityCashGiftResult(
            giftId = json.str("gift_id"),
            givenCents = json.int("given_cents"),
            remainingCents = json.int("remaining_cents"),
        )
    }
}

data class CharityGiftResult(val transactionId: String, val replayed: Boolean) {
    companion object {
        fun fromJson(json: JSONObject) = CharityGiftResult(
            transactionId = json.str("transaction_id"),
            replayed = json.bool("replayed"),
        )
    }
}

/** Debt repayment rule. Mode: percent | fixed | off | all. */
data class DebtRule(
    val mode: String,
    val percentBp: Int,
    val fixedCents: Int,
) {
    companion object {
        const val MODE_PERCENT = "percent"
        const val MODE_FIXED = "fixed"
        const val MODE_OFF = "off"
        const val MODE_ALL = "all"

        fun fromJson(json: JSONObject) = DebtRule(
            mode = json.str("mode"),
            percentBp = json.int("percent_bp"),
            fixedCents = json.int("fixed_cents"),
        )
    }
}

data class DebtPayment(
    val id: String,
    val householdId: String,
    val amountCents: Int,
    val source: String,
    val weekStart: String,
    val note: String,
    val createdAt: String?,
) {
    companion object {
        fun fromJson(json: JSONObject) = DebtPayment(
            id = json.str("id"),
            householdId = json.str("household_id"),
            amountCents = json.int("amount_cents"),
            source = json.str("source"),
            weekStart = json.str("week_start"),
            note = json.str("note"),
            createdAt = json.optStringOrNull("created_at"),
        )
    }
}

data class DebtAdjustment(
    val id: String,
    val householdId: String,
    val amountCents: Int,
    val balanceAfterCents: Int,
    val kind: String,
    val weekStart: String,
    val note: String,
    val createdAt: String?,
) {
    companion object {
        fun fromJson(json: JSONObject) = DebtAdjustment(
            id = json.str("id"),
            householdId = json.str("household_id"),
            amountCents = json.int("amount_cents"),
            balanceAfterCents = json.int("balance_after_cents"),
            kind = json.str("kind"),
            weekStart = json.str("week_start"),
            note = json.str("note"),
            createdAt = json.optStringOrNull("created_at"),
        )
    }
}

// MARK: - Review queues

data class DuplicateCandidate(
    val id: String,
    val householdId: String,
    val canonicalTransactionId: String,
    val duplicateTransactionId: String,
    val reason: String,
    val merchantA: String,
    val merchantB: String,
    val status: String,
    val resolutionNote: String?,
    val resolvedBy: String?,
    val createdAt: String,
    val resolvedAt: String?,
) {
    companion object {
        fun fromJson(json: JSONObject) = DuplicateCandidate(
            id = json.str("id"),
            householdId = json.str("household_id"),
            canonicalTransactionId = json.str("canonical_transaction_id"),
            duplicateTransactionId = json.str("duplicate_transaction_id"),
            reason = json.str("reason"),
            merchantA = json.str("merchant_a"),
            merchantB = json.str("merchant_b"),
            status = json.str("status"),
            resolutionNote = json.optStringOrNull("resolution_note"),
            resolvedBy = json.optStringOrNull("resolved_by"),
            createdAt = json.str("created_at"),
            resolvedAt = json.optStringOrNull("resolved_at"),
        )
    }
}

object DuplicateResolutionActions {
    const val MERGE = "merge"
    const val SEPARATE = "separate"
}

data class P2PReviewItem(
    val id: String,
    val householdId: String,
    val transactionId: String,
    val status: String,
    val resolvedMethod: String?,
    val createdAt: String,
    val resolvedAt: String?,
) {
    companion object {
        const val SELECT_COLUMNS =
            "id,household_id,transaction_id,status,resolved_method,created_at,resolved_at"

        fun fromJson(json: JSONObject) = P2PReviewItem(
            id = json.str("id"),
            householdId = json.str("household_id"),
            transactionId = json.str("transaction_id"),
            status = json.str("status"),
            resolvedMethod = json.optStringOrNull("resolved_method"),
            createdAt = json.str("created_at"),
            resolvedAt = json.optStringOrNull("resolved_at"),
        )
    }
}

data class SplitAllocation(
    val id: String,
    val transactionId: String,
    val householdId: String,
    /** spending | tzedaka | excluded */
    val destination: String,
    val amountCents: Int,
    val sortOrder: Int,
    val createdAt: String,
) {
    companion object {
        const val SELECT_COLUMNS =
            "id,transaction_id,household_id,destination,amount_cents,sort_order,created_at"

        fun fromJson(json: JSONObject) = SplitAllocation(
            id = json.str("id"),
            transactionId = json.str("transaction_id"),
            householdId = json.str("household_id"),
            destination = json.str("destination"),
            amountCents = json.int("amount_cents"),
            sortOrder = json.int("sort_order"),
            createdAt = json.str("created_at"),
        )
    }
}

data class SplitRefundReviewItem(
    val id: String,
    val householdId: String,
    val refundTransactionId: String,
    val splitTransactionId: String,
    val amountCents: Int,
    val status: String,
    val decidedDestination: String?,
    val decidedAt: String?,
    val createdAt: String,
) {
    companion object {
        const val SELECT_COLUMNS =
            "id,household_id,refund_transaction_id,split_transaction_id,amount_cents," +
                "status,decided_destination,decided_at,created_at"

        fun fromJson(json: JSONObject) = SplitRefundReviewItem(
            id = json.str("id"),
            householdId = json.str("household_id"),
            refundTransactionId = json.str("refund_transaction_id"),
            splitTransactionId = json.str("split_transaction_id"),
            amountCents = json.int("amount_cents"),
            status = json.str("status"),
            decidedDestination = json.optStringOrNull("decided_destination"),
            decidedAt = json.optStringOrNull("decided_at"),
            createdAt = json.str("created_at"),
        )
    }
}

data class RefundDestinationDecision(
    val id: String,
    val householdId: String,
    val refundId: String,
    val destination: String,
    val fundId: String?,
    val decidedBy: String?,
    val decidedAt: String,
) {
    companion object {
        fun fromJson(json: JSONObject) = RefundDestinationDecision(
            id = json.str("id"),
            householdId = json.str("household_id"),
            refundId = json.str("refund_id"),
            destination = json.str("destination"),
            fundId = json.optStringOrNull("fund_id"),
            decidedBy = json.optStringOrNull("decided_by"),
            decidedAt = json.str("decided_at"),
        )
    }
}

data class RefundLinkDismissal(
    val id: String?,
    val householdId: String,
    val refundId: String,
    val purchaseId: String,
    val dismissedBy: String?,
    val dismissedAt: String?,
) {
    companion object {
        fun fromJson(json: JSONObject) = RefundLinkDismissal(
            id = json.optStringOrNull("id"),
            householdId = json.str("household_id"),
            refundId = json.str("refund_id"),
            purchaseId = json.str("purchase_id"),
            dismissedBy = json.optStringOrNull("dismissed_by"),
            dismissedAt = json.optStringOrNull("dismissed_at"),
        )
    }
}

data class HeldRefund(
    val id: String,
    val householdId: String,
    val refundTransactionId: String,
    val purchaseTransactionId: String?,
    val heldCents: Int,
    val status: String,
    val resolutionNote: String?,
    val createdAt: String?,
    val resolvedAt: String?,
) {
    companion object {
        fun fromJson(json: JSONObject) = HeldRefund(
            id = json.str("id"),
            householdId = json.str("household_id"),
            refundTransactionId = json.str("refund_transaction_id"),
            purchaseTransactionId = json.optStringOrNull("purchase_transaction_id"),
            heldCents = json.int("held_cents"),
            status = json.str("status"),
            resolutionNote = json.optStringOrNull("resolution_note"),
            createdAt = json.optStringOrNull("created_at"),
            resolvedAt = json.optStringOrNull("resolved_at"),
        )
    }
}

object HeldRefundActions {
    const val RELEASE = "release"
    const val RESOLVE = "resolve"
    const val WRITE_OFF = "write_off"
}

data class MerchantRuleConflict(
    val id: String,
    val householdId: String,
    val ruleAId: String,
    val ruleBId: String,
    val reason: String,
    val status: String,
    val createdAt: String?,
    val resolvedAt: String?,
) {
    companion object {
        fun fromJson(json: JSONObject) = MerchantRuleConflict(
            id = json.str("id"),
            householdId = json.str("household_id"),
            ruleAId = json.str("rule_a_id"),
            ruleBId = json.str("rule_b_id"),
            reason = json.str("reason"),
            status = json.str("status"),
            createdAt = json.optStringOrNull("created_at"),
            resolvedAt = json.optStringOrNull("resolved_at"),
        )
    }
}

// MARK: - Notices

data class LateChargeNotice(
    val id: String,
    val householdId: String,
    val weekStart: String,
    val oldOutgoingDebtCents: Int,
    val newOutgoingDebtCents: Int,
    val oldSurplusCents: Int,
    val newSurplusCents: Int,
    val debtPaymentBeforeCents: Int,
    val debtPaymentAfterCents: Int,
    /** Raw `late_charges` JSON array, kept unparsed for the UI. */
    val lateChargesJson: String?,
    val createdAt: String?,
    val dismissedAt: String?,
) {
    companion object {
        const val SELECT_COLUMNS =
            "id,household_id,week_start,old_outgoing_debt_cents,new_outgoing_debt_cents," +
                "old_surplus_cents,new_surplus_cents,debt_payment_before_cents," +
                "debt_payment_after_cents,late_charges,created_at,dismissed_at"

        fun fromJson(json: JSONObject) = LateChargeNotice(
            id = json.str("id"),
            householdId = json.str("household_id"),
            weekStart = json.str("week_start"),
            oldOutgoingDebtCents = json.int("old_outgoing_debt_cents"),
            newOutgoingDebtCents = json.int("new_outgoing_debt_cents"),
            oldSurplusCents = json.int("old_surplus_cents"),
            newSurplusCents = json.int("new_surplus_cents"),
            debtPaymentBeforeCents = json.int("debt_payment_before_cents"),
            debtPaymentAfterCents = json.int("debt_payment_after_cents"),
            lateChargesJson = json.optJSONArray("late_charges")?.toString(),
            createdAt = json.optStringOrNull("created_at"),
            dismissedAt = json.optStringOrNull("dismissed_at"),
        )
    }
}

data class SurplusNotice(
    val id: String,
    val householdId: String,
    val weekStart: String,
    val surplusCents: Int,
    val amountCents: Int,
    val shortfallCents: Int,
    val destination: String,
    val destinationFundId: String?,
    val destinationName: String,
    val fellBack: Boolean,
    val fallbackReason: String?,
    val dismissedAt: String?,
    val createdAt: String?,
) {
    companion object {
        const val SELECT_COLUMNS =
            "id,household_id,week_start,surplus_cents,amount_cents,shortfall_cents," +
                "destination,destination_fund_id,destination_name,fell_back," +
                "fallback_reason,dismissed_at,created_at"

        fun fromJson(json: JSONObject) = SurplusNotice(
            id = json.str("id"),
            householdId = json.str("household_id"),
            weekStart = json.str("week_start"),
            surplusCents = json.int("surplus_cents"),
            amountCents = json.int("amount_cents"),
            shortfallCents = json.int("shortfall_cents"),
            destination = json.str("destination"),
            destinationFundId = json.optStringOrNull("destination_fund_id"),
            destinationName = json.str("destination_name"),
            fellBack = json.bool("fell_back"),
            fallbackReason = json.optStringOrNull("fallback_reason"),
            dismissedAt = json.optStringOrNull("dismissed_at"),
            createdAt = json.optStringOrNull("created_at"),
        )
    }
}

/** One late charge inside a money-move notice's `detail.late_charges`. */
data class MoneyMoveLateCharge(
    val id: String,
    val merchant: String,
    val amountCents: Int,
    val date: String,
    val kind: String,
) {
    companion object {
        fun fromJson(json: JSONObject) = MoneyMoveLateCharge(
            id = json.str("id"),
            merchant = json.str("merchant"),
            amountCents = json.int("amount_cents"),
            date = json.str("date"),
            kind = json.str("kind"),
        )
    }
}

/**
 * The `detail` jsonb on a money-move notice (iOS `MoneyMoveDetail`):
 * only the fields the kind carries; everything optional so an
 * older/newer server row still decodes.
 */
data class MoneyMoveDetail(
    val destination: String? = null,
    val destinationFundId: String? = null,
    val surplusCents: Int? = null,
    val shortfallCents: Int? = null,
    val fellBack: Boolean? = null,
    val fallbackReason: String? = null,
    val oldOutgoingDebtCents: Int? = null,
    val newOutgoingDebtCents: Int? = null,
    val lateCharges: List<MoneyMoveLateCharge>? = null,
) {
    companion object {
        fun fromJson(json: JSONObject) = MoneyMoveDetail(
            destination = json.optStringOrNull("destination"),
            destinationFundId = json.optStringOrNull("destination_fund_id"),
            surplusCents = json.intOrNull("surplus_cents"),
            shortfallCents = json.intOrNull("shortfall_cents"),
            fellBack = json.boolOrNull("fell_back"),
            fallbackReason = json.optStringOrNull("fallback_reason"),
            oldOutgoingDebtCents = json.intOrNull("old_outgoing_debt_cents"),
            newOutgoingDebtCents = json.intOrNull("new_outgoing_debt_cents"),
            lateCharges = json.optJSONArray("late_charges")?.let { array ->
                List(array.length()) { index ->
                    MoneyMoveLateCharge.fromJson(array.optJSONObject(index) ?: JSONObject())
                }
            },
        )
    }
}

data class MoneyMoveNotice(
    val id: String,
    val householdId: String,
    val eventKey: String,
    val kind: String,
    val weekStart: String,
    val amountCents: Int,
    val fromName: String,
    val toName: String,
    /** Raw `detail` JSON object, kept unparsed for the UI. */
    val detailJson: String?,
    val sourceId: String?,
    val createdAt: String?,
    val dismissedAt: String?,
    /** Parsed [detailJson] (iOS `MoneyMoveDetail`); null when absent. */
    val detail: MoneyMoveDetail? = null,
) {
    companion object {
        const val SELECT_COLUMNS =
            "id,household_id,event_key,kind,week_start,amount_cents,from_name,to_name," +
                "detail,source_id,created_at,dismissed_at"

        fun fromJson(json: JSONObject) = MoneyMoveNotice(
            id = json.str("id"),
            householdId = json.str("household_id"),
            eventKey = json.str("event_key"),
            kind = json.str("kind"),
            weekStart = json.str("week_start"),
            amountCents = json.int("amount_cents"),
            fromName = json.str("from_name"),
            toName = json.str("to_name"),
            detailJson = json.optJSONObject("detail")?.toString(),
            sourceId = json.optStringOrNull("source_id"),
            createdAt = json.optStringOrNull("created_at"),
            dismissedAt = json.optStringOrNull("dismissed_at"),
            detail = json.optJSONObject("detail")?.let(MoneyMoveDetail::fromJson),
        )
    }
}

data class RestorationEntry(
    val id: String?,
    val householdId: String,
    val weekStart: String,
    val purchaseTransactionId: String?,
    val refundTransactionId: String,
    val restoredSurplusCents: Int,
    val debtReductionCents: Int,
    val fundCreditCents: Int,
    val createdAt: String?,
) {
    companion object {
        fun fromJson(json: JSONObject) = RestorationEntry(
            id = json.optStringOrNull("id"),
            householdId = json.str("household_id"),
            weekStart = json.str("week_start"),
            purchaseTransactionId = json.optStringOrNull("purchase_transaction_id"),
            refundTransactionId = json.str("refund_transaction_id"),
            restoredSurplusCents = json.int("restored_surplus_cents"),
            debtReductionCents = json.int("debt_reduction_cents"),
            fundCreditCents = json.int("fund_credit_cents"),
            createdAt = json.optStringOrNull("created_at"),
        )
    }
}

// MARK: - Merchants, expenses, calculator

data class MerchantRule(
    val id: String,
    val householdId: String,
    val patternText: String,
    val matchType: String,
    val displayName: String,
    val fixedKind: String?,
    val p2pMethod: String?,
    val expenseFrequency: String?,
    val scopeSuffixes: List<String>?,
    val iconDomain: String?,
    val createdAt: String?,
    val sourceMerchant: String?,
) {
    companion object {
        fun fromJson(json: JSONObject) = MerchantRule(
            id = json.str("id"),
            householdId = json.str("household_id"),
            patternText = json.str("pattern_text"),
            matchType = json.str("match_type"),
            displayName = json.str("display_name"),
            fixedKind = json.optStringOrNull("fixed_kind"),
            p2pMethod = json.optStringOrNull("p2p_method"),
            expenseFrequency = json.optStringOrNull("expense_frequency"),
            scopeSuffixes = json.stringList("scope_suffixes"),
            iconDomain = json.optStringOrNull("icon_domain"),
            createdAt = json.optStringOrNull("created_at"),
            sourceMerchant = json.optStringOrNull("source_merchant"),
        )
    }
}

data class MerchantAlias(
    val id: String?,
    val householdId: String,
    val nameA: String,
    val nameB: String,
    val confirmedBy: String?,
    val createdAt: String?,
) {
    companion object {
        fun fromJson(json: JSONObject) = MerchantAlias(
            id = json.optStringOrNull("id"),
            householdId = json.str("household_id"),
            nameA = json.str("name_a"),
            nameB = json.str("name_b"),
            confirmedBy = json.optStringOrNull("confirmed_by"),
            createdAt = json.optStringOrNull("created_at"),
        )
    }
}

data class MerchantSeparation(
    val householdId: String,
    val nameA: String,
    val nameB: String,
    val decidedAt: String?,
) {
    companion object {
        fun fromJson(json: JSONObject) = MerchantSeparation(
            householdId = json.str("household_id"),
            nameA = json.str("name_a"),
            nameB = json.str("name_b"),
            decidedAt = json.optStringOrNull("decided_at"),
        )
    }
}

data class CuratedMerchantDomain(val keyword: String, val domain: String) {
    companion object {
        fun fromJson(json: JSONObject) = CuratedMerchantDomain(
            keyword = json.str("keyword"),
            domain = json.str("domain"),
        )
    }
}

data class FoundMerchantDomainLookup(val merchantKey: String, val domain: String) {
    companion object {
        fun fromJson(json: JSONObject) = FoundMerchantDomainLookup(
            merchantKey = json.str("merchant_key"),
            domain = json.str("domain"),
        )
    }
}

data class RenameTransactionResult(val renamedCount: Int, val ruleId: String) {
    companion object {
        fun fromJson(json: JSONObject) = RenameTransactionResult(
            renamedCount = json.int("renamed_count"),
            ruleId = json.str("rule_id"),
        )
    }
}

data class RecurringExpense(
    val id: String,
    val householdId: String,
    val transactionId: String?,
    val name: String,
    val amountCents: Int,
    val frequency: String,
    val createdAt: String?,
) {
    companion object {
        const val SELECT_COLUMNS =
            "id,household_id,transaction_id,name,amount_cents,frequency,created_at"

        fun fromJson(json: JSONObject) = RecurringExpense(
            id = json.str("id"),
            householdId = json.str("household_id"),
            transactionId = json.optStringOrNull("transaction_id"),
            name = json.str("name"),
            amountCents = json.int("amount_cents"),
            frequency = json.str("frequency"),
            createdAt = json.optStringOrNull("created_at"),
        )
    }
}

data class CalculatorIncomeRow(
    val id: String,
    val householdId: String,
    val name: String,
    val amountCents: Int,
    val frequency: String,
    val createdAt: String?,
) {
    companion object {
        const val SELECT_COLUMNS = "id,household_id,name,amount_cents,frequency,created_at"

        fun fromJson(json: JSONObject) = CalculatorIncomeRow(
            id = json.str("id"),
            householdId = json.str("household_id"),
            name = json.str("name"),
            amountCents = json.int("amount_cents"),
            frequency = json.str("frequency"),
            createdAt = json.optStringOrNull("created_at"),
        )
    }
}

// MARK: - Bank & email connections

/** One row of the `plaid_items_public` view — no token, no cursor. */
data class PlaidItemPublic(
    val id: String,
    val householdId: String,
    val plaidItemId: String,
    val institutionName: String?,
    val institutionId: String?,
    /** active | disconnected */
    val status: String,
    val lastSyncAt: String?,
    val createdAt: String,
) {
    companion object {
        const val SELECT_COLUMNS =
            "id,household_id,plaid_item_id,institution_name,institution_id,status," +
                "last_sync_at,created_at"

        fun fromJson(json: JSONObject) = PlaidItemPublic(
            id = json.str("id"),
            householdId = json.str("household_id"),
            plaidItemId = json.str("plaid_item_id"),
            institutionName = json.optStringOrNull("institution_name"),
            institutionId = json.optStringOrNull("institution_id"),
            status = json.str("status"),
            lastSyncAt = json.optStringOrNull("last_sync_at"),
            createdAt = json.str("created_at"),
        )
    }
}

data class PlaidAccount(
    val id: String,
    val householdId: String,
    val plaidItemId: String,
    val plaidAccountId: String,
    val name: String?,
    val mask: String?,
    val type: String?,
    val subtype: String?,
    val disconnectedAt: String?,
    val createdAt: String?,
    val updatedAt: String?,
) {
    companion object {
        const val SELECT_COLUMNS =
            "id,household_id,plaid_item_id,plaid_account_id,name,mask,type,subtype," +
                "disconnected_at,created_at,updated_at"

        fun fromJson(json: JSONObject) = PlaidAccount(
            id = json.str("id"),
            householdId = json.str("household_id"),
            plaidItemId = json.str("plaid_item_id"),
            plaidAccountId = json.str("plaid_account_id"),
            name = json.optStringOrNull("name"),
            mask = json.optStringOrNull("mask"),
            type = json.optStringOrNull("type"),
            subtype = json.optStringOrNull("subtype"),
            disconnectedAt = json.optStringOrNull("disconnected_at"),
            createdAt = json.optStringOrNull("created_at"),
            updatedAt = json.optStringOrNull("updated_at"),
        )
    }
}

data class AccountNickname(
    val id: String?,
    val householdId: String,
    val plaidItemId: String,
    val plaidAccountId: String,
    val cardSuffix: String?,
    val nickname: String?,
) {
    companion object {
        fun fromJson(json: JSONObject) = AccountNickname(
            id = json.optStringOrNull("id"),
            householdId = json.str("household_id"),
            plaidItemId = json.str("plaid_item_id"),
            plaidAccountId = json.str("plaid_account_id"),
            cardSuffix = json.optStringOrNull("card_suffix"),
            nickname = json.optStringOrNull("nickname"),
        )
    }
}

data class EmailConnectionPublic(
    val id: String,
    val householdId: String,
    val provider: String,
    val emailAddress: String,
    val status: String,
    val lastPollAt: String?,
    val lastError: String?,
    val createdAt: String,
    val connectedAt: String?,
) {
    companion object {
        const val SELECT_COLUMNS =
            "id,household_id,provider,email_address,status,last_poll_at,last_error," +
                "created_at,connected_at"

        fun fromJson(json: JSONObject) = EmailConnectionPublic(
            id = json.str("id"),
            householdId = json.str("household_id"),
            provider = json.str("provider"),
            emailAddress = json.str("email_address"),
            status = json.str("status"),
            lastPollAt = json.optStringOrNull("last_poll_at"),
            lastError = json.optStringOrNull("last_error"),
            createdAt = json.str("created_at"),
            connectedAt = json.optStringOrNull("connected_at"),
        )
    }
}

data class AuditLogEntry(
    val id: String,
    val householdId: String,
    val actor: String?,
    val actorName: String,
    val action: String,
    val detail: String,
    val createdAt: String,
) {
    companion object {
        const val SELECT_COLUMNS = "id,household_id,actor,actor_name,action,detail,created_at"

        fun fromJson(json: JSONObject) = AuditLogEntry(
            id = json.str("id"),
            householdId = json.str("household_id"),
            actor = json.optStringOrNull("actor"),
            actorName = json.str("actor_name"),
            action = json.str("action"),
            detail = json.str("detail"),
            createdAt = json.str("created_at"),
        )
    }
}

/** Per-user notification settings; a missing row/column means all on. */
data class NotificationPreferences(
    val notificationsEnabled: Boolean = true,
    val weekClosed: Boolean = true,
    val newWeek: Boolean = true,
    val overBudget: Boolean = true,
    val newPurchase: Boolean = true,
    val newIncome: Boolean = true,
    val newCharity: Boolean = true,
    val monthlyStatement: Boolean = true,
    val memberJoined: Boolean = true,
    val memberLeft: Boolean = true,
    val gmailExpiring: Boolean = true,
    val fundRequest: Boolean = true,
    val needsReview: Boolean = true,
    val largePurchase: Boolean = true,
    val bankBroken: Boolean = true,
    val budgetIncreased: Boolean = true,
) {
    companion object {
        const val SELECT_COLUMNS =
            "notifications_enabled,week_closed,new_week,over_budget,new_purchase," +
                "new_income,new_charity,monthly_statement,member_joined,member_left," +
                "gmail_expiring,fund_request,needs_review,large_purchase,bank_broken," +
                "budget_increased"

        val ALL_ON = NotificationPreferences()

        fun fromJson(json: JSONObject) = NotificationPreferences(
            notificationsEnabled = json.bool("notifications_enabled", true),
            weekClosed = json.bool("week_closed", true),
            newWeek = json.bool("new_week", true),
            overBudget = json.bool("over_budget", true),
            newPurchase = json.bool("new_purchase", true),
            newIncome = json.bool("new_income", true),
            newCharity = json.bool("new_charity", true),
            monthlyStatement = json.bool("monthly_statement", true),
            memberJoined = json.bool("member_joined", true),
            memberLeft = json.bool("member_left", true),
            gmailExpiring = json.bool("gmail_expiring", true),
            fundRequest = json.bool("fund_request", true),
            needsReview = json.bool("needs_review", true),
            largePurchase = json.bool("large_purchase", true),
            bankBroken = json.bool("bank_broken", true),
            budgetIncreased = json.bool("budget_increased", true),
        )
    }
}
