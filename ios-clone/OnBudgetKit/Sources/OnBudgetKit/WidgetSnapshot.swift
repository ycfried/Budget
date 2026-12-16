// OnBudgetKit — WidgetSnapshot.swift
//
// Home-screen widget data (native build 17, owner-approved Nov 12, 2026):
// the two numbers the widget shows, written by the app into the shared
// App Groups container and read by the widget extension. The widget
// NEVER signs in to Supabase itself — it only ever reads this snapshot.
//
// Sources of truth (same numbers the Home screen shows):
//   - availableCents = WeekResult.availableCents from the compute-week
//     Edge Function — what's left to spend this week (may be negative).
//   - charityRemainingCents = CharitySummary.remainingCents
//     (committed − given − pending — pending gifts come off what
//     is owed immediately, owner Nov 22, 2026, build 60).
//   - spentCents = WeekResult.chargesCents — what's been spent this
//     week (large / extra-large widget donut, build 28; the spent
//     line it fed in build 26 is gone).
//   - charityGivenCents / charityCommittedCents (build 35) — the
//     charity green bar on every size: given / committed, the share
//     of the charity obligation fulfilled. Optional so snapshots
//     written before build 35 still decode; a missing figure reads
//     as a modest fixed accent fill, never an invented number.
// The app writes the snapshot at the end of HomeViewModel.refresh() when BOTH loads
// succeeded — and rewrites it from `writeWidgetSnapshotIfLoaded` whenever Home appears
// with data already loaded (Dec 6, 2026 — widget hardening) — and deletes it on
// sign-out, so the widget can never show another user's numbers. A failed load writes
// nothing: the previous snapshot stays and goes stale instead.
//
// Freshness: a snapshot is stale 1 hour after it was computed, or when
// its computedAt is in the future (clock skew). The widget shows the
// update time ("As of 6:15PM", bottom-right, build 42) with an amber
// freshness dot when stale — it NEVER presents a stale number as if
// it were live.
//
// Pure Foundation — no SwiftUI, no WidgetKit, no network — so the
// widget extension (APPLICATION_EXTENSION_API_ONLY) can link this
// module and the package tests can cover the encode/decode + staleness
// rules. Group id is a plain constant (single source of truth for the
// app target, the widget target, and both entitlements files).

import Foundation

/// The two widget numbers, as the Home screen shows them.
/// No session, household identifiers, merchant, or bank fields.
/// `spentCents` (build 26) feeds the large / extra-large donut;
/// optional so snapshots written before build 26 still decode.
public struct WidgetSnapshot: Codable, Equatable, Sendable {
    public let weekStart: String
    public let availableCents: Int
    public let charityRemainingCents: Int
    public let spentCents: Int?
    /// The week's ORIGINAL allowance (effective base; a temp
    /// override is that week's allowance) — the Spending percent
    /// denominator (owner, Dec 15, 2026). Optional so snapshots
    /// written before this field still decode; nil falls back to
    /// the old spent+available pool until the next refresh.
    public let allowanceBaseCents: Int?
    public let charityGivenCents: Int?
    public let charityCommittedCents: Int?
    /// Custom fund names (build 37 — fund rename, owner Nov 16,
    /// 2026): the household's `fund_names` map (fund key → custom
    /// name as typed), so the widget shows a renamed fund's name
    /// too. Optional so snapshots written before build 37 still
    /// decode; a missing map means the default names.
    public let fundNames: [String: String]?
    public let computedAt: Date

    public init(
        weekStart: String,
        availableCents: Int,
        charityRemainingCents: Int,
        spentCents: Int? = nil,
        allowanceBaseCents: Int? = nil,
        charityGivenCents: Int? = nil,
        charityCommittedCents: Int? = nil,
        fundNames: [String: String]? = nil,
        computedAt: Date
    ) {
        self.weekStart = weekStart
        self.availableCents = availableCents
        self.charityRemainingCents = charityRemainingCents
        self.spentCents = spentCents
        self.allowanceBaseCents = allowanceBaseCents
        self.charityGivenCents = charityGivenCents
        self.charityCommittedCents = charityCommittedCents
        self.fundNames = fundNames
        self.computedAt = computedAt
    }

