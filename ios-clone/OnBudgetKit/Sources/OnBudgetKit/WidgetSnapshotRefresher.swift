// OnBudgetKit — WidgetSnapshotRefresher.swift
//
// Widget snapshot refresh (build 40, owner Nov 16, 2026 — moved to
// the kit in build 43, owner Nov 17, 2026).
//
// The ONE fetch path for fresh widget numbers. Two callers share it:
//   - RefreshWidgetIntent (the widget's sync button) — fetches fresh
//     numbers on tap, and writes its own button state
//     (WidgetSyncStateStore spinner / checkmark) around the call.
//   - The background refresh task (build 43) — fetches fresh numbers
//     when iOS schedules it, and writes NO button state: the
//     spinner / checkmark is tap feedback only, and a background
//     run has no tap to feed back to.
//
// The fetch itself is unchanged (build 40): the app keeps its
// session in the shared App Group Keychain item
// (`KeychainSessionStore`, build 64, audit F-17) — that item IS the
// app's default store, and when Face ID unlock is on the mirror
// (`MirroredSessionStore`) keeps it in sync — and writes the
// household id alongside the snapshot. The refresher builds a
// SupabaseClient on that shared item, calls compute-week + the
// charity summary (active income, verified gifts, cash gifts), and
// writes a new snapshot. The fund names ride along from the existing snapshot
// (a rename does not change the numbers, and the names are already
// pushed there on rename). When there is no session / no household
// id / the fetch fails (signed out, token expired, offline), it
// returns nil and writes nothing — the widget keeps showing its
// last-known numbers with the stale dot, never a blank.
//
// Background refresh (build 43, owner Nov 17, 2026): the widget
// used to update only when the app was opened or the sync button
// was tapped. A BGAppRefreshTask now fetches fresh numbers in the
// background when iOS schedules it — a few times a day, based on
// usage and battery. That timing is iOS's, not ours: the
// earliestBeginDate below is a HINT only, and this is NOT a timer —
// nothing here runs on a fixed schedule, and no part of the app
// may describe it as one. The 6 hourly timeline entries stay as
// the fallback (the widget never goes blank), and the sync button
// stays as the on-demand path. (Dec 7, 2026 — was 24 entries;
// the timeline is now ~5 hours so the provider's stale self-heal
// runs several times a day.)

import Foundation

/// The background widget-refresh task's identity and timing. The
/// identifier is the single source of truth: the app target
/// registers and schedules it under this value, and the app's
/// Info.plist lists it under BGTaskSchedulerPermittedIdentifiers.
public enum WidgetBackgroundRefresh {
    /// The BGAppRefreshTask identifier, used everywhere (register,
    /// schedule, Info.plist). Must match exactly.
    public static let taskIdentifier = "com.onbudget.ios.widget-refresh"
    /// How far out the next run is requested: ~30 minutes. A hint
    /// only — iOS decides when the task actually runs, and may run
    /// it later (or not at all) based on usage, battery, and how
    /// often the task has completed. Never a 5-minute timer.
    /// Dec 14, 2026: tightened from 1h — for a rarely-opened app
    /// the BG task is one of only three update paths, and asking
    /// sooner costs nothing when iOS defers anyway.
    public static let requestInterval: TimeInterval = 1800

    /// The earliestBeginDate for the next run, ~1 hour from `date`.
    public static func nextBeginDate(from date: Date = Date()) -> Date {
        date.addingTimeInterval(requestInterval)
    }
}

/// Fetches fresh dashboard numbers and writes a new widget snapshot.
/// Returns the fetched snapshot, or nil when there was nothing fresh
/// to write (no session / no household / fetch failed) — the caller
/// reloads nothing in that case and the last snapshot stands.
/// The snapshot is returned IN MEMORY, not just written to the App
/// Group: the caller builds its timeline from this value, so a fetch
/// that succeeds still shows numbers even if the App Group write
/// does not round-trip (Dec 6, 2026 — broken widget: the old Bool
/// return forced every caller to re-read the suite, and a suite that
/// silently drops the write left the timeline with nil).
public enum WidgetSnapshotRefresher {
    /// In-flight fetch, shared by every caller in this process
    /// (Dec 14, 2026 — widget auto-update). Several widget
    /// instances rebuild together and each used to start its own
    /// fetch: duplicate network work AND concurrent refresh-token
    /// rotation on the shared session, where one rotation wins and
    /// the others are refused. Now concurrent callers join the one
    /// fetch and all receive its result.
    private final class RefreshBox: @unchecked Sendable {
        let task: Task<WidgetSnapshot?, Never>
        init(_ task: Task<WidgetSnapshot?, Never>) { self.task = task }
    }
    private static let refreshLock = NSLock()
    private nonisolated(unsafe) static var refreshBox: RefreshBox?

