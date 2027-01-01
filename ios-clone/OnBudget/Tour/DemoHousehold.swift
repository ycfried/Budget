// STAGE — Walkthrough demo household (owner, Dec 17, 2026).
//
// The walkthrough used to run on the user's own account, so any
// element their household happened not to have — a banner, a
// duplicate, an unlinked refund, an event fund, debt — was
// missing from their screen and the step pointed at nothing.
// The tour now runs in a LOCAL demo household: a seeded,
// read-only dataset served by a stub HTTP transport, so every
// step spotlights a real rendered element on every phone.
//
// How it works: `DemoTransport` answers the same PostgREST /
// RPC / Edge Function requests the real client makes, from
// in-memory seed rows for one fixed demo household UUID. It
// never opens a socket — there is no code path from here to
// the network — so a mutation tapped in demo (the tour overlay
// blocks taps anyway) is a local no-op success and can never
// touch the real account. Reads honor the query's filters,
// order, limit and offset, so each screen's own queries return
// exactly the rows they ask for, the way the server would.
//
// Dates are relative to today (America/New_York, Sunday week
// start — the app's week), so the demo always shows a current
// week with charges, a refund that needs a home, last week's
// money-move banner, and so on, whenever it is opened.
//
// Numbers reconcile the way the real ones do: $400 allowance,
// $50 weekly set-aside to Extra Spending, $25 debt payment,
// $161.09 of charges with a $42 unlinked refund applied, so
// $205.91 is left to spend. Tzedaka: two $2,400 paychecks at
// 10% set aside $480; $145 given ($120 on card + $25 cash),
// $60 pending, $275 available.

import Foundation
import OnBudgetKit

/// Fixed identities for the demo household. Fixed (not random)
/// so caches keyed by household id stay one small demo entry,
/// and so tests can assert demo data never mixes with real.
public enum DemoSeed {
    public static let householdId = UUID(uuidString: "DE000000-0000-4000-8000-000000000001")!
    public static let userId = UUID(uuidString: "DE000000-0000-4000-8000-000000000002")!
    public static let spouseId = UUID(uuidString: "DE000000-0000-4000-8000-000000000003")!
    public static let householdName = "Demo Household"
    /// The demo fund display names (owner, Dec 17, 2026): the
    /// walkthrough says Tzedaka / Extra Spending / Overspent
    /// (Past), so the demo household carries those exact names
    /// as its stored fund names — every card, button, set-aside
    /// line and money-move destination that reads
    /// `appState.fundNames` then matches the tour wording,
    /// instead of falling back to Charity / Extra Fund / Debt.
    public static let fundNames: [String: String] = [
        "charity": "Tzedaka",
        "fund": "Extra Spending",
        "debt": "Overspent (Past)",
    ]
    public static let userName = "Demo User"
    public static let userEmail = "demo@example.com"

    static func id(_ n: Int) -> String {
        String(format: "DE000000-0000-4000-8000-%012d", n)
    }

    /// Sunday of the current week (America/New_York), as a date
    /// at NY midnight — the app's week start.
    static func currentWeekStart(now: Date = Date()) -> Date {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let today = calendar.startOfDay(for: now)
        let weekday = calendar.component(.weekday, from: today) // 1 = Sunday
        return calendar.date(byAdding: .day, value: -(weekday - 1), to: today)!
    }

    static func dayString(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.timeZone = TimeZone(identifier: "America/New_York")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}

/// The seeded demo dataset: table name → rows, plus the canned
/// compute-week payload. Built fresh on each demo entry so the
/// dates are always relative to today.
public struct DemoDataset {
    public let tables: [String: [[String: Any]]]
    public let weekResult: [String: Any]

    public init(now: Date = Date()) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York")!
        let today = calendar.startOfDay(for: now)
        let weekStart = DemoSeed.currentWeekStart(now: now)
        func day(_ offsetFromWeekStart: Int) -> String {
            // This-week rows never land in the future: a charge
            // dated after today would look wrong on Home.
            let date = calendar.date(byAdding: .day, value: offsetFromWeekStart, to: weekStart)!
            return DemoSeed.dayString(min(date, today))
        }
        func daysAgo(_ n: Int) -> String {
            DemoSeed.dayString(calendar.date(byAdding: .day, value: -n, to: today)!)
        }
        func weeksAgo(_ n: Int) -> String {
            DemoSeed.dayString(calendar.date(byAdding: .day, value: -7 * n, to: weekStart)!)
        }
        func stamp(_ dateString: String) -> String { "\(dateString)T12:00:00Z" }
        /// A timestamp minutes before `now` (owner, Dec 17,
        /// 2026): bank/email sync stamps must be RELATIVE to
        /// when the demo is opened. The old seed stamped today
        /// at 12:00Z (7am EST), so by late morning the demo
        /// showed "Bank sync is stale — over 3 hours ago".
        /// Ten minutes ago reads as a fresh sync at any hour.
        func minutesAgo(_ minutes: Int) -> String {
            ISO8601DateFormatter().string(
                from: now.addingTimeInterval(-Double(minutes) * 60))
        }

