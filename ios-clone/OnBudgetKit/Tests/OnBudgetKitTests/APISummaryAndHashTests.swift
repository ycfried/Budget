
// OnBudgetKitTests — APISummaryAndHashTests.swift
//
// Display-aggregation arithmetic (FundSummary / CharitySummary,
// mirroring live.js line-for-line), the pure-Swift SHA-256 vectors,
// and the dedupe-hash formats the client must match.

import Foundation
import XCTest
@testable import OnBudgetKit

final class APISummaryTests: XCTestCase {
    func testFundSummaryMirrorsLiveJS() {
        let householdId = UUID()
        func ledger(kind: String, amount: Int) -> FundLedgerEntry {
            FundLedgerEntry(id: nil, householdId: householdId, kind: kind, amountCents: amount,
                            weekStart: nil, requestId: nil, note: "", createdBy: nil, createdAt: nil)
        }
        func release(weekStart: String, surplus: Int, released: Int, status: String) -> SurplusRelease {
            SurplusRelease(id: nil, householdId: householdId, weekStart: weekStart,
                           surplusCents: surplus, releaseDate: "2026-11-15", status: status,
                           releasedCents: released, createdAt: nil, closedAt: nil)
        }
        let ledgerRows = [
            ledger(kind: "release", amount: 10000),
            ledger(kind: "allocation", amount: -3000),
            ledger(kind: "override_allocation", amount: -1000),
            ledger(kind: "adjustment", amount: 6000),
        ]
        let releases = [
            release(weekStart: "2026-11-01", surplus: 5000, released: 2000, status: "pending"),
            release(weekStart: "2026-10-25", surplus: 4000, released: 4000, status: "released"),
            release(weekStart: "2026-10-18", surplus: 700, released: 0, status: "held"),
        ]
        let summary = FundSummary.compute(ledger: ledgerRows, releases: releases, shortfallCents: 4000)
        XCTAssertEqual(summary.availableCents, 12000) // 10000 - 3000 - 1000 + 6000
        XCTAssertEqual(summary.spentCents, 4000)
        XCTAssertEqual(summary.pendingCents, 3000) // max(0, 5000 - 2000)
        XCTAssertEqual(summary.releasedTotalCents, 4000)
        XCTAssertEqual(summary.heldTotalCents, 700)
        XCTAssertEqual(summary.heldWeeks, 1)
        XCTAssertEqual(summary.pendingIncludingHeldCents, 3700)
        XCTAssertEqual(summary.totalCents, 15700)
        XCTAssertEqual(summary.shortfallCents, 4000)
    }

    func testReleasedFallsBackToSurplusWhenZero() {
        // live.js uses `released_cents || surplus_cents`: a 0 released
        // figure falls back to the surplus figure.
        let householdId = UUID()
        let releases = [
            SurplusRelease(id: nil, householdId: householdId, weekStart: "2026-10-25",
                           surplusCents: 4000, releaseDate: "2026-11-08", status: "released",
                           releasedCents: 0, createdAt: nil, closedAt: nil),
        ]
        let summary = FundSummary.compute(ledger: [], releases: releases, shortfallCents: 0)
        XCTAssertEqual(summary.releasedTotalCents, 4000)
    }

    func testCharitySummaryMirrorsLiveJS() {
        let householdId = UUID()
        let income = [
            CharityIncome(id: UUID(), householdId: householdId, sourceLabel: "Pay",
                          amountCents: 50000, incomeDate: "2026-11-01", rateBp: 1000,
                          status: "active", replacesId: nil, note: "", createdBy: nil, createdAt: nil),
            CharityIncome(id: UUID(), householdId: householdId, sourceLabel: "Reversed",
                          amountCents: 10000, incomeDate: "2026-11-01", rateBp: 1000,
                          status: "reversed", replacesId: nil, note: "", createdBy: nil, createdAt: nil),
        ]
        func txn(kind: TransactionKind, state: TransactionState, amount: Int, date: String) -> Transaction {
            Transaction(id: UUID(), householdId: householdId, date: date, merchant: "ORG",
                        amountCents: amount, cardSuffix: "0000", source: .manual, state: state,
                        kind: kind, fundAllocationCents: 0, excluded: false, excludeReason: "",
                        late: false, externalId: nil, dedupeHash: "h", originalPurchaseId: nil,
                        preExclusionState: nil, plaidPendingTransactionId: nil,
                        plaidTransactionId: nil, createdAt: "2026-11-02T00:00:00Z")
        }
        let gifts = [
            txn(kind: .charity, state: .verified, amount: 200, date: "2026-11-03"),
            txn(kind: .charity, state: .provisional, amount: 500, date: "2026-11-04"),
            txn(kind: .charity, state: .verified, amount: 999, date: "2026-10-31"), // pre-Nov: excluded
        ]
        let summary = CharitySummary.compute(activeIncome: income, charityTransactions: gifts, defaultRateBp: 1000)
        XCTAssertEqual(summary.committedCents, 5000) // 10% of 50000; reversed row ignored
        XCTAssertEqual(summary.givenCents, 200) // pending gift not counted yet
        XCTAssertEqual(summary.pendingGiftCents, 500)
        // Build 60 (owner, Nov 22, 2026): a pending gift comes off
        // Available immediately — 5000 − 200 − 500, not 4800.
        XCTAssertEqual(summary.remainingCents, 4300)
    }

