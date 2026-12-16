// OnBudgetKit — SupabaseClient.swift
//
// Supabase Auth via the GoTrue REST API (no supabase-swift dependency —
// the package is Foundation-only so it compiles on Linux CI too).
// The web app uses supabase-js (`createClient`, live.js:27-34); the
// endpoints below are the exact HTTP calls that library makes.
//
//   sign-up:    POST /auth/v1/signup            {email, password, data:{full_name}}
//   sign-in:    POST /auth/v1/token?grant_type=password
//   refresh:    POST /auth/v1/token?grant_type=refresh_token
//   sign-out:   POST /auth/v1/logout
//   reset:      POST /auth/v1/recover           {email, redirect_to?}
//   get user:   GET  /auth/v1/user
//   update:     PUT  /auth/v1/user              {password | email | data:{full_name}}
//
// Base URL and anon key come from `config.js` (origin/main): the
// publishable key is already public in the web app by design. The
// service-role key must NEVER appear anywhere in this package.
//
// Session persistence: `SessionStore` is a protocol. The shipped
// default is the shared App Group Keychain item
// (`KeychainSessionStore`, build 64, audit F-17) — the session JSON
// lives in the Keychain, readable by the app and the widget
// extension, never in plaintext UserDefaults. UserDefaults holds a
// session only as a legacy copy from before build 64, moved into
// the Keychain once by `KeychainSessionStore.migrateLegacyCopies`
// and then deleted. Opting in to Face ID unlock swaps in the
// biometric Keychain store instead (`BiometricSessionStore`, via
// `replaceSessionStore`) — the session is then also mirrored to the
// shared Keychain item so the widget keeps working, and the app UI
// still needs a biometric match to open. Tokens are never logged.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

// MARK: - Configuration

/// Connection constants. The anon key is the publishable client key
/// from `config.js` — public by design, enforced by RLS + Edge
/// Functions, not by key secrecy.
public struct SupabaseConfiguration: Equatable, Sendable {
    /// The live backend. URL + anon key come from the scaffold's
    /// `Configuration` (Sources/OnBudgetKit/Configuration.swift) —
    /// the publishable client key from `config.js`, public by design.
    /// Do not duplicate the values here.
    public static let live = SupabaseConfiguration(
        baseURL: URL(string: Configuration.supabaseURL)!,
        authURL: URL(string: Configuration.supabaseAuthURL)!,
        anonKey: Configuration.supabaseAnonKey
    )

    public let baseURL: URL
    /// Auth-only host (build 54, owner Nov 21, 2026): GoTrue
    /// requests go to the Cloudflare Worker proxy
    /// (auth.getstag.us), never to supabase.co — see
    /// Configuration.supabaseAuthURL. Rest + Edge Functions stay
    /// on baseURL.
    public let authURL: URL
    public let anonKey: String
    /// Per-request timeout. A request that exceeds it fails as
    /// `.timedOut` — it never spins forever (see Errors.swift).
    public let requestTimeoutSeconds: TimeInterval
    /// Refresh the access token this far before it expires.
    public let refreshLeewaySeconds: TimeInterval

    public init(
        baseURL: URL,
        authURL: URL = URL(string: Configuration.supabaseAuthURL)!,
        anonKey: String,
        requestTimeoutSeconds: TimeInterval = 30,
        refreshLeewaySeconds: TimeInterval = 60
    ) {
        self.baseURL = baseURL
        self.authURL = authURL
        self.anonKey = anonKey
        self.requestTimeoutSeconds = requestTimeoutSeconds
        self.refreshLeewaySeconds = refreshLeewaySeconds
    }

    /// GoTrue base (build 54 — auth-only routing): the Worker
    /// proxy host, NOT supabase.co. Rest + functions stay on
    /// baseURL (see restBaseURL / functionsBaseURL below).
    var authBaseURL: URL { authURL.appendingPathComponent("auth/v1") }
    var restBaseURL: URL { baseURL.appendingPathComponent("rest/v1") }
    var functionsBaseURL: URL { baseURL.appendingPathComponent("functions/v1") }
}

// MARK: - Session

/// A GoTrue session. `expiresAt` is computed from `expires_in` at
/// decode time; the raw `expires_at` unix field is honoured when present.
public struct AuthSession: Equatable, Codable {
    public let accessToken: String
    public let refreshToken: String
    public let tokenType: String
    public let expiresAt: Date
    public let user: AuthUser

    public var isExpired: Bool { Date() >= expiresAt }
    /// True when the token expires within the refresh leeway.
    public func needsRefresh(leewaySeconds: TimeInterval) -> Bool {
        Date().addingTimeInterval(leewaySeconds) >= expiresAt
    }

    enum CodingKeys: String, CodingKey {
        case accessToken = "access_token"
        case refreshToken = "refresh_token"
        case tokenType = "token_type"
        case expiresIn = "expires_in"
        case expiresAtUnix = "expires_at"
        case user
    }