        let hh = DemoSeed.householdId.uuidString
        let me = DemoSeed.userId.uuidString
        let spouse = DemoSeed.spouseId.uuidString
        let thisWeek = DemoSeed.dayString(weekStart)
        let lastWeek = weeksAgo(1)

        // MARK: Transactions
        // Sign convention matches the server: charges positive,
        // money in (income, refunds) negative.
        func txn(
            _ n: Int, date: String, merchant: String, amount: Int,
            kind: String = "charge", state: String = "verified",
            source: String = "plaid", suffix: String = "1005",
            originalPurchaseId: String? = nil, eventFundId: String? = nil,
            fundAllocation: Int = 0, excluded: Bool = false
        ) -> [String: Any] {
            // Recognized merchants only (owner, Dec 17, 2026):
            // each demo row carries its real curated logo
            // domain, so no demo screen shows a generic
            // monogram while a favicon lookup catches up.
            let logoDomains = [
                "WHOLE FOODS MARKET": "wholefoodsmarket.com",
                "STARBUCKS": "starbucks.com",
                "CVS PHARMACY": "cvs.com",
                "BARNES & NOBLE": "barnesandnoble.com",
                "AMAZON": "amazon.com",
                "ADP PAYROLL": "adp.com",
                "CHABAD": "chabad.org",
                "UNITED WAY": "unitedway.org",
                "TARGET": "target.com",
                "DELTA AIR LINES": "delta.com",
                "THE HOME DEPOT": "homedepot.com",
                "GREYSTAR": "greystar.com",
                "SHELL": "shell.com",
                "CHIPOTLE": "chipotle.com",
            ]
            let logoURL: Any = logoDomains[merchant].map {
                "https://www.google.com/s2/favicons?sz=128&domain=\($0)"
            } ?? NSNull()
            return [
                "id": DemoSeed.id(n), "household_id": hh, "date": date,
                "merchant": merchant, "amount_cents": amount,
                "card_suffix": suffix, "source": source, "state": state,
                "kind": kind, "fund_allocation_cents": fundAllocation,
                "excluded": excluded, "exclude_reason": "", "late": false,
                "external_id": NSNull(), "dedupe_hash": "demo-\(n)",
                "original_purchase_id": originalPurchaseId ?? NSNull(),
                "event_fund_id": eventFundId ?? NSNull(),
                "pre_exclusion_state": NSNull(),
                "plaid_pending_transaction_id": NSNull(),
                "plaid_transaction_id": "demo-plaid-\(n)",
                "p2p_method": NSNull(), "logo_url": logoURL,
                "created_at": stamp(date),
            ]
        }

        let eventFundId = DemoSeed.id(300)
        let savingsFundId = DemoSeed.id(301)
        let previousFundId = DemoSeed.id(302)

        let transactions: [[String: Any]] = [
            // This week: the charges behind the Spending number.
            txn(101, date: day(1), merchant: "WHOLE FOODS MARKET", amount: 8240),
            txn(102, date: day(2), merchant: "STARBUCKS", amount: 1850),
            txn(103, date: day(3), merchant: "CVS PHARMACY", amount: 3420),
            txn(104, date: day(4), merchant: "BARNES & NOBLE", amount: 2599),
            // The unlinked refund: Home banner + Review card.
            txn(105, date: day(4), merchant: "AMAZON", amount: -4200, kind: "refund"),
            // A pending charge, so Pending shows in the list.
            txn(106, date: day(5), merchant: "WHOLE FOODS MARKET", amount: 2315, state: "provisional"),
            // Paychecks (income sets aside Tzedaka automatically).
            txn(107, date: daysAgo(6), merchant: "ADP PAYROLL", amount: -240000, kind: "income", suffix: "2001"),
            txn(108, date: daysAgo(20), merchant: "ADP PAYROLL", amount: -240000, kind: "income", suffix: "2001"),
            // Tzedaka gifts: one posted, one pending.
            txn(109, date: daysAgo(3), merchant: "CHABAD", amount: 12000, kind: "charity"),
            txn(110, date: day(2), merchant: "UNITED WAY", amount: 6000, kind: "charity", state: "provisional"),
            // The possible duplicate pair Review asks about.
            txn(111, date: daysAgo(2), merchant: "TARGET", amount: 4599),
            txn(112, date: daysAgo(2), merchant: "TARGET", amount: 4599),
            // A linked refund (Decided → Refunds shows the pair).
            txn(113, date: daysAgo(9), merchant: "AMAZON", amount: 8640),
            txn(114, date: daysAgo(5), merchant: "AMAZON", amount: -3000, kind: "refund", originalPurchaseId: DemoSeed.id(113)),
            // An event-fund purchase (counts against the fund).
            txn(115, date: day(2), merchant: "DELTA AIR LINES", amount: 21000, kind: "fund_charge", eventFundId: eventFundId),
            // An Extra Spending purchase (does not count this week).
            txn(116, date: daysAgo(8), merchant: "THE HOME DEPOT", amount: 7500, kind: "fund_charge", eventFundId: savingsFundId),
            // A recurring expense (rent — disconnected from the week).
            txn(117, date: daysAgo(4), merchant: "GREYSTAR", amount: 150000, kind: "expense", suffix: "2001"),
            // Older everyday rows so search / filters / Load More
            // have something to find.
            txn(118, date: daysAgo(10), merchant: "WHOLE FOODS MARKET", amount: 9130),
            txn(119, date: daysAgo(12), merchant: "SHELL", amount: 4000),
            txn(120, date: daysAgo(13), merchant: "STARBUCKS", amount: 1275),
            txn(121, date: daysAgo(15), merchant: "CVS PHARMACY", amount: 1890),
            txn(122, date: daysAgo(17), merchant: "BARNES & NOBLE", amount: 3200),
            txn(123, date: daysAgo(19), merchant: "WHOLE FOODS MARKET", amount: 7645),
            txn(124, date: daysAgo(24), merchant: "TARGET", amount: 5210),
            txn(125, date: daysAgo(27), merchant: "SHELL", amount: 3850),
            // One excluded row, marked Excluded in the list.
            txn(126, date: daysAgo(11), merchant: "CHIPOTLE", amount: 2400, excluded: true),
        ]