    /// The charity fund's display name (build 37 — fund rename):
    /// the custom name when stored, else "Charity". The custom name
    /// is shown exactly as typed. (The "available" label needs
    /// no fund name — it never says "Spending" — so only the
    /// charity label reads from the map.)
    public var charityDisplayName: String {
        if let custom = fundNames?["charity"]?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }
        return "Charity"
    }

    /// The widget's charity figure label (build 64, owner
    /// Nov 23, 2026 — F-37): "Available" — plain words, matching
    /// the Tzedaka Available the figure shows. Was "<Name> left"
    /// ("Charity left" by default, the custom name when renamed);
    /// the owner asked for "Available" instead of "Tzedaka left".
    /// (The Spending half's label matches — also "Available",
    /// build 64 — so the two halves read the same word in the
    /// same case.)
    public var charityLeftLabel: String {
        "Available"
    }

    /// A copy of this snapshot with new fund names (build 40, Nov 16,
    /// 2026): when a fund is renamed, the app updates just the names
    /// in the stored snapshot — the numbers are unchanged by a rename
    /// — so the widget shows the new name on its next timeline
    /// reload without waiting for a Home refresh.
    public func withFundNames(_ names: [String: String]) -> WidgetSnapshot {
        WidgetSnapshot(
            weekStart: weekStart,
            availableCents: availableCents,
            charityRemainingCents: charityRemainingCents,
            spentCents: spentCents,
            allowanceBaseCents: allowanceBaseCents,
            charityGivenCents: charityGivenCents,
            charityCommittedCents: charityCommittedCents,
            fundNames: names,
            computedAt: computedAt
        )
    }

    /// Stale 1 hour after computation, or when computedAt is in the
    /// future. The widget labels stale snapshots; it never hides the
    /// staleness.
    public func isStale(at date: Date) -> Bool {
        date.timeIntervalSince(computedAt) > 3600 || computedAt > date
    }

    /// Remaining share of the ORIGINAL weekly allowance (owner,
    /// Dec 15, 2026) — available / allowanceBaseCents, uncapped
    /// like the Home ring. Nil when the snapshot predates the
    /// base field or carries no usable base.
    public var remainingFraction: Double? {
        guard let base = allowanceBaseCents, base > 0 else { return nil }
        return SpendingProgress.remainingFraction(availableCents: availableCents, allowanceBaseCents: base)
    }

    /// Used share for the donut/bars: the complement of
    /// remainingFraction (set-aside/debt money is not available,
    /// so it counts as used — $315.46 of $400 left = 79% left,
    /// 21% used), clamped 0...1 for drawing. Nil when the
    /// snapshot carries no spent figure (pre-build-26). Snapshots
    /// without a base fall back to the old spent/(spent+available)
    /// pool until the next refresh rewrites them. Over budget
    /// reads fully used (1.0), ring full red.
    public var spentFraction: Double? {
        guard let spent = spentCents else { return nil }
        if let remaining = remainingFraction {
            return min(1.0, max(0.0, 1.0 - remaining))
        }
        if availableCents < 0 { return 1.0 }
        let allowance = spent + availableCents
        guard allowance > 0 else { return 0.0 }
        return min(1.0, max(0.0, Double(spent) / Double(allowance)))
    }

    /// Share given (build 35; formula owner, Dec 14, 2026):
    /// given / (given + available), uncapped so over-given exceeds
    /// 1 — same math as the Home ring (SpendingProgress), so card
    /// and widget reconcile with the figures beside them. Nil when
    /// the snapshot carries no given figure (pre-build-35) or
    /// nothing is owed or given. The widget shows an EMPTY track
    /// then — no fill is ever faked. Callers clamp the drawn arc.
    public var charityGivenFraction: Double? {
        guard let given = charityGivenCents else { return nil }
        if given == 0 && charityRemainingCents <= 0 { return nil }
        return SpendingProgress.charityGivenFraction(givenCents: given, availableCents: charityRemainingCents)
    }
}