    public init(accessToken: String, refreshToken: String, tokenType: String, expiresAt: Date, user: AuthUser) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.tokenType = tokenType
        self.expiresAt = expiresAt
        self.user = user
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.accessToken = try container.decode(String.self, forKey: .accessToken)
        self.refreshToken = try container.decode(String.self, forKey: .refreshToken)
        self.tokenType = try container.decodeIfPresent(String.self, forKey: .tokenType) ?? "bearer"
        self.user = try container.decode(AuthUser.self, forKey: .user)
        if let unix = try container.decodeIfPresent(TimeInterval.self, forKey: .expiresAtUnix) {
            self.expiresAt = Date(timeIntervalSince1970: unix)
        } else if let seconds = try container.decodeIfPresent(TimeInterval.self, forKey: .expiresIn) {
            self.expiresAt = Date().addingTimeInterval(seconds)
        } else {
            // No expiry advertised: treat as already stale so the next
            // call refreshes rather than trusting an unknown lifetime.
            self.expiresAt = Date()
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(accessToken, forKey: .accessToken)
        try container.encode(refreshToken, forKey: .refreshToken)
        try container.encode(tokenType, forKey: .tokenType)
        try container.encode(expiresAt.timeIntervalSince1970, forKey: .expiresAtUnix)
        try container.encode(user, forKey: .user)
    }
}

/// The signed-in user. `userMetadata` carries `full_name` / `name`
/// (the web app stores the display name in auth metadata only —
/// A coding key for a dictionary with unknown keys (user metadata).
/// Used by `AuthUser` to read string values tolerantly, ignoring
/// non-string values instead of failing the whole map.
private struct DynamicCodingKey: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
}

/// live.js:538-540, 3367-3370).
public struct AuthUser: Equatable, Codable {
    public let id: UUID
    public let email: String?
    public let userMetadata: [String: String]

    /// First the `full_name` metadata, then `name`, then nothing —
    /// the caller falls back to the email (live.js:544-548).
    public var displayName: String? {
        userMetadata["full_name"] ?? userMetadata["name"]
    }

    enum CodingKeys: String, CodingKey {
        case id, email
        case userMetadata = "user_metadata"
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(UUID.self, forKey: .id)
        self.email = try container.decodeIfPresent(String.self, forKey: .email)
        // Tolerate non-string values (audit P1-5): keep the string
        // values, ignore the rest. One boolean claim (e.g. from an
        // OAuth provider) used to fail the whole [String: String]
        // decode and nuke the display name everywhere.
        if let meta = try? container.nestedContainer(keyedBy: DynamicCodingKey.self, forKey: .userMetadata) {
            var kept: [String: String] = [:]
            for key in meta.allKeys {
                if let value = try? meta.decode(String.self, forKey: key) {
                    kept[key.stringValue] = value
                }
            }
            self.userMetadata = kept
        } else {
            self.userMetadata = [:]
        }
    }

    public init(id: UUID, email: String?, userMetadata: [String: String] = [:]) {
        self.id = id
        self.email = email
        self.userMetadata = userMetadata
    }
}

/// The outcome of a sign-up attempt. Email confirmation is OFF in
/// the live project (HANDOFF.md §4), so sign-up normally returns a
/// session immediately — but the `.needsConfirmation` case covers a
/// future flip of that setting instead of failing mysteriously.
public enum SignUpOutcome {
    case signedIn(AuthSession)
    case needsConfirmation
}

/// Where a session is persisted. The default implementation is
/// the shared App Group Keychain item (`KeychainSessionStore`);
/// Face ID unlock swaps in the biometric Keychain store
/// (`BiometricSessionStore`) via `replaceSessionStore` — the client
/// only ever talks to this protocol, so the swap is a single call
/// and every later save (refresh, password change) follows the
/// active store.
public protocol SessionStore: AnyObject {
    func load() -> AuthSession?
    func save(_ session: AuthSession?)
}

/// UserDefaults-backed store. LEGACY / MIGRATION SOURCE ONLY
/// (build 64, audit F-17): the pre-build-64 default kept the
/// session JSON in plaintext UserDefaults. It must never be
/// installed as the client's active store again — the default is
/// `KeychainSessionStore`. It survives for two uses: the one-time
/// migration of a pre-build-64 session into the Keychain
/// (`KeychainSessionStore.migrateLegacyCopies`), and tests that
/// need a trivially inspectable store. Key is versioned so a
/// future store migration can be detected.
public final class UserDefaultsSessionStore: SessionStore {
    private let defaults: UserDefaults
    private let key: String

    public init(defaults: UserDefaults = .standard, key: String = "onbudget.supabase.session.v1") {
        self.defaults = defaults
        self.key = key
    }

    public func load() -> AuthSession? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(AuthSession.self, from: data)
    }

    public func save(_ session: AuthSession?) {
        if let session {
            let data = try? JSONEncoder().encode(session)
            defaults.set(data, forKey: key)
        } else {
            defaults.removeObject(forKey: key)
        }
    }
}

