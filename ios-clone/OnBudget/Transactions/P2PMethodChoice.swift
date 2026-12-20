import Foundation
import OnBudgetKit

/// One answer to "how was this paid?" (owner, Nov 30, 2026 — P2P
/// review queue, layer 2). Shared by the Actions sheet's Mark-as
/// and the Review queue's one-tap rows, so the two places can never
/// disagree about the options or the values they send.
public enum P2PMethodChoice: String, CaseIterable, Identifiable {
    case zelle
    case paypal
    case venmo
    case cashApp = "cash_app"
    case notP2P = "not_p2p"

    public var id: String { rawValue }

    /// Title Case label. "PayPal" and "Cash App" keep their brand
    /// spelling — the labels are literal strings, never passed
    /// through TitleCase.
    public var label: String {
        switch self {
        case .zelle: return "Zelle"
        case .paypal: return "PayPal"
        case .venmo: return "Venmo"
        case .cashApp: return "Cash App"
        case .notP2P: return "Not P2P"
        }
    }

    /// The one-line subline under the label in both places: what
    /// tapping it does.
    public var subline: String {
        switch self {
        case .zelle: return "Tag this payment as Zelle"
        case .paypal: return "Tag this payment as PayPal"
        case .venmo: return "Tag this payment as Venmo"
        case .cashApp: return "Tag this payment as Cash App"
        case .notP2P: return "Never flag this merchant as a P2P payment"
        }
    }

    /// The value the merchant rule stores (`merchant_rules.
    /// p2p_method`): the method slug, or 'not_p2p' — the taught
    /// answer "never flag this merchant".
    public var ruleValue: String { rawValue }

    /// The value the transaction row stores (`transactions.
    /// p2p_method`): the method slug, or nil — 'not_p2p' clears
    /// the marker instead of storing a value the column's CHECK
    /// would reject.
    public var rowValue: String? {
        self == .notP2P ? nil : rawValue
    }

    /// The method this row already wears, if any — the
    /// server-stamped marker, normalized to a choice. Nil when the
    /// row has no marker (unclassified). A 'not_p2p' rule leaves
    /// the row itself unmarked, so it also reads as nil here —
    /// the rule, not the row, remembers that answer.
    public static func current(for transaction: Transaction) -> P2PMethodChoice? {
        if let slug = TransactionIconLookup.normalizedP2PMethod(transaction.p2pMethod) {
            return P2PMethodChoice(rawValue: slug)
        }
        // No server marker: a wrapper name ("CASH APP*PERSON",
        // "VENMO*PERSON", "PAYPAL*PERSON") carries its method
        // in the name itself (owner, Dec 20, 2026).
        guard let slug = P2PWrapper.method(for: transaction.merchant) else { return nil }
        return P2PMethodChoice(rawValue: slug)
    }
}
