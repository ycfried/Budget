import Foundation
import SwiftUI
import OnBudgetKit

/// Pure display formatting for Transactions — no network.
///
/// Every label below is copied from the live web app v66
/// (`origin/main` live.js). Money is integer cents; dates are
/// `YYYY-MM-DD` strings in America/New_York; the data floor is
/// 2026-11-01 — no row dated before it is ever shown or accepted.
/// The amount-colour helper returns a SwiftUI Color, so this file
/// imports SwiftUI; the money text itself stays pure (MoneyFormat).
/// The ONE search matcher every in-app search uses (owner,
/// Dec 14, 2026 — searching "avraham" must never flag CHABAD
/// GIRLS HIGH SCHOOL, and a single letter must never light up
/// as a "match"). Rules, deliberately plain:
/// - The query splits into words; EVERY word must match
///   somewhere in the searched fields (AND), so word order
///   does not matter ("friedman avraham" finds AVRAHAM
///   FRIEDMAN) and one stray word kills the match.
/// - A word matches a field only as a case-insensitive
///   SUBSTRING of it ("avra" finds AVRAHAM; "avraham" does
///   not find CHABAD). No fuzzy, subsequence, or
///   any-letter matching, ever.
/// - The one allowance: a word may START WITH a whole
///   fund/type label of 3+ letters ("chanukah" finds the
///   Chanuka fund, "refunds" finds Refund rows) — see
///   `matchesLabel`. A 1–2 letter label can never match
///   this way, so a short label cannot swallow a long query.
/// - Highlight ranges come from this same matcher, so what
///   lights up is always the actual matched substring.
public enum SearchMatch {

    /// The query's words, lowercased, empties dropped.
    public static func tokens(_ query: String) -> [String] {
        query.lowercased()
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init)
    }

    /// True when every query word is a case-insensitive
    /// substring of at least one of `fields`. An empty query
    /// matches everything (no search typed = no filtering).
    public static func matches(query: String, fields: [String]) -> Bool {
        let words = tokens(query)
        guard !words.isEmpty else { return true }
        let lowered = fields.map { $0.lowercased() }
        return words.allSatisfy { word in
            lowered.contains { $0.contains(word) }
        }
    }

    /// True when `word` matches a fund/type label: substring
    /// either way the plain rule allows, plus the word may
    /// start with the whole label ("chanukah" ⊃ "Chanuka",
    /// "refunds" ⊃ "refund") when the label is at least 3
    /// letters — the guard that stops a 1-letter label from
    /// matching any long query that starts with it.
    public static func matchesLabel(word: String, label: String) -> Bool {
        let label = label.lowercased()
        guard !label.isEmpty else { return false }
        if label.contains(word) { return true }
        return label.count >= 3 && word.hasPrefix(label)
    }

    /// Every range in `text` a query word actually matched:
    /// each occurrence of each word as a case-insensitive
    /// substring; a whole-label match (above) lights the
    /// whole text; a bare-number word lights the number run
    /// whose digits contain it ("7000" in "$7,000.00", where
    /// the comma breaks a literal match). Nothing else ever
    /// highlights — in particular no isolated letters from a
    /// longer word.
    public static func highlightRanges(in text: String, query: String) -> [Range<String.Index>] {
        let words = tokens(query)
        guard !words.isEmpty, !text.isEmpty else { return [] }
        var ranges: [Range<String.Index>] = []
        for word in words {
            var searchFrom = text.startIndex
            var foundSubstring = false
            while searchFrom < text.endIndex,
                  let range = text.range(of: word, options: .caseInsensitive, range: searchFrom..<text.endIndex) {
                ranges.append(range)
                foundSubstring = true
                searchFrom = range.upperBound > range.lowerBound
                    ? range.upperBound
                    : text.index(after: range.lowerBound)
            }
            if foundSubstring { continue }
            if matchesLabel(word: word, label: text), word != text.lowercased() {
                ranges.append(text.startIndex..<text.endIndex)
                continue
            }
            // Bare-number word against a formatted number run.
            guard word.allSatisfy({ $0.isNumber }) else { continue }
            var index = text.startIndex
            while index < text.endIndex {
                let ch = text[index]
                if ch.isNumber || ch == "," || ch == "." {
                    var end = index
                    while end < text.endIndex && (text[end].isNumber || text[end] == "," || text[end] == ".") {
                        end = text.index(after: end)
                    }
                    if String(text[index..<end]).filter({ $0.isNumber }).contains(word) {
                        ranges.append(index..<end)
                    }
                    index = end
                } else {
                    index = text.index(after: index)
                }
            }
        }
        // Merge overlaps so the attributed string never gets
        // the same span twice.
        let sorted = ranges.sorted { $0.lowerBound < $1.lowerBound }
        var merged: [Range<String.Index>] = []
        for range in sorted {
            if let last = merged.last, range.lowerBound < last.upperBound {
                if range.upperBound > last.upperBound {
                    merged[merged.count - 1] = last.lowerBound..<range.upperBound
                }
            } else {
                merged.append(range)
            }
        }
        return merged
    }
}

