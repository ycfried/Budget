// OnBudgetKit — Models.swift
//
// Codable models matching the live rows. Column lists were taken from
// the live schema (`supabase/schema.sql` + migrations) and from the
// exact `.select(…)` lists in live.js — the client asks for the same
// columns the web app asks for, never `*` on a table it does not own.
//
// TWO RULES, from the handoff (HANDOFF.md §3) and the compute-week
// contract (live.js:1-25):
//   1. The server is authoritative for week math. `WeekResult` is
//      displayed, never recomputed. The client sends ONLY
//      `household_id` (and an optional Sunday `week_start`) to
//      compute-week — never D, T, or any legacy credit field.
//   2. `FundSummary` / `CharitySummary` below are DISPLAY aggregations
//      (sums over rows the server already computed). They mirror the
//      web client's arithmetic line-for-line; they are not week math
//      and must never be used to derive a week's figures.
//
// Dates: the API stores dates as `YYYY-MM-DD` strings and timestamps
// as ISO-8601 strings. Models keep them as `String` on purpose —
// no timezone conversion is ever applied to a stored date.

import Foundation

// MARK: - Shared value types

/// A transaction's kind. The live CHECK constraint has been rewritten
/// twice (8 kinds in `refund-classification-income-kind.sql`; 6 in
/// `r13-charity.sql` — see the README's ambiguity list), so decoding
/// tolerates any string the server may send via `.other`.
public enum TransactionKind: Equatable, Hashable, Codable, Sendable {
    case charge
    case refund
    case fundCharge
    case payment
    case cashback
    case transfer
    case income
    case charity
    /// Build 67 (owner, Nov 23, 2026): a recurring living cost
    /// (HOA, utilities, …) — money out, but DISCONNECTED from
    /// weekly spending. It is not a purchase, not a donation, not
    /// income, not a transfer. Week math counts only charge /
    /// fund_charge (compute-week engine + WeekTransactionsNetting),
    /// so an expense contributes 0 to weekly spending by kind
    /// alone, with no engine change.
    case expense
    case other(String)

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self)
        switch raw {
        case "charge": self = .charge
        case "refund": self = .refund
        case "fund_charge": self = .fundCharge
        case "payment": self = .payment
        case "cashback": self = .cashback
        case "transfer": self = .transfer
        case "income": self = .income
        case "charity": self = .charity
        case "expense": self = .expense
        default: self = .other(raw)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }

    public var rawValue: String {
        switch self {
        case .charge: return "charge"
        case .refund: return "refund"
        case .fundCharge: return "fund_charge"
        case .payment: return "payment"
        case .cashback: return "cashback"
        case .transfer: return "transfer"
        case .income: return "income"
        case .charity: return "charity"
        case .expense: return "expense"
        case .other(let raw): return raw
        }
    }

    /// The kinds the web UI offers in Reclassify (live.js:3923-3930).
    /// 'charity' is listed there but is routed to the guarded
    /// mark-as-charity path, never sent to `reclassify_transaction`.
    public static let reclassifiable: [TransactionKind] = [
        .charge, .refund, .fundCharge, .transfer, .payment, .cashback, .income, .expense,
    ]

    /// The money-in kind names (owner, Nov 12, 2026): income,
    /// refund, cashback — green with a "+" prefix. The KIND, not
    /// the stored sign, decides the colour: charity gifts are
    /// outflows but render blue, regular kinds render ink. Shared
    /// with the CSV preview, which only has the classified kind
    /// string, not a Transaction.
    public static let moneyInKindNames: Set<String> = ["income", "refund", "cashback"]

    /// True for the money-in kinds: income, refund, cashback.
    public var isMoneyIn: Bool { Self.moneyInKindNames.contains(rawValue) }

    /// Fixed amount colour for kinds that always render in their
    /// kind colour, regardless of direction — the colour marks the
    /// kind (owner, Nov 12, 2026: charity blue; Nov 17, 2026:
    /// transfer grey, excluded from the math). Nil for kinds whose
    /// colour depends on something else: money-in kinds render
    /// deep blue, regular kinds render ink, and a zero amount
    /// renders ink for every kind. Kit-pinned single source of
    /// truth for the fixed kind colours (the app's
    /// `amountDisplay(for:)` implements the same rule directly).
    public var fixedAmountColorHex: String? {
        switch self {
        case .charity: return DesignTokens.primaryHex
        case .transfer: return DesignTokens.mutedHex
        default: return nil
        }
    }
}

/// `provisional` (pending) / `verified` (posted) / `excluded` (trash) /
/// `reversed`. A row is in Trash when `excluded == true` OR
/// `state == .excluded` (live.js:819-820).
public enum TransactionState: String, Equatable, Codable, Sendable {
    case provisional
    case verified
    case excluded
    case reversed
}

/// Where a row came from. `plaid` is authoritative; `amex_alert` rows
/// start provisional and are merged into the Plaid row on arrival.
/// `restored` (build 44, change 2): a bank-dropped row the admin
/// restored from Trash with no prior state recorded — it came back
/// verified, and it is neither bank, email, file, nor hand-entered.
public enum TransactionSource: String, Equatable, Codable, Sendable {
    case csv
    case amexAlert = "amex_alert"
    case plaid
    case manual
    case restored
}

/// Household role. Admin-only enforcement lives server-side (RPCs /
/// Edge Functions / RLS); hiding a button is presentation only.
/// Household roles (owner decision, Nov 11, 2026): one owner — the
/// household creator; Admin is the co-admin; everyone else joins as a
/// Member. The stored `household_members.role` is only 'admin' or
/// 'member'; `.owner` is a DISPLAY role derived from
/// `households.owner_id` (see `MembersSettingsViewModel.displayRole`).
/// The server never returns 'owner' as a role value, so decoding never
/// produces it — it is only ever assigned by the client when the
/// member's id matches the household's owner id.
public enum HouseholdRole: String, Equatable, Codable, Sendable {
    case owner
    case admin
    case member

    /// The label shown wherever a role is shown.
    public var label: String {
        switch self {
        case .owner: return "Owner"
        case .admin: return "Admin"
        case .member: return "Member"
        }
    }

    /// Short plain-language note of what the role can do, shown
    /// wherever a role is shown (owner decision, Nov 11, 2026).
    public var capabilityNote: String {
        switch self {
        case .owner:
            return "Started the household — the only one who can remove members or see the invite code."
        case .admin:
            return "Full access except removing members."
        case .member:
            return "Regular member."
        }
    }
}

// MARK: - Transactions

/// One row of `transactions` (live.js:751-756 selects `*` with
/// `date >= 2026-11-01`, ordered by date desc — the app never shows
/// pre-November rows; the server floors week math at Nov 1 too).
public struct Transaction: Equatable, Codable, Identifiable, Sendable {
    public let id: UUID
    public let householdId: UUID
    /// `YYYY-MM-DD`.
    public let date: String
    public let merchant: String
    /// Signed integer cents. A refund is negative.
    public let amountCents: Int
    /// Last 4 of the card, or "0000" for cash / no card.
    public let cardSuffix: String
    public let source: TransactionSource
    public let state: TransactionState
    public let kind: TransactionKind
    /// Cents of this charge covered by the Extra Fund (0 when none).
    public let fundAllocationCents: Int
    public let excluded: Bool
    public let excludeReason: String
    public let late: Bool
    public let externalId: String?
    public let dedupeHash: String
    /// The purchase this refund is linked to, if any.
    public let originalPurchaseId: UUID?
    /// The event spending fund this purchase is tagged to, if any
    /// (owner, Nov 28, 2026 — core; supabase/event-funds.sql).
    /// A tagged purchase counts against the fund, NOT against
    /// weekly spending and NOT against charity. Optional decode so
    /// rows fetched before the column existed still decode (a
    /// missing key decodes as nil). No `= nil` default here: a
    /// `let` with a declaration default cannot also be assigned
    /// in the explicit init below ("may only be initialized
    /// once", upload run 117) — the init's own default parameter
    /// is what keeps existing call sites compiling.
    public let eventFundId: UUID?
    /// State before the row was excluded (`pre_exclusion_state`,
    /// `n4-pre-exclusion-state.sql`) — what restore puts back.
    public let preExclusionState: String?
    public let plaidPendingTransactionId: String?
    public let plaidTransactionId: String?
    /// The server-side P2P payment method for this row
    /// (`p2p_method`, PR #111, Nov 29, 2026 — the server stamps
    /// 'zelle' | 'paypal' | 'venmo' | 'cash_app' at ingestion from
    /// the raw Plaid description, before the merchant name is
    /// cleaned). The app prefers this over the merchant-name
    /// match for the P2P icon and filter: a row whose name came
    /// in clean ("CHONI MARASOW") still carries its method here.
    /// Nil when the row was ingested before the marker existed or
    /// is not a P2P payment — the name match is the fallback then.
    /// Optional decode so rows fetched before the column existed
    /// still decode (a missing key decodes as nil).
    public let p2pMethod: String?
    /// The merchant logo Plaid sent with this row (`logo_url`,
    /// stored at sync — the raw Plaid logo URL, never downloaded
    /// or re-hosted by the server). Nil when Plaid sent no logo
    /// for the merchant, or the row was ingested before the
    /// column existed — the icon falls back to the curated
    /// favicon / monogram exactly as before. Optional decode so
    /// rows fetched before the column existed still decode (a
    /// missing key decodes as nil).
    public let logoUrl: String?
    public let createdAt: String

    /// The stored Plaid logo as a URL, or nil when there is none
    /// or it is not a usable link. Only https links count — a
    /// stored value with any other scheme (or an unparseable
    /// string) is treated as no logo, never fetched.
    public var plaidLogoURL: URL? {
        guard let raw = logoUrl?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              let url = URL(string: raw),
              url.scheme?.lowercased() == "https" else { return nil }
        return url
    }

    public var isInTrash: Bool { excluded || state == .excluded }

    /// An auto-merged email shell (owner, Dec 14, 2026): the
    /// email copy of a purchase the server folded into the bank
    /// row, kept as evidence with exclude_reason "Auto-merged
    /// into bank row …". The money counts once via the bank
    /// row; the shell is backend only — it never shows in
    /// Transactions (any filter, search included), Trash, or
    /// Home, and Restore is never offered on it (restoring
    /// would double-count). Older email rows with an empty
    /// exclude_reason are NOT shells by this test — nothing on
    /// the row proves a merge, so they stay user-excluded:
    /// visible, labeled Excluded, Restore offered.
    public var isAutoMergedShell: Bool {
        isInTrash && excludeReason.hasPrefix("Auto-merged into bank row")
    }
    /// A pending (provisional) refund restores nothing and is excluded
    /// from week math (compute-week contract).
    public var isPendingRefund: Bool { kind == .refund && state == .provisional }

    /// Explicit memberwise init (owner, Nov 28, 2026 — event
    /// funds): passing `eventFundId:` to the synthesized
    /// memberwise init fails with "extra argument in call"
    /// (upload run 116, Xcode 26) — the synthesized init does
    /// not accept the new property here. This explicit init
    /// keeps the same parameter order as the old synthesized
    /// one, with `eventFundId` defaulted to nil, so every
    /// existing call site (which omits it) keeps compiling
    /// unchanged.
    public init(
        id: UUID, householdId: UUID, date: String, merchant: String,
        amountCents: Int, cardSuffix: String, source: TransactionSource,
        state: TransactionState, kind: TransactionKind, fundAllocationCents: Int,
        excluded: Bool, excludeReason: String, late: Bool,
        externalId: String?, dedupeHash: String,
        originalPurchaseId: UUID?, eventFundId: UUID? = nil,
        preExclusionState: String?, plaidPendingTransactionId: String?,
        plaidTransactionId: String?, createdAt: String,
        p2pMethod: String? = nil, logoUrl: String? = nil
    ) {
        self.id = id
        self.householdId = householdId
        self.date = date
        self.merchant = merchant
        self.amountCents = amountCents
        self.cardSuffix = cardSuffix
        self.source = source
        self.state = state
        self.kind = kind
        self.fundAllocationCents = fundAllocationCents
        self.excluded = excluded
        self.excludeReason = excludeReason
        self.late = late
        self.externalId = externalId
        self.dedupeHash = dedupeHash
        self.originalPurchaseId = originalPurchaseId
        self.eventFundId = eventFundId
        self.preExclusionState = preExclusionState
        self.plaidPendingTransactionId = plaidPendingTransactionId
        self.plaidTransactionId = plaidTransactionId
        self.createdAt = createdAt
        self.p2pMethod = p2pMethod
        self.logoUrl = logoUrl
    }

    /// A copy of this row with a different kind — the optimistic
    /// reclassify in TransactionsViewModel swaps the loaded row's
    /// kind at once, so the list re-renders with the new kind
    /// before the server round-trip lands (owner, Nov 27, 2026).
    /// The memberwise init is module-internal, so the app target
    /// cannot build the copy itself.
    public func withKind(_ kind: TransactionKind) -> Transaction {
        Transaction(
            id: id, householdId: householdId, date: date, merchant: merchant,
            amountCents: amountCents, cardSuffix: cardSuffix, source: source,
            state: state, kind: kind, fundAllocationCents: fundAllocationCents,
            excluded: excluded, excludeReason: excludeReason, late: late,
            externalId: externalId, dedupeHash: dedupeHash,
            originalPurchaseId: originalPurchaseId, eventFundId: eventFundId,
            preExclusionState: preExclusionState,
            plaidPendingTransactionId: plaidPendingTransactionId,
            plaidTransactionId: plaidTransactionId, createdAt: createdAt,
            p2pMethod: p2pMethod, logoUrl: logoUrl)
    }

    /// A copy of this row with a different P2P method — the
    /// optimistic Mark-as in TransactionsViewModel swaps the loaded
    /// row's marker at once, so the list re-renders with the new
    /// brand icon before the server round-trip lands (owner, Nov
    /// 30, 2026 — P2P review queue, layer 2). Nil clears the
    /// marker (the 'not_p2p' answer). The memberwise init is
    /// module-internal, so the app target cannot build the copy
    /// itself.
    public func withP2PMethod(_ method: String?) -> Transaction {
        Transaction(
            id: id, householdId: householdId, date: date, merchant: merchant,
            amountCents: amountCents, cardSuffix: cardSuffix, source: source,
            state: state, kind: kind, fundAllocationCents: fundAllocationCents,
            excluded: excluded, excludeReason: excludeReason, late: late,
            externalId: externalId, dedupeHash: dedupeHash,
            originalPurchaseId: originalPurchaseId, eventFundId: eventFundId,
            preExclusionState: preExclusionState,
            plaidPendingTransactionId: plaidPendingTransactionId,
            plaidTransactionId: plaidTransactionId, createdAt: createdAt,
            p2pMethod: method, logoUrl: logoUrl)
    }

    /// A copy of this row tagged to (or untagged from) an event
    /// fund — the optimistic tag in TransactionsViewModel swaps the
    /// loaded row's tag at once, so the list re-renders with the
    /// new counts before the server round-trip lands.
    public func withEventFundId(_ fundId: UUID?) -> Transaction {
        Transaction(
            id: id, householdId: householdId, date: date, merchant: merchant,
            amountCents: amountCents, cardSuffix: cardSuffix, source: source,
            state: state, kind: kind, fundAllocationCents: fundAllocationCents,
            excluded: excluded, excludeReason: excludeReason, late: late,
            externalId: externalId, dedupeHash: dedupeHash,
            originalPurchaseId: originalPurchaseId, eventFundId: fundId,
            preExclusionState: preExclusionState,
            plaidPendingTransactionId: plaidPendingTransactionId,
            plaidTransactionId: plaidTransactionId, createdAt: createdAt,
            p2pMethod: p2pMethod, logoUrl: logoUrl)
    }

    /// Money-in row (owner, Nov 12, 2026): kind income / refund /
    /// cashback — renders green with a "+" prefix. Kind-based,
    /// not sign-based: a negative charge or transfer still renders
    /// ink with its stored minus (the kind decides the colour).
    public var isInflow: Bool { kind.isMoneyIn }

    /// Counts toward the hero's Purchases number: a charge that is
    /// not reversed (HomeViewModel.refresh). Transfers, refunds,
    /// payments, cashback, income, charity and fund charges never
    /// count — a transfer between the household's own accounts is
    /// not a purchase (owner, Nov 14, 2026: an internal-transfer
    /// row was inflating Purchases). The rule is kind-based, not
    /// name-based, on purpose: a row stored as kind='charge' still
    /// counts even if its merchant says INTERNAL TRANSFER — that
    /// row's kind is stale and must be reclassified to 'transfer'
    /// (supabase/transfer-backfill.sql), not papered over here.
    /// Callers filter Trash out first (isInTrash); this helper
    /// only decides the kind/state part.
    public var countsAsPurchase: Bool {
        // Event funds (owner, Nov 28, 2026 — core): a purchase
        // tagged to an event fund counts against the fund, not the
        // week's Purchases — same rule as the server engine
        // (chargeContribution returns 0 for tagged rows).
        kind == .charge && state != .reversed && eventFundId == nil
    }

    enum CodingKeys: String, CodingKey {
        case id, date, merchant, state, kind, excluded, late
        case householdId = "household_id"
        case amountCents = "amount_cents"
        case cardSuffix = "card_suffix"
        case source
        case fundAllocationCents = "fund_allocation_cents"
        case excludeReason = "exclude_reason"
        case externalId = "external_id"
        case dedupeHash = "dedupe_hash"
        case originalPurchaseId = "original_purchase_id"
        case eventFundId = "event_fund_id"
        case preExclusionState = "pre_exclusion_state"
        case plaidPendingTransactionId = "plaid_pending_transaction_id"
        case plaidTransactionId = "plaid_transaction_id"
        case p2pMethod = "p2p_method"
        case logoUrl = "logo_url"
        case createdAt = "created_at"
    }

    /// Every column this model decodes, as a PostgREST select list
    /// (speed, Dec 15, 2026 — narrow selects): reads used to ask
    /// for `*`, which also ships columns no model reads
    /// (`client_key` today, whatever is added tomorrow) on every
    /// row of every page. The list is exactly the CodingKeys
    /// above — every non-optional field (a missing one is a
    /// decoding error, the Nov 9, 2026 lesson) plus every
    /// optional the app actually reads (`original_purchase_id`
    /// for refund links, `event_fund_id` for fund tags,
    /// `pre_exclusion_state` for restore, the Plaid ids +
    /// `external_id` for dedupe identity, `p2p_method` /
    /// `logo_url` for row icons). Dropping any of those would
    /// decode as nil and silently change behaviour, so the list
    /// is all-or-nothing: add a model field, add its column here.
    public static let selectColumns =
        "id,household_id,date,merchant,amount_cents,card_suffix,source,state,kind,"
        + "fund_allocation_cents,excluded,exclude_reason,late,external_id,dedupe_hash,"
        + "original_purchase_id,event_fund_id,pre_exclusion_state,"
        + "plaid_pending_transaction_id,plaid_transaction_id,p2p_method,logo_url,created_at"
}

