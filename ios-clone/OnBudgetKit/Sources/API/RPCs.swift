// OnBudgetKit — RPCs.swift
//
// One typed Swift function per RPC the live app calls, over PostgREST
// (`POST <base>/rest/v1/rpc/<name>` with a JSON body of the exact
// parameter names from the SQL). Parameter names matter: PostgREST
// matches RPC arguments by name.
//
// Every function carries the server's refusal text through unchanged
// (see Errors.swift): admin-only, the 35-day week lock, "cannot
// restore: no prior state recorded", "held refund already resolved".
//
// RPCS THE LIVE APP DOES **NOT** CALL — deliberately absent here:
//   * `add_temp_increase`, `attest_savings`, `record_savings_entry`,
//     `approve_fund_request` — no call sites in live.js AND their
//     EXECUTE grants were REVOKED live Nov 9, 2026
//     (`supabase/p2-revoke-dead-rpcs.sql`, applied live, step 10).
//     A call now fails with a permission error. Live replacements:
//     `setWeeklyAllowanceOverride` (temp box), `approveAndAllocate`
//     (fund approval), savings is read-only in the live app.
//   * `auto_link_refund`, `link_refunds_to_purchase` — granted to
//     `service_role` ONLY (`refund-linking.sql:192,245`); the browser
//     client cannot call them (live.js:2512, 2750). Refunds link by
//     hand via `linkRefund`.
//   * `get_plaid_ciphertext`, `update_plaid_sync` — service-role only
//     (`07-service-rpc-access.sql`). Only plaid-sync calls them.
//   * `rotate_household_ingest_secret` — no client call site; the
//     documented manual rotation path, not an app flow.
//   * `log_webhook_event` — service-role only; only plaid-webhook
//     calls it.
//   * `generate_invite_code`, `_caller_display_name`,
//     `_same_normalized_merchant`, `force_audit_actor`,
//     `stamp_allowance_set_at`, `validate_fund_request_txn` —
//     helpers/triggers, never called by a client.
//
// A note on `approve_and_allocate`: `04-admin-rpcs.sql` defines it
// with unprefixed args (`request_id, amount_cents, override_reason`),
// but the CANONICAL definition (per `test/p1-fixes-audit-r2.test.mjs`
// and `approve-ambiguity-fix.sql`) uses `p_request_id, p_amount_cents,
// p_override_reason` — and live.js calls it with the `p_` names.
// This client uses the `p_` names, matching the live calls.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - RPC transport

/// PostgREST RPC calls. Constructed by `SupabaseClient` (which
/// supplies the token provider); screens never build one directly.
/// `call` is generic over the decoded return; `callVoid` is for
/// `returns void` functions (empty/204 body = success).
public struct RPCClient {
    public let configuration: SupabaseConfiguration
    public let tokenProvider: () async throws -> String
    private let transport: HTTPTransport

    public init(
        configuration: SupabaseConfiguration,
        tokenProvider: @escaping () async throws -> String,
        transport: HTTPTransport
    ) {
        self.configuration = configuration
        self.tokenProvider = tokenProvider
        self.transport = transport
    }

    /// Build the POST request for an RPC call. Pure (no network) so
    /// tests can assert on the RPC name and the exact parameter names.
    public func makeRequest(name: String, params: [String: Any]) throws -> URLRequest {
        let url = configuration.restBaseURL
            .appendingPathComponent("rpc")
            .appendingPathComponent(name)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = configuration.requestTimeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.setValue(configuration.anonKey, forHTTPHeaderField: "apikey")
        // Authorization is attached by `send` (it needs a fresh token).
        request.httpBody = try JSONSerialization.data(withJSONObject: params, options: [])
        return request
    }

    private func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let token = try await tokenProvider()
        var authed = request
        authed.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return try await transport.send(authed)
    }

    /// Call an RPC that returns a JSON value.
    public func call<T: Decodable>(name: String, params: [String: Any]) async throws -> T {
        let request = try makeRequest(name: name, params: params)
        let (data, response) = try await send(request)
        guard (200...299).contains(response.statusCode) else {
            throw OnBudgetError.fromHTTPResponse(status: response.statusCode, data: data)
        }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw OnBudgetError.decodingError("Could not read the result of \(name).")
        }
    }

    /// Call an RPC that returns `void` (empty body on success).
    public func callVoid(name: String, params: [String: Any]) async throws {
        let request = try makeRequest(name: name, params: params)
        let (data, response) = try await send(request)
        guard (200...299).contains(response.statusCode) else {
            throw OnBudgetError.fromHTTPResponse(status: response.statusCode, data: data)
        }
        // PostgREST answers a void RPC with an empty body (204 or an
        // empty 200). Any body is ignored — success is the status.
        _ = data
    }

    /// Call an RPC that returns a single scalar (uuid / jsonb).
    /// `jsonb` results decode as `T`; a `uuid` result decodes as `UUID`.
    public func callScalar<T: Decodable>(name: String, params: [String: Any]) async throws -> T {
        try await call(name: name, params: params)
    }

    /// Call an RPC that returns a nullable scalar — `join_household_by_code`
    /// returns NULL for an invalid code instead of raising (it logs the
    /// failed attempt first; `n13-invite-rate-limit.sql`). A JSON `null`
    /// decodes here as `nil`, not an error.
    public func callOptionalScalar<T: Decodable>(name: String, params: [String: Any]) async throws -> T? {
        let request = try makeRequest(name: name, params: params)
        let (data, response) = try await send(request)
        guard (200...299).contains(response.statusCode) else {
            throw OnBudgetError.fromHTTPResponse(status: response.statusCode, data: data)
        }
        let whitespace: [UInt8] = [0x20, 0x09, 0x0A, 0x0D]
        let trimmed = data.filter { !whitespace.contains($0) }
        if trimmed.isEmpty || trimmed == Data("null".utf8) { return nil }
        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw OnBudgetError.decodingError("Could not read the result of \(name).")
        }
    }
}

// MARK: - Transaction mutations

extension RPCClient {
    /// `reclassify_transaction(txn_id, new_kind, reason)` — admin only,
    /// 35-day lock (`refund-classification-income-kind.sql:55-85`).
    /// Valid kinds: charge, refund, fund_charge, payment, cashback,
    /// transfer, income, charity. The UI must NOT send `charity` here —
    /// charity goes through `markTransactionCharity` (live.js:3937-3942).
    /// `pConfirmClosedWeek` (owner, Dec 3, 2026 — closed-week guard,
    /// v1): true retries a closed-week change the server refused.
    /// Sent only when true — an old server (no `p_confirm_closed_week`
    /// yet) rejects an unknown argument, so omitting it keeps
    /// unconfirmed calls working until the server lands.
    public func reclassifyTransaction(
        txnId: UUID, newKind: TransactionKind, reason: String,
        pConfirmClosedWeek: Bool = false
    ) async throws {
        var params: [String: Any] = [
            "txn_id": txnId.uuidString,
            "new_kind": newKind.rawValue,
            "reason": reason,
        ]
        if pConfirmClosedWeek { params["p_confirm_closed_week"] = true }
        try await callVoid(name: "reclassify_transaction", params: params)
    }

    /// `exclude_transaction(txn_id, reason)` — move a row to Trash.
    /// Admin only, 35-day lock (`n4-pre-exclusion-state.sql:79-106`).
    /// Bank/email/file rows are never truly erased (the bank would
    /// re-sync them); hand-entered rows are deleted instead — see
    /// `deleteTransaction`. `pConfirmClosedWeek`: closed-week guard,
    /// v1 — see `reclassifyTransaction`.
    public func excludeTransaction(txnId: UUID, reason: String, pConfirmClosedWeek: Bool = false) async throws {
        var params: [String: Any] = [
            "txn_id": txnId.uuidString,
            "reason": reason,
        ]
        if pConfirmClosedWeek { params["p_confirm_closed_week"] = true }
        try await callVoid(name: "exclude_transaction", params: params)
    }

    /// `restore_transaction(txn_id)` — bring a Trash row back, restoring
    /// its pre-exclusion state (`n4-pre-exclusion-state.sql:187-233`).
    /// Admin only, 35-day lock. Fails with
    /// "cannot restore: no prior state recorded" when no prior state
    /// was recorded — that text is carried through unchanged.
    /// `pConfirmClosedWeek`: closed-week guard, v1 — see
    /// `reclassifyTransaction`.
    public func restoreTransaction(txnId: UUID, pConfirmClosedWeek: Bool = false) async throws {
        var params: [String: Any] = [
            "txn_id": txnId.uuidString,
        ]
        if pConfirmClosedWeek { params["p_confirm_closed_week"] = true }
        try await callVoid(name: "restore_transaction", params: params)
    }

    /// `force_restore_transaction(txn_id)` — force-restore a Trash row
    /// with NO pre-exclusion snapshot (`restored-source.sql`, build
    /// 44 change 2). Admin only, 35-day lock, same guards as
    /// `restoreTransaction`. Refuses rows WITH a snapshot ("transaction
    /// has a prior state recorded: use restore_transaction") — those
    /// take the normal path. Restores as verified with
    /// source='restored'. Call only after the admin confirmed the
    /// bank really still holds the money.
    /// NOT guarded by the closed-week guard (owner, Dec 3, 2026 —
    /// v1): the server's PR #152 adds `p_confirm_closed_week` to
    /// six RPCs only (reclassify, exclude, restore, link, unlink,
    /// resolve) — force-restore is not one of them, so there is no
    /// confirm flag to pass and no retry to offer. Follow-up if the
    /// server guards it.
    public func forceRestoreTransaction(txnId: UUID) async throws {
        try await callVoid(name: "force_restore_transaction", params: [
            "txn_id": txnId.uuidString,
        ])
    }

    /// `delete_transaction(p_transaction_id)` — permanently delete a
    /// HAND-ENTERED purchase only (`delete-transaction-rpc.sql:21-56`).
    /// Admin only, 35-day lock. Bank records must be moved to Trash
    /// instead ("only hand-entered purchases can be deleted; bank
    /// records must be removed from the budget instead").
    public func deleteTransaction(pTransactionId: UUID) async throws {
        try await callVoid(name: "delete_transaction", params: [
            "p_transaction_id": pTransactionId.uuidString,
        ])
    }