    func testPendingGiftComesOffAvailable() {
        // Owner, Nov 22, 2026 — build 60 ("it should come off
        // owed charity"): a pending (provisional) charity gift
        // reduces Available immediately, not only once it posts.
        // Available + Given + Pending = Total throughout.
        let householdId = UUID()
        let income = [
            CharityIncome(id: UUID(), householdId: householdId, sourceLabel: "Pay",
                          amountCents: 100000, incomeDate: "2026-11-01", rateBp: 1000,
                          status: "active", replacesId: nil, note: "", createdBy: nil, createdAt: nil),
        ]
        func txn(state: TransactionState, amount: Int, date: String) -> Transaction {
            Transaction(id: UUID(), householdId: householdId, date: date, merchant: "ORG",
                        amountCents: amount, cardSuffix: "0000", source: .manual, state: state,
                        kind: .charity, fundAllocationCents: 0, excluded: false, excludeReason: "",
                        late: false, externalId: nil, dedupeHash: "h", originalPurchaseId: nil,
                        preExclusionState: nil, plaidPendingTransactionId: nil,
                        plaidTransactionId: nil, createdAt: "2026-11-02T00:00:00Z")
        }
        // Pending: Available 9300 (10000 − 200 given − 500 pending).
        let pending = CharitySummary.compute(
            activeIncome: income,
            charityTransactions: [txn(state: .verified, amount: 200, date: "2026-11-03"),
                                  txn(state: .provisional, amount: 500, date: "2026-11-04")],
            defaultRateBp: 1000)
        XCTAssertEqual(pending.committedCents, 10000)
        XCTAssertEqual(pending.givenCents, 200)
        XCTAssertEqual(pending.pendingGiftCents, 500)
        XCTAssertEqual(pending.remainingCents, 9300)
        XCTAssertEqual(pending.remainingCents + pending.givenCents + pending.pendingGiftCents,
                       pending.committedCents)
        // Posted: the gift moves from pending to given — Available
        // does NOT move (it was already off what was owed).
        let posted = CharitySummary.compute(
            activeIncome: income,
            charityTransactions: [txn(state: .verified, amount: 200, date: "2026-11-03"),
                                  txn(state: .verified, amount: 500, date: "2026-11-04")],
            defaultRateBp: 1000)
        XCTAssertEqual(posted.givenCents, 700)
        XCTAssertEqual(posted.pendingGiftCents, 0)
        XCTAssertEqual(posted.remainingCents, 9300)
        // Disappeared: the pending gift never posts — Available
        // recovers on its own (the figure derives from the
        // current rows every load).
        let gone = CharitySummary.compute(
            activeIncome: income,
            charityTransactions: [txn(state: .verified, amount: 200, date: "2026-11-03")],
            defaultRateBp: 1000)
        XCTAssertEqual(gone.givenCents, 200)
        XCTAssertEqual(gone.pendingGiftCents, 0)
        XCTAssertEqual(gone.remainingCents, 9800)
    }

