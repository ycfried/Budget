// OnBudgetKitTests — CreateHouseholdInvitationTests.swift
//
// Invite-only household creation (Dec 30, 2026):
// `create_household(p_name, p_invitation_code)`. Pins the code
// passing (trimmed only — hyphens/spaces kept, the server
// normalizes), the empty-code local message, and the error
// mapping: the server's six plain sentences show EXACTLY,
// anything unknown shows only the generic line. Joining an
// existing household is unchanged (no invitation code there).
// Fixtures only — stub transport, no network.

import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import OnBudgetKit

final class CreateHouseholdInvitationTests: XCTestCase {

    private let plainMessages = [
        "STAGE is invite-only. Enter an invitation code to create a household.",
        "That invitation code is not valid.",
        "That invitation code has already been used.",
        "That invitation code has expired.",
        "That invitation code is no longer active.",
        "That invitation code was issued for a different email.",
    ]

    // MARK: - Wording

    func testInviteOnlyLineAndEmptyCodeMessageAreExact() {
        XCTAssertEqual(
            CreateHouseholdInvitation.inviteOnlyLine,
            "STAGE is invite-only. Only people invited by STAGE can create a household. Enter your invitation code from STAGE.")
        XCTAssertEqual(
            CreateHouseholdInvitation.emptyCodeMessage,
            "Enter your invitation code.")
        XCTAssertEqual(CreateHouseholdInvitation.plainMessages, plainMessages)
    }

    func testEmptyOrWhitespaceCodeFailsLocally() {
        XCTAssertEqual(
            CreateHouseholdInvitation.validationError(for: ""),
            "Enter your invitation code.")
        XCTAssertEqual(
            CreateHouseholdInvitation.validationError(for: "  \n\t "),
            "Enter your invitation code.")
        XCTAssertNil(CreateHouseholdInvitation.validationError(for: " ABCD-1234 "))
    }

    func testTrimmedCodeKeepsHyphensAndInnerSpaces() {
        XCTAssertEqual(
            CreateHouseholdInvitation.trimmedCode("  AB CD-1234 \n"),
            "AB CD-1234")
    }

    // MARK: - Code passing

    func testCreateHouseholdSendsNameAndTrimmedInvitationCode() async throws {
        let householdId = UUID()
        let transport = StubTransport(handler: { _ in
            StubTransport.raw("\"\(householdId.uuidString)\"")
        })
        let client = RPCClient(
            configuration: testConfiguration(),
            tokenProvider: testTokenProvider(),
            transport: transport
        )
        let id = try await client.createHousehold(
            pName: "Friedman",
            invitationCode: "  AB CD-1234 \n")
        XCTAssertEqual(id, householdId)
        XCTAssertEqual(transport.requests.count, 1)
        XCTAssertEqual(transport.requests[0].httpMethod, "POST")
        XCTAssertEqual(
            transport.requests[0].url?.path,
            "/rest/v1/rpc/create_household")
        let body = jsonBody(of: transport.requests[0])
        XCTAssertEqual(body["p_name"] as? String, "Friedman")
        // Trimmed only: hyphens and inner spaces reach the server,
        // which normalizes the code itself.
        XCTAssertEqual(body["p_invitation_code"] as? String, "AB CD-1234")
        XCTAssertEqual(body.count, 2)
    }

    // MARK: - Error mapping

    func testEveryPlainServerSentenceShowsExactly() {
        for message in plainMessages {
            // Whatever status PostgREST wraps the refusal in, the
            // classification keeps the exact sentence displayable.
            for status in [400, 403, 409, 422, 500] {
                let error = OnBudgetError.classifyServerMessage(message, status: status)
                XCTAssertEqual(
                    CreateHouseholdInvitation.displayMessage(for: error),
                    message,
                    "status \(status): \(message)")
                XCTAssertEqual(error.displayMessage, message, "status \(status)")
            }
            // And through a real PostgREST error body.
            let body = try! JSONSerialization.data(withJSONObject: [
                "code": "P0001", "message": message,
            ])
            let httpError = OnBudgetError.fromHTTPResponse(status: 400, data: body)
            XCTAssertEqual(
                CreateHouseholdInvitation.displayMessage(for: httpError),
                message)
        }
    }

    func testUnknownErrorsShowOnlyTheGenericLine() {
        let generic = "Could not create household. Try again."
        let unknowns: [Error] = [
            OnBudgetError.validationFailed("column households.household_id does not exist"),
            OnBudgetError.validationFailed("That invitation code is not valid"),
            OnBudgetError.serverError(status: 500, message: "internal error"),
            OnBudgetError.networkOffline,
            OnBudgetError.timedOut,
            OnBudgetError.sessionExpired,
            OnBudgetError.unknown("boom"),
            NSError(domain: "test", code: 1),
        ]
        for error in unknowns {
            XCTAssertEqual(
                CreateHouseholdInvitation.displayMessage(for: error),
                generic,
                "\(error)")
        }
    }
}