    /// `mark_transaction_charity(p_transaction_id)` — mark a charge as
    /// a charity gift (`pending-charity-mark.sql` / `r13-charity.sql`).
    /// Admin only. Only a charge; only pending or posted; not excluded;
    /// no fund allocation; date ≥ 2026-11-01; 35-day lock. A pending
    /// gift counts toward Given only once it posts.
    public func markTransactionCharity(pTransactionId: UUID) async throws {
        try await callVoid(name: "mark_transaction_charity", params: [
            "p_transaction_id": pTransactionId.uuidString,
        ])
    }

    /// `tag_transaction_expense(p_transaction_id, p_frequency, p_reason)`
    /// (build 67, `recurring-expenses.sql` step 5): tag a money-out
    /// transaction as a recurring Expense — reclassifies it to kind
    /// 'expense' (admin only, 35-day lock, same guards as
    /// reclassify) and creates its `recurring_expenses` row at the
    /// requested frequency (an existing row keeps its frequency).
    /// Returns the expense id so the app can open the editor for it
    /// at once.
    public func tagTransactionExpense(
        pTransactionId: UUID, pFrequency: ExpenseFrequency, pReason: String
    ) async throws -> UUID {
        try await callScalar(name: "tag_transaction_expense", params: [
            "p_transaction_id": pTransactionId.uuidString,
            "p_frequency": pFrequency.rawValue,
            "p_reason": pReason,
        ])
    }

    /// `update_recurring_expense(p_expense_id, p_name, p_amount_cents,
    /// p_frequency)` (build 67, step 6): the expense editor's save.
    /// Admin only. Edits the expense row only — the linked
    /// transaction's own amount is never touched.
    public func updateRecurringExpense(
        pExpenseId: UUID, pName: String, pAmountCents: Int, pFrequency: ExpenseFrequency
    ) async throws {
        try await callVoid(name: "update_recurring_expense", params: [
            "p_expense_id": pExpenseId.uuidString,
            "p_name": pName,
            "p_amount_cents": pAmountCents,
            "p_frequency": pFrequency.rawValue,
        ])
    }

    /// `remove_recurring_expense(p_expense_id, p_reason)` (build 67,
    /// step 7): the expense editor's Remove. Deletes the expense
    /// row AND reclassifies the linked transaction back to 'charge',
    /// so it counts as weekly spending again (same 35-day lock as
    /// reclassify).
    public func removeRecurringExpense(pExpenseId: UUID, pReason: String) async throws {
        try await callVoid(name: "remove_recurring_expense", params: [
            "p_expense_id": pExpenseId.uuidString,
            "p_reason": pReason,
        ])
    }

    /// `create_recurring_expense(p_household_id, p_name,
    /// p_amount_cents, p_frequency)` (build 78, owner Nov 25,
    /// 2026): create a recurring expense from scratch — no
    /// charge to tag, so the row's transaction_id is NULL.
    /// Same validation (name non-empty, amount > 0, frequency
    /// weekly/monthly/quarterly/yearly) and the same admin
    /// check as update_recurring_expense. Returns the new
    /// expense id.
    public func createRecurringExpense(
        pHouseholdId: UUID, pName: String, pAmountCents: Int, pFrequency: ExpenseFrequency
    ) async throws -> UUID {
        try await callScalar(name: "create_recurring_expense", params: [
            "p_household_id": pHouseholdId.uuidString,
            "p_name": pName,
            "p_amount_cents": pAmountCents,
            "p_frequency": pFrequency.rawValue,
        ])
    }
}

// MARK: - Event spending funds (owner, Nov 28, 2026 — core)

extension RPCClient {
    /// `create_event_fund(p_household_id, p_name, p_amount_cents,
    /// p_duration_type, p_duration_days, p_starts_on, p_ends_on)`
    /// (supabase/event-funds.sql). Admin only. Returns the new
    /// fund id. Duration: 'lifetime' | 'days' | 'week' | 'month' |
    /// 'dates'. `days` needs p_duration_days; 'dates' needs
    /// p_ends_on; the rest ignore the trailing arguments (nil is
    /// sent as JSON null, which the function treats as "not given").
    public func createEventFund(
        pHouseholdId: UUID, pName: String, pAmountCents: Int, pDurationType: String,
        pDurationDays: Int? = nil, pStartsOn: String? = nil, pEndsOn: String? = nil
    ) async throws -> UUID {
        try await callScalar(name: "create_event_fund", params: [
            "p_household_id": pHouseholdId.uuidString,
            "p_name": pName,
            "p_amount_cents": pAmountCents,
            "p_duration_type": pDurationType,
            "p_duration_days": pDurationDays ?? NSNull(),
            "p_starts_on": pStartsOn ?? NSNull(),
            "p_ends_on": pEndsOn ?? NSNull(),
        ])
    }

    /// `update_event_fund(p_fund_id, p_name, p_amount_cents,
    /// p_duration_type, p_duration_days, p_starts_on, p_ends_on)`
    /// (supabase/event-funds.sql). Admin only. Any argument left
    /// nil keeps its current value.
    public func updateEventFund(
        pFundId: UUID, pName: String? = nil, pAmountCents: Int? = nil, pDurationType: String? = nil,
        pDurationDays: Int? = nil, pStartsOn: String? = nil, pEndsOn: String? = nil
    ) async throws {
        try await callVoid(name: "update_event_fund", params: [
            "p_fund_id": pFundId.uuidString,
            "p_name": pName ?? NSNull(),
            "p_amount_cents": pAmountCents ?? NSNull(),
            "p_duration_type": pDurationType ?? NSNull(),
            "p_duration_days": pDurationDays ?? NSNull(),
            "p_starts_on": pStartsOn ?? NSNull(),
            "p_ends_on": pEndsOn ?? NSNull(),
        ])
    }

    /// `end_event_fund(p_fund_id)` (supabase/event-funds.sql).
    /// Admin only. A status change, not a delete: already-tagged
    /// transactions stay tagged (and out of weekly spending).
    public func endEventFund(pFundId: UUID) async throws {
        try await callVoid(name: "end_event_fund", params: ["p_fund_id": pFundId.uuidString])
    }

    /// `delete_event_fund(p_fund_id)` (supabase/event-funds.sql).
    /// Admin only. Untags the fund's transactions back to regular
    /// spending first, then deletes the fund.
    public func deleteEventFund(pFundId: UUID) async throws {
        try await callVoid(name: "delete_event_fund", params: ["p_fund_id": pFundId.uuidString])
    }

    /// `set_transaction_event_fund(p_transaction_id, p_fund_id)`
    /// (supabase/event-funds.sql). Admin only. A nil fund untags
    /// the row back to regular spending. Only kind='charge' rows
    /// can be tagged; the fund must be active and in the same
    /// household as the transaction.
    public func setTransactionEventFund(pTransactionId: UUID, pFundId: UUID?) async throws {
        try await callVoid(name: "set_transaction_event_fund", params: [
            "p_transaction_id": pTransactionId.uuidString,
            "p_fund_id": pFundId?.uuidString ?? NSNull(),
        ])
    }

    /// `set_transaction_p2p_method(p_transaction_id, p_method)`
    /// (owner, Nov 30, 2026 — P2P review queue, layer 2): stamp
    /// one row's P2P method — admin-only, one row, one field.
    /// `pMethod` is a stored slug ('zelle' | 'paypal' | 'venmo' |
    /// 'cash_app') or nil, which clears the marker. The Actions
    /// sheet's Mark-as calls this after creating the rule, so the
    /// tapped row's icon updates at once.
    public func setTransactionP2PMethod(pTransactionId: UUID, pMethod: String?) async throws {
        try await callVoid(name: "set_transaction_p2p_method", params: [
            "p_transaction_id": pTransactionId.uuidString,
            "p_method": pMethod ?? NSNull(),
        ])
    }
}

// MARK: - Refund linking

extension RPCClient {
    /// `link_refund(p_refund_id, p_purchase_id)` — link a refund to its
    /// purchase by hand (`refund-linking.sql:254-310`). Admin only.
    /// The server enforces: same household, same card, purchase on or
    /// before the refund, refund fits in what the purchase has left
    /// to refund. Returns the linked purchase id. Already-linked
    /// refunds must be unlinked first.
    @discardableResult
    public func linkRefund(pRefundId: UUID, pPurchaseId: UUID, pConfirmClosedWeek: Bool = false) async throws -> UUID {
        var params: [String: Any] = [
            "p_refund_id": pRefundId.uuidString,
            "p_purchase_id": pPurchaseId.uuidString,
        ]
        if pConfirmClosedWeek { params["p_confirm_closed_week"] = true }
        return try await callScalar(name: "link_refund", params: params)
    }

    /// `unlink_refund(p_refund_id)` (`refund-linking.sql:319-348`).
    /// Admin only. Refused when the refund already restored a week,
    /// or when it has a pending held amount.
    /// `pConfirmClosedWeek`: closed-week guard, v1 — see
    /// `reclassifyTransaction`.
    public func unlinkRefund(pRefundId: UUID, pConfirmClosedWeek: Bool = false) async throws {
        var params: [String: Any] = [
            "p_refund_id": pRefundId.uuidString,
        ]
        if pConfirmClosedWeek { params["p_confirm_closed_week"] = true }
        try await callVoid(name: "unlink_refund", params: params)
    }

    /// `dismiss_refund_link_suggestion(p_refund_id, p_purchase_id)`
    /// (`refund-link-dismissals.sql:39-60`). Admin only. Dismissals
    /// stick — a dismissed pair is never suggested again.
    public func dismissRefundLinkSuggestion(pRefundId: UUID, pPurchaseId: UUID) async throws {
        try await callVoid(name: "dismiss_refund_link_suggestion", params: [
            "p_refund_id": pRefundId.uuidString,
            "p_purchase_id": pPurchaseId.uuidString,
        ])
    }

