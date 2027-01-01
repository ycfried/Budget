// OnBudgetKitTests — TellerConnectTests.swift
//
// Teller (test alternative to Plaid, Jan 1, 2027): config
// parsing/validation, the 503 not-configured mapping, exact
// exchange/sync/disconnect request shapes, tolerant enrollment
// decoding + plain status, bridge payload parsing, and the
// hosted Connect page (products, selectAccount, nonce,
// enrollmentId update mode, script-breakout escaping).
// Fixtures only — no network, no real application id.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import OnBudgetKit

final class TellerConnectTests: XCTestCase {

    private let householdId = UUID(uuidString: "11111111-2222-4333-8444-555555555555")!

    private func functions(
        _ handler: @escaping (URLRequest) -> (Data, HTTPURLResponse)
    ) -> (EdgeFunctionsClient, StubTransport) {
        let transport = StubTransport(handler: handler)
        let client = EdgeFunctionsClient(
            configuration: testConfiguration(),
            tokenProvider: testTokenProvider(),
            transport: transport
        )
        return (client, transport)
    }

    // MARK: - Config parsing

    func testConfigDecodesSnakeCase() throws {
        let config = try JSONDecoder().decode(
            TellerConnectConfig.self,
            from: Data(#"{"application_id":"app_test","environment":"sandbox","nonce":"n-1"}"#.utf8)
        )
        XCTAssertEqual(config.applicationId, "app_test")
        XCTAssertEqual(config.environment, .sandbox)
        XCTAssertEqual(config.nonce, "n-1")
    }

    func testConfigRejectsIncompleteOrUnknown() {
        // Missing nonce: signatures could not be verified.
        XCTAssertThrowsError(try JSONDecoder().decode(
            TellerConnectConfig.self,
            from: Data(#"{"application_id":"app_test","environment":"sandbox"}"#.utf8)
        ))
        // Unknown environment must never reach Connect.
        XCTAssertThrowsError(try JSONDecoder().decode(
            TellerConnectConfig.self,
            from: Data(#"{"application_id":"app_test","environment":"staging","nonce":"n"}"#.utf8)
        ))
        // Empty application id.
        XCTAssertThrowsError(try JSONDecoder().decode(
            TellerConnectConfig.self,
            from: Data(#"{"application_id":" ","environment":"sandbox","nonce":"n"}"#.utf8)
        ))
    }

    func testConnectConfig503IsNotConfigured() async {
        let (client, transport) = functions { _ in
            StubTransport.json(["error": "Teller is not configured"], status: 503)
        }
        do {
            _ = try await client.tellerConnectConfig(householdId: householdId)
            XCTFail("503 must throw")
        } catch let error as TellerNotConfiguredError {
            XCTAssertEqual(error.errorDescription, "Teller is not set up yet.")
        } catch {
            XCTFail("expected TellerNotConfiguredError, got \(error)")
        }
        let request = transport.requests.last
        XCTAssertEqual(request?.url?.path, "/functions/v1/teller-connect-config")
        XCTAssertEqual(jsonBody(of: request!)["household_id"] as? String, householdId.uuidString)
    }

    func testConnectConfigSuccess() async throws {
        let (client, _) = functions { _ in
            StubTransport.json([
                "application_id": "app_test", "environment": "development", "nonce": "n-2",
            ])
        }
        let config = try await client.tellerConnectConfig(householdId: householdId)
        XCTAssertEqual(config.environment, .development)
        XCTAssertEqual(config.nonce, "n-2")
    }

    // MARK: - Exchange / sync / disconnect shapes

    func testExchangeSendsExactContractBody() async throws {
        let (client, transport) = functions { _ in
            StubTransport.json(["connected": true, "enrollment_id": "enr_1"])
        }
        let authorization = TellerEnrollmentAuthorization(
            accessToken: "token_test", enrollmentId: "enr_1",
            userId: "usr_1", institutionName: "Example Bank",
            signatures: ["sig-a", "sig-b"]
        )
        let result = try await client.tellerExchange(
            householdId: householdId, authorization: authorization, nonce: "n-3"
        )
        XCTAssertTrue(result.connected)
        XCTAssertFalse(result.duplicate)
        let request = transport.requests.last!
        XCTAssertEqual(request.url?.path, "/functions/v1/teller-exchange")
        let body = jsonBody(of: request)
        XCTAssertEqual(body["household_id"] as? String, householdId.uuidString)
        XCTAssertEqual(body["access_token"] as? String, "token_test")
        XCTAssertEqual(body["enrollment_id"] as? String, "enr_1")
        XCTAssertEqual(body["user_id"] as? String, "usr_1")
        XCTAssertEqual(body["institution_name"] as? String, "Example Bank")
        XCTAssertEqual(body["nonce"] as? String, "n-3")
        XCTAssertEqual(body["signatures"] as? [String], ["sig-a", "sig-b"])
    }

    func testSyncAndDisconnectShapesAndTolerantResults() async throws {
        let (client, transport) = functions { request in
            if request.url?.path.hasSuffix("teller-sync") == true {
                return StubTransport.json(["added": 3])
            }
            return StubTransport.json(["ok": true])
        }
        let sync = try await client.tellerSync(householdId: householdId)
        XCTAssertEqual(sync.added, 3)
        XCTAssertEqual(sync.updated, 0)
        XCTAssertEqual(sync.plainSummary, "Teller sync done: 3 new.")
        XCTAssertEqual(transport.requests.last?.url?.path, "/functions/v1/teller-sync")

        let disconnect = try await client.tellerDisconnect(
            householdId: householdId, enrollmentId: "enr_1"
        )
        XCTAssertTrue(disconnect.disconnected)
        let request = transport.requests.last!
        XCTAssertEqual(request.url?.path, "/functions/v1/teller-disconnect")
        XCTAssertEqual(jsonBody(of: request)["enrollment_id"] as? String, "enr_1")
    }

    func testSyncSummaryNoNewTransactions() throws {
        let result = try JSONDecoder().decode(
            TellerSyncResult.self, from: Data("{}".utf8)
        )
        XCTAssertEqual(result.plainSummary, "Teller sync done. No new transactions.")
    }

    // MARK: - Enrollment rows

    func testEnrollmentDecodesPublicViewSpellings() throws {
        let rows = try JSONDecoder().decode(
            [TellerEnrollmentPublic].self,
            from: Data("""
            [{"id":"row-1","household_id":"\(householdId.uuidString)",
              "enrollment_id":"enr_1","institution_name":"Example Bank",
              "status":"active","last_sync_at":"2027-01-01T12:00:00Z",
              "created_at":"2026-12-31T12:00:00Z"},
             {"enrollment_id":"enr_2","institution":"Other Bank",
              "status":"disconnected","last_synced_at":null}]
            """.utf8)
        )
        XCTAssertEqual(rows[0].displayName, "Example Bank")
        XCTAssertTrue(rows[0].isActive)
        XCTAssertFalse(rows[0].needsReconnect)
        XCTAssertEqual(rows[0].plainStatus, "Connected")
        XCTAssertEqual(rows[1].displayName, "Other Bank")
        XCTAssertTrue(rows[1].needsReconnect)
        XCTAssertEqual(rows[1].plainStatus, "Disconnected")
        XCTAssertNil(rows[1].lastSyncAt)
    }

    func testEnrollmentWithoutIdFailsAndUnknownStatusIsPlain() throws {
        XCTAssertThrowsError(try JSONDecoder().decode(
            TellerEnrollmentPublic.self,
            from: Data(#"{"institution_name":"Example Bank","status":"active"}"#.utf8)
        ))
        let row = TellerEnrollmentPublic(
            enrollmentId: "enr_9", institutionName: nil,
            status: "pending_review", lastSyncAt: nil
        )
        XCTAssertEqual(row.displayName, "Bank")
        XCTAssertEqual(row.plainStatus, "Pending review")
        XCTAssertFalse(row.needsReconnect)
    }

    func testTellerEnrollmentsReadsPublicViewForHousehold() async throws {
        let transport = StubTransport { _ in
            StubTransport.json([
                ["enrollment_id": "enr_old", "institution_name": "Old Bank",
                 "status": "active", "created_at": "2026-12-01T00:00:00Z"],
                ["enrollment_id": "enr_new", "institution_name": "New Bank",
                 "status": "disconnected", "created_at": "2026-12-31T00:00:00Z"],
            ])
        }
        let client = PostgrestClient(
            configuration: testConfiguration(),
            tokenProvider: testTokenProvider(),
            transport: transport
        )
        let rows = try await client.tellerEnrollments(householdId: householdId)
        // Newest first, applied client-side.
        XCTAssertEqual(rows.map(\.enrollmentId), ["enr_new", "enr_old"])
        let url = transport.requests.last?.url
        XCTAssertEqual(url?.path, "/rest/v1/teller_enrollments_public")
        XCTAssertTrue(url?.query?.contains("household_id=eq.\(householdId.uuidString)") == true)
    }

    // MARK: - Bridge payload

    func testBridgeSuccessParsesEnrollmentObject() {
        let outcome = TellerConnectOutcome.parse(bridgeBody: [
            "type": "success",
            "enrollment": [
                "accessToken": "token_test",
                "user": ["id": "usr_1"],
                "enrollment": [
                    "id": "enr_1",
                    "institution": ["name": "Example Bank"],
                ],
                "signatures": ["sig-a"],
            ],
        ])
        guard case .success(let authorization) = outcome else {
            return XCTFail("expected success, got \(String(describing: outcome))")
        }
        XCTAssertEqual(authorization.accessToken, "token_test")
        XCTAssertEqual(authorization.enrollmentId, "enr_1")
        XCTAssertEqual(authorization.userId, "usr_1")
        XCTAssertEqual(authorization.institutionName, "Example Bank")
        XCTAssertEqual(authorization.signatures, ["sig-a"])
    }

    func testBridgeExitFailureReadyAndGarbage() {
        XCTAssertEqual(TellerConnectOutcome.parse(bridgeBody: ["type": "exit"]), .exited)
        XCTAssertEqual(TellerConnectOutcome.parse(bridgeBody: ["type": "failure"]), .failed)
        XCTAssertEqual(TellerConnectOutcome.parse(bridgeBody: ["type": "ready"]), .ready)
        XCTAssertNil(TellerConnectOutcome.parse(bridgeBody: ["type": "mystery"]))
        XCTAssertNil(TellerConnectOutcome.parse(bridgeBody: "not a dictionary"))
        // A success without a token is a failure, never a
        // half-exchange.
        XCTAssertEqual(
            TellerConnectOutcome.parse(bridgeBody: [
                "type": "success", "enrollment": ["enrollment": ["id": "enr_1"]],
            ]),
            .failed
        )
    }

    // MARK: - Hosted page

    func testHostedPageCarriesServerConfigAndLeastPrivilege() {
        let session = TellerConnectSession(config: TellerConnectConfig(
            applicationId: "app_test", environment: .sandbox, nonce: "n-4"
        ))
        let html = TellerConnectPage.html(session: session)
        XCTAssertTrue(html.contains("https://cdn.teller.io/connect/connect.js"))
        XCTAssertTrue(html.contains(#""applicationId":"app_test""#))
        XCTAssertTrue(html.contains(#""environment":"sandbox""#))
        XCTAssertTrue(html.contains(#""nonce":"n-4""#))
        XCTAssertTrue(html.contains(#""products":["transactions"]"#))
        XCTAssertTrue(html.contains(#""selectAccount":"multiple""#))
        XCTAssertFalse(html.contains("verify"))
        XCTAssertFalse(html.contains("enrollmentId\":\"enr"))
        XCTAssertTrue(html.contains("TellerConnect.setup"))
        XCTAssertTrue(html.contains(TellerConnectPage.bridgeName))
    }

    func testHostedPageReconnectCarriesEnrollmentId() {
        let session = TellerConnectSession(
            config: TellerConnectConfig(
                applicationId: "app_test", environment: .production, nonce: "n-5"
            ),
            enrollmentId: "enr_1"
        )
        XCTAssertTrue(session.isReconnect)
        let html = TellerConnectPage.html(session: session)
        XCTAssertTrue(html.contains(#""enrollmentId":"enr_1""#))
        XCTAssertTrue(html.contains(#""environment":"production""#))
    }

    func testHostedPageConfigCannotBreakOutOfScript() {
        let session = TellerConnectSession(config: TellerConnectConfig(
            applicationId: "app_test", environment: .sandbox,
            nonce: "x</script><script>alert(1)</script>"
        ))
        let html = TellerConnectPage.html(session: session)
        XCTAssertFalse(html.contains("x</script>"))
        XCTAssertTrue(html.contains(#"x<\/script>"#))
    }
}
