// OnBudgetKit — Teller.swift
//
// Teller as an alternative bank-connection kind alongside Plaid
// (test integration, Jan 1, 2027). Server contract (the server
// workstream owns the functions/view; this file is the client
// half and must not invent secrets):
//
//   POST teller-connect-config {household_id}
//     -> {application_id, environment, nonce}
//     -> 503 {error} when Teller is not configured server-side
//   POST teller-exchange {household_id, access_token,
//     enrollment_id, user_id, institution_name, nonce, signatures}
//   POST teller-sync {household_id}
//   POST teller-disconnect {household_id, enrollment_id}
//   GET  teller_enrollments_public (institution, status,
//     last synced) — the public view, never the token table.
//
// The application id ONLY ever comes from teller-connect-config.
// Nothing Teller-secret is hardcoded in the app: the nonce is
// server-generated per session (Teller's docs require that — a
// client-generated nonce would let an enrollment object be
// replayed), and the access token is handed straight to
// teller-exchange over TLS, never stored or logged on device.
//
// Why hosted Connect JS in a WKWebView instead of the official
// TellerKit SDK: see ios-clone/docs/TELLER_INTEGRATION.md. Short
// version: tellerhq/tellerkit ships only a prebuilt
// TellerKit.xcframework + README (no Package.swift, no tags or
// releases, last touched May 2024), so there is no SPM package
// to pin, and this repo's project validator allows exactly one
// remote package (Plaid LinkKit). Vendoring an unversioned
// binary framework for a bank-credential flow is not verifiable
// in CI. The hosted page below loads Teller's own Connect
// script; bank credentials are entered only inside Teller's
// hosted UI (its iframe), never in app-owned fields — the app
// receives only the enrollment object via the bridge.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Not configured

/// `teller-connect-config` answered 503: Teller is not set up on
/// the server yet (no application id / keys). A plain, expected
/// state for the test integration — the UI shows
/// "Teller is not set up yet." and nothing crashes or spins.
/// Also what the walkthrough demo transport returns, so the tour
/// can never open a real bank flow.
public struct TellerNotConfiguredError: Error, Equatable, LocalizedError, Sendable {
    public init() {}
    public var errorDescription: String? {
        "Teller is not set up yet."
    }
}

// MARK: - Connect config

/// Teller environment, exactly the strings Teller Connect
/// accepts. An unknown value from the server is a decoding
/// failure (plain error in the UI), never passed through to
/// Connect hoping it works.
public enum TellerEnvironment: String, Equatable, Sendable, CaseIterable {
    case sandbox
    case development
    case production
}

/// `teller-connect-config` result. Decoded strictly: a missing
/// application id, an unknown environment, or a missing nonce
/// must fail here rather than open Connect half-configured
/// (without the nonce the server cannot verify signatures).
public struct TellerConnectConfig: Equatable, Sendable, Decodable {
    public let applicationId: String
    public let environment: TellerEnvironment
    public let nonce: String

    public init(applicationId: String, environment: TellerEnvironment, nonce: String) {
        self.applicationId = applicationId
        self.environment = environment
        self.nonce = nonce
    }

    enum CodingKeys: String, CodingKey {
        case applicationIdSnake = "application_id"
        case applicationIdCamel = "applicationId"
        case environment
        case nonce
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let applicationId = try container.decodeIfPresent(String.self, forKey: .applicationIdSnake)
            ?? container.decodeIfPresent(String.self, forKey: .applicationIdCamel)
        let environmentRaw = try container.decodeIfPresent(String.self, forKey: .environment)
        let nonce = try container.decodeIfPresent(String.self, forKey: .nonce)
        guard let applicationId, !applicationId.trimmingCharacters(in: .whitespaces).isEmpty,
              let environmentRaw,
              let environment = TellerEnvironment(rawValue: environmentRaw.lowercased()),
              let nonce, !nonce.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw DecodingError.dataCorruptedError(
                forKey: .applicationIdSnake, in: container,
                debugDescription: "Teller connect config is incomplete."
            )
        }
        self.applicationId = applicationId
        self.environment = environment
        self.nonce = nonce
    }
}

/// One Connect presentation: a fresh server config plus, for
/// reconnect/repair, the disconnected enrollment to update
/// (Teller Connect `enrollmentId` update mode — it skips the
/// institution picker and re-authenticates that enrollment).
public struct TellerConnectSession: Equatable, Sendable, Identifiable {
    public let id: UUID
    public let config: TellerConnectConfig
    /// Non-nil only in reconnect/repair mode.
    public let enrollmentId: String?