/// The narrow row used for CSV-dedupe whole-history reads
/// (live.js:2468-2470: merchant, amount_cents, date, card_suffix).
public struct TransactionDedupeRow: Equatable, Codable {
    public let merchant: String
    public let amountCents: Int
    public let date: String
    public let cardSuffix: String

    enum CodingKeys: String, CodingKey {
        case merchant, date
        case amountCents = "amount_cents"
        case cardSuffix = "card_suffix"
    }

    /// The dedupe hash for a manual/CSV row (live.js:2756):
    /// SHA-256 hex of "date|MERCHANT|amountCents|suffix".
    public var dedupeHash: String {
        SHA256.hex("\(date)|\(merchant.uppercased())|\(amountCents)|\(cardSuffix)")
    }
}

/// A hand-entered purchase (live.js:2744-2761). Inserts are
/// `source: manual`, `state: provisional`, `kind: charge`, and are
/// constrained to exactly that by RLS (`02-rls-hardening.sql`).
/// `date` must be on/after 2026-11-01 (live.js:2740-2742).
public struct ManualTransactionInsert: Equatable, Codable {
    public let householdId: UUID
    public let date: String
    public let merchant: String
    public let amountCents: Int
    public let cardSuffix: String
    public let source = "manual"
    public let state = "provisional"
    public let kind = "charge"
    public let dedupeHash: String
    /// Fresh UUID per insert (Dec 3, 2026 — I-F6): the hash carries
    /// a nonce, like charity gifts, so two genuinely identical
    /// manual purchases never share a dedupe hash — the server's
    /// hash lookup and the app's byHash display collapse can no
    /// longer swallow the second one as a duplicate. The nonce is
    /// part of the hash only; it is never sent as its own field.
    /// (Defaulted so the synthesized Codable init — whose
    /// CodingKeys omit it — still compiles. The default itself
    /// mints a fresh UUID per instance, so the custom init below
    /// must NOT assign it again — a `let` with a default may only
    /// be initialized once — it just reads it into the hash.)
    public let nonce: String = UUID().uuidString

    public init(householdId: UUID, date: String, merchant: String, amountCents: Int, cardSuffix: String) {
        self.householdId = householdId
        self.date = date
        // The web client upper-cases the merchant before hashing and
        // storing (live.js:2747).
        self.merchant = merchant.trimmingCharacters(in: .whitespaces).uppercased()
        self.amountCents = amountCents
        self.cardSuffix = cardSuffix
        self.dedupeHash = SHA256.hex("\(date)|\(self.merchant)|\(amountCents)|\(cardSuffix)|\(self.nonce)")
    }

    enum CodingKeys: String, CodingKey {
        case householdId = "household_id"
        case date, merchant
        case amountCents = "amount_cents"
        case cardSuffix = "card_suffix"
        case source, state, kind
        case dedupeHash = "dedupe_hash"
    }
}

/// One CSV row to insert (live.js:2500-2518). `kind` comes from the
/// CSV classifier (charge vs refund by sign/merchant); the hash format
/// is the same as a manual row.
public struct CSVTransactionInsert: Equatable, Codable {
    public let householdId: UUID
    public let date: String
    public let merchant: String
    public let amountCents: Int
    public let cardSuffix: String
    public let source = "csv"
    public let state = "provisional"
    public let kind: String
    public let dedupeHash: String
    /// Fresh UUID per insert (Dec 3, 2026 — I-F6): same nonce rule
    /// as a manual insert — two genuinely identical CSV rows never
    /// share a dedupe hash. (The CSV preview's repeat-import check
    /// does not use this hash — it compares the deterministic
    /// `dedupeKey` — so re-importing the same file is still
    /// flagged Duplicate in the preview. Defaulted for the same
    /// synthesized-Codable reason as the manual insert's nonce,
    /// and likewise never re-assigned in init.)
    public let nonce: String = UUID().uuidString

    public init(householdId: UUID, date: String, merchant: String, amountCents: Int, cardSuffix: String, kind: String) {
        self.householdId = householdId
        self.date = date
        self.merchant = merchant
        self.amountCents = amountCents
        self.cardSuffix = cardSuffix
        self.kind = kind
        self.dedupeHash = SHA256.hex("\(date)|\(merchant.uppercased())|\(amountCents)|\(cardSuffix)|\(self.nonce)")
    }

    enum CodingKeys: String, CodingKey {
        case householdId = "household_id"
        case date, merchant
        case amountCents = "amount_cents"
        case cardSuffix = "card_suffix"
        case source, state, kind
        case dedupeHash = "dedupe_hash"
    }
}

// MARK: - Household & membership

/// One row of `households`. `baseAllowanceCents` defaults to 37500
/// ($375) in the schema — a null `allowanceSetAt` means no admin has
/// ever explicitly set an allowance (live.js:566-583), so the $375
/// figure must not be presented as a choice until it is set.
public struct Household: Equatable, Codable, Identifiable {
    public let id: UUID
    public let name: String
    public let baseAllowanceCents: Int
    public let fundShortfallCents: Int
    public let autoSyncEnabled: Bool
    public let inviteCode: String?
    public let allowanceSetAt: String?
    public let createdAt: String

    enum CodingKeys: String, CodingKey {
        case id, name
        case baseAllowanceCents = "base_allowance_cents"
        case fundShortfallCents = "fund_shortfall_cents"
        case autoSyncEnabled = "auto_sync_enabled"
        case inviteCode = "invite_code"
        case allowanceSetAt = "allowance_set_at"
        case createdAt = "created_at"
    }
}

/// The signed-in user's own membership row (`household_members`,
/// live.js:374-376). Only `household_id` + `role` are read here.
public struct HouseholdMembership: Equatable, Codable {
    public let householdId: UUID
    public let role: HouseholdRole
    public let userId: UUID?
    public let displayName: String?

    enum CodingKeys: String, CodingKey {
        case householdId = "household_id"
        case role
        case userId = "user_id"
        case displayName = "display_name"
    }
}

/// One row returned by the `list_household_members()` RPC
/// (`signup-display-name.sql:207-216`): no full email ever — only
/// `emailPrefix` (the part before '@') as the name fallback.
public struct MemberListRow: Equatable, Codable, Identifiable {
    public let userId: UUID
    public let displayName: String?
    public let role: HouseholdRole
    public let createdAt: String
    public let emailPrefix: String?

    public var id: UUID { userId }

    /// Display-name resolution, in order (live.js:486-496): stored
    /// display name, the signed-in user's own auth-metadata name,
    /// email prefix, "Household member". Never the bare word "Member".
    public func displayName(fallbackOwnMetadataName: String? = nil, isOwnRow: Bool = false) -> String {
        if let stored = displayName?.trimmingCharacters(in: .whitespaces), !stored.isEmpty { return stored }
        if isOwnRow, let meta = fallbackOwnMetadataName?.trimmingCharacters(in: .whitespaces), !meta.isEmpty { return meta }
        if let prefix = emailPrefix?.trimmingCharacters(in: .whitespaces), !prefix.isEmpty { return prefix }
        return "Household member"
    }

    enum CodingKeys: String, CodingKey {
        case userId = "user_id"
        case displayName = "display_name"
        case role
        case createdAt = "created_at"
        case emailPrefix = "email_prefix"
    }
}

// MARK: - Week figures (server-authoritative)

/// The compute-week response — the FINAL-spec contract (live.js:15-25
/// and `supabase/functions/compute-week/index.ts:393-403`).
/// The client displays these figures and never recomputes them.
/// `week_start` is the Sunday of the week; `available_cents` may be
/// negative. `carried_debt_cents` is the incoming debt D itself, NOT
/// the engine's carriedDebt output (max(0, D − B)).
public struct WeekResult: Equatable, Codable {
    public let weekStart: String
    /// The week's EFFECTIVE base allowance in cents (owner, Dec 14,
    /// 2026 — seven-row sheet): compute-week sends it as
    /// `base_cents`, already snapshot/override-aware (a stored close
    /// snapshot wins, then a weekly override, then the household's
    /// set base). The sheet's first row is this figure, so the rows
    /// reconcile from the allowance the user set. Nil on older
    /// servers (no `base_cents` key) — the sheet then falls back to
    /// the stored household base, or derives it from the week's own
    /// figures so the rows still add up.
    public let baseCents: Int?
    public let baseAvailableCents: Int
    public let tempCents: Int
    /// Money returned from the Extra Spending fund to Spending
    /// this week, in cents (owner, Dec 6, 2026 — Take Money Out
    /// destination choice, PR #161): compute-week sends it as
    /// `fund_returns_cents`, the sum of this week's `fund_returns`
    /// rows. It is already inside `availableCents` (base + temp +
    /// returns − charges) — the sheet shows it as its own addition
    /// row so the reconciliation adds up, never folded into the
    /// base or the temp. It does NOT reduce the incoming debt and
    /// does NOT reduce the set-aside deduction. 0 on older servers
    /// (no `fund_returns_cents` key).
    public let fundReturnsCents: Int
    /// The weekly-allowance override for this week, when the override
    /// actually drives B (`compute-week/index.ts:385`, PR #65, live
    /// Nov 11, 2026) — null when no override row exists or a stored
    /// close snapshot wins. Optional so responses from before PR #65
    /// (no `override_cents` key) still decode. An override sets a NEW
    /// TOTAL, so the server reports `temp_cents` 0 for override weeks;
    /// the sheet derives the temporary increase/decrease as
    /// `override_cents` minus the stored base (see `sheetRows`).
    public let overrideCents: Int?
    public let carriedDebtCents: Int
    /// The base allowance paid toward the incoming debt this week
    /// (Carried Debt fund, build 29): the effective payment, capped
    /// at the debt and at the base. Under the old model (no rule) it
    /// is min(D, B) — the base the debt consumed. Nil when the
    /// deployed compute-week predates build 29; the sheet and the
    /// Home math line fall back to the old display then.
    public let debtPaymentCents: Int?
    public let chargesCents: Int
    public let availableCents: Int
    /// The weekly set-aside for Extra Spending this week, in cents
    /// (owner, Dec 2, 2026 — spec §3.9): compute-week already
    /// deducted it from `baseAvailableCents` and `availableCents`
    /// for open weeks (0 for closed weeks, whose snapshots are
    /// frozen). The sheet shows it as its own deduction row so the
    /// reconciliation adds up. 0 on older servers.
    public let weeklySetAsideCents: Int
    /// Allowance outflows this week, in cents (owner, Dec 2, 2026 —
    /// allowance as a funding source): a manual debt payment from
    /// the allowance plus a one-time transfer to the Extra Spending
    /// fund, both dated this week. compute-week already deducted
    /// them from `baseAvailableCents` and `availableCents` for open
    /// weeks (0 for closed weeks). The sheet shows them as one
    /// deduction row so the reconciliation adds up. 0 on older
    /// servers.
    public let allowanceOutCents: Int
    /// The Extra Spending transfers inside `allowanceOutCents`, in
    /// cents (owner, Dec 3, 2026 — set-aside redesign, Model B, PR
    /// #153): the one-time "Add from Allowance" transfers dated
    /// this week — the manual moves already counting toward the
    /// target. compute-week sends it as `allowance_to_fund_cents`
    /// (uncapped: the full sum of this week's fund transfers, even
    /// past the target). The sheet needs it separately so the
    /// set-aside row can show the TARGET total with the
    /// already-moved amount noted inside, and the From Allowance row
    /// can show only the manual debt payments. Nil on older servers
    /// (no `allowance_to_fund_cents` key) — the sheet then
    /// renders the old Model A rows, which still add up under the
    /// old server's stacked math.
    public let allowanceToFundCents: Int?
    /// The top-up still to come at the close, in cents (owner, Dec
    /// 3, 2026 — Model B, PR #153): `set_aside_remaining_cents` =
    /// max(0, set-aside − transfers) when the mode is on, 0 when
    /// off. The Funds editor's status line reads it straight from
    /// the server instead of recomputing it. Nil on older servers.
    /// Dec 5, 2026: the remaining is now max(0, target − transfers
    /// − credited) — the credit already in the ledger counts toward
    /// the target (see `setAsideCreditedCents`).
    public let setAsideRemainingCents: Int?
    /// The set-aside already credited to the fund for this week, in
    /// cents (owner, Dec 5, 2026 — the "already moved" fix):
    /// compute-week sends it as `set_aside_credited_cents`, the sum
    /// of this week's fund_ledger rows of kind 'set_aside'
    /// (week-close's top-up, written when the week opened). The
    /// Funds editor's status line's "already moved" is transfers +
    /// credited. It is NOT part of `allowanceOutCents` — the
    /// credit was funded from the PRIOR week's surplus, so it must
    /// never be folded into the manual-moves figure the app splits
    /// allowanceOutCents on. Nil on older servers (no key) — the
    /// line then falls back to transfers alone, the old figures.
    public let setAsideCreditedCents: Int?
    public let weekLocked: Bool
    public let pendingRefundExcludedCents: Int
    public let unlinkedExcessCents: Int
    /// Gross spending before refunds netted against it, in cents
    /// (owner, Dec 15, 2026): compute-week sends it as
    /// `gross_charges_cents`. `chargesCents` is NET — an unlinked
    /// $148.28 refund covering $61.74 of charges reads Spent $0,
    /// hiding that anything was bought. Nil on older servers.
    public let grossChargesCents: Int?
    /// Refund money actually applied against this week's charges
    /// (linked portions + unlinked netted), in cents:
    /// `refund_applied_cents`. Gross − applied = net charges.
    /// The unapplied remainder of an oversized unlinked refund
    /// stays in `unlinkedExcessCents` (held). Nil on older servers.
    public let refundAppliedCents: Int?

    enum CodingKeys: String, CodingKey {
        case weekStart = "week_start"
        case baseCents = "base_cents"
        case baseAvailableCents = "base_available_cents"
        case tempCents = "temp_cents"
        case fundReturnsCents = "fund_returns_cents"
        case overrideCents = "override_cents"
        case carriedDebtCents = "carried_debt_cents"
        case debtPaymentCents = "debt_payment_cents"
        case chargesCents = "charges_cents"
        case availableCents = "available_cents"
        case weeklySetAsideCents = "weekly_set_aside_cents"
        case allowanceOutCents = "allowance_out_cents"
        case allowanceToFundCents = "allowance_to_fund_cents"
        case setAsideRemainingCents = "set_aside_remaining_cents"
        case setAsideCreditedCents = "set_aside_credited_cents"
        case weekLocked = "week_locked"
        case pendingRefundExcludedCents = "pending_refund_excluded_cents"
        case unlinkedExcessCents = "unlinked_excess_cents"
        case grossChargesCents = "gross_charges_cents"
        case refundAppliedCents = "refund_applied_cents"
    }

    /// Envelope keys: the flat fields plus the optional `result` wrapper.
    enum EnvelopeKeys: String, CodingKey {
        case result
        case weekStart = "week_start"
        case baseCents = "base_cents"
        case baseAvailableCents = "base_available_cents"
        case tempCents = "temp_cents"
        case fundReturnsCents = "fund_returns_cents"
        case overrideCents = "override_cents"
        case carriedDebtCents = "carried_debt_cents"
        case debtPaymentCents = "debt_payment_cents"
        case chargesCents = "charges_cents"
        case availableCents = "available_cents"
        case weeklySetAsideCents = "weekly_set_aside_cents"
        case allowanceOutCents = "allowance_out_cents"
        case allowanceToFundCents = "allowance_to_fund_cents"
        case setAsideRemainingCents = "set_aside_remaining_cents"
        case setAsideCreditedCents = "set_aside_credited_cents"
        case weekLocked = "week_locked"
        case pendingRefundExcludedCents = "pending_refund_excluded_cents"
        case unlinkedExcessCents = "unlinked_excess_cents"
        case grossChargesCents = "gross_charges_cents"
        case refundAppliedCents = "refund_applied_cents"
    }

    public init(from decoder: Decoder) throws {
        // The function returns the fields flat, but live.js:605 reads
        // `week.result ?? week` — tolerate a wrapped shape too.
        // A single keyed container handles both: the flat fields and
        // an optional nested `result` object of the same shape.
        let container = try decoder.container(keyedBy: EnvelopeKeys.self)
        let flat: WeekResultFlat
        if let wrapped = try container.decodeIfPresent(WeekResultFlat.self, forKey: .result) {
            flat = wrapped
        } else {
            flat = try WeekResultFlat(fromEnvelope: container)
        }
        self.weekStart = flat.weekStart
        self.baseCents = flat.baseCents
        self.baseAvailableCents = flat.baseAvailableCents
        self.tempCents = flat.tempCents
        self.fundReturnsCents = flat.fundReturnsCents
        self.overrideCents = flat.overrideCents
        self.carriedDebtCents = flat.carriedDebtCents
        self.debtPaymentCents = flat.debtPaymentCents
        self.chargesCents = flat.chargesCents
        self.availableCents = flat.availableCents
        self.weeklySetAsideCents = flat.weeklySetAsideCents
        self.allowanceOutCents = flat.allowanceOutCents
        self.allowanceToFundCents = flat.allowanceToFundCents
        self.setAsideRemainingCents = flat.setAsideRemainingCents
        self.setAsideCreditedCents = flat.setAsideCreditedCents
        self.weekLocked = flat.weekLocked
        self.pendingRefundExcludedCents = flat.pendingRefundExcludedCents
        self.unlinkedExcessCents = flat.unlinkedExcessCents
        self.grossChargesCents = flat.grossChargesCents
        self.refundAppliedCents = flat.refundAppliedCents
    }

    public init(
        weekStart: String, baseAvailableCents: Int, tempCents: Int,
        carriedDebtCents: Int, chargesCents: Int, availableCents: Int,
        weekLocked: Bool, pendingRefundExcludedCents: Int, unlinkedExcessCents: Int,
        overrideCents: Int? = nil, debtPaymentCents: Int? = nil, weeklySetAsideCents: Int = 0, allowanceOutCents: Int = 0,
        allowanceToFundCents: Int? = nil, setAsideRemainingCents: Int? = nil, setAsideCreditedCents: Int? = nil,
        fundReturnsCents: Int = 0, baseCents: Int? = nil,
        grossChargesCents: Int? = nil, refundAppliedCents: Int? = nil
    ) {
        self.weekStart = weekStart
        self.baseCents = baseCents
        self.baseAvailableCents = baseAvailableCents
        self.tempCents = tempCents
        self.fundReturnsCents = fundReturnsCents
        self.overrideCents = overrideCents
        self.carriedDebtCents = carriedDebtCents
        self.debtPaymentCents = debtPaymentCents
        self.chargesCents = chargesCents
        self.availableCents = availableCents
        self.weeklySetAsideCents = weeklySetAsideCents
        self.allowanceOutCents = allowanceOutCents
        self.allowanceToFundCents = allowanceToFundCents
        self.setAsideRemainingCents = setAsideRemainingCents
        self.setAsideCreditedCents = setAsideCreditedCents
        self.weekLocked = weekLocked
        self.pendingRefundExcludedCents = pendingRefundExcludedCents
        self.unlinkedExcessCents = unlinkedExcessCents
        self.grossChargesCents = grossChargesCents
        self.refundAppliedCents = refundAppliedCents
    }

