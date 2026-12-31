// OnBudgetKit — Errors.swift
//
// Error mapping for every backend call. The governing rule, copied from
// the web client (live.js), is: **the server's error text is shown to the
// user unchanged** for refusals the user can act on (admin-only, the
// 35-day week lock, "cannot restore: no prior state recorded", "held
// refund already resolved"). This layer classifies those messages into
// typed cases so screens can branch on them, but it never rewrites the
// message itself — `userMessage` returns the server text verbatim.
//
// A second rule, also from live.js: a failed read is an ERROR STATE,
// never a silent empty list and never an endless spinner. Screens must
// render `LoadState.failed` with a retry affordance. Every request in
// this package carries a 30-second timeout (`SupabaseConfiguration.
// requestTimeoutSeconds`) so a hung request surfaces as
// `.timedOut` instead of spinning forever. (The web app has a live
// "Loading…" hang under investigation; the clone must not copy it.)

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Every failure a screen can see from the backend.
///
/// Cases carry the server's message text wherever the server supplied
/// one, so the UI can show it unchanged.
public enum OnBudgetError: Error, Equatable, LocalizedError {
    /// No network at all (airplane mode, no route). Retryable.
    case networkOffline
    /// A transport failure that is not a clean offline (DNS, TLS, reset).
    case networkError(String)
    /// The request exceeded `SupabaseConfiguration.requestTimeoutSeconds`.
    case timedOut
    /// No stored session, or the stored session can no longer be
    /// refreshed. The UI shows "Your sign-in expired" + a
    /// "Sign in again" action (live.js: data-tx-signin-again).
    case sessionExpired
    /// Authenticated, but the call was refused with 403 and no more
    /// specific message. See also `.adminOnly`.
    case forbidden(String)
    /// The server refused with "admin only" (RPC raise, or a 403 from
    /// an Edge Function). Message preserved verbatim.
    case adminOnly(String)
    /// A mutation RPC refused with "week is locked: …" — the 35-day
    /// rule (a week's transactions are immutable once the current
    /// Sunday week is more than 35 days past the transaction's Sunday
    /// week; `supabase/n4-pre-exclusion-state.sql`, `pending-
    /// charity-mark.sql`). Message preserved verbatim.
    case weekLocked(String)
    /// A mutation RPC refused with a `closed_week` error (owner,
    /// Dec 3, 2026 — closed-week guard, v1): the row's week has
    /// ended and has a `week_closes` row, and the call did not pass
    /// `p_confirm_closed_week`. The app catches this case as the
    /// backstop (race / no pre-check) and shows the same confirm
    /// alert the pre-check shows, retrying with confirm=true on
    /// Continue. Message preserved verbatim. Detected by the
    /// `closed_week` substring in `classifyServerMessage` — the
    /// server carries week_start/week_end in the text; the app
    /// takes the week label from the row itself, so no parsing.
    case closedWeek(String)
    /// The fund does not cover the requested amount
    /// ("insufficient fund: available N cents"). Screens use this case
    /// to offer the typed-reason override path (live.js:1256-1262).
    case insufficientFund(String)
    /// "cannot restore: no prior state recorded" (restore_transaction,
    /// `n4-pre-exclusion-state.sql`). Message preserved verbatim.
    case cannotRestore(String)
    /// "held refund already resolved" (resolve_held_refund,
    /// `merged-audit-held-release-atomic.sql`). Message preserved
    /// verbatim. Note: "held refund is not pending" is a different
    /// refusal and maps to `.validationFailed`.
    case heldRefundAlreadyResolved(String)
    /// Too many failed invite-code attempts
    /// ("too many failed join attempts, try again later",
    /// `n13-invite-rate-limit.sql`). Message preserved verbatim.
    case rateLimited(String)
    /// A row the caller named does not exist ("… not found").
    case notFound(String)
    /// Any other server-side validation refusal (bad amount, bad kind,
    /// bad date, "request is not pending", …). Message preserved.
    case validationFailed(String)
    /// Wrong email or wrong password on sign-in (`invalid_grant` /
    /// "Invalid login credentials"). The generic message is the
    /// fallback; the client refines it per-field via the
    /// `check-email-exists` function (owner decision, Nov 11, 2026).
    case invalidCredentials
    /// An HTTP failure from PostgREST / an Edge Function that no case
    /// above covers. `message` is the server's `error` string.
    case serverError(status: Int, message: String)
    /// The server answered 200 but the body did not decode.
    case decodingError(String)
    /// Anything else, with whatever detail is available.
    case unknown(String)