        // MARK: Tables
        var tables: [String: [[String: Any]]] = [:]

        tables["households"] = [[
            "id": hh, "name": DemoSeed.householdName,
            "base_allowance_cents": 40000, "allowance_set_at": stamp(daysAgo(30)),
            "fund_shortfall_cents": 0, "auto_sync_enabled": true,
            "created_at": stamp(daysAgo(60)), "owner_id": me,
            "invite_code": "DEMO42",
            "fund_names": DemoSeed.fundNames, "fund_icons": [String: String](),
            "fund_prominence": [String: String](), "fund_hidden": [String: Bool](),
            "weekly_set_aside_cents": 5000, "weekly_set_aside_mode": "on",
            "surplus_destination": "debt", "surplus_destination_fund_id": NSNull(),
            "large_purchase_threshold_cents": 20000,
        ]]
        tables["household_members"] = [
            ["household_id": hh, "user_id": me, "role": "admin",
             "display_name": DemoSeed.userName, "created_at": stamp(daysAgo(60))],
            ["household_id": hh, "user_id": spouse, "role": "member",
             "display_name": "Demo Spouse", "created_at": stamp(daysAgo(59))],
        ]
        tables["transactions"] = transactions
        tables["charity_settings"] = [[
            "household_id": hh, "default_rate_bp": 1000,
            "updated_at": stamp(daysAgo(30)),
        ]]
        tables["charity_income"] = [
            ["id": DemoSeed.id(201), "household_id": hh,
             "source_label": "Paycheck", "amount_cents": 240000,
             "income_date": daysAgo(6), "rate_bp": 1000, "status": "active",
             "replaces_id": NSNull(), "note": "", "created_by": me,
             "created_at": stamp(daysAgo(6)), "transaction_id": DemoSeed.id(107)],
            ["id": DemoSeed.id(202), "household_id": hh,
             "source_label": "Paycheck", "amount_cents": 240000,
             "income_date": daysAgo(20), "rate_bp": 1000, "status": "active",
             "replaces_id": NSNull(), "note": "", "created_by": me,
             "created_at": stamp(daysAgo(20)), "transaction_id": DemoSeed.id(108)],
        ]
        tables["charity_cash_gifts"] = [[
            "id": DemoSeed.id(203), "household_id": hh, "amount_cents": 2500,
            "gift_date": daysAgo(7), "note": "Cash donation", "status": "active",
            "created_by": me, "created_at": stamp(daysAgo(7)),
        ]]
        tables["debt_settings"] = [[
            "household_id": hh, "mode": "fixed",
            "percent_bp": 2500, "fixed_cents": 2500,
        ]]
        tables["debt_payments"] = [[
            "id": DemoSeed.id(210), "household_id": hh, "amount_cents": 2500,
            "source": "allowance", "week_start": thisWeek,
            "note": "Weekly Overspent (Past) payment", "created_at": stamp(thisWeek),
        ]]
        tables["debt_adjustments"] = [[
            "id": DemoSeed.id(211), "household_id": hh, "amount_cents": 18000,
            "balance_after_cents": 18000, "kind": "set",
            "week_start": weeksAgo(3), "note": "Carried from an overspent week",
            "created_at": stamp(weeksAgo(3)),
        ]]
        tables["week_closes"] = [
            ["id": DemoSeed.id(220), "household_id": hh, "week_start": lastWeek,
             "surplus_cents": 3000, "outgoing_debt_cents": 18000,
             "outgoing_credit_cents": 0, "base_allowance_cents": 40000,
             "temp_increase_cents": 0, "late_adjustment_cents": 0,
             "debt_payment_cents": 2500, "created_at": stamp(thisWeek)],
            ["id": DemoSeed.id(221), "household_id": hh, "week_start": weeksAgo(2),
             "surplus_cents": 0, "outgoing_debt_cents": 20500,
             "outgoing_credit_cents": 0, "base_allowance_cents": 40000,
             "temp_increase_cents": 0, "late_adjustment_cents": 0,
             "debt_payment_cents": 2500, "created_at": stamp(lastWeek)],
            ["id": DemoSeed.id(222), "household_id": hh, "week_start": weeksAgo(3),
             "surplus_cents": 0, "outgoing_debt_cents": 23000,
             "outgoing_credit_cents": 0, "base_allowance_cents": 40000,
             "temp_increase_cents": 0, "late_adjustment_cents": 0,
             "debt_payment_cents": 2500, "created_at": stamp(weeksAgo(2))],
        ]
        // Extra Spending: set-asides in, one purchase out.
        // Balance = 5000 + 5000 + 10000 − 7500 = $125.
        tables["fund_ledger"] = [
            ["id": DemoSeed.id(230), "household_id": hh, "kind": "set_aside",
             "amount_cents": 5000, "week_start": lastWeek, "request_id": NSNull(),
             "note": "Weekly set-aside", "created_by": me, "created_at": stamp(lastWeek)],
            ["id": DemoSeed.id(231), "household_id": hh, "kind": "set_aside",
             "amount_cents": 5000, "week_start": thisWeek, "request_id": NSNull(),
             "note": "Weekly set-aside", "created_by": me, "created_at": stamp(thisWeek)],
            ["id": DemoSeed.id(232), "household_id": hh, "kind": "topup",
             "amount_cents": 10000, "week_start": NSNull(), "request_id": NSNull(),
             "note": "Added by hand", "created_by": me, "created_at": stamp(daysAgo(9))],
            ["id": DemoSeed.id(233), "household_id": hh, "kind": "allocation",
             "amount_cents": -7500, "week_start": NSNull(), "request_id": NSNull(),
             "note": "The Home Depot", "created_by": me, "created_at": stamp(daysAgo(8))],
        ]
        tables["fund_topups"] = [[
            "id": DemoSeed.id(234), "household_id": hh, "client_key": "demo-topup-1",
            "amount_cents": 10000, "shortfall_covered_cents": 0,
            "fund_added_cents": 10000, "shortfall_after_cents": 0,
            "note": "Added by hand", "created_by": me,
            "created_at": stamp(daysAgo(9)), "status": "confirmed",
        ]]
        tables["event_funds"] = [
            ["id": eventFundId, "household_id": hh, "name": "Family Trip",
             "amount_cents": 60000, "duration_type": "days", "duration_days": 30,
             "starts_on": daysAgo(5), "ends_on": daysAgo(-25), "status": "active",
             "created_at": stamp(daysAgo(5)), "kind": "event"],
            ["id": savingsFundId, "household_id": hh, "name": "Extra Spending",
             "amount_cents": 0, "duration_type": "ongoing", "duration_days": NSNull(),
             "starts_on": daysAgo(60), "ends_on": NSNull(), "status": "active",
             "created_at": stamp(daysAgo(60)), "kind": "savings"],
            ["id": previousFundId, "household_id": hh, "name": "Chanukah",
             "amount_cents": 30000, "duration_type": "days", "duration_days": 14,
             "starts_on": daysAgo(40), "ends_on": daysAgo(26), "status": "ended",
             "created_at": stamp(daysAgo(40)), "kind": "event"],
        ]
        tables["duplicate_candidates"] = [
            ["id": DemoSeed.id(240), "household_id": hh,
             "canonical_transaction_id": DemoSeed.id(111),
             "duplicate_transaction_id": DemoSeed.id(112),
             "reason": "Same amount, same day", "merchant_a": "TARGET",
             "merchant_b": "TARGET", "status": "pending",
             "resolution_note": NSNull(), "resolved_by": NSNull(),
             "created_at": stamp(daysAgo(2)), "resolved_at": NSNull()],
        ]
        // Last week's automatic moves — the Home banner group.
        tables["money_move_notices"] = [
            ["id": DemoSeed.id(250), "household_id": hh,
             "event_key": "surplus:\(lastWeek):3000:debt", "kind": "surplus",
             "week_start": lastWeek, "amount_cents": 3000,
             "from_name": "Weekly leftover", "to_name": "Overspent (Past)",
             "detail": NSNull(), "source_id": DemoSeed.id(253),
             "created_at": stamp(thisWeek), "dismissed_at": NSNull()],
            ["id": DemoSeed.id(251), "household_id": hh,
             "event_key": "debt_payment:\(thisWeek):2500", "kind": "debt_payment",
             "week_start": thisWeek, "amount_cents": 2500,
             "from_name": "Weekly allowance", "to_name": "Overspent (Past)",
             "detail": NSNull(), "source_id": NSNull(),
             "created_at": stamp(thisWeek), "dismissed_at": NSNull()],
            ["id": DemoSeed.id(252), "household_id": hh,
             "event_key": "set_aside:\(thisWeek):5000", "kind": "set_aside",
             "week_start": thisWeek, "amount_cents": 5000,
             "from_name": "Weekly allowance", "to_name": "Extra Spending",
             "detail": NSNull(), "source_id": NSNull(),
             "created_at": stamp(thisWeek), "dismissed_at": NSNull()],
        ]
        tables["surplus_notices"] = [[
            "id": DemoSeed.id(253), "household_id": hh, "week_start": lastWeek,
            "surplus_cents": 3000, "amount_cents": 3000, "shortfall_cents": 0,
            "destination": "debt", "destination_fund_id": NSNull(),
            "destination_name": "Overspent (Past)", "fell_back": false,
            "fallback_reason": NSNull(), "dismissed_at": NSNull(),
            "created_at": stamp(thisWeek),
        ]]
        tables["merchant_rules"] = [
            ["id": DemoSeed.id(260), "household_id": hh, "pattern_text": "WHOLE FOODS MARKET",
             "match_type": "exact", "display_name": "Whole Foods Market",
             "fixed_kind": NSNull(), "p2p_method": NSNull(),
             "scope_suffixes": NSNull(), "icon_domain": "wholefoodsmarket.com",
             "created_at": stamp(daysAgo(30)), "source_merchant": "WHOLE FOODS MARKET"],
            ["id": DemoSeed.id(261), "household_id": hh, "pattern_text": "CHABAD",
             "match_type": "exact", "display_name": "Chabad",
             "fixed_kind": "charity", "p2p_method": NSNull(),
             "scope_suffixes": NSNull(), "icon_domain": "chabad.org",
             "created_at": stamp(daysAgo(30)), "source_merchant": "CHABAD"],
            ["id": DemoSeed.id(262), "household_id": hh, "pattern_text": "AMAZON",
             "match_type": "exact", "display_name": "Amazon",
             "fixed_kind": NSNull(), "p2p_method": NSNull(),
             "scope_suffixes": NSNull(), "icon_domain": "amazon.com",
             "created_at": stamp(daysAgo(30)), "source_merchant": "AMAZON"],
            ["id": DemoSeed.id(263), "household_id": hh, "pattern_text": "STARBUCKS",
             "match_type": "exact", "display_name": "Starbucks",
             "fixed_kind": NSNull(), "p2p_method": NSNull(),
             "scope_suffixes": NSNull(), "icon_domain": "starbucks.com",
             "created_at": stamp(daysAgo(30)), "source_merchant": "STARBUCKS"],
            ["id": DemoSeed.id(264), "household_id": hh, "pattern_text": "TARGET",
             "match_type": "exact", "display_name": "Target",
             "fixed_kind": NSNull(), "p2p_method": NSNull(),
             "scope_suffixes": NSNull(), "icon_domain": "target.com",
             "created_at": stamp(daysAgo(30)), "source_merchant": "TARGET"],
            ["id": DemoSeed.id(265), "household_id": hh, "pattern_text": "THE HOME DEPOT",
             "match_type": "exact", "display_name": "The Home Depot",
             "fixed_kind": NSNull(), "p2p_method": NSNull(),
             "scope_suffixes": NSNull(), "icon_domain": "homedepot.com",
             "created_at": stamp(daysAgo(30)), "source_merchant": "THE HOME DEPOT"],
        ]
        tables["recurring_expenses"] = [
            ["id": DemoSeed.id(270), "household_id": hh, "transaction_id": NSNull(),
             "name": "Rent", "amount_cents": 150000, "frequency": "monthly",
             "created_at": stamp(daysAgo(40))],
            ["id": DemoSeed.id(271), "household_id": hh, "transaction_id": NSNull(),
             "name": "Electric", "amount_cents": 12000, "frequency": "monthly",
             "created_at": stamp(daysAgo(40))],
            ["id": DemoSeed.id(272), "household_id": hh, "transaction_id": NSNull(),
             "name": "Phone", "amount_cents": 8000, "frequency": "monthly",
             "created_at": stamp(daysAgo(40))],
            ["id": DemoSeed.id(273), "household_id": hh, "transaction_id": NSNull(),
             "name": "Insurance", "amount_cents": 15000, "frequency": "monthly",
             "created_at": stamp(daysAgo(40))],
        ]
        tables["calculator_income"] = [
            ["id": DemoSeed.id(280), "household_id": hh, "name": "Paycheck",
             "amount_cents": 480000, "frequency": "monthly",
             "created_at": stamp(daysAgo(40))],
        ]
        tables["plaid_items_public"] = [[
            "id": DemoSeed.id(290), "household_id": hh,
            "plaid_item_id": "demo-item-1", "institution_name": "Chase",
            "institution_id": "chase", "status": "active",
            "last_sync_at": minutesAgo(10),
            "created_at": stamp(daysAgo(60)),
        ]]
        tables["plaid_accounts"] = [
            ["id": DemoSeed.id(291), "household_id": hh,
             "plaid_item_id": "demo-item-1", "plaid_account_id": "demo-acct-1",
             "name": "Checking", "mask": "2001", "type": "depository",
             "subtype": "checking", "disconnected_at": NSNull(),
             "created_at": stamp(daysAgo(60)), "updated_at": minutesAgo(10)],
            ["id": DemoSeed.id(292), "household_id": hh,
             "plaid_item_id": "demo-item-1", "plaid_account_id": "demo-acct-2",
             "name": "Credit Card", "mask": "1005", "type": "credit",
             "subtype": "credit card", "disconnected_at": NSNull(),
             "created_at": stamp(daysAgo(60)), "updated_at": minutesAgo(10)],
        ]
        tables["email_connections_public"] = [[
            "id": DemoSeed.id(293), "household_id": hh, "provider": "gmail",
            "email_address": DemoSeed.userEmail, "status": "active",
            "last_poll_at": minutesAgo(12),
            "last_error": NSNull(), "created_at": stamp(daysAgo(60)),
            "connected_at": stamp(daysAgo(60)),
        ]]
        tables["account_nicknames"] = [[
            "household_id": hh, "plaid_item_id": "demo-item-1",
            "plaid_account_id": "demo-acct-2", "card_suffix": "1005",
            "nickname": "Everyday Card",
        ]]
        tables["notification_preferences"] = [[
            "household_id": hh, "user_id": me,
            "notifications_enabled": true, "week_closed": true,
            "new_week": true, "over_budget": true, "new_purchase": true,
            "new_income": true, "new_charity": true,
            "monthly_statement": true, "member_joined": true,
            "member_left": true, "gmail_expiring": true,
            "fund_request": true, "needs_review": true,
            "large_purchase": true, "bank_broken": true,
            "budget_increased": true,
        ]]
        tables["set_aside_week_snapshots"] = [[
            "household_id": hh, "week_start": thisWeek,
            "set_aside_cents": 5000, "mode": "on",
        ]]
        tables["surplus_releases"] = []
        tables["split_allocations"] = []
        tables["refund_destination_decisions"] = []
        tables["held_refunds"] = []
        tables["restoration_entries"] = []
        tables["late_charge_notices"] = []
        tables["merchant_aliases"] = []
        tables["merchant_separations"] = []
        tables["merchant_rule_conflicts"] = []
        tables["p2p_review_items"] = []
        tables["split_refund_review_items"] = []
        tables["refund_link_dismissals"] = []
        tables["fund_requests"] = []
        tables["savings_ledger"] = []
        tables["weekly_budget_topups"] = []
        tables["audit_log"] = []
        tables["webhook_events"] = []
        tables["curated_merchant_domains"] = []
        tables["merchant_domain_lookups"] = []

