import Foundation
import UIKit
import UserNotifications
import OnBudgetKit

/// Push-notification coordinator (Nov 16, 2026). Owns the permission
/// prompt, the APNs device token, and tap routing. The AppDelegate
/// forwards system events here; AppViewModel owns the routing and
/// registration closures and marks the app ready after boot.
@MainActor
public final class PushNotificationCoordinator {
    public static let shared = PushNotificationCoordinator()

    /// Route a notification tap: (screen, householdId, notify type).
    /// The type rides along so the router can tell `needs_review`
    /// from `fund_request` — both map to the `.money` screen, but
    /// the Review queue lives on Transactions while fund requests
    /// live on Funds (audit, home, Dec 1, 2026).
    public var routeToScreen: ((NotificationScreen, UUID?, String?) -> Void)?
    /// Register (or unregister) a device token with the server.
    /// A token that arrives before AppViewModel wires this closure
    /// is NOT dropped (Dec 3, 2026 — H-H7): it is held in
    /// `lastDeviceTokenHex` and flushed here the moment the
    /// closure is set, instead of waiting for the next cold boot.
    public var registerToken: ((String, Bool) async -> Void)? {
        didSet {
            guard let hex = lastDeviceTokenHex, hex != lastRegisteredTokenHex else { return }
            lastRegisteredTokenHex = hex
            Task { await registerToken?(hex, false) }
        }
    }

    /// The token already sent to the server (if any) — so a token
    /// is never registered twice across the pre-wire flush and a
    /// later re-registration.
    private var lastRegisteredTokenHex: String?

    /// The last APNs device token hex, for sign-out unregister.
    public private(set) var lastDeviceTokenHex: String?

    /// True once AppViewModel has booted into .app. A tap that
    /// arrives before then is stashed in `pendingPayload`.
    public var isAppReady = false

    /// A notification tap that arrived before the app finished
    /// booting (cold start). AppViewModel consumes it after boot.
    public var pendingPayload: NotificationPayload?

    /// The APNs environment for this build: TestFlight / App Store
    /// use production APNs; development builds use the sandbox.
    public var currentEnvironment: String {
        #if DEBUG
        return "sandbox"
        #else
        return "production"
        #endif
    }

    private init() {}

    /// Ask for permission once, after first sign-in, when Home first
    /// appears with a household loaded. Never at first launch, never
    /// before the value is clear. A decline is respected forever —
    /// never re-prompted, no banner. No custom pre-prompt dialog:
    /// the system prompt is the ask.
    public func requestPermissionIfNeeded() async {
        guard !UserDefaults.standard.bool(forKey: PushNotifications.permissionAskedKey) else { return }
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        guard settings.authorizationStatus == .notDetermined else {
            UserDefaults.standard.set(true, forKey: PushNotifications.permissionAskedKey)
            return
        }
        UserDefaults.standard.set(true, forKey: PushNotifications.permissionAskedKey)
        do {
            _ = try await center.requestAuthorization(options: [.alert, .sound, .badge])
            // Register regardless of the alert grant (Dec 14, 2026
            // — widget auto-update): silent content-available
            // pushes need a device token but no alert permission,
            // and a user who declines banners should still get a
            // current widget.
            UIApplication.shared.registerForRemoteNotifications()
        } catch {
            // Silent: a failed prompt is not the user's problem.
        }
    }

    /// Re-register the token on launch (tokens rotate). Dec 14,
    /// 2026: no longer gated on alert authorization — silent
    /// widget-refresh pushes need the token even when banners are
    /// declined. A no-op only when APNs has not issued a token yet.
    public func reregisterIfAuthorized() async {
        UIApplication.shared.registerForRemoteNotifications()
    }

    /// APNs issued (or re-issued) a device token.
    public func didRegister(deviceToken: Data) {
        let hex = PushNotifications.deviceTokenHex(deviceToken)
        lastDeviceTokenHex = hex
        // Dec 3, 2026 — H-H7: when the registration closure is
        // not wired yet (AppViewModel still booting), the token is
        // held — NOT marked sent — so the didSet flush above
        // sends it the moment the closure lands. A token already
        // sent is never sent twice.
        guard registerToken != nil, hex != lastRegisteredTokenHex else { return }
        lastRegisteredTokenHex = hex
        Task { await registerToken?(hex, false) }
    }

    public func didFailToRegister(error: Error) {
        // Silent: push is best-effort; the app works without it.
    }

    /// A notification tap. Routes when the app is ready; otherwise
    /// stashes it for AppViewModel to consume after boot.
    public func didReceive(payload: NotificationPayload) {
        if isAppReady {
            routeToScreen?(payload.screen, payload.householdId, payload.type)
        } else {
            pendingPayload = payload
        }
    }

    /// The system authorization state, for the Settings Notifications
    /// card.
    public func authorizationStatus() async -> UNAuthorizationStatus {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
    }
}
