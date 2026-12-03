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

    public init(viewModel: FundsViewModel, onBack: @escaping () -> Void) {
        self.viewModel = viewModel
        self.onBack = onBack
    }

    /// Build 68 (owner, Nov 23, 2026 — the Toiremorg $1 pair):
    /// translate the server's cryptic resolve refusal into plain
    /// language. The server's repoint logic expects the kept row
    /// to be a live purchase, so merging a charity+charity pair
    /// refuses with "repoint target is not a live purchase" — a
    /// sentence that says nothing to the owner. Until the server
    /// follow-up lands (the resolve path must accept a charity
    /// pair — flagged in the build 68 report), the owner sees
    /// this instead, and nothing is changed by the failed tap.
    /// Any other message passes through untouched.
    private var friendlyAlertMessage: String {
        let message = viewModel.alertMessage ?? ""
        if message.localizedCaseInsensitiveContains("repoint target is not a live purchase") {
            return "These two charity gifts can't be merged yet — the merge needs a small server update first. Nothing was changed."
        }
        return message
    }

    public var body: some View {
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
                    ReviewView(viewModel: viewModel, tab: reviewTab)
                } else {
                    ReviewPageSkeleton()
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
            Text(friendlyAlertMessage)
        }
        // Closed-week guard (owner, Dec 3, 2026 — v1): the confirm
        // alert lives here next to the failure alert (this page is
        // where the Review mutations originate).
        .closedWeekGuardAlert(confirming: viewModel)
        .task {
            await viewModel.refreshReview()
            reviewReady = true
        }
        // Build 129 (owner, Nov 30, 2026 — Abi: swipe-back does
        // nothing on Review): the system pop gesture has nothing
        // to drive on this custom subpage (hidden nav bar), and
        // the `.popSwipeBack()` UIKit fallback is unreliable here
        // — so the page carries its own edge swipe instead (see
        // `.edgeSwipeBack()`): a rightward drag from the left edge
        // pops, every time, even over the ScrollView.
        .edgeSwipeBack(onPop: onBack)
    }
}

/// Build 99 (loading audit): skeleton of the Review page while
/// `refreshReview` runs — four section cards shaped like the
/// loaded sections (white card, icon + title header, content
/// lines; the first card carries the duplicate comparison box
/// with its two buttons), so the page never first paints the
/// "All clear" card and then swaps in the real sections once
/// the fetch lands.
private struct ReviewPageSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            ForEach(0..<4, id: \.self) { index in
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 8) {
                        SkeletonBlock(width: 16, height: 16, cornerRadius: 8)
                        SkeletonBlock(width: 150, height: 17)
                        Spacer()
                        SkeletonBlock(width: 24, height: 14)
                    }
                    if index == 0 {
                        // The duplicate comparison card: a grey
                        // inner box with two text lines and two
                        // button-sized blocks.
                        VStack(alignment: .leading, spacing: 8) {
                            SkeletonBlock(width: 220, height: 14)
                            SkeletonBlock(width: 180, height: 14)
                            HStack(spacing: 12) {
                                SkeletonBlock(width: 110, height: 32, cornerRadius: 8)
                                SkeletonBlock(width: 90, height: 32, cornerRadius: 8)
                            }
                        }
                        .padding(12)
                        .background(DesignTokens.inset)
                        .clipShape(RoundedRectangle(cornerRadius: 14))
                    } else {
                        SkeletonBlock(width: 240, height: 14)
                        SkeletonBlock(width: 190, height: 14)
                    }
                }
                .padding(14)
                .background(DesignTokens.surface)
                .clipShape(RoundedRectangle(cornerRadius: 14))
                .overlay(
                    RoundedRectangle(cornerRadius: 14)
                        .stroke(DesignTokens.border, lineWidth: 1)
                )
            }
        }
        .accessibilityLabel("Loading review")
    }
}
