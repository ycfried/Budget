import Foundation

/// First-keystroke wipe for $ fields (owner, Dec 2, 2026): typing
/// into a pre-filled amount replaces it instead of appending —
/// typing 292 into "$292.00" leaves $292.00, never $0.00292.
/// Pure logic, so the kit tests pin it; `DollarTextField` (app)
/// owns the state machine below and feeds it each text change.
public enum FirstKeystrokeWipe {
    /// The characters the user just typed, when the edit was an
    /// insertion into the pre-focus text — or nil when it was not
    /// (a deletion, a same-length replacement, or a programmatic
    /// set), in which case the field keeps `current` as-is.
    ///
    /// An edit counts as a typed insertion only when the pre-focus
    /// text survives inside the new text, in order — the
    /// characters around it are what was typed. A programmatic
    /// replacement (e.g. "292.00" -> "300.00") fails this: the old
    /// text is not a subsequence of the new one, so it is left
    /// alone. A select-all retype ("292.00" -> "5") is already the
    /// replacement, so it is left alone too.
    public static func typedPortion(previous: String, current: String) -> String? {
        guard current.count > previous.count else { return nil }
        var prevIndex = previous.startIndex
        var typed: [Character] = []
        for ch in current {
            if prevIndex < previous.endIndex, ch == previous[prevIndex] {
                prevIndex = previous.index(after: prevIndex)
            } else {
                typed.append(ch)
            }
        }
        guard prevIndex == previous.endIndex else { return nil }
        return String(typed)
    }
}

/// The wipe's state machine, owned by one $ field instance.
///
/// The wipe is armed on focus with the pre-focus text — but only
/// while the user has never typed into this field: once they have,
/// leaving and coming back to the field and typing appends
/// normally instead of wiping what they just typed. (Without
/// this, typing "2", tapping away, tapping back and typing "9"
/// would wipe the "2" and leave "9".)
public struct AmountFieldWipeState {
    private var armedText: String?
    private var hasUserEdited = false

    public init() {}

    /// Call when the field gains focus.
    public mutating func focusGained(currentText: String) {
        if !hasUserEdited { armedText = currentText }
    }

    /// Call on every text change while focused. Returns the text
    /// the field should hold (the typed characters, when the first
    /// keystroke replaces the pre-focus content), or nil when the
    /// field should keep the new text as-is.
    public mutating func textChanged(to newText: String) -> String? {
        hasUserEdited = true
        guard let armed = armedText else { return nil }
        armedText = nil
        return FirstKeystrokeWipe.typedPortion(previous: armed, current: newText)
    }
}
