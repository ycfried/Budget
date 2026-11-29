import Foundation

// MARK: - Event spending funds (owner, Nov 28, 2026 — core)
//
// A temporary/event spending fund is a named secondary allowance
// (anniversary, holiday, vacation) with a one-time cap. Sealed spec
// (owner, Nov 27, 2026):
//   (1) BUDGET CAP, NOT A MONEY POT — no money moves. Unspent
//       disappears with the card when the fund ends; nothing to
//       return or reconcile.
//   (2) THE TAG WORKS BOTH WAYS — assign a transaction to a fund,
//       move it back to regular spending, or move it to another fund.
//   (3) CORE FIRST — the recurring funding schedule is NOT built here.
//
// A fund is active while status == 'active' AND (ends_on is nil OR
// ends_on >= today). Ending a fund is a status change, not a delete,
// so already-tagged transactions stay tagged (and out of weekly
// spending). Deleting a fund untags its transactions back to regular
// spending first (server-side, in delete_event_fund).
//
// Spent is a display aggregation over the tagged rows: tagged live
// charges, minus refunds linked to those charges (a refund on a
// fund-tagged purchase goes back to the fund, never to weekly
// spending — engine.mjs linkedRefundSpendingPortionCents).

/// One row of `event_funds` (supabase/event-funds.sql).
public struct EventFund: Equatable, Codable, Identifiable, Sendable {
    public let id: UUID
    public let householdId: UUID
    public let name: String
    /// The cap, in cents — a separate amount the user puts in, NOT
    /// taken from the weekly allowance.
    public let amountCents: Int
    /// 'lifetime' | 'days' | 'week' | 'month' | 'dates'.
    public let durationType: String
    public let durationDays: Int?
    /// `YYYY-MM-DD`.
    public let startsOn: String
    public let endsOn: String?
    /// 'active' | 'ended'.
    public let status: String
    public let createdAt: String?

    public init(
        id: UUID, householdId: UUID, name: String, amountCents: Int,
        durationType: String, durationDays: Int? = nil,
        startsOn: String, endsOn: String? = nil,
        status: String = "active", createdAt: String? = nil
    ) {
        self.id = id
        self.householdId = householdId
        self.name = name
        self.amountCents = amountCents
        self.durationType = durationType
        self.durationDays = durationDays
        self.startsOn = startsOn
        self.endsOn = endsOn
        self.status = status
        self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey {
        case id, name, status
        case householdId = "household_id"
        case amountCents = "amount_cents"
        case durationType = "duration_type"
        case durationDays = "duration_days"
        case startsOn = "starts_on"
        case endsOn = "ends_on"
        case createdAt = "created_at"
    }

    /// True while the fund is live: status 'active' and the end date
    /// (when there is one) has not passed. `today` is a `YYYY-MM-DD`
    /// string — ISO dates compare lexicographically, so no date
    /// parsing is needed. Pure so the rule is unit-testable.
    public func isActive(asOf today: String) -> Bool {
        guard status == "active" else { return false }
        guard let ends = endsOn else { return true }
        return ends >= today
    }

    /// The plain-English duration for the card: "Lifetime",
    /// "10 days", "1 week", "1 month", or "Nov 8 – Nov 14".
    public var durationLabel: String {
        switch durationType {
        case "lifetime": return "Lifetime"
        case "days": return "\(durationDays ?? 0) days"
        case "week": return "1 week"
        case "month": return "1 month"
        case "dates":
            if let ends = endsOn {
                return "\(Self.shortDate(startsOn)) – \(Self.shortDate(ends))"
            }
            return "Exact dates"
        default: return "Lifetime"
        }
    }

    private static func shortDate(_ iso: String) -> String {
        let parts = iso.split(separator: "-")
        guard parts.count == 3, let month = Int(parts[1]), let day = Int(parts[2]),
              month >= 1 && month <= 12 else { return iso }
        let months = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
        return "\(months[month - 1]) \(day)"
    }

    /// What this fund has spent: its tagged live charges, minus
    /// refunds linked to those charges. Trashed / reversed rows
    /// never count, and a refund linked to a tagged charge counts
    /// here (back to the fund) instead of against weekly spending.
    /// Pure so the rule is unit-testable.
    public static func spentCents(transactions: [Transaction], fundId: UUID) -> Int {
        let tagged = transactions.filter {
            $0.eventFundId == fundId && !$0.isInTrash && $0.state != .reversed && $0.kind == .charge
        }
        let taggedIds = Set(tagged.map(\.id))
        let charges = tagged.reduce(0) { $0 + $1.amountCents }
        let refunds = transactions
            .filter { $0.kind == .refund && !$0.isInTrash && $0.state != .reversed }
            .filter { $0.originalPurchaseId != nil && taggedIds.contains($0.originalPurchaseId!) }
            .reduce(0) { $0 + abs($1.amountCents) }
        return max(0, charges - refunds)
    }

    /// What is left of the cap.
    public func leftCents(spent: Int) -> Int { max(0, amountCents - spent) }
}