    /// `decide_refund_destination(p_refund_id, p_destination,
    /// p_fund_id, p_confirm_closed_week)` (owner, Dec 9, 2026 —
    /// refund choose-category): where a dismissed refund's money
    /// goes, one of all funds on the account. Admin only, final.
    /// The server moves the money (Extra Spending ledger credit,
    /// event-fund cap rise, debt payment) and locks a
    /// non-Spending refund out of linking. Spending records the
    /// decision only — the refund keeps netting as today and stays
    /// linkable. Returns the destination. `pFundId` is required
    /// only for `eventFund`.
    @discardableResult
    public func decideRefundDestination(pRefundId: UUID, pDestination: RefundDestination, pFundId: UUID? = nil, pConfirmClosedWeek: Bool = false) async throws -> String {
        var params: [String: Any] = [
            "p_refund_id": pRefundId.uuidString,
            "p_destination": pDestination.rawValue,
        ]
        if let pFundId { params["p_fund_id"] = pFundId.uuidString }
        if pConfirmClosedWeek { params["p_confirm_closed_week"] = true }
        return try await callScalar(name: "decide_refund_destination", params: params)
    }

    /// `change_refund_destination` (owner, Dec 18, 2026 — Manage
    /// Refund): change or clear (nil destination) where a refund's
    /// money goes. The server reverses the prior destination's
    /// money first, then applies the new one.
    @discardableResult
    public func changeRefundDestination(pRefundId: UUID, pDestination: RefundDestination?, pFundId: UUID? = nil, pConfirmClosedWeek: Bool = false) async throws -> String {
        var params: [String: Any] = ["p_refund_id": pRefundId.uuidString]
        if let pDestination { params["p_destination"] = pDestination.rawValue }
        if let pFundId { params["p_fund_id"] = pFundId.uuidString }
        if pConfirmClosedWeek { params["p_confirm_closed_week"] = true }
        return try await callScalar(name: "change_refund_destination", params: params)
    }

    /// Current debt balance in cents (`debt_balance_cents`).
    public func debtBalanceCents(householdId: UUID) async throws -> Int {
        try await callScalar(name: "debt_balance_cents", params: [
            "p_household_id": householdId.uuidString,
        ])
    }

    /// Dismiss a late-charge notice (any household member — it
    /// only hides a notification, not a money action).
    public func dismissLateChargeNotice(pNoticeId: UUID) async throws {
        try await callVoid(name: "dismiss_late_charge_notice", params: [
            "p_notice_id": pNoticeId.uuidString,
        ])
    }

    /// `set_surplus_destination(p_household_id, p_destination,
    /// p_fund_id)` (owner, Dec 9, 2026 — surplus destination):
    /// where the remainder of a week-close surplus goes when it
    /// releases. Admin only. Returns the destination. `pFundId`
    /// is required only for `eventFund`. The setting is
    /// snapshotted when a week closes, so a change applies from
    /// the next week that closes, not to an already-pending
    /// surplus. The close-time surplus-to-debt step is unchanged
    /// — this governs only where the REMAINDER goes.
    @discardableResult
    public func setSurplusDestination(pHouseholdId: UUID, pDestination: SurplusDestination, pFundId: UUID? = nil) async throws -> String {
        var params: [String: Any] = [
            "p_household_id": pHouseholdId.uuidString,
            "p_destination": pDestination.rawValue,
        ]
        if let pFundId { params["p_fund_id"] = pFundId.uuidString }
        return try await callScalar(name: "set_surplus_destination", params: params)
    }

    /// Dismiss a surplus notice (any household member — it only
    /// hides a notification, not a money action; the money already
    /// moved, and a Tzedaka credit survives dismissal).
    public func dismissSurplusNotice(pNoticeId: UUID) async throws {
        try await callVoid(name: "dismiss_surplus_notice", params: [
            "p_notice_id": pNoticeId.uuidString,
        ])
    }

    /// Derive automatic money-move notices from the authoritative
    /// source rows (owner, Dec 15, 2026 — no silent moves).
    /// Idempotent server-side; $0 never recorded; a dismissed
    /// notice is never recreated. Returns how many were newly
    /// created. Best-effort on Home load.
    @discardableResult
    public func syncMoneyMoveNotices(pHouseholdId: UUID) async throws -> Int {
        try await callScalar(name: "sync_money_move_notices", params: [
            "p_household_id": pHouseholdId.uuidString,
        ])
    }

    /// Dismiss a week's money-move group at once (any household
    /// member — it only hides notifications, not money actions).
    /// Mirrored surplus/late source rows are dismissed server-side
    /// too, so nothing resurrects.
    public func dismissMoneyMoveNotices(pNoticeIds: [UUID]) async throws {
        try await callVoid(name: "dismiss_money_move_notices", params: [
            "p_notice_ids": pNoticeIds.map { $0.uuidString },
        ])
    }
}

// MARK: - Duplicates

extension RPCClient {
    /// `resolve_duplicate_candidate(p_candidate_id, p_action, p_note,
    /// p_remember_alias)` (`dedupe-review-queue.sql:93-176`).
    /// `p_action` is `merge` or `separate`; `p_remember_alias`
    /// records the merchant spelling pair when merging. Admin only;
    /// the candidate must still be pending. There is no bulk merge —
    /// merging is a judgment call per pair (live.js:1959-1967).
    public func resolveDuplicateCandidate(
        pCandidateId: UUID,
        pAction: DuplicateResolutionAction,
        pNote: String,
        pRememberAlias: Bool,
        pConfirmClosedWeek: Bool = false
    ) async throws {
        var params: [String: Any] = [
            "p_candidate_id": pCandidateId.uuidString,
            "p_action": pAction.rawValue,
            "p_note": pNote,
            "p_remember_alias": pRememberAlias,
        ]
        if pConfirmClosedWeek { params["p_confirm_closed_week"] = true }
        try await callVoid(name: "resolve_duplicate_candidate", params: params)
    }

    /// `reopen_duplicate_candidate(p_candidate_id)`
    /// (`dedupe-reopen.sql:23-39`). Admin only. A `separate` pair can
    /// be reopened; a `merged` pair is undone from Trash, not by
    /// reopening ("a merged pair is undone from Trash, not by
    /// reopening").
    public func reopenDuplicateCandidate(pCandidateId: UUID) async throws {
        try await callVoid(name: "reopen_duplicate_candidate", params: [
            "p_candidate_id": pCandidateId.uuidString,
        ])
    }
}

// MARK: - Held refunds

extension RPCClient {
    /// `resolve_held_refund(p_held_id, p_action, p_note)`
    /// (`merged-audit-held-release-atomic.sql:31-97`). Admin only;
    /// the held refund must still be pending — a second resolution
    /// fails with "held refund already resolved", carried through
    /// unchanged. The live UI only sends `release` (live.js:1855).
    public func resolveHeldRefund(
        pHeldId: UUID,
        pAction: HeldRefundAction,
        pNote: String
    ) async throws {
        try await callVoid(name: "resolve_held_refund", params: [
            "p_held_id": pHeldId.uuidString,
            "p_action": pAction.rawValue,
            "p_note": pNote,
        ])
    }
}

// MARK: - Extra Fund

extension RPCClient {
    /// `approve_and_allocate(p_request_id, p_amount_cents,
    /// p_override_reason)` — approve a fund request, in full or as a
    /// split (`approve-ambiguity-fix.sql:39-117`). Admin only; the
    /// request must be pending; `amount` must be positive and ≤ the
    /// requested amount. When the fund does not cover the amount the
    /// server raises "insufficient fund: available N cents" — the
    /// caller then retries with a typed `p_override_reason`, which is
    /// logged (live.js:1256-1262). A split leaves `remainder_cents`
    /// unapproved; the remainder needs a new request.
    public func approveAndAllocate(
        pRequestId: UUID,
        pAmountCents: Int,
        pOverrideReason: String?
    ) async throws {
        var params: [String: Any] = [
            "p_request_id": pRequestId.uuidString,
            "p_amount_cents": pAmountCents,
        ]
        // PostgREST matches by name; an explicit JSON null carries the
        // "no override" case exactly as live.js sends it.
        params["p_override_reason"] = pOverrideReason ?? NSNull()
        try await callVoid(name: "approve_and_allocate", params: params)
    }

    /// `decline_fund_request(p_request_id)` (`08-decline-fix.sql:13-30`).
    /// Admin only; an already-decided request raises
    /// "request already decided".
    public func declineFundRequest(pRequestId: UUID) async throws {
        try await callVoid(name: "decline_fund_request", params: [
            "p_request_id": pRequestId.uuidString,
        ])
    }

    /// `allocate_fund(p_household_id, p_amount_cents, p_note,
    /// p_override_reason)` — record fund spending directly
    /// (`fund-ledger.sql:152-170`). Admin only; same insufficient-fund
    /// + typed-override rule as `approveAndAllocate` (live.js:4677-4684).
    public func allocateFund(
        pHouseholdId: UUID,
        pAmountCents: Int,
        pNote: String,
        pOverrideReason: String?
    ) async throws {
        var params: [String: Any] = [
            "p_household_id": pHouseholdId.uuidString,
            "p_amount_cents": pAmountCents,
            "p_note": pNote,
        ]
        params["p_override_reason"] = pOverrideReason ?? NSNull()
        try await callVoid(name: "allocate_fund", params: params)
    }

    /// `return_fund_to_spending(p_household_id, p_amount_cents,
    /// p_note)` — return money from the Extra Fund to this week's
    /// Spending (owner, Dec 6, 2026 — Take Money Out destination
    /// choice, PR #161). Admin only; refuses 'amount must be
    /// positive', 'admin only', 'insufficient fund: available %
    /// cents' (no override path — the fund can never go negative
    /// through it) and 'household not found'. In one transaction
    /// it writes the negative fund_ledger allocation via
    /// `allocate_fund` and inserts a permanent `fund_returns` row
    /// for the current week, so compute-week adds the amount back
    /// to this week's Available (`fund_returns_cents`) — the money
    /// is never lost, unlike the old one-way `allocateFund` path.
    /// NOT a Temporary Increase: a return covers charges after
    /// base and before temp, and its unspent part earns surplus
    /// at the close.
    public func returnFundToSpending(
        pHouseholdId: UUID,
        pAmountCents: Int,
        pNote: String
    ) async throws {
        try await callVoid(name: "return_fund_to_spending", params: [
            "p_household_id": pHouseholdId.uuidString,
            "p_amount_cents": pAmountCents,
            "p_note": pNote,
        ])
    }

