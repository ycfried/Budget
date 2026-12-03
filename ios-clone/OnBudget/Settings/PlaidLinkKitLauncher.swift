// STAGE — Settings: real Plaid Link launcher (official LinkKit SDK).
//
// LinkKit 7.x, session-based API (Plaid docs, "Link - iOS", Nov 2026):
// `LinkTokenConfiguration(token:onSuccess:onExit:onEvent:onLoad:)` ->
// `Plaid.createPlaidLinkSession(configuration:)` (throws) ->
// `session.open(using: .viewController(...))`. The session MUST be
// retained for the duration of the flow, so this launcher is a class
// that holds the active session until onSuccess / onExit fires.
// Plaid Link handles bank credentials, MFA, and OAuth itself;
// OnBudget never sees credentials. No WKWebView wrapper.
//
// NOTE (Nov 9, 2026): the brief for this work assumed the old
// Handler API (`LinkKit.Configuration`, `LinkKit.createLink`) —
// LinkKit 7 removed it in favour of the session API above, so the
// implementation follows the current Plaid docs, not the brief.
// CI (build-for-testing) is the type-check: there is no Xcode here.

import LinkKit
import os
import UIKit

/// Real `PlaidLinkLauncher` backed by the official Plaid LinkKit SDK.
final class PlaidLinkKitLauncher: PlaidLinkLauncher {
    /// Retained for the duration of the Link flow; cleared when the
    /// flow ends (success, exit, or setup failure).
    private var activeSession: PlaidLinkSession?

    /// Audit A-P32 (Dec 3, 2026): the Link flow had no timeout — a
    /// hung session (the CI wedged-webview case below, where Link
    /// never fires onSuccess or onExit) stranded Connect on
    /// "Connecting…" with no way out. Ten minutes: generous for a
    /// real bank flow (login, MFA, OAuth app-switch), but finite —
    /// it only fires when Link never calls back at all. The
    /// link-token fetch already has the kit's 30s transport
    /// timeout; this bound is for the interactive flow only.
    private static let linkTimeoutSeconds: TimeInterval = 600
    /// Fires the timeout above; cancelled the moment Link calls
    /// back (see complete).
    private var linkTimeoutTask: Task<Void, Never>?
    /// A checked continuation traps on a second resume, so the
    /// timeout and the Link callbacks share this flag — whichever
    /// fires first wins, the other is a no-op. Both run on the
    /// main thread in practice (LinkKit calls back on main; the
    /// timeout task is @MainActor), so the check-and-set is
    /// serialised there.
    private var linkFinished = false

    /// Link lifecycle, for CI diagnosis only (no UI impact): LinkKit
    /// fires onEvent for every Link event (OPEN, LOADED, pane
    /// changes, errors) and onLoad once the Link pane has loaded.
    /// CI run 42746242404: the Link webview existed in the AX tree
    /// but the sheet never became visible and the webview's AX tree
    /// wedged — with these logs the next run can tell "Link never
    /// opened/loaded" (no events at all) from "Link loaded but the
    /// sheet never presented" (OPEN/LOADED fired, still no sheet).
    /// The events land in the app's console log, captured in the
    /// xcresult diagnostics. The event is logged via
    /// String(describing:) so no LinkEvent member is assumed.
    private static let log = Logger(subsystem: "com.onbudget.ios", category: "PlaidLink")

    func present(linkToken: String) async throws -> PlaidLinkOutcome {
        try await withCheckedThrowingContinuation { continuation in
            Task { @MainActor in
                self.linkFinished = false
                let configuration = LinkTokenConfiguration(
                    token: linkToken,
                    onSuccess: { [self] success in
                        self.complete(
                            .success(
                                publicToken: success.publicToken,
                                institutionName: success.metadata.institution.name
                            ),
                            continuation: continuation
                        )
                    },
                    onExit: { [self] exit in
                        // Plain user cancel: `error` is nil, so the
                        // message is nil and the view shows nothing.
                        self.complete(
                            .exited(errorMessage: exit.error?.localizedDescription),
                            continuation: continuation
                        )
                    },
                    onEvent: { event in
                        Self.log.debug("Link event: \(String(describing: event), privacy: .public)")
                    },
                    onLoad: {
                        Self.log.debug("Link loaded")
                    }
                )
                do {
                    let session = try Plaid.createPlaidLinkSession(configuration: configuration)
                    self.activeSession = session
                    guard let presenter = Self.topViewController() else {
                        self.activeSession = nil
                        continuation.resume(throwing: PlaidLinkError.presentationUnavailable)
                        return
                    }
                    // The timeout starts only once Link is actually
                    // opening — a setup failure above resumes
                    // immediately and needs no bound.
                    self.linkTimeoutTask = Task { @MainActor in
                        try? await Task.sleep(for: .seconds(Self.linkTimeoutSeconds))
                        guard !Task.isCancelled else { return }
                        self.timeOut(continuation: continuation)
                    }
                    session.open(using: .viewController(presenter))
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    /// Ends the flow: releases the session (which breaks the
    /// session -> configuration -> callback -> self retain chain)
    /// and resumes the awaiting `present` call. LinkKit fires
    /// exactly one terminal callback per session, so the
    /// continuation resumes exactly once — and the timeout below
    /// can never resume it second (see `linkFinished`).
    private func complete(
        _ outcome: PlaidLinkOutcome,
        continuation: CheckedContinuation<PlaidLinkOutcome, Error>
    ) {
        guard !linkFinished else { return }
        linkFinished = true
        linkTimeoutTask?.cancel()
        linkTimeoutTask = nil
        activeSession = nil
        continuation.resume(returning: outcome)
    }

    /// The timeout fired before Link called back: drop the hung
    /// session and resume with `.timedOut`, so `startLink` shows
    /// the timeout toast and Connect stops spinning. If Link
    /// already finished, this is a no-op.
    private func timeOut(
        continuation: CheckedContinuation<PlaidLinkOutcome, Error>
    ) {
        guard !linkFinished else { return }
        linkFinished = true
        linkTimeoutTask = nil
        activeSession = nil
        continuation.resume(throwing: PlaidLinkError.timedOut)
    }

    /// The top-most presented view controller of the key window, so
    /// Link presents over whatever the user is looking at (Settings
    /// is itself a full-screen cover).
    @MainActor
    private static func topViewController() -> UIViewController? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let windows = scenes.flatMap { $0.windows }
        guard let window = windows.first(where: { $0.isKeyWindow }) ?? windows.first else {
            return nil
        }
        var top = window.rootViewController
        while let presented = top?.presentedViewController {
            top = presented
        }
        return top
    }
}
