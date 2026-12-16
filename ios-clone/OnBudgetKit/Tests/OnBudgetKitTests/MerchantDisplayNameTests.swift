import XCTest
@testable import OnBudgetKit

/// Build 41 — the Activity feeds resolve merchant names at render
/// time through the household's rename rules (the same matcher the
/// server uses). These tests pin the key/squash normalisation and
/// the tier order against the owner's own examples.
final class MerchantDisplayNameTests: XCTestCase {
    private func rule(pattern: String, matchType: String, display: String) -> MerchantRule {
        let json = """
        {"id": "\(UUID().uuidString)", "household_id": "\(UUID().uuidString)",
         "pattern_text": "\(pattern)", "match_type": "\(matchType)",
         "display_name": "\(display)", "fixed_kind": null,
         "created_at": null, "source_merchant": null}
        """.data(using: .utf8)!
        return try! JSONDecoder().decode(MerchantRule.self, from: json)
    }

    func testKeyStripsLeadingNonAlphanumericsAndCollapsesWhitespace() {
        XCTAssertEqual(MerchantDisplayName.key("=TENYADKALLAHGEMACH"), "TENYADKALLAHGEMACH")
        XCTAssertEqual(MerchantDisplayName.key("  toiremorg  "), "TOIREMORG")
        XCTAssertEqual(MerchantDisplayName.key("TOIREM.ORG   CHARITY"), "TOIREM.ORG CHARITY")
        XCTAssertEqual(MerchantDisplayName.key(""), "")
    }

    func testSquashRemovesAllNonAlphanumerics() {
        XCTAssertEqual(MerchantDisplayName.squash("TOIREM.ORG CHARITY"), "TOIREMORGCHARITY")
        XCTAssertEqual(MerchantDisplayName.squash("=TENYADKALLAHGEMACH"), "TENYADKALLAHGEMACH")
    }

    func testExactRuleWins() {
        let rules = [rule(pattern: "TOIREMORG", matchType: "exact", display: "Toiremorg")]
        XCTAssertEqual(MerchantDisplayName.displayName(for: "TOIREMORG", rules: rules), "Toiremorg")
        // The key upper-cases, so a lower-case spelling matches too.
        XCTAssertEqual(MerchantDisplayName.displayName(for: "toiremorg", rules: rules), "Toiremorg")
    }

    func testIncludesRuleMatchesSubstring() {
        // The owner's example: "=TENYADKALLAHGEMACH" shows as
        // "Tenyad Kallah Gemach" under an Includes rule.
        let rules = [rule(pattern: "TENYAD", matchType: "includes", display: "Tenyad Kallah Gemach")]
        XCTAssertEqual(
            MerchantDisplayName.displayName(for: "=TENYADKALLAHGEMACH", rules: rules),
            "Tenyad Kallah Gemach"
        )
    }

    func testSquashTierMatchesPunctuationVariants() {
        // "TOIREMORG" and "TOIREM.ORG" differ as keys but share a
        // squash, so an exact rule on one spelling matches the
        // other (tier 2). A longer merchant needs an Includes rule
        // — the exact rule's squash is not the whole merchant.
        let rules = [rule(pattern: "TOIREM.ORG", matchType: "exact", display: "Toiremorg")]
        XCTAssertEqual(MerchantDisplayName.displayName(for: "TOIREMORG", rules: rules), "Toiremorg")
        XCTAssertEqual(
            MerchantDisplayName.displayName(for: "TOIREM.ORG CHARITY", rules: rules),
            "TOIREM.ORG CHARITY"
        )
        let includes = [rule(pattern: "TOIREMORG", matchType: "includes", display: "Toiremorg")]
        XCTAssertEqual(
            MerchantDisplayName.displayName(for: "TOIREM.ORG CHARITY", rules: includes),
            "Toiremorg"
        )
    }

    func testNoRuleReturnsMerchantUnchanged() {
        XCTAssertEqual(MerchantDisplayName.displayName(for: "WALMART", rules: []), "WALMART")
        XCTAssertEqual(MerchantDisplayName.displayName(for: "", rules: []), "")
    }

    func testExactTierBeatsIncludesTier() {
        let rules = [
            rule(pattern: "TOIREM", matchType: "includes", display: "Includes Name"),
            rule(pattern: "TOIREMORG", matchType: "exact", display: "Exact Name"),
        ]
        XCTAssertEqual(MerchantDisplayName.displayName(for: "TOIREMORG", rules: rules), "Exact Name")
    }

    func testLongestPatternWinsWithinATier() {
        let rules = [
            rule(pattern: "TOIREM", matchType: "includes", display: "Short Pattern"),
            rule(pattern: "TOIREMORG", matchType: "includes", display: "Long Pattern"),
        ]
        XCTAssertEqual(
            MerchantDisplayName.displayName(for: "TOIREMORG CHARITY", rules: rules),
            "Long Pattern"
        )
    }

