import Foundation
import OnBudgetKit

// MARK: - Merchants, rethought (owner, Nov 30, 2026)
//
// One merchant, one entry. A merchant IS its bank name; the
// display name is just a label on it. The entry is the merchant
// plus everything taught about it — name, counts-as, payment
// method, icon, match — grouped by display name, so a merchant
// that today has two rule rows (bank-name pattern + display-name
// pattern, from the old re-rename defect) shows as ONE entry
// backed by the bank-name rule, with the stale rule offered for
// removal from the editor's Included spellings list.
//
// The grouping and the Possibly Same Merchant candidates live
// here as pure functions, shared by the Merchants page, the
// unified editor, and the Review section — one definition of
// "one entry" and "looks like the same merchant", so the three
// places can never disagree.

/// One merchant entry: one display name, every rule that maps to
/// it, and every recorded alias spelling that touches it.
struct MerchantEntry: Identifiable {
    /// The display name, normalized UPPER — the entry's identity.
    let displayName: String
    var id: String { MerchantDisplayName.key(displayName) }
    /// The bank name rows wear for this merchant (the transaction
    /// merchant string when rows exist, else the backing rule's
    /// source or pattern). The display name is a label on it.
    let bankName: String
    /// The bank name the rule was taught from, when it differs
    /// from the name rows wear — shown as "From the bank: …".
    let originalBankName: String
    /// Every rule whose display name is this entry's, oldest
    /// first. The backing rule is the one that governs the
    /// entry; the rest are stale extras, offered for removal.
    let rules: [MerchantRule]
    /// Aliases touching this entry (either side equals the bank
    /// name or the display name).
    let aliases: [MerchantAlias]

    /// The rule that governs the entry: the rule matching the
    /// bank name best — exact on the bank name first, then the
    /// longest pattern, then the earliest created. Nil for a
    /// merchant with no rule yet ("No rule yet").
    var backingRule: MerchantRule? {
        guard !rules.isEmpty else { return nil }
        let bankKey = MerchantDisplayName.key(bankName)
        // The rule keyed on the bank name wins (the bank-name
        // rule) — key equality, any match type: the server's
        // tier 0 is key equality, not the "exact" label.
        if let keyed = rules.first(where: { MerchantDisplayName.key($0.patternText) == bankKey }) {
            return keyed
        }
        // Then the rule the matcher itself would pick for the
        // bank name (same tiers as ingestion).
        if let matched = MerchantDisplayName.matchingRule(for: bankName, rules: rules) {
            return matched
        }
        // Then the longest pattern, then the earliest created.
        return rules.sorted {
            let a = MerchantDisplayName.key($0.patternText).count
            let b = MerchantDisplayName.key($1.patternText).count
            if a != b { return a > b }
            return ($0.createdAt ?? "") < ($1.createdAt ?? "")
        }.first
    }

    /// The other rules in the group — the stale extras. Each is
    /// one Included spelling in the editor, removable on its own.
    var extraRules: [MerchantRule] {
        guard let backing = backingRule else { return rules }
        return rules.filter { $0.id != backing.id }
    }

    var hasRule: Bool { backingRule != nil }

    /// The taught payment method, if any rule in the group has
    /// one — the backing rule's first, else any rule's. Nil when
    /// no rule teaches a method.
    var p2pMethod: String? {
        backingRule?.p2pMethod ?? rules.compactMap(\.p2pMethod).first
    }

    /// The fixed kind the entry counts as, if the backing rule
    /// sets one.
    var fixedKind: String? { backingRule?.fixedKind }

    /// The entry's match: the backing rule's, defaulting to
    /// Exact on the bank name for a merchant with no rule yet.
    var matchType: String { backingRule?.matchType ?? "exact" }

    /// The words the backing rule matches on (Includes only).
    var matchWords: String {
        guard let rule = backingRule else { return bankName }
        return rule.matchType == "includes" ? rule.patternText : bankName
    }

