// OnBudgetKit — BankBranding.swift
//
// Bank logo domains + brand colours for the Connected Accounts list,
// ported from the live web app (v66). Pure Foundation — unit-tested
// in this package.
//
// Sources: `BANK_LOGO_DOMAINS` / `BANK_BRAND_COLORS` /
// `bankDomainFor` / `bankBrandColorFor` (live.js:60-99). Logos come
// from Google's favicon service (`www.google.com/s2/favicons`,
// `sz=128`); Clearbit is dead since Nov 4, 2026 and is never used.
// An unmapped bank falls back to a brand-coloured monogram tile on
// slate `#475569` — never a flat grey box alone.

import Foundation

/// Bank branding for Connected Accounts rows.
public enum BankBranding {
    private static let logoDomains: [(key: String, domain: String)] = [
        ("american express", "americanexpress.com"),
        ("bank of america", "bankofamerica.com"),
        ("capital one", "capitalone.com"),
        ("chase", "chase.com"),
        ("citi", "citibank.com"),
        ("discover", "discover.com"),
        ("pnc", "pnc.com"),
        ("td", "td.com"),
        ("us bank", "usbank.com"),
        ("wells fargo", "wellsfargo.com"),
    ]

    private static let brandColors: [(key: String, hex: String)] = [
        ("american express", "#2e77bc"),
        ("bank of america", "#e31837"),
        ("capital one", "#004977"),
        ("chase", "#117aca"),
        ("citi", "#003b70"),
        ("discover", "#f48120"),
        ("pnc", "#f58025"),
        ("td", "#00a651"),
        ("us bank", "#0c2074"),
        ("wells fargo", "#d71e28"),
    ]

    public static let fallbackBrandHex = "#475569"

    /// The Google favicon domain for an institution name, or nil
    /// when unmapped (caller falls back to the monogram tile).
    public static func domain(for institutionName: String?) -> String? {
        let name = (institutionName ?? "").lowercased()
        return logoDomains.first { name.contains($0.key) }?.domain
    }

    /// The brand colour hex for an institution name, or slate
    /// `#475569` when unmapped.
    public static func brandHex(for institutionName: String?) -> String {
        let name = (institutionName ?? "").lowercased()
        return brandColors.first { name.contains($0.key) }?.hex ?? fallbackBrandHex
    }

    /// The Google favicon URL for an institution name, or nil when
    /// unmapped.
    public static func faviconURL(for institutionName: String?) -> URL? {
        guard let domain = domain(for: institutionName) else { return nil }
        return URL(string: "https://www.google.com/s2/favicons?domain=\(domain)&sz=128")
    }

    /// The one-letter monogram initial for an institution name.
    public static func initial(for institutionName: String?) -> String {
        let name = (institutionName ?? "").trimmingCharacters(in: .whitespaces)
        guard let first = name.first else { return "?" }
        return String(first).uppercased()
    }
}

/// Email-connection warnings (filterState.mjs
/// `emailConnectionWarnings`): 'expiring' when the grant
/// (`connected_at`, falling back to `created_at`) is more than 5 days
/// old, 'stale' when `last_poll_at` is more than 24h old. A
/// `status == "error"` connection returns nothing — the card already
/// shows "Needs reconnect" for that case.
public enum EmailConnectionWarnings {
    public static func warnings(
        status: String,
        connectedAt: String?,
        createdAt: String?,
        lastPollAt: String?,
        now: Date = Date()
    ) -> [String] {
        guard status != "error" else { return [] }
        var output: [String] = []
        let grantRaw = connectedAt ?? createdAt
        if let grantRaw, let grantDate = parseISODate(grantRaw),
           now.timeIntervalSince(grantDate) > 5 * 24 * 3600 {
            output.append("expiring")
        }
        if let lastPollAt, let lastDate = parseISODate(lastPollAt),
           now.timeIntervalSince(lastDate) > 24 * 3600 {
            output.append("stale")
        }
        return output
    }

    private static func parseISODate(_ value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }
}

/// Bank-sync toast text from a `plaid-sync` response
/// (filterState.mjs `bankSyncToast`). The caller passes the decoded
/// counts; a stale flag adds one honest sentence and a non-empty
/// `skipped_by_reason` adds the per-reason breakdown.
///
/// Every skip-reason key the server emits (plaid-sync `logSkip` /
/// `upsertTransaction`, plus the legacy `duplicate` / `already-known`
/// keys) maps to plain user words — the raw slug never reaches the
/// user (audit S-P2-9). An unknown key falls back to a generic
/// plain line, never the slug itself.
public enum BankSyncToast {
    private static let reasonWords: [String: String] = [
        "missing-token": "bank connection needs reconnecting",
        "token-decrypt-failed": "bank connection needs reconnecting",
        "account-upsert-failed": "could not be saved",
        "account-disconnected": "account disconnected",
        "removed-not-found": "already removed",
        "removed-update-failed": "could not be updated",
        "invalid-amount": "invalid amount",
        "invalid-date": "invalid date",
        "update-failed": "could not be updated",
        "insert-failed": "could not be saved",
        "upsert-skipped": "could not be saved",
        "duplicate": "already known",
        "already-known": "already known",
    ]
    public static func text(
        error: String?,
        added: Int,
        updated: Int,
        skipped: Int,
        items: Int,
        duplicateRemoved: [String],
        stale: Bool?,
        minutesSincePreviousSync: Int?,
        skippedByReason: [String: Int]?,
        failedInstitutions: [String]
    ) -> (text: String, isError: Bool) {
        let failedNames = failedInstitutions.filter { !$0.isEmpty }
        if let error {
            return ("Sync failed: \(error)\(failedNames.isEmpty ? "" : " — \(failedNames.joined(separator: ", "))")", true)
        }
        var text = "Sync done: \(added) added, \(updated) updated, \(skipped) skipped across \(items) connected account(s)."
        if !duplicateRemoved.isEmpty {
            text += " A duplicate bank connection was removed because those accounts are already connected on another connection. Past transactions stay."
        }
        if stale == true {
            let minutes = minutesSincePreviousSync.map { " (\($0) minutes since the last one)" } ?? ""
            text += " Scheduled sync hadn't run in a while before this sync\(minutes)."
        }
        let reasons = (skippedByReason ?? [:])
            .filter { $0.value > 0 }
            .sorted { $0.value > $1.value }
            .map { "\(reasonWords[$0.key] ?? "another reason") ×\($0.value)" }
            .joined(separator: ", ")
        if !reasons.isEmpty { text += " Skipped: \(reasons)." }
        return (text, false)
    }
}

