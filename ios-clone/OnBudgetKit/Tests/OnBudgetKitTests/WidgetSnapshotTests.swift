// OnBudgetKitTests — WidgetSnapshotTests.swift
//
// Widget snapshot (build 17): encode/decode round-trip, the 1-hour
// staleness rule, and the shared-container store. No network; the
// store tests use a throwaway UserDefaults suite, never the real
// App Groups container.

import Foundation
import XCTest
@testable import OnBudgetKit

final class WidgetSnapshotTests: XCTestCase {
    private var testDefaults: UserDefaults!

    override func setUp() {
        super.setUp()
        testDefaults = UserDefaults(suiteName: "com.onbudget.ios.widget-snapshot-tests")
        testDefaults.removeObject(forKey: WidgetSnapshotStore.key)
    }

    override func tearDown() {
        testDefaults.removeObject(forKey: WidgetSnapshotStore.key)
        testDefaults = nil
        super.tearDown()
    }

    func testSnapshotRoundTripsThroughJSON() throws {
        let snapshot = WidgetSnapshot(
            weekStart: "2026-11-08",
            availableCents: 12345,
            charityRemainingCents: -250,
            computedAt: Date(timeIntervalSince1970: 1_763_000_000)
        )
        let data = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(WidgetSnapshot.self, from: data)
        XCTAssertEqual(decoded, snapshot)
    }

    func testSnapshotIsNotStaleWithinAnHour() {
        let now = Date()
        let snapshot = WidgetSnapshot(
            weekStart: "2026-11-08",
            availableCents: 100,
            charityRemainingCents: 200,
            computedAt: now.addingTimeInterval(-3599)
        )
        XCTAssertFalse(snapshot.isStale(at: now))
    }

    func testSnapshotIsStaleAfterAnHour() {
        let now = Date()
        let snapshot = WidgetSnapshot(
            weekStart: "2026-11-08",
            availableCents: 100,
            charityRemainingCents: 200,
            computedAt: now.addingTimeInterval(-3601)
        )
        XCTAssertTrue(snapshot.isStale(at: now))
    }

    func testSnapshotFromTheFutureIsStale() {
        let now = Date()
        let snapshot = WidgetSnapshot(
            weekStart: "2026-11-08",
            availableCents: 100,
            charityRemainingCents: 200,
            computedAt: now.addingTimeInterval(60)
        )
        XCTAssertTrue(snapshot.isStale(at: now))
    }

    func testStoreWriteReadDelete() {
        XCTAssertNil(WidgetSnapshotStore.read(from: testDefaults))
        let snapshot = WidgetSnapshot(
            weekStart: "2026-11-08",
            availableCents: 12345,
            charityRemainingCents: 6789,
            computedAt: Date()
        )
        WidgetSnapshotStore.write(snapshot, to: testDefaults)
        XCTAssertEqual(WidgetSnapshotStore.read(from: testDefaults), snapshot)
        WidgetSnapshotStore.delete(from: testDefaults)
        XCTAssertNil(WidgetSnapshotStore.read(from: testDefaults))
    }

    func testStoreOverwritesStaleSnapshot() {
        let old = WidgetSnapshot(
            weekStart: "2026-11-01",
            availableCents: 1,
            charityRemainingCents: 2,
            computedAt: Date(timeIntervalSince1970: 0)
        )
        WidgetSnapshotStore.write(old, to: testDefaults)
        let fresh = WidgetSnapshot(
            weekStart: "2026-11-08",
            availableCents: 9999,
            charityRemainingCents: 8888,
            computedAt: Date()
        )
        WidgetSnapshotStore.write(fresh, to: testDefaults)
        XCTAssertEqual(WidgetSnapshotStore.read(from: testDefaults), fresh)
    }

    // MARK: - Appearance mirror (owner, Dec 7, 2026 — widget dark mode)

    func testAppearanceReadIsNilBeforeAnyWrite() {
        XCTAssertNil(WidgetSnapshotStore.readAppearance(from: testDefaults))
    }

    func testAppearanceRoundTripsThroughStore() {
        WidgetSnapshotStore.writeAppearance("dark", to: testDefaults)
        XCTAssertEqual(WidgetSnapshotStore.readAppearance(from: testDefaults), "dark")
        WidgetSnapshotStore.writeAppearance("light", to: testDefaults)
        XCTAssertEqual(WidgetSnapshotStore.readAppearance(from: testDefaults), "light")
        WidgetSnapshotStore.writeAppearance("system", to: testDefaults)
        XCTAssertEqual(WidgetSnapshotStore.readAppearance(from: testDefaults), "system")
    }