    /// The week's ORIGINAL allowance: the effective base the
    /// Weekly Allowance sheet leads with and the Home/widget
    /// Spending percent divides by (owner, Dec 15, 2026). A
    /// temporary override is that week's allowance; added
    /// allowance, set-aside, and debt payment never move it.
    /// Server `base_cents` wins (snapshot/override-aware), then an
    /// override in the payload, then the stored household base,
    /// then the identity available + charges = base + added −
    /// set aside, so older servers still reconcile.
    public func effectiveBaseCents(baseAllowanceCents: Int?) -> Int {
        if let baseCents {
            return baseCents
        } else if let overrideCents, !weekLocked {
            return overrideCents
        } else if let baseAllowanceCents, debtPaymentCents != nil {
            return baseAllowanceCents
        } else {
            return availableCents + chargesCents - (fundReturnsCents + tempCents) + setAsideTotalCents
        }
    }


    /// Gross spent / refund applied / net, when a refund actually
    /// covered some of this week's spending (owner, Dec 15, 2026:
    /// "why does my account say zero spend so far"). Net alone
    /// hides the charges — $61.74 spent with a $148.28 unlinked
    /// refund netted against it read "Spent $0.00". Nil when no
    /// refund applied (the plain Spent line is the whole story)
    /// or on an older server that sends neither gross nor
    /// applied. Held excess rides along so every surface can
    /// name the remainder that is not counted yet.
    public var spentBreakdown: SpentBreakdown? {
        let applied: Int
        if let refundAppliedCents {
            applied = refundAppliedCents
        } else if let grossChargesCents {
            applied = grossChargesCents - chargesCents
        } else {
            return nil
        }
        guard applied > 0 else { return nil }
        // Gross is derived from net + applied so the three
        // figures always reconcile on sight, even if a server
        // gross ever disagreed by a late-charge cent.
        return SpentBreakdown(
            grossCents: chargesCents + applied,
            refundAppliedCents: applied,
            netCents: chargesCents,
            heldExcessCents: max(0, unlinkedExcessCents)
        )
    }

    /// The one-line spent summary for the Home card (owner,
    /// Dec 15, 2026): "Spent $61.74 · Refund −$61.74 · Net
    /// $0.00" when a refund covered spending, never a bare
    /// "$0.00 spent so far" over real charges. Nil when no
    /// refund applied — callers keep their plain spent line.
    public var spentBreakdownLine: String? {
        guard let b = spentBreakdown else { return nil }
        return "Spent \(MoneyFormat.string(cents: b.grossCents)) · Refund −\(MoneyFormat.string(cents: b.refundAppliedCents)) · Net \(MoneyFormat.string(cents: b.netCents))"
    }

    /// The Weekly Allowance sheet's rows — rebuilt again (owner,
    /// Dec 14, 2026): SEVEN rows that reconcile top-to-bottom from
    /// the allowance the user set. The Dec 9 six-row sheet led with
    /// the post-adjustment total ($411.86) under the name "Weekly
    /// Allowance", so the set $400 appeared nowhere and Added / Set
    /// Aside were already inside row 1 — the rows could not be
    /// added up. The rows now read as one calculation:
    /// Weekly Allowance (the effective base — snapshot/override
    /// aware, `baseCents`), Added Allowance (fund returns + any
    /// temporary change, signed, only when non-zero), Set Aside
    /// (ONE combined deduction: debt payment + set-aside target +
    /// allowance outflows, only when > 0 — the ⓘ opens the
    /// breakdown popup), Available to Spend (the bold subtotal:
    /// base + added − set aside, which is the server's available +
    /// charges), Spent (charges), Balance (available). Purchases
    /// is appended by the sheet itself, not here. A temporary
    /// override IS the effective base, so it shows as the Weekly
    /// Allowance itself, never as an Added row; a temporary
    /// decrease shows as a negative Added row so the math still
    /// reconciles. `baseAllowanceCents` is the stored household
    /// base, used only when the server sent no `base_cents` (older
    /// server); with neither, the base is derived from the week's
    /// own figures so the rows always add up. `fundName` is
    /// retained for signature compatibility; the labels are fixed
    /// plain words and never carry the fund name.
    ///
    /// Front-loading (owner, Dec 9, 2026): the Set Aside total is
    /// money that already left at the start of the week — the debt
    /// payment is deducted from the base by compute-week's engine
    /// whenever the week is computed, the set-aside target is locked
    /// by the week-start snapshot, and manual outflows leave the
    /// allowance the moment they are tapped — so Available to Spend
    /// is accurate from day one and never changes mid-week because
    /// of a late deduction.
    public func sheetRows(baseAllowanceCents: Int?, fundName: String = "Extra Spending") -> [WeekSheetRow] {
        // Added is signed: fund returns plus the temporary change.
        // Under an override the server reports temp 0 and the
        // override itself is the effective base below.
        let added = fundReturnsCents + tempCents
        let effectiveBase = effectiveBaseCents(baseAllowanceCents: baseAllowanceCents)
        var rows: [WeekSheetRow] = []
        // 1. Weekly Allowance — the set allowance for this week.
        rows.append(WeekSheetRow(label: "Weekly Allowance", cents: effectiveBase))
        // 2. Added Allowance — money added this week, netted into
        // one signed number. Omitted at exactly zero: a $0 row is
        // noise, and the calculation reads the same without it.
        if added != 0 {
            rows.append(WeekSheetRow(label: "Added Allowance", cents: added, showsPlusSign: true))
        }
        // 3. Set Aside — ONE combined line for everything that left
        // for debt + Extra Spending (see setAsideTotalCents). Only
        // when > 0; the ⓘ beside it opens the breakdown popup.
        if setAsideTotalCents > 0 {
            rows.append(WeekSheetRow(label: "Set Aside", cents: setAsideTotalCents, isDeduction: true))
        }
        // 4. Available to Spend — the bold subtotal the rows above
        // add up to (the server's available + charges). Under debt
        // ALL it can be deeply negative; the views render negative
        // figures red.
        rows.append(WeekSheetRow(label: "Available to Spend", cents: availableCents + chargesCents, isSubtotal: true))
        // 5. Spent — gross, refund applied, net when a refund
        // covered spending (owner, Dec 15, 2026): a bare net
        // "$0.00" hid $61.74 of real charges under a $148.28
        // unlinked refund. The three rows reconcile:
        // Available to Spend − Net Spent = Balance.
        if let b = spentBreakdown {
            rows.append(WeekSheetRow(label: "Spent", cents: b.grossCents))
            rows.append(WeekSheetRow(label: "Refund Applied", cents: b.refundAppliedCents, isDeduction: true))
            rows.append(WeekSheetRow(label: "Net Spent", cents: b.netCents))
        } else {
            rows.append(WeekSheetRow(label: "Spent", cents: chargesCents))
        }
        // 6. Balance — the server's available.
        rows.append(WeekSheetRow(label: "Balance", cents: availableCents))
        // Refund Held — the part of an unlinked refund above
        // this week's spending, not counted yet (owner, Dec 15,
        // 2026: name the $86.54 remainder, never drop it
        // silently). After Balance because it is not part of
        // the calculation above it.
        if unlinkedExcessCents > 0 {
            rows.append(WeekSheetRow(label: "Refund Held", cents: unlinkedExcessCents))
        }
        return rows
    }

    /// The manual "Add from Allowance" moves to the fund this week,
    /// clamped to the allowance outflows they are part of (owner,
    /// Dec 9, 2026 — Set Aside breakdown). Nil on an old server (no
    /// `allowance_to_fund_cents` key) reads as 0.
    public var setAsideMovedCents: Int {
        min(max(allowanceToFundCents ?? 0, 0), allowanceOutCents)
    }

    /// The Set Aside line's debt half (owner, Dec 9, 2026): the
    /// rule-driven debt payment plus any manual debt payment from
    /// the allowance (allowance outflows minus the fund moves) —
    /// the NET total paid toward debt this week. On an old server
    /// (no transfers figure) the fund moves cannot be split out,
    /// so they read under Debt — the total stays correct.
    public var setAsideDebtCents: Int {
        (debtPaymentCents ?? 0) + max(0, allowanceOutCents - setAsideMovedCents)
    }

    /// The Set Aside line's Extra Spending half (owner, Dec 9,
    /// 2026): the weekly set-aside target plus the manual moves,
    /// which are ADDITIONAL to it (owner, Dec 7, 2026 — PR #164).
    public var setAsideExtraSpendingCents: Int {
        weeklySetAsideCents + setAsideMovedCents
    }

    /// The Set Aside line's total (owner, Dec 9, 2026): everything
    /// that left the allowance for debt + Extra Spending this week
    /// — debt payment + set-aside target + allowance outflows.
    /// The two halves above always sum to this.
    public var setAsideTotalCents: Int {
        setAsideDebtCents + setAsideExtraSpendingCents
    }

    /// The Adjust This Week's Allowance figures (owner, Dec 14,
    /// 2026): the sheet used to headline "Current Total" as
    /// `baseAvailableCents + tempCents` — the set allowance minus
    /// this week's debt payment and set-aside, EXCLUDING money
    /// added back (fund returns). On the owner's Dec 10 screenshot
    /// that read $196.05 ($400 − $203.95), which is neither the
    /// $400 allowance he set nor the $411.86 available to spend,
    /// so it read as inaccurate. These figures reconcile in plain
    /// sight: allowance + added − temporary decrease − set aside
    /// = available to spend (the Weekly Allowance sheet's first
    /// row, `availableCents + chargesCents`).
    ///
    /// Semantics the previews rely on, from the RPCs: Add
    /// (`add_to_weekly_budget`) raises this week's override by the
    /// amount, so available to spend rises by the amount. Set
    /// Total (`set_weekly_allowance_override`) sets the weekly
    /// ALLOWANCE itself for 1–4 weeks — debt payment and set-aside
    /// still come off it, so the amount available to spend is the
    /// new allowance minus this week's set-aside, plus money
    /// already added back this week. Nil when the stored base is
    /// unknown (the sheet keeps its loading/error card then).
    public func adjustAllowanceFigures(baseAllowanceCents: Int?) -> AdjustAllowanceFigures? {
        guard let base = baseAllowanceCents else { return nil }
        let overrideDelta: Int
        if let override = overrideCents, !weekLocked {
            overrideDelta = override - base
        } else {
            overrideDelta = 0
        }
        let tempDelta = overrideDelta != 0 ? overrideDelta : tempCents
        return AdjustAllowanceFigures(
            allowanceCents: base,
            addedCents: fundReturnsCents + max(tempDelta, 0),
            temporaryDecreaseCents: max(-tempDelta, 0),
            setAsideCents: setAsideTotalCents,
            fundReturnsCents: fundReturnsCents,
            availableToSpendCents: availableCents + chargesCents
        )
    }

    /// The Home math line for the Carried Debt fund (build 29):
    /// "Base $400.00 − Debt $100.00 = $300.00" — the week explaining
    /// why it starts where it does (closes the R6 P1-1 Home-side gap:
    /// Home used to show $0 with no reason). Nil when the server is
    /// old (no debt payment reported) or when nothing was paid this
    /// week (P == 0: the week keeps the full base, so there is no
    /// math to explain) or when the stored base is unknown.
    /// Weekly set-aside (owner, Dec 2, 2026 — spec §3.9): nil when
    /// one is set, too — the line would need a third term and would
    /// not fit on one line (the simple hero renders it with
    /// lineLimit(1) and no shrink, so it would clip). The Weekly
    /// sheet's rows explain the week instead. Same for allowance
    /// outflows (owner, Dec 2, 2026): a debt payment from the
    /// allowance or a one-time transfer needs its own term. Same
    /// for a fund return (owner, Dec 6, 2026): the return raises
    /// Available above the base minus the payment, so the two-term
    /// line would not add up — the Weekly sheet's rows explain
    /// the week instead.
    public func debtMathLine(baseAllowanceCents: Int?) -> String? {
        guard weeklySetAsideCents == 0, allowanceOutCents == 0, fundReturnsCents == 0,
              let payment = debtPaymentCents, payment > 0,
              let base = baseAllowanceCents else { return nil }
        return "Base \(MoneyFormat.formatCents(base)) − Debt \(MoneyFormat.formatCents(payment)) = \(MoneyFormat.formatCents(baseAvailableCents))"
    }

    /// The Home bottom-line for the weekly set-aside (owner, Dec 6,
    /// 2026): the card shows Available $325.00 but the owner knows
    /// the allowance is $400 — the $75 set-aside is the difference,
    /// and the card showed neither the $400 base nor the $75. When
    /// the set-aside is the only deduction from the base (no debt
    /// payment, no manual debt payment from the allowance), the line
    /// is the two-term math in the same shape as debtMathLine:
    /// "Base $400.00 − Set Aside $75.00 = $325.00" (the result is
    /// baseAvailableCents, before charges, so it reconciles with
    /// line 1's spent figure exactly like the debt line does). The
    /// set-aside figure is the additive total (sheetRows): the
    /// target plus the manual moves, so the deduction is
    /// target + moved ($75 + $50 = $125). When a debt
    /// payment or a manual debt payment also applies, the full math
    /// has three terms and would not fit on one line (same reason
    /// debtMathLine returns nil), so the line is just the starting
    /// allowance — "Base $400.00" — never a partial sum. Nil when
    /// no set-aside is set (the slot stays blank, as before).
    public func setAsideLine(baseAllowanceCents: Int?) -> String? {
        guard weeklySetAsideCents > 0, let base = baseAllowanceCents else { return nil }
        let moved = min(max(allowanceToFundCents ?? 0, 0), allowanceOutCents)
        let target = weeklySetAsideCents + moved
        let debtManual = allowanceOutCents - moved
        let debtPayment = debtPaymentCents ?? 0
        // Owner, Dec 6, 2026 — a fund return in the same week adds
        // a term the two-term line cannot carry (the return raises
        // Available above the base minus the set-aside), so the
        // line falls back to just the starting allowance — the same
        // treatment as a debt payment or a manual debt payment in
        // the week. The Weekly sheet's rows explain the week.
        if fundReturnsCents > 0 {
            return "Base \(MoneyFormat.formatCents(base))"
        }
        if debtPayment == 0 && debtManual == 0 {
            return "Base \(MoneyFormat.formatCents(base)) − Set Aside \(MoneyFormat.formatCents(target)) = \(MoneyFormat.formatCents(baseAvailableCents))"
        }
        return "Base \(MoneyFormat.formatCents(base))"
    }
}

/// Gross / refund-applied / net spent for one week (owner,
/// Dec 15, 2026). See `WeekResult.spentBreakdown`.
public struct SpentBreakdown: Equatable, Sendable {
    public let grossCents: Int
    public let refundAppliedCents: Int
    public let netCents: Int
    /// Unlinked refund money above the week's spending, held
    /// and not counted yet.
    public let heldExcessCents: Int

    public init(grossCents: Int, refundAppliedCents: Int, netCents: Int, heldExcessCents: Int) {
        self.grossCents = grossCents
        self.refundAppliedCents = refundAppliedCents
        self.netCents = netCents
        self.heldExcessCents = heldExcessCents
    }
}

/// See `WeekResult.adjustAllowanceFigures` (owner, Dec 14, 2026).
public struct AdjustAllowanceFigures: Equatable, Sendable {
    /// The weekly allowance the user set.
    public let allowanceCents: Int
    /// Money added this week: fund returns + any temporary
    /// increase/top-up. Shown only when > 0.
    public let addedCents: Int
    /// A temporary allowance below the set allowance, as a
    /// positive deduction. Shown only when > 0.
    public let temporaryDecreaseCents: Int
    /// Debt payment + Extra Spending set-aside already taken this
    /// week. Shown only when > 0.
    public let setAsideCents: Int
    /// Fund returns alone — already inside `addedCents`; the Set
    /// Total preview needs it separately because setting a new
    /// allowance replaces the temporary increase but not returns.
    public let fundReturnsCents: Int
    /// Allowance + added − decrease − set aside: what there is to
    /// spend this week before charges.
    public let availableToSpendCents: Int

    public init(
        allowanceCents: Int, addedCents: Int, temporaryDecreaseCents: Int,
        setAsideCents: Int, fundReturnsCents: Int, availableToSpendCents: Int
    ) {
        self.allowanceCents = allowanceCents
        self.addedCents = addedCents
        self.temporaryDecreaseCents = temporaryDecreaseCents
        self.setAsideCents = setAsideCents
        self.fundReturnsCents = fundReturnsCents
        self.availableToSpendCents = availableToSpendCents
    }

    /// Add mode: a one-time top-up raises available to spend by
    /// exactly the amount added.
    public func availableAfterAdding(_ amountCents: Int) -> Int {
        availableToSpendCents + amountCents
    }

    /// Set Total mode, this week: the new allowance replaces the
    /// set allowance and any temporary increase/decrease; this
    /// week's set-aside still comes off it and fund returns
    /// already added stay added. Later weeks' set-aside can
    /// differ (debt payment moves), so the sheet words this as
    /// "this week … about".
    public func availableAfterSettingTotal(_ newAllowanceCents: Int) -> Int {
        newAllowanceCents - setAsideCents + fundReturnsCents
    }
}

/// One row of the Weekly Budget sheet: a label and its amount in cents.
public struct WeekSheetRow: Equatable {
    public let label: String
    public let cents: Int
    /// Deduction lines (Temporary Decrease, Carried Debt) print with
    /// a leading minus so the reconciliation adds up on sight; the
    /// stored cents stay positive — display only, the math is
    /// unchanged (audit H-P2-2).
    public let isDeduction: Bool
    /// A muted subline under the label (owner, Dec 3, 2026 —
    /// set-aside redesign; additive since Dec 7, 2026 — PR #164):
    /// the set-aside row's split ("$75.00 weekly target + $50.00
    /// moved by hand"). Nil on every other row.
    public let detail: String?
    /// The Available to Spend subtotal (owner, Dec 14, 2026):
    /// rendered bold so the calculation's answer stands out from
    /// the lines that feed it.
    public let isSubtotal: Bool
    /// Added Allowance prints an explicit plus when positive
    /// ("+$215.81") so the direction of each line reads at a
    /// glance; a negative Added (temporary decrease) keeps its
    /// minus. Display only.
    public let showsPlusSign: Bool

    public init(label: String, cents: Int, isDeduction: Bool = false, detail: String? = nil,
                isSubtotal: Bool = false, showsPlusSign: Bool = false) {
        self.label = label
        self.cents = cents
        self.isDeduction = isDeduction
        self.detail = detail
        self.isSubtotal = isSubtotal
        self.showsPlusSign = showsPlusSign
    }

    /// The signed figure as displayed: deductions negate their
    /// stored positive cents; every other row shows its cents
    /// as-is (Added and Balance can genuinely be negative).
    public var displayCents: Int { isDeduction ? -cents : cents }

    /// Negative figures render red (owner, Dec 14, 2026) — a
    /// negative Available to Spend under debt ALL, a negative
    /// Balance, a negative Added. The Set Aside deduction is not
    /// "negative" in this sense: it is a planned set-aside, shown
    /// with its minus in the normal ink.
    public var isNegative: Bool { !isDeduction && cents < 0 }

