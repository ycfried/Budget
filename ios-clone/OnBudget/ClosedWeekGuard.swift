import Foundation
import SwiftUI
import OnBudgetKit

// MARK: - Closed-week guard (owner, Dec 3, 2026 — v1)
//
// Changing a transaction in a week that already closed ripples through
// the week-close walk into today's debt and spending balances, so a
// guarded mutation on a closed week asks first instead of applying
// silently. Confirm-first, NOT a hard block — legitimate fixes (the
// Tidewater re-tag) stay possible. The open (current) week is never
// guarded. Locked weeks (35-day rule) confirm the same way (owner,
// Dec 17, 2026 — changing the Nov 2 Nordstrom rows hit the raw
// server refusal "week is locked: a locked-week transaction cannot
// be changed here", a dead end): the alert explains in plain words
// that the week is locked and the change will recalculate debt and
// spending, and Continue applies it — the server flags the locked
// week for recompute so the debt chain actually moves.
//
// The flow, per mutation: the view model pre-checks the row's week
// (a `week_closes` row exists for it) BEFORE any optimistic update
// or toast. Closed → it stores a `ClosedWeekConfirm` and returns
// false (the sheet stays open); the view renders the native alert
// from that state. Continue → `confirmClosedWeek(_:)` re-runs the
// stored mutation with `p_confirm_closed_week=true` (the pending
// is passed in — see the protocol note below). Cancel → the
// alert clears the state and nothing happens. The server's
// `closed_week` reply is the backstop (race / no pre-check): the
// catch parses the week range out of the server's own message
// (Dec 3, 2026 — N-F2), so the alert names the week the server
// refused on — the refund's week and the purchase's week can
// differ — and the retry works exactly as if the pre-check had
// fired.
//
// Server contract (PR #152, matches the pinned spec): six RPCs gain
// `p_confirm_closed_week boolean DEFAULT false` (reclassify,
// exclude, restore, link, unlink, resolve_duplicate_candidate);
// the error is `closed_week: week <week_start> to <week_end>`
// (SQLSTATE P0001, HTTP 400); `separate` is never guarded. The app
// detects the error by the `closed_week` substring (see
// `OnBudgetError.closedWeek`) and takes the week label from the row
// itself. NOT guarded in v1 (no server flag): force-restore (the
// server's six do not include it), manual-row permanent delete
// (`delete_transaction`), and mark-as-charity (its own RPC) —
// follow-ups when the server guards them.

/// A closed week: the Sunday it starts, the Saturday it ends, and
/// the compact range for the confirm copy ("Nov 15–21").
public struct ClosedWeek: Equatable {
    public let weekStart: String
    public let weekEnd: String
    public var label: String { MoneyFormat.weekRangeLabel(weekStart: weekStart) ?? weekStart }
    /// Past the 35-day lock (owner, Dec 17, 2026): the confirm
    /// copy says so plainly instead of the server's raw refusal.
    public var isLocked: Bool { MoneyFormat.isWeekLocked(weekStart: weekStart) }

    public init(weekStart: String) {
        self.weekStart = weekStart
        self.weekEnd = MoneyFormat.weekEnd(for: weekStart) ?? weekStart
    }

    /// Parse the week out of the server's `closed_week` error
    /// ("closed_week: week 2026-11-08 to 2026-11-14", Dec 3,
    /// 2026 — N-F2): the server guards BOTH weeks of a link /
    /// unlink and names the earliest closed one, so the backstop
    /// must name the server's week, not the week derived from
    /// the refund row — which can be the open week. Nil when the
    /// message carries no YYYY-MM-DD date.
    public static func fromServerMessage(_ message: String) -> ClosedWeek? {
        for token in message.split(separator: " ") {
            let text = String(token)
            // A genuine week start: parses AND is itself a Sunday
            // (sunday(for:) normalises any date, so equality is
            // the check that this token is the week's start, not
            // the week's end or another date in the message).
            guard text.count == 10,
                  text[text.index(text.startIndex, offsetBy: 4)] == "-",
                  text[text.index(text.startIndex, offsetBy: 7)] == "-",
                  MoneyFormat.sunday(for: text) == text else { continue }
            return ClosedWeek(weekStart: text)
        }
        return nil
    }
}