public enum TransactionFormatting {
    // Speed (owner, Dec 15, 2026 — no lagging): DateFormatter
    // creation is expensive and these helpers run per row per
    // render (displayDay alone allocated 2-3 formatters a row).
    // Cached statics, configured once. DateFormatter is
    // thread-safe for formatting/parsing once configured.
    private static func makeFormatter(_ format: String, locale: String) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: locale)
        formatter.dateFormat = format
        formatter.timeZone = TimeZone(identifier: "America/New_York")
        return formatter
    }
    private static let dayFormatter = makeFormatter("yyyy-MM-dd", locale: "en_US_POSIX")
    private static let dayNoonFormatter = makeFormatter("yyyy-MM-dd HH:mm:ss", locale: "en_US_POSIX")
    private static let shortFormatter = makeFormatter("MMM d", locale: "en-US")
    private static let longFormatter = makeFormatter("MMM d, yyyy", locale: "en-US")
    private static let monthFormatter = makeFormatter("MMMM yyyy", locale: "en-US")

    /// The app's data floor (live.js:231, 756).
    public static let dataFloorDate = "2026-11-01"

    // MARK: - Money

    /// `formatCents` (engine.mjs:350): plain `$1,234.56`, negative
    /// as `-$X` (never `($X)`).
    public static func formatCents(_ cents: Int) -> String {
        let sign = cents < 0 ? "-" : ""
        let abs = abs(cents)
        let dollars = abs / 100
        let remainder = abs % 100
        let dollarsText = dollarsString(dollars)
        return "\(sign)$\(dollarsText).\(String(format: "%02d", remainder))"
    }

    private static func dollarsString(_ dollars: Int) -> String {
        let text = String(dollars)
        var grouped = ""
        for (index, char) in text.reversed().enumerated() {
            if index > 0, index % 3 == 0 { grouped.append(",") }
            grouped.append(char)
        }
        return String(grouped.reversed())
    }

    // MARK: - Amount display: the one shared kind→colour rule
    //
    // Owner, Nov 17, 2026 (build 42): the KIND, not the direction,
    // decides how a transaction amount renders — every screen routes
    // its row amounts through `amountDisplay(for:)`, never through
    // its own colour logic. FIVE colours, brand palette (the fifth
    // is the Dec 1, 2026 event-fund gold):
    // - Money in (kind income / refund / cashback): DEEP BLUE
    //   (`DesignTokens.deep`, #1d4ed8) with a "+" prefix
    //   ("+$75.00"). The stored Plaid negative is flipped to "+"
    //   here, at the display layer only.
    // - Charity gifts (kind charity): PRIMARY BLUE
    //   (`DesignTokens.primary`, #2f6bff). Charity rows are
    //   outflows, but the kind decides.
    // - Excluded — transfers (kind transfer), payments (kind
    //   payment), and any row in Trash (`isInTrash`): GREY
    //   (`DesignTokens.muted`, #6b7280). None of these affects the
    //   week math. A transfer's SIGN still marks the money flow
    //   (owner, Nov 15, 2026 — build 34: the signs were
    //   backwards). Plaid stores money-out as a POSITIVE amount
    //   and money-in as a NEGATIVE one, so the stored sign is
    //   flipped here, at the display layer only. An outgoing wire
    //   (stored +$10,000) reads "-$10,000.00", an incoming
    //   transfer credit (stored -$9,000) reads "+$9,000.00".
    // - Spending (kind charge / fund charge) and anything else:
    //   INK (`DesignTokens.ink`, #0f172a), stored sign kept
    //   ("$X" / "-$X").
    // - Event-fund charges (owner, Dec 1, 2026): a charge tagged
    //   to an event fund reads GOLD (`DesignTokens.fundDeep`,
    //   #b45309) — the one colour not already meaning something,
    //   matching the gold fund figures on the Home cards. The
    //   "· Fund" label names the fund; the gold amount is what
    //   marks the row at a glance. A trashed / transfer / payment
    //   row stays grey even when tagged, and a fund-tagged refund
    //   keeps its money-in blue — gold is charges only.
    // - Zero is "$0.00" in ink for every kind (excluded grey
    //   when trashed — A6, audit Dec 14, 2026).
    // This RETIRES the Nov 12 money-in green (`DesignTokens.success`)
    // and the Nov 15 transfer muted red (`DesignTokens.heroOverBudget`,
    // #991b1b) for transaction amounts: green and red never colour a
    // transaction amount now. Red stays ONLY for the over-budget hero
    // figure, negative balances, and errors — never a row amount.
    // NOTE: `TransactionKind.fixedAmountColorHex` (OnBudgetKit
    // Models.swift) maps the same rule at the kit level (charity
    // → primary, transfer → muted grey) and its test pins it.
    // `inflowDisplay`
    // below used to return green: it is a separate path for known
    // inflows that are not transaction rows (charity income rows,
    // fund top-ups, surplus releases), not a row amount. Build 64
    // (maturity pass, F-20): it returns the money-in DEEP BLUE now
    // — the colour rule has no green anywhere; direction is
    // shown by the "+" prefix only.
    // Display only: the model cents, the week math, and the totals
    // are untouched — only the text and colour of a rendered row
    // change.

    /// Text + colour for one transaction row, under the shared
    /// kind rule above. The single helper every amount-rendering
    /// screen uses (Home Recent, Transactions list + detail,
    /// Trash, Review, action sheets, toasts that quote a row).
    public static func amountDisplay(for transaction: Transaction) -> (text: String, color: Color) {
        // A6 (audit, Dec 14, 2026): trash before zero — a $0
        // excluded row reads in the Excluded grey, not ink.
        if transaction.isInTrash {
            let text = transaction.kind == .transfer && transaction.amountCents != 0
                ? (transaction.amountCents < 0 ? "+" : "-") + formatCents(abs(transaction.amountCents))
                : formatCents(transaction.amountCents)
            return (text, DesignTokens.muted)
        }
        if transaction.amountCents == 0 { return (formatCents(0), DesignTokens.ink) }
        // Excluded (owner, Nov 17, 2026 — build 42): transfers,
        // payments, and trashed rows never affect the week math, so
        // they all render grey. A transfer's SIGN still marks the
        // money flow (owner, Nov 15, 2026 — build 34): Plaid stores
        // money-out positive and money-in negative, so the sign is
        // flipped — money in (stored negative) reads "+$X", money
        // out (stored positive) reads "-$X". Payments and trashed
        // rows keep their stored sign.
        if transaction.kind == .transfer || transaction.kind == .payment {
            let text: String
            if transaction.kind == .transfer {
                text = (transaction.amountCents < 0 ? "+" : "-") + formatCents(abs(transaction.amountCents))
            } else {
                text = formatCents(transaction.amountCents)
            }
            return (text, DesignTokens.muted)
        }
        // Event-fund charge (owner, Dec 1, 2026): gold, not ink —
        // a charge tagged to an event fund is not regular
        // spending, so its amount reads in the fund gold
        // (`DesignTokens.fundDeep`), matching the gold fund
        // figures on the Home cards. Charges only, and only when
        // the row is not already grey above.
        if transaction.eventFundId != nil && (transaction.kind == .charge || transaction.kind == .fundCharge) {
            return (formatCents(transaction.amountCents), DesignTokens.fundDeep)
        }
        // Money in (income / refund / cashback): deep blue with "+".
        if transaction.isInflow {
            return (
                MoneyFormat.amountText(cents: transaction.amountCents, isMoneyIn: true),
                DesignTokens.deep
            )
        }
        // Charity gifts: primary blue. Charity keeps the stored sign.
        if transaction.kind == .charity {
            return (formatCents(transaction.amountCents), DesignTokens.primary)
        }
        // Spending (charge / fund charge) and anything else: ink.
        return (formatCents(transaction.amountCents), DesignTokens.ink)
    }

    /// Display for an amount already known to be money in —
    /// charity income rows, fund top-ups, savings transfer-in /
    /// interest, a released surplus: "+$X" in the money-in DEEP
    /// BLUE (build 64, F-20 — the old success green is retired;
    /// the four-colour rule has no green, direction is the "+"
    /// prefix). A zero or negative input falls back to the plain
    /// rendering: a known inflow is positive by construction, so
    /// this is only a guard.
    public static func inflowDisplay(cents: Int) -> (text: String, color: Color) {
        guard cents > 0 else { return (formatCents(cents), DesignTokens.ink) }
        return ("+" + formatCents(cents), DesignTokens.deep)
    }

    /// Strict money parsing (live.js:52-60 `parseDollarsStrict`):
    /// empty / blank / non-numeric is nil, never 0. Accepts `$`,
    /// commas, and `(…)` negatives. Returns integer cents.
    public static func parseDollarsStrict(_ raw: String) -> Int? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "$", with: "")
            .replacingOccurrences(of: ",", with: "")
        guard !text.isEmpty else { return nil }
        var negative = false
        if text.hasPrefix("("), text.hasSuffix(")") {
            negative = true
            text = String(text.dropFirst().dropLast())
        }
        guard let value = Decimal(string: text), value.isFinite else { return nil }
        var cents = value * 100
        var rounded = Decimal()
        NSDecimalRound(&rounded, &cents, 0, .plain)
        let int = NSDecimalNumber(decimal: rounded).intValue
        // 0 is a real parse result (callers reject non-positive
        // amounts where the form requires one); only unparseable is nil.
        return negative || value < 0 ? -abs(int) : abs(int)
    }

    // MARK: - Dates (America/New_York)

    public static var newYorkTimeZone: TimeZone {
        TimeZone(identifier: "America/New_York") ?? .current
    }

    /// Today's date as `YYYY-MM-DD` in New York (live.js `nyTodayString`).
    public static func nyTodayString(date: Date = Date()) -> String {
        dayFormatter.string(from: date)
    }

    /// The current Sunday–Saturday week in New York, as `YYYY-MM-DD` bounds.
    public static func currentWeekBounds(date: Date = Date()) -> (start: String, end: String) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = newYorkTimeZone
        calendar.firstWeekday = 1
        let startOfDay = calendar.startOfDay(for: date)
        let weekday = calendar.component(.weekday, from: startOfDay)
        guard let sunday = calendar.date(byAdding: .day, value: -(weekday - 1), to: startOfDay),
              let saturday = calendar.date(byAdding: .day, value: 6, to: sunday) else {
            let today = nyTodayString(date: date)
            return (today, today)
        }
        return (string(from: sunday), string(from: saturday))
    }

    /// The current calendar month in New York, as `YYYY-MM-DD` bounds
    /// (first day – last day). Companion to `currentWeekBounds`, for
    /// the single "When" control's "This Month" quick pick.
    public static func currentMonthBounds(date: Date = Date()) -> (start: String, end: String) {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = newYorkTimeZone
        let startOfDay = calendar.startOfDay(for: date)
        guard let first = calendar.date(from: calendar.dateComponents([.year, .month], from: startOfDay)),
              let range = calendar.range(of: .day, in: .month, for: startOfDay),
              let last = calendar.date(byAdding: .day, value: range.count - 1, to: first) else {
            let today = nyTodayString(date: date)
            return (today, today)
        }
        return (string(from: first), string(from: last))
    }

    /// First – last day of a `YYYY-MM` month, as `YYYY-MM-DD` bounds.
    /// A past month stored in the filter normalizes to its span (the
    /// single "When" control has no month dropdown — a stored past
    /// month reads as its custom range, same effect).
    public static func monthBounds(_ yearMonth: String) -> (start: String, end: String) {
        guard let first = dateFromString("\(yearMonth)-01") else { return (yearMonth + "-01", yearMonth + "-01") }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = newYorkTimeZone
        guard let range = calendar.range(of: .day, in: .month, for: first),
              let last = calendar.date(byAdding: .day, value: range.count - 1, to: first) else {
            return (string(from: first), string(from: first))
        }
        return (string(from: first), string(from: last))
    }

    /// The current month as `YYYY-MM` in New York.
    public static func currentMonthString(date: Date = Date()) -> String {
        String(nyTodayString(date: date).prefix(7))
    }

    /// `YYYY-MM-DD` for a Date, in New York.
    public static func string(from date: Date) -> String {
        dayFormatter.string(from: date)
    }

    /// Parse a `YYYY-MM-DD` string as a New York noon date (noon
    /// avoids DST midnight shifts — live.js uses `T12:00:00` too).
    public static func dateFromString(_ string: String) -> Date? {
        dayNoonFormatter.date(from: "\(string) 12:00:00")
    }

    /// `displayDay` (live.js:41): Today / Yesterday (NY date), else
    /// `Mon D` short form.
    public static func displayDay(_ dateString: String, today: String? = nil) -> String {
        let todayNY = today ?? nyTodayString()
        if dateString == todayNY { return "Today" }
        if let todayDate = dateFromString(todayNY),
           let yesterday = Calendar(identifier: .gregorian).date(byAdding: .day, value: -1, to: todayDate),
           dateString == string(from: yesterday) {
            return "Yesterday"
        }
        return fmtShort(dateString)
    }

    /// `fmtShort`: `Mon D` (live.js `fmtShort`).
    public static func fmtShort(_ dateString: String) -> String {
        guard let date = dateFromString(dateString) else { return dateString }
        return shortFormatter.string(from: date)
    }

    /// `fmtLong`: `Mon D, YYYY` (live.js `fmtLong`).
    public static func fmtLong(_ dateString: String) -> String {
        guard let date = dateFromString(dateString) else { return dateString }
        return longFormatter.string(from: date)
    }

    /// `weekRangeOf` (live.js:4076): `Mon D – Mon D, YYYY` (Sun–Sat).
    public static func weekRangeOf(_ dateString: String) -> String {
        guard let date = dateFromString(dateString) else { return dateString }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = newYorkTimeZone
        let weekday = calendar.component(.weekday, from: date)
        guard let sunday = calendar.date(byAdding: .day, value: -(weekday - 1), to: date),
              let saturday = calendar.date(byAdding: .day, value: 6, to: sunday) else {
            return dateString
        }
        return "\(fmtShort(string(from: sunday))) – \(fmtLong(string(from: saturday)))"
    }

    /// `Month YYYY` for a `YYYY-MM` value (filter month options).
    public static func monthLabel(_ yearMonth: String) -> String {
        guard let date = dateFromString("\(yearMonth)-02") else { return yearMonth }
        return monthFormatter.string(from: date)
    }

    // MARK: - Row labels

    /// Merchant / transaction names display ALL CAPS (build 65,
    /// owner Nov 23, 2026): banks print merchants in caps, and
    /// Plaid / email / manual entry disagree on casing — caps
    /// normalizes it. Display only: the stored value is
    /// unchanged, and dedupe / search stay case-insensitive, so
    /// they are untouched. This is the ONE shared helper for a
    /// display merchant/transaction name — every merchant-name
    /// render site routes through this (or through `rowTitle`,
    /// which calls it). Names only, never other app text.
    public static func displayMerchant(_ merchant: String) -> String {
        // Readable form (owner, Dec 20, 2026 — APLPAY /
        // CASH APP*PERSON): "APLPAY CHARIDY JEWISLOS ANGELES"
        // reads CHARIDY JEWIS LOS ANGELES and "CASH APP*MOTTI
        // BROOK" reads as the person, on every surface that
        // renders a merchant name through here. Display only —
        // the stored merchant is unchanged, and the Cash App /
        // PayPal / Venmo method + icon ride on the row's
        // p2p_method marker (wrapper keyword as fallback), never
        // on this string. Mirrors canonical.ts
        // readableMerchantName via MerchantNameCleaning.
        MerchantNameCleaning.readable(merchant)
    }

    // MARK: - Transfer row titles (build 42, owner Nov 17, 2026)
    //
    // The pure title logic lives in OnBudgetKit `TransactionTitles`
    // (build 50) so it is unit-tested — the wrappers below keep the
    // existing call sites unchanged. For transfers the row title is
    // ALWAYS the merchant name (build 50, owner Nov 20, 2026): the
    // derived transfer title hid the merchant. The direction +
    // other account live in the expanded detail panel only.

    /// The row's title: ALWAYS the merchant name. The row and its
    /// search highlight both render this string, so they agree.
    /// ALL CAPS (build 65, owner Nov 23, 2026 — via
    /// `displayMerchant`, the one shared name helper; the kit's
    /// `TransactionTitles.rowTitle` still Title-Cases, so the caps
    /// are applied here, at the app layer).
    public static func rowTitle(for transaction: Transaction) -> String {
        displayMerchant(TransactionTitles.rowTitle(for: transaction))
    }

    /// The row's title through the household's rules + aliases
    /// (owner, Dec 2, 2026 — display follows aliases): a merged
    /// bank row reads under its rule's display name, not the raw
    /// bank name — COMCAST reads XFINITY when the COMCAST XFINITY
    /// rule + alias say so. With no rule or alias the output is
    /// identical to the plain `rowTitle` above (the stored
    /// merchant, uppercased), so existing call sites that pass no
    /// rules keep their behaviour.
    public static func rowTitle(for transaction: Transaction, rules: [MerchantRule], aliases: [MerchantAlias]) -> String {
        displayMerchant(MerchantDisplayName.displayName(for: TransactionTitles.rowTitle(for: transaction), rules: rules, aliases: aliases, cardSuffix: transaction.cardSuffix))
    }

    /// "Transfer from ••5939" / "Transfer to ••5939" (detail only).
    public static func transferTitle(for transaction: Transaction) -> String {
        TransactionTitles.transferTitle(for: transaction)
    }

    /// The transfer text for the expanded detail panel: the full
    /// title when the other account's digits are derivable, else
    /// bare "Transfer" — never a dangling "Transfer to".
    public static func transferDetailText(for transaction: Transaction) -> String {
        TransactionTitles.transferDetailText(for: transaction)
    }

    /// The OTHER account's last 4 digits, parsed from the bank's
    /// merchant string (see `TransactionTitles`).
    public static func otherAccountLast4(for transaction: Transaction) -> String? {
        TransactionTitles.otherAccountLast4(for: transaction)
    }

    /// Search-match highlight colours (owner, Dec 14, 2026 —
    /// the old dark-amber patch was hard to see in Dark Mode).
    /// Classic find-in-page treatment, the SAME in both modes:
    /// bright amber #facc15 behind dark ink #111827 text
    /// (~10:1 contrast). The matched span carries its own
    /// foreground, so white Dark-Mode row text never sits on
    /// the yellow, and the patch reads clearly against both
    /// the white Light-Mode card and the dark Dark-Mode card.
    /// One shared pair so every highlight in the app matches.
    public static let searchHighlightBackgroundHex = "#facc15"
    public static let searchHighlightForegroundHex = "#111827"
    private static var searchHighlightBackground: Color {
        Color(hex: searchHighlightBackgroundHex)
    }
    private static var searchHighlightForeground: Color {
        Color(hex: searchHighlightForegroundHex)
    }

    /// Search-match highlight (build 41, owner Nov 17, 2026;
    /// reworked Dec 14, 2026): the matched part of a row's
    /// text lights up so the user can see WHY the row matched.
    /// Ranges come from `SearchMatch.highlightRanges` — the
    /// same matcher that decided the row matched — so only
    /// actual matched substrings ever light up, never
    /// isolated letters from a longer query word. Built as
    /// one AttributedString (a `.background` on a Text
    /// segment returns `some View`, which cannot join with
    /// `+`); the row's font still applies to the whole Text,
    /// and the matched span carries the bright-amber /
    /// dark-ink pair above. The highlight is text styling
    /// only — no overlay view — so it can never intercept
    /// the row's tap.
    public static func highlightedSearchText(_ text: String, query: String) -> Text {
        let ranges = SearchMatch.highlightRanges(in: text, query: query)
        guard !ranges.isEmpty else { return Text(text) }
        var attributed = AttributedString(text)
        for range in ranges {
            guard let lower = AttributedString.Index(range.lowerBound, within: attributed),
                  let upper = AttributedString.Index(range.upperBound, within: attributed) else { continue }
            attributed[lower..<upper].backgroundColor = searchHighlightBackground
            attributed[lower..<upper].foregroundColor = searchHighlightForeground
        }
        return Text(attributed)
    }

    /// `stateWord` (live.js:205): Posted / Pending / Reversed / Excluded.
    /// "Reversed" renders as Reversed, never Posted. An
    /// auto-merged email shell reads "Merged" wherever it can
    /// still surface (owner, Dec 14, 2026) — it is not a user
    /// exclusion and must never wear that label.
    public static func stateWord(for transaction: Transaction) -> String {
        if transaction.isAutoMergedShell { return "Merged" }
        if transaction.isInTrash { return "Excluded" }
        switch transaction.state {
        case .reversed: return "Reversed"
        case .provisional: return "Pending"
        case .verified: return "Posted"
        case .excluded: return "Excluded"
        }
    }

    /// Kind label in detail (live.js:990): Refund / Charity gift /
    /// Transfer / Transaction. (Thin wrapper over the kit
    /// `TransactionTitles`, build 50.)
    public static func kindLabel(for transaction: Transaction) -> String {
        TransactionTitles.kindLabel(for: transaction)
    }

    /// Kind display name for the expanded detail's "Type" row
    /// (build 65, owner Nov 23, 2026): the SAME labels the
    /// Actions sheet uses (`TransactionActionsSheet.kindLabel` —
    /// "Purchase", not "Spending", owner Nov 22, 2026), so the
    /// detail and the sheet never disagree. `kindLabel(for:)`
    /// above is NOT used here — it only distinguishes Refund /
    /// Charity gift / Transfer / Transaction (live.js:990) and
    /// collapses charge / income / fund charge / payment /
    /// cashback / other to "Transaction". Charity reads "Tzedaka"
    /// (the default fund name — the detail has no custom fund
    /// name handy; the Actions sheet passes the household's
    /// custom name when it has it).
    public static func typeLabel(for transaction: Transaction) -> String {
        switch transaction.kind {
        case .charge: return "Purchase"
        case .refund: return "Refund"
        case .fundCharge: return "Fund Charge"
        case .transfer: return "Transfer"
        case .payment: return "Payment"
        case .cashback: return "Cashback"
        case .income: return "Income"
        case .charity: return "Tzedaka"
        case .expense: return "Expense"
        case .other: return "Other"
        }
    }

    /// Search words for a row's type (Dec 5, 2026 — search by
    /// type): the Actions-sheet type label (`typeLabel` above)
    /// plus the stored kind, plus the words the label misses —
    /// "charity" for a Tzedaka row (the label reads Tzedaka) and
    /// "cash back" for a Cashback row (the label has no space).
    /// `kindLabel` is deliberately NOT here: it collapses most
    /// kinds to "Transaction", which would make "transaction"
    /// match nearly every row.
    public static func kindSearchWords(for transaction: Transaction) -> [String] {
        var words = [typeLabel(for: transaction), transaction.kind.rawValue]
        if transaction.kind == .charity { words.append("charity") }
        if transaction.kind == .cashback { words.append("cash back") }
        return words
    }

    /// Source labels, display only (live.js:347): Bank / By hand /
    /// File / Email (renamed from "Email alert", owner Nov 11, 2026).
    /// Restored (build 44, change 2): a bank-dropped row restored
    /// from Trash with no prior state — "Restored", never "Bank".
    public static func sourceLabel(for source: TransactionSource) -> String {
        switch source {
        case .plaid: return "Bank"
        case .manual: return "By hand"
        case .csv: return "File"
        case .amexAlert: return "Email"
        case .restored: return "Restored"
        }
    }

    /// Card label (live.js:989, 1040): just the last 4 — owner,
    /// Nov 27, 2026 (item 9): the "••" before the digits was ugly,
    /// so it is gone ("Yesterday · 1005", never "••1005"). Charity
    /// cash gifts show "Cash / no card", never "0000".
    public static func cardLabel(for transaction: Transaction) -> String {
        if transaction.kind == .charity, transaction.cardSuffix == "0000" {
            return "Cash / no card"
        }
        return transaction.cardSuffix
    }

    /// One chip label for the From/To date range: "Nov 8 – Nov 14"
    /// for a range, just "Nov 8" when both bounds are the same date,
    /// "From Nov 8" / "To Nov 14" for a single bound; nil when no
    /// date filter is set.
    public static func dateRangeChipLabel(from fromDate: String, to toDate: String) -> String? {
        if fromDate.isEmpty, toDate.isEmpty { return nil }
        if !fromDate.isEmpty, !toDate.isEmpty {
            if fromDate == toDate { return fmtShort(fromDate) }
            return "\(fmtShort(fromDate)) – \(fmtShort(toDate))"
        }
        if !fromDate.isEmpty { return "From \(fmtShort(fromDate))" }
        return "To \(fmtShort(toDate))"
    }
}

