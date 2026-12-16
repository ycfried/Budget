import XCTest
@testable import OnBudget
import OnBudgetKit

/// Refund-link suggestions, grouped by refund, with NO partial
/// suggestions (owner, Dec 2, 2026 — the Refund Links flood: two
/// unlinked refunds produced 28 suggestion cards, one per (refund,
/// purchase) pair, with partials reaching 90 days back uncapped;
/// redirected 12:43 PM the same day: no partials at all, and a
/// "Link to a purchase" picker for refunds with no exact match).
/// These tests pin the new design: one card per refund, only
/// exact-amount suggestions, and the picker listing same-merchant
/// charges equal to or more than the refund, newest first.
///
/// NOTE: `Transaction` has no public memberwise init (the app
/// decodes rows from Supabase JSON), so the fixtures below decode
/// rows from JSON instead — the same shape the app receives.
final class RefundSuggestionTests: XCTestCase {
    private func txn(
        date: String,
        merchant: String,
        amount: Int,
        kind: String = "charge",
        cardSuffix: String = "1005",
        source: String = "plaid",
        state: String = "verified",
        originalPurchaseId: UUID? = nil
    ) throws -> Transaction {
        let json: [String: Any] = [
            "id": UUID().uuidString,
            "household_id": UUID().uuidString,
            "date": date,
            "merchant": merchant,
            "amount_cents": amount,
            "card_suffix": cardSuffix,
            "source": source,
            "state": state,
            "kind": kind,
            "fund_allocation_cents": 0,
            "excluded": false,
            "exclude_reason": "",
            "late": false,
            "external_id": NSNull(),
            "dedupe_hash": "h",
            "original_purchase_id": originalPurchaseId?.uuidString ?? NSNull(),
            "pre_exclusion_state": NSNull(),
            "plaid_pending_transaction_id": NSNull(),
            "plaid_transaction_id": NSNull(),
            "created_at": "2026-12-01T00:00:00Z",
        ]
        let data = try JSONSerialization.data(withJSONObject: json)
        return try JSONDecoder().decode(Transaction.self, from: data)
    }

    private func dismissal(refundId: UUID, purchaseId: UUID) throws -> RefundLinkDismissal {
        let json: [String: Any] = [
            "id": UUID().uuidString,
            "household_id": UUID().uuidString,
            "refund_id": refundId.uuidString,
            "purchase_id": purchaseId.uuidString,
            "dismissed_by": NSNull(),
            "dismissed_at": NSNull(),
        ]
        let data = try JSONSerialization.data(withJSONObject: json)
        return try JSONDecoder().decode(RefundLinkDismissal.self, from: data)
    }

    private func compute(
        refunds: [Transaction],
        purchases: [Transaction],
        dismissals: [RefundLinkDismissal] = [],
        linkedTotals: [UUID: Int] = [:]
    ) -> [RefundSuggestionGroup] {
        RefundSuggestions.compute(
            refunds: refunds, purchases: purchases,
            aliases: [], dismissals: dismissals, linkedTotals: linkedTotals
        )
    }

    /// The live Dec 2 shape: two unlinked Amazon refunds, Dec 1,
    /// and nine same-merchant charges spanning Nov 1 – Dec 1.
    private func liveShape() throws -> (refunds: [Transaction], purchases: [Transaction]) {
        let refunds = try [
            txn(date: "2026-12-01", merchant: "AMAZON", amount: -1059, kind: "refund"),
            txn(date: "2026-12-01", merchant: "AMAZON", amount: -956, kind: "refund"),
        ]
        let purchases = try [
            txn(date: "2026-11-03", merchant: "AMAZON", amount: 1059),
            txn(date: "2026-11-22", merchant: "AMAZON", amount: 1059),
            txn(date: "2026-12-01", merchant: "AMAZON", amount: 2000),
            txn(date: "2026-11-30", merchant: "AMAZON", amount: 4749),
            txn(date: "2026-11-29", merchant: "AMAZON", amount: 4029),
            txn(date: "2026-11-25", merchant: "AMAZON", amount: 4274),
            txn(date: "2026-11-20", merchant: "AMAZON", amount: 1200),
            txn(date: "2026-11-10", merchant: "AMAZON", amount: 1500),
            txn(date: "2026-11-01", merchant: "AMAZON", amount: 2500),
        ]
        return (refunds, purchases)
    }

