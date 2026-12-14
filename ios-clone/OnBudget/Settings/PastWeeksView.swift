// STAGE — Past Weeks (live web v66, §12).
//
// Closed weeks, read-only. Tap a week to see its summary and its
// transactions.
//
// Wiring (exact API calls):
// - `PostgrestClient.weekCloses(householdId:)` — `week_closes`
//   (`week_start, surplus_cents, outgoing_debt_cents`), newest
//   first, max 100 shown.
// - `PostgrestClient.surplusReleasesForHistory(householdId:)` —
//   `surplus_releases` (`week_start, surplus_cents, released_cents,
//   status`). The client NEVER recomputes a week.
// - Carry-in = the previous closed week's outgoing debt (the
//   debt-carry chain, computed over the FULL chain before filtering,
//   so it stays true); a first week has no carry-in on record.
//   Missing figures read "N/A", never $0.
// - Release label/value (owner, Nov 30, 2026 — item 9a): ONE
//   label, "Released", for every week — the same row read
//   "Pending release" on the newest week and "Released" on older
//   ones. The value still follows the status: no release row ->
//   "N/A"; released -> `released_cents ?? surplus_cents`;
//   pending/held -> `surplus_cents`. Whether the row reads as
//   money actually moved is carried by `releaseIsReleased`,
//   not by the label.
// - Tap: `context.onShowWeekTransactions(weekStart)` (the
//   Transactions agent opens Transactions filtered to that Sun–Sat
//   week and refreshes) + toast "Showing transactions for the week
//   of `Mon D, YYYY`."
// - The History date filter is shared with Activity
//   (`HistoryFilterState`, also used by ActivityView).

import SwiftUI
import OnBudgetKit

/// The History date filter, shared by Past Weeks and Activity
/// (live.js `historyFilter`). From/To are `YYYY-MM-DD` strings;
/// blank means no limit on that side. The count line covers both
/// lists, so the shared state also carries each list's last shown
/// / total counts.
@MainActor
final class HistoryFilterState: ObservableObject {
    @Published var fromDate = ""
    @Published var toDate = ""
    @Published var weekShown = 0
    @Published var weekTotal: Int?
    @Published var auditShown = 0
    @Published var auditTotal: Int?

    var isActive: Bool { !fromDate.isEmpty || !toDate.isEmpty }

    var periodLine: String {
        AuditFormatting.historyPeriodLabel(
            from: fromDate.isEmpty ? nil : fromDate,
            to: toDate.isEmpty ? nil : toDate
        )
    }

    /// "Closed weeks: S shown of T total · Activity: S shown of T
    /// total" — shown only when a filter is active or a list is
    /// empty; otherwise blank (live.js:2255-2270).
    var countLine: String {
        let filterActive = isActive
        let listsEmpty = weekShown == 0 && auditShown == 0
        guard filterActive || listsEmpty else { return "" }
        let weekPart = "Closed weeks: \(weekShown) shown\(weekTotal.map { " of \($0) total" } ?? "")"
        let auditPart = "Activity: \(auditShown) shown\(auditTotal.map { " of \($0) total" } ?? "")"
        return "\(weekPart) · \(auditPart)"
    }

    func clear() {
        fromDate = ""
        toDate = ""
    }
}

/// One closed week, as rendered.
struct PastWeekRow: Identifiable {
    let weekStart: String
    let carryInCents: Int?
    let surplusCents: Int?
    let outgoingDebtCents: Int?
    let releaseLabel: String
    /// True only once the release has actually moved (status
    /// "released") — the label no longer carries this (owner,
    /// Nov 30, 2026 — item 9a: one "Released" label for all
    /// weeks), so the inflow styling reads this instead.
    let releaseIsReleased: Bool
    let releaseCents: Int?

    var id: String { weekStart }

    var heading: String { OnBudgetKit.MoneyFormat.fmtLong(weekStart) }

    func moneyOrMissing(_ cents: Int?) -> String {
        cents.map { OnBudgetKit.MoneyFormat.formatCents($0) } ?? "N/A"
    }
}