    /// The exact text a screen should show. For server refusals this
    /// is the server's own text, unchanged.
    public var userMessage: String {
        switch self {
        case .networkOffline:
            return "You're offline. Check your connection and try again."
        case .networkError(let message):
            return message
        case .timedOut:
            return "The request timed out. Check your connection and try again."
        case .sessionExpired:
            return "Your sign-in expired"
        case .forbidden(let message):
            return message
        case .adminOnly(let message):
            return message
        case .weekLocked:
            // Plain words, never the raw server refusal (owner,
            // Dec 17, 2026). Guarded mutations never reach this —
            // they confirm first; this covers the unguarded paths.
            return "This is in a locked week (ended more than five weeks ago), so it can't be changed here."

        case .closedWeek(let message):
            return message
        case .insufficientFund(let message):
            return message
        case .cannotRestore(let message):
            return message
        case .heldRefundAlreadyResolved(let message):
            return message
        case .rateLimited(let message):
            return message
        case .notFound(let message):
            return message
        case .validationFailed(let message):
            return message
        case .invalidCredentials:
            return "Username or password is incorrect."
        case .serverError(_, let message):
            return message
        case .decodingError(let message):
            return message
        case .unknown(let message):
            return message
        }
    }

    public var errorDescription: String? { userMessage }

    /// The text a screen may SHOW for this error. Unlike
    /// `userMessage`, which preserves the server's text verbatim (for
    /// logging, and for cases where the server text IS the message),
    /// this maps the untrusted cases — raw server strings, decode
    /// failures, transport text — to generic plain language, so a
    /// database error can never reach the user (owner report, Nov 11,
    /// 2026: "column households.household_id does not exist"). The
    /// specific refusal cases (admin-only, week-locked,
    /// rate-limited, validation, …) pass through: their messages are
    /// already plain language.
    public var displayMessage: String {
        switch self {
        case .networkOffline, .timedOut, .sessionExpired,
             .forbidden, .adminOnly, .weekLocked, .closedWeek, .insufficientFund,
             .cannotRestore, .heldRefundAlreadyResolved, .rateLimited,
             .notFound, .validationFailed, .invalidCredentials:
            return userMessage
        case .networkError, .serverError, .decodingError, .unknown:
            return "Could not complete that. Try again."
        }
    }

    /// Display-safe message for any error: the kit case's
    /// `displayMessage`, or a generic line for anything else — never
    /// `localizedDescription` (Foundation text is technical).
    public static func displayMessage(for error: Error) -> String {
        (error as? OnBudgetError)?.displayMessage ?? "Could not complete that. Try again."
    }

    /// Whether tapping "Try again" can plausibly succeed without the
    /// user changing anything. Session/admin/lock/validation refusals
    /// are not retryable; transport and 5xx failures are.
    public var isRetryable: Bool {
        switch self {
        case .networkOffline, .networkError, .timedOut:
            return true
        case .serverError(let status, _):
            return status >= 500
        case .sessionExpired, .forbidden, .adminOnly, .weekLocked, .closedWeek,
             .insufficientFund, .cannotRestore, .heldRefundAlreadyResolved,
             .rateLimited, .notFound, .validationFailed, .invalidCredentials,
             .decodingError, .unknown:
            return false
        }
    }

    // MARK: - Classification

    /// Classify a server refusal message (RPC `raise exception` text,
    /// Edge Function `error` string, PostgREST `message`) into the
    /// most specific case, preserving the text verbatim.
    public static func classifyServerMessage(_ message: String, status: Int? = nil) -> OnBudgetError {
        // Invitation-code refusals (invite-only household creation,
        // Dec 30, 2026): the server's plain sentences are shown
        // EXACTLY, whatever HTTP status PostgREST wraps them in —
        // classify before the status switch so a 403/409 wrapping
        // can never turn one into a generic display message. The
        // canonical text is returned, so stray server whitespace
        // never reaches the screen either.
        if let plain = CreateHouseholdInvitation.plainMessage(matching: message) {
            return .validationFailed(plain)
        }
        let lower = message.lowercased()
        if lower.contains("admin only") { return .adminOnly(message) }
        if lower.contains("week is locked") { return .weekLocked(message) }
        if lower.contains("closed_week") { return .closedWeek(message) }
        if lower.contains("cannot restore: no prior state recorded") { return .cannotRestore(message) }
        if lower.contains("held refund already resolved") { return .heldRefundAlreadyResolved(message) }
        if lower.contains("insufficient fund") { return .insufficientFund(message) }
        if lower.contains("too many failed join attempts") { return .rateLimited(message) }
        if lower.contains("not authenticated") { return .sessionExpired }
        // Session-dead signals BEFORE the "not found" check: GoTrue's
        // dead-refresh-token text ("Invalid Refresh Token: Refresh
        // Token Not Found") contains "not found" but is a dead session.
        if isSessionExpiredMessage(message) { return .sessionExpired }
        if lower.contains("not found") { return .notFound(message) }
        if let status {
            switch status {
            case 401: return .sessionExpired
            case 403: return .forbidden(message)
            case 404: return .notFound(message)
            case 409: return .serverError(status: status, message: message)
            case 400, 422: return .validationFailed(message)
            case 429: return .rateLimited(message)
            default: return .serverError(status: status, message: message)
            }
        }
        return .validationFailed(message)
    }