/// The server's closed/locked-week refusal message, whichever
/// form it took (owner, Dec 17, 2026): `closed_week: week …`
/// from the guard, or the older raw `week is locked: …` from an
/// RPC's 35-day check when the pre-check missed (no close row
/// read, race). Both mean the same thing to the user — confirm
/// first, then Continue recalculates — so every backstop catch
/// routes through here instead of toasting the raw refusal.
public func closedWeekRefusalMessage(_ error: Error) -> String? {
    guard let budgetError = error as? OnBudgetError else { return nil }
    switch budgetError {
    case .closedWeek(let message), .weekLocked(let message):
        return message
    default:
        return nil
    }
}

/// A guarded mutation, stored so Continue can re-run it with
/// confirm=true. Only the payload the retry needs — the view models
/// each map their cases onto their own mutation functions.
public enum ClosedWeekMutation: Equatable {
    case reclassify(transaction: Transaction, kind: TransactionKind, reason: String)
    case exclude(transaction: Transaction, reason: String)
    /// Delete of a bank/email/file row — an exclude under the hood
    /// (same RPC) with the delete toast ("Moved to trash bin."),
    /// so it is its own case rather than `.exclude`.
    case delete(transaction: Transaction, reason: String)
    case restore(transaction: Transaction)
    /// Restore a MERGED duplicate from Trash (Funds review): the
    /// row is identified by the candidate's duplicateTransactionId
    /// — the full Transaction row is not loaded — so the retry
    /// carries the candidate, not the row.
    case restoreResolvedDuplicate(candidate: DuplicateCandidate)
    case linkRefund(refund: Transaction, purchase: Transaction)
    case unlinkRefund(refund: Transaction)
    case resolveDuplicate(candidate: DuplicateCandidate, action: DuplicateResolutionAction)
    /// Decide where a dismissed refund's money goes (owner, Dec 9,
    /// 2026 — refund choose-category): the refund, the chosen
    /// destination, and the event fund when the destination is
    /// `eventFund`. The server guards the refund's dated week.
    case decideRefundDestination(refund: Transaction, destination: RefundDestination, fundId: UUID?)
    case changeRefundDestination(refund: Transaction, destination: RefundDestination?, fundId: UUID?)
}

/// The pending confirm: the week to name and the mutation to retry.
/// Identifiable so views can render it with the native `.alert`.
public struct ClosedWeekConfirm: Identifiable {
    public let id = UUID()
    public let week: ClosedWeek
    public let mutation: ClosedWeekMutation
}

/// What a view model must offer for the guard alert. Both mutation
/// owners (TransactionsViewModel, FundsViewModel) conform; the views
/// render one shared `.closedWeekGuardAlert` from it.
/// Dec 4, 2026 (owner — vacation fix, the Link that did nothing):
/// `confirmClosedWeek` takes the pending confirm AS ITS ARGUMENT —
/// the value the alert is presenting — and never reads the published
/// `pendingClosedWeek` state. The alert's dismissal nils that state
/// (the `isPresented` binding setter) and runs BEFORE the Continue
/// button's Task body executes, so the old no-arg read always found
/// nil and returned false: Continue silently did nothing, for every
/// guarded mutation (link, unlink, reclassify, exclude, delete,
/// restore, resolve duplicate). Passing the presenting value (which
/// SwiftUI captures when the alert is shown) removes the race.
public protocol ClosedWeekConfirming: AnyObject {
    var pendingClosedWeek: ClosedWeekConfirm? { get set }
    /// Re-run the stored mutation with confirm=true. True when the
    /// mutation was accepted (optimistic, like the original call) so
    /// a sheet can dismiss; false when nothing was pending.
    func confirmClosedWeek(_ pending: ClosedWeekConfirm) async -> Bool
}

/// The pre-check for one row's date (`YYYY-MM-DD`): the week the row
/// belongs to is closed when it ENDED (its Sunday is before the
/// current Sunday) AND a `week_closes` row exists for it. Locked
/// weeks (35-day rule) confirm too (owner, Dec 17, 2026) — the
/// alert names the lock and Continue recalculates from that week.
/// Nil when the week is open or unclosed. Fault-tolerant:
/// a failed close-row read is "not closed" — the server's
/// `closed_week` reply is the backstop.
public func closedWeek(
    for dateString: String,
    householdId: UUID,
    postgrest: PostgrestClient
) async -> ClosedWeek? {
    guard let weekStart = MoneyFormat.sunday(for: dateString),
          weekStart < MoneyFormat.currentSundayNY(),
          await postgrest.weekCloseExists(householdId: householdId, weekStart: weekStart)
    else { return nil }
    return ClosedWeek(weekStart: weekStart)
}

