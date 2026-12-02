import Foundation

/// Debounced week-math recompute trigger (owner, Dec 2, 2026 —
/// "It should recompute whenever a change happens, no?").
///
/// Stored week closes (and therefore the debt balance) only change
/// when the week-close walk runs, and the walk used to run on Home
/// load once per session only — so a reclassification made on the
/// Transactions tab left the stored figures stale until the next
/// fresh app session (the $160 Tidewater charge→expense, Dec 2,
/// 2026: the row was an expense, the debt still read $236.57).
///
/// This scheduler is the trigger: view models call `request()`
/// after any mutation that can change week math, and the `perform`
/// closure (the existing week-close Edge Function call, owned by
/// AppViewModel) runs debounced — rapid successive mutations
/// coalesce into ONE call, one run in flight at a time, and a
/// mutation that lands mid-run queues exactly one more run.
/// `perform` failures are the caller's to swallow: the mutation
/// already succeeded, and the Home-load walk is the backstop — so
/// the scheduler itself never surfaces errors, never toasts, and
/// never shows a loading state.
@MainActor
public final class WeekRecomputeScheduler {
    private let debounceNanoseconds: UInt64
    private let perform: () async -> Void
    private var debounceTask: Task<Void, Never>?
    private var running = false
    private var queued = false

    public init(debounceNanoseconds: UInt64 = 1_500_000_000, perform: @escaping () async -> Void) {
        self.debounceNanoseconds = debounceNanoseconds
        self.perform = perform
    }

    /// Schedule a recompute: cancels any pending debounce and
    /// restarts the clock, so a burst of edits pays for one run.
    public func request() {
        debounceTask?.cancel()
        debounceTask = Task { [weak self] in
            guard let self else { return }
            try? await Task.sleep(nanoseconds: self.debounceNanoseconds)
            guard !Task.isCancelled else { return }
            await self.run()
        }
    }

    /// One run at a time; a request that lands mid-run queues
    /// exactly one more run, then the loop drains it.
    private func run() async {
        if running {
            queued = true
            return
        }
        running = true
        defer { running = false }
        while true {
            await perform()
            if queued {
                queued = false
                continue
            }
            break
        }
    }
}