/// A session store that keeps the shared App Group Keychain item
/// in sync (build 64, audit F-17 — the mirror target used to be
/// App Group UserDefaults, build 40, which kept the tokens in
/// plaintext in the shared container). The widget extension reads
/// the session from that same shared Keychain item
/// (`KeychainSessionStore`), so the mirror is what lets the widget
/// fetch fresh numbers when the app's active store is NOT itself
/// the shared item — i.e. when Face ID unlock is on and the active
/// store is the biometric Keychain item, which the widget cannot
/// read. When the active store IS the shared Keychain item (the
/// default), there is nothing to mirror: the store already is the
/// shared item, and the mirror is a no-op. Reads always come from
/// the real store, so the app's auth behavior is unchanged.
/// Sign-out clears both copies.
public final class MirroredSessionStore: SessionStore {
    private let inner: SessionStore
    /// The shared Keychain copy, or nil when the inner store is
    /// already the shared item (nothing to mirror) — see init.
    private let mirrorKeychain: KeychainSessionStore?

    public init(inner: SessionStore, groupID: String = WidgetSnapshotStore.groupID) {
        self.inner = inner
        // Already the shared item: mirroring would write the same
        // Keychain item twice. Anything else (notably the
        // biometric store) gets a mirror so the widget can still
        // read the session.
        if inner is KeychainSessionStore {
            self.mirrorKeychain = nil
        } else {
            self.mirrorKeychain = KeychainSessionStore(accessGroup: groupID)
        }
    }

    /// The store this mirror wraps, so callers that need to know
    /// the real storage (e.g. "is the session in the Keychain?")
    /// can look through the mirror instead of seeing only the
    /// wrapper.
    public var wrappedStore: SessionStore { inner }

    /// The Keychain item this mirror writes to, if it mirrors at
    /// all. `SupabaseClient.replaceSessionStore` uses it so a store
    /// swap never deletes storage the new store just wrote to.
    var mirrorStorageIdentity: String? { mirrorKeychain?.storageIdentity }

    public func load() -> AuthSession? {
        inner.load()
    }

    public func save(_ session: AuthSession?) {
        inner.save(session)
        mirrorKeychain?.save(session)
    }

    /// Clears only the inner store (e.g. the biometric Keychain
    /// item) without touching the shared Keychain mirror. Used when
    /// the session is MOVING to a new store, not being removed: the
    /// new store just wrote the session to the mirror, and a plain
    /// save(nil) here would remove that same mirror key. When the
    /// session is being removed outright (sign-out /
    /// delete-account), save(nil) is the right call — it clears
    /// the mirror too.
    public func clearInner() {
        inner.save(nil)
    }
}

/// In-memory store, for tests and for callers that manage persistence
/// themselves.
public final class InMemorySessionStore: SessionStore {
    private var stored: AuthSession?
    private let lock = NSLock()

    public init() {}

    public func load() -> AuthSession? {
        lock.lock(); defer { lock.unlock() }
        return stored
    }

    public func save(_ session: AuthSession?) {
        lock.lock(); defer { lock.unlock() }
        stored = session
    }
}

// MARK: - Transport

/// A single HTTP round-trip. `URLSessionTransport` below is the real
/// implementation; tests assert on the `URLRequest` builders instead
/// of going through the network.
/// `Sendable`: `fetchAllPages` fetches pages concurrently
/// through the one transport (speed, Dec 15, 2026).
/// `URLSessionTransport` is thread-safe by construction; test
/// stubs declare `@unchecked Sendable` and guard their state.
public protocol HTTPTransport: AnyObject, Sendable {
    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse)
}

/// `URLSession` transport built on a completion-handler data task
/// (deliberately not `URLSession.data(for:)` — the continuation form
/// compiles identically on Linux and Apple platforms).
public final class URLSessionTransport: HTTPTransport, @unchecked Sendable {
    private let session: URLSession

    public init(session: URLSession = .shared) {
        self.session = session
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await withCheckedThrowingContinuation { continuation in
            let task = session.dataTask(with: request) { data, response, error in
                if let error = error as? URLError {
                    continuation.resume(throwing: OnBudgetError.fromURLError(error))
                    return
                }
                if let error {
                    continuation.resume(throwing: OnBudgetError.networkError(error.localizedDescription))
                    return
                }
                guard let data, let httpResponse = response as? HTTPURLResponse else {
                    continuation.resume(throwing: OnBudgetError.unknown("No response from the server."))
                    return
                }
                continuation.resume(returning: (data, httpResponse))
            }
            task.resume()
        }
    }
}

// MARK: - Auth client