        self.tables = tables
        // compute-week for the current week (see the header
        // comment for how the figures reconcile). A request for
        // an older week gets the same shape with that week's
        // start — the demo only ever shows the current week.
        self.weekResult = [
            "week_start": thisWeek, "base_cents": 40000,
            "base_available_cents": 32500, "temp_cents": 0,
            "fund_returns_cents": 0, "override_cents": NSNull(),
            "carried_debt_cents": 18000, "debt_payment_cents": 2500,
            "charges_cents": 11909, "available_cents": 20591,
            "weekly_set_aside_cents": 5000, "allowance_out_cents": 0,
            "allowance_to_fund_cents": 0, "set_aside_remaining_cents": 0,
            "set_aside_credited_cents": 5000, "week_locked": false,
            "pending_refund_excluded_cents": 0, "unlinked_excess_cents": 0,
            "gross_charges_cents": 16109, "refund_applied_cents": 4200,
        ]
    }
}

/// The local transport behind the demo household. Answers
/// PostgREST reads from the seed (filters / order / limit /
/// offset honored), RPCs and Edge Functions with canned
/// success payloads, and every write as a no-op success.
/// Records each request path so tests can prove demo traffic
/// stays local and read-only in effect.
public final class DemoTransport: HTTPTransport, @unchecked Sendable {
    private let dataset: DemoDataset
    private let lock = NSLock()
    private var _requestPaths: [String] = []