// MARK: - Client-side list filtering (live.js:786-830)

/// The Transactions status filter values (live.js §7.3).
/// Spending + Extra Fund are native-only (owner, Nov 15, 2026):
/// Spending is the regular weekly-budget spending (kind `charge`);
/// Extra Fund is the rows the fund covered (kind `fund_charge` —
/// "Extra Fund spending", AuditFormatting.swift:218 — a charge
/// covered by the fund stops counting toward weekly spending).
public enum TransactionStatusFilter: String, Equatable, CaseIterable {
    case all
    case charity
    case spending
    case extraFund
    case pending
    case posted
    case refunds
    /// Build 155 (owner, Dec 8, 2026 — "No income filter"): the
    /// income rows had no status of their own — the Filters sheet
    /// offered every other kind-ish status but not Income. Offered
    /// in the picker like the other statuses (unlike .tzedaka,
    /// which the picker filters out).
    case income
    /// Build 140 (owner, Dec 2, 2026 — Excluded filter): the rows
    /// every other status hides — excluded / Trash rows only.
    /// Offered in the Filters sheet picker like the other
    /// statuses (unlike .tzedaka, which the picker filters out).
    case excluded
    /// Build 65 (Tzedaka sheet pre-filter): the rows behind the
    /// Tzedaka numbers — gifts given (kind .charity) only, all
    /// time. Build 70 (owner, Nov 24, 2026): income rows that
    /// accrued charity no longer match — the filter is a clean
    /// list of his donations. NOT offered in the Filters sheet
    /// picker — the picker filters it out of `allCases`.
    case tzedaka

