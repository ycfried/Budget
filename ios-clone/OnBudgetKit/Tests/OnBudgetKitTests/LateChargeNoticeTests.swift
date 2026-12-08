// OnBudgetKitTests — LateChargeNoticeTests.swift
//
// Late-charge notices (Dec 6, 2026 — the McKenzie charge): a
// transaction arrived after its week closed and moved the past
// overspend and this week's allowance with no signal. Decoding
// from the PostgREST row shape, the before/after math, and the
// Home banner text. No network.

import Foundation
import XCTest
@testable import OnBudgetKit

final class LateChargeNoticeTests: XCTestCase {
    /// The McKenzie case, exactly as the server recorded it: the
    /// MC KENZIE $182.50 charge arrived after the Nov 29 week
    /// closed, raising the outgoing debt $78.95 → $261.45; with
    /// the debt rule on ALL the payment rose by the same amount,
    /// dropping this week's Available $246.05 → $63.55.
    private func mcKenzieNotice() -> LateChargeNotice {
        LateChargeNotice(
            id: UUID(uuidString: "11111111-1111-1111-1111-111111111111")!,
            householdId: UUID(uuidString: "22222222-2222-2222-2222-222222222222")!,
            weekStart: "2026-11-29",
            oldOutgoingDebtCents: 7895,
            newOutgoingDebtCents: 26145,
            oldSurplusCents: 0,
            newSurplusCents: 0,
            debtPaymentBeforeCents: 7895,
            debtPaymentAfterCents: 26145,
            lateCharges: [
                LateChargeItem(
                    id: UUID(uuidString: "0ccbe1a9-0000-0000-0000-000000000000")!,
                    merchant: "MC KENZIE",
                    amountCents: 18250,
                    date: "2026-12-05",
                    kind: "charge"
                ),
            ],
            createdAt: "2026-12-06T17:42:00Z",
            dismissedAt: nil
        )
    }