    /// The entry's icon state, from the per-device lookup: true
    /// when the lookup resolves a domain for the bank name.
    var hasIcon: Bool { TransactionIconLookup.merchantDomain(for: bankName) != nil }

    /// Included spellings: every distinct bank-name spelling
    /// this entry's settings cover, besides the entry's own bank
    /// name. Two sources, both recorded in the database —
    /// nothing here is guessed:
    ///  * the extra rules' patterns (a merged spelling, or a
    ///    stale second rule) — removing one deletes that rule;
    ///  * alias spellings touching the entry whose rows already
    ///    wear this entry's name (no rows still wear the spelling
    ///    itself — a spelling that still appears as its own
    ///    merchant entry is not "included", it is separate) —
    ///    removing one deletes the alias row.
    /// Removing a spelling stops FUTURE rows with it following
    /// this merchant. Already-renamed rows keep their current
    /// name — the server never reverts a rename on rule/alias
    /// delete (see `delete_merchant_rule`), and the original
    /// spelling of a renamed row is not stored anywhere.
    var includedSpellings: [MerchantSpelling] {
        var seen = Set<String>()
        var out: [MerchantSpelling] = []
        let bankKey = MerchantDisplayName.key(bankName)
        for rule in extraRules {
            let key = MerchantDisplayName.key(rule.patternText)
            guard key != bankKey, !key.isEmpty, seen.insert(key).inserted else { continue }
            out.append(MerchantSpelling(text: rule.patternText, source: .rule(rule)))
        }
        for alias in aliases {
            let other = MerchantDisplayName.key(alias.nameA) == bankKey || MerchantDisplayName.key(alias.nameA) == MerchantDisplayName.key(displayName)
                ? alias.nameB : alias.nameA
            let key = MerchantDisplayName.key(other)
            guard !key.isEmpty, key != bankKey, seen.insert(key).inserted else { continue }
            out.append(MerchantSpelling(text: other, source: .alias(nameA: alias.nameA, nameB: alias.nameB)))
        }
        return out
    }

    /// The list row's second line, naming what is set (mockup):
    /// "Zelle · Purchase", "Purchase · No payment method",
    /// "Always Charity", "No rule yet". An entry with included
    /// spellings adds " · N spellings" (mockup: "Purchase ·
    /// 2 spellings").
    var detailLine: String {
        guard hasRule else { return "No rule yet" }
        var parts: [String] = []
        if let method = p2pMethod,
           let choice = P2PMethodChoice(rawValue: method) {
            parts.append(choice.label)
        }
        parts.append(MerchantEntries.kindLabel(for: fixedKind))
        let spellings = includedSpellings.count
        if spellings > 0 {
            parts.append("\(spellings) spelling\(spellings == 1 ? "" : "s")")
        } else if p2pMethod == nil {
            parts.append("No payment method")
        }
        return parts.joined(separator: " · ")
    }
}

/// One included spelling: the spelling as the bank sends it, and
/// what record backs it — the record the remove (×) deletes.
struct MerchantSpelling: Identifiable {
    enum Source {
        /// The spelling is a rule's pattern — removing it deletes
        /// that rule.
        case rule(MerchantRule)
        /// The spelling is one side of an alias pair — removing it
        /// deletes the alias row.
        case alias(nameA: String, nameB: String)
    }

    let text: String
    let source: Source
    var id: String { MerchantDisplayName.key(text) }
}

/// One suggested pair for the Possibly Same Merchant Review
/// section. `survivingName` is the spelling that survives a
/// merge; `mergedName` is the one that folds into it. Public
/// because FundsViewModel's public Review API publishes these
/// candidates (and ReviewView's pair card takes one).
public struct MerchantPairCandidate: Identifiable, Equatable {
    public let survivingName: String
    public let mergedName: String
    public let reason: String
    public var id: String {
        "\(MerchantDisplayName.key(survivingName))|\(MerchantDisplayName.key(mergedName))"
    }
}

