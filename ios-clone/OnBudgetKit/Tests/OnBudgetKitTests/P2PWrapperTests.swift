import XCTest
@testable import OnBudgetKit

/// P2P wrapper names (owner, Dec 20, 2026): "CASH APP*PERSON",
/// "VENMO*PERSON", "PAYPAL*PERSON" display the person and
/// carry the method. Bare service names and transaction-type
/// descriptors name no person and never unwrap.
final class P2PWrapperTests: XCTestCase {
    func testCashAppWrapper() {
        XCTAssertEqual(
            P2PWrapper.parse("CASH APP*MOTTI BROOK"),
            P2PWrapper.Parsed(method: "cash_app", person: "MOTTI BROOK"))
        XCTAssertEqual(
            P2PWrapper.parse("CashApp*Motti Brook")?.method, "cash_app")
        XCTAssertEqual(
            P2PWrapper.parse("CASH APP * MOTTI BROOK")?.person, "MOTTI BROOK")
    }

    func testVenmoAndPayPalWrappers() {
        XCTAssertEqual(
            P2PWrapper.parse("VENMO*ELLA SELLEI"),
            P2PWrapper.Parsed(method: "venmo", person: "ELLA SELLEI"))
        XCTAssertEqual(
            P2PWrapper.parse("PAYPAL*JOSEPH SUFRIN"),
            P2PWrapper.Parsed(method: "paypal", person: "JOSEPH SUFRIN"))
    }

    func testTrailingReferenceNumberStripped() {
        XCTAssertEqual(
            P2PWrapper.parse("VENMO*ELLA SELLEI 1234567890")?.person,
            "ELLA SELLEI")
    }

    func testNoPersonNoUnwrap() {
        // Bare service, and descriptors naming a transaction
        // type instead of a person, stay exactly as they are.
        XCTAssertNil(P2PWrapper.parse("CASH APP"))
        XCTAssertNil(P2PWrapper.parse("VENMO PAYMENT 1234567890"))
        XCTAssertNil(P2PWrapper.parse("PAYPAL*INST XFER"))
        XCTAssertNil(P2PWrapper.parse("PAYPAL INST XFER"))
        XCTAssertNil(P2PWrapper.parse("FRAIDA GROSSMAN"))
        XCTAssertEqual(P2PWrapper.displayName(for: "CASH APP"), "CASH APP")
    }
}