    public init(dataset: DemoDataset = DemoDataset()) {
        self.dataset = dataset
    }

    public var requestPaths: [String] {
        lock.lock(); defer { lock.unlock() }
        return _requestPaths
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url ?? URL(string: "https://demo.invalid/")!
        lock.lock()
        _requestPaths.append("\(request.httpMethod ?? "GET") \(url.path)")
        lock.unlock()

        let method = request.httpMethod ?? "GET"
        let path = url.path
        let body: Data
        var status = 200
        var headers = ["Content-Type": "application/json"]

        if path.contains("/functions/v1/") {
            let functionName = path.components(separatedBy: "/").last ?? ""
            if functionName.hasPrefix("teller-") {
                // Teller (test, Jan 1, 2027): the demo is never
                // configured for a real bank flow — answer the
                // server's not-configured 503 so Connect shows
                // the plain not-set-up state and can never open
                // Teller Connect from the tour.
                body = Self.json(["error": "Teller is not configured"])
                status = 503
            } else {
                body = functionBody(name: functionName)
            }
        } else if path.contains("/rest/v1/rpc/") {
            body = rpcBody(name: path.components(separatedBy: "/").last ?? "")
        } else if path.contains("/rest/v1/") {
            let table = path.components(separatedBy: "/").last ?? ""
            if method == "GET" {
                let (rows, total) = query(table: table, url: url)
                body = Self.json(rows)
                if rows.isEmpty {
                    headers["Content-Range"] = "*/\(total)"
                } else {
                    headers["Content-Range"] = "0-\(rows.count - 1)/\(total)"
                }
            } else if method == "POST" {
                // Insert: echo the posted rows back with ids, the
                // way `return=representation` would. Nothing is
                // stored — demo writes change nothing.
                body = Self.json(echoInsertedRows(request.httpBody))
                status = 201
            } else {
                body = Data("[]".utf8)
            }
        } else if path.contains("/auth/v1/") {
            // Auth never runs in demo (the session is seeded and
            // far from expiry); answer success-shaped anyway.
            body = Self.json(["id": DemoSeed.userId.uuidString,
                              "email": DemoSeed.userEmail])
        } else {
            body = Data("{}".utf8)
        }

        let response = HTTPURLResponse(
            url: url, statusCode: status, httpVersion: "HTTP/1.1",
            headerFields: headers)!
        return (body, response)
    }