    /// The row's figure as printed: "+$215.81" for a positive
    /// Added row, "-$203.95" for the Set Aside deduction,
    /// "-$23.54" for a negative Balance.
    public var displayValue: String {
        let formatted = MoneyFormat.string(cents: displayCents)
        return showsPlusSign && cents > 0 ? "+" + formatted : formatted
    }
}

private struct WeekResultFlat: Decodable {
    let weekStart: String
    let baseCents: Int?
    let baseAvailableCents: Int
    let tempCents: Int
    let fundReturnsCents: Int
    let overrideCents: Int?
    let carriedDebtCents: Int
    let debtPaymentCents: Int?
    let chargesCents: Int
    let availableCents: Int
    let weeklySetAsideCents: Int
    let allowanceOutCents: Int
    let allowanceToFundCents: Int?
    let setAsideRemainingCents: Int?
    let setAsideCreditedCents: Int?
    let weekLocked: Bool
    let pendingRefundExcludedCents: Int
    let unlinkedExcessCents: Int
    let grossChargesCents: Int?
    let refundAppliedCents: Int?

    enum CodingKeys: String, CodingKey {
        case weekStart = "week_start"
        case baseCents = "base_cents"
        case baseAvailableCents = "base_available_cents"
        case tempCents = "temp_cents"
        case fundReturnsCents = "fund_returns_cents"
        case overrideCents = "override_cents"
        case carriedDebtCents = "carried_debt_cents"
        case debtPaymentCents = "debt_payment_cents"
        case chargesCents = "charges_cents"
        case availableCents = "available_cents"
        case weeklySetAsideCents = "weekly_set_aside_cents"
        case allowanceOutCents = "allowance_out_cents"
        case allowanceToFundCents = "allowance_to_fund_cents"
        case setAsideRemainingCents = "set_aside_remaining_cents"
        case setAsideCreditedCents = "set_aside_credited_cents"
        case weekLocked = "week_locked"
        case pendingRefundExcludedCents = "pending_refund_excluded_cents"
        case unlinkedExcessCents = "unlinked_excess_cents"
        case grossChargesCents = "gross_charges_cents"
        case refundAppliedCents = "refund_applied_cents"
    }

    /// Custom decoder (not synthesized): the wrapped path decodes
    /// WeekResultFlat directly, and the synthesized init hard-decodes
    /// every non-optional field — an old-server payload omitting
    /// `weekly_set_aside_cents` then threw keyNotFound (the
    /// wrapped-fixture test caught it). Mirror `fromEnvelope`
    /// below: the same four fields tolerate absence with the same
    /// defaults, everything else decodes as before.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.weekStart = try container.decode(String.self, forKey: .weekStart)
        self.baseCents = try container.decodeIfPresent(Int.self, forKey: .baseCents)
        self.baseAvailableCents = try container.decode(Int.self, forKey: .baseAvailableCents)
        self.tempCents = try container.decode(Int.self, forKey: .tempCents)
        self.fundReturnsCents = try container.decodeIfPresent(Int.self, forKey: .fundReturnsCents) ?? 0
        self.overrideCents = try container.decodeIfPresent(Int.self, forKey: .overrideCents)
        self.carriedDebtCents = try container.decode(Int.self, forKey: .carriedDebtCents)
        self.debtPaymentCents = try container.decodeIfPresent(Int.self, forKey: .debtPaymentCents)
        self.chargesCents = try container.decode(Int.self, forKey: .chargesCents)
        self.availableCents = try container.decode(Int.self, forKey: .availableCents)
        self.weeklySetAsideCents = try container.decodeIfPresent(Int.self, forKey: .weeklySetAsideCents) ?? 0
        self.allowanceOutCents = try container.decodeIfPresent(Int.self, forKey: .allowanceOutCents) ?? 0
        self.allowanceToFundCents = try container.decodeIfPresent(Int.self, forKey: .allowanceToFundCents)
        self.setAsideRemainingCents = try container.decodeIfPresent(Int.self, forKey: .setAsideRemainingCents)
        self.setAsideCreditedCents = try container.decodeIfPresent(Int.self, forKey: .setAsideCreditedCents)
        self.weekLocked = try container.decodeIfPresent(Bool.self, forKey: .weekLocked) ?? false
        self.pendingRefundExcludedCents = try container.decodeIfPresent(Int.self, forKey: .pendingRefundExcludedCents) ?? 0
        self.unlinkedExcessCents = try container.decodeIfPresent(Int.self, forKey: .unlinkedExcessCents) ?? 0
        self.grossChargesCents = try container.decodeIfPresent(Int.self, forKey: .grossChargesCents)
        self.refundAppliedCents = try container.decodeIfPresent(Int.self, forKey: .refundAppliedCents)
    }

    /// Decode the flat fields out of an envelope container (same raw
    /// key strings as `CodingKeys`, plus the `result` key).
    init(fromEnvelope container: KeyedDecodingContainer<WeekResult.EnvelopeKeys>) throws {
        self.weekStart = try container.decode(String.self, forKey: .weekStart)
        self.baseCents = try container.decodeIfPresent(Int.self, forKey: .baseCents)
        self.baseAvailableCents = try container.decode(Int.self, forKey: .baseAvailableCents)
        self.tempCents = try container.decode(Int.self, forKey: .tempCents)
        self.fundReturnsCents = try container.decodeIfPresent(Int.self, forKey: .fundReturnsCents) ?? 0
        self.overrideCents = try container.decodeIfPresent(Int.self, forKey: .overrideCents)
        self.carriedDebtCents = try container.decode(Int.self, forKey: .carriedDebtCents)
        self.debtPaymentCents = try container.decodeIfPresent(Int.self, forKey: .debtPaymentCents)
        self.chargesCents = try container.decode(Int.self, forKey: .chargesCents)
        self.availableCents = try container.decode(Int.self, forKey: .availableCents)
        self.weeklySetAsideCents = try container.decodeIfPresent(Int.self, forKey: .weeklySetAsideCents) ?? 0
        self.allowanceOutCents = try container.decodeIfPresent(Int.self, forKey: .allowanceOutCents) ?? 0
        self.allowanceToFundCents = try container.decodeIfPresent(Int.self, forKey: .allowanceToFundCents)
        self.setAsideRemainingCents = try container.decodeIfPresent(Int.self, forKey: .setAsideRemainingCents)
        self.setAsideCreditedCents = try container.decodeIfPresent(Int.self, forKey: .setAsideCreditedCents)
        self.weekLocked = try container.decodeIfPresent(Bool.self, forKey: .weekLocked) ?? false
        self.pendingRefundExcludedCents = try container.decodeIfPresent(Int.self, forKey: .pendingRefundExcludedCents) ?? 0
        self.unlinkedExcessCents = try container.decodeIfPresent(Int.self, forKey: .unlinkedExcessCents) ?? 0
        self.grossChargesCents = try container.decodeIfPresent(Int.self, forKey: .grossChargesCents)
        self.refundAppliedCents = try container.decodeIfPresent(Int.self, forKey: .refundAppliedCents)
    }
}

// MARK: - Carried Debt fund (build 29, Nov 15, 2026)

/// The Carried Debt repayment rule: each week a portion of the BASE
/// allowance pays the debt down. One row per household in
/// `debt_settings`; the server defaults a missing row to 25% of the
/// base. `percentBp` is basis points (2500 = 25%). The rule applies
/// to the base only — temporary increases never feed it — and a rule
/// change is future-only: a closed week keeps its stored payment.
public struct DebtRule: Equatable, Codable, Sendable {
    public enum Mode: String, Equatable, Codable, Sendable {
        case percent, fixed, off, all
    }
    public let mode: Mode
    public let percentBp: Int
    public let fixedCents: Int

    public init(mode: Mode, percentBp: Int = 2500, fixedCents: Int = 0) {
        self.mode = mode
        self.percentBp = percentBp
        self.fixedCents = fixedCents
    }

    enum CodingKeys: String, CodingKey {
        case mode
        case percentBp = "percent_bp"
        case fixedCents = "fixed_cents"
    }

    /// The default rule: 25% of the base allowance per week.
    public static let `default` = DebtRule(mode: .percent, percentBp: 2500)

    /// The rule's payment from the base, in cents — the same rule the
    /// server applies (engine.mjs debtRulePayment): percent floors,
    /// fixed is the amount, off is zero. ALL is not a function of
    /// the base — the rule amount is the whole remaining debt — so
    /// this returns `.max` (unbounded); `paymentCents` is the
    /// function that turns it into the effective payment. Uncapped:
    /// the engine caps the effective payment at the debt and at the
    /// base, except ALL (see `paymentCents`).
    public func rulePaymentCents(baseCents: Int) -> Int {
        switch mode {
        case .percent: return baseCents * percentBp / 10000
        case .fixed: return fixedCents
        case .off: return 0
        case .all: return .max
        }
    }

    /// The effective weekly debt payment — the same rule the server
    /// applies (engine.mjs computeWeek). Percent / fixed / off are
    /// min(D, rule amount, B): the base is the only money the
    /// payment comes from. ALL is the exception (owner, Dec 2,
    /// 2026): the payment is the whole remaining debt even when it
    /// exceeds the base — the week's Available goes negative and
    /// the excess comes back as new debt at the close — except a
    /// temporary increase in the same week can absorb part of it,
    /// so with a temp the debt can clear faster than the base
    /// alone allows (see engine.mjs). What ALL buys is the payment
    /// recorded in full and Remaining After This Week at $0. Pure,
    /// so the Funds preview and the tests share the server's rule
    /// exactly.
    public static func paymentCents(baseCents: Int, debtCents: Int, rule: DebtRule) -> Int {
        if rule.mode == .all { return debtCents }
        return min(debtCents, rule.rulePaymentCents(baseCents: baseCents), baseCents)
    }
}

/// One row of the `debt_payments` ledger: a payment toward the
/// carried debt. `source` is `extra_fund` (Pay from Extra Fund),
/// `surplus` (week-close: unspent allowance paid the debt first) or
/// `clear` (the balance erased by hand). `weekStart` is the Sunday of
/// the week the payment is attributed to.
public struct DebtPayment: Equatable, Codable, Identifiable, Sendable {
    public let id: UUID
    public let householdId: UUID
    public let amountCents: Int
    public let source: String
    public let weekStart: String
    public let note: String
    public let createdAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case householdId = "household_id"
        case amountCents = "amount_cents"
        case source
        case weekStart = "week_start"
        case note
        case createdAt = "created_at"
    }
}

/// One row of `debt_adjustments` (build 41 — Add/Set debt, owner
/// Nov 17, 2026): a manual change to the carried debt. `amountCents`
/// is the SIGNED delta (+ = added, − = reduced by a Set below the
/// current balance); `balanceAfterCents` is the balance the change
/// left; `kind` is 'add' or 'set'. The Activity feed reads this
/// table, so every manual change is listed there.
public struct DebtAdjustment: Equatable, Codable, Identifiable, Sendable {
    public let id: UUID
    public let householdId: UUID
    public let amountCents: Int
    public let balanceAfterCents: Int
    public let kind: String
    public let weekStart: String
    public let note: String
    public let createdAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case householdId = "household_id"
        case amountCents = "amount_cents"
        case balanceAfterCents = "balance_after_cents"
        case kind
        case weekStart = "week_start"
        case note
        case createdAt = "created_at"
    }
}

/// A fund on the Funds page. The Debt fund is built on this model so
/// the custom-funds work (owner direction, Nov 15, 2026: 1 spending
/// fund, 1 debt fund tied to it, plus user-added charity/savings-style
/// funds, renameable, household or personal) does not have to undo a
/// hard-coded "exactly three funds". The three built-in funds are
/// static descriptors; the Extra Fund and Charity sections keep their
/// existing code for now — the full migration to descriptors is the
/// custom-funds build's job.
public struct FundDescriptor: Equatable, Hashable, Sendable {
    public enum Kind: String, Equatable, Hashable, Sendable {
        case spending, debt, charity, savings
    }
    public enum Scope: String, Equatable, Hashable, Sendable {
        case household, personal
    }
    public let id: String
    public let name: String
    public let kind: Kind
    public let scope: Scope

    public init(id: String, name: String, kind: Kind, scope: Scope = .household) {
        self.id = id
        self.name = name
        self.kind = kind
        self.scope = scope
    }

    public static let spending = FundDescriptor(id: "spending", name: "Weekly Allowance", kind: .spending)
    public static let debt = FundDescriptor(id: "debt", name: "Carried Debt", kind: .debt)
    public static let charity = FundDescriptor(id: "charity", name: "Charity", kind: .charity)
    public static let extraFund = FundDescriptor(id: "extra-fund", name: "Extra Fund", kind: .savings)
}

/// The week-close response (`supabase/functions/week-close/index.ts:993-1000`).
/// A no-op close (nothing due) returns `weeks_closed: 0` with the same shape.
public struct WeekCloseResult: Equatable, Codable {
    public let weeksClosed: Int
    public let releases: Int
    public let heldLegacy: Int
    public let restorations: Int
    public let heldRefundsCreated: Int
    public let fundAvailableCents: Int
    public let shortfallCents: Int
    public let pendingLateAdjustmentCents: Int
    /// `unlinked_excess_by_week` is an ARRAY of `{week_start,
    /// unlinked_excess_cents}` objects (empty `[]` included) — the
    /// old `[String: Int]` dictionary model could never decode it,
    /// so `weekClose()` could never succeed. It is optional because
    /// the no-op early return (`week-close/index.ts:423`) omits the
    /// key; the full payload carries it (`:1003`).
    public let unlinkedExcessByWeek: [WeekUnlinkedExcess]?
    /// `restorations_skipped` is always an array of OBJECTS
    /// (`{reason}` or `{purchase_transaction_id, reason}`), never
    /// bare strings — and it defaults to empty if the key is absent.
    public let restorationsSkipped: [WeekCloseSkipped]

    enum CodingKeys: String, CodingKey {
        case weeksClosed = "weeks_closed"
        case releases
        case heldLegacy = "held_legacy"
        case restorations
        case heldRefundsCreated = "held_refunds_created"
        case fundAvailableCents = "fund_available_cents"
        case shortfallCents = "shortfall_cents"
        case pendingLateAdjustmentCents = "pending_late_adjustment_cents"
        case unlinkedExcessByWeek = "unlinked_excess_by_week"
        case restorationsSkipped = "restorations_skipped"
    }

    /// Explicit decoder (same gotcha as `PlaidExchangeResult` /
    /// `PlaidSyncResult`): a synthesized `init(from:)` does NOT pick
    /// up a present value for a `let` with a default — the array
    /// decoded as `[]` even with an object in the JSON.
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.weeksClosed = try container.decode(Int.self, forKey: .weeksClosed)
        self.releases = try container.decode(Int.self, forKey: .releases)
        self.heldLegacy = try container.decode(Int.self, forKey: .heldLegacy)
        self.restorations = try container.decode(Int.self, forKey: .restorations)
        self.heldRefundsCreated = try container.decode(Int.self, forKey: .heldRefundsCreated)
        self.fundAvailableCents = try container.decode(Int.self, forKey: .fundAvailableCents)
        self.shortfallCents = try container.decode(Int.self, forKey: .shortfallCents)
        self.pendingLateAdjustmentCents = try container.decode(Int.self, forKey: .pendingLateAdjustmentCents)
        self.unlinkedExcessByWeek = try container.decodeIfPresent([WeekUnlinkedExcess].self, forKey: .unlinkedExcessByWeek)
        self.restorationsSkipped = try container.decodeIfPresent([WeekCloseSkipped].self, forKey: .restorationsSkipped) ?? []
    }
}

/// One entry of week-close's `unlinked_excess_by_week` array
/// (`week-close/index.ts:558,601,1003`).
public struct WeekUnlinkedExcess: Equatable, Codable {
    public let weekStart: String
    public let unlinkedExcessCents: Int

    enum CodingKeys: String, CodingKey {
        case weekStart = "week_start"
        case unlinkedExcessCents = "unlinked_excess_cents"
    }
}

/// One entry of week-close's `restorations_skipped` array
/// (`week-close/index.ts:756-804,976,1004`).
public struct WeekCloseSkipped: Equatable, Codable {
    public let purchaseTransactionId: UUID?
    public let reason: String

    enum CodingKeys: String, CodingKey {
        case purchaseTransactionId = "purchase_transaction_id"
        case reason
    }
}

/// One row of `week_closes` (live.js:2170-2172 selects week_start,
/// surplus_cents, outgoing_debt_cents).
public struct WeekClose: Equatable, Codable, Sendable {
    public let id: UUID?
    public let householdId: UUID
    public let weekStart: String
    public let surplusCents: Int
    public let outgoingDebtCents: Int
    public let outgoingCreditCents: Int?
    public let baseAllowanceCents: Int?
    public let tempIncreaseCents: Int?
    public let lateAdjustmentCents: Int?
    /// The debt payment that was in effect when this week closed
    /// (Carried Debt fund, build 29). Nil for a pre-migration close.
    public let debtPaymentCents: Int?
    public let createdAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case householdId = "household_id"
        case weekStart = "week_start"
        case surplusCents = "surplus_cents"
        case outgoingDebtCents = "outgoing_debt_cents"
        case outgoingCreditCents = "outgoing_credit_cents"
        case baseAllowanceCents = "base_allowance_cents"
        case tempIncreaseCents = "temp_increase_cents"
        case lateAdjustmentCents = "late_adjustment_cents"
        case debtPaymentCents = "debt_payment_cents"
        case createdAt = "created_at"
    }
}

/// One row of `set_aside_week_snapshots` (Dec 3, 2026 — FD-A8):
/// the weekly set-aside target + mode in effect when that week
/// opened, frozen by week-close. The Week Breakdown reads the
/// target from here to recover a closed week's spending exactly
/// (the set-aside is not stored on `week_closes` itself).
public struct SetAsideWeekSnapshot: Equatable, Codable, Sendable {
    public let householdId: UUID
    public let weekStart: String
    public let setAsideCents: Int
    public let mode: String

    enum CodingKeys: String, CodingKey {
        case householdId = "household_id"
        case weekStart = "week_start"
        case setAsideCents = "set_aside_cents"
        case mode
    }

    public init(householdId: UUID, weekStart: String, setAsideCents: Int, mode: String) {
        self.householdId = householdId
        self.weekStart = weekStart
        self.setAsideCents = setAsideCents
        self.mode = mode
    }

    /// The effective target for the week: the stored amount when
    /// the mode was on, 0 when it was off.
    public var effectiveTargetCents: Int { mode == "on" ? max(0, setAsideCents) : 0 }
}

/// One row of `surplus_releases` (live.js:2173-2175).
public struct SurplusRelease: Equatable, Codable {
    public let id: UUID?
    public let householdId: UUID
    public let weekStart: String
    public let surplusCents: Int
    public let releaseDate: String
    public let status: String
    public let releasedCents: Int
    public let createdAt: String?
    public let closedAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case householdId = "household_id"
        case weekStart = "week_start"
        case surplusCents = "surplus_cents"
        case releaseDate = "release_date"
        case status
        case releasedCents = "released_cents"
        case createdAt = "created_at"
        case closedAt = "closed_at"
    }
}