    func testAppearanceKeyMatchesAppSettingKey() {
        // The widget and the app must agree on the key by
        // construction, not by two copies of a string drifting
        // apart: the store key IS the app's AppearanceStore key.
        XCTAssertEqual(WidgetSnapshotStore.appearanceKey, "hb-appearance")
    }

    // MARK: - Donut (build 28)

    private func snapshot(spent: Int?, available: Int) -> WidgetSnapshot {
        WidgetSnapshot(
            weekStart: "2026-11-08",
            availableCents: available,
            charityRemainingCents: 0,
            spentCents: spent,
            computedAt: Date()
        )
    }

    func testSpentFractionIsSpentOverAllowance() {
        XCTAssertEqual(snapshot(spent: 10000, available: 30000).spentFraction, 0.25)
    }

    func testSpentFractionIsNilWithoutSpentFigure() {
        XCTAssertNil(snapshot(spent: nil, available: 30000).spentFraction)
    }

    func testSpentFractionOverBudgetIsFull() {
        XCTAssertEqual(snapshot(spent: 50000, available: -10000).spentFraction, 1.0)
    }

    func testSpentFractionZeroSpentIsZero() {
        XCTAssertEqual(snapshot(spent: 0, available: 40000).spentFraction, 0.0)
    }

    func testSpentFractionZeroAllowanceIsZero() {
        XCTAssertEqual(snapshot(spent: 0, available: 0).spentFraction, 0.0)
    }

    // Owner, Dec 15, 2026: widget percent divides by the ORIGINAL
    // allowance like Home — $315.46 of $400 = 79% left, so the
    // used donut/bar reads the 21% complement, not 3% of the pool.
    func testWidgetPercentUsesOriginalAllowance() {
        let snap = WidgetSnapshot(
            weekStart: "2026-12-13", availableCents: 31546,
            charityRemainingCents: -43527, spentCents: 954,
            allowanceBaseCents: 40000, computedAt: Date())
        XCTAssertEqual(Int(((snap.remainingFraction ?? 0) * 100).rounded()), 79)
        XCTAssertEqual(Int(((snap.spentFraction ?? 0) * 100).rounded()), 21)
        // Negative available: remaining goes negative, used clamps full.
        let over = WidgetSnapshot(
            weekStart: "2026-12-13", availableCents: -4000,
            charityRemainingCents: 0, spentCents: 44000,
            allowanceBaseCents: 40000, computedAt: Date())
        XCTAssertEqual(over.remainingFraction, -0.1)
        XCTAssertEqual(over.spentFraction, 1.0)
    }

    func testPlaceholderSnapshotSpentFractionIsSeventyPercent() {
        // The placeholder entry the widget shows before any timeline
        // arrives (OnBudgetWidget.Provider.placeholder): available
        // 17307, charity 4200, spent 40349 — the donut reads 70%.
        // Pins the sample data the owner saw on his iPad, so a
        // placeholder change is a deliberate edit, not drift.
        let placeholder = WidgetSnapshot(
            weekStart: "2026-11-08",
            availableCents: 17307,
            charityRemainingCents: 4200,
            spentCents: 40349,
            computedAt: Date()
        )
        XCTAssertEqual(placeholder.spentFraction ?? -1, 40349.0 / 57656.0, accuracy: 0.001)
    }

    // MARK: - Charity bar (build 35)

    private func charitySnapshot(given: Int?, committed: Int?) -> WidgetSnapshot {
        WidgetSnapshot(
            weekStart: "2026-11-08",
            availableCents: 37000,
            charityRemainingCents: (committed ?? 0) - (given ?? 0),
            spentCents: 3000,
            charityGivenCents: given,
            charityCommittedCents: committed,
            computedAt: Date()
        )
    }

    func testCharityGivenFractionIsGivenOverGivenPlusAvailable() {
        XCTAssertEqual(charitySnapshot(given: 3000, committed: 10000).charityGivenFraction, 0.3)
    }

    func testCharityGivenFractionIsNilWithoutCharityFigures() {
        XCTAssertNil(charitySnapshot(given: nil, committed: nil).charityGivenFraction)
    }