    // MARK: - PostgREST reads

    private func query(table: String, url: URL) -> (rows: [[String: Any]], total: Int) {
        var rows = dataset.tables[table] ?? []
        let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        for item in items {
            guard let value = item.value else { continue }
            switch item.name {
            case "select", "order", "limit", "offset":
                continue
            case "or":
                let operands = Self.splitOrOperands(value)
                rows = rows.filter { row in
                    operands.contains { Self.matches(row: row, operand: $0) }
                }
            default:
                rows = rows.filter {
                    Self.matches(row: $0, column: item.name, filter: value)
                }
            }
        }
        if let order = items.first(where: { $0.name == "order" })?.value {
            for term in order.split(separator: ",").reversed() {
                let parts = term.split(separator: ".")
                guard parts.count == 2 else { continue }
                let column = String(parts[0])
                let ascending = parts[1] == "asc"
                rows.sort { a, b in
                    let cmp = Self.compare(a[column], b[column])
                    return ascending ? cmp < 0 : cmp > 0
                }
            }
        }
        let total = rows.count
        let offset = items.first(where: { $0.name == "offset" })?.value.flatMap(Int.init) ?? 0
        if offset > 0 { rows = Array(rows.dropFirst(offset)) }
        if let limit = items.first(where: { $0.name == "limit" })?.value.flatMap(Int.init) {
            rows = Array(rows.prefix(limit))
        }
        return (rows, total)
    }