// MARK: - Extra Fund

/// One row of `fund_requests`. `status` is pending / approved /
/// declined / split; a split approval keeps the unapproved remainder
/// in `remainderCents` (live.js:1234-1240).
public struct FundRequest: Equatable, Codable, Identifiable {
    public let id: UUID
    public let householdId: UUID
    public let transactionId: UUID?
    public let requestedBy: UUID
    public let amountCents: Int
    public let note: String
    public let status: String
    public let remainderCents: Int
    public let decidedBy: UUID?
    public let decidedAt: String?
    public let createdAt: String

    /// Approved cents: full amount when approved; requested − remainder
    /// when split; nil otherwise (live.js:1234).
    public var approvedCents: Int? {
        if status == "approved" { return amountCents }
        if status == "split" { return amountCents - remainderCents }
        return nil
    }

    enum CodingKeys: String, CodingKey {
        case id
        case householdId = "household_id"
        case transactionId = "transaction_id"
        case requestedBy = "requested_by"
        case amountCents = "amount_cents"
        case note, status
        case remainderCents = "remainder_cents"
        case decidedBy = "decided_by"
        case decidedAt = "decided_at"
        case createdAt = "created_at"
    }

    /// Exactly the columns this model decodes (see
    /// `Transaction.selectColumns` — no `*` reads).
    public static let selectColumns =
        "id,household_id,transaction_id,requested_by,amount_cents,note,status,"
        + "remainder_cents,decided_by,decided_at,created_at"
}

/// One row of `fund_ledger`. Kinds: release, allocation,
/// override_allocation, adjustment, reversal (`fund-ledger.sql`).
public struct FundLedgerEntry: Equatable, Codable {
    public let id: UUID?
    public let householdId: UUID
    public let kind: String
    public let amountCents: Int
    public let weekStart: String?
    public let requestId: UUID?
    public let note: String
    public let createdBy: UUID?
    public let createdAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case householdId = "household_id"
        case kind
        case amountCents = "amount_cents"
        case weekStart = "week_start"
        case requestId = "request_id"
        case note
        case createdBy = "created_by"
        case createdAt = "created_at"
    }
}

/// One row of `fund_topups` (`r12-add-money.sql:36-54`).
public struct FundTopup: Equatable, Codable {
    public let id: UUID?
    public let householdId: UUID
    public let clientKey: String
    public let amountCents: Int
    public let shortfallCoveredCents: Int
    public let fundAddedCents: Int
    public let shortfallAfterCents: Int
    public let note: String
    public let createdBy: UUID?
    public let createdAt: String?
    /// 'pending' / 'confirmed' (build 41 — pending top-ups, Nov 17,
    /// 2026). Optional so rows returned by the old server (before
    /// pending-topups.sql) still decode — a missing status reads as
    /// confirmed, which is what every pre-migration row is.
    public let status: String?

    /// A pending top-up counts for nothing until an admin confirms
    /// it in checking: no ledger row, no shortfall cover, and it is
    /// excluded from Available everywhere.
    public var isPending: Bool { status == "pending" }

    /// A reversed top-up (owner, Dec 2, 2026 — "Should also be able
    /// to delete/reverse these.."): the row stays as history with
    /// status 'reversed' — it counts for nothing, like a pending
    /// row, and never moves money again.
    public var isReversed: Bool { status == "reversed" }

    enum CodingKeys: String, CodingKey {
        case id
        case householdId = "household_id"
        case clientKey = "client_key"
        case amountCents = "amount_cents"
        case shortfallCoveredCents = "shortfall_covered_cents"
        case fundAddedCents = "fund_added_cents"
        case shortfallAfterCents = "shortfall_after_cents"
        case note
        case createdBy = "created_by"
        case createdAt = "created_at"
        case status
    }
}

/// Identifiable so a top-up can drive a `.appConfirmDialog(item:)`
/// (owner, Dec 2, 2026 — reverse confirm). The `id` is the row's
/// UUID; rows always carry one from the server.
extension FundTopup: Identifiable {}

/// The Extra Fund summary — a DISPLAY aggregation over the ledger,
/// releases, and household shortfall, mirroring live.js:1609-1631
/// exactly. It is sums, not week math: the server owns all figures
/// behind it, and this struct only re-presents them.
/// The expanded card shows only Available / Pending / Total.
public struct FundSummary: Equatable, Codable {
    public let availableCents: Int
    public let pendingCents: Int
    public let releasedTotalCents: Int
    public let spentCents: Int
    public let shortfallCents: Int
    public let heldTotalCents: Int
    public let heldWeeks: Int

    /// Pending as the sheet shows it: pending releases plus held weeks
    /// (live.js:1647-1650).
    public var pendingIncludingHeldCents: Int { pendingCents + heldTotalCents }
    /// Total as the sheet shows it: Available + Pending (incl. held).
    public var totalCents: Int { availableCents + pendingIncludingHeldCents }

    public static func compute(
        ledger: [FundLedgerEntry],
        releases: [SurplusRelease],
        shortfallCents: Int
    ) -> FundSummary {
        let sumKind = { (kind: String) in
            ledger.filter { $0.kind == kind }.reduce(0) { $0 + $1.amountCents }
        }
        let available = ledger.reduce(0) { $0 + $1.amountCents }
        let spent = abs(sumKind("allocation") + sumKind("override_allocation"))
        let pending = releases
            .filter { $0.status == "pending" }
            .reduce(0) { $0 + max(0, $1.surplusCents - $1.releasedCents) }
        // live.js uses `released_cents || surplus_cents`: a 0 released
        // figure falls back to the surplus figure.
        let releasedTotal = releases
            .filter { $0.status == "released" }
            .reduce(0) { $0 + ($1.releasedCents != 0 ? $1.releasedCents : $1.surplusCents) }
        let heldRows = releases.filter { $0.status == "held" }
        let heldTotal = heldRows.reduce(0) { $0 + $1.surplusCents }
        return FundSummary(
            availableCents: available,
            pendingCents: pending,
            releasedTotalCents: releasedTotal,
            spentCents: spent,
            shortfallCents: shortfallCents,
            heldTotalCents: heldTotal,
            heldWeeks: heldRows.count
        )
    }
}

/// The `add_fund_money` jsonb return (`r12-add-money.sql:92,132`):
/// the shortfall-first split. The server split is authoritative;
/// the client preview (same rule) is informational only. Build 41
/// (pending top-ups): `status` is 'pending' until the top-up is
/// confirmed in checking — a pending save covers nothing yet, so
/// its split figures are 0. Optional so rows returned by the old
/// server (before pending-topups.sql) still decode.
public struct AddFundMoneyResult: Equatable, Codable {
    public let amountCents: Int
    public let shortfallCoveredCents: Int
    public let fundAddedCents: Int
    public let shortfallAfterCents: Int
    public let replayed: Bool
    public let status: String?

    enum CodingKeys: String, CodingKey {
        case amountCents = "amount_cents"
        case shortfallCoveredCents = "shortfall_covered_cents"
        case fundAddedCents = "fund_added_cents"
        case shortfallAfterCents = "shortfall_after_cents"
        case replayed
        case status
    }
}

// MARK: - Savings (read-only in the live app)

/// One row of `savings_ledger`. The live app READS these rows only
/// (live.js:1282-1306); there is no live write path — `attest_savings`
/// and `record_savings_entry` have no call sites and their EXECUTE
/// grants were revoked live (see RPCs.swift). Balance is the latest
/// attested `actualBalanceCents`, never a sum of movements.
public struct SavingsLedgerEntry: Equatable, Codable {
    public let id: UUID?
    public let householdId: UUID
    public let kind: String
    public let amountCents: Int
    public let actualBalanceCents: Int?
    public let attestedBy: UUID?
    public let note: String
    public let createdAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case householdId = "household_id"
        case kind
        case amountCents = "amount_cents"
        case actualBalanceCents = "actual_balance_cents"
        case attestedBy = "attested_by"
        case note
        case createdAt = "created_at"
    }

    /// Exactly the columns this model decodes (see
    /// `Transaction.selectColumns` — no `*` reads).
    public static let selectColumns =
        "id,household_id,kind,amount_cents,actual_balance_cents,attested_by,note,created_at"
}

// MARK: - Charity

/// One row of `charity_settings` (`r13-charity.sql:91-95`).
/// Default 1000 bp = 10%.
public struct CharitySettings: Equatable, Codable {
    public let householdId: UUID
    public let defaultRateBp: Int
    public let updatedAt: String?

    enum CodingKeys: String, CodingKey {
        case householdId = "household_id"
        case defaultRateBp = "default_rate_bp"
        case updatedAt = "updated_at"
    }
}

/// One row of `charity_income` (`r13-charity.sql:96-111`).
/// `status` is active / reversed; a correction reverses the old row
/// and inserts a new one linked by `replacesId`.
public struct CharityIncome: Equatable, Codable, Identifiable {
    public let id: UUID
    public let householdId: UUID
    public let sourceLabel: String
    public let amountCents: Int
    /// `YYYY-MM-DD`.
    public let incomeDate: String
    public let rateBp: Int
    public let status: String
    public let replacesId: UUID?
    public let note: String
    public let createdBy: UUID?
    public let createdAt: String?
    /// The transaction this accrual came from, when it was accrued
    /// from a synced income row (build 44). Nil for manually
    /// recorded income and unlinked backfills. Build 55 (owner,
    /// Nov 22, 2026): the charity feed hides an accrual whose
    /// linked transaction is excluded — excluded income is not
    /// income at all — and that needs this link. Optional so rows
    /// fetched by a select that does not include transaction_id
    /// still decode.
    public let transactionId: UUID?

    /// Committed cents for this income row, as the server computes it
    /// in `record_charity_income` — round HALF-UP, not truncate:
    /// `(amount × rate + 5000) / 10000` (`engine.mjs:323`,
    /// `r13-charity.sql:180,228`). The truncating form was off by 1¢
    /// per income row whenever `(amount × rate) mod 10000 ≥ 5000`
    /// (audit P1-2). The RPC return carries the server's exact
    /// figure; this is the same arithmetic for display sums.
    public var committedCents: Int { Int((Int64(amountCents) * Int64(rateBp) + 5000) / 10_000) }

    /// Build 55 (owner, Nov 22, 2026): the charity feed shows only
    /// income that still counts. An accrual whose linked transaction
    /// is excluded is not income at all — exclusion reverses the
    /// accrual server-side, and the row must not appear in the
    /// feed either (the same way a reclassification away from
    /// income removes it from the committed total). Rows with no
    /// linked transaction (manually recorded income, unlinked
    /// backfills) are never hidden by this rule — they cannot be
    /// excluded through a transaction, so there is nothing to hide.
    /// A reversed row whose transaction is NOT excluded stays
    /// visible (marked "(Reversed)" by the feed) — that is the
    /// audit trail for a reclassification or a correction, not an
    /// exclusion.
    public static func visibleIncomeRows(_ income: [CharityIncome], allTransactions: [Transaction]) -> [CharityIncome] {
        income.filter { row in
            guard let txnId = row.transactionId else { return true }
            return !(allTransactions.first { $0.id == txnId }?.excluded ?? false)
        }
    }

    /// Memberwise init. `transactionId` defaults to nil so callers
    /// that build rows without a linked transaction (and the
    /// existing tests) keep compiling — the link is only set when
    /// the row was accrued from a synced income transaction.
    public init(id: UUID, householdId: UUID, sourceLabel: String, amountCents: Int, incomeDate: String, rateBp: Int, status: String, replacesId: UUID?, note: String, createdBy: UUID?, createdAt: String?, transactionId: UUID? = nil) {
        self.id = id
        self.householdId = householdId
        self.sourceLabel = sourceLabel
        self.amountCents = amountCents
        self.incomeDate = incomeDate
        self.rateBp = rateBp
        self.status = status
        self.replacesId = replacesId
        self.note = note
        self.createdBy = createdBy
        self.createdAt = createdAt
        self.transactionId = transactionId
    }

    enum CodingKeys: String, CodingKey {
        case id
        case householdId = "household_id"
        case sourceLabel = "source_label"
        case amountCents = "amount_cents"
        case incomeDate = "income_date"
        case rateBp = "rate_bp"
        case status
        case replacesId = "replaces_id"
        case note
        case createdBy = "created_by"
        case createdAt = "created_at"
        case transactionId = "transaction_id"
    }
}

/// One row of `charity_cash_gifts` (`supabase/charity-cash-gifts.sql`,
/// build 40, Nov 16, 2026): a cash gift given off-card, recorded on
/// the charity fund — NOT a transaction row. Available decreases by
/// the amount, Given increases by it, Total (committed) is unchanged.
/// Append-only (status 'active' / 'reversed', mirroring
/// charity_income).
public struct CharityCashGift: Equatable, Codable, Identifiable {
    public let id: UUID
    public let householdId: UUID
    public let amountCents: Int
    /// `YYYY-MM-DD`.
    public let giftDate: String
    public let note: String
    public let status: String
    public let createdBy: UUID?
    public let createdAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case householdId = "household_id"
        case amountCents = "amount_cents"
        case giftDate = "gift_date"
        case note
        case status
        case createdBy = "created_by"
        case createdAt = "created_at"
    }
}

/// The `record_charity_cash_gift` jsonb return
/// (`supabase/charity-cash-gifts.sql`).
public struct CharityCashGiftResult: Equatable, Codable {
    public let giftId: UUID
    public let givenCents: Int
    public let remainingCents: Int

    enum CodingKeys: String, CodingKey {
        case giftId = "gift_id"
        case givenCents = "given_cents"
        case remainingCents = "remaining_cents"
    }
}

/// The `rename_transaction_and_apply_rule` jsonb return
/// (`counts-as-expense-rules.sql` §3c): the count of rows renamed
/// plus the id of the rule the rename taught (or reused). The
/// editor's follow-up update uses the id directly (owner, Dec 2,
/// 2026 — the Elba/Zelle save: after the rename changed the row's
/// name, re-finding the rule by name could miss it and silently
/// skip the payment method).
public struct RenameTransactionResult: Equatable, Codable {
    public let renamedCount: Int
    public let ruleId: UUID

    enum CodingKeys: String, CodingKey {
        case renamedCount = "renamed_count"
        case ruleId = "rule_id"
    }
}

/// The `record_charity_income` / `correct_charity_income` jsonb return
/// (`r13-charity.sql:190,239`).
public struct CharityIncomeResult: Equatable, Codable {
    public let incomeId: UUID
    public let rateBp: Int
    public let committedCents: Int

    enum CodingKeys: String, CodingKey {
        case incomeId = "income_id"
        case rateBp = "rate_bp"
        case committedCents = "committed_cents"
    }
}

/// The `record_charity_gift` jsonb return (`r13-charity.sql:290-317`).
/// `replayed: true` means the idempotency key was already used and
/// the stored gift was returned with no money moved.
public struct CharityGiftResult: Equatable, Codable {
    public let transactionId: UUID
    public let replayed: Bool

    enum CodingKeys: String, CodingKey {
        case transactionId = "transaction_id"
        case replayed
    }
}

/// Charity aggregates — DISPLAY ONLY, mirroring live.js:1696-1720.
/// Committed = Σ amount × rate over ACTIVE income rows; Given = Σ
/// verified charity transactions dated ≥ 2026-11-01 PLUS active
/// cash gifts (build 40: cash given off-card, recorded in
/// charity_cash_gifts — NOT transaction rows, so the caller passes
/// their sum as cashGiftCents, exactly as FundsViewModel.loadCharity
/// does). Pending (provisional) gifts count toward Given only once
/// they post (live.js:3814-3820) — but they come off Available
/// immediately (owner, Nov 22, 2026 — build 60: "it should come
/// off owed charity"): Available = committed − given − pending,
/// so Available + Given + Pending = Total. A pending gift that
/// disappears drops out of Pending and Available recovers on its
/// own (the figure derives from the current rows every load).

/// Linked refunds on charity gifts (owner, Dec 16, 2026): a
/// refund linked to a Tzedaka purchase means that much of the
/// gift came back, so Given (verified gift) / Pending
/// (provisional gift) come down by the refund, capped at the
/// gift amount. ONE derivation for Home, Funds, and the
/// widget — build 169 netted it only on Funds, so Home read
/// $215.84 lower Available than Funds for the two linked
/// Amazon refunds ($67.56 + $148.28).
public enum CharityRefundMath {
    public static func reductions(transactions: [Transaction]) -> (givenCents: Int, pendingCents: Int) {
        var byPurchase: [UUID: Int] = [:]
        for row in transactions where row.kind == .refund && !row.excluded && row.state != .reversed {
            if let pid = row.originalPurchaseId { byPurchase[pid, default: 0] += abs(row.amountCents) }
        }
        var given = 0, pending = 0
        for gift in transactions where gift.kind == .charity && !gift.excluded && gift.date >= "2026-11-01" {
            let back = min(byPurchase[gift.id] ?? 0, gift.amountCents)
            if gift.state == .verified { given += back }
            else if gift.state == .provisional { pending += back }
        }
        return (given, pending)
    }
}

public struct CharitySummary: Equatable, Codable {
    public let committedCents: Int
    public let givenCents: Int
    public let pendingGiftCents: Int
    public let defaultRateBp: Int
    /// The part of Given that came from off-card cash gifts
    /// (Nov 26, 2026 — owner: Given $761.29 did not match the
    /// Transactions Tzedaka filter total $1,010.96. The relation
    /// is: filter total = Given − $67.68 cash + $317.35 pending,
    /// so the gap is $249.67, not $67.68. The $67.68 "Leftover
    /// from previous Ma'aser Sheet" cash gift has no transaction
    /// row. The breakdowns surface it so the two totals reconcile
    /// on sight; Given itself is unchanged).
    public let cashGiftCents: Int
    /// Refunds decided to Tzedaka (owner, Dec 9, 2026 — refund
    /// choose-category): the money went back to Tzedaka, so it
    /// increases what is left to give. App-side only — the server
    /// computes no charity Given. Read from
    /// `refund_destination_decisions` by FundsViewModel/Home.
    public let refundCreditCents: Int
    /// Released surplus sent to Tzedaka (owner, Dec 9, 2026 —
    /// surplus destination): the money went back to Tzedaka, so it
    /// increases what is left to give, like a refund decided to
    /// Tzedaka. App-side only — Tzedaka has no server money row.
    /// Read from `surplus_notices` by FundsViewModel/Home: the sum
    /// of `amount_cents` over notices with destination 'tzedaka',
    /// dismissed or not (dismissal only hides the banner; the
    /// credit must survive it).
    public let surplusCreditCents: Int

    /// Public memberwise init: the struct's stored properties are public
    /// but the synthesized memberwise init is internal, so the app target
    /// (another module) cannot construct it without this.
    public init(
        committedCents: Int,
        givenCents: Int,
        pendingGiftCents: Int,
        defaultRateBp: Int,
        cashGiftCents: Int = 0,
        refundCreditCents: Int = 0,
        surplusCreditCents: Int = 0
    ) {
        self.committedCents = committedCents
        self.givenCents = givenCents
        self.pendingGiftCents = pendingGiftCents
        self.defaultRateBp = defaultRateBp
        self.cashGiftCents = cashGiftCents
        self.refundCreditCents = refundCreditCents
        self.surplusCreditCents = surplusCreditCents
    }

