import XCTest
@testable import OnBudget
import OnBudgetKit

/// Refund choose-category (owner, Dec 9, 2026): when a refund is
/// dismissed (Leave Unlinked), the user picks where the money goes
/// from all funds on the account. The decision is final; a
/// non-Spending destination moves the money there and stops it
/// netting against week charges. These tests pin the app-side
/// data layer: the decision rows decode, and the exclusion
/// predicate the view models use (non-Spending decisions keep a
/// refund out of the pending list and out of spending netting)
/// matches the server's rule.
final class RefundDestinationAppTests: XCTestCase {
    private func decisionJSON(
        refundId: UUID,
        destination: String,
        fundId: UUID? = nil
    ) -> String {
        """
        {
          "id": "\(UUID().uuidString)",
          "household_id": "\(UUID().uuidString)",
          "refund_id": "\(refundId.uuidString)",
          "destination": "\(destination)",
          "fund_id": \(fundId.map { "\"\($0.uuidString)\"" } ?? "null"),
          "decided_by": null,
          "decided_at": "2026-12-09T16:09:03Z"
        }
        """
    }

    func testAllDestinationsDecode() throws {
        for destination in RefundDestination.allCases {
            let refundId = UUID()
            let fundId: UUID? = destination == .eventFund ? UUID() : nil
            let decision = try JSONDecoder().decode(
                RefundDestinationDecision.self,
                from: Data(decisionJSON(refundId: refundId, destination: destination.rawValue, fundId: fundId).utf8))
            XCTAssertEqual(decision.destination, destination)
            XCTAssertEqual(decision.refundId, refundId)
            if destination == .eventFund {
                XCTAssertEqual(decision.fundId, fundId)
            } else {
                XCTAssertNil(decision.fundId)
            }
        }
    }

    func testNonSpendingDecisionsAreTheExclusionSet() throws {
        // The view models build the exclusion set from exactly
        // this predicate: every decision whose destination is not
        // Spending. A Spending decision leaves the refund in the
        // pending/netting pool; every other destination takes it out.
        let spendingRefund = UUID()
        let tzedakaRefund = UUID()
        let extraRefund = UUID()
        let eventRefund = UUID()
        let debtRefund = UUID()
        let decisions = try [
            (spendingRefund, "spending"),
            (tzedakaRefund, "tzedaka"),
            (extraRefund, "extra_spending"),
            (eventRefund, "event_fund"),
            (debtRefund, "debt"),
        ].map { refundId, destination in
            try JSONDecoder().decode(
                RefundDestinationDecision.self,
                from: Data(decisionJSON(refundId: refundId, destination: destination, fundId: destination == "event_fund" ? UUID() : nil).utf8))
        }
        let excluded = Set(decisions.filter { $0.isNonSpending }.map { $0.refundId })
        XCTAssertFalse(excluded.contains(spendingRefund))
        XCTAssertTrue(excluded.contains(tzedakaRefund))
        XCTAssertTrue(excluded.contains(extraRefund))
        XCTAssertTrue(excluded.contains(eventRefund))
        XCTAssertTrue(excluded.contains(debtRefund))
        XCTAssertEqual(excluded.count, 4)
    }

    func testPickerOffersAllFunds() {
        // The destination picker lists every fund on the account:
        // the three main funds, each active event fund, and Debt
        // when there is debt. The enum is the fixed part of that
        // list (event funds are appended by name in the view).
        let fixed = RefundDestination.allCases.filter { $0 != .eventFund }
        XCTAssertEqual(fixed.map { $0.label }, ["Spending", "Tzedaka", "Extra Spending", "Pay Overspent (Past)"])
    }
}