    public var label: String {
        switch self {
        case .all: return "All transactions"
        case .charity: return "Charity gifts"
        case .spending: return "Spending"
        case .extraFund: return "Extra Fund"
        case .pending: return "Pending"
        case .posted: return "Posted"
        case .refunds: return "Refunds"
        /// Build 155 (owner, Dec 8, 2026 — "No income filter"): the
        /// income rows had no status of their own — the Filters sheet
        /// offered every other kind-ish status but not Income.
        case .income: return "Income"
        case .excluded: return "Excluded"
        case .tzedaka: return "Tzedaka"
        }
    }

    /// The label to SHOW (build 37 — fund rename, owner Nov 16,
    /// 2026): the fund cases use the household's custom fund name
    /// when one is stored (Spending / Extra Fund / Charity gifts),
    /// else the default above. The custom name is shown exactly as
    /// typed. Reads the same `appState.fundNames` source as Funds
    /// and Home.
    public func label(customNames: [String: String]) -> String {
        switch self {
        case .charity:
            return "\(FundSectionID.charity.displayName(customNames: customNames)) gifts"
        case .spending:
            return FundSectionID.spending.displayName(customNames: customNames)
        case .extraFund:
            return FundSectionID.fund.displayName(customNames: customNames)
        case .tzedaka:
            return FundSectionID.charity.displayName(customNames: customNames)
        default:
            return label
        }
    }
}