    func testNoPartialSuggestionsInLiveShape() throws {
        // The old code produced 28 pair-cards for this shape, 26 of
        // them partials. The new code suggests exacts only.
        let (refunds, purchases) = try liveShape()
        let groups = compute(refunds: refunds, purchases: purchases)
        XCTAssertEqual(groups.count, 2, "One card per refund, not one per pair")
        for group in groups {
            for candidate in group.candidates {
                XCTAssertTrue(
                    candidate.reason == .onlyMatch || candidate.reason == .exactMulti || candidate.reason == .differentMerchant,
                    "No partial suggestions are ever emitted"
                )
            }
        }
    }

    func testExactMultiStillGrouped() throws {
        let (refunds, purchases) = try liveShape()
        let group1059 = compute(refunds: refunds, purchases: purchases)
            .first { $0.refund.amountCents == -1059 }!
        XCTAssertTrue(group1059.hasExactMulti)
        XCTAssertEqual(group1059.exactMatches.count, 2)
        XCTAssertEqual(group1059.exactMatches.map { $0.reason }, [.exactMulti, .exactMulti])
        // Newest purchase first inside the group.
        XCTAssertEqual(group1059.exactMatches.map { $0.purchase.date }, ["2026-11-22", "2026-11-03"])
        // A refund with an exact match has nothing to pick from.
        XCTAssertEqual(group1059.pickerCandidates.count, 0)
    }

    func testPickerForRefundWithNoExactMatch() throws {
        // The $9.56 refund has no exact match: its picker lists every
        // same-merchant charge equal to or more than it, closest
        // amount first (owner, Dec 16, 2026) —
        // including the same-day $20.00 purchase.
        let (refunds, purchases) = try liveShape()
        let group956 = compute(refunds: refunds, purchases: purchases)
            .first { $0.refund.amountCents == -956 }!
        XCTAssertEqual(group956.candidates.count, 0)
        XCTAssertEqual(group956.pickerCandidates.count, 9)
        XCTAssertEqual(
            group956.pickerCandidates.map { $0.date },
            ["2026-11-22", "2026-11-03", "2026-11-20", "2026-11-10", "2026-12-01", "2026-11-01", "2026-11-29", "2026-11-25", "2026-11-30"]
        )
    }

    func testPickerExcludesDismissedPairs() throws {
        let (refunds, purchases) = try liveShape()
        let refund956 = refunds.first { $0.amountCents == -956 }!
        let nov30 = purchases.first { $0.date == "2026-11-30" }!
        let dismissed = try dismissal(refundId: refund956.id, purchaseId: nov30.id)
        let group956 = compute(refunds: refunds, purchases: purchases, dismissals: [dismissed])
            .first { $0.refund.amountCents == -956 }!
        XCTAssertEqual(group956.pickerCandidates.count, 8)
        XCTAssertFalse(group956.pickerCandidates.contains { $0.id == nov30.id })
    }

    func testPickerExcludesSmallerPurchases() throws {
        // A $5.00 purchase is smaller than the $9.56 refund: it can
        // never be the purchase the refund belongs to.
        let (refunds, purchases) = try liveShape()
        let small = try txn(date: "2026-11-28", merchant: "AMAZON", amount: 500)
        let group956 = compute(refunds: refunds, purchases: purchases + [small])
            .first { $0.refund.amountCents == -956 }!
        XCTAssertFalse(group956.pickerCandidates.contains { $0.id == small.id })
    }

    func testPickerExcludesFullyRefundedPurchase() throws {
        // A purchase whose room is already used up by a linked refund
        // is not picker material.
        let (refunds, purchases) = try liveShape()
        let nov30 = purchases.first { $0.date == "2026-11-30" }!
        let group956 = compute(
            refunds: refunds, purchases: purchases,
            linkedTotals: [nov30.id: 4749]
        ).first { $0.refund.amountCents == -956 }!
        XCTAssertFalse(group956.pickerCandidates.contains { $0.id == nov30.id })
    }

    func testPickerExcludesDifferentCard() throws {
        let (refunds, purchases) = try liveShape()
        let otherCard = try txn(date: "2026-11-30", merchant: "AMAZON", amount: 5000, cardSuffix: "1636")
        let group956 = compute(refunds: refunds, purchases: purchases + [otherCard])
            .first { $0.refund.amountCents == -956 }!
        XCTAssertFalse(group956.pickerCandidates.contains { $0.id == otherCard.id })
    }