    /// `add_fund_money(p_household_id, p_amount_cents, p_note,
    /// p_client_key)` — manual Extra Fund top-up (`r12-add-money.sql`).
    /// Admin only. Shortfall-first split, server-side: the top-up
    /// covers the fund shortfall first, the remainder increases
    /// spendable Available. Returns the split; `replayed: true`
    /// means this `p_client_key` was already used and the stored
    /// split was returned with no money moved. A retry of the same
    /// user action MUST reuse the same client key (live.js:4638-4640).
    /// `add_fund_money` (`r12-add-money.sql`, pending top-ups in
    /// `pending-topups.sql`, build 41). `pConfirmed` is the "I have
    /// already put this money in checking" toggle: false saves the
    /// top-up as PENDING — it counts for nothing until
    /// confirmFundTopup runs. The server split is authoritative.
    public func addFundMoney(
        pHouseholdId: UUID,
        pAmountCents: Int,
        pNote: String,
        pClientKey: String,
        pConfirmed: Bool
    ) async throws -> AddFundMoneyResult {
        try await call(name: "add_fund_money", params: [
            "p_household_id": pHouseholdId.uuidString,
            "p_amount_cents": pAmountCents,
            "p_note": pNote,
            "p_client_key": pClientKey,
            "p_confirmed": pConfirmed,
        ])
    }

    /// `confirm_fund_topup` (`pending-topups.sql`, build 41):
    /// confirms a pending top-up in checking. Admin-only; the
    /// shortfall-first split runs against the CURRENT shortfall.
    /// Re-confirming returns the stored split (idempotent).
    public func confirmFundTopup(pTopupId: UUID) async throws -> AddFundMoneyResult {
        try await call(name: "confirm_fund_topup", params: [
            "p_topup_id": pTopupId.uuidString,
        ])
    }

    /// `reverse_fund_topup` (`savings-as-spending-fund.sql` §d,
    /// owner Dec 2, 2026 — "Should also be able to delete/reverse
    /// these.."): flips a top-up row to 'reversed' (append-only —
    /// the row stays as history, never hard-deleted). Admin-only.
    /// A pending top-up never moved money, so the flip is the
    /// whole reversal; a confirmed top-up takes its money back out
    /// of the fund with a compensating ledger row, and the RPC
    /// refuses ('insufficient fund') when that would take the
    /// balance negative. Re-reversing returns the stored split
    /// (idempotent). Same return keys as `confirm_fund_topup`.
    public func reverseFundTopup(pTopupId: UUID) async throws -> AddFundMoneyResult {
        try await call(name: "reverse_fund_topup", params: [
            "p_topup_id": pTopupId.uuidString,
        ])
    }

    /// `update_fund_shortfall(household_id, shortfall_cents)`
    /// (`update-fund-shortfall.sql:55-71`). Admin only; the shortfall
    /// must be non-negative. NOTE: the live UI never calls this — the
    /// shortfall is maintained server-side by `add_fund_money` and
    /// week-close. Included because the brief lists it; screens
    /// should not call it in normal flows.
    public func updateFundShortfall(householdId: UUID, shortfallCents: Int) async throws {
        try await callVoid(name: "update_fund_shortfall", params: [
            "household_id": householdId.uuidString,
            "shortfall_cents": shortfallCents,
        ])
    }

    /// `set_account_nickname(p_household_id, p_plaid_item_id,
    /// p_plaid_account_id, p_card_suffix, p_nickname)`
    /// (`r3-account-nicknames.sql:32-34`). Admin only. Pass `nil`
    /// for `p_nickname` to clear it; names are capped at 40 chars
    /// by the UI (live.js:1463).
    public func setAccountNickname(
        pHouseholdId: UUID,
        pPlaidItemId: String,
        pPlaidAccountId: String,
        pCardSuffix: String?,
        pNickname: String?
    ) async throws {
        var params: [String: Any] = [
            "p_household_id": pHouseholdId.uuidString,
            "p_plaid_item_id": pPlaidItemId,
            "p_plaid_account_id": pPlaidAccountId,
        ]
        params["p_card_suffix"] = pCardSuffix ?? NSNull()
        params["p_nickname"] = pNickname ?? NSNull()
        try await callVoid(name: "set_account_nickname", params: params)
    }
}

// MARK: - Allowances

extension RPCClient {
    /// `set_notification_preferences(...)` — upserts the caller's own
    /// notification-preference row (Nov 16, 2026). Any member may set
    /// their own toggles (not admin-only — these are per-user).
    /// Returns the saved row.
    public func setNotificationPreferences(pHouseholdId: UUID, preferences: NotificationPreferences) async throws -> NotificationPreferences {
        try await call(name: "set_notification_preferences", params: [
            "p_household_id": pHouseholdId.uuidString,
            "p_notifications_enabled": preferences.notificationsEnabled,
            "p_week_closed": preferences.weekClosed,
            "p_new_week": preferences.newWeek,
            "p_over_budget": preferences.overBudget,
            "p_new_purchase": preferences.newPurchase,
            "p_new_income": preferences.newIncome,
            "p_new_charity": preferences.newCharity,
            "p_monthly_statement": preferences.monthlyStatement,
            "p_member_joined": preferences.memberJoined,
            "p_member_left": preferences.memberLeft,
            "p_gmail_expiring": preferences.gmailExpiring,
            "p_fund_request": preferences.fundRequest,
            "p_needs_review": preferences.needsReview,
            "p_large_purchase": preferences.largePurchase,
            "p_bank_broken": preferences.bankBroken,
            "p_budget_increased": preferences.budgetIncreased,
        ])
    }

    /// `set_large_purchase_threshold(p_household_id, p_threshold_cents)`
    /// (Nov 16, 2026). The Spending fund's large-purchase threshold.
    /// Admin only.
    public func setLargePurchaseThreshold(pHouseholdId: UUID, pThresholdCents: Int) async throws {
        try await callVoid(name: "set_large_purchase_threshold", params: [
            "p_household_id": pHouseholdId.uuidString,
            "p_threshold_cents": pThresholdCents,
        ])
    }

    /// `add_to_weekly_budget(p_household_id, p_week_start, p_amount_cents)`
    /// (Nov 16, 2026). One-time top-up to the week's budget ("Add to
    /// Budget"). Admin only. Returns the new total allowance for the
    /// week, in cents. The server reads the week's current total,
    /// adds the amount, and upserts the override for that week only.
    public func addToWeeklyBudget(pHouseholdId: UUID, pWeekStart: String, pAmountCents: Int) async throws -> Int {
        try await callScalar(name: "add_to_weekly_budget", params: [
            "p_household_id": pHouseholdId.uuidString,
            "p_week_start": pWeekStart,
            "p_amount_cents": pAmountCents,
        ])
    }

    /// `set_base_allowance(p_household_id, p_cents)`
    /// (`live-admin-rpcs.sql:71-82`). Admin only; non-negative.
    /// Applies from the current week onward; it does not rewrite
    /// closed weeks (live.js:4583-4602).
    public func setBaseAllowance(pHouseholdId: UUID, pCents: Int) async throws {
        try await callVoid(name: "set_base_allowance", params: [
            "p_household_id": pHouseholdId.uuidString,
            "p_cents": pCents,
        ])
    }

    /// `set_weekly_set_aside(p_household_id, p_cents)`
    /// (`weekly-set-aside.sql`). Admin only; non-negative. The
    /// calculator's weekly set-aside for the Extra Spending fund:
    /// week-close reads it from the household and credits it when
    /// the new week opens (ledger kind 'set_aside'). Applies from
    /// the next week open onward — a value set mid-week takes
    /// effect at the next open, not retroactively.
    public func setWeeklySetAside(pHouseholdId: UUID, pCents: Int, pMode: String? = nil) async throws {
        var params: [String: Any] = [
            "p_household_id": pHouseholdId.uuidString,
            "p_cents": pCents,
        ]
        // Set-aside redesign (owner, Dec 3, 2026 — Model B): p_mode
        // ('on' | 'off') is optional; omitted = mode unchanged.
        // Sent only when non-nil — an old server (no p_mode yet)
        // rejects an unknown argument, so amount-only saves keep
        // working until the server lands.
        if let pMode { params["p_mode"] = pMode }
        try await callVoid(name: "set_weekly_set_aside", params: params)
    }

    /// `set_weekly_allowance_override(p_household_id, p_week_start,
    /// p_allowance_cents)` (`weekly-allowance-override.sql:79-101`).
    /// Admin only; `p_week_start` must be a Sunday; the allowance
    /// must be zero or positive. The amount is a NEW TOTAL weekly
    /// allowance for that week (not an extra on top of base). A
    /// stored close snapshot still wins over a later override.
    public func setWeeklyAllowanceOverride(
        pHouseholdId: UUID,
        pWeekStart: String,
        pAllowanceCents: Int
    ) async throws {
        try await callVoid(name: "set_weekly_allowance_override", params: [
            "p_household_id": pHouseholdId.uuidString,
            "p_week_start": pWeekStart,
            "p_allowance_cents": pAllowanceCents,
        ])
    }

    /// The Temporary Increase box (live.js:4555-4588): the new total
    /// repeats for `weeks` (1–4) consecutive Sunday weeks, one
    /// override row per week. Stops at the first failure and throws
    /// it — earlier weeks may already be written, exactly as the
    /// web client behaves.
    public func setWeeklyAllowanceOverride(
        pHouseholdId: UUID,
        firstWeekStart: String,
        pAllowanceCents: Int,
        weeks: Int
    ) async throws {
        let count = min(4, max(1, weeks))
        guard let first = Self.sunday(from: firstWeekStart) else {
            throw OnBudgetError.validationFailed("week_start must be a Sunday date (YYYY-MM-DD)")
        }
        for index in 0..<count {
            let weekStart = Self.dateString(from: first.addingTimeInterval(TimeInterval(index * 7 * 24 * 3600)))
            try await setWeeklyAllowanceOverride(
                pHouseholdId: pHouseholdId, pWeekStart: weekStart, pAllowanceCents: pAllowanceCents
            )
        }
    }