    func testCharityGivenFractionIsNilWhenNothingCommitted() {
        XCTAssertNil(charitySnapshot(given: 0, committed: 0).charityGivenFraction)
    }

    func testCharityGivenFractionExceedsFullWhenOverGiven() {
        // Owner, Dec 14, 2026: given $1,763.40, available
        // -$435.27 — 133%, uncapped (arc clamps at draw time).
        let snap = WidgetSnapshot(weekStart: "2026-12-13", availableCents: 31546,
                                  charityRemainingCents: -43527, charityGivenCents: 176340,
                                  charityCommittedCents: 193780, computedAt: Date())
        XCTAssertEqual(snap.charityGivenFraction ?? 0, 176340.0 / 132813.0, accuracy: 0.001)
    }

    func testSnapshotWithoutCharityFieldsStillDecodes() throws {
        // Pre-build-35 snapshots carry no charity fields: decoding
        // must succeed with nil figures, never fail the whole read.
        let json = """
        {"weekStart":"2026-11-08","availableCents":37000,"charityRemainingCents":66300,"spentCents":3000,"computedAt":1763000000}
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(WidgetSnapshot.self, from: json)
        XCTAssertNil(decoded.charityGivenCents)
        XCTAssertNil(decoded.charityCommittedCents)
        XCTAssertNil(decoded.charityGivenFraction)
        XCTAssertEqual(decoded.spentFraction, 3000.0 / 40000.0)
    }

    // MARK: - Timeline (build 36)

    // Build 35 returned a single entry expiring after 15 minutes,
    // so the widget fell back to the grey placeholder 4×/hour and
    // got stuck on it overnight. Build 36 returns hourly entries
    // over the next day, so a valid entry always exists. Dec 7,
    // 2026 — widget doesn't auto-update: the span is now 6 hourly
    // entries (~5 hours), so the timeline expiry drives the
    // provider's stale self-heal several times a day instead of
    // once (a 24h span let the widget sit on a day-old snapshot).

    func testTimelineHasSixHourlyEntries() {
        let start = Date(timeIntervalSince1970: 1_763_000_000)
        let dates = WidgetTimeline.entryDates(from: start)
        XCTAssertEqual(dates.count, 6)
        XCTAssertEqual(WidgetTimeline.entryCount, 6)
        XCTAssertEqual(WidgetTimeline.entryInterval, 3600)
    }

    func testTimelineEntriesAreOneHourApart() {
        let start = Date(timeIntervalSince1970: 1_763_000_000)
        let dates = WidgetTimeline.entryDates(from: start)
        XCTAssertEqual(dates.first, start)
        for index in 1..<dates.count {
            XCTAssertEqual(
                dates[index].timeIntervalSince(dates[index - 1]),
                3600, accuracy: 0.001,
                "entry \(index) must be exactly one hour after entry \(index - 1)"
            )
        }
    }

    func testTimelineSpansSixHours() {
        let start = Date(timeIntervalSince1970: 1_763_000_000)
        let dates = WidgetTimeline.entryDates(from: start)
        // First entry now, last entry 5 hours later: the timeline
        // covers ~5 hours (6 hourly slots, not a single expiry).
        XCTAssertEqual(dates.last?.timeIntervalSince(start) ?? -1, 5 * 3600, accuracy: 0.001)
    }

    func testTimelineReloadDateIsOneHourOut() {
        // Dec 14, 2026 — widget auto-update: policy asks for a new
        // timeline hourly (self-heal cadence), while entries still
        // span ~5h so a throttled rebuild never leaves the widget
        // without a valid entry (build-35 placeholder regression).
        let start = Date(timeIntervalSince1970: 1_763_000_000)
        XCTAssertEqual(WidgetTimeline.reloadAfterDate(from: start), start.addingTimeInterval(3600))
        XCTAssertEqual(WidgetTimeline.reloadInterval, 3600)
        // Daily policy-rebuild budget: 24/day, inside WidgetKit's
        // ~40-70/day for a viewed widget.
        XCTAssertLessThanOrEqual(86400 / WidgetTimeline.reloadInterval, 24)
        // Entries outlast the policy date (throttle cover).
        XCTAssertGreaterThan(WidgetTimeline.entryDates(from: start).last!, WidgetTimeline.reloadAfterDate(from: start))
    }

    func testTimelineEntriesCarryTheSnapshot() {
        let start = Date(timeIntervalSince1970: 1_763_000_000)
        let snapshot = WidgetSnapshot(
            weekStart: "2026-11-08",
            availableCents: 37000,
            charityRemainingCents: 4200,
            spentCents: 3000,
            computedAt: start
        )
        let entries = WidgetTimeline.entries(from: start, snapshot: snapshot)
        XCTAssertEqual(entries.count, 6)
        // Every entry carries the SAME snapshot (read once), so no
        // hour of the span shows different numbers than any other.
        XCTAssertTrue(entries.allSatisfy { $0.snapshot == snapshot })
        XCTAssertEqual(entries.map(\.date), WidgetTimeline.entryDates(from: start))
    }

    func testTimelineEntriesCarryNilSnapshotWhenNoneExists() {
        let start = Date(timeIntervalSince1970: 1_763_000_000)
        let entries = WidgetTimeline.entries(from: start, snapshot: nil)
        XCTAssertEqual(entries.count, 6)
        XCTAssertTrue(entries.allSatisfy { $0.snapshot == nil })
    }

    func testTimelineStalenessAdvancesWithEntryDates() {
        // The view computes staleness from entry.date, so the hourly
        // entry dates must actually advance past the 1-hour rule —
        // a single far-future entry (or a .never policy) would never
        // go stale. A snapshot computed at `start` is fresh at the
        // first entry; the second entry is EXACTLY one hour later,
        // and the rule is strictly-after-1-hour, so that entry is
        // still fresh; staleness flips at the third entry (2 hours)
        // and holds for the rest of the span.
        let start = Date(timeIntervalSince1970: 1_763_000_000)
        let snapshot = WidgetSnapshot(
            weekStart: "2026-11-08",
            availableCents: 37000,
            charityRemainingCents: 4200,
            computedAt: start
        )
        let entries = WidgetTimeline.entries(from: start, snapshot: snapshot)
        XCTAssertFalse(snapshot.isStale(at: entries[0].date))
        XCTAssertFalse(snapshot.isStale(at: entries[1].date))
        XCTAssertTrue(snapshot.isStale(at: entries[2].date))
        XCTAssertTrue(snapshot.isStale(at: entries[5].date))
    }

    // MARK: - Stale self-heal (Dec 7, 2026 — widget doesn't auto-update)

    // The provider fetches fresh numbers on a timeline rebuild when
    // there is no snapshot, or when the stored snapshot is stale
    // (>1h old). A fresh snapshot fetches nothing. This decision is
    // the part the package tests pin (the provider itself has no
    // test target); the fetch + landed-guard reload live there.

    func testShouldFetchWhenNoSnapshot() {
        XCTAssertTrue(WidgetTimeline.shouldFetchFreshSnapshot(stored: nil, at: Date(timeIntervalSince1970: 1_763_000_000)))
    }

    func testShouldNotFetchWhenSnapshotFresh() {
        let start = Date(timeIntervalSince1970: 1_763_000_000)
        let snapshot = WidgetSnapshot(
            weekStart: "2026-11-08",
            availableCents: 37000,
            charityRemainingCents: 4200,
            computedAt: start
        )
        XCTAssertFalse(WidgetTimeline.shouldFetchFreshSnapshot(stored: snapshot, at: start))
        XCTAssertFalse(WidgetTimeline.shouldFetchFreshSnapshot(stored: snapshot, at: start.addingTimeInterval(1800)))
        // Dec 14, 2026: fetch threshold is 45 min (so the hourly
        // rebuild refreshes); display staleness stays 1 hour.
        XCTAssertFalse(WidgetTimeline.shouldFetchFreshSnapshot(stored: snapshot, at: start.addingTimeInterval(2699)))
        XCTAssertTrue(WidgetTimeline.shouldFetchFreshSnapshot(stored: snapshot, at: start.addingTimeInterval(2701)))
    }

    func testShouldFetchWhenSnapshotStale() {
        let start = Date(timeIntervalSince1970: 1_763_000_000)
        let snapshot = WidgetSnapshot(
            weekStart: "2026-11-08",
            availableCents: 37000,
            charityRemainingCents: 4200,
            computedAt: start
        )
        // Just past the 1-hour rule.
        XCTAssertTrue(WidgetTimeline.shouldFetchFreshSnapshot(stored: snapshot, at: start.addingTimeInterval(3601)))
        // Two hours, and the Chaya case: 25 hours stale.
        XCTAssertTrue(WidgetTimeline.shouldFetchFreshSnapshot(stored: snapshot, at: start.addingTimeInterval(2 * 3600)))
        XCTAssertTrue(WidgetTimeline.shouldFetchFreshSnapshot(stored: snapshot, at: start.addingTimeInterval(25 * 3600)))
    }

    func testShouldFetchWhenSnapshotComputedInFuture() {
        // Clock skew: a computedAt in the future is stale by the
        // isStale rule, so a rebuild fetches rather than serving it.
        let start = Date(timeIntervalSince1970: 1_763_000_000)
        let snapshot = WidgetSnapshot(
            weekStart: "2026-11-08",
            availableCents: 37000,
            charityRemainingCents: 4200,
            computedAt: start.addingTimeInterval(3600)
        )
        XCTAssertTrue(WidgetTimeline.shouldFetchFreshSnapshot(stored: snapshot, at: start))
    }

    // MARK: - Fetch gate (Dec 14, 2026 — widget auto-update)

    func testFetchGateCoalescesAttempts() {
        let start = Date(timeIntervalSince1970: 1_763_000_000)
        let stale = WidgetSnapshot(
            weekStart: "2026-11-08", availableCents: 37000,
            charityRemainingCents: 4200, computedAt: start.addingTimeInterval(-7200)
        )
        // No prior attempt: fetch.
        XCTAssertTrue(WidgetTimeline.shouldAttemptFetch(stored: stale, lastAttempt: nil, at: start))
        // Attempt 5 min ago (another widget instance / a failure):
        // gated — no burst, no reload loop.
        XCTAssertFalse(WidgetTimeline.shouldAttemptFetch(
            stored: stale, lastAttempt: start.addingTimeInterval(-300), at: start))
        // Attempt 15 min ago: gate opens again.
        XCTAssertTrue(WidgetTimeline.shouldAttemptFetch(
            stored: stale, lastAttempt: start.addingTimeInterval(-900), at: start))
        // Fresh snapshot: never fetch, whatever the attempt stamp.
        let fresh = WidgetSnapshot(
            weekStart: "2026-11-08", availableCents: 37000,
            charityRemainingCents: 4200, computedAt: start
        )
        XCTAssertFalse(WidgetTimeline.shouldAttemptFetch(stored: fresh, lastAttempt: nil, at: start))
        XCTAssertEqual(WidgetTimeline.minFetchAttemptInterval, 900)
    }

    func testFetchAttemptStoreRoundTrips() {
        let suite = UserDefaults(suiteName: "widget-fetch-gate-test-\(UUID().uuidString)")!
        XCTAssertNil(WidgetFetchAttemptStore.read(from: suite))
        let date = Date(timeIntervalSince1970: 1_763_000_000)
        WidgetFetchAttemptStore.write(date, to: suite)
        XCTAssertEqual(WidgetFetchAttemptStore.read(from: suite), date)
    }

    // MARK: - Fund names (build 37 — fund rename)

    func testSnapshotRoundTripsFundNamesThroughJSON() throws {
        let snapshot = WidgetSnapshot(
            weekStart: "2026-11-08",
            availableCents: 37000,
            charityRemainingCents: 4200,
            fundNames: ["charity": "Tzedakah", "spending": "Weekly Spending"],
            computedAt: Date(timeIntervalSince1970: 1_763_000_000)
        )
        let data = try JSONEncoder().encode(snapshot)
        let decoded = try JSONDecoder().decode(WidgetSnapshot.self, from: data)
        XCTAssertEqual(decoded, snapshot)
        XCTAssertEqual(decoded.fundNames?["charity"], "Tzedakah")
    }

    func testSnapshotWithoutFundNamesDecodesWithNil() throws {
        // Snapshots written before build 37 carry no fund_names key
        // — they must still decode, with the default names.
        let json = """
        {"weekStart":"2026-11-08","availableCents":37000,"charityRemainingCents":4200,"computedAt":1763000000}
        """.data(using: .utf8)!
        let decoded = try JSONDecoder().decode(WidgetSnapshot.self, from: json)
        XCTAssertNil(decoded.fundNames)
        XCTAssertEqual(decoded.charityDisplayName, "Charity")
        XCTAssertEqual(decoded.charityLeftLabel, "Available")
    }

    func testCharityDisplayNameUsesCustomName() {
        let snapshot = WidgetSnapshot(
            weekStart: "2026-11-08",
            availableCents: 37000,
            charityRemainingCents: 4200,
            fundNames: ["charity": "Tzedakah"],
            computedAt: Date()
        )
        XCTAssertEqual(snapshot.charityDisplayName, "Tzedakah")
        XCTAssertEqual(snapshot.charityLeftLabel, "Available")
    }

    func testCharityDisplayNameFallsBackOnBlank() {
        let snapshot = WidgetSnapshot(
            weekStart: "2026-11-08",
            availableCents: 37000,
            charityRemainingCents: 4200,
            fundNames: ["charity": "   "],
            computedAt: Date()
        )
        XCTAssertEqual(snapshot.charityDisplayName, "Charity")
        XCTAssertEqual(snapshot.charityLeftLabel, "Available")
    }

    // MARK: - Self-healing timeline (Dec 6, 2026 — broken widget)

    // The widget rendered skeleton bars / blank when the stored
    // snapshot was absent, because the timeline read ONLY the stored
    // snapshot. `snapshotAllowingRefresh` now fetches a fresh one
    // first when none is stored (the shared refresher, same as the
    // sync button); a stored snapshot is returned as-is, no fetch.

    func testSnapshotAllowingRefreshReturnsStoredSnapshotWithoutFetching() async {
        let snapshot = WidgetSnapshot(
            weekStart: "2026-11-08",
            availableCents: 37000,
            charityRemainingCents: 4200,
            spentCents: 3000,
            computedAt: Date()
        )
        WidgetSnapshotStore.write(snapshot, to: testDefaults)
        // A stored snapshot is returned as-is — no refresh is
        // attempted, so this stays offline-safe and fast.
        let result = await WidgetSnapshotRefresher.snapshotAllowingRefresh(from: testDefaults)
        XCTAssertEqual(result, snapshot)
    }

    func testSnapshotAllowingRefreshFailsSafeWithNoSnapshotAndNoSession() async {
        // No snapshot in the test suite and no household id / session
        // in the real store (the test environment has neither), so
        // the refresh fails fast with no network call and nothing is
        // written — the timeline falls back to the empty state, never
        // a crash and never invented numbers.
        XCTAssertNil(WidgetSnapshotStore.read(from: testDefaults))
        let result = await WidgetSnapshotRefresher.snapshotAllowingRefresh(from: testDefaults)
        XCTAssertNil(result)
        XCTAssertNil(WidgetSnapshotStore.read(from: testDefaults))
    }

    func testSnapshotAllowingRefreshReturnsFetchedSnapshotInMemory() async {
        // Dec 6, 2026 — broken widget: the old code fetched fresh
        // numbers and then RE-READ the suite, so a fetch that
        // succeeded but whose suite write did not round-trip still
        // returned nil and the timeline stayed on the placeholder.
        // The fetched snapshot is now returned IN MEMORY: the stub
        // below returns numbers WITHOUT writing them to the suite,
        // and the result must still be those numbers.
        let fetched = WidgetSnapshot(
            weekStart: "2026-12-06",
            availableCents: 37041,
            charityRemainingCents: 30478,
            spentCents: 2564,
            computedAt: Date()
        )
        XCTAssertNil(WidgetSnapshotStore.read(from: testDefaults))
        let result = await WidgetSnapshotRefresher.snapshotAllowingRefresh(from: testDefaults) { fetched }
        XCTAssertEqual(result, fetched)
        // The stub wrote nothing to the suite — the result came from
        // memory, not from a re-read.
        XCTAssertNil(WidgetSnapshotStore.read(from: testDefaults))
    }

    func testSnapshotAllowingRefreshReturnsNilWhenFetchFails() async {
        // No stored snapshot and the fetch fails (signed out,
        // offline): nil, nothing written — the timeline falls back
        // to the empty state, never a crash and never invented
        // numbers.
        XCTAssertNil(WidgetSnapshotStore.read(from: testDefaults))
        let result = await WidgetSnapshotRefresher.snapshotAllowingRefresh(from: testDefaults) { nil }
        XCTAssertNil(result)
        XCTAssertNil(WidgetSnapshotStore.read(from: testDefaults))
    }

    func testSnapshotAllowingRefreshPrefersStoredSnapshotOverFetch() async {
        // A stored snapshot is returned as-is — the fetch is never
        // attempted, so a healthy widget never pays for a network
        // call on a timeline rebuild. The stub would return different
        // numbers (99999); the result must be the stored 37000.
        let stored = WidgetSnapshot(
            weekStart: "2026-11-08",
            availableCents: 37000,
            charityRemainingCents: 4200,
            spentCents: 3000,
            computedAt: Date()
        )
        WidgetSnapshotStore.write(stored, to: testDefaults)
        let result = await WidgetSnapshotRefresher.snapshotAllowingRefresh(from: testDefaults) {
            WidgetSnapshot(
                weekStart: "2026-12-06",
                availableCents: 99999,
                charityRemainingCents: 0,
                computedAt: Date()
            )
        }
        XCTAssertEqual(result, stored)
    }

    // MARK: - Write from loaded Home data (Dec 6, 2026 — widget hardening)

    // Home used to write the snapshot ONLY at the end of a full refresh; Home appearing
    // with data already loaded never rewrote it, so an absent snapshot stayed absent.
    // `writeLoadedSnapshot` is the write half of `HomeViewModel.writeWidgetSnapshotIfLoaded`
    // — these tests prove the write itself against the throwaway suite. (The
    // `refreshIfNeeded` early-return wiring lives in the app target, whose tests the
    // compile workflow does not execute — it is a one-line call, verified by the app
    // build; the write behaviour it triggers is what these tests pin.)

    private func loadedWeek(available: Int = 32500, spent: Int = 7500) -> WeekResult {
        WeekResult(
            weekStart: "2026-12-06", baseAvailableCents: 40000, tempCents: 0,
            carriedDebtCents: 0, chargesCents: spent, availableCents: available,
            weekLocked: false, pendingRefundExcludedCents: 0, unlinkedExcessCents: 0
        )
    }

    private func loadedCharity() -> CharitySummary {
        CharitySummary(committedCents: 10000, givenCents: 3000, pendingGiftCents: 1000, defaultRateBp: 1000)
    }

    func testWriteLoadedSnapshotWritesLoadedFigures() {
        let written = WidgetSnapshotStore.writeLoadedSnapshot(
            week: loadedWeek(), charity: loadedCharity(),
            fundNames: ["charity": "Tzedakah"], to: testDefaults)
        let stored = WidgetSnapshotStore.read(from: testDefaults)
        XCTAssertEqual(stored, written)
        XCTAssertEqual(stored?.weekStart, "2026-12-06")
        XCTAssertEqual(stored?.availableCents, 32500)
        XCTAssertEqual(stored?.spentCents, 7500)
        XCTAssertEqual(stored?.allowanceBaseCents, 40000)
        XCTAssertEqual(stored?.charityRemainingCents, 6000) // 10000 committed − 3000 given − 1000 pending
        XCTAssertEqual(stored?.charityGivenCents, 3000)
        XCTAssertEqual(stored?.charityCommittedCents, 10000)
        XCTAssertEqual(stored?.fundNames?["charity"], "Tzedakah")
    }

    func testWriteLoadedSnapshotRewritesStaleSnapshot() {
        // The already-loaded Home appear: a stale snapshot is already in the store and the
        // rewrite replaces it with the fresh numbers — the snapshot never stays absent or
        // stale when Home has the data on screen.
        let stale = WidgetSnapshot(
            weekStart: "2026-11-29", availableCents: 1, charityRemainingCents: 2,
            computedAt: Date(timeIntervalSince1970: 0)
        )
        WidgetSnapshotStore.write(stale, to: testDefaults)
        let before = Date()
        WidgetSnapshotStore.writeLoadedSnapshot(
            week: loadedWeek(), charity: loadedCharity(), fundNames: nil, to: testDefaults)
        let stored = WidgetSnapshotStore.read(from: testDefaults)
        XCTAssertEqual(stored?.weekStart, "2026-12-06")
        XCTAssertEqual(stored?.availableCents, 32500)
        XCTAssertEqual(stored?.charityRemainingCents, 6000)
        XCTAssertNotNil(stored?.computedAt)
        XCTAssertTrue((stored?.computedAt ?? .distantPast) >= before)
    }
}