    /// Available (what is left to give) — committed, less what
    /// is already given, less what is pending (provisional gifts
    /// come off what is owed immediately, owner Nov 22, 2026 —
    /// build 60; they move to Given when they post, so Available
    /// does not move on posting, and if one disappears Available
    /// recovers). Every construction site (compute, Funds
    /// loadCharity, Home) builds the same fields, so this one
    /// computed property is the single definition. Refund credits
    /// (Dec 9, 2026) add to Available — the money went back.
    /// Surplus credits (Dec 9, 2026) add the same way.
    public var remainingCents: Int { committedCents - givenCents - pendingGiftCents + refundCreditCents + surplusCreditCents }

    public static func compute(
        activeIncome: [CharityIncome],
        charityTransactions: [Transaction],
        defaultRateBp: Int,
        cashGiftCents: Int = 0,
        refundCreditCents: Int = 0,
        surplusCreditCents: Int = 0
    ) -> CharitySummary {
        let committed = activeIncome
            .filter { $0.status == "active" }
            .reduce(0) { $0 + $1.committedCents }
        let verified = charityTransactions.filter {
            $0.kind == .charity && $0.state == .verified && !$0.excluded && $0.date >= "2026-11-01"
        }
        let pending = charityTransactions.filter {
            $0.kind == .charity && $0.state == .provisional && !$0.excluded && $0.date >= "2026-11-01"
        }
        let refundBack = CharityRefundMath.reductions(transactions: charityTransactions)
        return CharitySummary(
            committedCents: committed,
            givenCents: verified.reduce(0) { $0 + $1.amountCents } + cashGiftCents - refundBack.givenCents,
            pendingGiftCents: pending.reduce(0) { $0 + $1.amountCents } - refundBack.pendingCents,
            defaultRateBp: defaultRateBp,
            cashGiftCents: cashGiftCents,
            refundCreditCents: refundCreditCents,
            surplusCreditCents: surplusCreditCents
        )
    }
}

// MARK: - Duplicates, refunds, restoration

/// One row of `duplicate_candidates` (`dedupe-review-queue.sql:44-60`).
/// `status` is pending / merged / separate.
public struct DuplicateCandidate: Equatable, Codable, Identifiable {
    public let id: UUID
    public let householdId: UUID
    public let canonicalTransactionId: UUID
    public let duplicateTransactionId: UUID
    public let reason: String
    public let merchantA: String
    public let merchantB: String
    public let status: String
    public let resolutionNote: String?
    public let resolvedBy: UUID?
    public let createdAt: String
    public let resolvedAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case householdId = "household_id"
        case canonicalTransactionId = "canonical_transaction_id"
        case duplicateTransactionId = "duplicate_transaction_id"
        case reason
        case merchantA = "merchant_a"
        case merchantB = "merchant_b"
        case status
        case resolutionNote = "resolution_note"
        case resolvedBy = "resolved_by"
        case createdAt = "created_at"
        case resolvedAt = "resolved_at"
    }
}

/// One row of `p2p_review_items` (owner, Nov 30, 2026 — P2P review
/// queue, layer 2): a payment that looks like a person-to-person
/// transfer, flagged once for a human tap. The server flags it at
/// ingest (no P2P word, no rule, Plaid category TRANSFER_OUT, a
/// person-like name); the tap's answer becomes a merchant rule, so
/// the merchant is never asked about again. `resolvedMethod` is
/// one of 'zelle' | 'paypal' | 'venmo' | 'cash_app' | 'not_p2p'
/// once resolved, nil while pending.
public struct P2PReviewItem: Equatable, Codable, Identifiable {
    public let id: UUID
    public let householdId: UUID
    public let transactionId: UUID
    public let status: String
    public let resolvedMethod: String?
    public let createdAt: String
    public let resolvedAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case householdId = "household_id"
        case transactionId = "transaction_id"
        case status
        case resolvedMethod = "resolved_method"
        case createdAt = "created_at"
        case resolvedAt = "resolved_at"
    }

    /// A copy of this item as resolved with the given method (the
    /// Decided Payments optimistic update, owner Nov 30, 2026):
    /// same ids, status 'resolved', the new method, and the resolve
    /// time. The memberwise init is module-internal, so the app
    /// target builds resolved copies through this.
    public func resolved(with method: String, at date: Date = Date()) -> P2PReviewItem {
        P2PReviewItem(
            id: id,
            householdId: householdId,
            transactionId: transactionId,
            status: "resolved",
            resolvedMethod: method,
            createdAt: createdAt,
            resolvedAt: ISO8601DateFormatter().string(from: date)
        )
    }
}

// MARK: - Split transactions (owner, Dec 1, 2026)

/// Where one part of a split purchase counts: weekly spending, a
/// Tzedaka gift, or excluded (counts nowhere — owner, Dec 14,
/// 2026, third option). No income splits, and no Savings /
/// event-fund destinations.
public enum SplitDestination: String, Codable, CaseIterable, Sendable {
    case spending
    case tzedaka
    case excluded

    /// The user-facing label (Title Case, owner standing rule).
    public var label: String {
        switch self {
        case .spending: return "Spending"
        case .tzedaka: return "Tzedaka"
        case .excluded: return "Excluded"
        }
    }
}

/// One part of a split purchase — a row of `split_allocations`.
/// The parent transaction stays ONE row with its full amount and
/// bank identity; the parts are allocations, not transactions.
/// `amountCents` is always > 0 and the parts always sum exactly
/// to the parent's amount (enforced by
/// `set_transaction_split` server-side and by the editor
/// client-side, which auto-computes the remainder).
public struct SplitAllocation: Equatable, Codable, Identifiable, Sendable {
    public let id: UUID
    public let transactionId: UUID
    public let householdId: UUID
    public let destination: SplitDestination
    public let amountCents: Int
    public let sortOrder: Int
    public let createdAt: String

    enum CodingKeys: String, CodingKey {
        case id
        case transactionId = "transaction_id"
        case householdId = "household_id"
        case destination
        case amountCents = "amount_cents"
        case sortOrder = "sort_order"
        case createdAt = "created_at"
    }

    public init(id: UUID, transactionId: UUID, householdId: UUID, destination: SplitDestination, amountCents: Int, sortOrder: Int, createdAt: String) {
        self.id = id
        self.transactionId = transactionId
        self.householdId = householdId
        self.destination = destination
        self.amountCents = amountCents
        self.sortOrder = sortOrder
        self.createdAt = createdAt
    }
}

/// One row of `split_refund_review_items` (owner, Dec 1, 2026):
/// a refund on a split charge, flagged for a human tap. Refunds
/// on splits are NOT proportional and NOT automatic — the user
/// decides which part the refund comes off. A pending (undecided)
/// item affects NO totals yet. `decidedDestination` is
/// 'spending' | 'tzedaka' | 'excluded' once decided, nil while pending.
public struct SplitRefundReviewItem: Equatable, Codable, Identifiable, Sendable {
    public let id: UUID
    public let householdId: UUID
    public let refundTransactionId: UUID
    public let splitTransactionId: UUID
    public let amountCents: Int
    public let status: String
    public let decidedDestination: SplitDestination?
    public let decidedAt: String?
    public let createdAt: String

    enum CodingKeys: String, CodingKey {
        case id
        case householdId = "household_id"
        case refundTransactionId = "refund_transaction_id"
        case splitTransactionId = "split_transaction_id"
        case amountCents = "amount_cents"
        case status
        case decidedDestination = "decided_destination"
        case decidedAt = "decided_at"
        case createdAt = "created_at"
    }

    public var isPending: Bool { status == "pending" }

    /// A copy of this item as decided with the given destination
    /// (the optimistic update, same pattern as
    /// `P2PReviewItem.resolved`): status 'decided', the new
    /// destination, and the decide time. The memberwise init is
    /// module-internal, so the app target builds decided copies
    /// through this.
    public func decided(with destination: SplitDestination, at date: Date = Date()) -> SplitRefundReviewItem {
        SplitRefundReviewItem(
            id: id,
            householdId: householdId,
            refundTransactionId: refundTransactionId,
            splitTransactionId: splitTransactionId,
            amountCents: amountCents,
            status: "decided",
            decidedDestination: destination,
            decidedAt: ISO8601DateFormatter().string(from: date),
            createdAt: createdAt
        )
    }
}

/// Where a dismissed (Leave Unlinked) refund's money goes (owner,
/// Dec 9, 2026 — refund choose-category): the user picks one of
/// all funds on the account. Spending keeps the refund netting
/// against week charges as today; every other destination moves
/// the money there and stops it netting, so it cannot count twice.
/// The decision is final, like a split-refund decision.
public enum RefundDestination: String, Codable, CaseIterable, Sendable {
    case spending
    case tzedaka
    case extraSpending = "extra_spending"
    case eventFund = "event_fund"
    case debt

    /// The user-facing label (Title Case, owner standing rule).
    /// Event funds use their own name, not this label.
    public var label: String { label(fundNames: [:]) }

    /// Label with the household's fund names (Dec 17, 2026):
    /// the demo names its funds Tzedaka / Extra Spending /
    /// Overspent (Past), and every destination picker must
    /// read those names, not the defaults.
    public func label(fundNames: [String: String]) -> String {
        switch self {
        case .spending: return "Spending"
        case .tzedaka: return fundNames["charity"] ?? "Tzedaka"
        case .extraSpending: return fundNames["fund"] ?? "Extra Spending"
        case .eventFund: return "Event Fund"
        case .debt: return "Pay \(fundNames["debt"] ?? "Overspent (Past)")"
        }
    }

    /// A short plain-words note naming the money effect, shown
    /// under the label in the destination picker.
    public var effectNote: String { effectNote(fundNames: [:]) }

    public func effectNote(fundNames: [String: String]) -> String {
        switch self {
        case .spending: return "Counts against this week's spending, as today"
        case .tzedaka: return "Goes back to \(fundNames["charity"] ?? "Tzedaka")"
        case .extraSpending: return "Goes to \(fundNames["fund"] ?? "Extra Spending")"
        case .eventFund: return "Goes to that event fund"
        case .debt: return "Pays down \(fundNames["debt"] ?? "Overspent (Past)")"
        }
    }
}

/// One row of `refund_destination_decisions` (owner, Dec 9, 2026):
/// a dismissed refund's chosen destination. One decision per
/// refund, final. `fundId` is set only for `eventFund`.
public struct RefundDestinationDecision: Equatable, Codable, Identifiable, Sendable {
    public let id: UUID
    public let householdId: UUID
    public let refundId: UUID
    public let destination: RefundDestination
    public let fundId: UUID?
    public let decidedBy: UUID?
    public let decidedAt: String

    enum CodingKeys: String, CodingKey {
        case id
        case householdId = "household_id"
        case refundId = "refund_id"
        case destination
        case fundId = "fund_id"
        case decidedBy = "decided_by"
        case decidedAt = "decided_at"
    }

    public init(id: UUID, householdId: UUID, refundId: UUID, destination: RefundDestination, fundId: UUID?, decidedBy: UUID?, decidedAt: String) {
        self.id = id
        self.householdId = householdId
        self.refundId = refundId
        self.destination = destination
        self.fundId = fundId
        self.decidedBy = decidedBy
        self.decidedAt = decidedAt
    }

    /// True when the money left Spending — the refund must not
    /// net against week charges (server excludes it from the
    /// unlinked walk; the app excludes it from spending netting).
    public var isNonSpending: Bool { destination != .spending }
}

/// Where the remainder of a week-close surplus goes when it
/// releases (owner, Dec 9, 2026 — surplus destination): the user
/// can choose, but the automatic/default destination is to pay
/// down debt. The close-time surplus-to-debt step is unchanged —
/// leftover first pays carried debt; this governs only where the
/// REMAINDER goes when it releases. Stored on the household
/// (`households.surplus_destination`, DEFAULT 'debt'); the
/// setting is snapshotted when a week closes, so a change applies
/// from the next week that closes, not to an already-pending
/// surplus. The four raw values must match the server CHECK
/// exactly: 'debt' | 'extra_spending' | 'tzedaka' | 'event_fund'.
public enum SurplusDestination: String, Codable, CaseIterable, Sendable {
    case debt
    case extraSpending = "extra_spending"
    case tzedaka
    case eventFund = "event_fund"

    /// The user-facing label (Title Case, owner standing rule —
    /// the debt label reads "Pay down debt" per the owner's Dec 9
    /// wording). Event funds use their own name, not this label.
    public var label: String { label(fundNames: [:]) }

    public func label(fundNames: [String: String]) -> String {
        switch self {
        case .debt: return fundNames["debt"] ?? "Overspent (Past)"
        case .extraSpending: return fundNames["fund"] ?? "Extra Spending"
        case .tzedaka: return fundNames["charity"] ?? "Tzedaka"
        case .eventFund: return "Event Fund"
        }
    }

    /// A short plain-words note naming the money effect, shown
    /// under the label in the destination picker.
    public var effectNote: String { effectNote(fundNames: [:]) }

    public func effectNote(fundNames: [String: String]) -> String {
        switch self {
        case .debt: return "Leftover goes to pay down \(fundNames["debt"] ?? "Overspent (Past)")"
        case .extraSpending: return "Leftover goes to \(fundNames["fund"] ?? "Extra Spending")"
        case .tzedaka: return "Leftover goes back to \(fundNames["charity"] ?? "Tzedaka")"
        case .eventFund: return "Leftover goes to that event fund"
        }
    }

    /// The stored server value, read as the setting: nil or an
    /// unknown value reads as debt — the server DEFAULT — so the
    /// row never shows a blank choice while the migration is
    /// still landing.
    public static func fromServerValue(_ raw: String?) -> SurplusDestination {
        guard let raw, let value = SurplusDestination(rawValue: raw) else { return .debt }
        return value
    }

    /// The choice as the setting row shows it: the event fund's
    /// name when the choice is an event fund, else the plain label.
    /// An event-fund choice whose fund is gone (ended / deleted)
    /// falls back to the plain label — the row never shows a
    /// blank name.
    public func displayName(fundId: UUID?, eventFunds: [EventFund], fundNames: [String: String] = [:]) -> String {
        if self == .eventFund, let fundId,
           let fund = eventFunds.first(where: { $0.id == fundId }) {
            return fund.name
        }
        return label(fundNames: fundNames)
    }
}

/// One row of `surplus_notices` (owner, Dec 9, 2026 — surplus
/// destination): one per released week. `surplusCents` is the
/// total surplus released; `amountCents` is what arrived at the
/// destination (0 when all of it covered the shortfall);
/// `destination` is the FINAL destination after fallback;
/// `destinationName` is the display name ('Debt' | 'Extra
/// Spending' | 'Tzedaka' | the event fund's name). Unique
/// (household_id, week_start). Visibility only — the accounting
/// is unchanged; the notice just says where the money went.
public struct SurplusNotice: Equatable, Codable, Identifiable, Sendable {
    public let id: UUID
    public let householdId: UUID
    public let weekStart: String
    public let surplusCents: Int
    public let amountCents: Int
    public let shortfallCents: Int
    public let destination: SurplusDestination
    public let destinationFundId: UUID?
    public let destinationName: String
    public let fellBack: Bool
    public let fallbackReason: String?
    public let dismissedAt: String?
    public let createdAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case householdId = "household_id"
        case weekStart = "week_start"
        case surplusCents = "surplus_cents"
        case amountCents = "amount_cents"
        case shortfallCents = "shortfall_cents"
        case destination
        case destinationFundId = "destination_fund_id"
        case destinationName = "destination_name"
        case fellBack = "fell_back"
        case fallbackReason = "fallback_reason"
        case dismissedAt = "dismissed_at"
        case createdAt = "created_at"
    }

    public init(
        id: UUID, householdId: UUID, weekStart: String,
        surplusCents: Int, amountCents: Int, shortfallCents: Int,
        destination: SurplusDestination, destinationFundId: UUID?,
        destinationName: String, fellBack: Bool, fallbackReason: String?,
        dismissedAt: String?, createdAt: String?
    ) {
        self.id = id
        self.householdId = householdId
        self.weekStart = weekStart
        self.surplusCents = surplusCents
        self.amountCents = amountCents
        self.shortfallCents = shortfallCents
        self.destination = destination
        self.destinationFundId = destinationFundId
        self.destinationName = destinationName
        self.fellBack = fellBack
        self.fallbackReason = fallbackReason
        self.dismissedAt = dismissedAt
        self.createdAt = createdAt
    }

    /// Tzedaka Available credit from surplus notices: the sum of
    /// `amountCents` over notices with destination 'tzedaka'.
    /// ALL such notices count, dismissed or not — dismissal only
    /// hides the banner; the credit must survive it. Tzedaka has
    /// no server money row, so this app-side sum is the credit.
    public static func tzedakaCreditCents(_ notices: [SurplusNotice]) -> Int {
        notices.filter { $0.destination == .tzedaka }.reduce(0) { $0 + $1.amountCents }
    }

    /// Home banner sentence: the amount and where it went, never
    /// hardcoded amounts. When nothing arrived (all of it covered
    /// the shortfall) the sentence says so and names the total
    /// surplus instead. A fallback appends its own line.
    public var bannerText: String {
        if amountCents == 0 {
            return "Your \(MoneyFormat.formatCents(surplusCents)) surplus from the week of \(MoneyFormat.fmtLong(weekStart)) covered the Extra Spending shortfall."
        }
        var text = "Your \(MoneyFormat.formatCents(amountCents)) surplus from the week of \(MoneyFormat.fmtLong(weekStart)) went to \(destinationName)."
        if fellBack, fallbackReason == "no_debt" {
            text += " There was no debt left to pay."
        } else if fellBack, fallbackReason == "fund_gone" {
            text += " That fund is gone, so it went to Extra Spending instead."
        }
        return text
    }
}