    public init(config: TellerConnectConfig, enrollmentId: String? = nil, id: UUID = UUID()) {
        self.id = id
        self.config = config
        self.enrollmentId = enrollmentId
    }

    public var isReconnect: Bool { enrollmentId != nil }
}

// MARK: - Enrollment (public view row)

/// One row of `teller_enrollments_public`. Decoded tolerantly
/// (the view is server-owned and still landing): institution may
/// arrive as `institution_name` (the Plaid public-view spelling)
/// or `institution`; last sync as `last_sync_at` or
/// `last_synced_at`. The enrollment id is the one required
/// field — disconnect/reconnect key on it — with the row `id`
/// as fallback. No access token ever appears in this view.
public struct TellerEnrollmentPublic: Equatable, Sendable, Identifiable, Decodable {
    public let enrollmentId: String
    public let institutionName: String?
    public let status: String
    public let lastSyncAt: String?
    public let createdAt: String?

    public var id: String { enrollmentId }

    public init(
        enrollmentId: String,
        institutionName: String?,
        status: String,
        lastSyncAt: String?,
        createdAt: String? = nil
    ) {
        self.enrollmentId = enrollmentId
        self.institutionName = institutionName
        self.status = status
        self.lastSyncAt = lastSyncAt
        self.createdAt = createdAt
    }

    enum CodingKeys: String, CodingKey {
        case id
        case enrollmentId = "enrollment_id"
        case institutionName = "institution_name"
        case institution
        case status
        case lastSyncAt = "last_sync_at"
        case lastSyncedAt = "last_synced_at"
        case createdAt = "created_at"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let enrollmentId = try container.decodeIfPresent(String.self, forKey: .enrollmentId)
            ?? container.decodeIfPresent(String.self, forKey: .id)
        guard let enrollmentId, !enrollmentId.isEmpty else {
            throw DecodingError.dataCorruptedError(
                forKey: .enrollmentId, in: container,
                debugDescription: "Teller enrollment row has no enrollment id."
            )
        }
        self.enrollmentId = enrollmentId
        self.institutionName = try container.decodeIfPresent(String.self, forKey: .institutionName)
            ?? container.decodeIfPresent(String.self, forKey: .institution)
        self.status = try container.decodeIfPresent(String.self, forKey: .status) ?? "unknown"
        self.lastSyncAt = try container.decodeIfPresent(String.self, forKey: .lastSyncAt)
            ?? container.decodeIfPresent(String.self, forKey: .lastSyncedAt)
        self.createdAt = try container.decodeIfPresent(String.self, forKey: .createdAt)
    }

    public var displayName: String {
        let name = institutionName?.trimmingCharacters(in: .whitespaces) ?? ""
        return name.isEmpty ? "Bank" : name
    }

    public var isActive: Bool {
        ["active", "connected", "ok"].contains(status.lowercased())
    }

    /// True when the enrollment needs the user to re-authenticate
    /// (Teller `enrollment.disconnected` reasons surface here as a
    /// disconnected/error status) — the row offers Reconnect.
    public var needsReconnect: Bool {
        let lower = status.lowercased()
        return lower.contains("disconnect")
            || lower.contains("reconnect")
            || lower.contains("expired")
            || lower.contains("error")
            || lower.contains("invalid")
    }

    /// Plain status words for the row — the raw status string is
    /// an enum, but it still never renders verbatim.
    public var plainStatus: String {
        let lower = status.lowercased()
        if isActive { return "Connected" }
        if lower.contains("disconnect") { return "Disconnected" }
        if needsReconnect { return "Needs reconnect" }
        if lower.contains("sync") { return "Syncing" }
        if lower == "unknown" || lower.isEmpty { return "Status unknown" }
        let words = lower.replacingOccurrences(of: "_", with: " ")
            .replacingOccurrences(of: "-", with: " ")
        return words.prefix(1).uppercased() + String(words.dropFirst())
    }
}

// MARK: - Connect outcome (bridge payload)

/// The enrollment object Teller Connect hands back on success:
/// `{accessToken, user:{id}, enrollment:{id, institution:{name}},
/// signatures:[…]}`. The access token goes straight to
/// `teller-exchange`; it is never persisted or logged.
public struct TellerEnrollmentAuthorization: Equatable, Sendable {
    public let accessToken: String
    public let enrollmentId: String
    public let userId: String?
    public let institutionName: String?
    public let signatures: [String]