    /// Remove one week's override row (see
    /// `supabase/remove-weekly-allowance-override.sql`). Deleting a
    /// week with no override is a silent no-op server-side.
    public func removeWeeklyAllowanceOverride(
        pHouseholdId: UUID,
        pWeekStart: String
    ) async throws {
        try await callVoid(name: "remove_weekly_allowance_override", params: [
            "p_household_id": pHouseholdId.uuidString,
            "p_week_start": pWeekStart,
        ])
    }

    /// Remove the override for `weeks` (1–4) consecutive Sunday
    /// weeks starting at `firstWeekStart` — the mirror of the
    /// multi-week set helper above, covering the Temporary
    /// Allowance range. Stops at the first failure and throws it.
    public func removeWeeklyAllowanceOverride(
        pHouseholdId: UUID,
        firstWeekStart: String,
        weeks: Int
    ) async throws {
        let count = min(4, max(1, weeks))
        guard let first = Self.sunday(from: firstWeekStart) else {
            throw OnBudgetError.validationFailed("week_start must be a Sunday date (YYYY-MM-DD)")
        }
        for index in 0..<count {
            let weekStart = Self.dateString(from: first.addingTimeInterval(TimeInterval(index * 7 * 24 * 3600)))
            try await removeWeeklyAllowanceOverride(
                pHouseholdId: pHouseholdId, pWeekStart: weekStart
            )
        }
    }

    private static func sunday(from dateString: String) -> Date? {
        // Week dates are plain calendar dates (no time, no zone).
        // Parse and take the weekday in UTC: parsing as UTC midnight
        // and then asking a US-zone calendar for the weekday would
        // shift the day back by 5 hours (Nov 8 00:00 UTC is Nov 7
        // 19:00 in New York — a Saturday). en_US_POSIX keeps the
        // "yyyy-MM-dd" parse stable across locales (notably Linux).
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        guard let date = formatter.date(from: dateString) else { return nil }
        let weekday = calendar.component(.weekday, from: date)
        guard weekday == 1 else { return nil } // 1 = Sunday
        return calendar.startOfDay(for: date)
    }

    private static func dateString(from date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        return formatter.string(from: date)
    }
}

// MARK: - Charity

extension RPCClient {
    /// `set_charity_default_rate(p_household_id, p_rate_bp)`
    /// (`r13-charity.sql:126-149`). Admin only; 0–10000 bp
    /// (10000 = 100%). Future income only, unless explicitly
    /// correcting an old income.
    public func setCharityDefaultRate(pHouseholdId: UUID, pRateBp: Int) async throws {
        try await callVoid(name: "set_charity_default_rate", params: [
            "p_household_id": pHouseholdId.uuidString,
            "p_rate_bp": pRateBp,
        ])
    }

    /// `record_charity_income(p_household_id, p_amount_cents,
    /// p_income_date, p_source_label, p_rate_bp, p_note,
    /// p_create_transaction)`
    /// (`r13-charity.sql:163-222`). Admin only; amount positive;
    /// date ≥ 2026-11-01; rate 0–10000 bp (nil = household default).
    /// Returns the income id, the rate applied, and the committed cents.
    /// p_create_transaction (Dec 2, 2026): when true, the income also
    /// creates its transactions row (kind 'income') in the same call
    /// and the charity row links to it — Record Income only. Add to
    /// Charity leaves it false, so it keeps writing charity only.
    public func recordCharityIncome(
        pHouseholdId: UUID,
        pAmountCents: Int,
        pIncomeDate: String,
        pSourceLabel: String,
        pRateBp: Int?,
        pNote: String,
        pCreateTransaction: Bool = false
    ) async throws -> CharityIncomeResult {
        var params: [String: Any] = [
            "p_household_id": pHouseholdId.uuidString,
            "p_amount_cents": pAmountCents,
            "p_income_date": pIncomeDate,
            "p_source_label": pSourceLabel,
            "p_note": pNote,
            "p_create_transaction": pCreateTransaction,
        ]
        params["p_rate_bp"] = pRateBp ?? NSNull()
        return try await call(name: "record_charity_income", params: params)
    }

    /// `record_charity_cash_gift(p_household_id, p_amount_cents,
    /// p_gift_date, p_note)` (`supabase/charity-cash-gifts.sql`,
    /// build 40, Nov 16, 2026). Admin only; amount positive; date
    /// ≥ 2026-11-01; amount must not exceed the Available charity
    /// balance (the RPC computes it server-side and refuses when
    /// the gift would take Available below $0). Records a cash gift
    /// given off-card: Available decreases, Given increases, Total
    /// unchanged — and NO transaction row is created. Returns the
    /// gift id and the new Given / Available.
    public func recordCharityCashGift(
        pHouseholdId: UUID,
        pAmountCents: Int,
        pGiftDate: String,
        pNote: String
    ) async throws -> CharityCashGiftResult {
        try await call(name: "record_charity_cash_gift", params: [
            "p_household_id": pHouseholdId.uuidString,
            "p_amount_cents": pAmountCents,
            "p_gift_date": pGiftDate,
            "p_note": pNote,
        ])
    }

    /// `reverse_charity_cash_gift(p_gift_id)`
    /// (`supabase/reverse-charity-cash-gift.sql`, build 46, Nov 18,
    /// 2026). Admin only; the gift must still be active. Flips the
    /// gift's status to 'reversed' (append-only — the row stays in
    /// the audit trail) and returns the gift id + the new Given /
    /// Available, the same shape as `record_charity_cash_gift`, so
    /// the client reuses `CharityCashGiftResult`. Until the SQL is
    /// applied live this RPC does not exist and the call fails with
    /// a plain-language error; nothing is changed.
    public func reverseCharityCashGift(
        pGiftId: UUID
    ) async throws -> CharityCashGiftResult {
        try await call(name: "reverse_charity_cash_gift", params: [
            "p_gift_id": pGiftId.uuidString,
        ])
    }

    /// `correct_charity_income(p_income_id, p_amount_cents,
    /// p_income_date, p_source_label, p_rate_bp, p_note)`
    /// (`r13-charity.sql:194-239`). Admin only; the old income must
    /// still be active. Reverses the old row and inserts the corrected
    /// one. Returns the new income id, rate, and committed cents.
    public func correctCharityIncome(
        pIncomeId: UUID,
        pAmountCents: Int,
        pIncomeDate: String,
        pSourceLabel: String,
        pRateBp: Int?,
        pNote: String
    ) async throws -> CharityIncomeResult {
        var params: [String: Any] = [
            "p_income_id": pIncomeId.uuidString,
            "p_amount_cents": pAmountCents,
            "p_income_date": pIncomeDate,
            "p_source_label": pSourceLabel,
            "p_note": pNote,
        ]
        params["p_rate_bp"] = pRateBp ?? NSNull()
        return try await call(name: "correct_charity_income", params: params)
    }

    /// `reverse_charity_income(p_income_id)`
    /// (`supabase/reverse-charity-cash-gift.sql`, build 46, Nov 18,
    /// 2026). Admin only; the income must still be active. Flips
    /// the income's status to 'reversed' with NO replacement
    /// (append-only — the row stays in the audit trail) and returns
    /// the reversed row's id + rate + committed cents, the same
    /// shape as `correct_charity_income`, so the client reuses
    /// `CharityIncomeResult` — the committed figure is what the
    /// reversal removes from Total. Until the SQL is applied live
    /// this RPC does not exist and the call fails with a
    /// plain-language error; nothing is changed.
    public func reverseCharityIncome(
        pIncomeId: UUID
    ) async throws -> CharityIncomeResult {
        try await call(name: "reverse_charity_income", params: [
            "p_income_id": pIncomeId.uuidString,
        ])
    }

    /// `record_charity_gift(p_household_id, p_merchant, p_amount_cents,
    /// p_date, p_card_suffix, p_note, p_dedupe_hash, p_client_key)`
    /// (`r13-charity.sql:255-317` / `r13-gift-idempotency.sql`).
    /// Admin only; amount positive; date ≥ 2026-11-01; suffix exactly
    /// 4 digits. `p_dedupe_hash` is SHA-256 hex of
    /// `"charity|\(date)|\(merchant)|\(amount)|\(suffix)|\(nonce)"`
    /// with a fresh UUID nonce per submit (live.js:4296); `p_client_key`
    /// is a UUID reused across retries of the same attempt
    /// (live.js:4299-4301). `replayed: true` means the gift was
    /// already recorded under that key.
    public func recordCharityGift(
        pHouseholdId: UUID,
        pMerchant: String,
        pAmountCents: Int,
        pDate: String,
        pCardSuffix: String,
        pNote: String,
        pDedupeHash: String,
        pClientKey: String
    ) async throws -> CharityGiftResult {
        try await call(name: "record_charity_gift", params: [
            "p_household_id": pHouseholdId.uuidString,
            "p_merchant": pMerchant,
            "p_amount_cents": pAmountCents,
            "p_date": pDate,
            "p_card_suffix": pCardSuffix,
            "p_note": pNote,
            "p_dedupe_hash": pDedupeHash,
            "p_client_key": pClientKey,
        ])
    }

    /// Convenience: build the gift dedupe hash for one submit, with a
    /// fresh nonce (live.js:4293-4296). The nonce is returned so the
    /// caller can keep it with the attempt for a retry.
    public static func charityGiftDedupeHash(
        date: String, merchant: String, amountCents: Int, cardSuffix: String
    ) -> (hash: String, nonce: String) {
        let nonce = UUID().uuidString
        let hash = SHA256.hex("charity|\(date)|\(merchant)|\(amountCents)|\(cardSuffix)|\(nonce)")
        return (hash, nonce)
    }
}

// MARK: - Household & members

extension RPCClient {
    /// `create_household(p_name, p_invitation_code)` — the ONLY
    /// path to admin; on success the client sets membership
    /// directly (it does NOT re-read membership). Invite-only
    /// (Dec 30, 2026): creating a household needs an invitation
    /// code; joining one does not. The code is sent trimmed only
    /// (hyphens/spaces kept — the server normalizes), and the
    /// server's plain refusals surface exactly via
    /// `CreateHouseholdInvitation`.
    public func createHousehold(pName: String, invitationCode: String) async throws -> UUID {
        try await callScalar(name: "create_household", params: [
            "p_name": pName,
            "p_invitation_code": CreateHouseholdInvitation.trimmedCode(invitationCode),
        ])
    }