@MainActor
final class PastWeeksViewModel: ObservableObject {
    @Published var weeks: [PastWeekRow] = []
    @Published var loadError: String?
    @Published var isLoading = false
    @Published var draftFrom = ""
    @Published var draftTo = ""
    /// True when more than 100 closed weeks matched and the list
    /// was cut to the latest 100 (audit X-P2-4) — the view says so
    /// instead of silently truncating.
    @Published var weekCapped = false

    private let context: SettingsContext
    private let toast: ToastState
    let filter: HistoryFilterState

    init(context: SettingsContext, toast: ToastState, filter: HistoryFilterState) {
        self.context = context
        self.toast = toast
        self.filter = filter
        self.draftFrom = filter.fromDate
        self.draftTo = filter.toDate
    }

    func load() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let closes = try await context.client.postgrest.weekCloses(householdId: context.householdId)
            let releases = try await context.client.postgrest.surplusReleasesForHistory(householdId: context.householdId)
            let releaseByWeek: [String: SurplusRelease] = Dictionary(
                releases.map { ($0.weekStart, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            // Carry-in over the FULL chain (ascending), before the
            // date filter narrows what is shown.
            let ascending = closes.sorted { $0.weekStart < $1.weekStart }
            var carryInByWeek: [String: Int?] = [:]
            for (index, close) in ascending.enumerated() {
                carryInByWeek[close.weekStart] = index == 0 ? nil : ascending[index - 1].outgoingDebtCents
            }
            let filtered = AuditFormatting.filterRowsByDate(
                closes.sorted { $0.weekStart > $1.weekStart },
                getDate: { $0.weekStart },
                from: filter.fromDate.isEmpty ? nil : filter.fromDate,
                to: filter.toDate.isEmpty ? nil : filter.toDate
            )
            weekCapped = filtered.count > 100
            let shown = filtered.prefix(100)
            filter.weekShown = shown.count
            filter.weekTotal = closes.count
            weeks = shown.map { close in
                let release = releaseByWeek[close.weekStart]
                // Owner, Nov 30, 2026 (item 9a): ONE label for all
                // weeks — "Released". The value still follows the
                // status (see the header comment); whether the
                // release has actually moved money is carried by
                // `releaseIsReleased`, not by the label, so a
                // pending/held release never reads as moved.
                let cents: Int?
                let isReleased: Bool
                switch release?.status {
                case nil:
                    cents = nil
                    isReleased = false
                case "released":
                    cents = release?.releasedCents ?? release?.surplusCents
                    isReleased = true
                case "pending":
                    cents = release?.surplusCents
                    isReleased = false
                default:
                    cents = release?.surplusCents
                    isReleased = false
                }
                return PastWeekRow(
                    weekStart: close.weekStart,
                    carryInCents: carryInByWeek[close.weekStart] ?? nil,
                    surplusCents: close.surplusCents,
                    outgoingDebtCents: close.outgoingDebtCents,
                    releaseLabel: "Released",
                    releaseIsReleased: isReleased,
                    releaseCents: cents
                )
            }
            loadError = nil
        } catch {
            loadError = "Could not load week history. Try again."
        }
    }

    func applyFilter() async {
        filter.fromDate = draftFrom
        filter.toDate = draftTo
        await load()
    }

    func clearFilter() async {
        draftFrom = ""
        draftTo = ""
        filter.clear()
        await load()
    }

    func weekTapped(_ week: PastWeekRow) {
        context.onShowWeekTransactions(week.weekStart)
        toast.show("Showing transactions for the week of \(week.heading).")
    }
}

struct PastWeeksView: View {
    @StateObject private var viewModel: PastWeeksViewModel
    /// Build 68 (item 14): the page explainer behind the ⓘ.
    @State private var showingAboutInfo = false
    let onBack: () -> Void

