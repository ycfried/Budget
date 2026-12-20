import XCTest
@testable import OnBudget
import OnBudgetKit

/// Actions sheet labels + colours (build 62, owner Nov 22, 2026):
/// "change spending to purchase", "change mark as tzedaka to just
/// plain tzedaka.. the description should say what it is", "The
/// word should just name the category", and "This page needs a bit
/// more color.. too many options that all look the same.. things
/// need to be easier and nicer to spot.."
/// Shipped in build 62 under the owner's blanket TestFlight approval.
///
/// The label names the category; the subline says what it does;
/// each option is colour-coded from the transaction colour code
/// with an SF Symbol, so it is easy to spot at a glance. These
/// tests pin the pure label/style mapping (static on
/// TransactionActionsSheet) so a future change cannot silently
/// reintroduce "Spending" or "Mark as Tzedaka", or un-colour the
/// rows. The group composition itself (which actions a charity
/// row offers) is verified by code review + the owner's device
/// check — the sheet needs a view model to build, so it is not
/// unit-tested here.
final class TransactionActionsSheetTests: XCTestCase {

    // MARK: - Labels name the category

    func testChargeLabelIsPurchaseNotSpending() {
        XCTAssertEqual(
            TransactionActionsSheet.kindLabel(.charge, charityName: "Tzedaka"),
            "Purchase"
        )
    }

    func testCharityLabelIsJustTheFundName() {
        // Not "Mark as Tzedaka" — the label names the category;
        // the subline says what it does.
        XCTAssertEqual(
            TransactionActionsSheet.kindLabel(.charity, charityName: "Tzedaka"),
            "Tzedaka"
        )
    }

    func testCharityLabelFollowsARenamedFund() {
        XCTAssertEqual(
            TransactionActionsSheet.kindLabel(.charity, charityName: "Ma'aser"),
            "Ma'aser"
        )
    }

    func testOtherKindLabelsArePlainCategoryNames() {
        let charityName = "Tzedaka"
        XCTAssertEqual(TransactionActionsSheet.kindLabel(.income, charityName: charityName), "Income")
        XCTAssertEqual(TransactionActionsSheet.kindLabel(.refund, charityName: charityName), "Refund")
        XCTAssertEqual(TransactionActionsSheet.kindLabel(.transfer, charityName: charityName), "Transfer")
        XCTAssertEqual(TransactionActionsSheet.kindLabel(.fundCharge, charityName: charityName), "Fund Charge")
        XCTAssertEqual(TransactionActionsSheet.kindLabel(.payment, charityName: charityName), "Payment")
        XCTAssertEqual(TransactionActionsSheet.kindLabel(.cashback, charityName: charityName), "Cashback")
        XCTAssertEqual(TransactionActionsSheet.kindLabel(.expense, charityName: charityName), "Expense")
        XCTAssertEqual(TransactionActionsSheet.kindLabel(.other("custom_kind"), charityName: charityName), "Other")
    }

    // MARK: - Sublines say what the option does

    func testChargeSublineSaysPurchase() {
        XCTAssertEqual(
            TransactionActionsSheet.kindSubline(.charge),
            "Count it as a purchase"
        )
    }

    func testCharitySublineSaysWhatItDoes() {
        XCTAssertEqual(
            TransactionActionsSheet.kindSubline(.charity),
            "Count it as a charity gift"
        )
    }

    // Build 67 (owner, Nov 23, 2026): Expense names the category
    // and its subline says what it does — into the recurring living
    // costs. Build 75 shortened the subline to fit one line
    // (owner, Nov 25, 2026) — "out of weekly spending" dropped.
    // Dec 8, 2026 (build 155): the live wording is "A recurring
    // living cost" — the test still expected the pre-shortening
    // "Count it as a recurring living cost" and was never executed
    // in CI until this class joined the -only-testing list, so the
    // staleness went unnoticed. The test now pins the live wording.
    func testExpenseLabelAndSubline() {
        XCTAssertEqual(
            TransactionActionsSheet.kindLabel(.expense, charityName: "Tzedaka"),
            "Expense"
        )
        XCTAssertEqual(
            TransactionActionsSheet.kindSubline(.expense),
            "A recurring living cost"
        )
    }

    // MARK: - One neutral ink, Delete red only

    // Build 69 (owner, Nov 24, 2026 — "the delete can stay
    // red"): ALL Actions sheet options are one neutral ink —
    // the build-62 colour-coding by category is reversed. Every
    // kind is ink; the icons stay distinct, so each option is
    // still spottable by icon. Only Delete stands out, in red
    // (asserted where the Delete action is built).