enum MerchantEntries {
    /// The fixed-kind menu labels, shared by the Merchants page
    /// and the unified editor (same list as the transaction
    /// Actions sheet). "Purchase" is the user-facing word for a
    /// charge — the app says "allowance", never "budget", and a
    /// charge is a purchase.
    static let fixedKindOptions: [(raw: String, label: String)] = [
        ("charge", "Purchase"),
        ("refund", "Refund"),
        ("fund_charge", "Fund Charge"),
        ("payment", "Payment"),
        ("cashback", "Cash Back"),
        ("charity", "Charity"),
        ("transfer", "Transfer"),
        ("income", "Income"),
    ]

    /// The kind part of a list row's second line: "Purchase" for
    /// no fixed kind (or a plain charge), "Always Charity" /
    /// "Always Income" / … for a fixed kind.
    static func kindLabel(for fixedKind: String?) -> String {
        guard let fixedKind,
              let label = fixedKindOptions.first(where: { $0.raw == fixedKind })?.label else {
            return "Purchase"
        }
        if fixedKind == "charge" { return "Purchase" }
        return "Always \(label)"
    }

    /// Group distinct merchant names + rules + aliases into one
    /// entry per merchant. `merchants` are the distinct names
    /// rows wear (`distinctMerchants`); `rules` are the
    /// household's rules; `aliases` are its alias pairs. An entry
    /// exists for every merchant that ever appeared (with or
    /// without a rule) and for every rule display name with no
    /// rows (a rule taught from a spelling whose rows are gone).
    /// Sorted by display name.
    static func build(
        merchants: [String],
        rules: [MerchantRule],
        aliases: [MerchantAlias]
    ) -> [MerchantEntry] {
        // Group rules by display name (normalized UPPER).
        var rulesByDisplay: [String: [MerchantRule]] = [:]
        for rule in rules {
            rulesByDisplay[MerchantDisplayName.key(rule.displayName), default: []].append(rule)
        }
        // Every display name that needs an entry: the merchants
        // rows wear, resolved through the rules to their display
        // name, plus every rule display name.
        var displayNames: [String: String] = [:] // key -> display
        for merchant in merchants {
            let display = MerchantDisplayName.displayName(for: merchant, rules: rules)
            displayNames[MerchantDisplayName.key(display)] = display
        }
        for rule in rules {
            displayNames[MerchantDisplayName.key(rule.displayName)] = rule.displayName
        }
        return displayNames.keys.sorted().compactMap { key in
            guard let display = displayNames[key] else { return nil }
            let groupRules = rulesByDisplay[key] ?? []
            // The bank name: the merchant string whose display is
            // this entry, preferring the one rows actually wear
            // (a transaction merchant resolving to this display);
            // else the backing rule's source or pattern.
            let bankName = merchants.first {
                MerchantDisplayName.key(MerchantDisplayName.displayName(for: $0, rules: rules)) == key
            } ?? groupRules.first?.sourceMerchant ?? groupRules.first?.patternText ?? display
            let original = groupRules.first(where: {
                MerchantDisplayName.key($0.patternText) == MerchantDisplayName.key(bankName)
            })?.sourceMerchant
                ?? groupRules.first?.sourceMerchant
                ?? bankName
            let entryAliases = aliases.filter { alias in
                let a = MerchantDisplayName.key(alias.nameA)
                let b = MerchantDisplayName.key(alias.nameB)
                return a == MerchantDisplayName.key(bankName) || b == MerchantDisplayName.key(bankName)
                    || a == key || b == key
            }
            return MerchantEntry(
                displayName: display,
                bankName: bankName,
                originalBankName: original,
                rules: groupRules,
                aliases: entryAliases
            )
        }
    }