    /// `join_household_by_code(code)` (`n13-invite-rate-limit.sql:90-142`).
    /// Returns the household id, or nil when the code is invalid (the
    /// function logs the failed attempt and returns NULL instead of
    /// raising). The caller shows the same generic message either way:
    /// "Check the invite code and try again" (live.js:2706). Too many
    /// failed attempts raise "too many failed join attempts, try again
    /// later" (5/hour, all three buckets) — mapped to `.rateLimited`.
    public func joinHouseholdByCode(code: String) async throws -> UUID? {
        try await callOptionalScalar(name: "join_household_by_code", params: ["code": code])
    }

    /// `list_household_members()` (`signup-display-name.sql:207-236`).
    /// Every member of the CALLER's own household, in join order.
    /// Returns no full email — only `emailPrefix` as a name fallback.
    /// A caller in no household gets zero rows, never an error.
    public func listHouseholdMembers() async throws -> [MemberListRow] {
        try await call(name: "list_household_members", params: [:])
    }

    /// `remove_household_member(p_user_id)`
    /// (`household-roles-owner.sql` §3). OWNER ONLY since the Nov 11,
    /// 2026 roles decision; own household only; never yourself
    /// ("you cannot remove yourself"). The PR #57 "never the last
    /// admin" guard is gone: only the owner removes members, and the
    /// owner is always admin-capable, so no removal can strand the
    /// household without an admin.
    public func removeHouseholdMember(pUserId: UUID) async throws {
        try await callVoid(name: "remove_household_member", params: [
            "p_user_id": pUserId.uuidString,
        ])
    }

    /// `set_household_member_role(p_user_id, p_role)`
    /// (`household-roles-owner.sql` §4). Promote member -> admin
    /// (owner or admin may do it); demote admin -> member (OWNER
    /// ONLY). Refuses the owner's role, your own role, and roles
    /// outside 'admin'/'member'. Idempotent: already-that-role is a
    /// silent success.
    public func setHouseholdMemberRole(pUserId: UUID, pRole: HouseholdRole) async throws {
        try await callVoid(name: "set_household_member_role", params: [
            "p_user_id": pUserId.uuidString,
            "p_role": pRole.rawValue,
        ])
    }
}

// MARK: - Carried Debt fund (build 29, Nov 15, 2026)

extension RPCClient {
    /// `set_debt_repayment_rule(p_household_id, p_mode, p_percent_bp,
    /// p_fixed_cents)` (`debt-fund.sql` §5). Admin only. The mode is
    /// `percent` (p_percent_bp 0–10000), `fixed` (p_fixed_cents >= 0),
    /// `off` (both ignored) or `all` (both ignored — the whole
    /// remaining debt, even above the base; owner, Dec 2, 2026).
    /// Future-only: it applies to the current open week and future
    /// weeks; closed weeks keep their stored payment. Server-audited,
    /// same as `set_charity_default_rate`.
    public func setDebtRepaymentRule(pHouseholdId: UUID, rule: DebtRule) async throws {
        try await callVoid(name: "set_debt_repayment_rule", params: [
            "p_household_id": pHouseholdId.uuidString,
            "p_mode": rule.mode.rawValue,
            "p_percent_bp": rule.percentBp,
            "p_fixed_cents": rule.fixedCents,
        ])
    }

    /// `pay_debt_from_fund(p_household_id, p_amount_cents, p_note,
    /// p_override_reason)` (`debt-fund.sql` §6). Admin only. Moves
    /// money from the Extra Fund to pay the debt down, through
    /// `allocate_fund` — the same balance check and typed-override
    /// rule as Spend from Fund, so a short fund refuses
    /// "insufficient fund" unless an override reason is given (the
    /// caller surfaces that as `.insufficientFund`, like
    /// `allocateFund`). Refused when the amount exceeds the
    /// remaining debt — never silently partial. Returns the remaining
    /// debt in cents.
    public func payDebtFromFund(
        pHouseholdId: UUID,
        pAmountCents: Int,
        pNote: String,
        pOverrideReason: String?
    ) async throws -> Int {
        var params: [String: Any] = [
            "p_household_id": pHouseholdId.uuidString,
            "p_amount_cents": pAmountCents,
            "p_note": pNote,
        ]
        params["p_override_reason"] = pOverrideReason ?? NSNull()
        return try await callScalar(name: "pay_debt_from_fund", params: params)
    }

    /// `pay_debt_from_allowance(p_household_id, p_amount_cents,
    /// p_note, p_available_cents)` (owner, Dec 2, 2026 — allowance
    /// as a funding source): pay the carried debt down from THIS
    /// WEEK'S allowance instead of the fund. Parallel to
    /// `payDebtFromFund` — same debt guards (positive, ≤ remaining
    /// debt), plus the RPC refuses when the amount exceeds this
    /// week's Available (the caller passes the fresh compute-week
    /// figure — never let a manual payment drive Available
    /// negative) and when it exceeds the server's capacity ceiling
    /// (base less the effective rule payment less the set-aside
    /// less allowance already out this week). Records a
    /// `debt_payments` row with source 'allowance', this week, +
    /// audit. Returns the remaining debt in cents.
    public func payDebtFromAllowance(
        pHouseholdId: UUID,
        pAmountCents: Int,
        pNote: String,
        pAvailableCents: Int
    ) async throws -> Int {
        let params: [String: Any] = [
            "p_household_id": pHouseholdId.uuidString,
            "p_amount_cents": pAmountCents,
            "p_note": pNote,
            "p_available_cents": pAvailableCents,
        ]
        return try await callScalar(name: "pay_debt_from_allowance", params: params)
    }

    /// `transfer_allowance_to_fund(p_household_id, p_amount_cents,
    /// p_note, p_available_cents)` (owner, Dec 2, 2026 — allowance
    /// as a funding source): a ONE-TIME transfer from this week's
    /// allowance to the Extra Spending fund. Unlike the weekly
    /// set-aside (which lands at the week close), this credits the
    /// fund IMMEDIATELY — the `fund_ledger` row (kind
    /// 'allowance_transfer') IS the credit — and compute-week
    /// deducts it from this week's Available immediately. Refused
    /// when the amount exceeds this week's Available (the caller
    /// passes the fresh compute-week figure) or the server's
    /// capacity ceiling. Returns the remaining Available for this
    /// week, in cents.
    public func transferAllowanceToFund(
        pHouseholdId: UUID,
        pAmountCents: Int,
        pNote: String,
        pAvailableCents: Int
    ) async throws -> Int {
        let params: [String: Any] = [
            "p_household_id": pHouseholdId.uuidString,
            "p_amount_cents": pAmountCents,
            "p_note": pNote,
            "p_available_cents": pAvailableCents,
        ]
        return try await callScalar(name: "transfer_allowance_to_fund", params: params)
    }

    /// `clear_debt(p_household_id, p_note)` (`debt-fund.sql` §7).
    /// Admin only. Erases the balance — no money moves — and audits
    /// it. Refused when there is no debt to clear. Returns the
    /// cleared amount in cents.
    /// `clear_debt(p_household_id, p_note, p_amount_cents, p_percent_bp)`
    /// (build 30 — partial clear). Pass `pAmountCents` for an amount
    /// clear, `pPercentBp` for a percentage clear (basis points,
    /// floored server-side), or neither for a full clear. Only the
    /// given params are sent, so the server defaults apply. Returns
    /// the cleared cents.
    public func clearDebt(pHouseholdId: UUID, pNote: String, pAmountCents: Int? = nil, pPercentBp: Int? = nil) async throws -> Int {
        var params: [String: Any] = [
            "p_household_id": pHouseholdId.uuidString,
            "p_note": pNote,
        ]
        if let pAmountCents { params["p_amount_cents"] = pAmountCents }
        if let pPercentBp { params["p_percent_bp"] = pPercentBp }
        return try await callScalar(name: "clear_debt", params: params)
    }

    /// `add_debt(p_household_id, p_amount_cents, p_note)`
    /// (`add-set-debt.sql`, build 41). Admin only. Adds to the
    /// carried debt — records a `debt_adjustments` row and audits
    /// it. Returns the new balance in cents. The balance the app
    /// shows comes from compute-week, so the TS companions in the
    /// SQL file must be deployed before the new balance appears
    /// on Home/Funds/the widget.
    public func addDebt(pHouseholdId: UUID, pAmountCents: Int, pNote: String) async throws -> Int {
        try await callScalar(name: "add_debt", params: [
            "p_household_id": pHouseholdId.uuidString,
            "p_amount_cents": pAmountCents,
            "p_note": pNote,
        ])
    }

    /// `set_debt(p_household_id, p_amount_cents, p_note)`
    /// (`add-set-debt.sql`, build 41). Admin only. Sets the carried
    /// debt to the given total — the adjustment is the delta against
    /// the current balance. Raises when the debt is already that
    /// amount (the client pre-validates). Returns the new balance.
    public func setDebt(pHouseholdId: UUID, pAmountCents: Int, pNote: String) async throws -> Int {
        try await callScalar(name: "set_debt", params: [
            "p_household_id": pHouseholdId.uuidString,
            "p_amount_cents": pAmountCents,
            "p_note": pNote,
        ])
    }

    // MARK: - Fund rename (build 37)
    //
    // `set_fund_name(p_household_id, p_fund_key, p_name)`
    // (`supabase/fund-names.sql`). Admin only. `pFundKey` is one of
    // spending / fund / charity / debt. `pName` is stored exactly as
    // typed; an empty name resets that fund to its default. Returns
    // the household's updated fund_names map.
    public func setFundName(pHouseholdId: UUID, pFundKey: String, pName: String) async throws -> [String: String] {
        try await call(name: "set_fund_name", params: [
            "p_household_id": pHouseholdId.uuidString,
            "p_fund_key": pFundKey,
            "p_name": pName,
        ])
    }