/// Supabase Auth (GoTrue REST) plus the session the rest of the API
/// layer authenticates with. Owns:
///   - sign-up / sign-in / sign-out
///   - password reset request (email link) and password change
///   - profile name / email update
///   - session persistence + refresh, and "sign-in expired" detection
///
/// All other clients (`PostgrestClient`, `RPCClient`,
/// `EdgeFunctionsClient`) authenticate through `validAccessToken()`,
/// so a 401 anywhere in the app funnels through the same refresh +
/// expiry path.
///
/// Thread-safety: the stored session and the in-flight refresh task
/// are guarded by a lock; concurrent callers coalesce onto one
/// refresh instead of racing the refresh-token endpoint.
/// The class is `@unchecked Sendable` because that mutable state is
/// only ever touched under `lock` (the `lazy` API clients are
/// created once and then read-only).
public final class SupabaseClient: @unchecked Sendable {
    public let configuration: SupabaseConfiguration
    /// The active persistence. Swapped only through
    /// `replaceSessionStore`, which migrates the live session and
    /// clears the old store — never assigned directly.
    public private(set) var store: SessionStore
    private let transport: HTTPTransport

    /// Whether a refused token refresh clears the persisted session
    /// (build 51, widget refresh, owner Nov 20, 2026). The app's
    /// main client keeps the default `true`: a dead refresh token
    /// means the session is dead, so clearing it forces re-sign-in
    /// instead of retrying a dead token forever. A throwaway /
    /// extension client (the widget refresher) must pass `false`:
    /// it shares the App Group Keychain item with the app, and
    /// clearing on a refused refresh would DELETE that shared item
    /// — permanently sticking the widget until the user opens the app
    /// again. With `false`, a refused refresh still throws
    /// `.sessionExpired` (the fetch fails), but the persisted
    /// session survives for a later tap / background run, once the
    /// app has re-saved a valid one. Sign-out and delete-account
    /// clear unconditionally — this flag only gates the refused-
    /// refresh path.
    public let clearsSessionOnRefusedRefresh: Bool

    private let lock = NSLock()
    private var _session: AuthSession?
    private var refreshBox: RefreshTaskBox?

    /// The API clients, authenticated through this client's session.
    /// Screens use these — e.g. `client.postgrest.transactionsPage(…)`.
    public lazy var postgrest: PostgrestClient = PostgrestClient(
        configuration: configuration,
        tokenProvider: { [weak self] in
            guard let self else { throw OnBudgetError.sessionExpired }
            return try await self.validAccessToken()
        },
        transport: transport
    )
    public lazy var rpcs: RPCClient = RPCClient(
        configuration: configuration,
        tokenProvider: { [weak self] in
            guard let self else { throw OnBudgetError.sessionExpired }
            return try await self.validAccessToken()
        },
        transport: transport
    )
    public lazy var functions: EdgeFunctionsClient = EdgeFunctionsClient(
        configuration: configuration,
        tokenProvider: { [weak self] in
            guard let self else { throw OnBudgetError.sessionExpired }
            return try await self.validAccessToken()
        },
        transport: transport
    )

    public init(
        configuration: SupabaseConfiguration = .live,
        store: SessionStore? = nil,
        transport: HTTPTransport? = nil,
        clearsSessionOnRefusedRefresh: Bool = true
    ) {
        self.configuration = configuration
        self.store = store ?? KeychainSessionStore.migrated()
        self.transport = transport ?? URLSessionTransport()
        self.clearsSessionOnRefusedRefresh = clearsSessionOnRefusedRefresh
        self._session = self.store.load()
    }

    // MARK: Session state

    /// The currently stored session, if any (may be expired).
    public var currentSession: AuthSession? {
        lock.lock(); defer { lock.unlock() }
        return _session
    }

    public var isSignedIn: Bool { currentSession != nil }

    /// A valid access token, refreshing first when the stored token is
    /// stale. Throws `.sessionExpired` when there is no session or the
    /// refresh is refused (bad/expired refresh token) — the caller
    /// must send the user to sign in again.
    public func validAccessToken() async throws -> String {
        let session = currentSession
        guard let session else { throw OnBudgetError.sessionExpired }
        if !session.needsRefresh(leewaySeconds: configuration.refreshLeewaySeconds) {
            return session.accessToken
        }
        return try await refreshAccessToken()
    }

    /// Force a refresh even when the token looks fresh (used after a
    /// 401, mirroring the web client's getSession re-check).
    public func refreshAccessToken() async throws -> String {
        let box: RefreshTaskBox = lock.synchronized {
            if let existing = refreshBox { return existing }
            let created = RefreshTaskBox(Task<String, Error> { [weak self] in
                guard let self else { throw OnBudgetError.sessionExpired }
                let newSession = try await self.performRefresh()
                self.setSession(newSession)
                return newSession.accessToken
            })
            refreshBox = created
            return created
        }
        do {
            let token = try await box.task.value
            lock.synchronized { if refreshBox === box { refreshBox = nil } }
            return token
        } catch {
            lock.synchronized { if refreshBox === box { refreshBox = nil } }
            throw error
        }
    }

