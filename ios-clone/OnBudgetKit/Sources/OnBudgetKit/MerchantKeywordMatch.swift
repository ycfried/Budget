// OnBudgetKit — MerchantKeywordMatch.swift
//
// Build 53 (audit C2, Nov 21, 2026): word-boundary keyword matching
// for the merchant / bank icon maps (TransactionIconLookup).
//
// The old lookup was substring-based, first match wins — so "apple"
// (line 59 of the map) matched "APPLEBEE'S" before "applebee"
// (line 179) ever got a look, and "sonic" matched "PANASONIC",
// "ups" matched "CUPS", "bp" matched inside any word containing
// "bp". A keyword now matches only at a WORD BOUNDARY — the
// character before the match (if any) and after it (if any) must
// not be a letter or digit — and among the keywords that match,
// the LONGEST wins, so a specific entry beats its prefix. Pure
// Foundation — unit-tested in this package.

import Foundation

public enum MerchantKeywordMatch {
    /// True when `keyword` appears in `name` at a word boundary.
    /// Case-insensitive (both sides are lowercased first). A
    /// keyword that appears only inside a longer word — "sonic" in
    /// "PANASONIC", "ups" in "CUPS", "apple" in "APPLEBEE'S" —
    /// does not match.
    public static func matches(_ keyword: String, in name: String) -> Bool {
        guard !keyword.isEmpty else { return false }
        return matches(lowercasedKeyword: keyword.lowercased(), inLowercasedName: name.lowercased())
    }

    /// `matches` with both sides already lowercased (perf,
    /// Dec 14, 2026 — tab-switch freeze): `bestMatch` scans the
    /// whole icon map (~200 entries) per row render, and the old
    /// shape re-lowercased the merchant name for EVERY entry.
    /// The name is lowercased once per scan now; semantics are
    /// identical (the public entry above is this, plus the two
    /// lowercases).
    private static func matches(lowercasedKeyword key: String, inLowercasedName lower: String) -> Bool {
        guard !key.isEmpty else { return false }
        var searchFrom = lower.startIndex
        while let range = lower.range(of: key, range: searchFrom..<lower.endIndex) {
            let beforeOK: Bool
            if range.lowerBound == lower.startIndex {
                beforeOK = true
            } else {
                let before = lower[lower.index(before: range.lowerBound)]
                beforeOK = !before.isLetter && !before.isNumber
            }
            let afterOK: Bool
            if range.upperBound == lower.endIndex {
                afterOK = true
            } else {
                let after = lower[range.upperBound]
                afterOK = !after.isLetter && !after.isNumber
            }
            if beforeOK && afterOK { return true }
            searchFrom = lower.index(after: range.lowerBound)
        }
        return false
    }

    /// The value for the LONGEST keyword that matches `name` at a
    /// word boundary, or nil when none matches. The first longest
    /// wins on a tie (the map never has two same-length keywords
    /// for one name that point at different domains).
    public static func bestMatch(in name: String, from entries: [(keyword: String, value: String)]) -> String? {
        // Perf (Dec 14, 2026): lowercase the name ONCE for the
        // whole scan, and skip entries that cannot beat the
        // current best before paying for their match check. The
        // longest-wins / first-on-tie rule is unchanged: a
        // skipped entry is one the old loop would have matched
        // and then discarded on length anyway.
        let lower = name.lowercased()
        var best: (keyword: String, value: String)?
        for entry in entries {
            if let current = best, entry.keyword.count <= current.keyword.count { continue }
            guard matches(lowercasedKeyword: lowercasedKeyword(entry.keyword), inLowercasedName: lower) else { continue }
            best = entry
        }
        return best?.value
    }

    /// `keyword.lowercased()` without the allocation when the
    /// keyword is already lowercase — every curated icon-map
    /// keyword is, and the scan runs per row render (speed,
    /// Dec 15, 2026). A keyword with any uppercase letter takes
    /// the exact old path, so matching is unchanged.
    private static func lowercasedKeyword(_ keyword: String) -> String {
        keyword.rangeOfCharacter(from: .uppercaseLetters) == nil
            ? keyword
            : keyword.lowercased()
    }

    /// The entries sorted longest-keyword-first, STABLY: equal
    /// lengths keep their listed order. Sorting once (the icon
    /// maps are static) lets `bestMatch(in:sortedByLengthDescending:)`
    /// stop at the first match instead of scanning the whole map
    /// per row (speed, Dec 15, 2026).
    public static func sortedByLengthDescending(
        _ entries: [(keyword: String, value: String)]
    ) -> [(keyword: String, value: String)] {
        entries.enumerated()
            .sorted { lhs, rhs in
                if lhs.element.keyword.count != rhs.element.keyword.count {
                    return lhs.element.keyword.count > rhs.element.keyword.count
                }
                return lhs.offset < rhs.offset
            }
            .map(\.element)
    }

    /// `bestMatch` over entries pre-sorted by
    /// `sortedByLengthDescending`: the FIRST match is the
    /// longest, and among equal lengths the first listed — the
    /// exact outcome `bestMatch(in:from:)` returns for the same
    /// entries in listed order (pinned by tests). Callers must
    /// pass the sorted form; passing listed order would return
    /// the first match, not the longest.
    public static func bestMatch(
        in name: String,
        sortedByLengthDescending entries: [(keyword: String, value: String)]
    ) -> String? {
        let lower = name.lowercased()
        for entry in entries {
            if matches(lowercasedKeyword: lowercasedKeyword(entry.keyword), inLowercasedName: lower) {
                return entry.value
            }
        }
        return nil
    }
}
