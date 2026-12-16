// OnBudgetKit — MoneyFormat.swift
//
// Display formatting ported from the live web app (v66), so screens
// render exactly what the web renders. Pure Foundation — no SwiftUI,
// no network — so it is unit-tested in this package.
//
// Sources: `formatCents` / `fmtLong` / `fmtDateTime` (live.js),
// `parseDollarsStrict` (live.js:52-60), `formatCentsHtml` cents span
// (live.js:3651-3659 — the app renders dollars + a smaller cents span;
// this helper returns the plain string; screens split it if needed).

import Foundation

/// Money + date display formatting for the live web v66 clone.
public enum MoneyFormat {
    private static let monthShort = [
        "Jan", "Feb", "Mar", "Apr", "May", "Jun",
        "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
    ]

    // Speed (owner, Dec 15, 2026 — no lagging): cached
    // formatters. These helpers run per row / per week-math
    // call; allocating a DateFormatter each time is the
    // classic main-thread tax. Configured once, thread-safe
    // for parse/format thereafter.
    private static func makeFormatter(
        _ format: String, locale: String, timeZone: TimeZone?
    ) -> DateFormatter {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: locale)
        formatter.dateFormat = format
        formatter.timeZone = timeZone
        return formatter
    }
    private static let utcDayFormatter = makeFormatter(
        "yyyy-MM-dd", locale: "en_US_POSIX",
        timeZone: TimeZone(secondsFromGMT: 0))
    private static let nyDayFormatter = makeFormatter(
        "yyyy-MM-dd", locale: "en_US_POSIX",
        timeZone: TimeZone(identifier: "America/New_York"))
    private static let utcMonthFormatter = makeFormatter(
        "MMM", locale: "en_US_POSIX",
        timeZone: TimeZone(secondsFromGMT: 0))
    private static let nyDateTimeFormatter = makeFormatter(
        "MMM d, h:mm a", locale: "en_US",
        timeZone: TimeZone(identifier: "America/New_York"))
    private nonisolated(unsafe) static let isoFractionalFormatter: ISO8601DateFormatter = {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }()
    private nonisolated(unsafe) static let isoFormatter = ISO8601DateFormatter()

    /// Plain `$1,234.56`; negative renders as `-$X` (engine.mjs:350).
    /// A confirmed zero is `$0.00`, never a dash.
    public static func formatCents(_ cents: Int) -> String {
        string(cents: cents)
    }

    /// `string(cents:)` is the Auth/Home spelling of `formatCents`
    /// (same output); kept so the app target has one money type.
    public static func string(cents: Int) -> String {
        let negative = cents < 0
        let absolute = abs(cents)
        let dollars = absolute / 100
        let remainder = absolute % 100
        var grouped = ""
        var remaining = dollars
        repeat {
            let chunk = remaining % 1000
            remaining /= 1000
            let chunkText = remaining > 0
                ? String(format: "%03d", chunk)
                : String(chunk)
            grouped = grouped.isEmpty ? chunkText : chunkText + "," + grouped
        } while remaining > 0
        let centsText = String(format: "%02d", remainder)
        return (negative ? "-" : "") + "$" + grouped + "." + centsText
    }

    /// Whole dollars, no cents: `$394` (39365 cents rounds to 394).
    /// Widget-only (owner, Nov 15, 2026 — the widget shows whole
    /// dollars; the app keeps cents everywhere else). Rounds half
    /// up; negative renders as `-$X`.
    public static func wholeDollars(cents: Int) -> String {
        let negative = cents < 0
        let absolute = abs(cents)
        let dollars = (absolute + 50) / 100
        var grouped = ""
        var remaining = dollars
        repeat {
            let chunk = remaining % 1000
            remaining /= 1000
            let chunkText = remaining > 0
                ? String(format: "%03d", chunk)
                : String(chunk)
            grouped = grouped.isEmpty ? chunkText : chunkText + "," + grouped
        } while remaining > 0
        return (negative ? "-" : "") + "$" + grouped
    }

    /// The dollars part and the cents part separately, so the hero can
    /// render cents smaller (formatCentsHtml, live.js:3651-3659).
    public static func parts(cents: Int) -> (sign: String, dollars: String, cents: String) {
        let sign = cents < 0 ? "-" : ""
        let absolute = abs(cents)
        let dollars = absolute / 100
        let remainder = absolute % 100
        var grouped = ""
        var remaining = dollars
        repeat {
            let chunk = remaining % 1000
            remaining /= 1000
            let chunkText = remaining > 0
                ? String(format: "%03d", chunk)
                : String(chunk)
            grouped = grouped.isEmpty ? chunkText : chunkText + "," + grouped
        } while remaining > 0
        return (sign, grouped, String(format: "%02d", remainder))
    }

    /// Signed display for a stat-card face: negative stays signed
    /// (a charity "ahead by" reads as a negative remaining figure).
    public static func signedString(cents: Int) -> String { string(cents: cents) }

    /// Display text for a transaction amount under the one shared
    /// kind rule (owner, Nov 12, 2026): money-in kinds (income /
    /// refund / cashback) render "+$X" — the stored negative sign
    /// is flipped to a "+" at the display layer, never in the
    /// model; every other kind renders its stored sign ("$X" /
    /// "-$X"). Zero is "$0.00" for every kind. Week math is
    /// untouched: this is text only, computed from the same cents
    /// as before.
    public static func amountText(cents: Int, isMoneyIn: Bool) -> String {
        if cents == 0 { return formatCents(0) }
        if isMoneyIn { return "+" + formatCents(abs(cents)) }
        return formatCents(cents)
    }

    /// Signed-sum display (Transactions list total): a negative net
    /// total is money in overall, so it reads "+$X". The count line
    /// stays muted — only the sign changes, because the total is a
    /// summary, not a row.
    public static func netTotalText(cents: Int) -> String {
        cents < 0 ? "+" + formatCents(abs(cents)) : formatCents(cents)
    }

    /// Signed-net display for the PDF statement (build 74, owner
    /// Nov 25, 2026 — the statement's Net sign was inverted: a
    /// donations-only export showed "+$834.85" for $0 in /
    /// $834.85 out, when the true net is −$834.85). A positive net
    /// (more in than out) reads "+$X"; a negative net (more out
    /// than in) reads "-$X"; zero is "$0.00". This is NOT
    /// `netTotalText`: the Transactions list total uses the
    /// opposite convention (a negative signed sum is money in
    /// overall, so it reads "+$X" — pinned by InflowAmountTests),
    /// and the PDF net is in − out, so the same "+$X" there
    /// would claim the household gained money it spent. Only the
    /// PDF statement uses this; the list total keeps
    /// `netTotalText`.
    public static func signedNetText(cents: Int) -> String {
        if cents == 0 { return formatCents(0) }
        if cents > 0 { return "+" + formatCents(cents) }
        return formatCents(cents)
    }

    /// Percent from basis points, no trailing zeros: 1000 → "10",
    /// 1050 → "10.5" (live.js rate formatting, spec §9.3).
    public static func formatRateBp(_ basisPoints: Int) -> String {
        let percent = Double(basisPoints) / 100.0
        if percent.truncatingRemainder(dividingBy: 1) == 0 {
            return "\(Int(percent))"
        }
        var text = String(format: "%.2f", percent)
        while text.hasSuffix("0") { text.removeLast() }
        if text.hasSuffix(".") { text.removeLast() }
        return text
    }

    /// Percent text → basis points: "10.5" → 1050. Nil when unparseable.
    public static func parseRatePercent(_ text: String) -> Int? {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, let value = Double(cleaned), value >= 0, value <= 100 else { return nil }
        return Int((value * 100).rounded())
    }

    /// `YYYY-MM-DD` -> `Mon D, YYYY` (e.g. "Nov 8, 2026").
    /// Unparseable input is returned unchanged, never crashed on.
    public static func fmtLong(_ dateString: String) -> String {
        guard let parts = parseDateParts(dateString) else { return dateString }
        return "\(monthShort[parts.month - 1]) \(parts.day), \(parts.year)"
    }

    /// Short form for list rows: "Nov 8, 2026" (same as fmtLong; the
    /// web `displayDay` renders the same shape for resolved dates).
    /// An ISO timestamp is truncated to its date part first.
    public static func displayDay(_ dateString: String) -> String {
        fmtLong(String(dateString.prefix(10)))
    }

    /// Parse a `YYYY-MM-DD` date as UTC noon (no timezone shift).
    public static func date(from dateString: String) -> Date? {
        utcDayFormatter.date(from: dateString)
    }

    /// `YYYY-MM-DD` for a date (UTC calendar, no shift).
    public static func dateString(from date: Date) -> String {
        utcDayFormatter.string(from: date)
    }

    /// Today's date in America/New_York, `YYYY-MM-DD`.
    public static func todayNY() -> String {
        nyDayFormatter.string(from: Date())
    }

    /// The Sunday starting the current week, in America/New_York.
    public static func currentSundayNY() -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        calendar.firstWeekday = 1
        let now = Date()
        let startOfWeek = calendar.date(
            from: calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: now)
        ) ?? now
        return dateString(from: startOfWeek)
    }

    /// The Sunday starting the week containing `dateString`
    /// (`YYYY-MM-DD`) — the week a transaction dated that day
    /// belongs to (owner, Dec 3, 2026 — closed-week guard, v1).
    /// Pure calendar-date arithmetic on a UTC calendar: the date is
    /// a local calendar date, not an instant, so its own weekday is
    /// the one that counts (a New York calendar on the parsed
    /// midnight-UTC instant would read the previous evening).
    public static func sunday(for dateString: String) -> String? {
        guard let date = date(from: dateString) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        calendar.firstWeekday = 1
        let startOfWeek = calendar.date(
            from: calendar.dateComponents([.yearForWeekOfYear, .weekOfYear], from: date)
        ) ?? date
        // The parameter is named `dateString`, which shadows the
        // static `dateString(from:)` — qualify it, or the call
        // tries to call the String parameter as a function.
        return Self.dateString(from: startOfWeek)
    }

    /// The Saturday ending the week starting `weekStart`
    /// (`YYYY-MM-DD`) — Sunday + 6 days.
    public static func weekEnd(for weekStart: String) -> String? {
        guard let start = date(from: weekStart) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        guard let end = calendar.date(byAdding: .day, value: 6, to: start) else { return nil }
        return dateString(from: end)
    }

    /// The compact week range for the closed-week guard copy
    /// (owner, Dec 3, 2026 — v1): "Nov 15–21" when the week sits
    /// in one month, "Nov 29–Dec 5" across months. Nil when the
    /// week start does not parse.
    public static func weekRangeLabel(weekStart: String) -> String? {
        guard let start = date(from: weekStart), let end = weekEnd(for: weekStart), let endDate = date(from: end) else { return nil }
        let monthFormatter = utcMonthFormatter
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        let startMonth = monthFormatter.string(from: start)
        let endMonth = monthFormatter.string(from: endDate)
        let startDay = calendar.component(.day, from: start)
        let endDay = calendar.component(.day, from: endDate)
        if startMonth == endMonth {
            return "\(startMonth) \(startDay)–\(endDay)"
        }
        return "\(startMonth) \(startDay)–\(endMonth) \(endDay)"
    }

    /// Whether the week starting `weekStart` is locked (owner,
    /// Dec 3, 2026 — closed-week guard, v1): the server's rule
    /// (`v_cur_week > v_tx_week + 35`) — the current Sunday is
    /// more than 35 days past the week's Sunday. Locked weeks keep
    /// their existing refused behaviour; the guard never offers
    /// Continue on one.
    public static func isWeekLocked(weekStart: String) -> Bool {
        guard let days = daysBetween(weekStart, currentSundayNY()) else { return false }
        return days > 35
    }

    /// The `count` consecutive Sundays starting at `firstSunday`
    /// (`YYYY-MM-DD`), for the Temporary Allowance preview + loop.
    /// Clamped to 1...4 weeks (owner, Nov 4).
    public static func sundays(from firstSunday: String, count: Int) -> [String] {
        guard let start = date(from: firstSunday) else { return [] }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        return (0..<max(1, min(4, count))).compactMap { index in
            guard let day = calendar.date(byAdding: .day, value: index * 7, to: start) else { return nil }
            return dateString(from: day)
        }
    }

    /// Days between two `YYYY-MM-DD` dates (second minus first).
    public static func daysBetween(_ from: String, _ to: String) -> Int? {
        guard let start = date(from: from), let end = date(from: to) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .current
        return calendar.dateComponents([.day], from: start, to: end).day
    }

    /// The app's data floor: no transaction dated before this is shown
    /// or accepted (live.js:231, 756).
    public static let dataFloor = "2026-11-01"

    /// `YYYY-MM-DD` -> `Mon D` (e.g. "Nov 8").
    public static func fmtShort(_ dateString: String) -> String {
        guard let parts = parseDateParts(dateString) else { return dateString }
        return "\(monthShort[parts.month - 1]) \(parts.day)"
    }

    /// ISO timestamp -> `Mon D, h:mm AM` in America/New_York
    /// (live.js `fmtDateTime`). Unparseable input is returned unchanged.
    public static func fmtDateTime(_ isoString: String) -> String {
        let date = isoFractionalFormatter.date(from: isoString)
            ?? isoFormatter.date(from: isoString)
        guard let date else { return isoString }
        return nyDateTimeFormatter.string(from: date)
    }

    /// The `YYYY-MM-DD` of the day part of an ISO timestamp, in
    /// America/New_York (used to group Activity entries by day).
    public static func newYorkDayString(_ isoString: String) -> String? {
        guard let date = isoFractionalFormatter.date(from: isoString)
            ?? isoFormatter.date(from: isoString) else { return nil }
        return nyDayFormatter.string(from: date)
    }

    /// Sunday `weekStart` (`YYYY-MM-DD`) + 6 days, as `YYYY-MM-DD`.
    /// Returns nil for an unparseable start.
    public static func weekEndString(weekStart: String) -> String? {
        guard let parts = parseDateParts(weekStart) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        var components = DateComponents()
        components.year = parts.year
        components.month = parts.month
        components.day = parts.day
        guard let start = calendar.date(from: components),
              let end = calendar.date(byAdding: .day, value: 6, to: start) else { return nil }
        let output = DateFormatter()
        output.locale = Locale(identifier: "en_US_POSIX")
        output.timeZone = TimeZone(identifier: "UTC") ?? .current
        output.dateFormat = "yyyy-MM-dd"
        return output.string(from: end)
    }

    /// Strict money-input parsing (live.js `parseDollarsStrict`):
    /// empty, blank, or non-numeric input is nil — never 0.
    /// An explicitly typed "0" parses to 0.
    public static func parseDollarsStrict(_ value: String) -> Int? {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        let pattern = #"^-?\d+(\.\d{1,2})?$"#
        guard trimmed.range(of: pattern, options: .regularExpression) != nil,
              let number = Double(trimmed), number.isFinite else { return nil }
        return Int((number * 100).rounded())
    }

    /// A valid email address per the web's profile check
    /// (live.js:3383): `^[^\\s@]+@[^\\s@]+\\.[^\\s@]+$`.
    public static func isValidEmail(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let pattern = #"^[^\s@]+@[^\s@]+\.[^\s@]+$"#
        return trimmed.range(of: pattern, options: .regularExpression) != nil
    }

    private static func parseDateParts(_ dateString: String) -> (year: Int, month: Int, day: Int)? {
        let parts = dateString.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]),
              let month = Int(parts[1]), (1...12).contains(month),
              let day = Int(parts[2]), (1...31).contains(day) else { return nil }
        return (year, month, day)
    }
}