/// Read/write of the snapshot in the shared App Groups container.
/// `defaults` is injectable so tests can use a throwaway suite instead
/// of the real group container; production callers omit it.
public enum WidgetSnapshotStore {
    public static let groupID = "group.com.onbudget.ios"
    public static let key = "widgetSnapshot"
    /// The household the widget syncs for (build 40, Nov 16, 2026 —
    /// widget sync): the widget extension needs the household id to
    /// call compute-week + the charity summary. Written by the app
    /// alongside the snapshot (the id is stable — it only changes
    /// on household switch / sign-out, both of which rewrite it).
    /// The snapshot itself carries no household identifier; this is
    /// a separate App Group key the widget extension reads.
    public static let householdIdKey = "widgetHouseholdId"

    public static func write(_ snapshot: WidgetSnapshot, to defaults: UserDefaults? = nil) {
        let store = defaults ?? UserDefaults(suiteName: groupID)
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        store?.set(data, forKey: key)
    }

    /// Build + write the snapshot from already-loaded Home data (Dec 6, 2026 — widget
    /// hardening): the same figures the hero and Charity cards show — available from
    /// `WeekResult.availableCents`, spent from `chargesCents`, charity remaining/given/
    /// committed from the charity summary, custom fund names riding along (build 37).
    /// This is the write half of `HomeViewModel.writeWidgetSnapshotIfLoaded` — kept here
    /// (pure Foundation, no app state) so the kit suite can prove the write against a
    /// throwaway UserDefaults suite. Returns the snapshot written.
    @discardableResult
    public static func writeLoadedSnapshot(
        week: WeekResult, charity: CharitySummary,
        fundNames: [String: String]?, to defaults: UserDefaults? = nil
    ) -> WidgetSnapshot {
        let snapshot = WidgetSnapshot(
            weekStart: week.weekStart,
            availableCents: week.availableCents,
            charityRemainingCents: charity.remainingCents,
            spentCents: week.chargesCents,
            allowanceBaseCents: week.effectiveBaseCents(baseAllowanceCents: nil),
            charityGivenCents: charity.givenCents,
            charityCommittedCents: charity.committedCents,
            // Build 37 (fund rename): the household's custom fund names ride along, so the
            // widget shows a renamed fund's name too.
            fundNames: fundNames,
            computedAt: Date())
        write(snapshot, to: defaults)
        return snapshot
    }

    public static func writeHouseholdId(_ id: UUID, to defaults: UserDefaults? = nil) {
        let store = defaults ?? UserDefaults(suiteName: groupID)
        store?.set(id.uuidString, forKey: householdIdKey)
    }

    public static func readHouseholdId(from defaults: UserDefaults? = nil) -> UUID? {
        let store = defaults ?? UserDefaults(suiteName: groupID)
        guard let string = store?.string(forKey: householdIdKey) else { return nil }
        return UUID(uuidString: string)
    }

    /// The app's Appearance choice (owner, Dec 7, 2026 — widget
    /// dark mode): the widget extension cannot read the app's
    /// standard UserDefaults, so the app mirrors its Light / Dark /
    /// System setting into the shared container under this key —
    /// the same key string as AppearanceStore.key in the app
    /// target ("hb-appearance"), so the two can never drift apart
    /// by typo. The widget reads it here and applies it with
    /// `.preferredColorScheme`, so the widget mirrors whatever the
    /// app is — Dark in the app means Dark on the widget, even
    /// when the device itself is Light. Absent (nothing stored
    /// yet) means System — the widget follows the device.
    public static let appearanceKey = "hb-appearance"

    public static func writeAppearance(_ rawValue: String, to defaults: UserDefaults? = nil) {
        let store = defaults ?? UserDefaults(suiteName: groupID)
        store?.set(rawValue, forKey: appearanceKey)
    }

    public static func readAppearance(from defaults: UserDefaults? = nil) -> String? {
        let store = defaults ?? UserDefaults(suiteName: groupID)
        return store?.string(forKey: appearanceKey)
    }

    public static func read(from defaults: UserDefaults? = nil) -> WidgetSnapshot? {
        let store = defaults ?? UserDefaults(suiteName: groupID)
        guard let data = store?.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(WidgetSnapshot.self, from: data)
    }

    public static func delete(from defaults: UserDefaults? = nil) {
        let store = defaults ?? UserDefaults(suiteName: groupID)
        store?.removeObject(forKey: key)
    }
}