    init(context: SettingsContext, toast: ToastState, filter: HistoryFilterState, onBack: @escaping () -> Void = {}) {
        self.onBack = onBack
        _viewModel = StateObject(wrappedValue: PastWeeksViewModel(context: context, toast: toast, filter: filter))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(spacing: 6) {
                    Text("Past Weeks")
                        .font(.largeTitle)
                        .fontWeight(.bold)
                    // Build 68 (item 14): the explainer lives behind
                    // this blue ⓘ, not as an inline line under the
                    // title.
                    Button { showingAboutInfo = true } label: {
                        Image(systemName: "info.circle")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(DesignTokens.primary)
                            .hitArea44()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("About Past Weeks")
                }
                .alert("Past Weeks", isPresented: $showingAboutInfo) {
                    Button("OK") {}
                } message: {
                    Text("Closed weeks, read-only. Tap a week to see its summary and its transactions.")
                }

                HistoryDateFilterCard(
                    draftFrom: $viewModel.draftFrom,
                    draftTo: $viewModel.draftTo,
                    filter: viewModel.filter,
                    onApply: { Task { await viewModel.applyFilter() } },
                    onClear: { Task { await viewModel.clearFilter() } }
                )

                SettingsCard(title: "Week History") {
                    if viewModel.isLoading && viewModel.weeks.isEmpty {
                        // Nov 26, 2026 (loading audit): the skeleton
                        // was four bare lines with a 24pt top pad —
                        // no white card, only three metric rows — so
                        // the first week block morphed shape (and
                        // the card grew) when the weeks arrived.
                        // It now mirrors one week block exactly:
                        // the same white card + shadow + 12pt
                        // padding, the heading + all four metric
                        // rows, so the card holds its shape until
                        // the list renders. Enough blocks to fill
                        // the visible page (owner, Nov 26, 2026 —
                        // skeletons must fill the whole visible
                        // page, not a single block); a week block
                        // is ~148pt tall in a 12pt-spaced stack
                        // (160pt pitch) and the list starts ~330pt
                        // down the page (back row + title + date
                        // filter card + card title).
                        VStack(alignment: .leading, spacing: 12) {
                            ForEach(0..<SkeletonFill.rows(rowHeight: 160, above: 330), id: \.self) { _ in
                                VStack(alignment: .leading, spacing: 8) {
                                    // Fractional width (owner, Dec 14, 2026):
                                    // the week heading scales with the card.
                                    SkeletonTextBar(fraction: 0.55, height: 20, cornerRadius: 6)
                                    skeletonMetricRow(labelWidth: 80)
                                    skeletonMetricRow(labelWidth: 70)
                                    skeletonMetricRow(labelWidth: 120)
                                    skeletonMetricRow(labelWidth: 70)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(12)
                                .background(DesignTokens.surface)
                                .cornerRadius(12)
                                .fundCardShadow()
                                // Owner, Nov 30, 2026 (item 9b): the
                                // same 1pt border as the loaded week
                                // block, so the skeleton reads as
                                // separate cards too.
                                .overlay(
                                    RoundedRectangle(cornerRadius: 12)
                                        .stroke(DesignTokens.border, lineWidth: 1)
                                )
                            }
                        }
                    } else if let error = viewModel.loadError {
                        DismissableErrorBox(error) { viewModel.loadError = nil }
                    } else if viewModel.weeks.isEmpty {
                        MutedLine(text: viewModel.filter.isActive
                            ? "No closed weeks in the selected period."
                            : "No closed weeks yet.")
                    } else {
                        // Audit, Dec 1, 2026: the cap notice shows
                        // whenever the list was cut to 100 — under
                        // a date filter too. The old
                        // `!filter.isActive` hid it exactly when a
                        // filtered view could also be truncated.
                        if viewModel.weekCapped {
                            MutedLine(text: "Showing the latest 100 closed weeks.")
                        }
                        ForEach(viewModel.weeks) { week in
                            weekBlock(week)
                        }
                    }
                }
            }
            .padding([.horizontal, .bottom])
            .padding(.top, 16)
        }
        // Pinned page header (owner, Nov 30, 2026 — whole-app
        // audit): the shared PinnedPageHeader above the
        // ScrollView via safeAreaInset — never as its first row.
        // Same fix covers the Home full-screen cover — this is
        // the shared view.
        .safeAreaInset(edge: .top) {
            PinnedPageHeader(onBack: onBack)
        }
        .task { await viewModel.load() }
        // Build 70, item 2 (owner, Nov 24, 2026): swipe-right
        // dismisses the cover when this page is presented as one
        // (from Home) — matching the top-left Back button. When
        // pushed onto the Transactions NavigationStack instead,
        // this view is not inside a presented cover, so the
        // gesture attaches to nothing and the stack's own
        // enableSwipeBack owns the swipe.
        .sheetSwipeBack()
        // Build 129 (owner, Nov 30, 2026 — Abi: swipe-back does
        // nothing on Past Weeks): the system pop gesture has
        // nothing to drive on this custom subpage (hidden nav
        // bar), and the `.popSwipeBack()` UIKit fallback is
        // unreliable here — so the page carries its own edge
        // swipe instead (see `.edgeSwipeBack()`): a rightward
        // drag from the left edge pops, every time, even over the
        // ScrollView. (On the Home cover there is no nav stack to
        // pop, so onBack dismisses the cover and the sheet swipe
        // above owns the edge there too — dismissing twice is a
        // no-op.)
        .edgeSwipeBack(onPop: onBack)
    }