/// One row of `merchant_aliases` — admin-confirmed evidence that two
/// merchant spellings are the same place (live.js:2068).
/// A merchant name rule (build 30, `merchant_rules`): one pattern
/// maps to a clean display name plus an optional fixed kind
/// (charity/income/transfer/payment/etc.). Rules apply at
/// ingestion to new rows and to all matching old rows on rename.
/// `pattern_key` / `pattern_squash` are server internals and are
/// not fetched. `match_type` is "exact" or "includes" (build 34 —
/// the server renamed "prefix" to "includes"; an old "prefix" row
/// still decodes as "includes" until the migration lands).
/// `source_merchant` (build 34) is the original merchant name the
/// rule was taught from — the pattern can be shortened for an
/// Includes rule, but the original stays visible for reference.
public struct MerchantRule: Equatable, Codable, Identifiable {
    public let id: UUID
    public let householdId: UUID
    public let patternText: String
    public let matchType: String
    public let displayName: String
    public let fixedKind: String?
    /// The P2P payment method this merchant is taught
    /// (`merchant_rules.p2p_method`: zelle / paypal / venmo /
    /// cash_app / not_p2p, nil when untaught). Decoded since the
    /// Merchants redesign (owner, Nov 30, 2026) — before it the
    /// app never read the column, so the Review chips and the
    /// Merchants editor could not agree.
    public let p2pMethod: String?
    /// The frequency an expense rule stamps on future matching
    /// rows (`merchant_rules.expense_frequency`, owner, Dec 1,
    /// 2026 — Counts-as + expense ordering): weekly / monthly /
    /// quarterly / yearly / one_time, or nil when the rule is not
    /// an expense rule (or was taught before the column existed).
    /// Decoded from the raw string so an unknown value degrades
    /// to nil instead of failing the whole rule decode.
    public let expenseFrequency: ExpenseFrequency?
    /// The card suffixes this rule applies to
    /// (`merchant_rules.scope_suffixes`, owner, Dec 1, 2026 —
    /// merchant-editor rethink): nil means all accounts (today's
    /// behaviour); a non-null array scopes the rule to
    /// transactions whose card suffix is in the list.
    public let scopeSuffixes: [String]?
    /// The icon domain saved with the rule
    /// (`merchant_rules.icon_domain`, owner, Dec 1, 2026 —
    /// merchant icons): a real domain (picked from Choose, or
    /// pasted as a website in the editor) or a Storage slug
    /// (an uploaded icon). Nil when no icon was taught. The
    /// icon is part of the rule — it applies to the rows the
    /// rule covers, inside its scope, and it survives a rename
    /// (the old per-device pick, keyed by the bank name, stopped
    /// matching once the row wore the new display name).
    public let iconDomain: String?
    public let createdAt: String?
    public let sourceMerchant: String?

    enum CodingKeys: String, CodingKey {
        case id
        case householdId = "household_id"
        case patternText = "pattern_text"
        case matchType = "match_type"
        case displayName = "display_name"
        case fixedKind = "fixed_kind"
        case p2pMethod = "p2p_method"
        case expenseFrequency = "expense_frequency"
        case scopeSuffixes = "scope_suffixes"
        case iconDomain = "icon_domain"
        case createdAt = "created_at"
        case sourceMerchant = "source_merchant"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        householdId = try container.decode(UUID.self, forKey: .householdId)
        patternText = try container.decode(String.self, forKey: .patternText)
        let rawMatchType = try container.decode(String.self, forKey: .matchType)
        matchType = rawMatchType == "prefix" ? "includes" : rawMatchType
        displayName = try container.decode(String.self, forKey: .displayName)
        fixedKind = try container.decodeIfPresent(String.self, forKey: .fixedKind)
        p2pMethod = try container.decodeIfPresent(String.self, forKey: .p2pMethod)
        if let rawFrequency = try container.decodeIfPresent(String.self, forKey: .expenseFrequency) {
            expenseFrequency = ExpenseFrequency(rawValue: rawFrequency)
        } else {
            expenseFrequency = nil
        }
        scopeSuffixes = try container.decodeIfPresent([String].self, forKey: .scopeSuffixes)
        iconDomain = try container.decodeIfPresent(String.self, forKey: .iconDomain)
        createdAt = try container.decodeIfPresent(String.self, forKey: .createdAt)
        sourceMerchant = try container.decodeIfPresent(String.self, forKey: .sourceMerchant)
    }
}

/// One server-curated merchant → domain row (owner, Dec 1,
/// 2026 — merchant icons): the global list of famous merchants
/// and their official sites, extendable without an app release.
public struct CuratedMerchantDomain: Equatable, Codable {
    public let keyword: String
    public let domain: String
}

/// Two merchant rules that can match the same merchant but
/// disagree (build 140, owner Dec 2, 2026 — the live TOIREM /
/// TOIREMORG pair: the TOIREM rule matches "TOIREMORG" too, and
/// the two rules stamp different names/kinds). Surfaced in
/// Review for a human call — Keep Both, or fix one rule in the
/// editor. NEVER auto-merged or auto-deleted: the rows are
/// flags, not decisions.
public struct MerchantRuleConflict: Equatable, Codable, Identifiable {
    public let id: UUID
    public let householdId: UUID
    public let ruleAId: UUID
    public let ruleBId: UUID
    /// Human-readable why, built server-side ("Rules X and Y can
    /// both match the same merchant but disagree on: …").
    public let reason: String
    public let status: String
    public let createdAt: String?
    /// When the pair was decided (Keep Both or Merged) — the
    /// Decided tab's date line. Nil while pending.
    public let resolvedAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case householdId = "household_id"
        case ruleAId = "rule_a_id"
        case ruleBId = "rule_b_id"
        case reason
        case status
        case createdAt = "created_at"
        case resolvedAt = "resolved_at"
    }
}

/// One FOUND internet-lookup row (owner, Dec 1, 2026 —
/// merchant icons): a merchant the server already resolved to
/// a domain, cached so the app shows its icon at once.
public struct FoundMerchantDomainLookup: Equatable, Codable {
    public let merchantKey: String
    public let domain: String

    enum CodingKeys: String, CodingKey {
        case merchantKey = "merchant_key"
        case domain
    }
}

/// How often a recurring expense repeats (build 67, owner Nov 23,
/// 2026): the same four frequencies the Weekly Budget Calculator
/// uses (CalculatorFrequency in the app), kept here in the Kit so
/// the model, the RPCs and the Calculator share one definition.
/// `monthlyFactor` is the same divisor the Calculator uses — weekly
/// 52/12 (52 weeks in a year over 12 months — the exact month
/// length, not the 4.33 approximation, which read $692.80/mo for a
/// $160/wk expense instead of $693.33 — owner, Nov 26, 2026),
/// monthly 1, quarterly 1/3, yearly 1/12 — so the Expenses list
/// and the Calculator agree.
public enum ExpenseFrequency: String, Codable, CaseIterable, Sendable {
    case weekly
    case monthly
    case quarterly
    case yearly
    /// A one-off cost (owner, Dec 1, 2026 — expense-label rule):
    /// it does not recur, so its monthly figure is $0.00
    /// (monthlyFactor 0). Raw value "one_time" per the
    /// server contract (merchant_rules.expense_frequency CHECK).
    case oneTime = "one_time"

    public var displayName: String {
        switch self {
        case .weekly: return "Weekly"
        case .monthly: return "Monthly"
        case .quarterly: return "Quarterly"
        case .yearly: return "Yearly"
        case .oneTime: return "One-Time"
        }
    }

    /// How many of this frequency fit in one month.
    public var monthlyFactor: Double {
        switch self {
        case .weekly: return 52.0 / 12.0
        case .monthly: return 1
        case .quarterly: return 1.0 / 3.0
        case .yearly: return 1.0 / 12.0
        case .oneTime: return 0
        }
    }

    /// The order grouped lists render in: the canonical order
    /// below first, then every case not listed there, in enum
    /// order — so a frequency added to the enum later still
    /// appears (at the end) instead of silently vanishing from
    /// grouped lists (audit follow-up, Dec 2, 2026).
    public static var groupedOrder: [ExpenseFrequency] {
        orderedFrequencies(
            known: [.yearly, .monthly, .quarterly, .weekly, .oneTime],
            all: allCases
        )
    }

    /// The canonical order first, then every case not in it, in
    /// enum order. Pure so the append path is directly testable
    /// without adding a real frequency.
    static func orderedFrequencies(known: [ExpenseFrequency], all: [ExpenseFrequency]) -> [ExpenseFrequency] {
        let seen = Set(known)
        return known + all.filter { !seen.contains($0) }
    }

    /// Grouped for the Recurring Expenses list (owner, Dec 2, 2026 —
    /// "sort out expenses by yearly.. monthly etc."): longest
    /// period first — Yearly, Monthly, Quarterly, Weekly, One-Time —
    /// and amount HIGH-TO-LOW inside each group (owner, Dec 2, 2026 —
    /// FIX 6; the name breaks ties so the order is deterministic).
    /// Within a group the frequency is shared, so per-occurrence
    /// order equals weekly order. Only groups with rows are
    /// returned. Order only — the totals sum all rows regardless,
    /// so Monthly Total and Weekly Impact are unchanged.
    public static func grouped(_ expenses: [RecurringExpense]) -> [(frequency: ExpenseFrequency, expenses: [RecurringExpense])] {
        var byFrequency: [ExpenseFrequency: [RecurringExpense]] = [:]
        for expense in expenses { byFrequency[expense.frequency, default: []].append(expense) }
        return groupedOrder.compactMap { frequency in
            guard var rows = byFrequency[frequency], !rows.isEmpty else { return nil }
            rows.sort {
                if $0.amountCents != $1.amountCents { return $0.amountCents > $1.amountCents }
                return $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending
            }
            return (frequency, rows)
        }
    }
}

/// One row of `recurring_expenses` (build 67, owner Nov 23, 2026):
/// a transaction tagged as an Expense (kind = 'expense') plus the
/// recurring details the Expenses list and the Calculator read.
/// One row per tagged transaction (unique on transaction_id); the
/// name + amount are prefilled from the transaction at tag time
/// and editable in the expense editor; the frequency is picked at
/// label time (owner, Dec 1, 2026 — required, no default). The linked transaction's own amount is never touched
/// — the expense amount is the recurring amount. Build 78 (owner,
/// Nov 25, 2026): an expense created from scratch has NO linked
/// transaction (transactionId nil) — the server stores NULL.
/// A nil transactionId is never a trashed transaction (see
/// FundsViewModel.liveExpenses).
public struct RecurringExpense: Equatable, Codable, Identifiable, Sendable {
    public let id: UUID
    public let householdId: UUID
    public let transactionId: UUID?
    public var name: String
    /// The recurring amount per occurrence, in cents.
    public var amountCents: Int
    public var frequency: ExpenseFrequency
    public let createdAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case householdId = "household_id"
        case transactionId = "transaction_id"
        case name
        case amountCents = "amount_cents"
        case frequency
        case createdAt = "created_at"
    }

    public init(id: UUID, householdId: UUID, transactionId: UUID?, name: String, amountCents: Int, frequency: ExpenseFrequency, createdAt: String? = nil) {
        self.id = id
        self.householdId = householdId
        self.transactionId = transactionId
        self.name = name
        self.amountCents = amountCents
        self.frequency = frequency
        self.createdAt = createdAt
    }

    /// The expense's monthly cost, in cents — amount per
    /// occurrence × how many occurrences fit in a month.
    public var monthlyCents: Int {
        Int((Double(amountCents) * frequency.monthlyFactor).rounded())
    }

    /// The expense's weekly cost, in cents — the monthly cost
    /// spread over the year's 52 weeks (monthly × 12/52 — the
    /// 4.33 divisor read $36.95/wk for $160/mo instead of $36.92,
    /// owner Nov 26, 2026).
    public var weeklyCents: Int {
        Int((Double(monthlyCents) * 12.0 / 52.0).rounded())
    }
}

/// One row of the shared Calculator income store (build 69,
/// owner Nov 24, 2026 — "Calculator should be per household").
/// The Calculator's Expected Income is household data, not
/// per-device UserDefaults: one row per income source, in
/// `calculator_income` (`supabase/calculator-income.sql`), so
/// every member sees the same income and the same suggested
/// budget on every device. `frequency` is the raw string
/// ("weekly" / "monthly" / "quarterly" / "yearly") — the app
/// maps it to its `CalculatorFrequency`; the Kit does not know
/// that type. Mirrors `RecurringExpense` (same shape, no
/// transaction link — an income source is not a transaction).
public struct CalculatorIncomeRow: Equatable, Codable, Identifiable, Sendable {
    public let id: UUID
    public let householdId: UUID
    public var name: String
    /// The amount per occurrence, in cents.
    public var amountCents: Int
    public var frequency: String
    public let createdAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case householdId = "household_id"
        case name
        case amountCents = "amount_cents"
        case frequency
        case createdAt = "created_at"
    }

    public init(id: UUID, householdId: UUID, name: String, amountCents: Int, frequency: String, createdAt: String? = nil) {
        self.id = id
        self.householdId = householdId
        self.name = name
        self.amountCents = amountCents
        self.frequency = frequency
        self.createdAt = createdAt
    }
}

public struct MerchantAlias: Equatable, Codable {
    public let id: UUID?
    public let householdId: UUID
    public let nameA: String
    public let nameB: String
    public let confirmedBy: UUID?
    public let createdAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case householdId = "household_id"
        case nameA = "name_a"
        case nameB = "name_b"
        case confirmedBy = "confirmed_by"
        case createdAt = "created_at"
    }
}

/// One row of `merchant_separations` (merchant-separations.sql):
/// a pair of merchant spellings the owner answered "Separate" on
/// in the Possibly Same Merchant Review section. The pair is
/// never suggested again. Names are stored normalized
/// (`merchant_rule_key`) and ordered (name_a < name_b).
public struct MerchantSeparation: Equatable, Codable {
    public let householdId: UUID
    public let nameA: String
    public let nameB: String
    public let decidedAt: String?

    enum CodingKeys: String, CodingKey {
        case householdId = "household_id"
        case nameA = "name_a"
        case nameB = "name_b"
        case decidedAt = "decided_at"
    }
}

/// One row of `refund_link_dismissals` (`refund-link-dismissals.sql:20-30`).
public struct RefundLinkDismissal: Equatable, Codable {
    public let id: UUID?
    public let householdId: UUID
    public let refundId: UUID
    public let purchaseId: UUID
    public let dismissedBy: UUID?
    public let dismissedAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case householdId = "household_id"
        case refundId = "refund_id"
        case purchaseId = "purchase_id"
        case dismissedBy = "dismissed_by"
        case dismissedAt = "dismissed_at"
    }
}

/// One late charge inside a `late_charge_notices` row's
/// `late_charges` jsonb: a transaction that arrived after its
/// week first closed.
public struct LateChargeItem: Equatable, Codable, Sendable {
    public let id: UUID
    public let merchant: String
    public let amountCents: Int
    public let date: String
    public let kind: String

    enum CodingKeys: String, CodingKey {
        case id, merchant, date, kind
        case amountCents = "amount_cents"
    }
}