    func testCharitySummaryIncludesCashGifts() {
        // Build 43, item 22 (owner Nov 17, 2026): cash gifts given
        // off-card live in charity_cash_gifts, not in transactions —
        // Given must include them. The 6768 figure is the live
        // "Leftover from previous Ma'aser Sheet" row (Nov 16, 2026).
        let householdId = UUID()
        let income = [
            CharityIncome(id: UUID(), householdId: householdId, sourceLabel: "Pay",
                          amountCents: 100000, incomeDate: "2026-11-01", rateBp: 1000,
                          status: "active", replacesId: nil, note: "", createdBy: nil, createdAt: nil),
        ]
        let gifts = [
            Transaction(id: UUID(), householdId: householdId, date: "2026-11-03", merchant: "ORG",
                        amountCents: 200, cardSuffix: "0000", source: .manual, state: .verified,
                        kind: .charity, fundAllocationCents: 0, excluded: false, excludeReason: "",
                        late: false, externalId: nil, dedupeHash: "h", originalPurchaseId: nil,
                        preExclusionState: nil, plaidPendingTransactionId: nil,
                        plaidTransactionId: nil, createdAt: "2026-11-03T00:00:00Z"),
        ]
        let summary = CharitySummary.compute(activeIncome: income, charityTransactions: gifts,
                                             defaultRateBp: 1000, cashGiftCents: 6768)
        XCTAssertEqual(summary.committedCents, 10000) // 10% of 100000; Total unchanged by gifts
        XCTAssertEqual(summary.givenCents, 6968) // 200 verified gift + 6768 cash gift
        XCTAssertEqual(summary.cashGiftCents, 6768) // stored, so the breakdowns can say so
        XCTAssertEqual(summary.pendingGiftCents, 0)
        XCTAssertEqual(summary.remainingCents, 3032) // Available falls by the cash gift
        // Without the cash-gift sum, Given reads 200 — the exact
        // build-42 behaviour the owner reported.
        let withoutCash = CharitySummary.compute(activeIncome: income, charityTransactions: gifts,
                                                 defaultRateBp: 1000)
        XCTAssertEqual(withoutCash.givenCents, 200)
    }

    func testCharitySummaryWholeHistoryIncludesNov3Gifts() {
        // Build 50 (owner Nov 20, 2026 — Tzedaka $37 fix): the live
        // household's Home read Available $982.32 while Funds read
        // the correct $945.32 (both under the then-current
        // committed − given rule). The $37.00 gap was the two Nov 3
        // verified gifts — TOIREM.ORG CHARITY $2.00 +
        // =TENYADKALLAHGEMACH $35.00, the only verified
        // non-excluded charity rows — which Home missed because it
        // derived Given from the 100-row transactionsPage and the
        // Nov 3 gifts had aged out of the page. The whole-history
        // path (verifiedCharityGiftAmounts, as Funds uses) must
        // include them: Given $104.68 ($37.00 gifts + $67.68 cash
        // gift), Available $927.32 on $1,050.00 committed (build 60
        // also subtracts the $18.00 provisional Timepiece gift).
        let householdId = UUID()
        let income = [
            CharityIncome(id: UUID(), householdId: householdId, sourceLabel: "Mobile Check Deposit",
                          amountCents: 350000, incomeDate: "2026-11-17", rateBp: 1000,
                          status: "active", replacesId: nil, note: "", createdBy: nil, createdAt: nil),
            CharityIncome(id: UUID(), householdId: householdId, sourceLabel: "Mobile Check Deposit",
                          amountCents: 700000, incomeDate: "2026-11-02", rateBp: 1000,
                          status: "active", replacesId: nil, note: "", createdBy: nil, createdAt: nil),
        ]
        func txn(merchant: String, state: TransactionState, amount: Int, date: String) -> Transaction {
            Transaction(id: UUID(), householdId: householdId, date: date, merchant: merchant,
                        amountCents: amount, cardSuffix: "1005", source: .plaid, state: state,
                        kind: .charity, fundAllocationCents: 0, excluded: false, excludeReason: "",
                        late: false, externalId: nil, dedupeHash: "h", originalPurchaseId: nil,
                        preExclusionState: nil, plaidPendingTransactionId: nil,
                        plaidTransactionId: nil, createdAt: "\(date)T00:00:00Z")
        }
        // Whole history: both Nov 3 verified gifts present.
        let wholeHistory = [
            txn(merchant: "TOIREM.ORG CHARITY", state: .verified, amount: 200, date: "2026-11-03"),
            txn(merchant: "=TENYADKALLAHGEMACH", state: .verified, amount: 3500, date: "2026-11-03"),
            txn(merchant: "THE TIMEPIECE", state: .provisional, amount: 1800, date: "2026-11-18"),
        ]
        let summary = CharitySummary.compute(activeIncome: income, charityTransactions: wholeHistory,
                                             defaultRateBp: 1000, cashGiftCents: 6768)
        XCTAssertEqual(summary.committedCents, 105000)
        XCTAssertEqual(summary.givenCents, 10468) // 200 + 3500 verified + 6768 cash gift
        XCTAssertEqual(summary.pendingGiftCents, 1800)
        // Build 60: Available is committed − given − pending, so
        // the $18.00 provisional Timepiece gift comes off it too —
        // $927.32, not $945.32.
        XCTAssertEqual(summary.remainingCents, 92732) // Available — NOT 96432
        // The page-capped input (Nov 3 gifts aged out of the first
        // 100 newest rows) is the bug's signature: Given drops to
        // the cash gift alone and Available reads $964.32. Home
        // must never compute from that input again.
        let pageCapped = wholeHistory.filter { $0.date != "2026-11-03" }
        let stale = CharitySummary.compute(activeIncome: income, charityTransactions: pageCapped,
                                           defaultRateBp: 1000, cashGiftCents: 6768)
        XCTAssertEqual(stale.givenCents, 6768)
        XCTAssertEqual(stale.remainingCents, 96432)
    }

