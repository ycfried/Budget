import Foundation

/// Readable merchant names (owner, Dec 20, 2026 — APLPAY /
/// CASH APP*PERSON). Bank descriptors glue a payment-method
/// prefix onto the merchant ("APLPAY CHARIDY JEWISLOS ANGELES",
/// "APLPAY 360K FOR YALDBROOKLYN" — both live in the owner's
/// household), a P2P wrapper onto the person ("CASH APP*MOTTI
/// BROOK", "PAYPAL *PERSON", "VENMO *PERSON", "ZELLE TO
/// PERSON"), and a place/org word onto a truncated name with no
/// space (YALDBROOKLYN, JEWISLOS). The readable form strips the
/// prefix/wrapper and splits the concatenated tail, so rows
/// read CHARIDY JEWIS LOS ANGELES / 360K FOR YALD BROOKLYN /
/// MOTTI BROOK everywhere — Transactions, Home, Review, the
/// Merchants list entry (the person, not the wrapper), exports.
///
/// Conservative by design:
/// - only known payment prefixes strip (APLPAY / APPLE PAY and
///   the processor prefixes SQ * / TST* / PYMT* the icon lookup
///   already strips);
/// - a P2P wrapper strips only with a person after the * — a
///   bare "CASH APP" / "VENMO" never strips, because with no
///   person the method IS the merchant, and bare CASH APP stays
///   a different merchant from CASH APP*PERSON (owner ruling,
///   Dec 5, 2026). The method is not lost: it rides on the row
///   (`transactions.p2p_method`, stamped server-side from the
///   raw name) and the icon keys off that marker, with the
///   wrapper keyword as the name-match fallback;
/// - a concatenated token splits only when it ends in a known
///   place/org word with a real name left in front (YALD +
///   BROOKLYN, JEWIS + LOS before ANGELES), or starts with a
///   known charity-platform/org word (CHARIDY + ...). Spelling
///   is never invented: JEWIS stays JEWIS, it does not become
///   JEWISH — an uncertain name stays uncertain, just readable;
/// - cleaning never reclassifies. CHARIDY is a charity HINT
///   (`charityHint`) for the Actions sheet to surface; the kind
///   is the owner's tap, never the cleaner's.
///
/// This mirrors the server cleaner exactly
/// (`supabase/functions/_shared/canonical.ts:
/// readableMerchantName`, which also cleans at ingestion, so
/// new rows store the readable name and hash identically with
/// or without the prefix). Existing stored rows are NOT
/// rewritten — they read cleaned at display time through here.
/// Keep every copy in step: canonical.ts (x4),
/// resolve-merchant-domain, refundSuggestions.mjs, SQL
/// merchant_rule_key (prefix half).
public enum MerchantNameCleaning {

    /// Place/org words a truncated descriptor glues onto the
    /// name. Longest first so BROOKLYN wins over shorter tails.
    private static let concatenatedSuffixWords: [String] = [
        "FOUNDATION", "UNIVERSITY", "SYNAGOGUE", "MANHATTAN", "BROOKLYN",
        "HOSPITAL", "INSTITUTE", "RESTAURANT", "PHARMACY", "ACADEMY",
        "COLLEGE", "YESHIVA", "CHARITY", "JEWISH", "SCHOOL", "CENTER",
        "CENTRE", "TEMPLE", "CHURCH", "MOSQUE", "MARKET", "BAKERY",
        "CHABAD", "TORAH", "QUEENS", "BRONX", "ANGELES", "COFFEE",
        "PIZZA", "YORK",
    ]

    /// Org/platform words a descriptor glues onto what follows.
    private static let concatenatedPrefixWords: [String] = [
        "CHARIDY", "JEWISH", "YESHIVA", "CHABAD",
    ]

    /// The readable form of a bank merchant name: payment
    /// prefix / P2P wrapper stripped, concatenated place/org
    /// words split, upper-cased with whitespace collapsed. A
    /// name that is ONLY a prefix ("APLPAY", "CASH APP") keeps
    /// the prefix — cleaning never empties a name.
    public static func readable(_ merchant: String) -> String {
        var name = merchant.uppercased()
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
        let stripped = stripPrefixes(name)
        if !stripped.isEmpty { name = stripped }
        let tokens = name.split(separator: " ").map(String.init)
        return tokens.enumerated().map { index, token in
            splitConcatenatedToken(token, nextToken: index + 1 < tokens.count ? tokens[index + 1] : nil)
        }.joined(separator: " ")
    }

    /// A charity hint to surface — never a classification.
    /// CHARIDY is a charity-fundraising platform, so a money-out
    /// row through it is very likely a gift, but the owner
    /// decides: the hint only labels the Tzedaka action.
    /// Uncertain names (a truncated org name, a place) hint
    /// nothing. Returns the hint word, or nil.
    public static func charityHint(for merchant: String) -> String? {
        let words = readable(merchant).split(separator: " ").map(String.init)
        return words.contains("CHARIDY") ? "CHARIDY" : nil
    }

    private static func stripPrefixes(_ name: String) -> String {
        var result = name
        result = replacingPrefix(
            in: result,
            pattern: #"^(?:APLPAY|APL\s+PAY|APPLE\s*PAY|SQ\s*\*|TST\s*\*|PYMT\s*\*)[\s*:\-]*"#
        )
        result = replacingPrefix(
            in: result,
            pattern: #"^(?:CASH\s*APP|PAYPAL|VENMO)\s*\*\s*"#
        )
        result = replacingPrefix(
            in: result,
            // TD Bank: "ZEL TO PERSON" / "Zelle Payment To ..."
            // (owner, Dec 26, 2026) strip to the person too.
            pattern: #"^(?:ZELLE(?:\s+PAYMENT)?|ZEL)\s+(?:TO|FROM)\s+"#
        )
        return result.trimmingCharacters(in: .whitespaces)
    }

    private static func replacingPrefix(in text: String, pattern: String) -> String {
        guard let range = text.range(of: pattern, options: [.regularExpression, .caseInsensitive]),
              range.lowerBound == text.startIndex else { return text }
        return String(text[range.upperBound...])
    }

    private static func splitConcatenatedToken(_ token: String, nextToken: String?) -> String {
        guard token.count >= 7,
              token.allSatisfy({ $0.isASCII && $0.isLetter && $0.isUppercase }) else {
            return token
        }
        // "JEWISLOS ANGELES": the city is LOS ANGELES, glued to
        // the truncated name in front of it. Only with ANGELES
        // following — a bare LOS tail is too ambiguous alone.
        if nextToken == "ANGELES", token.hasSuffix("LOS"), token.count - 3 >= 3 {
            return "\(token.dropLast(3)) LOS"
        }
        for suffix in concatenatedSuffixWords {
            if token.hasSuffix(suffix), token.count - suffix.count >= 3 {
                let head = splitConcatenatedToken(String(token.dropLast(suffix.count)), nextToken: nil)
                return "\(head) \(suffix)"
            }
        }
        for prefix in concatenatedPrefixWords {
            if token.hasPrefix(prefix), token.count - prefix.count >= 3 {
                let tail = splitConcatenatedToken(String(token.dropFirst(prefix.count)), nextToken: nextToken)
                return "\(prefix) \(tail)"
            }
        }
        return token
    }
}
