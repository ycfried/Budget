import XCTest
@testable import OnBudget
import OnBudgetKit

/// Teller in Connected Accounts (test alternative to Plaid,
/// Jan 1, 2027): the not-configured state is plain and never
/// opens Connect, disconnected enrollments reconnect in update
/// mode, a Connect success exchanges with the session nonce,
/// disconnect goes through the confirm state, and the demo
/// transport answers not-configured. Stub transport only — no
/// network, no live household.
@MainActor
final class TellerConnectedAccountsTests: XCTestCase {

    private let householdId = UUID(uuidString: "11111111-2222-4333-8444-555555555555")!

    /// Path-routed stub: records every request, answers from
    /// the handler, defaults to an empty JSON array/object.
    private final class StubTransport: HTTPTransport, @unchecked Sendable {
        var handler: (URLRequest) -> (Data, Int)
        private(set) var requests: [URLRequest] = []

        init(handler: @escaping (URLRequest) -> (Data, Int)) {
            self.handler = handler
        }

        func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
            requests.append(request)
            let (data, status) = handler(request)
            let response = HTTPURLResponse(
                url: request.url!, statusCode: status,
                httpVersion: nil, headerFields: ["Content-Type": "application/json"]
            )!
            return (data, response)
        }

        func body(ofFunction name: String) -> [String: Any] {
            guard let request = requests.last(where: {
                $0.url?.path.hasSuffix("/functions/v1/\(name)") == true
            }), let data = request.httpBody,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
                return [:]
            }
            return json
        }
    }

    private static func json(_ object: Any, status: Int = 200) -> (Data, Int) {
        ((try? JSONSerialization.data(withJSONObject: object)) ?? Data(), status)
    }

    private func makeViewModel(
        handler: @escaping (URLRequest) -> (Data, Int)
    ) -> (ConnectedAccountsViewModel, ToastState, StubTransport) {
        let transport = StubTransport(handler: handler)
        let client = SupabaseClient(store: InMemorySessionStore(), transport: transport)
        client.restoreSession(AuthSession(
            accessToken: "test-access-token",
            refreshToken: "test-refresh-token",
            tokenType: "bearer",
            expiresAt: Date().addingTimeInterval(3600),
            user: AuthUser(id: UUID(), email: "test@example.com", userMetadata: [:])
        ))
        let toast = ToastState()
        let context = SettingsContext(
            client: client, householdId: householdId, isAdmin: true
        )
        return (ConnectedAccountsViewModel(context: context, toast: toast), toast, transport)
    }

    func testNotConfiguredIsPlainAndNeverOpensConnect() async {
        let (viewModel, toast, _) = makeViewModel { request in
            if request.url?.path.hasSuffix("teller-connect-config") == true {
                return Self.json(["error": "Teller is not configured"], status: 503)
            }
            return Self.json([Any]())
        }
        await viewModel.loadTeller()
        XCTAssertTrue(viewModel.tellerHasLoaded)
        XCTAssertTrue(viewModel.tellerRows.isEmpty)

        await viewModel.connectTellerTapped()
        XCTAssertNil(viewModel.tellerSession)
        XCTAssertTrue(viewModel.tellerNotConfigured)
        XCTAssertFalse(viewModel.isConnectingTeller)
        XCTAssertEqual(toast.current?.message, "Teller is not set up yet. Try again later.")
        XCTAssertEqual(toast.current?.kind, .error)
    }

    func testMissingPublicViewIsNotConfiguredNotAnError() async {
        let (viewModel, _, _) = makeViewModel { _ in
            Self.json(["message": "Could not find the table"], status: 404)
        }
        await viewModel.loadTeller()
        XCTAssertTrue(viewModel.tellerNotConfigured)
        XCTAssertFalse(viewModel.tellerLoadFailed)
    }

    func testDisconnectedEnrollmentReconnectsInUpdateMode() async {
        let (viewModel, _, _) = makeViewModel { request in
            let path = request.url?.path ?? ""
            if path.hasSuffix("teller_enrollments_public") {
                return Self.json([[
                    "enrollment_id": "enr_1",
                    "institution_name": "Example Bank",
                    "status": "disconnected",
                    "last_sync_at": "2026-12-31T12:00:00Z",
                ]])
            }
            if path.hasSuffix("teller-connect-config") {
                return Self.json([
                    "application_id": "app_test",
                    "environment": "sandbox",
                    "nonce": "n-1",
                ])
            }
            return Self.json([Any]())
        }
        await viewModel.loadTeller()
        XCTAssertEqual(viewModel.tellerRows.count, 1)
        XCTAssertTrue(viewModel.tellerRows[0].needsReconnect)
        XCTAssertEqual(viewModel.tellerRows[0].plainStatus, "Disconnected")

        await viewModel.connectTellerTapped(reconnecting: viewModel.tellerRows[0])
        XCTAssertEqual(viewModel.tellerSession?.enrollmentId, "enr_1")
        XCTAssertEqual(viewModel.tellerSession?.isReconnect, true)
        XCTAssertEqual(viewModel.tellerSession?.config.nonce, "n-1")
        XCTAssertFalse(viewModel.tellerNotConfigured)
    }

    func testConnectSuccessExchangesWithSessionNonce() async {
        var exchanged = false
        let (viewModel, toast, transport) = makeViewModel { (request: URLRequest) -> (Data, Int) in
            let path = request.url?.path ?? ""
            if path.hasSuffix("teller-exchange") {
                exchanged = true
                return Self.json(["connected": true, "enrollment_id": "enr_1"] as [String: Any])
            }
            if path.hasSuffix("teller_enrollments_public") {
                let payload: [[String: String]] = exchanged ? [[
                    "enrollment_id": "enr_1",
                    "institution_name": "Example Bank",
                    "status": "active",
                ]] : []
                return Self.json(payload)
            }
            return Self.json([Any]())
        }
        let session = TellerConnectSession(config: TellerConnectConfig(
            applicationId: "app_test", environment: .sandbox, nonce: "n-9"
        ))
        viewModel.tellerSession = session
        await viewModel.tellerConnectOutcome(
            TellerConnectOutcome.success(TellerEnrollmentAuthorization(
                accessToken: "token_test", enrollmentId: "enr_1",
                userId: "usr_1", institutionName: "Example Bank",
                signatures: ["sig-a"]
            )),
            session: session
        )
        XCTAssertNil(viewModel.tellerSession)
        let body = transport.body(ofFunction: "teller-exchange")
        XCTAssertEqual(body["household_id"] as? String, householdId.uuidString)
        XCTAssertEqual(body["access_token"] as? String, "token_test")
        XCTAssertEqual(body["nonce"] as? String, "n-9")
        XCTAssertEqual(body["signatures"] as? [String], ["sig-a"])
        XCTAssertEqual(viewModel.tellerRows.first?.plainStatus, "Connected")
        XCTAssertEqual(toast.current?.kind, .success)
    }

    func testConnectExitIsSilentAndFailureIsPlain() async {
        let (viewModel, toast, _) = makeViewModel { _ in Self.json([Any]()) }
        let session = TellerConnectSession(config: TellerConnectConfig(
            applicationId: "app_test", environment: .sandbox, nonce: "n-1"
        ))
        await viewModel.tellerConnectOutcome(.exited, session: session)
        XCTAssertNil(toast.current)
        await viewModel.tellerConnectOutcome(.failed, session: session)
        XCTAssertEqual(toast.current?.message, "The bank connection didn't finish. Try again.")
    }

    func testDisconnectGoesThroughConfirmState() async {
        var disconnected = false
        let (viewModel, _, transport) = makeViewModel { (request: URLRequest) -> (Data, Int) in
            let path = request.url?.path ?? ""
            if path.hasSuffix("teller-disconnect") {
                disconnected = true
                return Self.json(["disconnected": true, "enrollment_id": "enr_1"] as [String: Any])
            }
            if path.hasSuffix("teller_enrollments_public") {
                let payload: [[String: String]] = disconnected ? [] : [[
                    "enrollment_id": "enr_1",
                    "institution_name": "Example Bank",
                    "status": "active",
                ]]
                return Self.json(payload)
            }
            return Self.json([Any]())
        }
        await viewModel.loadTeller()
        let row = viewModel.tellerRows[0]
        viewModel.confirmTellerDisconnect(row)
        XCTAssertEqual(viewModel.alert?.id, "tellerDisconnect-enr_1")

        await viewModel.tellerDisconnectConfirmed(row)
        XCTAssertNil(viewModel.alert)
        XCTAssertEqual(
            transport.body(ofFunction: "teller-disconnect")["enrollment_id"] as? String,
            "enr_1"
        )
        XCTAssertTrue(viewModel.tellerRows.isEmpty)
    }

    func testSyncNowReportsPlainSummary() async {
        let (viewModel, toast, _) = makeViewModel { request in
            if request.url?.path.hasSuffix("teller-sync") == true {
                return Self.json(["added": 2, "updated": 1, "enrollments": 1])
            }
            return Self.json([Any]())
        }
        await viewModel.syncTellerTapped()
        XCTAssertFalse(viewModel.isSyncingTeller)
        XCTAssertEqual(toast.current?.message, "Teller sync done: 2 new, 1 updated.")
        XCTAssertEqual(toast.current?.kind, .success)
    }

    func testDemoTransportIsNotConfiguredAndEmpty() async throws {
        let (client, _) = DemoHousehold.makeClient()
        do {
            _ = try await client.functions.tellerConnectConfig(
                householdId: DemoSeed.householdId
            )
            XCTFail("demo must answer not-configured")
        } catch is TellerNotConfiguredError {
            // Expected: the tour can never open a real bank flow.
        }
        let rows = try await client.postgrest.tellerEnrollments(
            householdId: DemoSeed.householdId
        )
        XCTAssertTrue(rows.isEmpty)
    }
}