    public init(
        accessToken: String,
        enrollmentId: String,
        userId: String?,
        institutionName: String?,
        signatures: [String]
    ) {
        self.accessToken = accessToken
        self.enrollmentId = enrollmentId
        self.userId = userId
        self.institutionName = institutionName
        self.signatures = signatures
    }

    /// Parse the enrollment object as it arrives over the
    /// WKWebView bridge (a property-list dictionary). Returns nil
    /// when the token or enrollment id is missing — the caller
    /// shows a plain failure instead of exchanging a half payload.
    public init?(bridgePayload payload: [String: Any]) {
        guard let accessToken = payload["accessToken"] as? String, !accessToken.isEmpty,
              let enrollment = payload["enrollment"] as? [String: Any],
              let enrollmentId = enrollment["id"] as? String, !enrollmentId.isEmpty else {
            return nil
        }
        self.accessToken = accessToken
        self.enrollmentId = enrollmentId
        self.userId = (payload["user"] as? [String: Any])?["id"] as? String
        self.institutionName = (enrollment["institution"] as? [String: Any])?["name"] as? String
        self.signatures = (payload["signatures"] as? [Any])?.compactMap { $0 as? String } ?? []
    }

    /// The exact `teller-exchange` body. The nonce is the one
    /// from `teller-connect-config` for THIS session, so the
    /// server can verify the signatures against it.
    public func exchangeBody(householdId: UUID, nonce: String) -> [String: Any] {
        [
            "household_id": householdId.uuidString,
            "access_token": accessToken,
            "enrollment_id": enrollmentId,
            "user_id": userId ?? NSNull(),
            "institution_name": institutionName ?? NSNull(),
            "nonce": nonce,
            "signatures": signatures,
        ]
    }
}

/// One message from the hosted Connect page over the bridge.
public enum TellerConnectOutcome: Equatable, Sendable {
    /// Connect finished loading (onInit) — informational only.
    case ready
    case success(TellerEnrollmentAuthorization)
    /// The user closed Connect without enrolling: show nothing.
    case exited
    /// Connect or its script failed: plain error, never raw text.
    case failed

    /// Parse a bridge message body (`{type, enrollment?}`).
    /// Unknown shapes return nil and are ignored — a stray page
    /// message must never crash or fake a connection.
    public static func parse(bridgeBody body: Any) -> TellerConnectOutcome? {
        guard let message = body as? [String: Any],
              let type = message["type"] as? String else {
            return nil
        }
        switch type {
        case "ready":
            return .ready
        case "exit":
            return .exited
        case "failure":
            return .failed
        case "success":
            guard let enrollment = message["enrollment"] as? [String: Any],
                  let authorization = TellerEnrollmentAuthorization(bridgePayload: enrollment) else {
                return .failed
            }
            return .success(authorization)
        default:
            return nil
        }
    }
}

// MARK: - Function results

/// `teller-exchange` result, decoded tolerantly like the Plaid
/// one: `connected` may be spelled `ok`, and `duplicate` only
/// appears on the duplicate path.
public struct TellerExchangeResult: Equatable, Sendable, Decodable {
    public let connected: Bool
    public let duplicate: Bool
    public let enrollmentId: String?

    enum CodingKeys: String, CodingKey {
        case connected, ok, duplicate
        case enrollmentId = "enrollment_id"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.enrollmentId = try container.decodeIfPresent(String.self, forKey: .enrollmentId)
        self.connected = try container.decodeIfPresent(Bool.self, forKey: .connected)
            ?? container.decodeIfPresent(Bool.self, forKey: .ok)
            ?? (self.enrollmentId != nil)
        self.duplicate = try container.decodeIfPresent(Bool.self, forKey: .duplicate) ?? false
    }
}

/// `teller-sync` result. Counts default to 0 when the server
/// omits them (the Plaid 502 lesson: a required Int makes a
/// partial body undecodable and drops the counts).
public struct TellerSyncResult: Equatable, Sendable, Decodable {
    public let added: Int
    public let updated: Int
    public let skipped: Int
    public let enrollments: Int

    enum CodingKeys: String, CodingKey {
        case added, updated, skipped, enrollments, items
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.added = try container.decodeIfPresent(Int.self, forKey: .added) ?? 0
        self.updated = try container.decodeIfPresent(Int.self, forKey: .updated) ?? 0
        self.skipped = try container.decodeIfPresent(Int.self, forKey: .skipped) ?? 0
        self.enrollments = try container.decodeIfPresent(Int.self, forKey: .enrollments)
            ?? container.decodeIfPresent(Int.self, forKey: .items) ?? 0
    }

