import SwiftUI
import OnBudgetKit

/// The dedicated Review page (build 30). Review moved off the
/// Funds page: the Transactions tab gets a "Review" button with a
/// count badge, and this page shows what still needs a human call
/// (Pending Review) and what is already decided (Decided),
/// switched by the toggle below the title — plus the linked
/// refunds, which live on Decided. Admin-only — the button that
/// reaches here is admin-gated.
public struct ReviewPageView: View {
    @ObservedObject public var viewModel: FundsViewModel
    /// For the walkthrough scroll-to (Dec 17, 2026): the
    /// Duplicates / Refunds steps scroll their section card
    /// into view. Observed directly so the step change always
    /// re-renders this view. Nil outside the shell (previews)
    /// — a fresh TourState stands in, never active.
    @ObservedObject public var tour: TourState
    public let onBack: () -> Void
    /// Build 99 (loading audit, owner Nov 26, 2026): false until
    /// this push's `refreshReview` returns — the view model
    /// starts with empty arrays, so the page must not render
    /// ReviewView at once (it would paint the "All clear" card
    /// and then swap in the real sections once the fetch lands).
    @State private var reviewReady = false
    /// The two tabs (owner, Dec 2, 2026 — Review tabs): Pending
    /// Review is the default — it is the actionable tab. The
    /// choice stays while on the page; leaving the page resets
    /// to Pending, like the Transactions filters reset.
    @State private var reviewTab: ReviewTab = .pending

    public init(viewModel: FundsViewModel, appState: AppViewModel? = nil, onBack: @escaping () -> Void) {
        self.viewModel = viewModel
        self._tour = ObservedObject(wrappedValue: appState?.tour ?? TourState())
        self.onBack = onBack
    }

    public var body: some View {
        ScrollViewReader { proxy in
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Review")
                    .font(.largeTitle)
                    .fontWeight(.bold)
                // Owner, Dec 2, 2026 — Review tabs: the toggle
                // between Pending Review and Decided, in the
                // SquarishPicker treatment the debt card's rule
                // picker uses. Below the title, above the list.
                SquarishPicker(
                    ReviewTab.allCases.map { ($0, $0.displayName) },
                    selection: $reviewTab
                )
                // Build 52 (owner, Nov 20, 2026): the explainer
                // paragraph at the top is gone — it was a wall of
                // text above an already long page. What it said
                // lives as one short muted line at the bottom.
                // Build 99 (loading audit): skeletons until this
                // push's review fetch has resolved — see
                // `reviewReady` above.
                if reviewReady {
                    // Decided history loads only when the Decided
                    // tab is opened (owner, Dec 15, 2026): until
                    // its first load lands the tab skeletons —
                    // never the "Nothing decided yet" card over
                    // history that simply has not loaded yet.
                    if reviewTab == .decided, !viewModel.decidedReviewLoaded {
                        ReviewPageSkeleton(previousItemCount: 0)
                    } else {
                        ReviewView(viewModel: viewModel, tab: reviewTab)
                    }
                } else {
                    // Previous pending count (still in memory on a
                    // reload) so the skeleton never shrinks below
                    // the list it is about to replace.
                    ReviewPageSkeleton(previousItemCount: viewModel.reviewCount)
                }
                FundsMuted("Nothing here deletes a transaction.")
            }
            .padding([.horizontal, .bottom])
            .padding(.top, 16)
        }
        // Pinned page header (owner, Nov 30, 2026 — whole-app
        // audit): the shared PinnedPageHeader above the
        // ScrollView via safeAreaInset — never as its first row.
        // The back row was the first row INSIDE the ScrollView,
        // so scrolling down the long Review page scrolled the
        // only way back off-screen.
        .safeAreaInset(edge: .top) {
            PinnedPageHeader(onBack: onBack)
        }
        .background(DesignTokens.background)
        .fundsToast($viewModel.toast)
        .alert(
            viewModel.alertTitle ?? "Could Not Complete",
            isPresented: Binding(
                get: { viewModel.alertMessage != nil },
                set: { if !$0 { viewModel.alertMessage = nil; viewModel.alertTitle = nil } }
            )
        ) {
            Button(TitleCase.apply(to: "Close"), role: .cancel) {}
        } message: {
            // Audit, Dec 1, 2026: the old Build 68 translation
            // here ("These two charity gifts can't be merged yet
            // — the merge needs a small server update first")
            // is removed — the server follow-up HAS landed:
            // `resolve_duplicate_candidate` now unlinks refunds
            // on the duplicate instead of refusing a charity kept
            // row, verified end to end in Proof Household 2
            // (charity+charity merge with a linked refund
            // succeeds). Keeping the translation would tell the
            // owner a server update is still needed when it is
            // not. Server messages surface verbatim now.
            Text(viewModel.alertMessage ?? "")
        }
        // Closed-week guard (owner, Dec 3, 2026 — v1): the confirm
        // alert lives here next to the failure alert (this page is
        // where the Review mutations originate).
        .closedWeekGuardAlert(confirming: viewModel)
        .task {
            await viewModel.refreshReview()
            reviewReady = true
        }
        // Decided opens -> load its history (owner, Dec 15,
        // 2026). Pending-first: opening Review never pays for
        // decided rows; the badge is pending-only either way.
        .onChange(of: reviewTab) { _, tab in
            if tab == .decided {
                Task { await viewModel.loadDecidedReview(force: true) }
            }
        }
        // Build 129 (owner, Nov 30, 2026 — Abi: swipe-back does
        // nothing on Review): the system pop gesture has nothing
        // to drive on this custom subpage (hidden nav bar), and
        // the `.popSwipeBack()` UIKit fallback is unreliable here
        // — so the page carries its own edge swipe instead (see
        // `.edgeSwipeBack()`): a rightward drag from the left edge
        // pops, every time, even over the ScrollView.
        .edgeSwipeBack(onPop: onBack)
        .onChange(of: tour.stepIndex) { _, _ in
            scrollTourAnchorIntoViewAfterSettle(proxy, tour: tour, tab: .transactions)
        }
        .onAppear {
            scrollTourAnchorIntoViewAfterSettle(proxy, tour: tour, tab: .transactions)
        }
        }
    }
}