    func testPrefixMatchTypeReadsAsIncludes() {
        // The decoder normalises the legacy "prefix" value to
        // "includes" (build 34), and the matcher treats it the same.
        let rules = [rule(pattern: "TENYAD", matchType: "prefix", display: "Tenyad Kallah Gemach")]
        XCTAssertEqual(rules.first?.matchType, "includes")
        XCTAssertEqual(
            MerchantDisplayName.displayName(for: "=TENYADKALLAHGEMACH", rules: rules),
            "Tenyad Kallah Gemach"
        )
    }

    // MARK: matchingRule (build 47 — rename popup pre-fill)

    func testMatchingRuleReturnsTheRuleDisplayNameUses() {
        let exact = rule(pattern: "TOIREMORG", matchType: "exact", display: "Toiremorg")
        let rules = [exact]
        XCTAssertEqual(MerchantDisplayName.matchingRule(for: "TOIREMORG", rules: rules), exact)
        XCTAssertEqual(MerchantDisplayName.matchingRule(for: "toiremorg", rules: rules), exact)
    }

    func testMatchingRuleReturnsNilWhenNothingMatches() {
        let rules = [rule(pattern: "TOIREMORG", matchType: "exact", display: "Toiremorg")]
        XCTAssertNil(MerchantDisplayName.matchingRule(for: "WALMART", rules: rules))
        XCTAssertNil(MerchantDisplayName.matchingRule(for: "", rules: rules))
        XCTAssertNil(MerchantDisplayName.matchingRule(for: "WALMART", rules: []))
    }

    func testMatchingRulePicksTheSameWinnerAsDisplayName() {
        // Exact beats Includes, longest pattern wins within a tier
        // — matchingRule and displayName must agree, since the
        // popup pre-fills from the rule the list already renders.
        let rules = [
            rule(pattern: "TOIREM", matchType: "includes", display: "Includes Name"),
            rule(pattern: "TOIREMORG", matchType: "exact", display: "Exact Name"),
        ]
        let matched = MerchantDisplayName.matchingRule(for: "TOIREMORG", rules: rules)
        XCTAssertEqual(matched?.displayName, "Exact Name")
        XCTAssertEqual(matched?.matchType, "exact")
        XCTAssertEqual(MerchantDisplayName.displayName(for: "TOIREMORG", rules: rules), "Exact Name")
    }

    func testMatchingRuleKeepsTheIncludesMatchType() {
        let rules = [rule(pattern: "TENYAD", matchType: "includes", display: "Tenyad Kallah Gemach")]
        let matched = MerchantDisplayName.matchingRule(for: "=TENYADKALLAHGEMACH", rules: rules)
        XCTAssertEqual(matched?.displayName, "Tenyad Kallah Gemach")
        XCTAssertEqual(matched?.matchType, "includes")
    }

    // MARK: alias tier (owner, Dec 2, 2026 — merged bank rows)

    private func alias(nameA: String, nameB: String) -> MerchantAlias {
        let json = """
        {"id": "\(UUID().uuidString)", "household_id": "\(UUID().uuidString)",
         "name_a": "\(nameA)", "name_b": "\(nameB)",
         "confirmed_by": null, "created_at": null}
        """.data(using: .utf8)!
        return try! JSONDecoder().decode(MerchantAlias.self, from: json)
    }

    func testAliasTierResolvesThroughOtherSpelling() {
        // The live case: the bank row reads COMCAST, the rule was
        // taught from the email spelling COMCAST XFINITY → XFINITY.
        // No rule matches COMCAST directly, so the alias carries it.
        let rules = [rule(pattern: "COMCAST XFINITY", matchType: "includes", display: "XFINITY")]
        let aliases = [alias(nameA: "COMCAST", nameB: "COMCAST XFINITY")]
        XCTAssertEqual(MerchantDisplayName.displayName(for: "COMCAST", rules: rules, aliases: aliases), "XFINITY")
        XCTAssertEqual(MerchantDisplayName.matchingRule(for: "COMCAST", rules: rules, aliases: aliases)?.displayName, "XFINITY")
    }

    func testAliasTierWorksInReverseDirection() {
        // The alias is unordered: a rule on COMCAST also resolves
        // a COMCAST XFINITY row through the same pair.
        let rules = [rule(pattern: "COMCAST", matchType: "exact", display: "Comcast")]
        let aliases = [alias(nameA: "COMCAST", nameB: "COMCAST XFINITY")]
        XCTAssertEqual(MerchantDisplayName.displayName(for: "COMCAST XFINITY", rules: rules, aliases: aliases), "Comcast")
    }