    /// One skeleton metric row shaped like `metricRow` below: a
    /// label block, the value block at the trailing end. The 18pt
    /// height matches the subheadline line the real row renders.
    private func skeletonMetricRow(labelWidth: CGFloat) -> some View {
        HStack {
            SkeletonBlock(width: labelWidth, height: 18, cornerRadius: 6)
            Spacer()
            SkeletonBlock(width: 70, height: 18, cornerRadius: 6)
        }
    }

    private func weekBlock(_ week: PastWeekRow) -> some View {
        Button {
            viewModel.weekTapped(week)
        } label: {
            VStack(alignment: .leading, spacing: 8) {
                Text(week.heading)
                    .font(.headline)
                    .foregroundStyle(DesignTokens.ink)
                metricRow(label: "Carry-in", value: week.moneyOrMissing(week.carryInCents))
                metricRow(label: "Surplus", value: week.moneyOrMissing(week.surplusCents))
                metricRow(label: "Debt carried out", value: week.moneyOrMissing(week.outgoingDebtCents))
                // The release is money moved INTO the Extra Fund —
                // deep blue with a "+" prefix under the shared kind
                // rule (build 64, F-20 — the old success green is
                // retired), but only once actually released. A held
                // or pending release has not moved yet, so it stays
                // plain ink; "N/A" stays plain too. (Owner, Nov 30,
                // 2026 — item 9a: the label is "Released" for every
                // week now, so the moved-or-not read comes from
                // `releaseIsReleased`, not from the label.)
                metricRow(
                    label: week.releaseLabel,
                    value: week.releaseCents.map { TransactionFormatting.inflowDisplay(cents: $0).text } ?? "N/A",
                    isInflow: week.releaseIsReleased && (week.releaseCents ?? 0) > 0
                )
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12)
            // Build 42 item 26 (owner, Nov 17, 2026): regular
            // white cards with a shadow, not the pale-blue info
            // background.
            .background(DesignTokens.surface)
            .cornerRadius(12)
            .fundCardShadow()
            // Owner, Nov 30, 2026 (item 9b): each week is its own
            // separate card — the 1pt border (the same stroke
            // SettingsCard carries) keeps the white card distinct
            // from the white container in dark mode, where the
            // two surfaces otherwise blend into one big block.
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(DesignTokens.border, lineWidth: 1)
            )
            // Whole-area tap target (owner, Nov 15, 2026 app-wide
            // pass): the block responds across its full frame.
            .contentShape(Rectangle())
        }
        .buttonStyle(DimOnPressButtonStyle())
        .accessibilityLabel("Week of \(week.heading) — show its transactions")
    }

    private func metricRow(label: String, value: String, isInflow: Bool = false) -> some View {
        HStack {
            Text(label)
                .font(.subheadline)
                .foregroundStyle(DesignTokens.muted)
            Spacer()
            Text(value)
                .font(.subheadline)
                .fontWeight(.semibold)
                .foregroundStyle(isInflow ? DesignTokens.deep : DesignTokens.ink)
        }
    }
}
