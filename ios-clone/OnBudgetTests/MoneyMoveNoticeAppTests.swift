import XCTest
import SwiftUI
import UIKit
@testable import OnBudget
import OnBudgetKit

/// Automatic money movement notices (owner, Dec 15, 2026 — no
/// silent moves): Home groups the week's moves into one banner;
/// dismissing the group calls `dismiss_money_move_notices` with
/// every notice id, clears the mirrored surplus/late fallback
/// banners so nothing resurrects, and a failure brings the group
/// back with a red toast. Stubbed transport, no network.
@MainActor
final class MoneyMoveNoticeAppTests: XCTestCase {

    private func makeHomeViewModel(
        rpcStatus: Int = 200
    ) -> (HomeViewModel, MoneyMoveStubTransport, AppViewModel) {
        let transport = MoneyMoveStubTransport(rpcStatus: rpcStatus)
        let client = SupabaseClient(store: InMemorySessionStore(), transport: transport)
        client.restoreSession(AuthSession(
            accessToken: "test-access", refreshToken: "test-refresh",
            tokenType: "bearer", expiresAt: Date().addingTimeInterval(3600),
            user: AuthUser(id: UUID(), email: "test@example.com")
        ))
        let appState = AppViewModel(client: client)
        let viewModel = HomeViewModel(client: client, appState: appState, householdId: UUID())
        return (viewModel, transport, appState)
    }

    private func seedGroup(_ viewModel: HomeViewModel) -> MoneyMoveGroup {
        let surplusSourceId = UUID()
        let notices = [
            MoneyMoveNotice(
                id: UUID(), householdId: UUID(),
                eventKey: "debt_payment:2026-12-06:2500", kind: .debtPayment,
                weekStart: "2026-12-06", amountCents: 2500,
                fromName: "Weekly allowance", toName: "Debt"),
            MoneyMoveNotice(
                id: UUID(), householdId: UUID(),
                eventKey: "surplus:2026-12-06:3000:extra_spending", kind: .surplus,
                weekStart: "2026-12-06", amountCents: 3000,
                fromName: "Weekly leftover", toName: "Extra Spending",
                sourceId: surplusSourceId),
        ]
        viewModel.moneyMoveNotices = notices
        viewModel.surplusNotices = [
            SurplusNotice(
                id: surplusSourceId, householdId: UUID(), weekStart: "2026-12-06",
                surplusCents: 3000, amountCents: 3000, shortfallCents: 0,
                destination: .extraSpending, destinationFundId: nil,
                destinationName: "Extra Spending", fellBack: false,
                fallbackReason: nil, dismissedAt: nil,
                createdAt: "2026-12-13T00:00:00Z"),
        ]
        return viewModel.moneyMoveGroups[0]
    }

    /// Dismissing the group sends every notice id in one RPC and
    /// clears the group plus the mirrored surplus fallback banner.
    func testDismissGroupPersistsAndClearsFallback() async {
        let (viewModel, transport, _) = makeHomeViewModel()
        let group = seedGroup(viewModel)
        XCTAssertEqual(viewModel.moneyMoveGroups.count, 1)

        await viewModel.dismissMoneyMoveGroup(group)

        XCTAssertTrue(viewModel.moneyMoveGroups.isEmpty)
        XCTAssertTrue(viewModel.surplusNotices.isEmpty)
        let call = transport.dismissCall
        XCTAssertEqual(call?.path, "/rest/v1/rpc/dismiss_money_move_notices")
        let ids = (call?.body["p_notice_ids"] as? [String]) ?? []
        XCTAssertEqual(Set(ids), Set(group.notices.map { $0.id.uuidString }))
    }

    /// A failed dismissal brings the whole group (and its fallback
    /// banner) back — dismissal is never claimed when it did not
    /// persist — with a red toast.
    func testFailedDismissRestoresGroup() async {
        let (viewModel, _, appState) = makeHomeViewModel(rpcStatus: 400)
        let group = seedGroup(viewModel)

        await viewModel.dismissMoneyMoveGroup(group)

        XCTAssertEqual(viewModel.moneyMoveGroups.count, 1)
        XCTAssertEqual(viewModel.moneyMoveGroups[0].notices.count, 2)
        XCTAssertEqual(viewModel.surplusNotices.count, 1)
        XCTAssertEqual(appState.toast?.kind, .error)
    }

    /// Owner Dec 16, 2026: tapping the banner rendered the popup
    /// as a tiny collapsed strip center screen, twice. Root
    /// cause: `.presentationSizing(.fitted)` measures a
    /// ScrollView root's ideal size (near zero), and the build-171
    /// width pin keyed on the regular size class never fired
    /// because the presented iPad sheet is compact — this test
    /// forced `.regular`, so it passed while the device failed.
    /// The popups now present at standard medium/large detents;
    /// hosted at real sheet widths in BOTH size classes, the
    /// content must fill the proposed width, never a strip.
    func testPopupHostedFillsSheetWidthBothSizeClasses() {
        let (viewModel, _, _) = makeHomeViewModel()
        let group = seedGroup(viewModel)
        for (sizeClass, proposed) in [(UIUserInterfaceSizeClass.compact, CGSize(width: 540, height: 700)),
                                      (.regular, CGSize(width: 600, height: 800)),
                                      (.compact, CGSize(width: 390, height: 700))] {
            let host = UIHostingController(rootView: MoneyMovePopup(
                group: group, onAction: { _ in }, onDismissGroup: {}, onClose: {}))
            host.traitOverrides.horizontalSizeClass = sizeClass
            let size = host.sizeThatFits(in: proposed)
            XCTAssertGreaterThanOrEqual(size.width, proposed.width - 1,
                "popup collapsed to \(size.width)pt at \(sizeClass) / \(proposed.width)pt")
            XCTAssertGreaterThan(size.height, 300, "popup height collapsed to \(size.height)pt")
        }
    }
}

private final class MoneyMoveStubTransport: HTTPTransport, @unchecked Sendable {
    let rpcStatus: Int
    private let lock = NSLock()
    private var _calls: [(path: String, body: [String: Any])] = []

    init(rpcStatus: Int) {
        self.rpcStatus = rpcStatus
    }

    var dismissCall: (path: String, body: [String: Any])? {
        lock.lock(); defer { lock.unlock() }
        return _calls.first { $0.path.hasSuffix("dismiss_money_move_notices") }
    }

    func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let url = request.url!
        let body: [String: Any] = {
            guard let data = request.httpBody,
                  let json = try? JSONSerialization.jsonObject(with: data, options: []) as? [String: Any] else {
                return [:]
            }
            return json
        }()
        if url.path.contains("dismiss_money_move_notices") {
            lock.lock(); _calls.append((url.path, body)); lock.unlock()
            let response = HTTPURLResponse(url: url, statusCode: rpcStatus, httpVersion: nil, headerFields: nil)!
            return (Data(), response)
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        return (Data("[]".utf8), response)
    }
}