/// Widget sync feedback state (build 42, owner Nov 17, 2026).
///
/// WidgetKit renders widget views statically: a Button(intent:) has
/// no pressed-state binding and no @State that survives a tap, so
/// the button itself cannot animate mid-flight. The feedback is
/// therefore driven through the App Group: RefreshWidgetIntent
/// writes .syncing before it fetches (and reloads the timeline so
/// the button flips to a spinner), then writes .succeeded or
/// .failed when the fetch lands (and reloads again, so the button
/// flips to a checkmark — or a red refresh icon on failure). The
/// view reads this state live at render time. The success mark is
/// transient (15 seconds); the failure mark PERSISTS until the next
/// sync writes a new state (build 51, owner Nov 20, 2026) — the
/// old 15-second expiry made a failed tap look like nothing
/// happened, so the owner read it as "no button / no way to
/// refresh". A fresh snapshot written by the app (Home refresh)
/// clears the stored state. The Provider adds a short timeline
/// entry 20 seconds out while a transient state is live, so
/// WidgetKit re-renders and the success mark clears promptly
/// instead of lingering until the next hourly entry. The snapshot
/// itself is untouched — this is a separate App Group key, and a
/// failed sync leaves the last snapshot (and its numbers) in place.
public enum WidgetSyncState: String, Equatable, Sendable {
    case idle
    case syncing
    case succeeded
    case failed
}

public enum WidgetSyncStateStore {
    public static let key = "widgetSyncState"
    public static let dateKey = "widgetSyncStateAt"
    /// How long the success mark stays on the button. The failure
    /// mark has no window — it stays until the next sync writes a
    /// new state (see `isMarkVisible`).
    public static let transientWindow: TimeInterval = 15
    /// The short timeline entry the Provider adds while a transient
    /// state is live, so the mark clears promptly.
    public static let clearAfter: TimeInterval = 20

    /// Whether getTimeline should add a short entry so WidgetKit
    /// re-renders promptly while this sync state is live (build 54).
    /// .syncing and a still-visible .succeeded mark get one (the
    /// success mark clears ~15s after it lands, and the short entry
    /// is the prompt re-render that clears it). .failed gets one
    /// too (build 54 — the red failure mark must actually appear,
    /// so a failed tap gets the same prompt re-render as a success;
    /// the mark itself PERSISTS until the next sync, unlike the
    /// transient success mark — the entry only forces the render,
    /// it does not clear anything). .idle gets none.
    public static func needsShortTimelineEntry(state: WidgetSyncState, at date: Date?, now: Date = Date()) -> Bool {
        switch state {
        case .syncing:
            return true
        case .succeeded:
            guard let date else { return false }
            return now.timeIntervalSince(date) < clearAfter
        case .failed:
            return true
        case .idle:
            return false
        }
    }

    /// Whether the button mark for the stored (state, date) is
    /// still visible at `now`. Success is transient (15 seconds);
    /// failure persists until the next sync writes a new state
    /// (build 51) — a failed tap must stay legible instead of
    /// expiring into the plain icon. Syncing shows until the intent
    /// writes its landed state.
    public static func isMarkVisible(state: WidgetSyncState, at date: Date?, now: Date = Date()) -> Bool {
        switch state {
        case .idle: return false
        case .syncing: return true
        case .succeeded:
            guard let date else { return false }
            return now.timeIntervalSince(date) < transientWindow
        case .failed: return true
        }
    }

    public static func write(_ state: WidgetSyncState, at date: Date = Date(), to defaults: UserDefaults? = nil) {
        let store = defaults ?? UserDefaults(suiteName: WidgetSnapshotStore.groupID)
        store?.set(state.rawValue, forKey: key)
        store?.set(date.timeIntervalSinceReferenceDate, forKey: dateKey)
    }

    public static func read(from defaults: UserDefaults? = nil) -> (state: WidgetSyncState, date: Date?) {
        let store = defaults ?? UserDefaults(suiteName: WidgetSnapshotStore.groupID)
        guard let raw = store?.string(forKey: key),
              let state = WidgetSyncState(rawValue: raw) else {
            return (.idle, nil)
        }
        let date: Date?
        if let number = store?.object(forKey: dateKey) as? NSNumber {
            date = Date(timeIntervalSinceReferenceDate: number.doubleValue)
        } else {
            date = nil
        }
        return (state, date)
    }