    private func setSession(_ session: AuthSession?) {
        // Capture the store under the same lock the swap uses, so a
        // save always lands in the store that was active when the
        // session was set — never in one just cleared by a swap.
        let targetStore: SessionStore = lock.synchronized {
            _session = session
            return store
        }
        targetStore.save(session)
    }

    /// Install a session obtained outside the password flow. Face ID
    /// unlock restores the tokens it stored in the Keychain; the
    /// session is then the live one (refresh, sign-out and expiry
    /// all behave as if the user had just signed in).
    public func restoreSession(_ session: AuthSession) {
        setSession(session)
    }

    /// Swap the persistence store, migrating the live session to the
    /// new store and clearing the old one. Face ID opt-in swaps to
    /// the biometric Keychain store; opt-out (and dropping a dead or
    /// invalidated protected session) swaps back to the default
    /// Keychain store. The new store is saved first, so a failure
    /// to write the new store can never lose the session before the
    /// old copy is cleared; swapping to the store already in use is
    /// a no-op re-save. The swap itself is under the session lock
    /// so a concurrent refresh cannot write to a store that has
    /// just been cleared.
    ///
    /// Build 48 (widget sync, owner Nov 19, 2026): the widget must
    /// always be able to find the session. Sign-in, Face ID
    /// opt-in/out, sign-out and delete-account all replace the
    /// store, and each bare replacement silently dropped the
    /// widget's session — the widget extension's session went stale
    /// and the sync button did nothing (no session to fetch with).
    /// The active store is now always widget-visible: either it IS
    /// the shared App Group Keychain item (the default
    /// `KeychainSessionStore`), or it is wrapped in a
    /// MirroredSessionStore that keeps that shared item in sync
    /// (the biometric store). The one exception is
    /// InMemorySessionStore (remember-me off, and tests): a session
    /// the user chose not to persist must not be persisted into the
    /// App Group either.
    public func replaceSessionStore(_ newStore: SessionStore) {
        let wrapped: SessionStore
        if newStore is InMemorySessionStore {
            wrapped = newStore
        } else if let mirrored = newStore as? MirroredSessionStore {
            wrapped = mirrored
        } else {
            wrapped = MirroredSessionStore(inner: newStore)
        }
        let session = currentSession
        let oldStore: SessionStore = lock.synchronized {
            let old = store
            store = wrapped
            return old
        }
        if oldStore === wrapped {
            wrapped.save(session)
            return
        }
        wrapped.save(session)
        if session == nil {
            // Sign-out / delete-account: nothing to keep — clear
            // everything, mirror included.
            oldStore.save(nil)
        } else if unwrappedStore(oldStore) !== unwrappedStore(wrapped) {
            // The session is only MOVING to a DIFFERENT store: clear
            // the old store's own storage, but not the shared App
            // Group mirror — the new store just wrote the session to
            // that same mirror key, and the old store's save(nil)
            // would remove it again. A bare old store is cleared
            // as-is; a mirrored one is unwrapped to its inner store
            // first.
            //
            // When the old and new stores share the SAME underlying
            // store (e.g. re-enabling Face ID wraps the same
            // Keychain store in a fresh mirror), there is nothing to
            // clear — the new store just wrote the session to that
            // very store, and clearing the old one would delete it
            // again. (Build 48 fix: the first cloud run caught
            // re-enable deleting the Keychain item.)
            //
            // F-17 (build 64): "same store" also covers two
            // different objects over the SAME shared Keychain item.
            // Opting in to Face ID replaces a default Keychain
            // store with the biometric store, whose mirror just
            // wrote the session back to that very item; clearing
            // the old store would delete it again. The object
            // identity check above cannot see that, so
            // `newStoreCoversOldStorage` covers the same-item case
            // before anything is cleared.
            if !newStoreCoversOldStorage(wrapped, oldStore) {
                clearStoreKeepingMirror(oldStore)
            }
        }
    }

    /// The real storage behind a store — a MirroredSessionStore
    /// unwrapped to the store it wraps, anything else as-is. Two
    /// stores that share the same underlying storage are the same
    /// store for clearing purposes, even when wrapped in different
    /// mirrors.
    private func unwrappedStore(_ store: SessionStore) -> SessionStore {
        var current = store
        while let mirrored = current as? MirroredSessionStore {
            current = mirrored.wrappedStore
        }
        return current
    }

    /// True when the new store — its inner store, or its mirror —
    /// writes to the same storage the old store used. Only Keychain
    /// stores can share storage across different objects (same
    /// access group + service + account = same item); every other
    /// store type is identified by its object, which the caller
    /// already checked. Used by `replaceSessionStore` so a swap
    /// never deletes a shared Keychain item the new store just
    /// wrote (F-17, build 64).
    private func newStoreCoversOldStorage(_ newStore: SessionStore, _ oldStore: SessionStore) -> Bool {
        guard let oldKeychain = unwrappedStore(oldStore) as? KeychainSessionStore else {
            return false
        }
        let identity = oldKeychain.storageIdentity
        if let newKeychain = unwrappedStore(newStore) as? KeychainSessionStore,
           newKeychain.storageIdentity == identity {
            return true
        }
        if let mirrored = newStore as? MirroredSessionStore,
           mirrored.mirrorStorageIdentity == identity {
            return true
        }
        return false
    }

