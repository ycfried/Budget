import XCTest
import SwiftUI
import UIKit
@testable import OnBudget
import OnBudgetKit

/// Invite-only household creation (Dec 30, 2026): the Create
/// Household panel asks for an Invitation Code under the plain
/// line "STAGE is invite-only. Enter your invitation code to
/// create a household.", an empty code fails locally with
/// "Enter your invitation code.", and the panel renders whole —
/// heading, line, both 48pt fields, button — at iPhone and iPad
/// content widths (no collapsed strip, no overflow). Joining an
/// existing household is unchanged. No network: the client holds
/// an empty in-memory store and nothing is submitted.
@MainActor
final class CreateHouseholdInvitationAppTests: XCTestCase {

    func testEmptyInvitationCodeFailsLocallyWithClearMessage() {
        XCTAssertEqual(
            AuthValidation.invitationCodeError(""),
            "Enter your invitation code.")
        XCTAssertEqual(
            AuthValidation.invitationCodeError("   "),
            "Enter your invitation code.")
        XCTAssertNil(AuthValidation.invitationCodeError(" ABCD-1234 "))
    }

    func testInviteOnlyWordingIsExact() {
        XCTAssertEqual(
            CreateHouseholdInvitation.inviteOnlyLine,
            "STAGE is invite-only. Only people invited by STAGE can create a household. Enter your invitation code from STAGE.")
    }

    /// Rendered state: the name + invitation-code panel at the
    /// real content widths (390pt iPhone and the 600pt centred
    /// column, each minus the screen's 20pt padding a side).
    func testCreateHouseholdPanelRendersWholeAtPhoneAndPadWidths() {
        let appState = AppViewModel(
            client: SupabaseClient(store: InMemorySessionStore()))
        let panel = HouseholdNamePanel(onCreated: { _ in }, onError: { _ in })
            .environmentObject(appState)

        for proposedWidth in [CGFloat(350), CGFloat(560)] {
            let host = UIHostingController(rootView: panel)
            let size = host.sizeThatFits(
                in: CGSize(width: proposedWidth, height: 900))
            XCTAssertLessThanOrEqual(
                size.width, proposedWidth + 1,
                "panel width \(size.width)pt overflows \(proposedWidth)pt")
            XCTAssertGreaterThanOrEqual(
                size.width, proposedWidth * 0.9,
                "panel collapsed to a \(size.width)pt strip at \(proposedWidth)pt")
            // Heading + invite-only line + two labels + two 48pt
            // fields + button + card padding: a whole card, never
            // a thin strip, and it fits without scrolling on a
            // phone-height proposal.
            XCTAssertGreaterThan(
                size.height, 320,
                "panel height \(size.height)pt at \(proposedWidth)pt — a field is missing")
            XCTAssertLessThan(
                size.height, 560,
                "panel height \(size.height)pt at \(proposedWidth)pt")
        }
    }
}