/// Bank-sync failure toast (Dec 31, 2026 — first-open sync
/// timeout): name the half that failed and where it failed. A
/// timeout means the server/Plaid did not answer in time — the
/// old text ("The request timed out. Check your connection")
/// blamed the user's connection for a server-side stall (that
/// morning plaid-sync answered 200 in 0.5s while compute-week
/// took 28.2s under load). Only a real offline error mentions
/// the connection. The email half has its own line
/// (`EmailCheckMessage` / the capped-wait text in Home), so a
/// Gmail failure never reads as a bank failure or vice versa.
public enum BankSyncFailureMessage {
    public static func text(for error: OnBudgetError) -> String {
        switch error {
        case .timedOut:
            return "Bank sync timed out — the bank took too long to answer. It may still finish; try Sync again in a minute."
        case .networkOffline:
            return "Bank sync failed — you're offline. Check your connection and try again."
        case .serverError:
            return "Bank sync failed — the server ran into a problem. Try again in a minute."
        default:
            return "Bank sync failed: \(error.displayMessage)"
        }
    }

    /// The email half outlived its capped wait (Home sync): the
    /// bank half finished and must say so; the email check keeps
    /// running server-side and the 5-minute poll is the backstop.
    public static let emailTimedOut =
        "Email check is taking too long — bank sync still finished. Email alerts will catch up on their own."
}

/// Email-check result message from a `gmail-poll` response
/// (filterState.mjs `emailCheckMessage`). Per-connection failures in
/// `errors[]` used to be surfaced verbatim — a top-level-only read
/// used to report false success after a token died. Now every error
/// maps to plain words (audit S-P1-3): an expired grant says so,
/// anything else is a generic "try again" — the server's error text
/// never reaches the user.
public enum EmailCheckMessage {
    public static func text(
        topLevelError: String?,
        firstConnectionError: String?,
        stored: Int,
        duplicates: Int,
        quarantined: Int,
        unparseable: Int,
        stale: Bool?,
        minutesSincePreviousPoll: Int?
    ) -> (text: String, isError: Bool) {
        if firstConnectionError != nil || topLevelError != nil {
            let combined = [firstConnectionError, topLevelError]
                .compactMap { $0 }
                .joined(separator: " ")
                .lowercased()
            if combined.contains("reauthorization") {
                return ("Email check failed: access expired — reconnect your email.", true)
            }
            return ("Email check failed. Try again.", true)
        }
        var text = "Email checked: \(stored) added, \(duplicates) already known, \(quarantined) quarantined, \(unparseable) could not be read."
        if stale == true {
            let minutes = minutesSincePreviousPoll.map { " (\($0) minutes since the last one)" } ?? ""
            text += " Email hadn't been checked in a while before this check\(minutes)."
        }
        return (text, false)
    }
}

/// Gmail error banner (build 49, owner Nov 19, 2026): a connection
/// in `status == "error"` means email alerts have stopped — the app
/// must say so out loud with a reconnect action, not a grey muted
/// line and not silence. The banner shows whenever ANY connection
/// is in error state; a healthy connection (or none) shows nothing.
/// The text is plain user words — the raw `last_error` never
/// renders, same rule as `plainLastError` / `EmailCheckMessage`.
public enum GmailErrorBanner {
    /// The connections in error state. Empty means no banner.
    public static func errorConnections(in connections: [EmailConnectionPublic]) -> [EmailConnectionPublic] {
        connections.filter { $0.status == "error" }
    }

    /// The banner line, or nil when there is nothing to show.
    public static func message(for connections: [EmailConnectionPublic]) -> String? {
        let errors = errorConnections(in: connections)
        guard !errors.isEmpty else { return nil }
        let authExpired = errors.contains { connection in
            let lower = (connection.lastError ?? "").lowercased()
            return lower.contains("reauthorization") || lower.contains("invalid_grant")
                || lower.contains("expired") || lower.contains("revoked")
        }
        if authExpired {
            return "Email alerts aren't working — access expired. Reconnect to keep getting Amex alerts."
        }
        return "Email alerts aren't working — the last email check ran into a problem. Reconnect to keep getting Amex alerts."
    }
}