    func testDirectMatchBeatsAliasTier() {
        // A merchant with its OWN rule never falls through to the
        // alias — the direct match wins even when the alias would
        // give a different display name.
        let rules = [
            rule(pattern: "COMCAST", matchType: "exact", display: "Comcast Direct"),
            rule(pattern: "COMCAST XFINITY", matchType: "includes", display: "XFINITY"),
        ]
        let aliases = [alias(nameA: "COMCAST", nameB: "COMCAST XFINITY")]
        XCTAssertEqual(MerchantDisplayName.displayName(for: "COMCAST", rules: rules, aliases: aliases), "Comcast Direct")
    }

    func testAliasTierNeedsARuleOnTheOtherSide() {
        // An alias with no rule on either spelling changes nothing
        // — the merchant reads as itself, never blank or aliased
        // to a bare spelling.
        let aliases = [alias(nameA: "COMCAST", nameB: "COMCAST XFINITY")]
        XCTAssertEqual(MerchantDisplayName.displayName(for: "COMCAST", rules: [], aliases: aliases), "COMCAST")
        XCTAssertEqual(MerchantDisplayName.displayName(for: "WALMART", rules: [], aliases: aliases), "WALMART")
        XCTAssertNil(MerchantDisplayName.matchingRule(for: "COMCAST", rules: [], aliases: aliases))
    }

    func testAliasTierPicksBestCounterpartMatch() {
        // Two alias pairs, two candidate rules — the counterpart
        // whose rule matches at the lowest tier wins (exact beats
        // includes), as on the direct path.
        let rules = [
            rule(pattern: "ALPHA", matchType: "includes", display: "Includes Name"),
            rule(pattern: "BETA PRIME", matchType: "exact", display: "Exact Name"),
        ]
        let aliases = [
            alias(nameA: "MERCHANT", nameB: "ALPHA STORE"),
            alias(nameA: "MERCHANT", nameB: "BETA PRIME"),
        ]
        XCTAssertEqual(MerchantDisplayName.displayName(for: "MERCHANT", rules: rules, aliases: aliases), "Exact Name")
    }

    func testAliasLookupUsesSquash() {
        // The alias lookup normalises like the matcher: punctuation
        // and case differences on either side do not break it.
        let rules = [rule(pattern: "COMCAST XFINITY", matchType: "includes", display: "XFINITY")]
        let aliases = [alias(nameA: "Comcast", nameB: "Comcast Xfinity")]
        XCTAssertEqual(MerchantDisplayName.displayName(for: "COMCAST", rules: rules, aliases: aliases), "XFINITY")
        XCTAssertEqual(MerchantDisplayName.displayName(for: "comcast.", rules: rules, aliases: aliases), "XFINITY")
    }

    func testNoAliasBehavesExactlyAsBefore() {
        // Callers that pass no aliases get the old behaviour bit
        // for bit — including the empty-aliases default.
        let rules = [rule(pattern: "TOIREMORG", matchType: "exact", display: "Toiremorg")]
        XCTAssertEqual(MerchantDisplayName.displayName(for: "TOIREMORG", rules: rules), "Toiremorg")
        XCTAssertEqual(MerchantDisplayName.displayName(for: "TOIREMORG", rules: rules, aliases: []), "Toiremorg")
        XCTAssertEqual(MerchantDisplayName.displayName(for: "WALMART", rules: rules), "WALMART")
    }

    // MARK: - Audit follow-up, Dec 2, 2026: counterpart
    // spellings for the editor's backing-rule lookup. The editor
    // opens from a row wearing the BANK spelling (COMCAST) while
    // its rule was taught from the EMAIL spelling (COMCAST
    // XFINITY) — the lookup tries these counterparts so it edits
    // the existing rule instead of teaching a new one.

    func testCounterpartSpellingsBothDirections() {
        let aliases = [alias(nameA: "COMCAST", nameB: "COMCAST XFINITY")]
        XCTAssertEqual(
            MerchantDisplayName.counterpartSpellings(for: "COMCAST", aliases: aliases),
            ["COMCAST XFINITY"]
        )
        XCTAssertEqual(
            MerchantDisplayName.counterpartSpellings(for: "COMCAST XFINITY", aliases: aliases),
            ["COMCAST"]
        )
    }

    func testCounterpartSpellingsSquashInsensitive() {
        // Punctuation and case differences on either side do not
        // break the lookup, exactly like the alias tier.
        let aliases = [alias(nameA: "Comcast", nameB: "Comcast Xfinity")]
        XCTAssertEqual(
            MerchantDisplayName.counterpartSpellings(for: "COMCAST", aliases: aliases),
            ["Comcast Xfinity"]
        )
        XCTAssertEqual(
            MerchantDisplayName.counterpartSpellings(for: "comcast.", aliases: aliases),
            ["Comcast Xfinity"]
        )
    }