/// Sort field + direction (live.js:823-833). Amount sort is by
/// absolute value; the direction button shows arrow AND words.
public enum TransactionSort: String, Equatable, CaseIterable {
    case dateDesc = "date-desc"
    case dateAsc = "date-asc"
    case amountDesc = "amount-desc"
    case amountAsc = "amount-asc"

    /// Menu label for the single Sort picker (one control, all four
    /// options): short labels (owner, Nov 15, 2026) — "Newest" /
    /// "Oldest" / "High to low" / "Low to high".
    public var label: String {
        switch self {
        case .dateDesc: return "Newest"
        case .dateAsc: return "Oldest"
        case .amountDesc: return "High to low"
        case .amountAsc: return "Low to high"
        }
    }

    public var field: String { rawValue.hasPrefix("amount") ? "amount" : "date" }
    public var isAscending: Bool { rawValue.hasSuffix("asc") }

    /// "↓ Newest First" / "↑ Oldest First" / "↓ Largest first" /
    /// "↑ Smallest first" (live.js:829-833).
    public var directionLabel: String {
        switch self {
        case .dateAsc: return "↑ Oldest First"
        case .amountDesc: return "↓ Largest first"
        case .amountAsc: return "↑ Smallest first"
        case .dateDesc: return "↓ Newest First"
        }
    }

    public func toggledDirection() -> TransactionSort {
        switch self {
        case .dateDesc: return .dateAsc
        case .dateAsc: return .dateDesc
        case .amountDesc: return .amountAsc
        case .amountAsc: return .amountDesc
        }
    }

    public func withField(_ field: String) -> TransactionSort {
        if field == "amount" { return isAscending ? .amountAsc : .amountDesc }
        return isAscending ? .dateAsc : .dateDesc
    }
}

/// The single "When" choice (Filters rethink, Nov 11, 2026 — owner:
/// one button + one calendar, tap a start date then an end date).
/// It replaces the three overlapping date controls (month dropdown,
/// "This week" toggle, From/To fields): the sheet offers This Week /
/// This Month / a custom range, and Clear returns to unfiltered
/// (no All Time pick). The stored filter keeps its old fields
/// (`month` / `weekOnly` / `fromDate` / `toDate`); this enum is the
/// one presentation of them, mapped both ways below.
public enum WhenSelection: Equatable {
    case allTime
    case thisWeek
    case thisMonth
    case custom(from: String, to: String)

    /// Plain label for the When button: "Choose Dates" when no
    /// range is set (T-P2-15 — the quick picks no longer offer All
    /// Time) / "This Week" / "This Month" / "Nov 8 – Nov 14"
    /// (one-sided range: "From Nov 8" / "To Nov 14").
    public var label: String {
        switch self {
        case .allTime: return "Choose Dates"
        case .thisWeek: return "This Week"
        case .thisMonth: return "This Month"
        case .custom(let from, let to):
            return TransactionFormatting.dateRangeChipLabel(from: from, to: to) ?? "Custom Range"
        }
    }
}

/// The full filter set for the Transactions list. Filters combine
/// (AND): status + month + card + week + From/To + min/max + search.
/// Applied client-side to the loaded page — the server list is the
/// whole household history page (live.js:751-756).
public struct TransactionFilters: Equatable {
    public var status: TransactionStatusFilter = .all
    /// One event fund, or nil for any fund (Dec 5, 2026 — Item C,
    /// Half 1): the fund filter — the row belongs to the fund
    /// exactly when `eventFundId` matches. The name rides along
    /// for the chip label; the id is the match. Composes with the
    /// status above (the Filters sheet clears a kind-ish status
    /// when a fund is picked, so the two never contradict; a
    /// state-ish status composes). An ended fund's rows stay
    /// visible under All — only its filter entry drops off.
    public var eventFundId: UUID? = nil
    public var eventFundName: String? = nil
    /// Transaction kind, or nil for any kind (build 61 — export
    /// filter picker, owner Nov 22, 2026: "what kind of
    /// transaction"). The list's `status` covers only a few kinds
    /// (refunds / charity / spending / extra fund); a kind pick
    /// covers all eight concrete kinds (charge / refund / fund
    /// charge / payment / cashback / transfer / income / charity).
    /// `.other` rows match only under "any kind" — the picker
    /// never offers an open-ended kind.
    public var kind: TransactionKind? = nil
    /// `YYYY-MM`, or "all".
    public var month: String = "all"
    /// Card suffix, or "all".
    public var card: String = "all"
    public var weekOnly: Bool = false
    /// `YYYY-MM-DD`, empty = no bound.
    public var fromDate: String = ""
    /// `YYYY-MM-DD`, empty = no bound.
    public var toDate: String = ""
    /// Signed cents; nil = no limit.
    public var minCents: Int? = nil
    /// Signed cents; nil = no limit.
    public var maxCents: Int? = nil
    /// P2P payments only (owner, Nov 29, 2026): when true, the
    /// list shows only P2P payments — Zelle, PayPal, Venmo,
    /// Cash App — by payment method, regardless of kind or
    /// classification. The P2P tag is the payment method, not
    /// the kind, so a P2P payment keeps its tag when reclassified
    /// (purchase / income / excluded) and still matches here.
    /// Combines (AND) with the other filters (status / kind /
    /// date / card / amount / search).
    public var p2pOnly: Bool = false
    public var search: String = ""
    public var sort: TransactionSort = .dateDesc

    public init() {}

    /// min > max is a validation state, not an empty result (live.js:813).
    public var amountRangeInvalid: Bool {
        guard let minCents, let maxCents else { return false }
        return minCents > maxCents
    }