    /// Clears a store's own storage without touching the shared App
    /// Group mirror: a MirroredSessionStore is unwrapped to its
    /// inner store first (its save(nil) would also remove the
    /// mirror key the new store just wrote). A bare store is
    /// cleared as-is.
    private func clearStoreKeepingMirror(_ store: SessionStore) {
        if let mirrored = store as? MirroredSessionStore {
            mirrored.clearInner()
        } else {
            store.save(nil)
        }
    }

    // MARK: - Auth flows

    /// Sign in with email + password (live.js:2412-2438). A wrong
    /// email/password maps to `.validationFailed("Incorrect email or
    /// password")` — never naming which field was wrong.
    @discardableResult
    public func signIn(email: String, password: String) async throws -> AuthSession {
        let body: [String: Any] = ["email": email, "password": password]
        let request = try Self.authRequest(
            configuration: configuration,
            path: "token",
            queryItems: [URLQueryItem(name: "grant_type", value: "password")],
            method: "POST",
            accessToken: nil,
            jsonBody: body
        )
        let session: AuthSession = try await performAuthRequest(request)
        setSession(session)
        return session
    }

    /// Create an account. The name is REQUIRED by the app (live.js
    /// sign-up name step, Nov 4): it is stored as auth metadata
    /// `full_name` at sign-up time, never as a separate call.
    /// Email confirmation is ON in the live project (owner, Nov 12,
    /// 2026), so this returns `.needsConfirmation` and the caller
    /// shows the "check your email" state; `.signedIn` covers the
    /// setting being off.
    /// Sign up (live.js:2659). `redirectTo` is the confirmation
    /// email's destination: the native app passes
    /// `onbudget://email-confirmed` so tapping the link opens the
    /// app and confirms the address in place (owner, Nov 12, 2026 —
    /// confirmations turned back on). With no redirect the link goes
    /// to the project's Site URL. The confirmation itself happens on
    /// Supabase's server when the link is fetched, so the email is
    /// confirmed even if the deep link cannot open on that device —
    /// the user then just signs in.
    public func signUp(email: String, password: String, fullName: String, redirectTo: URL? = nil) async throws -> SignUpOutcome {
        var body: [String: Any] = [
            "email": email,
            "password": password,
            "data": ["full_name": fullName],
        ]
        if let redirectTo { body["redirect_to"] = redirectTo.absoluteString }
        let request = try Self.authRequest(
            configuration: configuration,
            path: "signup",
            method: "POST",
            accessToken: nil,
            jsonBody: body
        )
        let (data, response) = try await transport.send(request)
        guard (200...299).contains(response.statusCode) else {
            throw OnBudgetError.fromAuthResponse(status: response.statusCode, data: data)
        }
        // With confirmation on, GoTrue returns a user with no session.
        if let session = try? JSONDecoder().decode(AuthSession.self, from: data),
           !session.accessToken.isEmpty {
            setSession(session)
            return .signedIn(session)
        }
        return .needsConfirmation
    }

    /// Sign out. The local session is cleared even if the network call
    /// fails — a sign-out must never leave credentials behind on a
    /// shared device (live.js:2601-2615).
    public func signOut() async {
        if let token = currentSession?.accessToken {
            let request = try? Self.authRequest(
                configuration: configuration,
                path: "logout",
                method: "POST",
                accessToken: token,
                jsonBody: [:]
            )
            if let request { _ = try? await transport.send(request) }
        }
        setSession(nil)
        // Back to the default store (audit P1-4): with Face ID
        // enabled the store is the biometric Keychain one, and the
        // next password sign-in would save straight into it —
        // silently re-enabling biometric unlock with no opt-in,
        // against the documented rule. Swapping back means the next
        // sign-in lands in the default (non-biometric) Keychain
        // store and Face ID stays off until the user opts in again
        // in Settings.
        replaceSessionStore(KeychainSessionStore())
    }

    /// Request a password-reset email (live.js:2399-2410). The reply
    /// wording is deliberately generic either way — it must not reveal
    /// whether an account exists for the address.
    /// - Parameter redirectTo: the allow-listed URL the reset link
    ///   returns to. The web app uses its `reset.html` page; the
    ///   native app must pass its own allow-listed deep link (or nil
    ///   to use the project's Site URL). The reset page then completes
    ///   the flow with `updateUser(password:)` while the recovery
    ///   session is active (see `reset.html:43-67`).
    public func requestPasswordReset(email: String, redirectTo: URL? = nil) async throws {
        var body: [String: Any] = ["email": email]
        if let redirectTo { body["redirect_to"] = redirectTo.absoluteString }
        let request = try Self.authRequest(
            configuration: configuration,
            path: "recover",
            method: "POST",
            accessToken: nil,
            jsonBody: body
        )
        let (data, response) = try await transport.send(request)
        guard (200...299).contains(response.statusCode) else {
            throw OnBudgetError.fromAuthResponse(status: response.statusCode, data: data)
        }
    }