    func testCounterpartSpellingsEmptyWithoutAlias() {
        let aliases = [alias(nameA: "COMCAST", nameB: "COMCAST XFINITY")]
        XCTAssertTrue(
            MerchantDisplayName.counterpartSpellings(for: "WALMART", aliases: aliases).isEmpty
        )
        XCTAssertTrue(
            MerchantDisplayName.counterpartSpellings(for: "COMCAST", aliases: []).isEmpty
        )
        XCTAssertTrue(
            MerchantDisplayName.counterpartSpellings(for: "", aliases: aliases).isEmpty
        )
    }

    func testCounterpartSpellingsCollectsEveryPair() {
        // A merchant in two pairs yields both counterparts, in
        // pair order — the lookup tries each.
        let aliases = [
            alias(nameA: "MERCHANT", nameB: "ALPHA STORE"),
            alias(nameA: "MERCHANT", nameB: "BETA PRIME"),
        ]
        XCTAssertEqual(
            MerchantDisplayName.counterpartSpellings(for: "MERCHANT", aliases: aliases),
            ["ALPHA STORE", "BETA PRIME"]
        )
    }

    // MARK: - Scope (Dec 3, 2026 — M-P13, client half)

    private func scopedRule(pattern: String, matchType: String, display: String, scope: [String]) -> MerchantRule {
        let scopeJSON = scope.map { "\"\($0)\"" }.joined(separator: ",")
        let json = """
        {"id": "\(UUID().uuidString)", "household_id": "\(UUID().uuidString)",
         "pattern_text": "\(pattern)", "match_type": "\(matchType)",
         "display_name": "\(display)", "fixed_kind": null,
         "scope_suffixes": [\(scopeJSON)],
         "created_at": null, "source_merchant": null}
        """.data(using: .utf8)!
        return try! JSONDecoder().decode(MerchantRule.self, from: json)
    }

    func testScopedRuleSkippedOnOtherCard() {
        // A rule scoped to ··1005 never matches a ··2222 row.
        let rules = [scopedRule(pattern: "AMAZON", matchType: "exact", display: "Amazon Prime", scope: ["1005"])]
        XCTAssertEqual(
            MerchantDisplayName.displayName(for: "AMAZON", rules: rules, cardSuffix: "2222"),
            "AMAZON"
        )
        XCTAssertEqual(
            MerchantDisplayName.displayName(for: "AMAZON", rules: rules, cardSuffix: "1005"),
            "Amazon Prime"
        )
    }

    func testScopedRuleBeatsUnscopedWithinTier() {
        // Same bank name, same tier: the rule scoped to this card
        // wins over the unscoped one, so per-card icons/names hold.
        let unscoped = rule(pattern: "AMAZON", matchType: "exact", display: "Amazon")
        let scoped = scopedRule(pattern: "AMAZON", matchType: "exact", display: "Amazon Prime", scope: ["1005"])
        XCTAssertEqual(
            MerchantDisplayName.displayName(for: "AMAZON", rules: [unscoped, scoped], cardSuffix: "1005"),
            "Amazon Prime"
        )
        XCTAssertEqual(
            MerchantDisplayName.displayName(for: "AMAZON", rules: [unscoped, scoped], cardSuffix: "2222"),
            "Amazon"
        )
    }

    // Speed (Dec 15, 2026): normalized patterns are cached;
    // repeated resolution (every row, every render) must
    // return identical results, and a changed display name
    // under the same pattern must still win (the cache holds
    // normalization only, never the outcome).
    func testRepeatedResolutionStableAcrossCache() {
        let rules = [rule(pattern: "TOIREM.ORG", matchType: "includes", display: "Toirem")]
        for _ in 0..<50 {
            XCTAssertEqual(
                MerchantDisplayName.displayName(for: "TOIREM.ORG CHARITY", rules: rules),
                "Toirem")
        }
        let renamed = [rule(pattern: "TOIREM.ORG", matchType: "includes", display: "Toiremorg")]
        XCTAssertEqual(
            MerchantDisplayName.displayName(for: "TOIREM.ORG CHARITY", rules: renamed),
            "Toiremorg")
    }

    func testNoSuffixKeepsOldBehaviour() {
        // Without a row's card, scope plays no part: the first
        // tied rule wins, exactly as before.
        let unscoped = rule(pattern: "AMAZON", matchType: "exact", display: "Amazon")
        let scoped = scopedRule(pattern: "AMAZON", matchType: "exact", display: "Amazon Prime", scope: ["1005"])
        XCTAssertEqual(
            MerchantDisplayName.displayName(for: "AMAZON", rules: [unscoped, scoped]),
            "Amazon"
        )
    }
}