    /// One PostgREST filter: `eq.value`, `gte.value`,
    /// `in.(a,b)`, `is.null`, `not.is.null`, `ilike.%x%`, …
    static func matches(row: [String: Any], column: String, filter: String) -> Bool {
        let cell = row[column]
        if filter == "is.null" { return cell == nil || cell is NSNull }
        if filter == "not.is.null" { return cell != nil && !(cell is NSNull) }
        guard let dot = filter.firstIndex(of: ".") else { return true }
        let op = String(filter[..<dot])
        let value = String(filter[filter.index(after: dot)...])
        switch op {
        case "eq": return equal(cell, value)
        case "neq": return !equal(cell, value)
        case "gt": return compare(cell, value) > 0
        case "gte": return compare(cell, value) >= 0
        case "lt": return compare(cell, value) < 0
        case "lte": return compare(cell, value) <= 0
        case "in":
            let inner = value.dropFirst().dropLast() // (a,b,c)
            return inner.split(separator: ",").contains { equal(cell, String($0)) }
        case "like", "ilike":
            guard let text = cell as? String else { return false }
            let needle = value.replacingOccurrences(of: "%", with: "")
            return op == "ilike"
                ? text.localizedCaseInsensitiveContains(needle)
                : text.contains(needle)
        default:
            return true
        }
    }

    /// One `or=(…)` operand: `column.op.value`.
    static func matches(row: [String: Any], operand: String) -> Bool {
        let parts = operand.split(separator: ".", maxSplits: 1)
        guard parts.count == 2 else { return true }
        return matches(row: row, column: String(parts[0]), filter: String(parts[1]))
    }

    static func splitOrOperands(_ value: String) -> [String] {
        var inner = value
        if inner.hasPrefix("(") { inner.removeFirst() }
        if inner.hasSuffix(")") { inner.removeLast() }
        var operands: [String] = []
        var depth = 0
        var current = ""
        for ch in inner {
            if ch == "(" { depth += 1 }
            if ch == ")" { depth -= 1 }
            if ch == "," && depth == 0 {
                operands.append(current)
                current = ""
            } else {
                current.append(ch)
            }
        }
        if !current.isEmpty { operands.append(current) }
        return operands
    }

    static func equal(_ cell: Any?, _ value: String) -> Bool {
        guard let cell, !(cell is NSNull) else { return false }
        if let bool = cell as? Bool { return value == (bool ? "true" : "false") }
        if let number = cell as? NSNumber, let parsed = Double(value) {
            return number.doubleValue == parsed
        }
        return String(describing: cell) == value
    }

    /// Three-way compare for ordering and range filters.
    /// Numbers compare numerically; everything else compares
    /// as strings (ISO dates and timestamps sort correctly).
    static func compare(_ a: Any?, _ b: Any?) -> Int {
        let aNull = a == nil || a is NSNull
        let bNull = b == nil || b is NSNull
        if aNull && bNull { return 0 }
        if aNull { return 1 }
        if bNull { return -1 }
        if let x = a as? NSNumber, let y = b as? NSNumber {
            if x.doubleValue == y.doubleValue { return 0 }
            return x.doubleValue < y.doubleValue ? -1 : 1
        }
        let x = String(describing: a!)
        let y = String(describing: b!)
        if x == y { return 0 }
        return x < y ? -1 : 1
    }