    func testFundRequestApprovedCents() {
        let householdId = UUID()
        let approved = FundRequest(id: UUID(), householdId: householdId, transactionId: nil,
                                   requestedBy: UUID(), amountCents: 5000, note: "",
                                   status: "approved", remainderCents: 0, decidedBy: nil,
                                   decidedAt: nil, createdAt: "2026-11-02T00:00:00Z")
        XCTAssertEqual(approved.approvedCents, 5000)
        let split = FundRequest(id: UUID(), householdId: householdId, transactionId: nil,
                                requestedBy: UUID(), amountCents: 5000, note: "",
                                status: "split", remainderCents: 2000, decidedBy: nil,
                                decidedAt: nil, createdAt: "2026-11-02T00:00:00Z")
        XCTAssertEqual(split.approvedCents, 3000)
        let pending = FundRequest(id: UUID(), householdId: householdId, transactionId: nil,
                                  requestedBy: UUID(), amountCents: 5000, note: "",
                                  status: "pending", remainderCents: 0, decidedBy: nil,
                                  decidedAt: nil, createdAt: "2026-11-02T00:00:00Z")
        XCTAssertNil(pending.approvedCents)
    }
}

final class SHA256Tests: XCTestCase {
    func testFIPSVectors() {
        XCTAssertEqual(
            SHA256.hex(""),
            "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855"
        )
        XCTAssertEqual(
            SHA256.hex("abc"),
            "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
        )
        XCTAssertEqual(
            SHA256.hex("abcdbcdecdefdefgefghfghighijhijkijkljklmklmnlmnomnopnopq"),
            "248d6a61d20638b8e5c026930c3e6039a33ce45964ff2167f6ecedd419db06c1"
        )
    }

    func testManualDedupeHashFormat() {
        // Dec 3, 2026 — I-F6: the hash carries a fresh nonce per
        // insert, so two genuinely identical manual purchases
        // never share a dedupe hash (format:
        // "date|MERCHANT-UPPERCASE|amountCents|suffix|nonce").
        let insert = ManualTransactionInsert(
            householdId: UUID(), date: "2026-11-02",
            merchant: "amazon", amountCents: 1059, cardSuffix: "1005"
        )
        XCTAssertEqual(insert.merchant, "AMAZON")
        XCTAssertEqual(insert.dedupeHash, SHA256.hex("2026-11-02|AMAZON|1059|1005|\(insert.nonce)"))
        XCTAssertEqual(insert.dedupeHash.count, 64)
        let other = ManualTransactionInsert(
            householdId: UUID(), date: "2026-11-02",
            merchant: "amazon", amountCents: 1060, cardSuffix: "1005"
        )
        XCTAssertNotEqual(insert.dedupeHash, other.dedupeHash)
        // Identical inputs, different inserts: the nonce makes the
        // hashes differ — the second purchase is never swallowed
        // as a duplicate of the first.
        let twin = ManualTransactionInsert(
            householdId: UUID(), date: "2026-11-02",
            merchant: "amazon", amountCents: 1059, cardSuffix: "1005"
        )
        XCTAssertNotEqual(insert.dedupeHash, twin.dedupeHash)
        XCTAssertNotEqual(insert.nonce, twin.nonce)
    }