    // MARK: - Household rename (owner, Nov 27, 2026)
    //
    // `rename_household(p_household_id, p_name)`
    // (`supabase/rename-household.sql`). OWNER-ONLY — the caller
    // must be the household's creator (`households.owner_id`),
    // the same owner check the Members screen uses client-side
    // for the invite code. `pName` is stored exactly as typed
    // (trimmed, no Title Case forcing); a blank name is refused
    // and names are capped at 80 characters, the same cap as
    // creation. Returns the stored name. A no-op (already that
    // name) succeeds silently. Degrades gracefully when the
    // migration is not applied yet: the call fails and the caller
    // shows a plain-language error.
    public func renameHousehold(pHouseholdId: UUID, pName: String) async throws -> String {
        try await callScalar(name: "rename_household", params: [
            "p_household_id": pHouseholdId.uuidString,
            "p_name": pName,
        ])
    }

    // `set_fund_icon(p_household_id, p_fund_key, p_icon)`
    // (`supabase/fund-icons.sql`, build 41 — mirrors set_fund_name).
    // Admin only. `pFundKey` is one of spending / fund / charity /
    // debt. `pIcon` is the SF Symbol name as picked in the app,
    // stored exactly as picked; an empty icon resets that fund to
    // its default icon. Returns the household's updated fund_icons
    // map.
    public func setFundIcon(pHouseholdId: UUID, pFundKey: String, pIcon: String) async throws -> [String: String] {
        try await call(name: "set_fund_icon", params: [
            "p_household_id": pHouseholdId.uuidString,
            "p_fund_key": pFundKey,
            "p_icon": pIcon,
        ])
    }

    // `set_fund_prominence(p_household_id, p_fund_key, p_prominence)`
    // (`supabase/fund-prominence.sql`, build 46 — mirrors
    // set_fund_icon). Admin only. `pFundKey` is one of spending /
    // fund / charity / debt. `pProminence` is one of hero / card /
    // quiet; an empty prominence resets that fund to its default
    // Home prominence. Returns the household's updated
    // fund_prominence map.
    public func setFundProminence(pHouseholdId: UUID, pFundKey: String, pProminence: String) async throws -> [String: String] {
        try await call(name: "set_fund_prominence", params: [
            "p_household_id": pHouseholdId.uuidString,
            "p_fund_key": pFundKey,
            "p_prominence": pProminence,
        ])
    }

    /// `set_fund_hidden(p_household_id, p_fund_key, p_hidden)`
    /// (`supabase/fund-hidden.sql`, build 47 — owner, Nov 19,
    /// 2026): hides a fund from Home, or shows it again. Only
    /// Savings ("fund") and Overspent (Past) ("debt") may be
    /// hidden — Spending and Charity are built in and the server
    /// refuses them. Returns the household's updated fund_hidden
    /// map (fund key → true). Hiding never touches the fund's
    /// prominence, so showing it again puts it back where it was.
    public func setFundHidden(pHouseholdId: UUID, pFundKey: String, pHidden: Bool) async throws -> [String: Bool] {
        try await call(name: "set_fund_hidden", params: [
            "p_household_id": pHouseholdId.uuidString,
            "p_fund_key": pFundKey,
            "p_hidden": pHidden,
        ])
    }

    // MARK: - Display-name sync (build 43, item 9)
    //
    // `sync_my_display_name(p_display_name)`
    // (`supabase/display-name-sync.sql`). `household_members.display_name`
    // is a snapshot copied from auth metadata only at member creation,
    // so a rename in Profile never reached the Members list on other
    // members' devices. The client calls this best-effort right after
    // Save Name writes the metadata; it updates the caller's member
    // rows in every household. Void on success; throws (e.g. function
    // not yet applied live) — callers must swallow the error, never
    // fail the save.
    public func syncMyDisplayName(_ name: String) async throws {
        try await callVoid(name: "sync_my_display_name", params: [
            "p_display_name": name,
        ])
    }

    // MARK: - Merchant name rules (build 30, task E)
    //
    // Teachable rename + saved list. All four RPCs are admin-only
    // server-side. `pFixedKind` is one of charge / refund /
    // fund_charge / payment / cashback / charity / transfer /
    // income / expense, or nil for name-only. The server stores display
    // names UPPER (like every `transactions.merchant` value).

    /// `create_merchant_rule(p_household_id, p_pattern,
    /// p_match_type, p_display_name, p_fixed_kind)` — returns the
    /// rule id. `pMatchType` is "exact" or "includes".
    public func createMerchantRule(pHouseholdId: UUID, pPattern: String, pMatchType: String, pDisplayName: String, pFixedKind: String?) async throws -> UUID {
        try await callScalar(name: "create_merchant_rule", params: [
            "p_household_id": pHouseholdId.uuidString,
            "p_pattern": pPattern,
            "p_match_type": pMatchType,
            "p_display_name": pDisplayName,
            "p_fixed_kind": pFixedKind ?? NSNull(),
        ])
    }

    /// `create_merchant_rule` 6-arg overload (owner, Nov 30, 2026 —
    /// P2P review queue, layer 2): same as above plus `p_p2p_method`
    /// — 'zelle' | 'paypal' | 'venmo' | 'cash_app' | 'not_p2p', or
    /// nil for a method-less rule. The server returns the existing
    /// rule's id (and updates its method) when the pattern already
    /// has a rule. The Actions sheet's Mark-as calls this so future
    /// payments from the merchant stamp automatically.
    public func createMerchantRule(pHouseholdId: UUID, pPattern: String, pMatchType: String, pDisplayName: String, pFixedKind: String?, pP2PMethod: String?) async throws -> UUID {
        try await callScalar(name: "create_merchant_rule", params: [
            "p_household_id": pHouseholdId.uuidString,
            "p_pattern": pPattern,
            "p_match_type": pMatchType,
            "p_display_name": pDisplayName,
            "p_fixed_kind": pFixedKind ?? NSNull(),
            "p_p2p_method": pP2PMethod ?? NSNull(),
        ])
    }

    /// `create_merchant_rule` 7-arg overload (owner, Dec 1, 2026 —
    /// merchant-editor rethink): same as the 6-arg overload plus
    /// `p_scope_suffixes` — the card suffixes this rule applies
    /// to, or null for all accounts (the column default). Written
    /// against the rule-scope contract; the server half lands in
    /// parallel — until it does this overload fails server-side
    /// and the caller reports the server side as pending, never
    /// as a different column or RPC name.
    public func createMerchantRule(pHouseholdId: UUID, pPattern: String, pMatchType: String, pDisplayName: String, pFixedKind: String?, pP2PMethod: String?, pScopeSuffixes: [String]?) async throws -> UUID {
        try await callScalar(name: "create_merchant_rule", params: [
            "p_household_id": pHouseholdId.uuidString,
            "p_pattern": pPattern,
            "p_match_type": pMatchType,
            "p_display_name": pDisplayName,
            "p_fixed_kind": pFixedKind ?? NSNull(),
            "p_p2p_method": pP2PMethod ?? NSNull(),
            "p_scope_suffixes": pScopeSuffixes ?? NSNull(),
        ])
    }

    /// `create_merchant_rule` 9-arg overload (owner, Dec 1, 2026 —
    /// Counts-as + expense ordering): same as the 8-arg overload
    /// plus `p_expense_frequency` as the 9th argument — the
    /// frequency an expense rule stamps on future matching rows
    /// ('weekly' | 'monthly' | 'quarterly' | 'yearly' |
    /// 'one_time'), or null when the rule is not an expense rule.
    /// The app passes the picked frequency when fixed_kind is
    /// 'expense', else null. `p_icon_domain` (8th) is the rule's
    /// server-side icon domain — the app carries the loaded value
    /// through, nil for a new rule; the editor never sets it.
    public func createMerchantRule(pHouseholdId: UUID, pPattern: String, pMatchType: String, pDisplayName: String, pFixedKind: String?, pP2PMethod: String?, pScopeSuffixes: [String]?, pIconDomain: String?, pExpenseFrequency: String?) async throws -> UUID {
        try await callScalar(name: "create_merchant_rule", params: [
            "p_household_id": pHouseholdId.uuidString,
            "p_pattern": pPattern,
            "p_match_type": pMatchType,
            "p_display_name": pDisplayName,
            "p_fixed_kind": pFixedKind ?? NSNull(),
            "p_p2p_method": pP2PMethod ?? NSNull(),
            "p_scope_suffixes": pScopeSuffixes ?? NSNull(),
            "p_icon_domain": pIconDomain ?? NSNull(),
            "p_expense_frequency": pExpenseFrequency ?? NSNull(),
        ])
    }

    /// `resolve_p2p_review_item(p_item_id, p_method)` (owner, Nov
    /// 30, 2026 — P2P review queue, layer 2): admin-only. The
    /// answer becomes a merchant rule (so the merchant is never
    /// asked about again) and stamps the row — except 'not_p2p',
    /// which teaches "never flag this merchant" and leaves the row
    /// unstamped. `pMethod` is one of the five values above.
    public func resolveP2PReviewItem(pItemId: UUID, pMethod: String) async throws {
        try await callVoid(name: "resolve_p2p_review_item", params: [
            "p_item_id": pItemId.uuidString,
            "p_method": pMethod,
        ])
    }

    // MARK: - Conflicting merchant rules (build 140, owner Dec 2,
    // 2026 — TOIREM / TOIREMORG). Server patch:
    // supabase/merchant-rule-conflicts.sql. Detection flags
    // pairs whose squashed patterns overlap and which disagree
    // on display name or fixed kind; the app never merges or
    // deletes on its own — Merge is the owner's explicit tap on
    // one pair (owner, Dec 2, 2026).

    /// `detect_merchant_rule_conflicts(p_household_id)`: refreshes
    /// the pending flags for the household and returns them.
    public func detectMerchantRuleConflicts(pHouseholdId: UUID) async throws -> [MerchantRuleConflict] {
        try await call(name: "detect_merchant_rule_conflicts", params: [
            "p_household_id": pHouseholdId.uuidString,
        ])
    }

    /// `resolve_merchant_rule_conflict(p_conflict_id)`: "Keep Both"
    /// — the human decided the two rules are both wanted.
    /// Admin-only.
    public func resolveMerchantRuleConflict(pConflictId: UUID) async throws {
        try await callVoid(name: "resolve_merchant_rule_conflict", params: [
            "p_conflict_id": pConflictId.uuidString,
        ])
    }