    /// Plain one-line summary for the toast.
    public var plainSummary: String {
        if added == 0 && updated == 0 {
            return "Teller sync done. No new transactions."
        }
        var parts: [String] = []
        if added > 0 { parts.append("\(added) new") }
        if updated > 0 { parts.append("\(updated) updated") }
        return "Teller sync done: \(parts.joined(separator: ", "))."
    }
}

/// `teller-disconnect` result.
public struct TellerDisconnectResult: Equatable, Sendable, Decodable {
    public let disconnected: Bool
    public let enrollmentId: String?

    enum CodingKeys: String, CodingKey {
        case disconnected, ok
        case enrollmentId = "enrollment_id"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.disconnected = try container.decodeIfPresent(Bool.self, forKey: .disconnected)
            ?? container.decodeIfPresent(Bool.self, forKey: .ok) ?? false
        self.enrollmentId = try container.decodeIfPresent(String.self, forKey: .enrollmentId)
    }
}

// MARK: - Hosted Connect page

/// The self-contained page that hosts Teller Connect. It loads
/// ONLY Teller's official Connect script and hands it the
/// server-issued config; the credential UI itself is Teller's
/// hosted iframe. The app's own JS never sees a bank username
/// or password — only the enrollment object on success, relayed
/// over the `stageTeller` script-message bridge.
public enum TellerConnectPage {
    /// The bridge handler name the app registers on the web view.
    public static let bridgeName = "stageTeller"
    /// Teller's official Connect loader (docs: guides/connect).
    public static let scriptURL = "https://cdn.teller.io/connect/connect.js"

    /// Build the page for one session. Products are
    /// transactions-only (least privilege for a budgeting app)
    /// and account selection is `multiple`, so the user picks
    /// which accounts to share — the same choice Plaid Link
    /// gives — instead of silently connecting every account at
    /// the institution (`disabled`).
    public static func html(session: TellerConnectSession) -> String {
        var config: [String: Any] = [
            "applicationId": session.config.applicationId,
            "environment": session.config.environment.rawValue,
            "products": ["transactions"],
            "selectAccount": "multiple",
            "nonce": session.config.nonce,
        ]
        if let enrollmentId = session.enrollmentId {
            config["enrollmentId"] = enrollmentId
        }
        let configJSON = jsonLiteral(config)
        return """
        <!DOCTYPE html>
        <html>
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
        <title>Connect with Teller</title>
        <style>
          html, body { margin: 0; padding: 0; height: 100%;
            font-family: -apple-system, system-ui, sans-serif;
            background: #ffffff; color: #111827; }
          #status { padding: 24px; font-size: 16px; text-align: center; }
        </style>
        </head>
        <body>
        <div id="status">Opening the secure bank connection…</div>
        <script src="\(scriptURL)" onerror="stageTellerFailed()"></script>
        <script>
          function stageTellerPost(message) {
            if (window.webkit && window.webkit.messageHandlers
                && window.webkit.messageHandlers.\(bridgeName)) {
              window.webkit.messageHandlers.\(bridgeName).postMessage(message);
            }
          }
          function stageTellerFailed() {
            stageTellerPost({ type: "failure" });
          }
          document.addEventListener("DOMContentLoaded", function () {
            if (typeof TellerConnect === "undefined") {
              stageTellerFailed();
              return;
            }
            var config = \(configJSON);
            config.onInit = function () {
              stageTellerPost({ type: "ready" });
            };
            config.onSuccess = function (enrollment) {
              stageTellerPost({ type: "success", enrollment: enrollment });
            };
            config.onExit = function () {
              stageTellerPost({ type: "exit" });
            };
            config.onFailure = function () {
              stageTellerPost({ type: "failure" });
            };
            try {
              var tellerConnect = TellerConnect.setup(config);
              tellerConnect.open();
            } catch (error) {
              stageTellerFailed();
            }
          });
        </script>
        </body>
        </html>
        """
    }

    /// JSON for embedding in a <script> block: serialised, then
    /// `</` and the JS line separators escaped so a config value
    /// can never break out of the script element.
    static func jsonLiteral(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let json = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return json
            .replacingOccurrences(of: "</", with: "<\\/")
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
    }
}