    /// Exchange a PKCE recovery code from a password-reset deep link
    /// for a session (`reset.html:43-67` calls
    /// `exchangeCodeForSession(code)`). The native reset link is
    /// `onbudget://reset-password?code=…` (see AppDeepLinks). A bad
    /// code throws; the caller shows "This reset link could not be
    /// used. Request a new one from the sign-in screen."
    @discardableResult
    public func exchangeRecoveryCode(_ code: String) async throws -> AuthSession {
        let body: [String: Any] = ["auth_code": code]
        let request = try Self.authRequest(
            configuration: configuration,
            path: "token",
            queryItems: [URLQueryItem(name: "grant_type", value: "pkce")],
            method: "POST",
            accessToken: nil,
            jsonBody: body
        )
        let session: AuthSession = try await performAuthRequest(request)
        setSession(session)
        return session
    }

    /// Adopt a session from tokens carried by an auth deep link
    /// (`#access_token=…&refresh_token=…`) — the recovery link
    /// (`onbudget://reset-password`) and the sign-up confirmation
    /// link (`onbudget://email-confirmed`) both arrive this way.
    /// The tokens are validated by fetching the user, which also
    /// stores the resulting session — so `changePassword(_:)` can
    /// run as the recovering user, and a confirmed sign-up lands
    /// signed in. A bad token throws and no session is stored.
    public func adoptSessionFromTokens(accessToken: String, refreshToken: String, expiresIn: TimeInterval) async throws {
        let request = try Self.authRequest(
            configuration: configuration,
            path: "user",
            method: "GET",
            accessToken: accessToken,
            jsonBody: nil
        )
        let (data, response) = try await transport.send(request)
        guard (200...299).contains(response.statusCode) else {
            throw OnBudgetError.fromAuthResponse(status: response.statusCode, data: data)
        }
        do {
            let user = try JSONDecoder().decode(AuthUser.self, from: data)
            setSession(AuthSession(
                accessToken: accessToken, refreshToken: refreshToken,
                tokenType: "bearer",
                expiresAt: Date().addingTimeInterval(expiresIn), user: user))
        } catch {
            throw OnBudgetError.decodingError("Could not read the signed-in user.")
        }
    }

    /// Change the password for the signed-in user (live.js:3342-3355).
    /// Minimum 8 characters — enforced by the caller before this call,
    /// matching the web UI.
    public func changePassword(_ newPassword: String) async throws {
        _ = try await updateUser(["password": newPassword])
    }

    /// Save the profile display name (auth metadata only — no SQL,
    /// live.js:3367-3379).
    @discardableResult
    public func updateDisplayName(_ name: String) async throws -> AuthUser {
        try await updateUser(["data": ["full_name": name]])
    }

    /// Change the sign-in email. A confirmation goes to the NEW
    /// address; the sign-in email does not change until it is
    /// confirmed (live.js:3381-3395).
    @discardableResult
    public func updateEmail(_ email: String) async throws -> AuthUser {
        try await updateUser(["email": email])
    }

    /// Re-read the current user from GoTrue (live.js:372, 497).
    public func getUser() async throws -> AuthUser {
        let token = try await validAccessToken()
        let request = try Self.authRequest(
            configuration: configuration,
            path: "user",
            method: "GET",
            accessToken: token,
            jsonBody: nil
        )
        let (data, response) = try await transport.send(request)
        guard (200...299).contains(response.statusCode) else {
            throw OnBudgetError.fromAuthResponse(status: response.statusCode, data: data)
        }
        do {
            return try JSONDecoder().decode(AuthUser.self, from: data)
        } catch {
            throw OnBudgetError.decodingError("Could not read the signed-in user.")
        }
    }

    /// Delete the account via the `delete-account` Edge Function, then
    /// sign out locally. The function deletes the user and — when the
    /// caller is the last member — the household too; it is all-or-
    /// nothing per step (live.js:3324-3340, delete-account/index.ts).
    /// The UI must confirm twice before calling this.
    public func deleteAccount() async throws {
        _ = try await functions.deleteAccount()
        setSession(nil)
        // Same store swap as signOut (audit P1-4): the next sign-in
        // must not silently re-enable biometric unlock.
        replaceSessionStore(KeychainSessionStore())
    }

    // MARK: - Internals

