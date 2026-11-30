// OnBudgetKit — HistoryRangePreset.swift
//
// Plaid historical backfill (owner, Nov 29, 2026): when a bank is
// connected, the user picks how far back STAGE pulls history —
// presets only, no date picker. "Since the Start of This Year"
// is first and the default: it makes STAGE the one place that
// tracks the whole year's P2P, Income, Transfer and Charity, even
// for someone who starts using the app in December.
//
// The choice maps to Plaid's `transactions.days_requested`
// (1–730) at Link token creation (`plaid-link/index.ts`). The
// window is set at first connection and cannot be expanded later
// for an already-connected account without reconnecting — so this
// only affects NEW bank connections. The bank itself caps it
// (e.g. Capital One 90 days); asking for more just returns what
// the bank gives. And the database CHECK
// (`transactions_date_nov1_floor`) never stores a row dated
// before 2026-11-01 — a 730-day pull simply skips those rows.
//
// History-only: rows dated before the household started are
// stored, visible, searchable and relabelable, but they never
// enter weekly budget/charity/debt math (compute-week and
// week-close floor on the household's start date) and never
// accrue charity owed (accrue_charity_for_transaction guards on
// the same floor). They DO count toward year-level tracking
// totals, which sum transactions, not week math.
//
// P2P tagging for historical rows is the same derived detection
// as the icon/filter work (TransactionIconLookup.isP2P — a
// word-boundary match on the merchant name), so a historical row
// whose name still says "ZELLE TO …" gets its brand icon and the
// P2P filter automatically. A clean-name P2P row (e.g. the Choni
// Marasow $16.08 Zelle, stored merchant just "CHONI MARASOW")
// has no marker in the name and is NOT auto-tagged — that needs
// the server-side P2P marker at ingestion (canonical.ts); until
// then the user relabels it by hand, like any other row.

import Foundation

/// How far back a new bank connection pulls history.
/// Presets only — no date picker (owner, Nov 29, 2026).
public enum HistoryRangePreset: String, CaseIterable, Identifiable, Equatable, Sendable {
    /// Pull back to January 1 of the current year. FIRST and the
    /// default — the year's P2P, Income, Transfer and Charity are
    /// all in STAGE from day one.
    case startOfYear
    /// Pull back 12 months.
    case last12Months
    /// Pull back 6 months.
    case last6Months
    /// Pull back as far as Plaid allows (730 days / ~24 months).
    case max

    public var id: String { rawValue }

    /// The default preset: since the start of this year.
    public static let `default` = HistoryRangePreset.startOfYear

    /// One-tap label, Title Case (owner rule).
    public var title: String {
        switch self {
        case .startOfYear: return "Since the Start of This Year"
        case .last12Months: return "Last 12 Months"
        case .last6Months: return "Last 6 Months"
        case .max: return "As Far Back as Possible"
        }
    }

    /// One plain line under the title, so the choice needs no
    /// thinking (Simplicity rule).
    public var subtitle: String {
        switch self {
        case .startOfYear: return "Back to January 1 of this year"
        case .last12Months: return "Back one year"
        case .last6Months: return "Back six months"
        case .max: return "Up to two years — as far as your bank allows"
        }
    }

    /// Plaid `transactions.days_requested` for this preset
    /// (1–730). Computed from `date` so tests can pin it.
    ///
    /// The date-based presets add one day of buffer on top of the
    /// exact day count, so the boundary date is included even if
    /// Plaid treats the window as exclusive at the far end — a
    /// "start of this year" pick must actually reach January 1.
    /// One extra day of history is harmless: year totals filter
    /// by date, so a stray prior-year day never pollutes them.
    public func daysRequested(on date: Date = Date(), calendar: Calendar = .current) -> Int {
        let start: Date
        switch self {
        case .startOfYear:
            let year = calendar.component(.year, from: date)
            start = calendar.date(from: DateComponents(year: year, month: 1, day: 1)) ?? date
        case .last12Months:
            start = calendar.date(byAdding: .month, value: -12, to: date) ?? date
        case .last6Months:
            start = calendar.date(byAdding: .month, value: -6, to: date) ?? date
        case .max:
            return 730
        }
        let days = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: start),
            to: calendar.startOfDay(for: date)
        ).day ?? 0
        // At least 1 (Plaid rejects 0); at most 730 (Plaid's max).
        // A start-of-year pick on January 1 is 0 days — 1 day
        // still pulls today, and the year has only just begun.
        // (Swift.-qualified: the `max` case shadows the global
        // function inside this enum.)
        return Swift.min(730, Swift.max(1, days + 1))
    }
}
