import XCTest
@testable import OnBudgetKit

/// Owner, Dec 20, 2026 — APLPAY / CASH APP*PERSON readable
/// merchant names. Live rows behind this (owner household,
/// read-only check Dec 20, 2026): "APLPAY 360K FOR
/// YALDBROOKLYN" $54.00, "APLPAY CHARIDY JEWISLOS ANGELES"
/// $180.00, "CASH APP*MOTTI BROOK" / "CASH APP*YEHOSHUA
/// FRIEDMA" with p2p_method cash_app. Mirrors the server
/// cleaner (canonical.ts readableMerchantName) — the same
/// examples pin both copies.
final class MerchantNameCleaningTests: XCTestCase {

    // MARK: APLPAY / payment prefixes

    func testAplpayLiveRowsReadReadable() {
        XCTAssertEqual(
            MerchantNameCleaning.readable("APLPAY CHARIDY JEWISLOS ANGELES"),
            "CHARIDY JEWIS LOS ANGELES"
        )
        XCTAssertEqual(
            MerchantNameCleaning.readable("APLPAY 360K FOR YALDBROOKLYN"),
            "360K FOR YALD BROOKLYN"
        )
    }

    func testAplpayVariantsStrip() {
        XCTAssertEqual(MerchantNameCleaning.readable("AplPay MAC KENZIE CH"), "MAC KENZIE CH")
        XCTAssertEqual(MerchantNameCleaning.readable("APPLE PAY WALMART"), "WALMART")
        XCTAssertEqual(MerchantNameCleaning.readable("APPLEPAY*TARGET"), "TARGET")
        XCTAssertEqual(MerchantNameCleaning.readable("SQ *BLUE BOTTLE"), "BLUE BOTTLE")
        XCTAssertEqual(MerchantNameCleaning.readable("TST*SWEETGREEN"), "SWEETGREEN")
    }

    func testBarePrefixNeverEmptiesName() {
        XCTAssertEqual(MerchantNameCleaning.readable("APLPAY"), "APLPAY")
        XCTAssertEqual(MerchantNameCleaning.readable("CASH APP"), "CASH APP")
        XCTAssertEqual(MerchantNameCleaning.readable("VENMO"), "VENMO")
        XCTAssertEqual(MerchantNameCleaning.readable("PAYPAL"), "PAYPAL")
        XCTAssertEqual(MerchantNameCleaning.readable(""), "")
    }

    // MARK: P2P wrappers -> person

    func testCashAppWrapperReadsAsPerson() {
        XCTAssertEqual(MerchantNameCleaning.readable("CASH APP*MOTTI BROOK"), "MOTTI BROOK")
        XCTAssertEqual(MerchantNameCleaning.readable("CASH APP*YEHOSHUA FRIEDMA"), "YEHOSHUA FRIEDMA")
        XCTAssertEqual(MerchantNameCleaning.readable("CASHAPP*MOTTI BROOK"), "MOTTI BROOK")
    }

    func testPaypalVenmoZelleWrappersReadAsPerson() {
        XCTAssertEqual(MerchantNameCleaning.readable("PAYPAL *SOME MERCHANT"), "SOME MERCHANT")
        XCTAssertEqual(MerchantNameCleaning.readable("VENMO *JANE DOE"), "JANE DOE")
        XCTAssertEqual(MerchantNameCleaning.readable("ZELLE TO CHONI MARASOW"), "CHONI MARASOW")
        XCTAssertEqual(MerchantNameCleaning.readable("ZELLE FROM AVRAHAM FRIEDMAN"), "AVRAHAM FRIEDMAN")
    }

    func testBareCashAppStaysDifferentMerchant() {
        // Owner ruling, Dec 5, 2026: the part after * is the
        // person; bare Cash App is not the same merchant.
        XCTAssertNotEqual(
            MerchantNameCleaning.readable("CASH APP"),
            MerchantNameCleaning.readable("CASH APP*MOTTI BROOK")
        )
    }

    // MARK: Concatenated split

    func testConcatenatedSplitNeverInventsSpelling() {
        XCTAssertEqual(MerchantNameCleaning.readable("YALDBROOKLYN"), "YALD BROOKLYN")
        XCTAssertEqual(MerchantNameCleaning.readable("JEWISLOS ANGELES"), "JEWIS LOS ANGELES")
        XCTAssertFalse(MerchantNameCleaning.readable("JEWISLOS ANGELES").contains("JEWISH"))
        XCTAssertEqual(MerchantNameCleaning.readable("CHARIDYJEWISH"), "CHARIDY JEWISH")
    }

