import XCTest
@testable import OnBudget
import OnBudgetKit

/// Surplus destination (owner, Dec 9, 2026): the user can choose
/// where a week-close surplus remainder goes when it releases, but
/// the automatic/default destination is to pay down debt — and it
/// can never happen silently (the Home banner names the amount and
/// where it went). The close-time surplus-to-debt step is unchanged;
/// the setting governs only where the REMAINDER goes.
///
/// These tests drive the real `FundsViewModel.setSurplusDestination`
/// and `HomeViewModel.dismissSurplusNotice` against a stubbed
/// transport (no network): the RPC answers success or a 400, and
/// every other read answers `[]`.
@MainActor
final class SurplusDestinationAppTests: XCTestCase {

    // MARK: - Harness

    private func makeFundsViewModel(
        role: HouseholdRole = .admin,
        rpcStatus: Int = 200,
        rpcBody: Data = Data("\"extra_spending\"".utf8)
    ) -> (FundsViewModel, SurplusStubTransport, UUID) {
        let transport = SurplusStubTransport(rpcStatus: rpcStatus, rpcBody: rpcBody)
        let client = SupabaseClient(store: InMemorySessionStore(), transport: transport)
        client.restoreSession(AuthSession(
            accessToken: "test-access", refreshToken: "test-refresh",
            tokenType: "bearer", expiresAt: Date().addingTimeInterval(3600),
            user: AuthUser(id: UUID(), email: "test@example.com")
        ))
        let householdId = UUID()
        let viewModel = FundsViewModel(context: FundsContext(
            client: client, householdId: householdId, role: role, userId: UUID()))
        return (viewModel, transport, householdId)
    }