    /// Possibly Same Merchant candidates: pairs of entries that
    /// look like one merchant under two spellings. Conservative
    /// by design — the app only ever suggests, never auto-merges
    /// (same guardrail as duplicates). A pair is suggested when
    /// the names are related by one of:
    ///  * one squash contains the other (shorter at least 3
    ///    characters — "SEVEN MILE MARKET" in "SEVEN MILE MARKET
    ///    #1042" is the squash-equal case below, not this one);
    ///  * the same first and last word with one name's words a
    ///    subsequence of the other's ("SEVEN MILE MARKET" vs
    ///    "SEVEN MILE FOOD MARKET");
    ///  * the same name apart from a trailing store number or
    ///    ".COM" ("SEVEN MILE MARKET #1042", "AMAZON" vs
    ///    "AMAZON.COM").
    /// Never suggested: pairs already sharing one entry, pairs
    /// already in `merchant_aliases` (recorded as the same once
    /// already — the section is for unrecorded pairs), pairs the
    /// owner already answered Separate on, and pairs touching a
    /// charity-fixed rule (a charity's spellings are never merged
    /// by suggestion — TOIREMORG vs TOIREMORG CHARITY are two
    /// separate gifts, owner Nov 3, 2026).
    static func candidates(
        entries: [MerchantEntry],
        aliases: [MerchantAlias],
        separations: [MerchantSeparation]
    ) -> [MerchantPairCandidate] {
        let aliasKeys: Set<String> = Set(aliases.map { pairKey($0.nameA, $0.nameB) })
        let separatedKeys: Set<String> = Set(separations.map { pairKey($0.nameA, $0.nameB) })
        var out: [MerchantPairCandidate] = []
        for i in entries.indices {
            for j in entries[(i + 1)...].indices {
                let a = entries[i]
                let b = entries[j]
                let key = pairKey(a.bankName, b.bankName)
                if aliasKeys.contains(key) || separatedKeys.contains(key) { continue }
                if a.backingRule?.fixedKind == "charity" || b.backingRule?.fixedKind == "charity" { continue }
                guard let reason = similarityReason(a.bankName, b.bankName) else { continue }
                // The survivor: the entry with a rule wins; else
                // the shorter spelling (the base name); else
                // alphabetical. The surviving display name is what
                // the merged entry wears.
                let surviving: MerchantEntry
                let merged: MerchantEntry
                if a.hasRule != b.hasRule {
                    surviving = a.hasRule ? a : b
                    merged = a.hasRule ? b : a
                } else if MerchantDisplayName.key(a.bankName).count != MerchantDisplayName.key(b.bankName).count {
                    surviving = MerchantDisplayName.key(a.bankName).count < MerchantDisplayName.key(b.bankName).count ? a : b
                    merged = surviving.id == a.id ? b : a
                } else if a.bankName.localizedCaseInsensitiveCompare(b.bankName) == .orderedAscending {
                    surviving = a
                    merged = b
                } else {
                    surviving = b
                    merged = a
                }
                out.append(MerchantPairCandidate(
                    survivingName: surviving.displayName,
                    mergedName: merged.displayName,
                    reason: reason
                ))
            }
        }
        return Array(out.sorted { $0.survivingName < $1.survivingName }.prefix(20))
    }

    /// The unordered pair key for two spellings (normalized,
    /// alphabetical), so a pair matches in either order.
    static func pairKey(_ a: String, _ b: String) -> String {
        let ka = MerchantDisplayName.key(a)
        let kb = MerchantDisplayName.key(b)
        return ka < kb ? "\(ka)|\(kb)" : "\(kb)|\(ka)"
    }

    /// Why two spellings look like the same merchant, or nil
    /// when they do not.
    private static func similarityReason(_ a: String, _ b: String) -> String? {
        let sa = MerchantDisplayName.squash(a)
        let sb = MerchantDisplayName.squash(b)
        guard !sa.isEmpty, !sb.isEmpty, sa != sb else { return nil }
        // Same apart from a trailing store number / ".COM".
        if strippedSuffixSquash(a) == strippedSuffixSquash(b) {
            return "Same name apart from a store number"
        }
        // One name contains the other (shorter at least 3 chars).
        let shorter = sa.count < sb.count ? sa : sb
        if shorter.count >= 3 && (sa.contains(sb) || sb.contains(sa)) {
            return "One name contains the other"
        }
        // Same first and last word, one a subsequence of the other.
        let wa = MerchantDisplayName.key(a).split(separator: " ").map(String.init)
        let wb = MerchantDisplayName.key(b).split(separator: " ").map(String.init)
        if wa.count >= 2, wb.count >= 2,
           wa.first == wb.first, wa.last == wb.last,
           isSubsequence(wa, wb) || isSubsequence(wb, wa) {
            return "Same words, different ending"
        }
        return nil
    }

