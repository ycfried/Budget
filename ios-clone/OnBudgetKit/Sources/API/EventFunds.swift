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
///
/// Savings (owner, Dec 1, 2026 — Savings is a spending fund): the
/// household's permanent Savings fund is ONE MORE event_funds row,
/// marked `kind == "savings"` (supabase/savings-as-spending-fund.sql).
/// It is lifetime, never ends, and its cap is the fund ledger — the
/// row's amount_cents is informational only. It must never render
/// in the event-fund lists (Home / Funds); it renders as the Savings
/// card and first in the Spending Fund picker. See `isSavings`.
public struct EventFund: Equatable, Codable, Identifiable, Sendable {
    public let id: UUID
    public let householdId: UUID
    public let name: String
    /// The cap, in cents — a separate amount the user puts in, NOT
    /// taken from the weekly allowance. For the Savings fund this is
    /// informational only: the ledger is the book.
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
    /// 'event' | 'savings' (migration default 'event'). The Savings
    /// fund is the one permanent ledger-backed fund; every other
    /// row is an ordinary event fund.
    public let kind: String

    public init(
        id: UUID, householdId: UUID, name: String, amountCents: Int,
        durationType: String, durationDays: Int? = nil,
        startsOn: String, endsOn: String? = nil,
        status: String = "active", createdAt: String? = nil,
        kind: String = "event"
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
        self.kind = kind
    }

    enum CodingKeys: String, CodingKey {
        case id, name, status, kind
        case householdId = "household_id"
        case amountCents = "amount_cents"
        case durationType = "duration_type"
        case durationDays = "duration_days"
        case startsOn = "starts_on"
        case endsOn = "ends_on"
        case createdAt = "created_at"
    }

    /// Tolerant decode: `kind` arrived with the Savings migration
    /// (Dec 1, 2026) — a row decoded without it (an older cached
    /// response, a test fixture) is an ordinary event fund.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        householdId = try container.decode(UUID.self, forKey: .householdId)
        name = try container.decode(String.self, forKey: .name)
        amountCents = try container.decode(Int.self, forKey: .amountCents)
        durationType = try container.decode(String.self, forKey: .durationType)
        durationDays = try container.decodeIfPresent(Int.self, forKey: .durationDays)
        startsOn = try container.decode(String.self, forKey: .startsOn)
        endsOn = try container.decodeIfPresent(String.self, forKey: .endsOn)
        status = try container.decode(String.self, forKey: .status)
        createdAt = try container.decodeIfPresent(String.self, forKey: .createdAt)
        kind = try container.decodeIfPresent(String.self, forKey: .kind) ?? "event"
    }

    /// True for the permanent ledger-backed Savings fund.
    public var isSavings: Bool { kind == "savings" }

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
