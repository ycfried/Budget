import Foundation

/// Spending progress math (build 46, Nov 18, 2026): the fraction of
/// the weekly capacity already spent, for the Home hero's progress
/// circle (and anywhere else a spent-vs-capacity ring or bar is
/// drawn). One place, so the hero and the widget can never drift
/// apart again.
///
/// Semantics (the hero's, kept exactly): over budget the fraction
/// is 1 — a full ring; a zero or negative capacity with no charges
/// is 0, never a divide-by-zero and never a negative arc.
public enum SpendingProgress {
    /// True when the charges exceed the capacity — the over-budget
    /// state (full ring, red fill, "Over budget" line).
    public static func isOverBudget(chargesCents: Int, capacityCents: Int) -> Bool {
        chargesCents > capacityCents
    }

    /// Spent fraction in 0...1, capped at 1 when over budget.
    public static func fraction(chargesCents: Int, capacityCents: Int) -> Double {
        if chargesCents > capacityCents { return 1 }
        guard capacityCents > 0 else { return 0 }
        return Double(chargesCents) / Double(capacityCents)
    }

    /// Tzedaka share given (owner, Dec 14, 2026): given / (given +
    /// available) — the two figures the Home card shows, so the ring
    /// reconciles on sight. NOT given/committed: committed also
    /// contains pending gifts and credits the card does not show,
    /// which read as 91% given beside a negative Available.
    /// Uncapped: over-given (available < 0) exceeds 1 and the label
    /// shows e.g. 133% given; callers clamp only the drawn arc.
    /// Nothing owed and nothing given reads 0; given with no net
    /// obligation left reads 1 (never divide by zero / negative).
    public static func charityGivenFraction(givenCents: Int, availableCents: Int) -> Double {
        let owed = givenCents + availableCents
        guard owed > 0 else { return givenCents > 0 ? 1 : 0 }
        return max(0, Double(givenCents) / Double(owed))
    }

    /// Remaining share of the ORIGINAL weekly allowance for the
    /// Home hero's progress circle (owner, Dec 7, 2026 — the ring
    /// shows how much is LEFT, not how much was spent; denominator
    /// corrected Dec 15, 2026): available / the week's effective
    /// base allowance. Added allowance, set-aside, and debt payment
    /// move the available figure but never the denominator, so
    /// $315.46 available on a $400 allowance reads 79% left, not
    /// 97% of the $325 pool after set-aside. A temporary override
    /// IS that week's allowance, so callers pass it as the base.
    /// Uncapped both ways, like the Tzedaka percent: money added
    /// back can read over 100% left, and negative available reads
    /// a negative percent (rendered red; callers clamp only the
    /// drawn arc). A zero/negative base reads 0 — no allowance set
    /// yet, never a divide-by-zero.
    public static func remainingFraction(availableCents: Int, allowanceBaseCents: Int) -> Double {
        guard allowanceBaseCents > 0 else { return 0 }
        return Double(availableCents) / Double(allowanceBaseCents)
    }
}