    /// True when any search or filter is active (drives the
    /// no-match empty copy).
    public var isSearchOrFilterActive: Bool {
        status != .all || eventFundId != nil || kind != nil || month != "all" || card != "all" || weekOnly
            || !fromDate.isEmpty || !toDate.isEmpty
            || minCents != nil || maxCents != nil
            || p2pOnly
            || !search.trimmingCharacters(in: .whitespaces).isEmpty
    }

    /// Active-filter chips: (key, label) pairs; tapping a chip clears
    /// only that filter (live.js §7.1). The From/To date range is ONE
    /// chip ("Nov 8 – Nov 14"), never two — tapping it clears both
    /// dates.
    public var activeChips: [(key: String, label: String)] {
        activeChips(customNames: [:])
    }

    /// Active-filter chips with custom fund names (build 37 — fund
    /// rename, owner Nov 16, 2026): same as `activeChips` but the
    /// status chip uses the household's custom fund name when one is
    /// stored, so a renamed fund reads right in the chip too.
    public func activeChips(customNames: [String: String]) -> [(key: String, label: String)] {
        var chips: [(String, String)] = []
        if status != .all { chips.append(("status", status.label(customNames: customNames))) }
        // Fund (Dec 5, 2026 — Item C): one chip for the fund
        // filter, labelled with the fund's name, right after the
        // status chip — the two never sit together (the sheet
        // clears one when the other is picked), so at most one
        // of them shows.
        if eventFundId != nil { chips.append(("fund", eventFundName ?? "Fund")) }
        // Kind (build 61 — export filter picker): the picked kind
        // reads by its export name ("Fund Charge", not the raw
        // enum), right after the status chip.
        if let kind { chips.append(("kind", TransactionExport.kindName(forKind: kind))) }
        if card != "all" { chips.append(("card", card)) }
        // ONE date chip at most, from the single "When" choice —
        // never a "From" chip and a "To" chip, never a week chip
        // beside a month chip.
        switch whenSelection {
        case .allTime: break
        case .thisWeek: chips.append(("when", "This Week"))
        case .thisMonth: chips.append(("when", "This Month"))
        case .custom(let from, let to):
            if let rangeLabel = TransactionFormatting.dateRangeChipLabel(from: from, to: to) {
                chips.append(("when", rangeLabel))
            }
        }
        if let minCents { chips.append(("min", "Min \(TransactionFormatting.formatCents(minCents))")) }
        if let maxCents { chips.append(("max", "Max \(TransactionFormatting.formatCents(maxCents))")) }
        // P2P (owner, Nov 29, 2026): one chip for the payment-method
        // filter — "P2P" covers Zelle, PayPal, Venmo and Cash App
        // together, so there is one chip, not one per method.
        if p2pOnly { chips.append(("p2p", "P2P")) }
        if !search.trimmingCharacters(in: .whitespaces).isEmpty {
            chips.append(("search", "“\(search.trimmingCharacters(in: .whitespaces))”"))
        }
        return chips
    }

    public mutating func clearChip(_ key: String) {
        switch key {
        case "status": status = .all
        case "fund": eventFundId = nil; eventFundName = nil
        case "kind": kind = nil
        case "month": month = "all"
        case "card": card = "all"
        case "p2p": p2pOnly = false
        case "week": weekOnly = false
        case "when": setWhenSelection(.allTime)
        case "range": fromDate = ""; toDate = ""
        case "from": fromDate = ""
        case "to": toDate = ""
        case "min": minCents = nil
        case "max": maxCents = nil
        case "search": search = ""
        default: break
        }
    }

    /// "This week" and a custom From/To range are one choice, never
    /// both: turning This week on clears the dates; setting a date
    /// turns This week off. The filter sheet keeps its draft in
    /// agreement the same way; these helpers keep the applied
    /// filter in agreement too.
    public mutating func setWeekOnly(_ on: Bool) {
        weekOnly = on
        if on { fromDate = ""; toDate = "" }
    }

    public mutating func setFromDate(_ date: String) {
        fromDate = date
        if !date.isEmpty { weekOnly = false }
    }

    public mutating func setToDate(_ date: String) {
        toDate = date
        if !date.isEmpty { weekOnly = false }
    }

    /// Pick a kind (build 61 — export filter picker): the kind
    /// subsumes the kind-ish statuses, so picking one clears a
    /// kind-ish status (refunds / charity / spending / extra fund /
    /// income) — otherwise kind + status AND to an empty set (a kind
    /// of Income with a Spending status matches nothing, and the user
    /// sees an empty export for a pick that should match). A
    /// state-ish status (pending / posted / excluded) composes
    /// with a kind and is left alone; picking "All kinds" (nil)
    /// leaves the status alone too.
    public mutating func setKind(_ kind: TransactionKind?) {
        self.kind = kind
        if kind != nil {
            switch status {
            case .refunds, .charity, .spending, .extraFund, .income, .tzedaka: status = .all
            case .all, .pending, .posted, .excluded: break
            }
        }
    }

    /// The stored date fields as the single "When" choice. A stored
    /// past month has no place in the single control, so it reads as
    /// its custom range (same dates, same effect — only the
    /// presentation changes).
    public var whenSelection: WhenSelection {
        if weekOnly { return .thisWeek }
        if !fromDate.isEmpty || !toDate.isEmpty { return .custom(from: fromDate, to: toDate) }
        if month != "all" {
            if month == TransactionFormatting.currentMonthString() { return .thisMonth }
            let bounds = TransactionFormatting.monthBounds(month)
            return .custom(from: bounds.start, to: bounds.end)
        }
        return .allTime
    }

    /// Write a "When" choice into the stored date fields. One choice
    /// only: a new choice clears the other three, so the filter can
    /// never hold This week ON with dates set (the old contradiction).
    public mutating func setWhenSelection(_ selection: WhenSelection) {
        switch selection {
        case .allTime:
            weekOnly = false
            month = "all"
            fromDate = ""
            toDate = ""
        case .thisWeek:
            month = "all"
            setWeekOnly(true)
        case .thisMonth:
            weekOnly = false
            fromDate = ""
            toDate = ""
            month = TransactionFormatting.currentMonthString()
        case .custom(let from, let to):
            month = "all"
            setFromDate(from)
            setToDate(to)
        }
    }

    /// Apply all filters to the loaded page (live.js:798-830).
    /// Excluded rows appear under All (owner, Dec 9, 2026 —
    /// "Excluded transactions should still show up on
    /// transactions list.. just should be clear that they are
    /// excluded.."), clearly marked: the row reads "Excluded" in
    /// the state slot (`stateWord`) and the amount renders in
    /// the Excluded grey (`amountDisplay`). The list total is
    /// the signed sum of all shown rows, excluded included
    /// (owner, Dec 14, 2026 — see `shownTotal`), so count and
    /// total always cover the same rows. Under
    /// any other status the old guard stands — an excluded row
    /// appears only under All, under .excluded, or (P2P) under
    /// the P2P filter (owner, Nov 29, 2026): the P2P tag is the
    /// payment method, independent of classification, so an
    /// excluded P2P payment still matches the P2P filter and
    /// shows. The trash guard below is relaxed for a P2P row
    /// while `p2pOnly` is on; non-P2P trash is still excluded
    /// under those statuses, and when the filter is off the
    /// trash guard is unchanged.
    /// Build 140 (owner, Dec 2, 2026 — Excluded filter): under
    /// status .excluded the guard INVERTS — only trash rows show,
    /// of any kind, so the excluded rows are findable without
    /// opening Trash.
    public func apply(to transactions: [Transaction]) -> [Transaction] {
        apply(to: transactions, displayNames: [:], fundNames: [:])
    }