    func testCSVDedupeInsertHashHasNonce() {
        // Dec 3, 2026 — I-F6: same nonce rule for CSV inserts.
        let first = CSVTransactionInsert(
            householdId: UUID(), date: "2026-11-02",
            merchant: "amazon", amountCents: 1059, cardSuffix: "1005", kind: "charge"
        )
        let second = CSVTransactionInsert(
            householdId: UUID(), date: "2026-11-02",
            merchant: "amazon", amountCents: 1059, cardSuffix: "1005", kind: "charge"
        )
        XCTAssertNotEqual(first.dedupeHash, second.dedupeHash)
        XCTAssertEqual(first.dedupeHash, SHA256.hex("2026-11-02|AMAZON|1059|1005|\(first.nonce)"))
    }

    func testCSVDedupeRowHashFormat() {
        let row = TransactionDedupeRow(merchant: "Amazon", amountCents: 1059, date: "2026-11-02", cardSuffix: "1005")
        XCTAssertEqual(row.dedupeHash, SHA256.hex("2026-11-02|AMAZON|1059|1005"))
    }

    func testCharityGiftHashIncludesNonce() {
        // live.js: "charity|date|merchant|amount|suffix|nonce" with a
        // fresh nonce per submit, so identical gifts never collide.
        let first = RPCClient.charityGiftDedupeHash(date: "2026-11-03", merchant: "TOIREMORG", amountCents: 200, cardSuffix: "0000")
        let second = RPCClient.charityGiftDedupeHash(date: "2026-11-03", merchant: "TOIREMORG", amountCents: 200, cardSuffix: "0000")
        XCTAssertNotEqual(first.hash, second.hash)
        XCTAssertNotEqual(first.nonce, second.nonce)
        XCTAssertEqual(first.hash, SHA256.hex("charity|2026-11-03|TOIREMORG|200|0000|\(first.nonce)"))
    }

    func testLinkedCharityRefundsNetGivenOwnerDec16() {
        // Owner Dec 16, 2026: Funds Available $130.57 / Given
        // $1,604.51 vs Home -$85.27 / $1,820.35 — difference
        // $215.84 = $67.56 + $148.28 refunds linked to charity
        // purchases ($67.56 gift Nov 25 fully, $444.84 gift
        // Nov 22 partly). Shared derivation must net both.
        let householdId = UUID()
        func txn(id: UUID = UUID(), kind: TransactionKind, state: TransactionState = .verified,
                 amount: Int, date: String, purchase: UUID? = nil) -> Transaction {
            Transaction(id: id, householdId: householdId, date: date, merchant: "AMAZON",
                        amountCents: amount, cardSuffix: "1005", source: .plaid, state: state,
                        kind: kind, fundAllocationCents: 0, excluded: false, excludeReason: "",
                        late: false, externalId: nil, dedupeHash: "h", originalPurchaseId: purchase,
                        preExclusionState: nil, plaidPendingTransactionId: nil,
                        plaidTransactionId: nil, createdAt: "2026-12-16T00:00:00Z")
        }
        let gift1 = UUID(), gift2 = UUID(), pendingGift = UUID()
        let rows = [
            txn(id: gift1, kind: .charity, amount: 6756, date: "2026-11-25"),
            txn(id: gift2, kind: .charity, amount: 44484, date: "2026-11-22"),
            txn(kind: .refund, amount: -6756, date: "2026-12-15", purchase: gift1),
            txn(kind: .refund, amount: -14828, date: "2026-12-14", purchase: gift2),
            txn(id: pendingGift, kind: .charity, state: .provisional, amount: 1000, date: "2026-12-15"),
            txn(kind: .refund, amount: -99999, date: "2026-12-15", purchase: pendingGift),
            txn(kind: .refund, amount: -500, date: "2026-12-15"), // unlinked: no net
        ]
        let r = CharityRefundMath.reductions(transactions: rows)
        XCTAssertEqual(r.givenCents, 21584)
        XCTAssertEqual(r.pendingCents, 1000) // capped at gift
        let summary = CharitySummary.compute(activeIncome: [], charityTransactions: rows, defaultRateBp: 1000)
        XCTAssertEqual(summary.givenCents, 6756 + 44484 - 21584)
        XCTAssertEqual(summary.pendingGiftCents, 0)
    }
}
