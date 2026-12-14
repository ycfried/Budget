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

    /// True when this fund's time slot is over (owner, Dec 14,
    /// 2026): status 'ended', or its end date has passed. A fund
    /// ending today is still current that day (`ends_on >= today`
    /// is active); it becomes previous from the next day. The
    /// Savings fund is never previous — it is permanent and has
    /// its own card. Previous funds leave the automatic Home /
    /// Funds lists and sit behind the Funds page's collapsed
    /// "Previous Funds" button, final figures intact. Pure so
    /// the rule is unit-testable.
    public func isPrevious(asOf today: String) -> Bool {
        !isSavings && !isActive(asOf: today)
    }

    /// Split a household's funds into the current list and the
    /// previous (ended / date-expired) list, preserving input
    /// order in both. The Savings fund lands in neither — it
    /// renders as its own card, never in the event-fund lists.
    /// Pure so the partition is unit-testable.
    public static func partition(
        _ funds: [EventFund], asOf today: String
    ) -> (current: [EventFund], previous: [EventFund]) {
        var current: [EventFund] = []
        var previous: [EventFund] = []
        for fund in funds where !fund.isSavings {
            if fund.isActive(asOf: today) {
                current.append(fund)
            } else {
                previous.append(fund)
            }
        }
        return (current, previous)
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

    /// How far past the cap the fund has spent, in cents. 0 at or
    /// under the cap. An event fund CAN go over — tagging never
    /// checks the cap (unlike Extra Spending, which refuses a tag
    /// the cap does not cover) — so the overspend must be stated,
    /// never clamped away to "$0.00 left" (owner, Dec 9, 2026 —
    /// the Chanuka card hid a $104.08 overspend: $500 cap,
    /// $604.08 spent). Pure so the rule is unit-testable.
    public func overspendCents(spent: Int) -> Int { max(0, spent - amountCents) }

    /// True when the fund has spent past its cap.
    public func isOverCap(spent: Int) -> Bool { overspendCents(spent: spent) > 0 }

    /// The card face headline for this fund at this spent figure.
    /// Under the cap it is the amount left ("$125.00", suffix
    /// "left of $500.00"); over the cap it is the plain negative
    /// number ("-$104.08", suffix "of $500.00") so a card can
    /// never read "$0.00 left" while the fund is over. Owner,
    /// Dec 14, 2026: just the number in red with a minus sign,
    /// not an "over by" — the card amount stays a number like
    /// every other card. The cap stays visible in the suffix
    /// either way. Pure so the wording is unit-testable.
    public func cardHeadline(spent: Int) -> (amountText: String, suffix: String, isOver: Bool) {
        let over = overspendCents(spent: spent)
        if over > 0 {
            return (MoneyFormat.formatCents(-over), "of \(MoneyFormat.formatCents(amountCents))", true)
        }
        return (MoneyFormat.formatCents(leftCents(spent: spent)), "left of \(MoneyFormat.formatCents(amountCents))", false)
    }

    /// Home banner title when the fund is over its cap (owner,
    /// Dec 9 + Dec 14, 2026): the fund name and the plain
    /// negative amount in red — no "over by" wording, everyone
    /// understands what a red negative means.
    public func overCapBannerTitle(spent: Int) -> String {
        "\(name) \(MoneyFormat.formatCents(-overspendCents(spent: spent)))"
    }

    /// Home banner detail when the fund is over its cap: what
    /// was spent, the cap it was spent against, and how long
    /// the fund runs.
    public func overCapBannerDetail(spent: Int) -> String {
        "Spent \(MoneyFormat.formatCents(spent)) of \(MoneyFormat.formatCents(amountCents)) cap · \(durationLabel)"
    }

    /// Whether this fund may carry the Home over-cap banner on
    /// `today` (owner, Dec 14, 2026): while the fund is active,
    /// and for one week after its time is up — the card leaves
    /// Home the day after the end date, but the popup may stay
    /// for a week. Boundary, inclusive: eligible through
    /// `endsOn + 7 days` (a fund ending Dec 13 banners through
    /// Dec 20 and is gone Dec 21). A fund ended by status with
    /// no end date in the past gets no lingering banner — there
    /// is no end date to count the week from, and ending it by
    /// hand is the user closing it themselves. The Savings fund
    /// never banners. Pure so the window is unit-testable.
    public func isOverCapBannerEligible(asOf today: String) -> Bool {
        if isSavings { return false }
        if isActive(asOf: today) { return true }
        guard let endsOn, let days = Self.daysBetween(endsOn, today) else { return false }
        return days >= 0 && days <= 7
    }

    /// Whole days from one `YYYY-MM-DD` date to another
    /// (negative when `to` is earlier). Civil-date arithmetic,
    /// no time zones — both inputs are plain calendar dates.
    /// Nil when either string is not a valid date.
    static func daysBetween(_ from: String, _ to: String) -> Int? {
        guard let a = dayNumber(from), let b = dayNumber(to) else { return nil }
        return b - a
    }

    private static func dayNumber(_ iso: String) -> Int? {
        let parts = iso.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              (1...12).contains(month), (1...31).contains(day) else { return nil }
        // Days-from-civil (Howard Hinnant's algorithm).
        let y = month <= 2 ? year - 1 : year
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let mp = (month + 9) % 12
        let doy = (153 * mp + 2) / 5 + day - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146097 + doe
    }

    /// Whether the over-cap banner shows for this fund. The
    /// banner is driven from the fund state — it shows while a
    /// fund is over — never a one-time event (owner, Dec 9,
    /// 2026). Dismissing records the overage it was dismissed
    /// at; the banner returns only when the fund goes further
    /// over. A nil dismissal means never dismissed. At or under
    /// the cap it never shows. Pure so the rule is
    /// unit-testable.
    public static func shouldShowOverCapBanner(overspendCents: Int, dismissedOverspendCents: Int?) -> Bool {
        guard overspendCents > 0 else { return false }
        guard let dismissed = dismissedOverspendCents else { return true }
        return overspendCents > dismissed
    }
}