    /// Same filtering, but the search also matches the resolved
    /// display name (owner, Dec 2, 2026 — display follows
    /// aliases): a row that READS as XFINITY must be found by
    /// searching "xfinity", even though its stored merchant is
    /// COMCAST. `displayNames` maps transaction id → resolved
    /// title (the caller builds it from its rules + aliases); an
    /// absent entry matches on the stored merchant only, as
    /// before. Dec 5, 2026 (owner — search by fund / type):
    /// `fundNames` maps transaction id → the fund the row belongs
    /// to (the event fund's name, e.g. "Chanuka", or the main
    /// fund — Spending / Tzedaka / Extra Spending); the query
    /// also matches the row's type (Refund / Payment / Transfer /
    /// Income / Tzedaka / Purchase / Fund Charge / Cashback /
    /// Expense). The plain `apply(to:)` above is this with no maps.
    public func apply(to transactions: [Transaction], displayNames: [UUID: String] = [:], fundNames: [UUID: String] = [:]) -> [Transaction] {
        if amountRangeInvalid { return [] }
        let query = search.trimmingCharacters(in: .whitespaces).lowercased()
        // Speed (Dec 15, 2026): week bounds (Calendar +
        // formatters) only when the week filter is on.
        let week = weekOnly ? TransactionFormatting.currentWeekBounds() : (start: "", end: "")
        let filtered = transactions.filter { tx in
            // Auto-merged email shells (owner, Dec 14, 2026) are
            // backend only: hidden from Transactions entirely —
            // All, search, every filter including Excluded and
            // P2P. The guard sits at this shared seam, before
            // every other test, so no filter combination (and
            // no sibling search change) can resurrect a shell.
            // The bank row carries the purchase; the count and
            // total never see the shell.
            guard !tx.isAutoMergedShell else { return false }
            // P2P (owner, Nov 29, 2026): the payment-method tag
            // (`TransactionIconLookup.isP2P` — the same detection
            // the icon uses, so the two can never disagree). When
            // the filter is on, only P2P rows match, and the trash
            // guard does not apply to them — an excluded P2P
            // payment still shows. When it is off, the trash guard
            // is exactly as before. Server marker ("do it all"):
            // the row's `p2p_method` wins over the merchant name,
            // so a clean-name Zelle row ("CHONI MARASOW", marker
            // 'zelle') matches the filter; a nil marker falls
            // back to the name match exactly as before.
            // Speed (Dec 15, 2026): the P2P keyword scan only
            // runs when the P2P filter is actually on.
            let isP2PRow = p2pOnly && TransactionIconLookup.isP2P(merchant: tx.merchant, marker: tx.p2pMethod)
            if status == .excluded {
                // A1 (audit, Dec 14, 2026): the Excluded status
                // requires trash regardless of the P2P toggle —
                // Excluded + P2P used to leak live P2P rows in.
                guard tx.isInTrash else { return false }
                if p2pOnly { guard isP2PRow else { return false } }
            } else if p2pOnly {
                guard isP2PRow else { return false }
            } else if status == .all {
                // Dec 9, 2026 (owner): excluded rows still show
                // under All — no trash guard here. The row marks
                // them itself ("Excluded" in the state slot, grey
                // amount); the list total sums shown rows,
                // excluded included (see `shownTotal`).
            } else {
                guard !tx.isInTrash else { return false }
            }
            switch status {
            case .pending: guard tx.state == .provisional else { return false }
            case .posted: guard tx.state == .verified else { return false }
            case .refunds: guard tx.kind == .refund else { return false }
            case .charity: guard tx.kind == .charity else { return false }
            // Build 155 (owner, Dec 8, 2026 — "No income filter"):
            // income rows only — like the other kind-ish statuses.
            // Income rows carry no event fund, and the Filters
            // sheet clears the fund pick when a status is picked
            // (see TransactionsView apply), so the two never
            // contradict here.
            case .income: guard tx.kind == .income else { return false }
            // Spending (owner, Dec 1, 2026 — the Chanuka rows):
            // a charge tagged to an event fund counts against
            // the fund, not weekly spending — spendingTotal
            // already counts it 0 — so it must not appear under
            // the Spending filter either. Otherwise the list and
            // the count include it while the total excludes it
            // and the screen contradicts itself (Nov 29 – Dec 5
            // read 13 rows / $230.68: the 13 charges sum to
            // $500.36, the two fund rows to $269.68). Fund-tagged
            // rows stay visible under All / no filter and under
            // their fund.
            case .spending: guard tx.kind == .charge, tx.eventFundId == nil else { return false }
            case .extraFund: guard tx.kind == .fundCharge else { return false }
            // Build 70 (owner, Nov 24, 2026): the Tzedaka filter
            // shows ONLY actual Tzedaka transactions (kind
            // .charity — the donations/gifts themselves), so it is
            // a way to see all of his donations. Income rows that
            // generated a charity accrual are NOT included — the
            // build-65 rule that added them (gifts PLUS income
            // rows that accrued charity) is gone: the Cheder
            // direct-deposit income and the $3,500 check deposit
            // polluted the list and inflated the total. The plain
            // .charity status matches gifts only, same as here.
            case .tzedaka: guard tx.kind == .charity else { return false }
            // Build 140: the Excluded filter shows trash rows of
            // ANY kind — the inverted trash guard above already
            // selected them, so no further test here.
            case .excluded: break
            case .all: break
            }
            // Fund (Dec 5, 2026 — Item C): the row belongs to the
            // fund exactly when its eventFundId matches. Composes
            // with the status above — the sheet clears a kind-ish
            // status when a fund is picked, so the two cannot
            // contradict; a state-ish status (pending / posted)
            // composes with a fund.
            if let fundId = eventFundId, tx.eventFundId != fundId { return false }
            // Kind (build 61 — export filter picker): an AND with
            // the status above — a kind pick already clears a
            // kind-ish status (see setKind), so the two cannot
            // contradict; a state-ish status (pending / posted)
            // composes with a kind.
            if let kind, tx.kind != kind { return false }
            if month != "all", !tx.date.hasPrefix(month) { return false }
            if card != "all", tx.cardSuffix != card { return false }
            if weekOnly, !(tx.date >= week.start && tx.date <= week.end) { return false }
            if !fromDate.isEmpty, tx.date < fromDate { return false }
            if !toDate.isEmpty, tx.date > toDate { return false }
            if let minCents, tx.amountCents < minCents { return false }
            if let maxCents, tx.amountCents > maxCents { return false }
            if !query.isEmpty {
                // Owner, Dec 14, 2026 — search rules (see
                // SearchMatch): every query WORD must match
                // somewhere (AND, any order), and a word
                // matches only as a case-insensitive substring
                // of a searched field. "avraham" can therefore
                // never flag CHABAD GIRLS HIGH SCHOOL, while
                // "avra" and "friedman avraham" still find
                // AVRAHAM FRIEDMAN. Searched fields: stored
                // merchant, resolved display name, ISO date
                // (2026-12-14 — the rendered "Today" / "Dec 4"
                // label is NEVER searched or highlighted),
                // formatted amount, amount digits ("7000"
                // finds $7,000.00), merchant/display digits,
                // card suffix, fund name, and type words.
                // Fund/type labels also match when the word
                // starts with the whole label of 3+ letters
                // ("chanukah" → Chanuka, "refunds" → Refund);
                // "extra spending" still cannot match the
                // plain Spending fund, because the word
                // "extra" matches nothing on that row.
                let displayName = displayNames[tx.id] ?? ""
                let fundText = fundNames[tx.id] ?? ""
                let kindWords = TransactionFormatting.kindSearchWords(for: tx)
                let plainFields = [
                    tx.merchant,
                    displayName,
                    tx.date,
                    TransactionFormatting.formatCents(tx.amountCents),
                    String(abs(tx.amountCents)),
                    tx.merchant.filter { $0.isNumber },
                    displayName.filter { $0.isNumber },
                    tx.cardSuffix,
                ]
                let everyWordMatches = SearchMatch.tokens(query).allSatisfy { word in
                    SearchMatch.matches(query: word, fields: plainFields)
                        || SearchMatch.matchesLabel(word: word, label: fundText)
                        || kindWords.contains { SearchMatch.matchesLabel(word: word, label: $0) }
                }
                guard everyWordMatches else { return false }
            }
            return true
        }
        return sortTransactions(filtered)
    }