    func testOrdinaryNamesUntouched() {
        XCTAssertEqual(MerchantNameCleaning.readable("AMAZON MARKEPLACE NA PA"), "AMAZON MARKEPLACE NA PA")
        XCTAssertEqual(MerchantNameCleaning.readable("TRADER JOES"), "TRADER JOES")
        XCTAssertEqual(MerchantNameCleaning.readable("BROOKLYN"), "BROOKLYN")
        XCTAssertEqual(MerchantNameCleaning.readable("MACKENZIE"), "MACKENZIE")
        XCTAssertEqual(MerchantNameCleaning.readable("  amazon  "), "AMAZON")
    }

    // MARK: Charity hint — hint only

    func testCharidyHintsCharityUncertainHintsNothing() {
        XCTAssertEqual(MerchantNameCleaning.charityHint(for: "APLPAY CHARIDY JEWISLOS ANGELES"), "CHARIDY")
        XCTAssertNil(MerchantNameCleaning.charityHint(for: "360K FOR YALD BROOKLYN"))
        XCTAssertNil(MerchantNameCleaning.charityHint(for: "WALMART"))
    }

    func testCsvClassifyNeverAutoReclassifiesCharidy() {
        // No auto-reclassify of uncertain rows: the CSV kind
        // classifier is unchanged, Charidy stays a charge until
        // the owner taps the hint.
        XCTAssertEqual(
            CSVParsing.classifyKind(merchant: "APLPAY CHARIDY JEWISLOS ANGELES", amountCents: 18000),
            "charge"
        )
        XCTAssertEqual(
            CSVParsing.normalizeMerchant("CASH APP*MOTTI BROOK"),
            "MOTTI BROOK"
        )
    }

    // MARK: Display / entry / key wiring

    func testDisplayNameFallbackReadsCleaned() {
        // Existing stored rows read cleaned with no rule and no
        // stored rewrite; the Merchants-list entry derives its
        // display through this same call, so the entry is the
        // person, not the wrapper.
        XCTAssertEqual(
            MerchantDisplayName.displayName(for: "CASH APP*MOTTI BROOK", rules: []),
            "MOTTI BROOK"
        )
        XCTAssertEqual(
            MerchantDisplayName.displayName(for: "APLPAY CHARIDY JEWISLOS ANGELES", rules: []),
            "CHARIDY JEWIS LOS ANGELES"
        )
    }

    func testRuleKeyWrapperAndCleanedSpellingsMatch() {
        XCTAssertEqual(
            MerchantDisplayName.key("CASH APP*MOTTI BROOK"),
            MerchantDisplayName.key("MOTTI BROOK")
        )
        XCTAssertEqual(
            MerchantDisplayName.key("APLPAY CHARIDY JEWISLOS ANGELES"),
            "CHARIDY JEWIS LOS ANGELES"
        )
        XCTAssertEqual(MerchantDisplayName.key("=TENYADKALLAHGEMACH"), "TENYADKALLAHGEMACH")
    }

    func testNormalCaseMerchantReadsCleaned() {
        XCTAssertEqual(
            AuditFormatting.normalCaseMerchant("APLPAY CHARIDY JEWISLOS ANGELES $180.00"),
            "Charidy Jewis Los Angeles $180.00"
        )
        XCTAssertEqual(
            AuditFormatting.normalCaseMerchant("CASH APP*MOTTI BROOK"),
            "Motti Brook"
        )
    }

    /// TD Bank Zelle forms (owner, Dec 26, 2026): "ZEL TO
    /// PERSON" and "Zelle Payment To ..." read as the person;
    /// the Zelle icon/method rides on p2p_method.
    func testZelWrapperStripsToPerson() {
        XCTAssertEqual(
            MerchantNameCleaning.readable("ZEL TO CHAI FRIEDMAN"),
            "CHAI FRIEDMAN"
        )
        XCTAssertEqual(
            MerchantNameCleaning.readable("Zelle Payment To Abba Friedman"),
            "ABBA FRIEDMAN"
        )
        XCTAssertEqual(
            MerchantNameCleaning.readable("ZELDA BAKERY"),
            "ZELDA BAKERY"
        )
    }
}