    func testPurchaseIsInkWithABagIcon() {
        let style = TransactionActionsSheet.kindStyle(.charge)
        XCTAssertEqual(style.colorHex, DesignTokens.inkHex)
        XCTAssertEqual(style.icon, "bag")
    }

    func testIncomeIsInk() {
        let style = TransactionActionsSheet.kindStyle(.income)
        XCTAssertEqual(style.colorHex, DesignTokens.inkHex)
        XCTAssertEqual(style.icon, "arrow.down.left")
    }

    func testTzedakaIsInkWithAHeartIcon() {
        let style = TransactionActionsSheet.kindStyle(.charity)
        XCTAssertEqual(style.colorHex, DesignTokens.inkHex)
        XCTAssertEqual(style.icon, "heart")
    }

    func testMoneyInKindsAreInk() {
        // Refunds and cashback are money in, like income — and
        // every option is ink now, so they are ink too.
        XCTAssertEqual(TransactionActionsSheet.kindStyle(.refund).colorHex, DesignTokens.inkHex)
        XCTAssertEqual(TransactionActionsSheet.kindStyle(.cashback).colorHex, DesignTokens.inkHex)
    }

    func testTransferAndPaymentAreInk() {
        XCTAssertEqual(TransactionActionsSheet.kindStyle(.transfer).colorHex, DesignTokens.inkHex)
        XCTAssertEqual(TransactionActionsSheet.kindStyle(.payment).colorHex, DesignTokens.inkHex)
    }

    func testFundChargeIsInk() {
        XCTAssertEqual(TransactionActionsSheet.kindStyle(.fundCharge).colorHex, DesignTokens.inkHex)
    }

    // Build 67: Expense is money out, so ink like a purchase —
    // with a house icon, so it is spottable as a living cost.
    func testExpenseIsInkWithAHouseIcon() {
        let style = TransactionActionsSheet.kindStyle(.expense)
        XCTAssertEqual(style.colorHex, DesignTokens.inkHex)
        XCTAssertEqual(style.icon, "house")
    }

    func testEveryKindHasAnIcon() {
        // Every kind must be spottable by icon — colour no longer
        // distinguishes the options, so no empty icon string
        // anywhere.
        for kind: TransactionKind in [.charge, .refund, .fundCharge, .transfer, .payment, .cashback, .income, .charity, .expense, .other("custom_kind")] {
            XCTAssertFalse(
                TransactionActionsSheet.kindStyle(kind).icon.isEmpty,
                "\(kind) must have an icon"
            )
        }
    }

    // Build 67: the expanded detail's Type row reads "Expense"
    // for an expense-tagged row, agreeing with the Actions sheet.
    // `Transaction` has no public memberwise init (the app decodes
    // rows from Supabase JSON), so the row is decoded from JSON
    // here — the same shape the app receives.
    func testTypeLabelReadsExpense() throws {
        let json: [String: Any] = [
            "id": UUID().uuidString,
            "household_id": UUID().uuidString,
            "date": "2026-11-23",
            "merchant": "TIDEWATER PROPERTY MANAGEMENT",
            "amount_cents": 16000,
            "card_suffix": "1005",
            "source": "plaid",
            "state": "verified",
            "kind": "expense",
            "fund_allocation_cents": 0,
            "excluded": false,
            "exclude_reason": "",
            "late": false,
            "external_id": NSNull(),
            "dedupe_hash": "h",
            "original_purchase_id": NSNull(),
            "pre_exclusion_state": NSNull(),
            "plaid_pending_transaction_id": NSNull(),
            "plaid_transaction_id": NSNull(),
            "created_at": "2026-11-23T00:00:00Z",
        ]
        let data = try JSONSerialization.data(withJSONObject: json)
        let transaction = try JSONDecoder().decode(Transaction.self, from: data)
        XCTAssertEqual(TransactionFormatting.typeLabel(for: transaction), "Expense")
    }

    // MARK: - Post-save teardown stagger (Dec 8, 2026)

    /// The stagger beat: the same 0.35s the saved toast already
    /// uses — long enough for the editor sheet's dismissal
    /// animation to finish before this sheet dismisses and the
    /// list reloads.
    func testPostSaveTeardownDelayIs350ms() {
        XCTAssertEqual(
            TransactionActionsSheet.postSaveTeardownDelay,
            .milliseconds(350)
        )
    }