    public static func clear(from defaults: UserDefaults? = nil) {
        let store = defaults ?? UserDefaults(suiteName: WidgetSnapshotStore.groupID)
        store?.removeObject(forKey: key)
        store?.removeObject(forKey: dateKey)
    }
}

/// Widget timeline shape (build 36 — the build-35 15-minute backstop
/// was the bug, not the fix).
///
/// Build 35 returned a SINGLE timeline entry with policy
/// `.after(now + 15 min)`: the timeline expired 4×/hour, and every
/// expiry left a window in which WidgetKit had no valid entry and
/// rendered the placeholder — grey skeleton bars — until it got
/// around to calling `getTimeline` again. On an idle / throttled
/// device that window stretched indefinitely, so the widget got
/// stuck on grey bars overnight (owner, Nov 16, 2026: small + one
/// medium stuck on placeholder while another medium showed real
/// numbers).
///
/// The fix: a timeline of HOURLY entries spanning the next 24 hours,
/// each carrying the current snapshot, with policy `.after(last
/// entry date)`. There is always a valid entry, so WidgetKit never
/// falls back to the placeholder once a snapshot exists — a stale
/// snapshot keeps showing its last-known numbers with the amber dot
/// + "As of …" footer instead of grey bars. The entry dates
/// MUST advance hourly (a single far-future entry, or a `.never`
/// policy, would break staleness: the view computes `isStale(at:
/// entry.date)`, so a frozen entry date would never go stale).
/// Freshness still comes from the app: it calls
/// `reloadAllTimelines()` on launch, on every foreground, and on
/// every Home refresh, which re-reads the snapshot and rebuilds
/// this timeline.
///
/// Dec 7, 2026 — widget doesn't auto-update: the span is now 6
/// hourly entries (~5 hours, was 24 / next day). The timeline
/// expiry is what drives the provider's stale self-heal (a rebuild
/// finding a stale snapshot fetches fresh numbers) — with a 24h
/// span the widget could sit on a day-old snapshot (owner, Dec 7,
/// 2026: his wife's widget showed "Updated 25h ago") because
/// nothing rebuilt the timeline. A 6h span still always has a
/// valid entry, so the build-35 placeholder-stuck failure cannot
/// recur; it just rebuilds — and self-heals when stale — several
/// times a day instead of once. A 5-minute auto-update is not
/// feasible (WidgetKit budgets reloads; see the Dec 7 Monday
/// note) — ~5 hours is the closest reliable cadence the timeline
/// itself can drive, on top of app opens, the background task,
/// and the sync button.
///
/// Pure Foundation, so the package tests cover it; the Provider in
/// the widget target (no test target of its own) just maps these
/// entries onto `WidgetEntry`.
public struct WidgetTimelineEntry: Sendable {
    public let date: Date
    public let snapshot: WidgetSnapshot?

    public init(date: Date, snapshot: WidgetSnapshot?) {
        self.date = date
        self.snapshot = snapshot
    }
}

public enum WidgetTimeline {
    /// One entry per hour — 6 entries cover ~5 hours.
    public static let entryCount = 6
    /// Entries are one hour apart, matching the snapshot's 1-hour
    /// staleness rule: the amber dot flips at the first hourly
    /// boundary after the snapshot goes stale.
    public static let entryInterval: TimeInterval = 3600
    /// Dec 14, 2026 — widget auto-update: ask WidgetKit for a new
    /// timeline every hour, NOT at the last entry (+5h). The policy
    /// date and the entry span are independent: entries still cover
    /// ~5 hours, so if iOS throttles the hourly rebuild there is
    /// always a valid entry (no build-35 placeholder window), but
    /// when iOS honours it the stale self-heal runs hourly instead
    /// of every ~5 hours. 24 policy rebuilds/day is inside
    /// WidgetKit's ~40-70/day budget for a viewed widget, and the
    /// fetch gate below coalesces the actual network work.
    public static let reloadInterval: TimeInterval = 3600
    /// Fetch when the snapshot is older than this (45 min), so the
    /// hourly rebuild actually refreshes instead of finding a
    /// 59-minute-old snapshot "fresh enough" and waiting another
    /// hour. The DISPLAY staleness rule (amber dot) stays 1 hour.
    public static let fetchAgeThreshold: TimeInterval = 2700
    /// Minimum spacing between self-heal fetch ATTEMPTS (15 min),
    /// across every widget instance and process: several widgets
    /// rebuilding together, or a failing fetch, must not burst
    /// network calls or rotate the shared refresh token repeatedly
    /// (the build-149 reload-loop regression guard, applied to
    /// fetches). A user sync tap bypasses this gate.
    public static let minFetchAttemptInterval: TimeInterval = 900