    /// The session-dead signals the web client checks (live.js:767-772):
    /// PostgREST surfaces a 401 as code PGRST301 / "JWT expired".
    public static func isSessionExpiredMessage(_ message: String) -> Bool {
        let lower = message.lowercased()
        return lower.contains("jwt expired")
            || lower.contains("invalid jwt")
            || lower.contains("pgrst301")
            || lower.contains("unauthorized")
            || lower.contains("token expired")
            || lower.contains("invalid_grant")
            || lower.contains("refresh token not found")
            || lower.contains("refresh token expired")
    }

    /// Map a URLSession transport failure. `URLError.notConnectedToInternet`
    /// (and its common siblings) is offline; everything else keeps its
    /// localized description so the real cause is not hidden.
    public static func fromURLError(_ error: URLError) -> OnBudgetError {
        switch error.code {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
            return .networkOffline
        case .timedOut:
            return .timedOut
        case .cancelled:
            return .unknown("Request cancelled.")
        default:
            return .networkError(error.localizedDescription)
        }
    }

    /// Decode a PostgREST error body (`{code, message, details, hint}`)
    /// or an Edge Function body (`{error, …}`) and classify it.
    /// - Parameters:
    ///   - status: HTTP status of the response.
    ///   - data: Raw response body (may be empty).
    public static func fromHTTPResponse(status: Int, data: Data) -> OnBudgetError {
        let decoder = JSONDecoder()
        if let body = try? decoder.decode(PostgrestErrorBody.self, from: data),
           let message = body.message, !message.isEmpty {
            if status == 401 || body.code == "PGRST301" || isSessionExpiredMessage(message) {
                return .sessionExpired
            }
            return classifyServerMessage(message, status: status)
        }
        if let body = try? decoder.decode(EdgeErrorBody.self, from: data),
           let message = body.error, !message.isEmpty {
            if status == 401 || isSessionExpiredMessage(message) {
                return .sessionExpired
            }
            return classifyServerMessage(message, status: status)
        }
        if status == 401 { return .sessionExpired }
        if status == 403 { return .forbidden("The request was refused.") }
        // Plain language only — never a raw "Request failed (400)."
        // (owner, Nov 11, 2026). The status code is kept on the case
        // for logging, never in the message.
        return .serverError(status: status, message: "Could not complete the request. Try again.")
    }

    /// Classify a GoTrue (auth) error body. GoTrue answers failures as
    /// `{error, error_description}` (and sometimes `{message}`).
    public static func fromAuthResponse(status: Int, data: Data) -> OnBudgetError {
        let decoder = JSONDecoder()
        if let body = try? decoder.decode(GoTrueErrorBody.self, from: data) {
            let message = body.errorDescription ?? body.error ?? body.msg ?? body.message ?? ""
            if !message.isEmpty {
                // `invalid_grant` means different things by context:
                // on the password grant it is a wrong email/password;
                // on the refresh grant it is a dead refresh token.
                // This path serves the password grant (sign-in); the
                // refresh path clears the session on 400/401 itself
                // before reaching here. Check it FIRST, before the
                // session-expired signals (which also match the code).
                if body.error == "invalid_grant" || message.lowercased().contains("invalid login credentials") {
                    return .invalidCredentials
                }
                if status == 401 || isSessionExpiredMessage(message) {
                    return .sessionExpired
                }
                return classifyServerMessage(message, status: status)
            }
        }
        if status == 401 { return .sessionExpired }
        // Plain language only: a raw "Sign-in failed (400)." is never
        // shown to the user (owner, Nov 11, 2026). The status code is
        // kept on the case for logging, never in the message.
        return .serverError(status: status, message: "Could not complete the request. Try again.")
    }
}