    public func sortTransactions(_ transactions: [Transaction]) -> [Transaction] {
        switch sort {
        case .dateDesc:
            // Build 48 (owner, Nov 19, 2026 — "very important"):
            // newest first is the base/default, and a newly added
            // transaction must pop up at the top. Date alone is NOT
            // a total order: rows sharing a date kept the server's
            // `id DESC` order (a random UUID), so a just-added row
            // landed at a random spot inside its date group and the
            // list read as scrambled / alphabetical by merchant.
            // Tie-break on createdAt, newest created first — a
            // just-added row has the newest createdAt, so it lands
            // at the top of its date group (and, for today, the top
            // of the list). createdAt is an ISO timestamp string;
            // lexicographic comparison is the codebase's existing
            // pattern for it (Funds activity feed, pending top-ups).
            return transactions.sorted {
                if $0.date != $1.date { return $0.date > $1.date }
                return $0.createdAt > $1.createdAt
            }
        case .dateAsc:
            return transactions.sorted {
                if $0.date != $1.date { return $0.date < $1.date }
                return $0.createdAt < $1.createdAt
            }
        case .amountDesc:
            return transactions.sorted {
                if abs($0.amountCents) != abs($1.amountCents) {
                    return abs($0.amountCents) > abs($1.amountCents)
                }
                if $0.date != $1.date { return $0.date > $1.date }
                return $0.createdAt > $1.createdAt
            }
        case .amountAsc:
            return transactions.sorted {
                if abs($0.amountCents) != abs($1.amountCents) {
                    return abs($0.amountCents) < abs($1.amountCents)
                }
                if $0.date != $1.date { return $0.date > $1.date }
                return $0.createdAt > $1.createdAt
            }
        }
    }

    /// The list total (owner, Dec 14, 2026): the signed sum of
    /// ALL shown rows, excluded included — a list total, not a
    /// spending-math total. The owner's screenshot: search
    /// "avraham" showed six transfer rows summing to +$5,100
    /// (three of them excluded) while the header read
    /// "Total $0.00", because the old total counted net
    /// spending only and transfers/excluded rows contribute 0
    /// there. Count and total now cover the same rows, so the
    /// header always reconciles with what is on screen: money
    /// out is stored positive and money in negative, so the
    /// signed sum reads through `MoneyFormat.netTotalText`
    /// (a negative sum is money in overall, "+$5,100.00").
    /// Auto-merged shells are hidden from the list entirely
    /// (backend only), so they are in neither count nor total;
    /// the filter here is belt-and-braces for a caller handing
    /// one in directly.
    ///
    /// Week mode is the one exception, and it does not use
    /// this: its header is the week's netted spending figure
    /// (`WeekTransactionsNetting.spendingTotal` — linked
    /// refunds netted, split charges at their Spending part),
    /// labeled "Spent" on the count line so the two meanings
    /// never share one label. Tzedaka mode needs no exception:
    /// its shown rows are the gifts, and their plain sum is
    /// the gifts total.
    public static func shownTotal(for shown: [Transaction]) -> Int {
        shown.filter { !$0.isAutoMergedShell }
            .reduce(0) { $0 + $1.amountCents }
    }

    /// Months present in the loaded page, newest first.
    public static func months(in transactions: [Transaction]) -> [String] {
        Array(Set(transactions.map { String($0.date.prefix(7)) })).sorted().reversed()
    }

    /// Card suffixes present in the loaded page, sorted.
    public static func cards(in transactions: [Transaction]) -> [String] {
        Array(Set(transactions.map(\.cardSuffix))).sorted()
    }
}

/// Refund-link candidate picker rules (owner, Dec 15, 2026 —
/// "the link to purchase only shows a limited amount of
/// transaction from that merchant, you should be able to search
/// other transactions or load more or filter"): the picker pages
/// the whole history, toggles Same merchant / All merchants,
/// searches merchant/amount/date, and pins exact-amount
/// candidates first, labeled "Same amount". Pure logic here so
/// the sheet, the view model, and the tests share one rule set.
public enum RefundLinkCandidates {

    /// Which merchants the picker shows. Same merchant is the
    /// default (the refund's merchant stem); All merchants drops
    /// the stem so a purchase under a different name is findable.
    public enum Scope: String, CaseIterable, Hashable {
        case sameMerchant
        case allMerchants
    }

    /// Rows per Load More page.
    public static let pageSize = 25

    /// The merchant stem for the Same merchant scope: the first
    /// word of the merchant, used as an `ilike %stem%` match.
    public static func merchantStem(for merchant: String) -> String? {
        let cleaned = merchant.trimmingCharacters(in: .whitespaces)
        guard !cleaned.isEmpty else { return nil }
        let first = cleaned.split(separator: " ").first.map(String.init) ?? cleaned
        return first.isEmpty ? nil : first
    }

    /// True when the purchase amount exactly equals the refund
    /// amount (refunds store negative cents, purchases positive,
    /// so compare magnitudes).
    public static func isExactAmount(_ purchase: Transaction, refundAmountCents: Int) -> Bool {
        abs(purchase.amountCents) == abs(refundAmountCents)
    }

    /// Picker order: exact-amount candidates first, then newest
    /// first (date, then createdAt, then id — a total order, so
    /// paging never reshuffles rows already shown).
    public static func sorted(_ candidates: [Transaction], refundAmountCents: Int) -> [Transaction] {
        candidates.sorted { a, b in
            let aExact = isExactAmount(a, refundAmountCents: refundAmountCents)
            let bExact = isExactAmount(b, refundAmountCents: refundAmountCents)
            if aExact != bExact { return aExact }
            if a.date != b.date { return a.date > b.date }
            if a.createdAt != b.createdAt { return a.createdAt > b.createdAt }
            return a.id.uuidString > b.id.uuidString
        }
    }

    /// Search match for one candidate: the shared SearchMatch
    /// rules (every word a case-insensitive substring, AND) over
    /// merchant, resolved display name, ISO date, formatted
    /// amount, amount digits, and card suffix. The rendered
    /// "Dec 4" label is never searched, same as Transactions.
    public static func matches(_ purchase: Transaction, query: String, displayName: String) -> Bool {
        SearchMatch.matches(query: query, fields: [
            purchase.merchant,
            displayName,
            purchase.date,
            TransactionFormatting.formatCents(purchase.amountCents),
            String(abs(purchase.amountCents)),
            purchase.cardSuffix,
        ])
    }

    /// The rows the picker shows: deduped by id (the pinned
    /// exact-amount fetch overlaps the paged fetch), search
    /// filtered, exact-amount first then newest first.
    public static func visible(
        _ candidates: [Transaction],
        query: String,
        refundAmountCents: Int,
        displayName: (Transaction) -> String
    ) -> [Transaction] {
        var seen: Set<UUID> = []
        let unique = candidates.filter { seen.insert($0.id).inserted }
        let filtered = unique.filter {
            matches($0, query: query, displayName: displayName($0))
        }
        return sorted(filtered, refundAmountCents: refundAmountCents)
    }
}
