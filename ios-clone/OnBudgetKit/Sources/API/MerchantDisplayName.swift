import Foundation

/// Merchant display-name resolution for Activity feeds (build 41 —
/// owner, Nov 16, 2026: the Activity & Transactions feeds showed
/// RAW merchant names — "TOIREMORG", "=TENYADKALLAHGEMACH",
/// "TOIREM.ORG CHARITY" — while the Transactions list shows the
/// RENAMED display name). The Transactions list gets renamed names
/// because the SERVER rewrites `transactions.merchant` when a rule
/// is created and at ingestion; the Activity feeds also render
/// rows the server never rewrites — charity-income rows snapshot
/// the raw source at record time, and the shared FundTransactionRow
/// rendered `transaction.merchant` raw — so the feeds resolve the
/// name at RENDER time through the same rules.
///
/// This mirrors the server matcher exactly
/// (`supabase/functions/_shared/canonical.ts: matchMerchantRule`,
/// build 39 squash semantics): the key is the upper-cased name
/// with whitespace collapsed and leading non-alphanumerics
/// stripped; the squash is the key with all non-alphanumerics
/// removed. Tiers: 0 = key equality, 1 = includes/prefix rule whose
/// squashed pattern is contained in the squashed merchant, 2 =
/// squash equality. Lowest tier wins; ties go to the longest
/// pattern key.
///
/// Alias tier (owner, Dec 2, 2026 — merged bank rows read under
/// their rule's display name): a merged bank row keeps the BANK
/// name as its stored merchant (COMCAST), while its rule was
/// taught from the EMAIL spelling (COMCAST XFINITY → XFINITY) —
/// no rule matches the bank name directly, so the list showed
/// COMCAST. When no direct rule matches and the merchant is one
/// side of a confirmed `merchant_aliases` pair, the OTHER side's
/// spelling is tried — if a rule matches that spelling, its
/// display name is used. A direct match ALWAYS wins over the
/// alias tier. No rule matches → the merchant is returned
/// unchanged (display only — the data, the rules, and any merge
/// are untouched).
public enum MerchantDisplayName {
    // Speed (owner, Dec 15, 2026 — no lagging): row titles
    // resolve through every rule on every render, and each
    // rule's pattern was re-normalized (key + squash, string
    // building) per row per pass — thousands of allocations
    // for a 25-row page. Normalized forms cache by pattern
    // text (patterns are few and stable; a rule edit is a
    // new pattern text or the same normalization).
    private static let normalizedCacheLock = NSLock()
    private nonisolated(unsafe) static var normalizedCache: [String: (key: String, squash: String)] = [:]

    private static func normalized(_ pattern: String) -> (key: String, squash: String) {
        normalizedCacheLock.lock()
        defer { normalizedCacheLock.unlock() }
        if let hit = normalizedCache[pattern] { return hit }
        let value = (key: key(pattern), squash: squash(pattern))
        if normalizedCache.count > 2000 { normalizedCache.removeAll() }
        normalizedCache[pattern] = value
        return value
    }

    /// `merchantRuleKey`: readable-name cleaning first (Dec 20,
    /// 2026 — APLPAY / CASH APP*PERSON: a rule taught on
    /// "CASH APP*MOTTI BROOK" and a row stored or shown as
    /// MOTTI BROOK key identically, and vice versa), then strip
    /// leading non-alphanumerics ("=TENYAD…" → "TENYAD…").
    /// Mirrors the server's merchantRuleKey.
    public static func key(_ name: String) -> String {
        String(MerchantNameCleaning.readable(name).drop(while: { !isAlphanumeric($0) }))
    }

    /// `merchantRuleSquash`: the key with every non-alphanumeric
    /// removed ("TOIREM.ORG CHARITY" → "TOIREMORGCHARITY").
    public static func squash(_ name: String) -> String {
        key(name).filter(isAlphanumeric)
    }

    /// The display name for a merchant under the household's rules:
    /// the best matching rule's display name, else the merchant
    /// unchanged. The caller Title-Cases the result through
    /// `TransactionFormatting.displayMerchant`, as the Transactions
    /// list does. `aliases` adds the alias tier (see
    /// `matchingRule`); callers without aliases pass none and the
    /// behaviour is exactly the direct tiers. `cardSuffix` is the
    /// row's card (Dec 3, 2026 — M-P13): a rule scoped to other
    /// accounts never matches the row, and within a tier a rule
    /// scoped to this card beats an unscoped one. Callers without
    /// a row pass none and the behaviour is exactly as before.
    public static func displayName(for merchant: String, rules: [MerchantRule], aliases: [MerchantAlias] = [], cardSuffix: String? = nil) -> String {
        // No rule: the readable form (Dec 20, 2026) — an existing
        // stored "APLPAY CHARIDY JEWISLOS ANGELES" row reads
        // CHARIDY JEWIS LOS ANGELES and a "CASH APP*MOTTI BROOK"
        // row (and its Merchants-list entry) reads as the person,
        // with no stored row rewritten. A rule's own display name
        // is the owner's label and returns as taught.
        matchingRule(for: merchant, rules: rules, aliases: aliases, cardSuffix: cardSuffix)?.displayName
            ?? MerchantNameCleaning.readable(merchant)
    }

