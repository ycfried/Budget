// STAGE — Settings: Teller Connect presentation (test, Jan 1, 2027).
//
// Teller Connect runs as Teller's own hosted UI inside a
// WKWebView: the page (`TellerConnectPage.html` in the kit)
// loads only https://cdn.teller.io/connect/connect.js and hands
// it the server-issued config. Bank credentials are typed into
// Teller's hosted iframe, never into app-owned fields — the app
// receives only the enrollment object over the script-message
// bridge. See ios-clone/docs/TELLER_INTEGRATION.md for why this
// is not the TellerKit binary SDK (no SPM package exists to pin;
// the project validator allows exactly one remote package,
// Plaid LinkKit) and for the App Store / credential-safety
// evaluation.
//
// Hardening here:
// - Non-persistent website data store: no bank/Teller cookies
//   or storage survive the flow on device.
// - baseURL nil: the host page gets an opaque origin, so it is
//   same-origin with nothing local.
// - Navigation policy: https (and the initial about:blank)
//   only. Teller's iframe and any bank OAuth redirect inside
//   the flow are https; anything else is refused.
// - Popups (window.open, e.g. a bank OAuth step) load in the
//   same web view instead of being dropped or escaping to
//   Safari with the flow half-finished.
// - One terminal outcome only: success / exit / failure fire
//   once, however many times the page posts.
// - A 10-minute bound, like Plaid Link (audit A-P32): a hung
//   flow must never strand the user on a dead cover. The X
//   always works too.

import SwiftUI
import WebKit
import OnBudgetKit

/// Full-screen Teller Connect cover. Full size, never a fitted
/// sheet (standing popup rule; fitted sheets collapse on iPad).
struct TellerConnectView: View {
    let session: TellerConnectSession
    /// Terminal outcome (success / exited / failed). `ready` is
    /// consumed internally and never reaches here.
    let onOutcome: (TellerConnectOutcome) -> Void
    /// The 10-minute bound fired with no terminal outcome.
    let onTimeout: () -> Void

    @State private var finished = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SheetHeader(
                title: session.isReconnect ? "Reconnect with Teller" : "Connect with Teller",
                onClose: { finish(.exited) }
            )
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 8)
            TellerConnectWebView(session: session) { outcome in
                finish(outcome)
            }
            .ignoresSafeArea(.container, edges: .bottom)
        }
        .background(DesignTokens.surface)
        .task {
            try? await Task.sleep(for: .seconds(600))
            guard !Task.isCancelled, !finished else { return }
            finished = true
            onTimeout()
        }
    }

    private func finish(_ outcome: TellerConnectOutcome) {
        guard !finished else { return }
        finished = true
        onOutcome(outcome)
    }
}

/// The WKWebView hosting Teller Connect. Loads the kit-built
/// page once per session; updates never reload it (a reload
/// mid-flow would restart enrollment and orphan the nonce).
private struct TellerConnectWebView: UIViewRepresentable {
    let session: TellerConnectSession
    let onOutcome: (TellerConnectOutcome) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onOutcome: onOutcome)
    }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.add(
            context.coordinator, name: TellerConnectPage.bridgeName
        )
        let webView = WKWebView(frame: .zero, configuration: configuration)
        webView.navigationDelegate = context.coordinator
        webView.uiDelegate = context.coordinator
        webView.allowsBackForwardNavigationGestures = false
        webView.loadHTMLString(TellerConnectPage.html(session: session), baseURL: nil)
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        // Deliberately empty: the flow owns the page from here.
    }

    static func dismantleUIView(_ webView: WKWebView, coordinator: Coordinator) {
        // WKUserContentController retains its handler strongly;
        // removing it breaks the retain cycle on dismissal.
        webView.configuration.userContentController.removeScriptMessageHandler(
            forName: TellerConnectPage.bridgeName
        )
        webView.stopLoading()
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate, WKUIDelegate {
        private let onOutcome: (TellerConnectOutcome) -> Void
        private var finished = false

        init(onOutcome: @escaping (TellerConnectOutcome) -> Void) {
            self.onOutcome = onOutcome
        }

        // MARK: Bridge

        func userContentController(
            _ userContentController: WKUserContentController,
            didReceive message: WKScriptMessage
        ) {
            guard message.name == TellerConnectPage.bridgeName,
                  let outcome = TellerConnectOutcome.parse(bridgeBody: message.body) else {
                return
            }
            switch outcome {
            case .ready:
                // Connect loaded; the flow continues in-page.
                return
            case .success, .exited, .failed:
                finish(outcome)
            }
        }

        private func finish(_ outcome: TellerConnectOutcome) {
            guard !finished else { return }
            finished = true
            onOutcome(outcome)
        }

        // MARK: Navigation policy

        func webView(
            _ webView: WKWebView,
            decidePolicyFor navigationAction: WKNavigationAction,
            decisionHandler: @escaping (WKNavigationActionPolicy) -> Void
        ) {
            guard let url = navigationAction.request.url else {
                decisionHandler(.cancel)
                return
            }
            // The host page itself (about:blank) plus https only:
            // Teller's iframe, its assets, and any bank OAuth
            // redirect inside the flow. No http, no custom
            // schemes escaping to other apps mid-flow.
            if url.scheme == "about" || url.scheme == "https" {
                decisionHandler(.allow)
            } else {
                decisionHandler(.cancel)
            }
        }

        func webView(
            _ webView: WKWebView,
            didFailProvisionalNavigation navigation: WKNavigation!,
            withError error: Error
        ) {
            // The host page or a main-frame redirect failed to
            // load (offline, DNS, TLS). Subframe failures are
            // Teller's to surface in its own UI; a provisional
            // main-frame failure means Connect never started.
            // A user-cancelled load (dismissal) is not a failure.
            if (error as? URLError)?.code == .cancelled { return }
            finish(.failed)
        }

        // MARK: Popups

        func webView(
            _ webView: WKWebView,
            createWebViewWith configuration: WKWebViewConfiguration,
            for navigationAction: WKNavigationAction,
            windowFeatures: WKWindowFeatures
        ) -> WKWebView? {
            // window.open (bank OAuth): load it in this web view
            // so the flow stays in one place and the bridge
            // keeps working, instead of dropping the navigation.
            if navigationAction.targetFrame == nil,
               let url = navigationAction.request.url,
               url.scheme == "https" {
                webView.load(navigationAction.request)
            }
            return nil
        }
    }
}
// Teller sandbox build trigger