    private func makeHomeViewModel(
        rpcStatus: Int = 200
    ) -> (HomeViewModel, SurplusStubTransport, AppViewModel) {
        let transport = SurplusStubTransport(rpcStatus: rpcStatus, rpcBody: Data())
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

    private func notice(destination: SurplusDestination = .extraSpending) -> SurplusNotice {
        SurplusNotice(
            id: UUID(), householdId: UUID(), weekStart: "2026-11-22",
            surplusCents: 1581, amountCents: 1581, shortfallCents: 0,
            destination: destination, destinationFundId: nil,
            destinationName: "Extra Spending", fellBack: false,
            fallbackReason: nil, dismissedAt: nil,
            createdAt: "2026-12-06T00:00:00Z")
    }

    // MARK: - Default is debt

    /// A fresh view model reads debt before any load — the server
    /// DEFAULT, so the Debt card never shows a blank choice while
    /// the setting is still landing.
    func testDefaultIsDebt() {
        let (viewModel, _, _) = makeFundsViewModel()
        XCTAssertEqual(viewModel.surplusDestination, .debt)
        XCTAssertNil(viewModel.surplusDestinationFundId)
        XCTAssertEqual(viewModel.surplusDestinationDisplayName, "Overspent (Past)")
    }

    // MARK: - Choosing Extra Spending

    /// Choosing Extra Spending calls `set_surplus_destination`
    /// with the exact contract shape (p_household_id,
    /// p_destination, no p_fund_id), and the UI state shows the
    /// new choice at once with the success toast naming it.
    func testChoosingExtraSpendingPersistsAndShowsInUIState() async {
        let (viewModel, transport, householdId) = makeFundsViewModel()
        await viewModel.setSurplusDestination(.extraSpending)
        XCTAssertEqual(viewModel.surplusDestination, .extraSpending)
        XCTAssertNil(viewModel.surplusDestinationFundId)
        XCTAssertEqual(viewModel.surplusDestinationDisplayName, "Extra Spending")
        XCTAssertEqual(viewModel.toast?.message, "Leftover at week close goes to Extra Spending.")
        XCTAssertEqual(viewModel.toast?.kind, .success)

        let call = transport.setSurplusDestinationCall
        XCTAssertNotNil(call)
        XCTAssertEqual(call?.path, "/rest/v1/rpc/set_surplus_destination")
        XCTAssertEqual(call?.body["p_household_id"] as? String, householdId.uuidString)
        XCTAssertEqual(call?.body["p_destination"] as? String, "extra_spending")
        XCTAssertNil(call?.body["p_fund_id"])
    }

    /// Choosing an event fund sends its id and shows its name.
    func testChoosingEventFundSendsFundIdAndShowsFundName() async {
        let fundId = UUID()
        let (viewModel, transport, _) = makeFundsViewModel(
            rpcBody: Data("\"event_fund\"".utf8))
        viewModel.eventFunds = [
            EventFund(id: fundId, householdId: UUID(), name: "Chanuka",
                      amountCents: 50000, durationType: "dates",
                      startsOn: "2026-12-01", endsOn: "2026-12-31"),
        ]
        await viewModel.setSurplusDestination(.eventFund, fundId: fundId)
        XCTAssertEqual(viewModel.surplusDestination, .eventFund)
        XCTAssertEqual(viewModel.surplusDestinationFundId, fundId)
        XCTAssertEqual(viewModel.surplusDestinationDisplayName, "Chanuka")
        XCTAssertEqual(viewModel.toast?.message, "Leftover at week close goes to Chanuka.")
        XCTAssertEqual(viewModel.toast?.kind, .success)
        XCTAssertEqual(transport.setSurplusDestinationCall?.body["p_destination"] as? String, "event_fund")
        XCTAssertEqual(transport.setSurplusDestinationCall?.body["p_fund_id"] as? String, fundId.uuidString)
    }

    // MARK: - Failure: no success toast, ever

    /// A failed RPC keeps the old choice showing and shows only
    /// a red toast — never a green toast for a write that did not
    /// happen.
    func testFailedSaveKeepsOldChoiceAndShowsRedToast() async {
        let errorBody = Data(#"{"message": "set_surplus_destination refused"}"#.utf8)
        let (viewModel, transport, _) = makeFundsViewModel(rpcStatus: 400, rpcBody: errorBody)
        await viewModel.setSurplusDestination(.tzedaka)
        XCTAssertEqual(viewModel.surplusDestination, .debt)
        XCTAssertNil(viewModel.surplusDestinationFundId)
        XCTAssertEqual(viewModel.surplusDestinationDisplayName, "Overspent (Past)")
        XCTAssertEqual(viewModel.toast?.kind, .error)
        XCTAssertNotNil(transport.setSurplusDestinationCall)
    }

    /// A member cannot change the destination: the RPC is never
    /// called, the choice stays debt, and the refusal is a red
    /// toast — never silent, never a success toast.
    func testMemberCannotChangeDestination() async {
        let (viewModel, transport, _) = makeFundsViewModel(role: .member)
        await viewModel.setSurplusDestination(.extraSpending)
        XCTAssertEqual(viewModel.surplusDestination, .debt)
        XCTAssertEqual(viewModel.toast?.message, "Only an admin can change where the leftover goes.")
        XCTAssertEqual(viewModel.toast?.kind, .error)
        XCTAssertNil(transport.setSurplusDestinationCall)
    }

    // MARK: - Deleting the surplus-destination fund

    /// Deleting the fund the leftover goes to switches the setting
    /// back to debt FIRST (the server blocks the delete otherwise,
    /// 23514) and then deletes — the setting ends on debt, the
    /// delete succeeds, and only the delete toast shows.
    func testDeletingSurplusDestinationFundSwitchesSettingToDebtFirst() async {
        let fundId = UUID()
        let fund = EventFund(id: fundId, householdId: UUID(), name: "Chanuka",
                             amountCents: 50000, durationType: "dates",
                             startsOn: "2026-12-01", endsOn: "2026-12-31")
        let (viewModel, transport, _) = makeFundsViewModel(rpcBody: Data("\"debt\"".utf8))
        viewModel.eventFunds = [fund]
        viewModel.surplusDestination = .eventFund
        viewModel.surplusDestinationFundId = fundId
        let deleted = await viewModel.deleteEventFund(fund)
        XCTAssertTrue(deleted)
        XCTAssertEqual(viewModel.surplusDestination, .debt)
        XCTAssertNil(viewModel.surplusDestinationFundId)
        XCTAssertEqual(viewModel.toast?.message, "Spending fund deleted — its purchases count as regular spending again.")
        XCTAssertEqual(viewModel.toast?.kind, .success)
        // The switch runs BEFORE the delete, with the contract shape.
        XCTAssertEqual(transport.callPaths, [
            "/rest/v1/rpc/set_surplus_destination",
            "/rest/v1/rpc/delete_event_fund",
        ])
        XCTAssertEqual(transport.setSurplusDestinationCall?.body["p_destination"] as? String, "debt")
        XCTAssertNil(transport.setSurplusDestinationCall?.body["p_fund_id"])
        XCTAssertEqual(transport.deleteEventFundCall?.body["p_fund_id"] as? String, fundId.uuidString)
    }

    /// Deleting any other fund never touches the surplus setting.
    func testDeletingOtherFundDoesNotTouchSurplusSetting() async {
        let fundId = UUID()
        let otherId = UUID()
        let fund = EventFund(id: fundId, householdId: UUID(), name: "Chanuka",
                             amountCents: 50000, durationType: "dates",
                             startsOn: "2026-12-01", endsOn: "2026-12-31")
        let (viewModel, transport, _) = makeFundsViewModel(rpcBody: Data("\"debt\"".utf8))
        viewModel.surplusDestination = .eventFund
        viewModel.surplusDestinationFundId = otherId
        let deleted = await viewModel.deleteEventFund(fund)
        XCTAssertTrue(deleted)
        XCTAssertEqual(viewModel.surplusDestination, .eventFund)
        XCTAssertEqual(viewModel.surplusDestinationFundId, otherId)
        XCTAssertNil(transport.setSurplusDestinationCall)
        XCTAssertNotNil(transport.deleteEventFundCall)
    }

    /// Backstop: the local setting copy is stale (the setting moved
    /// on another device), so the server still blocks the delete
    /// with 23514. The alert reads as plain words naming the fix —
    /// never the raw Postgres constraint text.
    func testBlockedDeleteSurfacesPlainWords() async {
        let errorBody = Data(#"{"code": "23514", "message": "new row for relation \"households\" violates check constraint \"households_surplus_destination_fund_check\""}"#.utf8)
        let fundId = UUID()
        let fund = EventFund(id: fundId, householdId: UUID(), name: "Chanuka",
                             amountCents: 50000, durationType: "dates",
                             startsOn: "2026-12-01", endsOn: "2026-12-31")
        let (viewModel, _, _) = makeFundsViewModel(rpcStatus: 400, rpcBody: errorBody)
        viewModel.surplusDestination = .debt
        let deleted = await viewModel.deleteEventFund(fund)
        XCTAssertFalse(deleted)
        XCTAssertEqual(viewModel.alertTitle, "Could Not Delete Spending Fund")
        XCTAssertEqual(viewModel.alertMessage, "Change the “Leftover at week close” setting first — this fund is where your leftover goes right now.")
        XCTAssertFalse(viewModel.alertMessage?.contains("23514") ?? true)
        XCTAssertFalse(viewModel.alertMessage?.contains("surplus_destination_fund_check") ?? true)
    }

    // MARK: - Banner dismiss

    /// Dismissing the banner calls `dismiss_surplus_notice` and
    /// removes it at once; the next undismissed notice shows next.
    func testDismissSurplusNoticeCallsRPCAndRemovesIt() async {
        let (viewModel, transport, _) = makeHomeViewModel()
        let first = notice(destination: .extraSpending)
        let second = notice(destination: .tzedaka)
        viewModel.surplusNotices = [first, second]
        await viewModel.dismissSurplusNotice(first)
        XCTAssertEqual(viewModel.surplusNotices, [second])
        XCTAssertEqual(transport.dismissSurplusNoticeCall?.path, "/rest/v1/rpc/dismiss_surplus_notice")
        XCTAssertEqual(transport.dismissSurplusNoticeCall?.body["p_notice_id"] as? String, first.id.uuidString)
    }

    /// A failed dismiss brings the banner back with a red toast.
    func testFailedDismissBringsBannerBackWithRedToast() async {
        let errorBody = Data(#"{"message": "dismiss refused"}"#.utf8)
        let transport = SurplusStubTransport(rpcStatus: 400, rpcBody: errorBody)
        let client = SupabaseClient(store: InMemorySessionStore(), transport: transport)
        client.restoreSession(AuthSession(
            accessToken: "test-access", refreshToken: "test-refresh",
            tokenType: "bearer", expiresAt: Date().addingTimeInterval(3600),
            user: AuthUser(id: UUID(), email: "test@example.com")
        ))
        let appState = AppViewModel(client: client)
        let viewModel = HomeViewModel(client: client, appState: appState, householdId: UUID())
        let first = notice()
        viewModel.surplusNotices = [first]
        await viewModel.dismissSurplusNotice(first)
        XCTAssertEqual(viewModel.surplusNotices, [first])
        XCTAssertEqual(appState.toast?.kind, .error)
        XCTAssertEqual(appState.toast?.message, "Could not dismiss the notice. Try again.")
    }
}

// MARK: - Harness (file scope, nonisolated: the stub transport
// must satisfy the nonisolated `HTTPTransport` requirement, which
// a type nested in the @MainActor test class cannot do)

/// Stub transport: the surplus RPCs answer with the configured
/// status; every other request answers `[]`. Captures the surplus
/// calls so the tests can assert on the exact RPC name and
/// parameter names.
private final class SurplusStubTransport: HTTPTransport, @unchecked Sendable {
    let rpcStatus: Int
    let rpcBody: Data
    private let lock = NSLock()
    private var _calls: [(path: String, body: [String: Any])] = []

    init(rpcStatus: Int, rpcBody: Data) {
        self.rpcStatus = rpcStatus
        self.rpcBody = rpcBody
    }

    var setSurplusDestinationCall: (path: String, body: [String: Any])? {
        lock.lock(); defer { lock.unlock() }
        return _calls.first { $0.path.hasSuffix("set_surplus_destination") }
    }

    var dismissSurplusNoticeCall: (path: String, body: [String: Any])? {
        lock.lock(); defer { lock.unlock() }
        return _calls.first { $0.path.hasSuffix("dismiss_surplus_notice") }
    }

    var deleteEventFundCall: (path: String, body: [String: Any])? {
        lock.lock(); defer { lock.unlock() }
        return _calls.first { $0.path.hasSuffix("delete_event_fund") }
    }

    /// The surplus RPCs in call order, so the tests can assert the
    /// setting switch runs BEFORE the delete.
    var callPaths: [String] {
        lock.lock(); defer { lock.unlock() }
        return _calls.map(\.path)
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
        if url.path.contains("set_surplus_destination") || url.path.contains("dismiss_surplus_notice") || url.path.contains("delete_event_fund") {
            lock.lock(); _calls.append((url.path, body)); lock.unlock()
            let response = HTTPURLResponse(url: url, statusCode: rpcStatus, httpVersion: nil, headerFields: nil)!
            return (rpcBody, response)
        }
        let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
        return (Data("[]".utf8), response)
    }
}