    func testDecodesFromPostgrestRowShape() throws {
        let json = """
        {
          "id": "11111111-1111-1111-1111-111111111111",
          "household_id": "22222222-2222-2222-2222-222222222222",
          "week_start": "2026-11-29",
          "old_outgoing_debt_cents": 7895,
          "new_outgoing_debt_cents": 26145,
          "old_surplus_cents": 0,
          "new_surplus_cents": 0,
          "debt_payment_before_cents": 7895,
          "debt_payment_after_cents": 26145,
          "late_charges": [
            {"id": "0ccbe1a9-0000-0000-0000-000000000000", "merchant": "MC KENZIE", "amount_cents": 18250, "date": "2026-12-05", "kind": "charge"}
          ],
          "created_at": "2026-12-06T17:42:00Z",
          "dismissed_at": null
        }
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(LateChargeNotice.self, from: json)
        XCTAssertEqual(decoded, mcKenzieNotice())
    }

    func testMcKenzieCaseAvailableBefore() {
        let notice = mcKenzieNotice()
        XCTAssertEqual(notice.debtDeltaCents, 18250)
        XCTAssertEqual(notice.allowanceDeltaCents, -18250)
        // Current Available $63.55 → before the late charge it was $246.05.
        XCTAssertEqual(notice.availableBefore(currentAvailableCents: 6355), 24605)
    }

    func testMcKenzieCaseBannerText() {
        let notice = mcKenzieNotice()
        XCTAssertEqual(notice.bannerTitle, "MC KENZIE $182.50 arrived late")
        XCTAssertEqual(
            notice.bannerDetail(currentAvailableCents: 6355),
            "Week of Nov 29, 2026 · Past overspend $78.95 → $261.45 · Allowance $246.05 → $63.55"
        )
    }

    func testAllowanceUnchangedWhenDebtPaymentDidNotChange() {
        // Debt rule off: the late charge raised the past overspend
        // but the payment stayed $0 both ways, so the allowance
        // did not move — the banner must not print "$325.00 →
        // $325.00".
        var notice = mcKenzieNotice()
        notice = LateChargeNotice(
            id: notice.id, householdId: notice.householdId, weekStart: notice.weekStart,
            oldOutgoingDebtCents: 7895, newOutgoingDebtCents: 26145,
            oldSurplusCents: 0, newSurplusCents: 0,
            debtPaymentBeforeCents: 0, debtPaymentAfterCents: 0,
            lateCharges: notice.lateCharges, createdAt: notice.createdAt, dismissedAt: nil
        )
        XCTAssertEqual(notice.allowanceDeltaCents, 0)
        XCTAssertEqual(notice.availableBefore(currentAvailableCents: 32500), 32500)
        XCTAssertEqual(
            notice.bannerDetail(currentAvailableCents: 32500),
            "Week of Nov 29, 2026 · Past overspend $78.95 → $261.45"
        )
    }

    func testAllowanceOmittedWhenNotLoadedYet() {
        // The week has not loaded, so there is no current
        // Available to compare against — the overspend line
        // still shows.
        XCTAssertEqual(
            mcKenzieNotice().bannerDetail(currentAvailableCents: nil),
            "Week of Nov 29, 2026 · Past overspend $78.95 → $261.45"
        )
    }

    func testMultipleChargesCountInsteadOfNaming() {
        let notice = LateChargeNotice(
            id: mcKenzieNotice().id, householdId: mcKenzieNotice().householdId,
            weekStart: "2026-11-29",
            oldOutgoingDebtCents: 7895, newOutgoingDebtCents: 30000,
            oldSurplusCents: 0, newSurplusCents: 0,
            debtPaymentBeforeCents: 7895, debtPaymentAfterCents: 30000,
            lateCharges: [
                mcKenzieNotice().lateCharges[0],
                LateChargeItem(
                    id: UUID(uuidString: "33333333-3333-3333-3333-333333333333")!,
                    merchant: "AMAZON",
                    amountCents: 3855,
                    date: "2026-12-05",
                    kind: "charge"
                ),
            ],
            createdAt: "2026-12-06T17:42:00Z", dismissedAt: nil
        )
        XCTAssertEqual(notice.bannerTitle, "2 charges arrived late")
        XCTAssertEqual(notice.firstCharge?.merchant, "MC KENZIE")
    }

    func testLateRefundLowersOverspendAndRaisesAllowance() {
        // A late refund (or exclusion) that cuts the past
        // overspend: the debt payment falls, so the allowance
        // rises — the arrows point the other way.
        let notice = LateChargeNotice(
            id: mcKenzieNotice().id, householdId: mcKenzieNotice().householdId,
            weekStart: "2026-11-29",
            oldOutgoingDebtCents: 26145, newOutgoingDebtCents: 7895,
            oldSurplusCents: 0, newSurplusCents: 0,
            debtPaymentBeforeCents: 26145, debtPaymentAfterCents: 7895,
            lateCharges: [
                LateChargeItem(
                    id: UUID(uuidString: "44444444-4444-4444-4444-444444444444")!,
                    merchant: "AMAZON",
                    amountCents: 18250,
                    date: "2026-12-05",
                    kind: "refund"
                ),
            ],
            createdAt: "2026-12-06T17:42:00Z", dismissedAt: nil
        )
        XCTAssertEqual(notice.debtDeltaCents, -18250)
        XCTAssertEqual(notice.allowanceDeltaCents, 18250)
        XCTAssertEqual(notice.availableBefore(currentAvailableCents: 24605), 6355)
        XCTAssertEqual(
            notice.bannerDetail(currentAvailableCents: 24605),
            "Week of Nov 29, 2026 · Past overspend $261.45 → $78.95 · Allowance $63.55 → $246.05"
        )
    }

    // MARK: - Auto-expiry (Dec 7, 2026 — owner)

    /// A notice with a createdAt this many seconds in the past.
    private func noticeCreated(secondsAgo: TimeInterval) -> LateChargeNotice {
        let created = ISO8601DateFormatter().string(from: Date(timeIntervalSinceNow: -secondsAgo))
        let base = mcKenzieNotice()
        return LateChargeNotice(
            id: base.id, householdId: base.householdId, weekStart: base.weekStart,
            oldOutgoingDebtCents: base.oldOutgoingDebtCents,
            newOutgoingDebtCents: base.newOutgoingDebtCents,
            oldSurplusCents: base.oldSurplusCents, newSurplusCents: base.newSurplusCents,
            debtPaymentBeforeCents: base.debtPaymentBeforeCents,
            debtPaymentAfterCents: base.debtPaymentAfterCents,
            lateCharges: base.lateCharges, createdAt: created, dismissedAt: nil
        )
    }

    func testNoticeOlderThanSevenDaysIsExpired() {
        // 8 days old — past the 7-day auto-expiry, so Home hides it.
        XCTAssertTrue(noticeCreated(secondsAgo: 8 * 24 * 60 * 60).isExpired)
    }

    func testNoticeYoungerThanSevenDaysIsNotExpired() {
        // 1 day old — well inside the 7-day window, so Home shows it.
        XCTAssertFalse(noticeCreated(secondsAgo: 24 * 60 * 60).isExpired)
    }

    func testNoticeJustInsideSevenDaysIsNotExpired() {
        // 6 days 23 hours old — still inside the window.
        XCTAssertFalse(noticeCreated(secondsAgo: (6 * 24 + 23) * 60 * 60).isExpired)
    }

    func testNoticeMissingCreatedAtNeverExpires() {
        // Fail-open: no createdAt means the banner stays rather
        // than vanishing on a missing date.
        let base = mcKenzieNotice()
        let notice = LateChargeNotice(
            id: base.id, householdId: base.householdId, weekStart: base.weekStart,
            oldOutgoingDebtCents: base.oldOutgoingDebtCents,
            newOutgoingDebtCents: base.newOutgoingDebtCents,
            oldSurplusCents: base.oldSurplusCents, newSurplusCents: base.newSurplusCents,
            debtPaymentBeforeCents: base.debtPaymentBeforeCents,
            debtPaymentAfterCents: base.debtPaymentAfterCents,
            lateCharges: base.lateCharges, createdAt: nil, dismissedAt: nil
        )
        XCTAssertFalse(notice.isExpired)
    }

    func testNoticeUnparseableCreatedAtNeverExpires() {
        // Fail-open: a date format surprise must not hide the banner.
        let base = mcKenzieNotice()
        let notice = LateChargeNotice(
            id: base.id, householdId: base.householdId, weekStart: base.weekStart,
            oldOutgoingDebtCents: base.oldOutgoingDebtCents,
            newOutgoingDebtCents: base.newOutgoingDebtCents,
            oldSurplusCents: base.oldSurplusCents, newSurplusCents: base.newSurplusCents,
            debtPaymentBeforeCents: base.debtPaymentBeforeCents,
            debtPaymentAfterCents: base.debtPaymentAfterCents,
            lateCharges: base.lateCharges, createdAt: "not-a-date", dismissedAt: nil
        )
        XCTAssertFalse(notice.isExpired)
    }
}