    /// The 6 hourly entry dates starting at `start` (inclusive):
    /// `start`, `start + 1h`, …, `start + 5h`.
    public static func entryDates(from start: Date) -> [Date] {
        (0..<entryCount).map { start.addingTimeInterval(TimeInterval($0) * entryInterval) }
    }

    /// The 6 hourly entries starting at `start`, each carrying the
    /// same snapshot (read once by the caller). A nil snapshot means
    /// the widget has never loaded one — the view then shows its
    /// "Open the app" empty state, never sample data.
    public static func entries(from start: Date, snapshot: WidgetSnapshot?) -> [WidgetTimelineEntry] {
        entryDates(from: start).map { WidgetTimelineEntry(date: $0, snapshot: snapshot) }
    }

    /// The reload-after date for a timeline starting at `start`:
    /// one reload interval out (hourly), while the entries still
    /// span ~5 hours as throttle cover. See reloadInterval.
    public static func reloadAfterDate(from start: Date) -> Date {
        start.addingTimeInterval(reloadInterval)
    }

    /// Whether a timeline rebuild should fetch fresh numbers in the
    /// background (Dec 7, 2026 — widget doesn't auto-update).
    /// Fetch when there is no snapshot, or when the stored snapshot
    /// is stale (>1h old, the same rule the view uses for the amber
    /// dot). A fresh snapshot fetches nothing, so a healthy widget
    /// never pays for a network call on a rebuild. The provider
    /// calls this on every getTimeline / getSnapshot; the fetch
    /// itself (refreshSnapshot) and the landed-guard reload live
    /// in the provider, which has no test target of its own — this
    /// decision is the part the package tests pin.
    public static func shouldFetchFreshSnapshot(stored: WidgetSnapshot?, at date: Date = Date()) -> Bool {
        guard let stored else { return true }
        let age = date.timeIntervalSince(stored.computedAt)
        return age > fetchAgeThreshold || stored.computedAt > date
    }

    /// Whether a self-heal fetch may START now: the snapshot needs
    /// one AND the last attempt (any widget, any process — the
    /// attempt stamp lives in the App Group) was at least
    /// minFetchAttemptInterval ago. This is the coalescing /
    /// backoff gate that keeps hourly policy rebuilds, multiple
    /// widget instances, and a failing network from turning into
    /// a fetch burst or a reload loop.
    public static func shouldAttemptFetch(
        stored: WidgetSnapshot?,
        lastAttempt: Date?,
        at date: Date = Date()
    ) -> Bool {
        guard shouldFetchFreshSnapshot(stored: stored, at: date) else { return false }
        guard let lastAttempt else { return true }
        return date.timeIntervalSince(lastAttempt) >= minFetchAttemptInterval
    }
}

/// Last self-heal fetch attempt, in the App Group so every widget
/// instance and the app share one gate (Dec 14, 2026 — widget
/// auto-update). `defaults` injectable for tests.
public enum WidgetFetchAttemptStore {
    public static let key = "widgetLastFetchAttempt"

    public static func read(from defaults: UserDefaults? = nil) -> Date? {
        let store = defaults ?? UserDefaults(suiteName: WidgetSnapshotStore.groupID)
        guard let number = store?.object(forKey: key) as? NSNumber else { return nil }
        return Date(timeIntervalSinceReferenceDate: number.doubleValue)
    }

    public static func write(_ date: Date = Date(), to defaults: UserDefaults? = nil) {
        let store = defaults ?? UserDefaults(suiteName: WidgetSnapshotStore.groupID)
        store?.set(date.timeIntervalSinceReferenceDate, forKey: key)
    }
}