/// Build 99 (loading audit): skeleton of the Review page while
/// `refreshReview` runs — section cards shaped like the loaded
/// sections, so the page never first paints the "All clear"
/// card and then swaps in the real sections once the fetch
/// lands.
///
/// Owner, Dec 14, 2026: the old skeleton read "small and thin"
/// — fixed 150–240pt bars clustered at the left of full-width
/// cards (a quarter of an iPad card), button blocks a fraction
/// of the real equal-width buttons, and four short cards ending
/// mid-screen with a large empty gap below. Now every text bar
/// is a fraction of the card width (`SkeletonTextBar`), bars
/// are as thick as the loaded text lines, the first card
/// mirrors the tall two-column duplicate comparison card
/// (match line, Keep / Possible Duplicate columns with their
/// five detail rows, equal-width button row), the rest mirror
/// a section card with full-width rows and a button row, and
/// the card count fills the visible page on iPhone and iPad.
struct ReviewPageSkeleton: View {
    /// Pending items still in memory from the previous load
    /// (0 on first load) — the skeleton never shows fewer
    /// cards than the list it is about to replace, capped at
    /// the seven Pending sections the loaded page can show.
    let previousItemCount: Int

    init(previousItemCount: Int = 0) {
        self.previousItemCount = previousItemCount
    }

    /// Height of the first (duplicate comparison) skeleton
    /// card: 14 padding + 20 header + 12 spacing + 240 inner
    /// comparison box + 14 padding.
    static let firstCardHeight: CGFloat = 78
    /// Height of each following skeleton card: 14 padding +
    /// 20 header + 12 spacing + 154 inner box + 14 padding.
    static let cardHeight: CGFloat = 78
    /// Card-to-card spacing, matching the loaded page stack.
    static let cardSpacing: CGFloat = 20
    /// Page chrome above and below the cards: pinned header,
    /// title, tab picker, footer line, tab bar, paddings.
    static let chromeHeight: CGFloat = 300

