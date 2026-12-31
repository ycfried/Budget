package com.getstag.app.data

import org.json.JSONArray
import org.json.JSONObject
import java.time.LocalDate

/**
 * PostgREST RPC calls (`POST <base>/rest/v1/rpc/<name>`), mirroring
 * iOS `RPCs.swift`: one typed function per RPC, exact SQL parameter
 * names (PostgREST matches arguments by name). Server refusal text
 * is carried through unchanged via [StageException].
 *
 * Null vs absent matters and is preserved per-RPC as in iOS: most
 * optional parameters are sent as explicit JSON null; a few
 * (`p_confirm_closed_week`, destination `p_fund_id`, clear-debt
 * amounts, set-aside `p_mode`) are OMITTED when unset so older
 * servers without the argument keep working.
 */
class RpcClient internal constructor(
    private val config: SupabaseConfig,
    private val tokenProvider: suspend () -> String,
    private val transport: HttpTransport,
) {
    // MARK: Transport

    /** Raw RPC call; returns the response body ("" for void RPCs). */
    suspend fun callRaw(name: String, params: JSONObject): String {
        val token = tokenProvider()
        val response = transport.send(
            HttpRequest(
                method = "POST",
                url = "${config.restBaseUrl}/rpc/$name",
                headers = mapOf(
                    "Content-Type" to "application/json",
                    "Accept" to "application/json",
                    "apikey" to config.anonKey,
                    "Authorization" to "Bearer $token",
                ),
                body = params.toString(),
            ),
        )
        if (!response.isSuccess) {
            throw StageException.fromHttpResponse(response.status, response.body)
        }
        return response.body
    }

    suspend fun callVoid(name: String, params: JSONObject) {
        callRaw(name, params)
    }

    suspend fun callObject(name: String, params: JSONObject): JSONObject =
        callRaw(name, params).toJsonObjectOrNull()
            ?: throw StageException.DecodingError("Could not read the result of $name.")

    suspend fun callArray(name: String, params: JSONObject): List<JSONObject> = try {
        JSONArray(callRaw(name, params)).objects()
    } catch (_: Exception) {
        throw StageException.DecodingError("Could not read the result of $name.")
    }

    /** Scalar string/uuid result (JSON string, quotes stripped). */
    suspend fun callString(name: String, params: JSONObject): String {
        val body = callRaw(name, params).trim()
        return try {
            JSONArray("[$body]").optString(0)
        } catch (_: Exception) {
            throw StageException.DecodingError("Could not read the result of $name.")
        }
    }

    suspend fun callInt(name: String, params: JSONObject): Int =
        callRaw(name, params).trim().toIntOrNull()
            ?: throw StageException.DecodingError("Could not read the result of $name.")

    /** Nullable scalar: JSON `null` (or empty) reads as null, not an error. */
    suspend fun callNullableString(name: String, params: JSONObject): String? {
        val body = callRaw(name, params).trim()
        if (body.isEmpty() || body == "null") return null
        return try {
            JSONArray("[$body]").optString(0).takeIf { it.isNotEmpty() }
        } catch (_: Exception) {
            throw StageException.DecodingError("Could not read the result of $name.")
        }
    }

    private fun JSONObject.putConfirm(confirmClosedWeek: Boolean): JSONObject =
        apply { if (confirmClosedWeek) put("p_confirm_closed_week", true) }

    // MARK: Household create / join / members

    /**
     * `create_household(p_name, p_invitation_code)` — invite-only:
     * creating needs an invitation code from STAGE (trimmed only;
     * the server normalizes). Plain refusals surface exactly via
     * [CreateHouseholdInvitation]. Returns the new household id;
     * the caller is its admin/owner.
     */
    suspend fun createHousehold(name: String, invitationCode: String): String = callString(
        "create_household",
        jsonBody(
            "p_name" to name,
            "p_invitation_code" to CreateHouseholdInvitation.trimmedCode(invitationCode),
        ),
    )

    /**
     * `join_household_by_code(code)` — the household owner's invite
     * code. Returns the household id, or null when the code is
     * invalid (the function logs the attempt and returns NULL).
     * Too many failures throw [StageException.RateLimited].
     */
    suspend fun joinHouseholdByCode(code: String): String? =
        callNullableString("join_household_by_code", jsonBody("code" to code))

    /** Every member of the caller's own household, in join order. */
    suspend fun listHouseholdMembers(): List<MemberListRow> =
        callArray("list_household_members", JSONObject()).map(MemberListRow::fromJson)

    /** Owner only; never yourself. */
    suspend fun removeHouseholdMember(userId: String) {
        callVoid("remove_household_member", jsonBody("p_user_id" to userId))
    }

    suspend fun setHouseholdMemberRole(userId: String, role: String) {
        callVoid(
            "set_household_member_role",
            jsonBody("p_user_id" to userId, "p_role" to role),
        )
    }

    suspend fun renameHousehold(householdId: String, name: String): String = callString(
        "rename_household",
        jsonBody("p_household_id" to householdId, "p_name" to name),
    )

    suspend fun syncMyDisplayName(name: String) {
        callVoid("sync_my_display_name", jsonBody("p_display_name" to name))
    }

    // MARK: Transaction mutations

    /**
     * Admin only. Valid kinds: see [TransactionKinds.RECLASSIFIABLE]
     * — never send charity here; use [markTransactionCharity].
     */
    suspend fun reclassifyTransaction(
        txnId: String,
        newKind: String,
        reason: String,
        confirmClosedWeek: Boolean = false,
    ) {
        callVoid(
            "reclassify_transaction",
            jsonBody("txn_id" to txnId, "new_kind" to newKind, "reason" to reason)
                .putConfirm(confirmClosedWeek),
        )
    }

    suspend fun excludeTransaction(
        txnId: String,
        reason: String,
        confirmClosedWeek: Boolean = false,
    ) {
        callVoid(
            "exclude_transaction",
            jsonBody("txn_id" to txnId, "reason" to reason).putConfirm(confirmClosedWeek),
        )
    }

    suspend fun restoreTransaction(txnId: String, confirmClosedWeek: Boolean = false) {
        callVoid(
            "restore_transaction",
            jsonBody("txn_id" to txnId).putConfirm(confirmClosedWeek),
        )
    }

    suspend fun forceRestoreTransaction(txnId: String) {
        callVoid("force_restore_transaction", jsonBody("txn_id" to txnId))
    }

    suspend fun deleteTransaction(transactionId: String) {
        callVoid("delete_transaction", jsonBody("p_transaction_id" to transactionId))
    }

    suspend fun markTransactionCharity(transactionId: String) {
        callVoid("mark_transaction_charity", jsonBody("p_transaction_id" to transactionId))
    }

    suspend fun setTransactionEventFund(transactionId: String, fundId: String?) {
        callVoid(
            "set_transaction_event_fund",
            jsonBody("p_transaction_id" to transactionId, "p_fund_id" to fundId),
        )
    }

    /** Null method clears the marker (the 'not_p2p' answer). */
    suspend fun setTransactionP2PMethod(transactionId: String, method: String?) {
        callVoid(
            "set_transaction_p2p_method",
            jsonBody("p_transaction_id" to transactionId, "p_method" to method),
        )
    }

    // MARK: Refunds

    suspend fun linkRefund(
        refundId: String,
        purchaseId: String,
        confirmClosedWeek: Boolean = false,
    ): String = callString(
        "link_refund",
        jsonBody("p_refund_id" to refundId, "p_purchase_id" to purchaseId)
            .putConfirm(confirmClosedWeek),
    )

    suspend fun unlinkRefund(refundId: String, confirmClosedWeek: Boolean = false) {
        callVoid(
            "unlink_refund",
            jsonBody("p_refund_id" to refundId).putConfirm(confirmClosedWeek),
        )
    }

    suspend fun dismissRefundLinkSuggestion(refundId: String, purchaseId: String) {
        callVoid(
            "dismiss_refund_link_suggestion",
            jsonBody("p_refund_id" to refundId, "p_purchase_id" to purchaseId),
        )
    }

    suspend fun decideRefundDestination(
        refundId: String,
        destination: String,
        fundId: String? = null,
        confirmClosedWeek: Boolean = false,
    ): String {
        val params = jsonBody("p_refund_id" to refundId, "p_destination" to destination)
        if (fundId != null) params.put("p_fund_id", fundId)
        return callString("decide_refund_destination", params.putConfirm(confirmClosedWeek))
    }

    suspend fun changeRefundDestination(
        refundId: String,
        destination: String?,
        fundId: String? = null,
        confirmClosedWeek: Boolean = false,
    ): String {
        val params = jsonBody("p_refund_id" to refundId)
        if (destination != null) params.put("p_destination", destination)
        if (fundId != null) params.put("p_fund_id", fundId)
        return callString("change_refund_destination", params.putConfirm(confirmClosedWeek))
    }

    suspend fun resolveHeldRefund(heldId: String, action: String, note: String) {
        callVoid(
            "resolve_held_refund",
            jsonBody("p_held_id" to heldId, "p_action" to action, "p_note" to note),
        )
    }

    // MARK: Review resolution

    suspend fun resolveDuplicateCandidate(
        candidateId: String,
        action: String,
        note: String,
        rememberAlias: Boolean,
        confirmClosedWeek: Boolean = false,
    ) {
        callVoid(
            "resolve_duplicate_candidate",
            jsonBody(
                "p_candidate_id" to candidateId,
                "p_action" to action,
                "p_note" to note,
                "p_remember_alias" to rememberAlias,
            ).putConfirm(confirmClosedWeek),
        )
    }

    suspend fun reopenDuplicateCandidate(candidateId: String) {
        callVoid("reopen_duplicate_candidate", jsonBody("p_candidate_id" to candidateId))
    }

    suspend fun resolveP2PReviewItem(itemId: String, method: String) {
        callVoid(
            "resolve_p2p_review_item",
            jsonBody("p_item_id" to itemId, "p_method" to method),
        )
    }

    suspend fun detectMerchantRuleConflicts(householdId: String): List<MerchantRuleConflict> =
        callArray(
            "detect_merchant_rule_conflicts",
            jsonBody("p_household_id" to householdId),
        ).map(MerchantRuleConflict::fromJson)

    suspend fun resolveMerchantRuleConflict(conflictId: String) {
        callVoid("resolve_merchant_rule_conflict", jsonBody("p_conflict_id" to conflictId))
    }

    suspend fun mergeMerchantRuleConflict(conflictId: String, winnerRuleId: String) {
        callVoid(
            "merge_merchant_rule_conflict",
            jsonBody("p_conflict_id" to conflictId, "p_winner_rule_id" to winnerRuleId),
        )
    }

    /** Parts: (destination, amountCents) — see [SplitDestinations]. */
    suspend fun setTransactionSplit(
        transactionId: String,
        parts: List<Pair<String, Int>>,
    ) {
        callVoid(
            "set_transaction_split",
            jsonBody(
                "p_transaction_id" to transactionId,
                "p_parts" to parts.map { (destination, amountCents) ->
                    mapOf("destination" to destination, "amount_cents" to amountCents)
                },
            ),
        )
    }

    suspend fun getTransactionSplit(transactionId: String): List<SplitAllocation> =
        callArray(
            "get_transaction_split",
            jsonBody("p_transaction_id" to transactionId),
        ).map(SplitAllocation::fromJson)

    suspend fun decideSplitRefundReview(reviewItemId: String, destination: String) {
        callVoid(
            "decide_split_refund_review",
            jsonBody("p_review_item_id" to reviewItemId, "p_destination" to destination),
        )
    }

    // MARK: Funds

    suspend fun approveAndAllocate(requestId: String, amountCents: Int, overrideReason: String?) {
        callVoid(
            "approve_and_allocate",
            jsonBody(
                "p_request_id" to requestId,
                "p_amount_cents" to amountCents,
                "p_override_reason" to overrideReason,
            ),
        )
    }

    suspend fun declineFundRequest(requestId: String) {
        callVoid("decline_fund_request", jsonBody("p_request_id" to requestId))
    }

    suspend fun allocateFund(
        householdId: String,
        amountCents: Int,
        note: String,
        overrideReason: String?,
    ) {
        callVoid(
            "allocate_fund",
            jsonBody(
                "p_household_id" to householdId,
                "p_amount_cents" to amountCents,
                "p_note" to note,
                "p_override_reason" to overrideReason,
            ),
        )
    }

    suspend fun returnFundToSpending(householdId: String, amountCents: Int, note: String) {
        callVoid(
            "return_fund_to_spending",
            jsonBody(
                "p_household_id" to householdId,
                "p_amount_cents" to amountCents,
                "p_note" to note,
            ),
        )
    }

    suspend fun addFundMoney(
        householdId: String,
        amountCents: Int,
        note: String,
        clientKey: String,
        confirmed: Boolean,
    ): AddFundMoneyResult = AddFundMoneyResult.fromJson(
        callObject(
            "add_fund_money",
            jsonBody(
                "p_household_id" to householdId,
                "p_amount_cents" to amountCents,
                "p_note" to note,
                "p_client_key" to clientKey,
                "p_confirmed" to confirmed,
            ),
        ),
    )

    suspend fun confirmFundTopup(topupId: String): AddFundMoneyResult =
        AddFundMoneyResult.fromJson(
            callObject("confirm_fund_topup", jsonBody("p_topup_id" to topupId)),
        )

    suspend fun reverseFundTopup(topupId: String): AddFundMoneyResult =
        AddFundMoneyResult.fromJson(
            callObject("reverse_fund_topup", jsonBody("p_topup_id" to topupId)),
        )

    suspend fun updateFundShortfall(householdId: String, shortfallCents: Int) {
        callVoid(
            "update_fund_shortfall",
            jsonBody("household_id" to householdId, "shortfall_cents" to shortfallCents),
        )
    }

    suspend fun createEventFund(
        householdId: String,
        name: String,
        amountCents: Int,
        durationType: String,
        durationDays: Int? = null,
        startsOn: String? = null,
        endsOn: String? = null,
    ): String = callString(
        "create_event_fund",
        jsonBody(
            "p_household_id" to householdId,
            "p_name" to name,
            "p_amount_cents" to amountCents,
            "p_duration_type" to durationType,
            "p_duration_days" to durationDays,
            "p_starts_on" to startsOn,
            "p_ends_on" to endsOn,
        ),
    )

    suspend fun updateEventFund(
        fundId: String,
        name: String? = null,
        amountCents: Int? = null,
        durationType: String? = null,
        durationDays: Int? = null,
        startsOn: String? = null,
        endsOn: String? = null,
    ) {
        callVoid(
            "update_event_fund",
            jsonBody(
                "p_fund_id" to fundId,
                "p_name" to name,
                "p_amount_cents" to amountCents,
                "p_duration_type" to durationType,
                "p_duration_days" to durationDays,
                "p_starts_on" to startsOn,
                "p_ends_on" to endsOn,
            ),
        )
    }

    suspend fun endEventFund(fundId: String) {
        callVoid("end_event_fund", jsonBody("p_fund_id" to fundId))
    }

    suspend fun deleteEventFund(fundId: String) {
        callVoid("delete_event_fund", jsonBody("p_fund_id" to fundId))
    }

    /** Returns the household's full fund-name map after the change. */
    suspend fun setFundName(householdId: String, fundKey: String, name: String): Map<String, String> {
        val result = callObject(
            "set_fund_name",
            jsonBody("p_household_id" to householdId, "p_fund_key" to fundKey, "p_name" to name),
        )
        return result.keys().asSequence().associateWith { result.optString(it) }
    }

    suspend fun setFundIcon(householdId: String, fundKey: String, icon: String): Map<String, String> {
        val result = callObject(
            "set_fund_icon",
            jsonBody("p_household_id" to householdId, "p_fund_key" to fundKey, "p_icon" to icon),
        )
        return result.keys().asSequence().associateWith { result.optString(it) }
    }

    suspend fun setFundProminence(
        householdId: String,
        fundKey: String,
        prominence: String,
    ): Map<String, String> {
        val result = callObject(
            "set_fund_prominence",
            jsonBody(
                "p_household_id" to householdId,
                "p_fund_key" to fundKey,
                "p_prominence" to prominence,
            ),
        )
        return result.keys().asSequence().associateWith { result.optString(it) }
    }

    suspend fun setFundHidden(
        householdId: String,
        fundKey: String,
        hidden: Boolean,
    ): Map<String, Boolean> {
        val result = callObject(
            "set_fund_hidden",
            jsonBody("p_household_id" to householdId, "p_fund_key" to fundKey, "p_hidden" to hidden),
        )
        return result.keys().asSequence().associateWith { result.optBoolean(it) }
    }

    // MARK: Allowance, set-aside, surplus, notices

    suspend fun setBaseAllowance(householdId: String, cents: Int) {
        callVoid(
            "set_base_allowance",
            jsonBody("p_household_id" to householdId, "p_cents" to cents),
        )
    }

    /** [mode] is 'on' | 'off'; null omits it (mode unchanged). */
    suspend fun setWeeklySetAside(householdId: String, cents: Int, mode: String? = null) {
        val params = jsonBody("p_household_id" to householdId, "p_cents" to cents)
        if (mode != null) params.put("p_mode", mode)
        callVoid("set_weekly_set_aside", params)
    }

    suspend fun addToWeeklyBudget(householdId: String, weekStart: String, amountCents: Int): Int =
        callInt(
            "add_to_weekly_budget",
            jsonBody(
                "p_household_id" to householdId,
                "p_week_start" to weekStart,
                "p_amount_cents" to amountCents,
            ),
        )

    /** [weekStart] must be a Sunday; amount is the week's NEW total. */
    suspend fun setWeeklyAllowanceOverride(
        householdId: String,
        weekStart: String,
        allowanceCents: Int,
    ) {
        callVoid(
            "set_weekly_allowance_override",
            jsonBody(
                "p_household_id" to householdId,
                "p_week_start" to weekStart,
                "p_allowance_cents" to allowanceCents,
            ),
        )
    }

    /** Repeat the override for [weeks] (1–4) consecutive Sunday weeks. */
    suspend fun setWeeklyAllowanceOverrideWeeks(
        householdId: String,
        firstWeekStart: String,
        allowanceCents: Int,
        weeks: Int,
    ) {
        for (weekStart in sundayWeeks(firstWeekStart, weeks)) {
            setWeeklyAllowanceOverride(householdId, weekStart, allowanceCents)
        }
    }

    suspend fun removeWeeklyAllowanceOverride(householdId: String, weekStart: String) {
        callVoid(
            "remove_weekly_allowance_override",
            jsonBody("p_household_id" to householdId, "p_week_start" to weekStart),
        )
    }

    suspend fun removeWeeklyAllowanceOverrideWeeks(
        householdId: String,
        firstWeekStart: String,
        weeks: Int,
    ) {
        for (weekStart in sundayWeeks(firstWeekStart, weeks)) {
            removeWeeklyAllowanceOverride(householdId, weekStart)
        }
    }

    private fun sundayWeeks(firstWeekStart: String, weeks: Int): List<String> {
        val first = try {
            LocalDate.parse(firstWeekStart)
        } catch (_: Exception) {
            throw StageException.ValidationFailed(
                "week_start must be a Sunday date (YYYY-MM-DD)",
            )
        }
        val count = weeks.coerceIn(1, 4)
        return (0 until count).map { first.plusDays(it * 7L).toString() }
    }

    suspend fun setSurplusDestination(
        householdId: String,
        destination: String,
        fundId: String? = null,
    ): String {
        val params = jsonBody("p_household_id" to householdId, "p_destination" to destination)
        if (fundId != null) params.put("p_fund_id", fundId)
        return callString("set_surplus_destination", params)
    }

    suspend fun dismissSurplusNotice(noticeId: String) {
        callVoid("dismiss_surplus_notice", jsonBody("p_notice_id" to noticeId))
    }

    suspend fun dismissLateChargeNotice(noticeId: String) {
        callVoid("dismiss_late_charge_notice", jsonBody("p_notice_id" to noticeId))
    }

    suspend fun syncMoneyMoveNotices(householdId: String): Int =
        callInt("sync_money_move_notices", jsonBody("p_household_id" to householdId))

    suspend fun dismissMoneyMoveNotices(noticeIds: List<String>) {
        callVoid("dismiss_money_move_notices", jsonBody("p_notice_ids" to noticeIds))
    }

    suspend fun setLargePurchaseThreshold(householdId: String, thresholdCents: Int) {
        callVoid(
            "set_large_purchase_threshold",
            jsonBody("p_household_id" to householdId, "p_threshold_cents" to thresholdCents),
        )
    }

    // MARK: Charity

    suspend fun setCharityDefaultRate(householdId: String, rateBp: Int) {
        callVoid(
            "set_charity_default_rate",
            jsonBody("p_household_id" to householdId, "p_rate_bp" to rateBp),
        )
    }

    suspend fun recordCharityIncome(
        householdId: String,
        amountCents: Int,
        incomeDate: String,
        sourceLabel: String,
        rateBp: Int?,
        note: String,
        createTransaction: Boolean = false,
    ): CharityIncomeResult = CharityIncomeResult.fromJson(
        callObject(
            "record_charity_income",
            jsonBody(
                "p_household_id" to householdId,
                "p_amount_cents" to amountCents,
                "p_income_date" to incomeDate,
                "p_source_label" to sourceLabel,
                "p_note" to note,
                "p_create_transaction" to createTransaction,
                "p_rate_bp" to rateBp,
            ),
        ),
    )

    suspend fun correctCharityIncome(
        incomeId: String,
        amountCents: Int,
        incomeDate: String,
        sourceLabel: String,
        rateBp: Int?,
        note: String,
    ): CharityIncomeResult = CharityIncomeResult.fromJson(
        callObject(
            "correct_charity_income",
            jsonBody(
                "p_income_id" to incomeId,
                "p_amount_cents" to amountCents,
                "p_income_date" to incomeDate,
                "p_source_label" to sourceLabel,
                "p_note" to note,
                "p_rate_bp" to rateBp,
            ),
        ),
    )

    suspend fun reverseCharityIncome(incomeId: String): CharityIncomeResult =
        CharityIncomeResult.fromJson(
            callObject("reverse_charity_income", jsonBody("p_income_id" to incomeId)),
        )

    suspend fun recordCharityCashGift(
        householdId: String,
        amountCents: Int,
        giftDate: String,
        note: String,
    ): CharityCashGiftResult = CharityCashGiftResult.fromJson(
        callObject(
            "record_charity_cash_gift",
            jsonBody(
                "p_household_id" to householdId,
                "p_amount_cents" to amountCents,
                "p_gift_date" to giftDate,
                "p_note" to note,
            ),
        ),
    )

    suspend fun reverseCharityCashGift(giftId: String): CharityCashGiftResult =
        CharityCashGiftResult.fromJson(
            callObject("reverse_charity_cash_gift", jsonBody("p_gift_id" to giftId)),
        )

    suspend fun recordCharityGift(
        householdId: String,
        merchant: String,
        amountCents: Int,
        date: String,
        cardSuffix: String,
        note: String,
        dedupeHash: String,
        clientKey: String,
    ): CharityGiftResult = CharityGiftResult.fromJson(
        callObject(
            "record_charity_gift",
            jsonBody(
                "p_household_id" to householdId,
                "p_merchant" to merchant,
                "p_amount_cents" to amountCents,
                "p_date" to date,
                "p_card_suffix" to cardSuffix,
                "p_note" to note,
                "p_dedupe_hash" to dedupeHash,
                "p_client_key" to clientKey,
            ),
        ),
    )

    // MARK: Debt

    suspend fun debtBalanceCents(householdId: String): Int =
        callInt("debt_balance_cents", jsonBody("p_household_id" to householdId))

    suspend fun setDebtRepaymentRule(householdId: String, rule: DebtRule) {
        callVoid(
            "set_debt_repayment_rule",
            jsonBody(
                "p_household_id" to householdId,
                "p_mode" to rule.mode,
                "p_percent_bp" to rule.percentBp,
                "p_fixed_cents" to rule.fixedCents,
            ),
        )
    }

    suspend fun payDebtFromFund(
        householdId: String,
        amountCents: Int,
        note: String,
        overrideReason: String?,
    ): Int = callInt(
        "pay_debt_from_fund",
        jsonBody(
            "p_household_id" to householdId,
            "p_amount_cents" to amountCents,
            "p_note" to note,
            "p_override_reason" to overrideReason,
        ),
    )

    suspend fun payDebtFromAllowance(
        householdId: String,
        amountCents: Int,
        note: String,
        availableCents: Int,
    ): Int = callInt(
        "pay_debt_from_allowance",
        jsonBody(
            "p_household_id" to householdId,
            "p_amount_cents" to amountCents,
            "p_note" to note,
            "p_available_cents" to availableCents,
        ),
    )

    suspend fun transferAllowanceToFund(
        householdId: String,
        amountCents: Int,
        note: String,
        availableCents: Int,
    ): Int = callInt(
        "transfer_allowance_to_fund",
        jsonBody(
            "p_household_id" to householdId,
            "p_amount_cents" to amountCents,
            "p_note" to note,
            "p_available_cents" to availableCents,
        ),
    )

    suspend fun clearDebt(
        householdId: String,
        note: String,
        amountCents: Int? = null,
        percentBp: Int? = null,
    ): Int {
        val params = jsonBody("p_household_id" to householdId, "p_note" to note)
        if (amountCents != null) params.put("p_amount_cents", amountCents)
        if (percentBp != null) params.put("p_percent_bp", percentBp)
        return callInt("clear_debt", params)
    }

    suspend fun addDebt(householdId: String, amountCents: Int, note: String): Int = callInt(
        "add_debt",
        jsonBody(
            "p_household_id" to householdId,
            "p_amount_cents" to amountCents,
            "p_note" to note,
        ),
    )

    suspend fun setDebt(householdId: String, amountCents: Int, note: String): Int = callInt(
        "set_debt",
        jsonBody(
            "p_household_id" to householdId,
            "p_amount_cents" to amountCents,
            "p_note" to note,
        ),
    )

    // MARK: Expenses & merchants

    suspend fun tagTransactionExpense(
        transactionId: String,
        frequency: String,
        reason: String,
    ): String = callString(
        "tag_transaction_expense",
        jsonBody(
            "p_transaction_id" to transactionId,
            "p_frequency" to frequency,
            "p_reason" to reason,
        ),
    )

    suspend fun createRecurringExpense(
        householdId: String,
        name: String,
        amountCents: Int,
        frequency: String,
    ): String = callString(
        "create_recurring_expense",
        jsonBody(
            "p_household_id" to householdId,
            "p_name" to name,
            "p_amount_cents" to amountCents,
            "p_frequency" to frequency,
        ),
    )

    suspend fun updateRecurringExpense(
        expenseId: String,
        name: String,
        amountCents: Int,
        frequency: String,
    ) {
        callVoid(
            "update_recurring_expense",
            jsonBody(
                "p_expense_id" to expenseId,
                "p_name" to name,
                "p_amount_cents" to amountCents,
                "p_frequency" to frequency,
            ),
        )
    }

    suspend fun removeRecurringExpense(expenseId: String, reason: String) {
        callVoid(
            "remove_recurring_expense",
            jsonBody("p_expense_id" to expenseId, "p_reason" to reason),
        )
    }

    suspend fun createMerchantRule(
        householdId: String,
        pattern: String,
        matchType: String,
        displayName: String,
        fixedKind: String?,
        p2pMethod: String? = null,
        scopeSuffixes: List<String>? = null,
        iconDomain: String? = null,
        expenseFrequency: String? = null,
    ): String = callString(
        "create_merchant_rule",
        jsonBody(
            "p_household_id" to householdId,
            "p_pattern" to pattern,
            "p_match_type" to matchType,
            "p_display_name" to displayName,
            "p_fixed_kind" to fixedKind,
            "p_p2p_method" to p2pMethod,
            "p_scope_suffixes" to scopeSuffixes,
            "p_icon_domain" to iconDomain,
            "p_expense_frequency" to expenseFrequency,
        ),
    )

    suspend fun updateMerchantRule(
        ruleId: String,
        displayName: String,
        fixedKind: String?,
        matchType: String,
        pattern: String? = null,
        p2pMethod: String? = null,
        scopeSuffixes: List<String>? = null,
        iconDomain: String? = null,
        expenseFrequency: String? = null,
    ) {
        callVoid(
            "update_merchant_rule",
            jsonBody(
                "p_rule_id" to ruleId,
                "p_display_name" to displayName,
                "p_fixed_kind" to fixedKind,
                "p_match_type" to matchType,
                "p_pattern" to pattern,
                "p_p2p_method" to p2pMethod,
                "p_scope_suffixes" to scopeSuffixes,
                "p_icon_domain" to iconDomain,
                "p_expense_frequency" to expenseFrequency,
            ),
        )
    }

    suspend fun deleteMerchantRule(ruleId: String) {
        callVoid("delete_merchant_rule", jsonBody("p_rule_id" to ruleId))
    }

    suspend fun recordMerchantSeparation(householdId: String, nameA: String, nameB: String) {
        callVoid(
            "record_merchant_separation",
            jsonBody(
                "p_household_id" to householdId,
                "p_name_a" to nameA,
                "p_name_b" to nameB,
            ),
        )
    }

    suspend fun deleteMerchantAlias(householdId: String, nameA: String, nameB: String) {
        callVoid(
            "delete_merchant_alias",
            jsonBody(
                "p_household_id" to householdId,
                "p_name_a" to nameA,
                "p_name_b" to nameB,
            ),
        )
    }

    suspend fun renameTransactionAndApplyRule(
        transactionId: String,
        displayName: String,
        fixedKind: String?,
        matchType: String = "exact",
        pattern: String? = null,
    ): RenameTransactionResult = RenameTransactionResult.fromJson(
        callObject(
            "rename_transaction_and_apply_rule",
            jsonBody(
                "p_transaction_id" to transactionId,
                "p_display_name" to displayName,
                "p_fixed_kind" to fixedKind,
                "p_match_type" to matchType,
                "p_pattern" to pattern,
            ),
        ),
    )

    suspend fun applyMerchantRulesToHousehold(householdId: String) {
        callVoid(
            "apply_merchant_rules_to_household",
            jsonBody("p_household_id" to householdId),
        )
    }

    // MARK: Accounts & notifications

    /** Null nickname clears it. */
    suspend fun setAccountNickname(
        householdId: String,
        plaidItemId: String,
        plaidAccountId: String,
        cardSuffix: String?,
        nickname: String?,
    ) {
        callVoid(
            "set_account_nickname",
            jsonBody(
                "p_household_id" to householdId,
                "p_plaid_item_id" to plaidItemId,
                "p_plaid_account_id" to plaidAccountId,
                "p_card_suffix" to cardSuffix,
                "p_nickname" to nickname,
            ),
        )
    }

    suspend fun setNotificationPreferences(
        householdId: String,
        preferences: NotificationPreferences,
    ): NotificationPreferences = NotificationPreferences.fromJson(
        callObject(
            "set_notification_preferences",
            jsonBody(
                "p_household_id" to householdId,
                "p_notifications_enabled" to preferences.notificationsEnabled,
                "p_week_closed" to preferences.weekClosed,
                "p_new_week" to preferences.newWeek,
                "p_over_budget" to preferences.overBudget,
                "p_new_purchase" to preferences.newPurchase,
                "p_new_income" to preferences.newIncome,
                "p_new_charity" to preferences.newCharity,
                "p_monthly_statement" to preferences.monthlyStatement,
                "p_member_joined" to preferences.memberJoined,
                "p_member_left" to preferences.memberLeft,
                "p_gmail_expiring" to preferences.gmailExpiring,
                "p_fund_request" to preferences.fundRequest,
                "p_needs_review" to preferences.needsReview,
                "p_large_purchase" to preferences.largePurchase,
                "p_bank_broken" to preferences.bankBroken,
                "p_budget_increased" to preferences.budgetIncreased,
            ),
        ),
    )
}