/// The pre-check for a link / unlink: BOTH weeks the server
/// guards (Dec 3, 2026 — R-N2). The refund's week and the
/// purchase's week can each be closed independently, and the
/// server refuses on the earliest closed one — so the confirm
/// must name the earliest closed week among the two dates, not
/// just the refund's. Nil when neither week's week is closed.
/// (A single-row mutation keeps using `closedWeek(for:)`.)
public func closedWeek(
    forDates dates: [String],
    householdId: UUID,
    postgrest: PostgrestClient
) async -> ClosedWeek? {
    var earliest: ClosedWeek?
    for date in dates {
        guard let found = await closedWeek(for: date, householdId: householdId, postgrest: postgrest) else { continue }
        if earliest == nil || found.weekStart < earliest!.weekStart {
            earliest = found
        }
    }
    return earliest
}

/// The pre-check for a duplicate resolve: the pair's rows, fetched
/// by id (a candidate carries ids, not dates). Returns the EARLIEST
/// closed week among them — the one the change would ripple from.
/// Nil when neither row's week is closed. Only the merge action
/// calls this; Separate touches nothing and is never guarded.
public func closedWeek(
    forTransactionIds ids: [UUID],
    householdId: UUID,
    postgrest: PostgrestClient
) async -> ClosedWeek? {
    struct DateRow: Decodable { let date: String }
    guard !ids.isEmpty else { return nil }
    let rows: [DateRow] = (try? await postgrest.fetch(PostgrestQuery(
        table: "transactions",
        columns: "date",
        filters: [.householdId(householdId), .in("id", ids.map(\.uuidString))]
    ))) ?? []
    var earliest: ClosedWeek?
    for row in rows {
        if let closed = await closedWeek(for: row.date, householdId: householdId, postgrest: postgrest) {
            if earliest == nil || closed.weekStart < earliest!.weekStart {
                earliest = closed
            }
        }
    }
    return earliest
}

extension View {
    /// The native confirm alert for a pending closed-week mutation.
    /// Cancel clears the state (do nothing); Continue re-runs the
    /// stored mutation with confirm=true and, when it is accepted,
    /// calls `onConfirmed` (a sheet passes its dismiss there; a page
    /// passes nothing). Attach it next to the view model's failure
    /// alert on every surface a guarded mutation can originate from
    /// — the alert must live on the presenting sheet/page itself,
    /// never the parent (T-P2-1: a parent's alert never surfaces
    /// above a presented sheet).
    ///
    /// Dec 7, 2026 (reclassify glitch, build 149 video): that
    /// T-P2-1 claim is WRONG for this alert. When the guard fires
    /// from inside the Actions sheet, the PARENT's attachment
    /// presents over the list and the sheet dismisses — the
    /// sheet's own attachment does NOT win, as the comment
    /// claimed. Continue on the parent's alert then does nothing
    /// (the row stays Payment, no toast): the sheet-dismissal
    /// breaks the Continue → mutation chain. So a parent that
    /// also hosts sheets must pass `isEnabled: false` while one
    /// of those sheets is up, leaving the sheet's own attachment
    /// as the only live one. The parent's attachment stays for
    /// the backstop only (a `closed_week` refusal landing after
    /// its sheet already dismissed, when no sheet is up).
    /// Default true, so existing single-surface call sites are
    /// unaffected.
    func closedWeekGuardAlert<Confirming: ClosedWeekConfirming>(
        confirming: Confirming,
        onConfirmed: (() -> Void)? = nil,
        isEnabled: Bool = true
    ) -> some View {
        alert(
            confirming.pendingClosedWeek?.week.isLocked == true ? "Locked Week" : "Closed Week",
            isPresented: Binding(
                get: { isEnabled && confirming.pendingClosedWeek != nil },
                set: { if !$0 { confirming.pendingClosedWeek = nil } }
            ),
            presenting: confirming.pendingClosedWeek
        ) { confirm in
            Button("Continue") {
                Task {
                    if await confirming.confirmClosedWeek(confirm) { onConfirmed?() }
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: { confirm in
            if confirm.week.isLocked {
                Text("This is in the week of \(confirm.week.label), which is locked because it ended more than five weeks ago. Changing it will recalculate your debt and spending from that week. Continue?")
            } else {
                Text("This is in a closed week, \(confirm.week.label). Changing it will recalculate your debt and spending. Continue?")
            }
        }
    }
}