    /// Pure card-count rule, unit-tested in
    /// `ReviewSkeletonTests`: enough cards to fill the visible
    /// page (the last card fits whole — never half-cut at the
    /// fold, never a large empty gap), or the previous pending
    /// count capped at the seven Pending sections, whichever
    /// is larger.
    static func cardCount(screenHeight: CGFloat, previousItemCount: Int) -> Int {
        let visible = screenHeight - chromeHeight
        let fill: Int
        if visible < firstCardHeight {
            fill = 1
        } else {
            fill = 1 + Int((visible - firstCardHeight) / (cardHeight + cardSpacing))
        }
        return min(7, max(fill, min(max(previousItemCount, 0), 7)))
    }

    private var cardCount: Int {
        Self.cardCount(
            screenHeight: UIScreen.main.bounds.height,
            previousItemCount: previousItemCount)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Self.cardSpacing) {
            ForEach(0..<cardCount, id: \.self) { index in
                sectionCard(index: index)
            }
        }
        .accessibilityLabel("Loading review")
    }

    /// One section-card skeleton: icon + title header with the
    /// count at the trailing end, then the inner content box —
    /// the duplicate comparison on the first card, full-width
    /// rows on the rest.
    private func sectionCard(index: Int) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                SkeletonBlock(width: 20, height: 20, cornerRadius: 6)
                // Title bar scales with the card (the loaded
                // section titles run a third to half the card
                // width), never a fixed stub.
                SkeletonTextBar(fraction: 0.42, height: 20)
                SkeletonBlock(width: 28, height: 18, cornerRadius: 6)
            }
            // Slim collapsed-section mirror (owner, Dec 16,
            // 2026 — huge cards were ugly): header + one muted
            // line, same height as a loaded collapsed section.
            SkeletonTextBar(fraction: 0.55, height: 16)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DesignTokens.surface)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .overlay(
            RoundedRectangle(cornerRadius: 14)
                .stroke(DesignTokens.border, lineWidth: 1)
        )
    }

    /// The duplicate comparison card's mirror: match line, the
    /// two side-by-side columns (label, merchant, five detail
    /// rows each — Amount / Date / Card / Source / Counts),
    /// and the equal-width two-button row at full card width.
    private var duplicateComparisonBox: some View {
        VStack(alignment: .leading, spacing: 8) {
            SkeletonTextBar(fraction: 0.55, height: 18)
            HStack(alignment: .top, spacing: 16) {
                duplicateColumn
                duplicateColumn
            }
            buttonRow
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DesignTokens.inset)
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    /// One comparison column: label line, merchant line, and
    /// the five label/value detail rows, every bar a fraction
    /// of the column width so the column reads full on iPad
    /// exactly as on iPhone.
    private var duplicateColumn: some View {
        VStack(alignment: .leading, spacing: 4) {
            SkeletonTextBar(fraction: 0.45, height: 16)
            SkeletonTextBar(fraction: 0.8, height: 18)
            ForEach(0..<5, id: \.self) { _ in
                HStack(spacing: 8) {
                    SkeletonTextBar(fraction: 0.42, height: 16)
                    SkeletonBlock(width: 52, height: 16, cornerRadius: 6)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// A following section's mirror: three full-width content
    /// rows and the button row, in the same inset box the
    /// loaded review cards use.
    private var rowsBox: some View {
        VStack(alignment: .leading, spacing: 10) {
            SkeletonTextBar(fraction: 0.92, height: 18)
            SkeletonTextBar(fraction: 0.78, height: 18)
            SkeletonTextBar(fraction: 0.64, height: 18)
            buttonRow
                .padding(.top, 2)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(DesignTokens.inset)
        .clipShape(RoundedRectangle(cornerRadius: 14))
    }

    /// The loaded cards' two equal-width buttons (Same
    /// Purchase / Separate and their kin): two blocks splitting
    /// the full inner width at the real button height, never
    /// fixed 110/90pt stubs.
    private var buttonRow: some View {
        HStack(spacing: 12) {
            SkeletonBlock(width: nil, height: 44, cornerRadius: 10)
                .frame(maxWidth: .infinity)
            SkeletonBlock(width: nil, height: 44, cornerRadius: 10)
                .frame(maxWidth: .infinity)
        }
    }
}