    /// The squash with a trailing store number ("#1042", "1042")
    /// or ".COM" / "COM" stripped, so "SEVEN MILE MARKET #1042"
    /// and "SEVEN MILE MARKET" compare equal, as do "AMAZON"
    /// and "AMAZON.COM".
    private static func strippedSuffixSquash(_ name: String) -> String {
        var words = MerchantDisplayName.key(name).split(separator: " ").map(String.init)
        while let last = words.last,
              last.allSatisfy({ $0.isNumber }) || last == "COM" || last.hasPrefix("#") {
            words.removeLast()
        }
        if let last = words.last, last.hasSuffix("COM"), last.count > 3 {
            words[words.count - 1] = String(last.dropLast(3))
        }
        return words.joined().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    private static func isSubsequence(_ short: [String], _ long: [String]) -> Bool {
        guard short.count <= long.count else { return false }
        var index = 0
        for word in long {
            if index < short.count && word == short[index] { index += 1 }
        }
        return index == short.count
    }

    /// Whether a merchant name looks like a person's name — the
    /// app's inference for where the Payment Method chips belong
    /// (owner, Nov 30, 2026): the chips appear only where the
    /// merchant could be a P2P payment. 2–3 capitalized words,
    /// letters/apostrophe/hyphen only, no digits, no business
    /// word, not a charity name. Mirrors the server's person-like
    /// gate (canonical.ts) closely enough for the editor — the
    /// Review queue is the authoritative flagger, and the quiet
    /// "This is a payment to a person" link covers a miss.
    static func isPersonLike(_ name: String) -> Bool {
        let key = MerchantDisplayName.key(name)
        let words = key.split(separator: " ").map(String.init)
        guard words.count >= 2, words.count <= 3 else { return false }
        guard !key.contains(where: { $0.isNumber || $0 == "#" }) else { return false }
        let squash = MerchantDisplayName.squash(name)
        if squash.contains("TOIREMORG") { return false }
        if key.hasSuffix("CHARITY") { return false }
        for word in words {
            guard word.allSatisfy({ $0.isLetter || $0 == "'" || $0 == "-" }) else { return false }
            if businessWords.contains(word) { return false }
        }
        return true
    }

    /// Words that mark a name as a business, not a person.
    private static let businessWords: Set<String> = [
        "MARKET", "STORE", "SHOP", "BANK", "CAFE", "COFFEE", "RESTAURANT",
        "PIZZA", "FOOD", "FOODS", "GROCERY", "PHARMACY", "DRUG", "GAS",
        "FUEL", "AUTO", "MOTORS", "HOTEL", "AIRLINES", "AIRLINE", "COM",
        "ONLINE", "SERVICES", "SERVICE", "GROUP", "INC", "LLC", "CORP",
        "COMPANY", "CO", "CHURCH", "SCHOOL", "UNIVERSITY", "HOSPITAL",
        "CLINIC", "SALON", "BARBER", "FITNESS", "GYM", "LIQUOR", "LIQUORS",
        "BAKERY", "DELI", "GRILL", "SUSHI", "DONUTS", "DONUT", "MEAT",
        "SEAFOOD", "FARMS", "FARM", "SUPPLY", "SUPPLIES", "HARDWARE",
        "ELECTRIC", "PLUMBING", "CLEANING", "LAUNDRY", "STORAGE", "RENTAL",
        "TRAVEL", "INSURANCE", "MORTGAGE", "CREDIT", "FEDERAL", "DEPARTMENT",
    ]
}