    func testPickerWindow90Days() throws {
        // 103 days before the refund: too old for the picker. 77 days:
        // still in the 90-day window.
        let refund = try txn(date: "2026-12-01", merchant: "AMAZON", amount: -956, kind: "refund")
        let purchases = try [
            txn(date: "2026-08-20", merchant: "AMAZON", amount: 5000),
            txn(date: "2026-09-15", merchant: "AMAZON", amount: 2000),
        ]
        let groups = compute(refunds: [refund], purchases: purchases)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].pickerCandidates.map { $0.date }, ["2026-09-15"])
    }

    func testPickerAppearsAfterDismissingExacts() throws {
        // Dismissing every exact suggestion leaves the refund with no
        // exact match — the picker appears, and the dismissed pairs
        // stay out of it.
        let (refunds, purchases) = try liveShape()
        let refund1059 = refunds.first { $0.amountCents == -1059 }!
        let nov3 = purchases.first { $0.date == "2026-11-03" }!
        let nov22 = purchases.first { $0.date == "2026-11-22" }!
        let dismissals = try [
            dismissal(refundId: refund1059.id, purchaseId: nov3.id),
            dismissal(refundId: refund1059.id, purchaseId: nov22.id),
        ]
        let groups = compute(refunds: refunds, purchases: purchases, dismissals: dismissals)
        let group1059 = groups.first { $0.refund.amountCents == -1059 }!
        XCTAssertEqual(group1059.candidates.count, 0)
        XCTAssertEqual(group1059.pickerCandidates.count, 7)
        XCTAssertFalse(group1059.pickerCandidates.contains { $0.id == nov3.id })
        XCTAssertFalse(group1059.pickerCandidates.contains { $0.id == nov22.id })
    }

    func testExactKeeps90DayWindow() throws {
        // An exact-amount purchase 77 days before the refund is
        // still suggested.
        let refund = try txn(date: "2026-12-01", merchant: "AMAZON", amount: -1059, kind: "refund")
        let purchases = try [
            txn(date: "2026-09-15", merchant: "AMAZON", amount: 1059),
        ]
        let groups = compute(refunds: [refund], purchases: purchases)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].exactMatches.count, 1)
        XCTAssertEqual(groups[0].exactMatches.first?.reason, .onlyMatch)
    }

    func testDifferentMerchantExactStillSuggested() throws {
        let refund = try txn(date: "2026-12-01", merchant: "AMAZON", amount: -1000, kind: "refund")
        let purchases = try [
            txn(date: "2026-11-28", merchant: "WALMART", amount: 1000),
        ]
        let groups = compute(refunds: [refund], purchases: purchases)
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].differentMerchantMatches.count, 1)
    }

    func testFullyRefundedPurchaseNotSuggested() throws {
        // A purchase whose room is already used up by a linked
        // refund is never an exact candidate; a bigger purchase with
        // room left is picker material, not a suggestion.
        let refund = try txn(date: "2026-12-01", merchant: "AMAZON", amount: -1059, kind: "refund")
        let full = try txn(date: "2026-11-28", merchant: "AMAZON", amount: 1059)
        let roomy = try txn(date: "2026-11-29", merchant: "AMAZON", amount: 2000)
        let groups = compute(
            refunds: [refund], purchases: [full, roomy],
            linkedTotals: [full.id: 1059]
        )
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].candidates.count, 0)
        XCTAssertEqual(groups[0].pickerCandidates.map { $0.id }, [roomy.id])
    }

    func testDismissedPairNeverReappears() throws {
        let refund = try txn(date: "2026-12-01", merchant: "AMAZON", amount: -1059, kind: "refund")
        let purchase = try txn(date: "2026-11-22", merchant: "AMAZON", amount: 1059)
        let dismissed = try dismissal(refundId: refund.id, purchaseId: purchase.id)
        // Dismissing the only pair removes the whole group: the pair
        // is excluded from the picker as well.
        XCTAssertEqual(compute(refunds: [refund], purchases: [purchase], dismissals: [dismissed]).count, 0)
    }

    func testDismissingAllPickerPairsRemovesGroup() throws {
        // Dec 6, 2026 — Leave Unlinked on the picker: the $9.56
        // refund has no exact match, only nine picker charges (the
        // owner's $7.04 case exactly). Dismissing every picker pair
        // — what leaveRefundUnlinked does — must remove the whole
        // group, so the card leaves Pending Review and the refund
        // stays unlinked.
        let (refunds, purchases) = try liveShape()
        let refund956 = refunds.first { $0.amountCents == -956 }!
        let group956 = compute(refunds: refunds, purchases: purchases)
            .first { $0.refund.amountCents == -956 }!
        XCTAssertEqual(group956.candidates.count, 0)
        XCTAssertEqual(group956.pickerCandidates.count, 9)
        var dismissals: [RefundLinkDismissal] = []
        for purchase in group956.pickerCandidates {
            dismissals.append(try dismissal(refundId: refund956.id, purchaseId: purchase.id))
        }
        let groups = compute(refunds: refunds, purchases: purchases, dismissals: dismissals)
        XCTAssertFalse(groups.contains { $0.refund.amountCents == -956 }, "Leaving unlinked removes the picker card")
        // The other refund's group is untouched — dismissals are
        // keyed by (refund, purchase), never by purchase alone.
        XCTAssertTrue(groups.contains { $0.refund.amountCents == -1059 })
    }

    func testGroupsSortedNewestRefundFirst() throws {
        let older = try txn(date: "2026-11-20", merchant: "AMAZON", amount: -500, kind: "refund")
        let newer = try txn(date: "2026-12-01", merchant: "AMAZON", amount: -500, kind: "refund")
        let purchases = try [
            txn(date: "2026-11-19", merchant: "AMAZON", amount: 500),
            txn(date: "2026-11-30", merchant: "AMAZON", amount: 500),
        ]
        let groups = compute(refunds: [older, newer], purchases: purchases)
        XCTAssertEqual(groups.map { $0.refund.id }, [newer.id, older.id])
    }

    func testUnlinkedRefundWithNoCandidateStillSurfaces() throws {
        // Dec 15, 2026: $148.28 Amazon refund, no purchase big
        // enough — it must still get a Review card (destination
        // choice), never silence.
        let refund = try txn(date: "2026-12-14", merchant: "AMAZON", amount: -14828, kind: "refund")
        let small = try txn(date: "2026-12-10", merchant: "AMAZON", amount: 10599)
        let groups = compute(refunds: [refund], purchases: [small])
        XCTAssertEqual(groups.count, 1)
        XCTAssertTrue(groups[0].candidates.isEmpty)
        XCTAssertTrue(groups[0].pickerCandidates.isEmpty)
    }

    func testCharityPurchaseExactMatchSuggested() throws {
        // Owner, Dec 16, 2026: $67.56 Amazon refund Dec 15; the
        // exact $67.56 Amazon purchase Nov 25 is kind=charity and
        // was invisible to suggestions and both pickers.
        let refund = try txn(date: "2026-12-15", merchant: "AMAZON", amount: -6756, kind: "refund", source: "amex_alert", state: "provisional")
        let gift = try txn(date: "2026-11-25", merchant: "AMAZON", amount: 6756, kind: "charity")
        let bigger = try txn(date: "2026-12-10", merchant: "AMAZON", amount: 10599)
        let groups = compute(refunds: [refund], purchases: [bigger, gift])
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].exactMatches.map { $0.purchase.id }, [gift.id])
        XCTAssertTrue(groups[0].pickerCandidates.isEmpty)
    }

    func testNoUnrelatedBiggerFallback() throws {
        // Owner, Dec 16, 2026: $148.28 Amazon refund must not list
        // unrelated bigger same-card purchases as suggestions.
        let refund = try txn(date: "2026-12-14", merchant: "AMAZON", amount: -14828, kind: "refund")
        let unrelated = try txn(date: "2026-12-10", merchant: "MACKENZIE-CHILDS", amount: 23369)
        let groups = compute(refunds: [refund], purchases: [unrelated])
        XCTAssertEqual(groups.count, 1)
        XCTAssertTrue(groups[0].candidates.isEmpty)
        XCTAssertTrue(groups[0].pickerCandidates.isEmpty)
    }

    func testPickerRankedByCloseness() throws {
        let refund = try txn(date: "2026-12-15", merchant: "AMAZON", amount: -6756, kind: "refund")
        let far = try txn(date: "2026-12-10", merchant: "AMAZON", amount: 10599)
        let near = try txn(date: "2026-12-01", merchant: "AMAZON", amount: 7000)
        let groups = compute(refunds: [refund], purchases: [far, near])
        XCTAssertEqual(groups[0].pickerCandidates.map { $0.id }, [near.id, far.id])
    }
}