    @discardableResult
    public static func refreshSnapshot() async -> WidgetSnapshot? {
        let box: RefreshBox = refreshLock.withLock {
            if let existing = refreshBox { return existing }
            let created = RefreshBox(Task { await performRefreshSnapshot() })
            refreshBox = created
            return created
        }
        let result = await box.task.value
        refreshLock.withLock {
            if refreshBox === box { refreshBox = nil }
        }
        return result
    }

    /// refreshSnapshot with a deadline (Dec 14, 2026): the widget
    /// provider AWAITS the self-heal fetch before completing its
    /// timeline — the old detached Task raced extension suspension
    /// and often never landed, which is why a rarely-opened app's
    /// widget stayed stale. The deadline bounds that wait; on
    /// timeout the caller serves its last-known snapshot and the
    /// underlying fetch keeps running (coalesced), so a late
    /// success still writes the App Group for the next rebuild.
    @discardableResult
    public static func refreshSnapshot(timeout: TimeInterval) async -> WidgetSnapshot? {
        await withTaskGroup(of: WidgetSnapshot?.self) { group in
            group.addTask { await refreshSnapshot() }
            group.addTask {
                try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    private static func performRefreshSnapshot() async -> WidgetSnapshot? {
        // The session in the shared App Group Keychain item (build
        // 64, audit F-17): the app's default store IS this item, and
        // when Face ID unlock is on the mirror keeps it in sync —
        // either way the widget reads the same session the app
        // writes. No session → signed out (or the app has never
        // saved one) → nothing fresh to fetch.
        let store = KeychainSessionStore()
        guard let session = store.load() else { return nil }
        // Build 51 (widget refresh): this client must NOT clear the
        // persisted session on a refused refresh. It shares the App
        // Group Keychain item with the app — clearing here would
        // delete the app's session too and stick the widget until
        // the app is opened again. A refused refresh still fails
        // this fetch (nil), but the shared item survives for a
        // later tap / background run.
        let client = SupabaseClient(store: store, clearsSessionOnRefusedRefresh: false)
        // Household id: the App Group key first (written by the app
        // on every Home load). When it is absent — never written, or
        // the suite is not shared — resolve the household from the
        // server via the session instead of failing: one household
        // per person, so the membership row is the household. The
        // resolved id is remembered in the suite for next time
        // (best-effort; a nil suite drops it silently).
        let householdId: UUID
        if let stored = WidgetSnapshotStore.readHouseholdId() {
            householdId = stored
        } else {
            // loadMembership returns nil when there is no row (and
            // try? flattens that with a thrown error) — either way
            // there is no household to fetch for.
            guard let membership = try? await client.postgrest.loadMembership(userId: session.user.id) else { return nil }
            householdId = membership.householdId
            WidgetSnapshotStore.writeHouseholdId(householdId)
        }
        do {
            let week = try await client.functions.computeWeek(householdId: householdId)
            async let income = client.postgrest.activeCharityIncome(householdId: householdId)
            async let given = client.postgrest.verifiedCharityGiftAmounts(householdId: householdId)
            let incomeRows = try await income
            let givenAmounts = try await given
            // Cash gifts (build 40): fault-tolerant — if the
            // charity_cash_gifts table does not exist yet (the SQL
            // not applied), the fetch throws and the gifts read as
            // empty rather than failing the whole sync.
            let cashGiftRows: [CharityCashGift]
            do {
                cashGiftRows = try await client.postgrest.charityCashGifts(householdId: householdId)
            } catch {
                cashGiftRows = []
            }
            let committed = incomeRows.filter { $0.status == "active" }.reduce(0) { $0 + $1.committedCents }
            // Split Tzedaka parts (audit, home, Dec 1, 2026): the
            // server queries above only see kind='charity' rows —
            // the Tzedaka part of a split purchase lives on a charge
            // row, so without this the widget's Given / Available
            // disagree with Home whenever a split has a Tzedaka
            // part. Same derivation as HomeViewModel (verified →
            // given, provisional → pending). Best-effort like the
            // cash gifts: a failed read adds $0 rather than failing
            // the sync.
            let splitCharity: (givenCents: Int, pendingCents: Int)
            do {
                let splits = try await client.postgrest.splitAllocations(householdId: householdId)
                if splits.isEmpty {
                    splitCharity = (0, 0)
                } else {
                    let ids = Array(Set(splits.map(\.transactionId)))
                    let parents: [Transaction] = try await client.postgrest.fetch(
                        PostgrestQuery(
                            table: "transactions",
                            columns: Transaction.selectColumns,
                            filters: [.in("id", ids.map { $0.uuidString })]
                        )
                    )
                    var map: [UUID: [SplitAllocation]] = [:]
                    for row in splits {
                        map[row.transactionId, default: []].append(row)
                    }
                    splitCharity = SplitMath.charityTotals(transactions: parents, splits: map)
                }
            } catch {
                splitCharity = (0, 0)
            }
            let charityRefund = (try? await client.postgrest.charityRefundReductions(householdId: householdId)) ?? (givenCents: 0, pendingCents: 0)
            let givenTotal = givenAmounts.reduce(0, +) + cashGiftRows.reduce(0) { $0 + $1.amountCents } + splitCharity.givenCents - charityRefund.givenCents
            // Pending gifts come off Available immediately (owner,
            // Nov 22, 2026 — build 60), exactly as the app's
            // CharitySummary.remainingCents does — the widget must
            // show the same Available as Home and Funds. Fault-
            // tolerant like the cash gifts: a failed pending fetch
            // reads as $0 pending rather than failing the sync.
            let pendingTotal: Int
            do {
                pendingTotal = try await client.postgrest.provisionalCharityGiftAmounts(householdId: householdId).reduce(0, +) + splitCharity.pendingCents - charityRefund.pendingCents
            } catch {
                pendingTotal = splitCharity.pendingCents - charityRefund.pendingCents
            }
            // The fund names ride along from the existing snapshot
            // (a rename pushes them there immediately, and a Home
            // refresh rewrites them) — a sync must not drop them.
            let fundNames = WidgetSnapshotStore.read()?.fundNames
            let snapshot = WidgetSnapshot(
                weekStart: week.weekStart,
                availableCents: week.availableCents,
                charityRemainingCents: committed - givenTotal - pendingTotal,
                spentCents: week.chargesCents,
                allowanceBaseCents: week.effectiveBaseCents(baseAllowanceCents: nil),
                charityGivenCents: givenTotal,
                charityCommittedCents: committed,
                fundNames: fundNames,
                computedAt: Date()
            )
            // Best-effort write to the App Group (a nil suite drops
            // it silently); the snapshot is returned in memory
            // regardless, so the timeline does not depend on the
            // write round-tripping.
            WidgetSnapshotStore.write(snapshot)
            return snapshot
        } catch {
            return nil
        }
    }

    /// The snapshot for a timeline render, fetching a fresh one
    /// first when none is stored (Dec 6, 2026 — broken widget).
    ///
    /// The widget used to read ONLY the stored snapshot when
    /// building a timeline. When the snapshot is absent (never
    /// written, deleted on sign-out, or the extension's view of the
    /// App Group is stale), the timeline entries carried nil and
    /// WidgetKit fell back to the placeholder — grey skeleton bars
    /// on the large widget, a skeleton pill on the lock-screen
    /// Spending circle, blank in Today View — even though the
    /// extension can fetch fresh numbers itself (the sync button
    /// proves the path). So a render with no stored snapshot now
    /// fetches one first (the shared refresher, same as the sync
    /// button); only if that fails do the entries carry nil (the
    /// empty state), which is the correct behaviour for a signed-out
    /// user. A stored snapshot is returned as-is — no fetch, no
    /// extra work, so a healthy widget never pays for a network
    /// call on a timeline rebuild. The fetched snapshot is returned
    /// IN MEMORY (Dec 6, 2026 — root-cause fix): the old code
    /// re-read the suite after fetching, so a fetch that succeeded
    /// but whose suite write did not round-trip still returned nil.
    /// `defaults` is injectable so tests can use a throwaway suite
    /// for the read; the fetch itself always uses the real App Group
    /// store (it is the only store the session and household id live
    /// in). `refresh` is injectable so tests can stub the fetch; the
    /// Provider passes none (the real fetch).
    public static func snapshotAllowingRefresh(
        from defaults: UserDefaults? = nil,
        refresh: (() async -> WidgetSnapshot?)? = nil
    ) async -> WidgetSnapshot? {
        if let existing = WidgetSnapshotStore.read(from: defaults) {
            return existing
        }
        // No ?? here: an async call is not allowed in the
        // nil-coalescing autoclosure.
        if let refresh {
            return await refresh()
        }
        return await refreshSnapshot()
    }
}