    /// `merge_merchant_rule_conflict(p_conflict_id,
    /// p_winner_rule_id)`: "Merge" (owner, Dec 2, 2026) — the
    /// human picked one rule to keep; the other rule's pattern
    /// becomes an extra spelling of the kept rule, and the pair
    /// is marked 'merged'. Admin-only. One atomic server call.
    public func mergeMerchantRuleConflict(pConflictId: UUID, pWinnerRuleId: UUID) async throws {
        try await callVoid(name: "merge_merchant_rule_conflict", params: [
            "p_conflict_id": pConflictId.uuidString,
            "p_winner_rule_id": pWinnerRuleId.uuidString,
        ])
    }

    // MARK: - Split transactions (owner, Dec 1, 2026 — Purchases
    // & Tzedaka only). Written against the server contract; the
    // server half lands in parallel — until it does these calls
    // fail server-side and the caller reports the server side as
    // pending, never as a different RPC name.

    /// `set_transaction_split(p_transaction_id, p_parts)`:
    /// replaces a purchase's parts with `pParts` — an array of
    /// `{destination, amount_cents}` that must sum exactly to the
    /// transaction amount (the server validates). An empty array
    /// clears the split. `destination` is 'spending' | 'tzedaka'.
    public func setTransactionSplit(pTransactionId: UUID, pParts: [(destination: SplitDestination, amountCents: Int)]) async throws {
        let parts: [[String: Any]] = pParts.map { part in
            ["destination": part.destination.rawValue, "amount_cents": part.amountCents]
        }
        try await callVoid(name: "set_transaction_split", params: [
            "p_transaction_id": pTransactionId.uuidString,
            "p_parts": parts,
        ])
    }

    /// `get_transaction_split(p_transaction_id)`: the purchase's
    /// parts, in sort order — empty when it is not split.
    public func getTransactionSplit(pTransactionId: UUID) async throws -> [SplitAllocation] {
        try await call(name: "get_transaction_split", params: [
            "p_transaction_id": pTransactionId.uuidString,
        ])
    }

    /// `decide_split_refund_review(p_review_item_id,
    /// p_destination)`: the one-tap answer for a refund on a split
    /// charge — which part the refund comes off, 'spending' |
    /// 'tzedaka'. A pending (undecided) refund affects no totals
    /// until this is called.
    public func decideSplitRefundReview(pReviewItemId: UUID, pDestination: SplitDestination) async throws {
        try await callVoid(name: "decide_split_refund_review", params: [
            "p_review_item_id": pReviewItemId.uuidString,
            "p_destination": pDestination.rawValue,
        ])
    }

    /// `update_merchant_rule(p_rule_id, p_display_name,
    /// p_fixed_kind, p_match_type, p_pattern)` — the pattern is
    /// editable (owner, Nov 15, 2026 — build 34): pass the new
    /// pattern, or nil to keep the existing one (an empty pattern
    /// also keeps it — the server never saves a blank pattern).
    /// Saving re-applies the rule to matching rows server-side.
    /// `pMatchType` is "exact" or "includes".
    public func updateMerchantRule(pRuleId: UUID, pDisplayName: String, pFixedKind: String?, pMatchType: String, pPattern: String? = nil) async throws {
        try await callVoid(name: "update_merchant_rule", params: [
            "p_rule_id": pRuleId.uuidString,
            "p_display_name": pDisplayName,
            "p_fixed_kind": pFixedKind ?? NSNull(),
            "p_match_type": pMatchType,
            "p_pattern": pPattern ?? NSNull(),
        ])
    }

    /// `update_merchant_rule` 6-arg overload (owner, Nov 30, 2026 —
    /// P2P review queue, layer 2): same as above plus
    /// `p_p2p_method`. Verified live via pg_proc. Passing null
    /// for p_p2p_method CLEARS the method on update (it only
    /// leaves it untouched on create), so callers must always
    /// pass the new method — never null.
    public func updateMerchantRule(pRuleId: UUID, pDisplayName: String, pFixedKind: String?, pMatchType: String, pPattern: String?, pP2PMethod: String) async throws {
        try await callVoid(name: "update_merchant_rule", params: [
            "p_rule_id": pRuleId.uuidString,
            "p_display_name": pDisplayName,
            "p_fixed_kind": pFixedKind ?? NSNull(),
            "p_match_type": pMatchType,
            "p_pattern": pPattern ?? NSNull(),
            "p_p2p_method": pP2PMethod,
        ])
    }

    /// `update_merchant_rule` 7-arg overload (owner, Dec 1, 2026 —
    /// merchant-editor rethink): same as the 6-arg overload plus
    /// `p_scope_suffixes` — null clears the scope (all accounts),
    /// an array scopes the rule to those card suffixes.
    /// `p_p2p_method` keeps the 6-arg overload's rule: null
    /// CLEARS the method, so callers must always pass the current
    /// method — never null when one is set. Written against the
    /// rule-scope contract; the server half lands in parallel.
    public func updateMerchantRule(pRuleId: UUID, pDisplayName: String, pFixedKind: String?, pMatchType: String, pPattern: String?, pP2PMethod: String?, pScopeSuffixes: [String]?) async throws {
        try await callVoid(name: "update_merchant_rule", params: [
            "p_rule_id": pRuleId.uuidString,
            "p_display_name": pDisplayName,
            "p_fixed_kind": pFixedKind ?? NSNull(),
            "p_match_type": pMatchType,
            "p_pattern": pPattern ?? NSNull(),
            "p_p2p_method": pP2PMethod ?? NSNull(),
            "p_scope_suffixes": pScopeSuffixes ?? NSNull(),
        ])
    }

    /// `update_merchant_rule` 9-arg overload (owner, Dec 1, 2026 —
    /// Counts-as + expense ordering): same as the 8-arg overload
    /// plus `p_expense_frequency` as the 9th argument — the
    /// frequency an expense rule stamps on future matching rows,
    /// or null when the rule is not an expense rule (null clears
    /// it, so a rule changed away from Expense drops its
    /// frequency). `p_icon_domain` (8th) is carried through from
    /// the loaded rule — the overload SETS it, so passing null
    /// would wipe a stored icon domain the editor never shows.
    /// The server half is live (verified Dec 1, 2026 via pg_proc).
    public func updateMerchantRule(pRuleId: UUID, pDisplayName: String, pFixedKind: String?, pMatchType: String, pPattern: String?, pP2PMethod: String?, pScopeSuffixes: [String]?, pIconDomain: String?, pExpenseFrequency: String?) async throws {
        try await callVoid(name: "update_merchant_rule", params: [
            "p_rule_id": pRuleId.uuidString,
            "p_display_name": pDisplayName,
            "p_fixed_kind": pFixedKind ?? NSNull(),
            "p_match_type": pMatchType,
            "p_pattern": pPattern ?? NSNull(),
            "p_p2p_method": pP2PMethod ?? NSNull(),
            "p_scope_suffixes": pScopeSuffixes ?? NSNull(),
            "p_icon_domain": pIconDomain ?? NSNull(),
            "p_expense_frequency": pExpenseFrequency ?? NSNull(),
        ])
    }

    /// `delete_merchant_rule(p_rule_id)`.
    public func deleteMerchantRule(pRuleId: UUID) async throws {
        try await callVoid(name: "delete_merchant_rule", params: [
            "p_rule_id": pRuleId.uuidString,
        ])
    }

    /// `record_merchant_separation(p_household_id, p_name_a,
    /// p_name_b)` (owner, Nov 30, 2026 — Possibly Same Merchant):
    /// admin-only. Records that two spellings are different
    /// merchants, so the Review section never suggests the pair
    /// again. Idempotent — recording the same pair twice is one
    /// row.
    public func recordMerchantSeparation(pHouseholdId: UUID, pNameA: String, pNameB: String) async throws {
        try await callVoid(name: "record_merchant_separation", params: [
            "p_household_id": pHouseholdId.uuidString,
            "p_name_a": pNameA,
            "p_name_b": pNameB,
        ])
    }

    /// `delete_merchant_alias(p_household_id, p_name_a, p_name_b)`
    /// (owner, Nov 30, 2026 — Included spellings): admin-only.
    /// Removes one recorded alias pair, so future rows with that
    /// spelling stop being treated as the same merchant.
    /// Already-renamed rows keep their current name.
    public func deleteMerchantAlias(pHouseholdId: UUID, pNameA: String, pNameB: String) async throws {
        try await callVoid(name: "delete_merchant_alias", params: [
            "p_household_id": pHouseholdId.uuidString,
            "p_name_a": pNameA,
            "p_name_b": pNameB,
        ])
    }

    /// `rename_transaction_and_apply_rule(p_transaction_id,
    /// p_display_name, p_fixed_kind, p_match_type, p_pattern)` —
    /// teaches the rule from this transaction's spelling and applies
    /// it to all matching old rows. Returns the renamed-row count
    /// and the taught (or reused) rule's id. `p_pattern` (build 74): the words an 'includes' rule
    /// matches on, editable in the Rename Merchant sheet — nil
    /// keeps the transaction's own bank name. Ignored for 'exact'.
    public func renameTransactionAndApplyRule(pTransactionId: UUID, pDisplayName: String, pFixedKind: String?, pMatchType: String = "exact", pPattern: String? = nil) async throws -> RenameTransactionResult {
        try await callScalar(name: "rename_transaction_and_apply_rule", params: [
            "p_transaction_id": pTransactionId.uuidString,
            "p_display_name": pDisplayName,
            "p_fixed_kind": pFixedKind ?? NSNull(),
            "p_match_type": pMatchType,
            "p_pattern": pPattern ?? NSNull(),
        ])
    }

    /// `apply_merchant_rules_to_household(p_household_id)` —
    /// re-applies every rule to every row in the household.
    public func applyMerchantRulesToHousehold(pHouseholdId: UUID) async throws {
        try await callVoid(name: "apply_merchant_rules_to_household", params: [
            "p_household_id": pHouseholdId.uuidString,
        ])
    }
}