    /// Scheduling must NOT dismiss or reload synchronously —
    /// that simultaneous teardown is what blanked the list.
    /// Immediately after scheduling, nothing has run.
    func testPostSaveTeardownDoesNotRunSynchronously() {
        let reloaded = Flag()
        let dismissed = Flag()
        TransactionActionsSheet.schedulePostSaveTeardown(
            delay: .milliseconds(200),
            reload: { reloaded.value = true },
            dismiss: { dismissed.value = true }
        )
        XCTAssertFalse(reloaded.value)
        XCTAssertFalse(dismissed.value)
    }

    // MARK: - Extra Spending always visible (owner, Dec 20, 2026)
    // WHITE HOUSE $113.88: no Extra Spending label showed — the
    // row was excluded, the household's savings fund row was
    // missing, and the picker sat below "More". The option must
    // never hide; a short cap shows balance + shortfall plainly.

    func testExtraSpendingSublineShowsBalanceAndShortfall() {
        // $113.88 purchase, $75.00 left -> $38.88 short, in words.
        XCTAssertEqual(
            TransactionActionsSheet.extraSpendingSubline(amountCents: 11388, remainingCents: 7500, isCurrent: false),
            "$75.00 left \u{00B7} $38.88 short"
        )
    }

    func testExtraSpendingSublineShowsBalanceWhenCapCovers() {
        XCTAssertEqual(
            TransactionActionsSheet.extraSpendingSubline(amountCents: 5000, remainingCents: 7500, isCurrent: false),
            "$75.00 left"
        )
        XCTAssertEqual(
            TransactionActionsSheet.extraSpendingSubline(amountCents: 7500, remainingCents: 7500, isCurrent: false),
            "$75.00 left"
        )
    }

    func testExtraSpendingSublineNeverInventsABalance() {
        // Balance not loaded yet: plain line, never a made-up $0.
        XCTAssertEqual(
            TransactionActionsSheet.extraSpendingSubline(amountCents: 11388, remainingCents: nil, isCurrent: false),
            "Against the fund, not spending"
        )
        XCTAssertEqual(
            TransactionActionsSheet.extraSpendingSubline(amountCents: 11388, remainingCents: 7500, isCurrent: true),
            "Current \u{2014} against the fund, not spending"
        )
    }

    func testSpendingFundSectionShowsForExcludedPurchase() {
        // The WHITE HOUSE row itself: excluded charge, admin.
        XCTAssertTrue(TransactionActionsSheet.showsSpendingFundSection(
            isAdmin: true, kind: .charge, state: .excluded, isAutoMergedShell: false))
        XCTAssertTrue(TransactionActionsSheet.showsSpendingFundSection(
            isAdmin: true, kind: .charge, state: .verified, isAutoMergedShell: false))
        XCTAssertTrue(TransactionActionsSheet.showsSpendingFundSection(
            isAdmin: true, kind: .charge, state: .provisional, isAutoMergedShell: false))
    }

    func testSpendingFundSectionHiddenOnlyWhenNoFundChoiceExists() {
        XCTAssertFalse(TransactionActionsSheet.showsSpendingFundSection(
            isAdmin: false, kind: .charge, state: .verified, isAutoMergedShell: false))
        XCTAssertFalse(TransactionActionsSheet.showsSpendingFundSection(
            isAdmin: true, kind: .income, state: .verified, isAutoMergedShell: false))
        XCTAssertFalse(TransactionActionsSheet.showsSpendingFundSection(
            isAdmin: true, kind: .charge, state: .reversed, isAutoMergedShell: false))
        XCTAssertFalse(TransactionActionsSheet.showsSpendingFundSection(
            isAdmin: true, kind: .charge, state: .excluded, isAutoMergedShell: true))
    }

    /// After the delay both the reload and the dismiss have run
    /// (the reload is fire-and-forget, so the dismiss is never
    /// blocked by the fetch — both land in the same window).
    func testPostSaveTeardownRunsReloadAndDismissAfterDelay() async {
        let reloadExpectation = expectation(description: "reload runs after the delay")
        let dismissExpectation = expectation(description: "dismiss runs after the delay")
        TransactionActionsSheet.schedulePostSaveTeardown(
            delay: .milliseconds(50),
            reload: { reloadExpectation.fulfill() },
            dismiss: { dismissExpectation.fulfill() }
        )
        await fulfillment(of: [reloadExpectation, dismissExpectation], timeout: 2.0)
    }
}

/// Thread-safe flag for the stagger tests: the teardown closures
/// run on a Task, so the box must be Sendable.
private final class Flag: @unchecked Sendable {
    var value = false
}