    static func compare(_ cell: Any?, _ value: String) -> Int {
        guard let cell, !(cell is NSNull) else { return -1 }
        if let number = cell as? NSNumber, let parsed = Double(value) {
            if number.doubleValue == parsed { return 0 }
            return number.doubleValue < parsed ? -1 : 1
        }
        return compare(cell, value as Any)
    }

    // MARK: - Writes / RPC / functions (all local no-ops)

    private func echoInsertedRows(_ data: Data?) -> [[String: Any]] {
        guard let data,
              let rows = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]]
        else { return [["id": DemoSeed.id(999)]] }
        return rows.enumerated().map { index, row in
            var row = row
            if row["id"] == nil { row["id"] = DemoSeed.id(900 + index) }
            return row
        }
    }

    private func rpcBody(name: String) -> Data {
        switch name {
        case "list_household_members":
            return Self.json([
                ["user_id": DemoSeed.userId.uuidString,
                 "display_name": DemoSeed.userName, "role": "admin",
                 "created_at": "2026-01-01T00:00:00Z",
                 "email_prefix": "demo"],
                ["user_id": DemoSeed.spouseId.uuidString,
                 "display_name": "Demo Spouse", "role": "member",
                 "created_at": "2026-01-02T00:00:00Z",
                 "email_prefix": "spouse"],
            ])
        case "sync_money_move_notices":
            return Data("3".utf8)
        case "link_refund", "create_event_fund", "create_recurring_expense",
             "create_merchant_rule", "create_household", "join_household_by_code",
             "tag_transaction_expense":
            return Self.json(DemoSeed.id(998))
        case "decide_refund_destination", "set_surplus_destination",
             "rename_household":
            return Self.json("ok")
        case "add_to_weekly_budget", "pay_debt_from_fund",
             "pay_debt_from_allowance", "clear_debt", "add_debt", "set_debt":
            return Data("0".utf8)
        case "add_fund_money", "confirm_fund_topup", "reverse_fund_topup":
            return Self.json([
                "amount_cents": 0, "shortfall_covered_cents": 0,
                "fund_added_cents": 0, "shortfall_after_cents": 0,
                "replayed": false, "status": "confirmed",
            ])
        case "record_charity_income", "correct_charity_income",
             "reverse_charity_income":
            return Self.json([
                "income_id": DemoSeed.id(997), "rate_bp": 1000,
                "committed_cents": 0,
            ])
        case "record_charity_cash_gift", "reverse_charity_cash_gift":
            return Self.json([
                "gift_id": DemoSeed.id(996), "given_cents": 0,
                "remaining_cents": 0,
            ])
        case "record_charity_gift":
            return Self.json([
                "transaction_id": DemoSeed.id(995), "replayed": false,
            ])
        case "rename_transaction_and_apply_rule":
            return Self.json(["renamed_count": 0, "rule_id": DemoSeed.id(994)])
        case "set_fund_name", "set_fund_icon", "set_fund_prominence":
            return Self.json([String: String]())
        case "set_fund_hidden":
            return Self.json([String: Bool]())
        case "set_notification_preferences":
            return Self.json(dataset.tables["notification_preferences"]?.first ?? [:])
        case "detect_merchant_rule_conflicts", "get_transaction_split":
            return Data("[]".utf8)
        default:
            // callVoid and anything unlisted: an empty success.
            return Data("{}".utf8)
        }
    }

    private func functionBody(name: String) -> Data {
        switch name {
        case "compute-week":
            return Self.json(dataset.weekResult)
        case "week-close":
            return Self.json([
                "weeks_closed": 0, "releases": 0, "held_legacy": 0,
                "restorations": 0, "held_refunds_created": 0,
                "fund_available_cents": 12500, "shortfall_cents": 0,
                "pending_late_adjustment_cents": 0,
            ])
        case "plaid-sync":
            return Self.json([
                "added": 0, "updated": 0, "reversed": 0, "skipped": 0,
                "items": 1, "connected_items": 1,
            ])
        case "gmail-poll":
            return Self.json([
                "connections": 1, "checked": 0, "stored": 0,
                "duplicates": 0, "quarantined": 0, "unparseable": 0,
                "errors": [[String: Any]](),
            ])
        case "plaid-link":
            return Self.json(["link_token": "demo-link-token"])
        default:
            return Self.json(["ok": true])
        }
    }

    static func json(_ object: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: object)) ?? Data("{}".utf8)
    }
}

/// Builds the demo client: the real `SupabaseClient` shape over
/// the local transport, with a seeded session that never needs
/// a refresh (expiry a year out, in-memory store only — the
/// real session in the Keychain / defaults is never read or
/// written by demo mode).
public enum DemoHousehold {
    @MainActor
    public static func makeClient() -> (client: SupabaseClient, transport: DemoTransport) {
        let transport = DemoTransport()
        let client = SupabaseClient(store: InMemorySessionStore(), transport: transport)
        client.restoreSession(AuthSession(
            accessToken: "demo-access-token",
            refreshToken: "demo-refresh-token",
            tokenType: "bearer",
            expiresAt: Date().addingTimeInterval(365 * 24 * 3600),
            user: AuthUser(
                id: DemoSeed.userId, email: DemoSeed.userEmail,
                userMetadata: ["full_name": DemoSeed.userName])
        ))
        return (client, transport)
    }
}