    private func updateUser(_ fields: [String: Any]) async throws -> AuthUser {
        let token = try await validAccessToken()
        let request = try Self.authRequest(
            configuration: configuration,
            path: "user",
            method: "PUT",
            accessToken: token,
            jsonBody: fields
        )
        let (data, response) = try await transport.send(request)
        guard (200...299).contains(response.statusCode) else {
            throw OnBudgetError.fromAuthResponse(status: response.statusCode, data: data)
        }
        do {
            let user = try JSONDecoder().decode(AuthUser.self, from: data)
            // Keep the stored session's user in sync with the update.
            if let session = currentSession {
                let updated = AuthSession(
                    accessToken: session.accessToken,
                    refreshToken: session.refreshToken,
                    tokenType: session.tokenType,
                    expiresAt: session.expiresAt,
                    user: user
                )
                setSession(updated)
            }
            return user
        } catch {
            throw OnBudgetError.decodingError("Could not read the updated user.")
        }
    }

    private func performRefresh() async throws -> AuthSession {
        // A sibling process (the widget extension / background
        // task) shares this session store and rotates the refresh
        // token when it refreshes (WidgetSnapshotRefresher). This
        // client's in-memory copy then goes stale: refreshing with
        // the rotated-away token is refused (400/401) and the app
        // clears a live session — the "sign-in expired" the owner
        // hit Dec 9, 2026. Adopt the stored session when it is for
        // the same user and newer (later expiry) than the in-memory
        // copy, so the refresh uses the token that is still valid.
        // An older or other-user stored session is never adopted.
        if let stored = store.load(),
           let current = currentSession,
           stored.user.id == current.user.id,
           stored.refreshToken != current.refreshToken,
           stored.expiresAt > current.expiresAt {
            setSession(stored)
        }
        guard let refreshToken = currentSession?.refreshToken else {
            throw OnBudgetError.sessionExpired
        }
        let body: [String: Any] = ["refresh_token": refreshToken]
        let request = try Self.authRequest(
            configuration: configuration,
            path: "token",
            queryItems: [URLQueryItem(name: "grant_type", value: "refresh_token")],
            method: "POST",
            accessToken: nil,
            jsonBody: body
        )
        let (data, response) = try await transport.send(request)
        guard (200...299).contains(response.statusCode) else {
            // A refused refresh means the session is dead: clear it
            // so the app does not keep retrying a dead token —
            // unless this is a throwaway / extension client
            // (clearsSessionOnRefusedRefresh == false, build 51):
            // the widget extension shares the App Group Keychain
            // item with the app, and clearing here would DELETE
            // that shared item and stick the widget until the app
            // is opened again. The throw still reports
            // `.sessionExpired`, so the caller fails the same way —
            // only the persisted session survives.
            if response.statusCode == 401 || response.statusCode == 400 {
                if clearsSessionOnRefusedRefresh { setSession(nil) }
                throw OnBudgetError.sessionExpired
            }
            throw OnBudgetError.fromAuthResponse(status: response.statusCode, data: data)
        }
        do {
            return try JSONDecoder().decode(AuthSession.self, from: data)
        } catch {
            throw OnBudgetError.decodingError("Could not read the refreshed session.")
        }
    }

    private func performAuthRequest(_ request: URLRequest) async throws -> AuthSession {
        let (data, response) = try await transport.send(request)
        guard (200...299).contains(response.statusCode) else {
            throw OnBudgetError.fromAuthResponse(status: response.statusCode, data: data)
        }
        do {
            return try JSONDecoder().decode(AuthSession.self, from: data)
        } catch {
            throw OnBudgetError.decodingError("Could not read the session.")
        }
    }

    /// Build a GoTrue request. Pure (no network) so tests can assert
    /// on method, URL, headers, and body.
    static func authRequest(
        configuration: SupabaseConfiguration,
        path: String,
        queryItems: [URLQueryItem] = [],
        method: String,
        accessToken: String?,
        jsonBody: [String: Any]?
    ) throws -> URLRequest {
        // appendingPathComponent (never relative-URL resolution: a base
        // of “…/auth/v1” would resolve “token” to “…/auth/token”).
        var components = URLComponents(
            url: configuration.authBaseURL.appendingPathComponent(path),
            resolvingAgainstBaseURL: false
        )
        if !queryItems.isEmpty { components?.queryItems = queryItems }
        guard let url = components?.url else {
            throw OnBudgetError.unknown("Invalid auth URL.")
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.timeoutInterval = configuration.requestTimeoutSeconds
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(configuration.anonKey, forHTTPHeaderField: "apikey")
        if let accessToken {
            request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        }
        if let jsonBody {
            request.httpBody = try JSONSerialization.data(withJSONObject: jsonBody, options: [])
        }
        return request
    }
}

/// Identity box for the in-flight refresh task (Task itself is a
/// struct and has no identity to compare).
private final class RefreshTaskBox {
    let task: Task<String, Error>
    init(_ task: Task<String, Error>) { self.task = task }
}

// MARK: - NSLock convenience

private extension NSLock {
    /// Named `synchronized` (not `withLock`) so it can never clash
    /// with an SDK-provided `withLock` on NSLock.
    func synchronized<T>(_ body: () -> T) -> T {
        lock()
        defer { unlock() }
        return body()
    }
}