    /// The alias counterpart spellings of a merchant — the OTHER
    /// side of every confirmed alias pair the merchant is one
    /// side of (squash-compared, one hop only). The editor's
    /// backing-rule lookup tries these when no entry matches the
    /// row's own spelling (owner, Dec 2, 2026 — audit follow-up:
    /// a COMCAST row's rule was taught from COMCAST XFINITY, so
    /// the entry to edit is the XFINITY one, never a new rule).
    public static func counterpartSpellings(for merchant: String, aliases: [MerchantAlias]) -> [String] {
        let merchantSquash = squash(merchant)
        guard !merchantSquash.isEmpty else { return [] }
        var out: [String] = []
        for alias in aliases {
            let aSquash = squash(alias.nameA)
            let bSquash = squash(alias.nameB)
            guard !aSquash.isEmpty, !bSquash.isEmpty else { continue }
            if aSquash == merchantSquash {
                out.append(alias.nameB)
            } else if bSquash == merchantSquash {
                out.append(alias.nameA)
            }
        }
        return out
    }

    /// The rule that `displayName` would use for a merchant (build
    /// 47 — the rename popup pre-fills from it: the stored display
    /// name, match type and bank name). Nil when no rule matches.
    /// Same tiers as `displayName` — it IS the `displayName`
    /// matcher, factored out so both stay in step.
    ///
    /// Alias tier (owner, Dec 2, 2026): only when NO direct rule
    /// matches. The merchant's squash is looked up on either side
    /// of each confirmed alias pair; the OTHER side's spelling is
    /// then matched directly (same tiers 0–2). The best
    /// counterpart match wins — lowest tier, then longest pattern
    /// key — and it can never beat a direct match, which returns
    /// first. One hop only: an alias of an alias is not followed.
    ///
    /// Scope tier (Dec 3, 2026 — M-P13, client half): when
    /// `cardSuffix` is given, a rule scoped to other accounts is
    /// skipped outright (same as the server's `ruleScopeApplies`),
    /// and within a tier a rule scoped to this card beats an
    /// unscoped one — so the same bank name can carry different
    /// icons per card without the unscoped rule winning. The
    /// server half (a scope tier-break in `merchant_rule_match`)
    /// is a server fix, not this one.
    public static func matchingRule(for merchant: String, rules: [MerchantRule], aliases: [MerchantAlias] = [], cardSuffix: String? = nil) -> MerchantRule? {
        let merchantKey = key(merchant)
        guard !merchantKey.isEmpty else { return nil }
        let merchantSquash = squash(merchant)
        if let direct = bestDirectMatch(merchantKey: merchantKey, merchantSquash: merchantSquash, rules: rules, cardSuffix: cardSuffix) {
            return direct.rule
        }
        var best: (rule: MerchantRule, tier: Int, scoped: Bool, len: Int)?
        for counterpart in counterpartSpellings(for: merchant, aliases: aliases) {
            guard let candidate = bestDirectMatch(merchantKey: key(counterpart), merchantSquash: squash(counterpart), rules: rules, cardSuffix: cardSuffix) else { continue }
            if best == nil || candidate.tier < best!.tier || (candidate.tier == best!.tier && candidate.scoped && !best!.scoped) || (candidate.tier == best!.tier && candidate.scoped == best!.scoped && candidate.len > best!.len) {
                best = candidate
            }
        }
        return best?.rule
    }

    /// Whether a rule applies to a row on this card (Dec 3, 2026
    /// — M-P13): nil / empty scope means all accounts; otherwise
    /// the row's suffix (last 4, like the server's
    /// `ruleScopeApplies`) must be in the scope. A nil suffix
    /// means the row's card is unknown — every rule applies, as
    /// before.
    public static func scopeApplies(_ rule: MerchantRule, cardSuffix: String?) -> Bool {
        guard let scope = rule.scopeSuffixes, !scope.isEmpty else { return true }
        guard let suffix = cardSuffix else { return true }
        let wanted = String(suffix.suffix(4))
        return scope.contains { String($0.suffix(4)) == wanted }
    }

    /// The best DIRECT rule match for a merchant (tiers 0–2), or
    /// nil. Shared by the direct path and the alias tier, so the
    /// two can never disagree about what counts as a match.
    private static func bestDirectMatch(merchantKey: String, merchantSquash: String, rules: [MerchantRule], cardSuffix: String? = nil) -> (rule: MerchantRule, tier: Int, scoped: Bool, len: Int)? {
        var best: (rule: MerchantRule, tier: Int, scoped: Bool, len: Int)?
        for rule in rules {
            // M-P13: a rule scoped to other accounts never matches
            // this row.
            guard scopeApplies(rule, cardSuffix: cardSuffix) else { continue }
            let pattern = normalized(rule.patternText)
            let patternKey = pattern.key
            guard !patternKey.isEmpty else { continue }
            var tier = -1
            if patternKey == merchantKey {
                tier = 0
            } else if (rule.matchType == "includes" || rule.matchType == "prefix")
                        && merchantSquash.contains(pattern.squash) {
                tier = 1
            } else if pattern.squash == merchantSquash {
                tier = 2
            }
            guard tier >= 0 else { continue }
            // M-P13: within a tier, a rule scoped to this card
            // beats an unscoped one; then the longest pattern.
            let scoped = cardSuffix != nil && !(rule.scopeSuffixes ?? []).isEmpty
            if best == nil || tier < best!.tier || (tier == best!.tier && scoped && !best!.scoped) || (tier == best!.tier && scoped == best!.scoped && patternKey.count > best!.len) {
                best = (rule, tier, scoped, patternKey.count)
            }
        }
        return best
    }

    /// ASCII alphanumerics only — the server's `[A-Z0-9]` class,
    /// not Swift's Unicode-aware `isLetter`/`isNumber` (an accented
    /// letter is not in `[A-Z0-9]`).
    private static func isAlphanumeric(_ c: Character) -> Bool {
        c.isASCII && (c.isLetter || c.isNumber)
    }
}
