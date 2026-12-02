import XCTest
@testable import OnBudgetKit

/// Debounced week recompute (owner, Dec 2, 2026 — "It should
/// recompute whenever a change happens, no?"): a burst of
/// week-math edits pays for ONE week-close call; a mutation that
/// lands mid-run queues exactly one more run, never a third.
final class WeekRecomputeSchedulerTests: XCTestCase {
    private actor Counter {
        private(set) var value = 0
        func increment() { value += 1 }
    }

    func testRapidRequestsCoalesceIntoOneRun() async {
        let counter = Counter()
        let scheduler = await WeekRecomputeScheduler(debounceNanoseconds: 10_000_000) {
            await counter.increment()
        }
        await scheduler.request()
        await scheduler.request()
        await scheduler.request()
        try? await Task.sleep(nanoseconds: 200_000_000)
        // The await is hoisted: XCTAssertEqual's arguments are
        // nonisolated autoclosures, so `await counter.value`
        // inside one does not compile (Xcode 26 / Swift 6).
        let runs = await counter.value
        XCTAssertEqual(runs, 1)
    }

    func testRequestDuringRunQueuesExactlyOneMoreRun() async {
        let counter = Counter()
        let started = Counter()
        let scheduler = await WeekRecomputeScheduler(debounceNanoseconds: 10_000_000) {
            await started.increment()
            await counter.increment()
            // Hold the run open so requests land mid-run.
            try? await Task.sleep(nanoseconds: 150_000_000)
        }
        await scheduler.request()
        // Wait until the run has started, then request twice more.
        while await started.value == 0 {
            try? await Task.sleep(nanoseconds: 5_000_000)
        }
        await scheduler.request()
        await scheduler.request()
        try? await Task.sleep(nanoseconds: 500_000_000)
        let runs = await counter.value
        XCTAssertEqual(runs, 2)
    }

    func testCancelledDebounceNeverRuns() async {
        let counter = Counter()
        let scheduler = await WeekRecomputeScheduler(debounceNanoseconds: 100_000_000) {
            await counter.increment()
        }
        await scheduler.request()
        // A second request inside the window cancels the first.
        await scheduler.request()
        try? await Task.sleep(nanoseconds: 50_000_000)
        let beforeWindow = await counter.value
        XCTAssertEqual(beforeWindow, 0)
        try? await Task.sleep(nanoseconds: 200_000_000)
        let afterWindow = await counter.value
        XCTAssertEqual(afterWindow, 1)
    }
}
