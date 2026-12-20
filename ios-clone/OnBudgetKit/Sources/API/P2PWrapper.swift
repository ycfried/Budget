import Foundation

/// P2P wrapper merchant names (owner, Dec 20, 2026): bank
/// descriptors like "CASH APP*MOTTI BROOK", "VENMO*MOTTI
/// BROOK", and "PAYPAL*MOTTI BROOK" name the payment service
/// first and the PERSON (or underlying merchant) after the
/// star. The person is the merchant: rows display the person,
/// the merchant entry is the person, and the wrapper supplies
/// the payment method (and its brand icon) even when the
/// server stamped no `p2p_method` marker. This is the app
/// side; the server may also clean the name at ingest, in
/// which case there is no wrapper left to parse and this is
/// a no-op. (Dec 5, 2026 ruling: CASH APP vs CASH APP*PERSON
/// are Separate — the part after the star is the person, so
/// the bare service and the person are never the same
/// merchant.)
public enum P2PWrapper {
    public struct Parsed: Equatable {
        /// Canonical method slug: "cash_app" / "venmo" / "paypal".
        public let method: String
        /// The person (or underlying merchant) after the star,
        /// cleaned of trailing reference numbers.
        public let person: String
    }

    /// Wrapper prefixes, longest first so "cash app" wins over
    /// any shorter reading. The star is required — a bare
    /// "VENMO PAYMENT 123456" or "PAYPAL INST XFER" names no
    /// person and never unwraps.
    private static let prefixes: [(prefix: String, method: String)] = [
        ("CASH APP*", "cash_app"),
        ("CASHAPP*", "cash_app"),
        ("VENMO*", "venmo"),
        ("PAYPAL*", "paypal"),
    ]

    /// After-star words that name a transaction type, not a
    /// person — "PAYPAL*INST XFER" stays as it is.
    private static let genericPersonWords: Set<String> = [
        "PAYMENT", "CASHOUT", "INST", "XFER", "TRANSFER",
        "DEPOSIT", "WITHDRAWAL", "PURCHASE", "REFUND", "FEE",
        "CARD", "DEBIT", "CREDIT", "ACH", "ECHECK", "CHECK",
        "SERVICE", "CHARGE",
    ]

    public static func parse(_ merchant: String) -> Parsed? {
        // Collapse whitespace so "CASH APP * MOTTI" and
        // "CASH APP*MOTTI" read the same; the star may carry
        // spaces on either side.
        let collapsed = merchant.uppercased()
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .replacingOccurrences(of: " *", with: "*")
            .replacingOccurrences(of: "* ", with: "*")
        for (prefix, method) in prefixes where collapsed.hasPrefix(prefix) {
            var person = String(collapsed.dropFirst(prefix.count))
                .trimmingCharacters(in: .whitespacesAndNewlines)
            // Strip a trailing reference number ("MOTTI BROOK
            // 1234567890") — it is the service's id, not part
            // of the name. A short trailing number stays (it
            // can be part of a merchant name).
            let words = person.split(separator: " ").map(String.init)
            if words.count > 1, let last = words.last,
               last.count >= 5, last.allSatisfy({ $0.isNumber }) {
                person = words.dropLast().joined(separator: " ")
            }
            person = person.trimmingCharacters(
                in: CharacterSet(charactersIn: " .,-#"))
            guard person.count >= 2,
                  person.contains(where: { $0.isLetter }),
                  let firstWord = person.split(separator: " ").first,
                  !genericPersonWords.contains(String(firstWord))
            else { return nil }
            return Parsed(method: method, person: person)
        }
        return nil
    }

    /// The name to display: the person for a wrapper, the
    /// merchant unchanged otherwise.
    public static func displayName(for merchant: String) -> String {
        parse(merchant)?.person ?? merchant
    }

    /// The method a wrapper name carries, or nil.
    public static func method(for merchant: String) -> String? {
        parse(merchant)?.method
    }
}