/// One row of `late_charge_notices` (server/late-charge-notice):
/// a transaction arrived after a week first closed and the
/// week-close recompute moved that week's totals, so the current
/// week's allowance/debt moved with it. The app shows one banner
/// per notice on Home until it is dismissed — or 7 days pass
/// (Dec 7, 2026, owner: auto-expiry, client-side). Visibility
/// only — the accounting is unchanged; the notice just says what
/// arrived, where it landed, and how the numbers moved.
public struct LateChargeNotice: Equatable, Codable {
    public let id: UUID
    public let householdId: UUID
    public let weekStart: String
    public let oldOutgoingDebtCents: Int
    public let newOutgoingDebtCents: Int
    public let oldSurplusCents: Int
    public let newSurplusCents: Int
    public let debtPaymentBeforeCents: Int
    public let debtPaymentAfterCents: Int
    public let lateCharges: [LateChargeItem]
    public let createdAt: String?
    public let dismissedAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case householdId = "household_id"
        case weekStart = "week_start"
        case oldOutgoingDebtCents = "old_outgoing_debt_cents"
        case newOutgoingDebtCents = "new_outgoing_debt_cents"
        case oldSurplusCents = "old_surplus_cents"
        case newSurplusCents = "new_surplus_cents"
        case debtPaymentBeforeCents = "debt_payment_before_cents"
        case debtPaymentAfterCents = "debt_payment_after_cents"
        case lateCharges = "late_charges"
        case createdAt = "created_at"
        case dismissedAt = "dismissed_at"
    }

    /// How much the week's overspend (outgoing debt) moved.
    public var debtDeltaCents: Int { newOutgoingDebtCents - oldOutgoingDebtCents }

    /// How much this week's allowance moved: the debt payment is
    /// the only part of Available that changes when the debt
    /// changes (compute-week: available = (B − debtPayment) + T
    /// − C, then minus set-aside), so the allowance fell by
    /// (payment_after − payment_before).
    public var allowanceDeltaCents: Int { debtPaymentBeforeCents - debtPaymentAfterCents }

    /// This week's allowance BEFORE the late charge, from the
    /// current (after) figure.
    public func availableBefore(currentAvailableCents: Int) -> Int {
        currentAvailableCents - allowanceDeltaCents
    }

    /// The first late charge — the banner links to it.
    public var firstCharge: LateChargeItem? { lateCharges.first }

    /// Auto-expiry (Dec 7, 2026 — owner): a banner that is never
    /// tapped or dismissed disappears on its own after 7 days, so
    /// a stale notice does not sit on Home forever. Client-side
    /// only (no server change): Home hides notices older than 7
    /// days. An unparseable or missing createdAt never expires
    /// (fail-open — the banner stays rather than vanishing on a
    /// date-format surprise).
    public var isExpired: Bool {
        guard let createdAt else { return false }
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let created = formatter.date(from: createdAt)
            ?? ISO8601DateFormatter().date(from: createdAt) else { return false }
        return Date().timeIntervalSince(created) > 7 * 24 * 60 * 60
    }

    /// Banner title: what arrived. One charge names it; several
    /// count them.
    public var bannerTitle: String {
        if lateCharges.count == 1, let charge = lateCharges.first {
            let name = charge.merchant.isEmpty ? "A charge" : charge.merchant.uppercased()
            return "\(name) \(MoneyFormat.formatCents(charge.amountCents)) arrived late"
        }
        if lateCharges.count > 1 {
            return "\(lateCharges.count) charges arrived late"
        }
        return "A charge arrived late"
    }

    /// Banner detail: where it landed and how the numbers moved.
    /// The allowance part is omitted when the debt payment did
    /// not change (the allowance did not move, e.g. the debt
    /// rule is off) — "$325.00 → $325.00" would be noise — and
    /// when the current week's Available is not loaded yet.
    public func bannerDetail(currentAvailableCents: Int?) -> String {
        var parts = ["Week of \(MoneyFormat.fmtLong(weekStart))"]
        parts.append("Past overspend \(MoneyFormat.formatCents(oldOutgoingDebtCents)) → \(MoneyFormat.formatCents(newOutgoingDebtCents))")
        if let current = currentAvailableCents, allowanceDeltaCents != 0 {
            parts.append("Allowance \(MoneyFormat.formatCents(availableBefore(currentAvailableCents: current))) → \(MoneyFormat.formatCents(current))")
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Automatic money movement notices (owner, Dec 15, 2026)

/// The automatic money events that must never happen silently
/// (owner, Dec 15, 2026): surplus release/move, shortfall cover,
/// weekly debt payment, weekly set-aside, fund return applied, and
/// a late adjustment. Raw values match the server CHECK in
/// `supabase/money-move-notices-dec15.sql` exactly.
public enum MoneyMoveKind: String, Codable, CaseIterable, Sendable {
    case surplus
    case shortfallCover = "shortfall_cover"
    case debtPayment = "debt_payment"
    case setAside = "set_aside"
    case fundReturn = "fund_return"
    case lateAdjustment = "late_adjustment"

    /// Plain title for the popup row.
    public var title: String {
        switch self {
        case .surplus: return "Leftover moved"
        case .shortfallCover: return "Shortfall covered"
        case .debtPayment: return "Debt payment taken"
        case .setAside: return "Set aside"
        case .fundReturn: return "Returned to Spending"
        case .lateAdjustment: return "Late charge posted"
        }
    }

    /// Sort order inside a week's popup: the week-start moves
    /// first, then the close/release moves, then late arrivals.
    public var sortOrder: Int {
        switch self {
        case .setAside: return 0
        case .debtPayment: return 1
        case .fundReturn: return 2
        case .shortfallCover: return 3
        case .surplus: return 4
        case .lateAdjustment: return 5
        }
    }
}

/// Where a popup action lands — the existing rule setting that
/// controls future occurrences of that move, so "change / edit /
/// stop future" is the real control, never a dead end.
public enum MoneyMoveAction: String, Equatable, Sendable {
    /// Debt card: the Debt Repayment Rule editor.
    case debtRule
    /// Debt card: "Leftover at week close" destination row.
    case surplusDestination
    /// Extra Spending card: the weekly set-aside editor (amount
    /// and on/off — off stops future set-asides).
    case setAside
    /// Extra Spending card itself.
    case extraSpending
    /// The late charge's transaction.
    case lateCharge

    public var buttonTitle: String { buttonTitle(fundNames: [:]) }

    public func buttonTitle(fundNames: [String: String]) -> String {
        switch self {
        case .debtRule: return "\(fundNames["debt"] ?? "Overspent (Past)") Rule"
        case .surplusDestination: return "Change Leftover"
        case .setAside: return "Set-Aside Setting"
        case .extraSpending: return fundNames["fund"] ?? "Extra Spending"
        case .lateCharge: return "View Charge"
        }
    }
}

/// The `detail` jsonb on a money-move notice: only the fields the
/// kind carries; everything optional so an older/newer server row
/// still decodes.
public struct MoneyMoveDetail: Equatable, Codable, Sendable {
    public let destination: String?
    public let destinationFundId: UUID?
    public let surplusCents: Int?
    public let shortfallCents: Int?
    public let fellBack: Bool?
    public let fallbackReason: String?
    public let oldOutgoingDebtCents: Int?
    public let newOutgoingDebtCents: Int?
    public let lateCharges: [LateChargeItem]?

    enum CodingKeys: String, CodingKey {
        case destination
        case destinationFundId = "destination_fund_id"
        case surplusCents = "surplus_cents"
        case shortfallCents = "shortfall_cents"
        case fellBack = "fell_back"
        case fallbackReason = "fallback_reason"
        case oldOutgoingDebtCents = "old_outgoing_debt_cents"
        case newOutgoingDebtCents = "new_outgoing_debt_cents"
        case lateCharges = "late_charges"
    }

    public init(
        destination: String? = nil, destinationFundId: UUID? = nil,
        surplusCents: Int? = nil, shortfallCents: Int? = nil,
        fellBack: Bool? = nil, fallbackReason: String? = nil,
        oldOutgoingDebtCents: Int? = nil, newOutgoingDebtCents: Int? = nil,
        lateCharges: [LateChargeItem]? = nil
    ) {
        self.destination = destination
        self.destinationFundId = destinationFundId
        self.surplusCents = surplusCents
        self.shortfallCents = shortfallCents
        self.fellBack = fellBack
        self.fallbackReason = fallbackReason
        self.oldOutgoingDebtCents = oldOutgoingDebtCents
        self.newOutgoingDebtCents = newOutgoingDebtCents
        self.lateCharges = lateCharges
    }
}

/// One row of `money_move_notices` (owner, Dec 15, 2026 — no
/// silent automatic money moves). Derived server-side from the
/// authoritative source rows by `sync_money_move_notices`;
/// idempotent on (household, event_key), $0 never recorded,
/// dismissal persisted and never resurrecting. Visibility only —
/// the accounting is unchanged.
public struct MoneyMoveNotice: Equatable, Codable, Identifiable, Sendable {
    public let id: UUID
    public let householdId: UUID
    public let eventKey: String
    public let kind: MoneyMoveKind
    public let weekStart: String
    public let amountCents: Int
    public let fromName: String
    public let toName: String
    public let detail: MoneyMoveDetail?
    public let sourceId: UUID?
    public let createdAt: String?
    public let dismissedAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case householdId = "household_id"
        case eventKey = "event_key"
        case kind
        case weekStart = "week_start"
        case amountCents = "amount_cents"
        case fromName = "from_name"
        case toName = "to_name"
        case detail
        case sourceId = "source_id"
        case createdAt = "created_at"
        case dismissedAt = "dismissed_at"
    }

    public init(
        id: UUID, householdId: UUID, eventKey: String, kind: MoneyMoveKind,
        weekStart: String, amountCents: Int, fromName: String, toName: String,
        detail: MoneyMoveDetail? = nil, sourceId: UUID? = nil,
        createdAt: String? = nil, dismissedAt: String? = nil
    ) {
        self.id = id
        self.householdId = householdId
        self.eventKey = eventKey
        self.kind = kind
        self.weekStart = weekStart
        self.amountCents = amountCents
        self.fromName = fromName
        self.toName = toName
        self.detail = detail
        self.sourceId = sourceId
        self.createdAt = createdAt
        self.dismissedAt = dismissedAt
    }

    /// The popup sentence: what happened, the amount, from → to.
    /// The week is the popup's heading, so it is not repeated per
    /// row. A surplus fallback says why, like the old banner did.
    public var sentence: String {
        let amount = MoneyFormat.formatCents(amountCents)
        switch kind {
        case .surplus:
            var text = "\(amount) leftover went to \(toName)."
            if detail?.fellBack == true, detail?.fallbackReason == "no_debt" {
                text += " There was no debt left to pay."
            } else if detail?.fellBack == true, detail?.fallbackReason == "fund_gone" {
                text += " That fund is gone, so it went to Extra Spending instead."
            }
            return text
        case .shortfallCover:
            return "\(amount) leftover covered the Extra Spending shortfall."
        case .debtPayment:
            return "\(amount) was taken from your weekly allowance to pay debt."
        case .setAside:
            return "\(amount) was set aside from your weekly allowance to Extra Spending."
        case .fundReturn:
            return "\(amount) came back from Extra Spending to Spending."
        case .lateAdjustment:
            if let charges = detail?.lateCharges, charges.count == 1, let charge = charges.first {
                let name = charge.merchant.isEmpty ? "A charge" : charge.merchant.uppercased()
                var text = "\(name) \(amount) arrived late and was posted to this week."
                if let old = detail?.oldOutgoingDebtCents, let new = detail?.newOutgoingDebtCents, old != new {
                    text += " Past overspend \(MoneyFormat.formatCents(old)) → \(MoneyFormat.formatCents(new))."
                }
                return text
            }
            return "\(amount) in late charges was posted to this week."
        }
    }

    /// The rule setting that controls future occurrences, if any.
    public var action: MoneyMoveAction {
        switch kind {
        case .surplus, .shortfallCover: return .surplusDestination
        case .debtPayment: return .debtRule
        case .setAside: return .setAside
        case .fundReturn: return .extraSpending
        case .lateAdjustment: return .lateCharge
        }
    }

    /// The first late charge's transaction id (late kind only).
    public var firstLateChargeId: UUID? { detail?.lateCharges?.first?.id }
}

/// One week's automatic moves, grouped (owner, Dec 15, 2026):
/// routine weekly moves (set-aside, debt payment) happen every
/// week, so Home shows ONE banner per week and the popup lists
/// every move — whenever it happens, without spamming a banner
/// per move. Newest week first; dismissing a group dismisses
/// every notice in it, and the next week (if any) shows next.
public struct MoneyMoveGroup: Equatable, Identifiable, Sendable {
    public let weekStart: String
    public let notices: [MoneyMoveNotice]

    public var id: String { weekStart }

    public init(weekStart: String, notices: [MoneyMoveNotice]) {
        self.weekStart = weekStart
        self.notices = notices
    }

    /// Group undismissed, non-$0 notices by week, newest week
    /// first, moves in `MoneyMoveKind.sortOrder` inside a week.
    /// Dismissed and $0 rows never group — dismissal is respected
    /// and $0 moves are never noticed, even if a stray row exists.
    public static func groups(from notices: [MoneyMoveNotice]) -> [MoneyMoveGroup] {
        let visible = notices.filter { $0.dismissedAt == nil && $0.amountCents != 0 }
        let byWeek = Dictionary(grouping: visible, by: \.weekStart)
        return byWeek.keys.sorted(by: >).map { week in
            MoneyMoveGroup(
                weekStart: week,
                notices: (byWeek[week] ?? []).sorted {
                    ($0.kind.sortOrder, $0.eventKey) < ($1.kind.sortOrder, $1.eventKey)
                })
        }
    }

    /// Banner title: one move names itself; several say so.
    public var bannerTitle: String {
        if notices.count == 1, let only = notices.first {
            return only.sentence
        }
        return "Money moved automatically"
    }

    /// Banner detail: the week, and how many moves (or the single
    /// move's week).
    public var bannerDetail: String {
        let week = "Week of \(MoneyFormat.fmtLong(weekStart))"
        if notices.count == 1 { return week }
        return "\(notices.count) moves · \(week) · Tap to see them"
    }

    /// Popup heading.
    public var popupTitle: String {
        "Week of \(MoneyFormat.fmtLong(weekStart))"
    }

    /// The distinct rule actions for this group, in move order —
    /// one button per setting, never duplicates.
    public var actions: [MoneyMoveAction] {
        var seen: [MoneyMoveAction] = []
        for notice in notices where !seen.contains(notice.action) {
            seen.append(notice.action)
        }
        return seen
    }
}

/// One row of `restoration_entries` (`restoration-snapshots.sql:76-90`):
/// one per refund event that restored a locked week.
public struct RestorationEntry: Equatable, Codable {
    public let id: UUID?
    public let householdId: UUID
    public let weekStart: String
    public let purchaseTransactionId: UUID?
    public let refundTransactionId: UUID
    public let restoredSurplusCents: Int
    public let debtReductionCents: Int
    public let fundCreditCents: Int
    public let createdAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case householdId = "household_id"
        case weekStart = "week_start"
        case purchaseTransactionId = "purchase_transaction_id"
        case refundTransactionId = "refund_transaction_id"
        case restoredSurplusCents = "restored_surplus_cents"
        case debtReductionCents = "debt_reduction_cents"
        case fundCreditCents = "fund_credit_cents"
        case createdAt = "created_at"
    }
}

/// One row of `held_refunds` (`restoration-snapshots.sql:92-107`):
/// the excess of a refund over its purchase, held until an admin
/// resolves it. `status` is pending / resolved.
public struct HeldRefund: Equatable, Codable, Identifiable {
    public let id: UUID
    public let householdId: UUID
    public let refundTransactionId: UUID
    public let purchaseTransactionId: UUID?
    public let heldCents: Int
    public let status: String
    public let resolutionNote: String?
    public let createdAt: String?
    public let resolvedAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case householdId = "household_id"
        case refundTransactionId = "refund_transaction_id"
        case purchaseTransactionId = "purchase_transaction_id"
        case heldCents = "held_cents"
        case status
        case resolutionNote = "resolution_note"
        case createdAt = "created_at"
        case resolvedAt = "resolved_at"
    }
}

/// The action for `resolve_held_refund` (`merged-audit-held-release-atomic.sql`).
public enum HeldRefundAction: String, Equatable, Codable {
    /// Release the held amount (the live UI's only path, live.js:1855).
    case release
    case resolve
    case writeOff = "write_off"
}

/// The action for `resolve_duplicate_candidate`
/// (`dedupe-review-queue.sql:93-96`).
public enum DuplicateResolutionAction: String, Equatable, Codable {
    case merge
    case separate
}

// MARK: - Bank & email connections

/// One row of the `plaid_items_public` view (`03-plaid-vault.sql`).
/// The view exposes exactly these columns — no token, no cursor.
/// `status` is active / disconnected.
public struct PlaidItemPublic: Equatable, Codable, Identifiable {
    public let id: UUID
    public let householdId: UUID
    public let plaidItemId: String
    public let institutionName: String?
    public let institutionId: String?
    public let status: String
    public let lastSyncAt: String?
    public let createdAt: String

    public var isActive: Bool { status == "active" }

    enum CodingKeys: String, CodingKey {
        case id
        case householdId = "household_id"
        case plaidItemId = "plaid_item_id"
        case institutionName = "institution_name"
        case institutionId = "institution_id"
        case status
        case lastSyncAt = "last_sync_at"
        case createdAt = "created_at"
    }
}

/// One row of `plaid_accounts` (`plaid-accounts.sql:9-21`).
/// Accounts with `disconnectedAt` set are not rendered (live.js:1426-1428).
public struct PlaidAccount: Equatable, Codable, Identifiable {
    public let id: UUID
    public let householdId: UUID
    public let plaidItemId: String
    public let plaidAccountId: String
    public let name: String?
    public let mask: String?
    public let type: String?
    public let subtype: String?
    public let disconnectedAt: String?
    public let createdAt: String?
    public let updatedAt: String?

    public var isDisconnected: Bool { disconnectedAt != nil }

    /// Plain-language type, DISPLAY ONLY (live.js:199-213): Plaid's
    /// raw type/subtype strings are never rendered verbatim.
    public var plainType: String {
        switch (type?.lowercased() ?? "", subtype?.lowercased() ?? "") {
        case ("credit", _): return "Credit card"
        case ("depository", "checking"): return "Checking"
        case ("depository", "savings"): return "Savings"
        case ("depository", _): return "Bank account"
        case ("loan", _): return "Loan"
        case ("investment", _): return "Investment"
        default: return ""
        }
    }

    enum CodingKeys: String, CodingKey {
        case id
        case householdId = "household_id"
        case plaidItemId = "plaid_item_id"
        case plaidAccountId = "plaid_account_id"
        case name, mask, type, subtype
        case disconnectedAt = "disconnected_at"
        case createdAt = "created_at"
        case updatedAt = "updated_at"
    }
}

/// One row of `account_nicknames` (`r3-account-nicknames.sql:14-21`).
public struct AccountNickname: Equatable, Codable {
    public let id: UUID?
    public let householdId: UUID
    public let plaidItemId: String
    public let plaidAccountId: String
    public let cardSuffix: String?
    public let nickname: String?

    enum CodingKeys: String, CodingKey {
        case id
        case householdId = "household_id"
        case plaidItemId = "plaid_item_id"
        case plaidAccountId = "plaid_account_id"
        case cardSuffix = "card_suffix"
        case nickname
    }
}

/// One row of the `email_connections_public` view
/// (`gmail-oauth.sql` + `gmail-connected-at.sql`): status only, no
/// token. `connectedAt` is the grant clock — Testing-mode Google
/// refresh tokens expire ~7 days after the grant.
public struct EmailConnectionPublic: Equatable, Codable, Identifiable {
    public let id: UUID
    public let householdId: UUID
    public let provider: String
    public let emailAddress: String
    public let status: String
    public let lastPollAt: String?
    public let lastError: String?
    public let createdAt: String
    public let connectedAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case householdId = "household_id"
        case provider
        case emailAddress = "email_address"
        case status
        case lastPollAt = "last_poll_at"
        case lastError = "last_error"
        case createdAt = "created_at"
        case connectedAt = "connected_at"
    }
}

// MARK: - Audit & webhooks

/// One row of `audit_log` (append-only; live.js:2241-2247).
public struct AuditLogEntry: Equatable, Codable, Identifiable {
    public let id: UUID
    public let householdId: UUID
    public let actor: UUID?
    public let actorName: String
    public let action: String
    public let detail: String
    public let createdAt: String

    enum CodingKeys: String, CodingKey {
        case id
        case householdId = "household_id"
        case actor
        case actorName = "actor_name"
        case action, detail
        case createdAt = "created_at"
    }

    /// Exactly the columns this model decodes (see
    /// `Transaction.selectColumns` — no `*` reads).
    public static let selectColumns =
        "id,household_id,actor,actor_name,action,detail,created_at"
}

/// A new audit row to append (live.js:396-401). The insert goes
/// through RLS; a blocked insert must not fail the action it logs.
public struct AuditLogInsert: Equatable, Codable {
    public let householdId: UUID
    public let actor: UUID?
    public let actorName: String
    public let action: String
    public let detail: String

    /// Public memberwise init (compile-fixes, Nov 9, 2026): the
    /// compiler-synthesized memberwise init of a public struct is
    /// internal, so the app target could only see the Decodable
    /// `init(from:)` and every `AuditLogInsert(...)` call site
    /// failed. This explicit public init restores construction
    /// from the app.
    public init(householdId: UUID, actor: UUID?, actorName: String, action: String, detail: String) {
        self.householdId = householdId
        self.actor = actor
        self.actorName = actorName
        self.action = action
        self.detail = detail
    }

    enum CodingKeys: String, CodingKey {
        case householdId = "household_id"
        case actor
        case actorName = "actor_name"
        case action, detail
    }
}

/// One row of `webhook_events` (`webhook-events.sql`). The client
/// only READS unprocessed rows to decide whether an auto-sync is due
/// (live.js:3010-3013); only the plaid-webhook function writes.
public struct WebhookEvent: Equatable, Codable, Identifiable {
    public let id: UUID
    public let plaidItemId: String?
    public let webhookCode: String
    public let dedupeHash: String?
    public let processed: Bool
    public let householdId: UUID?
    public let createdAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case plaidItemId = "plaid_item_id"
        case webhookCode = "webhook_code"
        case dedupeHash = "dedupe_hash"
        case processed
        case householdId = "household_id"
        case createdAt = "created_at"
    }
}

// MARK: - Allowance overrides & temp increases

/// One row of `weekly_allowance_overrides`
/// (`weekly-allowance-override.sql:51-60`). The Temporary Increase box
/// writes one row per week (1–4 weeks) via
/// `set_weekly_allowance_override` — never `add_temp_increase`
/// (live.js:4555-4560). A row replaces base + temp with B = override,
/// T = 0 for that week; a stored close snapshot still wins.
public struct WeeklyAllowanceOverride: Equatable, Codable {
    public let id: UUID?
    public let householdId: UUID
    public let weekStart: String
    public let allowanceCents: Int
    public let createdBy: UUID?
    public let createdAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case householdId = "household_id"
        case weekStart = "week_start"
        case allowanceCents = "allowance_cents"
        case createdBy = "created_by"
        case createdAt = "created_at"
    }
}

/// One row of `temp_increases` (`live-temp-increases.sql:12-21`).
/// Read by compute-week server-side. The client never writes this
/// table directly (`add_temp_increase` is revoked live — see RPCs.swift).
public struct TempIncrease: Equatable, Codable {
    public let id: UUID?
    public let householdId: UUID
    public let weekStart: String
    public let amountCents: Int
    public let note: String
    public let createdBy: UUID?
    public let createdAt: String?

    enum CodingKeys: String, CodingKey {
        case id
        case householdId = "household_id"
        case weekStart = "week_start"
        case amountCents = "amount_cents"
        case note
        case createdBy = "created_by"
        case createdAt = "created_at"
    }
}