/// Invite-only household creation (Dec 30, 2026): creating a
/// household needs an invitation code —
/// `create_household(p_name, p_invitation_code)`. Joining an
/// existing household is unchanged and needs no invitation code
/// (the household owner's invite code, as before).
///
/// The server refuses with one of these plain sentences; the app
/// shows that sentence EXACTLY. Anything else is an unknown
/// failure and shows only the generic line — raw server text
/// never reaches this screen.
public enum CreateHouseholdInvitation {
    /// Shown on the Create Household panel, under the heading.
    public static let inviteOnlyLine =
        "STAGE is invite-only. Only people invited by STAGE can create a household. Enter your invitation code from STAGE."

    /// Local message for an empty code — shown before any call.
    public static let emptyCodeMessage = "Enter your invitation code."

    /// Generic line for every failure that is not one of the
    /// server's plain invitation-code sentences.
    public static let genericFailureMessage = "Could not create household. Try again."

    /// The server's plain refusal sentences, verbatim.
    public static let plainMessages: [String] = [
        "STAGE is invite-only. Enter an invitation code to create a household.",
        "That invitation code is not valid.",
        "That invitation code has already been used.",
        "That invitation code has expired.",
        "That invitation code is no longer active.",
        "That invitation code was issued for a different email.",
    ]

    /// The code as sent: trimmed only. Hyphens and inner spaces
    /// stay — the server normalizes the code itself.
    public static func trimmedCode(_ raw: String) -> String {
        raw.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Local check before any call: an empty (or whitespace-only)
    /// code fails here with a clear message, never generically.
    public static func validationError(for rawCode: String) -> String? {
        trimmedCode(rawCode).isEmpty ? emptyCodeMessage : nil
    }

    /// The canonical plain sentence `message` carries, or nil when
    /// it is not one of them (surrounding whitespace ignored).
    public static func plainMessage(matching message: String) -> String? {
        let trimmed = message.trimmingCharacters(in: .whitespacesAndNewlines)
        return plainMessages.first { $0 == trimmed }
    }

    /// The exact text the Create Household panel shows for a
    /// failed create: the server's plain sentence verbatim, or
    /// the generic line for anything unknown.
    public static func displayMessage(for error: Error) -> String {
        guard let onBudgetError = error as? OnBudgetError,
              case .validationFailed(let message) = onBudgetError,
              let plain = plainMessage(matching: message) else {
            return genericFailureMessage
        }
        return plain
    }
}

/// Per-field sign-in wording (owner, Nov 11, 2026): a wrong username
/// says the username is incorrect, a wrong password says the password
/// is incorrect — not one generic message. The server check
/// (`check-email-exists`) is what distinguishes them, because
/// Supabase Auth itself returns one generic invalid-credentials
/// error. `nil` = the check could not run: fall back to the generic
/// message, never guess a field.
public enum SignInErrorMessage {
    public static func invalidCredentials(emailExists: Bool?) -> String {
        if emailExists == true { return "Password is incorrect." }
        if emailExists == false { return "Username is incorrect." }
        return "Username or password is incorrect."
    }
}

/// PostgREST error envelope: `{code, message, details, hint}`.
struct PostgrestErrorBody: Decodable {
    let code: String?
    let message: String?
    let details: String?
    let hint: String?
}

/// Edge Function error envelope: `{error, …}` plus function-specific fields.
struct EdgeErrorBody: Decodable {
    let error: String?
    let step: String?
}

/// GoTrue error envelope: `{error, error_description}` or `{message}`.
struct GoTrueErrorBody: Decodable {
    let error: String?
    let errorDescription: String?
    let message: String?
    // GoTrue's signup / token-refresh errors carry the text in
    // `msg` ("User already registered"), not `message` — without
    // this field those errors decoded to an empty string and
    // surfaced as the generic "Sign-in failed (400)."
    let msg: String?
    let code: Int?

    enum CodingKeys: String, CodingKey {
        case error
        case errorDescription = "error_description"
        case message
        case msg
        case code
    }
}

// MARK: - Loading state

/// The loading contract for every screen: an explicit loading state,
/// then data or a REAL error. There is no state that can spin forever —
/// a request that fails (including a timeout) lands in `.failed` with
/// the error and a retry path. Screens must render `.failed`, never
/// leave a spinner up with no error.
public enum LoadState<Value> {
    case idle
    case loading
    case loaded(Value)
    case failed(OnBudgetError)

    public var value: Value? {
        if case .loaded(let value) = self { return value }
        return nil
    }

    public var error: OnBudgetError? {
        if case .failed(let error) = self { return error }
        return nil
    }

    public var isLoading: Bool {
        if case .loading = self { return true }
        return false
    }
}
