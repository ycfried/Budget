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
    /// The display name, normalized UPPER — the entry's identity,
    /// plus its scope (owner, Dec 1, 2026): two rules with the
    /// same display name but different accounts are two entries,
    /// never one — a scoped "INTEREST DEPOSIT ··1005" and a
    /// scoped "INTEREST DEPOSIT ··1636" must never look like
    /// duplicates.
    let displayName: String
    var id: String {
        MerchantEntries.groupKey(displayName: displayName, scopeSuffixes: scopeSuffixes)
    }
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
        // bank name (same tiers as ingestion) — through the alias
        // tier too (Dec 3, 2026 — M-N2): a COMCAST row whose rule
        // was taught from COMCAST XFINITY matches that rule via
        // the alias, instead of reading as "No rule yet".
        if let matched = MerchantDisplayName.matchingRule(for: bankName, rules: rules, aliases: aliases) {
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
        // A taught method wins — including "Not P2P", which
        // overrules the wrapper. With nothing taught, a
        // wrapper bank name ("CASH APP*PERSON") carries its
        // method in the name (owner, Dec 20, 2026), so the
        // entry reads as that P2P payment with its brand icon
        // before any rule exists.
        backingRule?.p2pMethod ?? rules.compactMap(\.p2pMethod).first
            ?? P2PWrapper.method(for: bankName)
    }

    /// Whether this merchant actually is a P2P payment — taught
    /// Zelle, PayPal, Venmo, or Cash App. A merchant taught
    /// "Not P2P" (`not_p2p`) has a method value stored, but it
    /// is the opposite of a P2P payment, so it must never count
    /// as one (owner, Dec 20, 2026 — the Merchants P2P filter
    /// listed Not P2P rows). Untaught and unknown values are
    /// not P2P either.
    var isP2P: Bool {
        TransactionIconLookup.normalizedP2PMethod(p2pMethod) != nil
    }

    /// The card suffixes the entry's rule applies to, if it is
    /// scoped (owner, Dec 1, 2026 — merchant-editor rethink): nil
    /// means all accounts (today's behaviour).
    var scopeSuffixes: [String]? { backingRule?.scopeSuffixes }

    /// The icon domain saved on the entry's rule, if any (owner,
    /// Dec 1, 2026 — merchant icons): the icon is part of the
    /// rule — it applies to the rows the rule covers, inside its
    /// scope, and it survives a rename (the old per-device pick,
    /// keyed by the bank name, stopped matching once the row
    /// wore the new display name).
    var iconDomain: String? { backingRule?.iconDomain }

    /// The list row's account tag for a scoped entry ("··1005",
    /// "··1005, ··1636") — nil when the rule applies to all
    /// accounts, so unscoped rows read exactly as before.
    var scopeLabel: String? {
        guard let suffixes = scopeSuffixes, !suffixes.isEmpty else { return nil }
        return suffixes.sorted().map { "··\($0)" }.joined(separator: ", ")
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
    /// when the lookup resolves a domain for the bank name. A
    /// scoped entry resolves with its own account, so a scoped
    /// rule's icon counts for it (audit, Dec 1, 2026 — the
    /// scope-blind read made a scoped entry look icon-less in
    /// the No Icon filter even when its rows wore an icon).
    /// The taught P2P method rides along as the marker (owner,
    /// Dec 20, 2026): a Zelle / Cash App / Venmo / PayPal row
    /// wears that brand's icon, so it has an icon and stays out
    /// of No Icon — the marker-blind read listed those rows
    /// there. "Not P2P" is no marker, so those rows resolve by
    /// name exactly as before, and an owner-removed brand
    /// domain still reads as no icon, matching the row.
    var hasIcon: Bool {
        TransactionIconLookup.resolvedDomain(
            for: bankName, marker: p2pMethod, cardSuffix: scopeSuffixes?.first) != nil
    }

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
        guard hasRule else {
            // A wrapper entry has no rule yet but already knows
            // its method: "Cash App · No rule yet".
            if let method = p2pMethod,
               let choice = P2PMethodChoice(rawValue: method),
               choice != .notP2P {
                return "\(choice.label) · No rule yet"
            }
            return "No rule yet"
        }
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
    /// charge is a purchase. Owner, Dec 1, 2026 (Counts-as +
    /// expense ordering): everyday kinds first — Purchase,
    /// Expense, Income, Charity, Refund, Transfer — with Payment
    /// and Cash Back under "More kinds" (`countsAsMoreOptions`);
    /// Fund Charge is gone (live has zero fund_charge rows and
    /// zero fund_charge rules — it is a leftover the fund tag
    /// does now, so it is offered nowhere). The enum case itself
    /// stays (decoding safety for any stale value).
    static let fixedKindOptions: [(raw: String, label: String)] = [
        ("charge", "Purchase"),
        ("expense", "Expense"),
        ("income", "Income"),
        ("charity", "Charity"),
        ("refund", "Refund"),
        ("transfer", "Transfer"),
        ("payment", "Payment"),
        ("cashback", "Cash Back"),
    ]

    /// The everyday kinds in the "Counts as" picker, in order
    /// (see fixedKindOptions).
    static let countsAsOptions: [(raw: String, label: String)] = [
        ("charge", "Purchase"),
        ("expense", "Expense"),
        ("income", "Income"),
        ("charity", "Charity"),
        ("refund", "Refund"),
        ("transfer", "Transfer"),
    ]

    /// The extra kinds in the "Counts as" picker, under the
    /// "More kinds" section (see fixedKindOptions).
    static let countsAsMoreOptions: [(raw: String, label: String)] = [
        ("payment", "Payment"),
        ("cashback", "Cash Back"),
    ]

    /// The kind part of a list row's second line: "Purchase" for
    /// no fixed kind (or a plain charge), "Always Charity" /
    /// "Always Income" / … for a fixed kind. A stale fund_charge
    /// rule (offered nowhere any more, owner Dec 1, 2026) still
    /// reads as what it is rather than as a Purchase.
    static func kindLabel(for fixedKind: String?) -> String {
        guard let fixedKind,
              let label = fixedKindOptions.first(where: { $0.raw == fixedKind })?.label else {
            if fixedKind == "fund_charge" { return "Always Fund Charge" }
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
    /// Sorted by display name. One entry per (display name,
    /// scope) — two rules with the same display name but different
    /// accounts are two entries (owner, Dec 1, 2026), and a
    /// merchant whose display already has a rule gets no extra
    /// "No rule yet" entry for the same name: its entry is the
    /// rule's, and the editor's scope picker is where coverage is
    /// fixed.
    static func build(
        merchants: [String],
        rules: [MerchantRule],
        aliases: [MerchantAlias]
    ) -> [MerchantEntry] {
        // Group rules by (display name, scope).
        var rulesByGroup: [String: [MerchantRule]] = [:]
        for rule in rules {
            rulesByGroup[groupKey(displayName: rule.displayName, scopeSuffixes: rule.scopeSuffixes), default: []].append(rule)
        }
        // The display a merchant entry wears: its rule's
        // display, else — for a P2P wrapper with no rule
        // ("CASH APP*MOTTI BROOK") — the PERSON, never the
        // wrapper (owner, Dec 20, 2026). The bank name stays
        // the wrapper string rows actually carry.
        func effectiveDisplay(for merchant: String) -> String {
            let display = MerchantDisplayName.displayName(for: merchant, rules: rules, aliases: aliases)
            if MerchantDisplayName.key(display) == MerchantDisplayName.key(merchant),
               let wrapper = P2PWrapper.parse(merchant) {
                return wrapper.person
            }
            return display
        }
        // Every group that needs an entry: one per rule group,
        // plus one unscoped entry per merchant whose display has
        // no rule group at all.
        var groupDisplays: [String: String] = [:] // group key -> display
        let ruledDisplayKeys = Set(rules.map { MerchantDisplayName.key($0.displayName) })
        for merchant in merchants {
            // Dec 3, 2026 — M-N2: the alias tier is wired in here
            // too, so a COMCAST row reads under its XFINITY rule's
            // display and groups into that rule's entry instead of
            // a second "No rule yet" entry.
            let display = effectiveDisplay(for: merchant)
            guard !ruledDisplayKeys.contains(MerchantDisplayName.key(display)) else { continue }
            groupDisplays[groupKey(displayName: display, scopeSuffixes: nil)] = display
        }
        for rule in rules {
            groupDisplays[groupKey(displayName: rule.displayName, scopeSuffixes: rule.scopeSuffixes)] = rule.displayName
        }
        return groupDisplays.keys.sorted().compactMap { key in
            guard let display = groupDisplays[key] else { return nil }
            let groupRules = rulesByGroup[key] ?? []
            // The bank name: the merchant string whose display is
            // this entry, preferring the one rows actually wear
            // (a transaction merchant resolving to this display);
            // else the backing rule's source or pattern.
            let bankName = merchants.first {
                MerchantDisplayName.key(effectiveDisplay(for: $0)) == MerchantDisplayName.key(display)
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
                    || a == MerchantDisplayName.key(display) || b == MerchantDisplayName.key(display)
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

    /// The group key for a rule or an entry: its display name
    /// plus its scope (sorted suffixes, empty for all accounts).
    /// Unscoped entries keep the empty scope key, so today's
    /// grouping is unchanged for them.
    static func scopeKey(for suffixes: [String]?) -> String {
        (suffixes ?? []).sorted().joined(separator: ",")
    }

    static func groupKey(displayName: String, scopeSuffixes: [String]?) -> String {
        "\(MerchantDisplayName.key(displayName))|\(scopeKey(for: scopeSuffixes))"
    }

    /// Possibly Same Merchant candidates: pairs of entries that
    /// look like one merchant under two spellings. Conservative
    /// by design — the app only ever suggests, never auto-merges
    /// (same guardrail as duplicates). A pair is suggested when
    /// the names are related by one of:
    ///  * one name's whole words appear in the other as a
    ///    contiguous run of whole words (shorter at least 3
    ///    characters — "SEVEN MILE MARKET" in "SEVEN MILE MARKET
    ///    #1042" is the squash-equal case below, not this one).
    ///    Whole words only, never a raw substring (owner,
    ///    Dec 20, 2026 — "ROSS" sits inside "FRAIDA GROSSMAN"
    ///    as letters, g-ROSS-man, and the old squash-containment
    ///    check paired the store with the person);
    ///  * the same first and last word with one name's words a
    ///    subsequence of the other's ("SEVEN MILE MARKET" vs
    ///    "SEVEN MILE FOOD MARKET");
    ///  * the same name apart from a trailing store number or
    ///    ".COM" ("SEVEN MILE MARKET #1042", "AMAZON" vs
    ///    "AMAZON.COM").
    /// Never suggested: pairs already sharing one entry, pairs
    /// already in `merchant_aliases` (recorded as the same once
    /// already — the section is for unrecorded pairs), pairs the
    /// owner already answered Separate on, and pairs whose BACKING
    /// rule is charity-fixed. Dec 5, 2026 (audit P4): the guard
    /// reads only the backing rule — a charity merchant with no
    /// rule, or whose charity rule is an extra (non-backing) rule,
    /// can still be suggested. That only unifies a display name,
    /// never gifts (TOIREMORG vs TOIREMORG CHARITY are two
    /// separate gifts, owner Nov 3, 2026), and the live pair is
    /// protected three ways anyway (confirmed alias; both rules
    /// charity-fixed with display TOIREM; both merchants already
    /// sharing one entry).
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
                // Compare the PERSON for wrapper entries, never
                // the wrapper (owner, Dec 20, 2026; Dec 5
                // ruling): CASH APP vs CASH APP*PERSON are
                // Separate, and VENMO*PERSON vs CASH APP*PERSON
                // is one person under two methods, not a
                // spelling pair to merge.
                guard let reason = similarityReason(
                    P2PWrapper.displayName(for: a.bankName),
                    P2PWrapper.displayName(for: b.bankName)) else { continue }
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
        // One name's whole words appear in the other as a
        // contiguous run of whole words (owner, Dec 20, 2026).
        // The old check was raw squash containment — "ROSS" is
        // a substring of "FRAIDAGROSSMAN" (g-ROSS-man), so the
        // store ROSS was paired with the person FRAIDA GROSSMAN.
        // Containment now needs word boundaries on both sides:
        // the shorter name's tokens must appear, in order and
        // unbroken, among the longer name's tokens ("ROSS" in
        // "ROSS STORES" still pairs; "ROSS" in "GROSSMAN" never
        // does). The shorter name must also be meaningful: at
        // least 3 characters and not a bare number (a store
        // number alone, "1042" in "MARKET 1042", is not a name).
        let tokensA = nameTokens(a)
        let tokensB = nameTokens(b)
        let (shorter, longer) = tokensA.count <= tokensB.count
            ? (tokensA, tokensB) : (tokensB, tokensA)
        let shorterLength = shorter.reduce(0) { $0 + $1.count }
        if shorterLength >= 3,
           shorter.contains(where: { $0.contains(where: { $0.isLetter }) }),
           containsContiguous(shorter, in: longer) {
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

    /// A name's whole words: the normalized key split on every
    /// non-alphanumeric run, so "AMAZON.COM" is ["AMAZON",
    /// "COM"], "7-ELEVEN" is ["7", "ELEVEN"], and "FRAIDA
    /// GROSSMAN" is ["FRAIDA", "GROSSMAN"] — "ROSS" is not one
    /// of its words, however the letters line up.
    private static func nameTokens(_ name: String) -> [String] {
        MerchantDisplayName.key(name)
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
    }

    /// Whether `short` appears in `long` as a contiguous run of
    /// whole tokens, in order — the word-boundary containment
    /// the Possibly Same Merchant suggestion requires.
    private static func containsContiguous(_ short: [String], in long: [String]) -> Bool {
        guard !short.isEmpty, short.count <= long.count else { return false }
        for start in 0...(long.count - short.count) {
            if Array(long[start..<(start + short.count)]) == short {
                return true
            }
        }
        return false
    }
}
