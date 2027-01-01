import SwiftUI
import UIKit
import UniformTypeIdentifiers
import WidgetKit
import OnBudgetKit

// MARK: - Funds tab (spec §9)
//
// Top: two balance panels side by side in the web app — stacked here,
// same face as the Home stat cards (Title + Amount only, chevron `⌄`
// bottom-right) with the same in-place expansion, except the Funds
// expansions INCLUDE action buttons (Home does not). One fund IS one
// section (owner, Nov 15, 2026; redesigned build 33; build 64:
// the header is plain white with the fund name in its own colour,
// no solid banner) and its detail — breakdown, actions, editor,
// Activity — sits below it on plain white, so each fund reads as
// one group, not a card
// with loose rows hanging below it. Spending (Weekly
// Allowance editor + Temporary Allowance), Extra Fund (Cap /
// Spent / Remaining / Pending, Activity), Charity (rate editor
// + Activity), Carried Debt (rule editor, Activity) — then
// standalone Review.
//
// Forms: one at a time; the sections below the cards hide while a
// form is open. Back returns to the Funds list (swipe-right closes
// the form too, via the navigation stack in the coordinator).
//
// Entry point for the app shell's tab bar:
//   FundsView(context: FundsContext(client:householdId:role:userId:),
//             appState: appState)
// The view model is owned here. Card expansion is the SHARED
// `appState.expandedCard` (integration, Nov 9, 2026 — the local
// `FundsExpandedCard` state is deleted): one-open-at-a-time spans
// Home + Funds. Temporary Allowance opens as a form from the
// Spending section (build 30 — the Settings Budget link is gone).

public enum FundsForm: Equatable {
    case add
    case income
    /// Temporary Allowance — opened from the Spending section,
    /// presented as a form, never duplicated in Settings.
    case temp
    /// Pay Carried Debt from the Extra Fund (build 29).
    case payDebt
    /// Pay Carried Debt from this week's allowance (owner, Dec 2,
    /// 2026 — allowance as a funding source): the money leaves
    /// the week's allowance and the debt drops by the same amount.
    case payDebtFromAllowance
    /// A one-time transfer from this week's allowance to the Extra
    /// Spending fund (owner, Dec 2, 2026 — allowance as a funding
    /// source): the fund rises immediately, unlike the weekly
    /// set-aside which lands at the week close.
    case addFromAllowance
    /// Debt management (build 70, owner Nov 24, 2026): ONE sheet
    /// for the debt — Clear Debt + Adjust Debt — replacing the
    /// separate Clear Debt form and Edit Debt sheet. The mode
    /// picks which half of the sheet opens first.
    case manageDebt(DebtManagementSheet.Mode)
}

public enum FundsMoreSection: Equatable {
    case fundActivity
    case charityActivity
    case debtActivity
    /// Week Breakdown (owner, Dec 2, 2026): the debt card's
    /// check-the-math section — how each week added up.
    case debtBreakdown

    var accessibilityID: String {
        switch self {
        case .fundActivity: return "funds.activityButton.fund"
        case .charityActivity: return "funds.activityButton.charity"
        case .debtActivity: return "funds.activityButton.debt"
        case .debtBreakdown: return "funds.breakdownButton.debt"
        }
    }
}

/// The four reorderable funds on the Funds page (build 30).
/// Raw values persist in UserDefaults under
/// `hb-fund-order-<household-UUID>`; the default order is the
/// order below (Spending first — the fund the week runs on).
public enum FundSectionID: String, CaseIterable, Identifiable {
    case spending
    case fund
    case charity
    case debt

    public var id: String { rawValue }

    public static var defaultOrder: [FundSectionID] {
        [.spending, .fund, .charity, .debt]
    }

    public var displayName: String {
        switch self {
        case .spending: return "Spending"
        case .fund: return "Extra Fund"
        case .charity: return "Charity"
        // Build 70 (owner, Nov 24, 2026): the plain word is
        // "Debt" — the old "Carried Debt" name is gone from the
        // flow. A household that stored a custom fund name
        // still sees its own name on the card (the owner can
        // rename it via the pencil); this default only names
        // the section when no custom name exists.
        case .debt: return "Debt"
        }
    }

    /// The name to SHOW (build 37 — fund rename, owner Nov 16,
    /// 2026): the household's custom name for this fund when one
    /// is stored, else the default above. The custom name is shown
    /// exactly as typed — no Title Case forcing. A blank stored
    /// value falls back to the default, so a reset is just a
    /// missing/empty key. This is the ONE resolution every view
    /// uses (Funds, Home, Transactions filters, buttons, widget),
    /// reading the same `appState.fundNames` source.
    public func displayName(customNames: [String: String]) -> String {
        if let custom = customNames[rawValue]?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }
        return displayName
    }

    /// The fund's card theme (banner colour, text colour, glyph).
    public var theme: StatCardTheme {
        switch self {
        case .spending: return .spending
        case .fund: return .fund
        case .charity: return .charity
        case .debt: return .debt
        }
    }

    /// The Funds page's expansion slot for this fund (build 46 —
    /// the simpler Home's cards and quiet rows open their fund on
    /// the Funds tab via `AppState.openFund`).
    public var expandedCard: ExpandedCard {
        switch self {
        case .spending: return .spending
        case .fund: return .fund
        case .charity: return .charity
        case .debt: return .debt
        }
    }

    /// The fund's DEFAULT Home prominence (build 46 — the simpler
    /// Home mockup, owner Nov 18, 2026): Spending is the hero,
    /// Tzedaka the clear second card, Savings and Overspent (Past)
    /// quiet rows. The stored `fund_prominence` map overrides this
    /// per fund; a missing/blank/unknown stored value falls back
    /// here, so the mockup layout is what shows until the owner
    /// changes a card.
    public var defaultProminence: FundProminence {
        switch self {
        case .spending: return .hero
        case .charity: return .card
        case .fund, .debt: return .quiet
        }
    }

    /// How this fund shows on Home (build 46): the stored
    /// prominence when one is stored and valid, else the mockup
    /// default above.
    public func prominence(customProminence: [String: String]) -> FundProminence {
        FundProminence.resolved(customProminence[rawValue], default: defaultProminence)
    }

    /// Whether this fund may be hidden from Home (build 47 —
    /// owner, Nov 19, 2026: "The only ones that stay and are
    /// built in are spending & Charity"). Only Savings and
    /// Overspent (Past) can be removed from Home and added back;
    /// Spending and Tzedaka always stay.
    public var canHideFromHome: Bool {
        FundHomeVisibility.canHide(fundKey: rawValue)
    }

    /// Whether this fund is hidden from Home under the stored
    /// map (build 47). A built-in fund is never hidden, even if
    /// a value were stored for it.
    public func isHidden(customHidden: [String: Bool]) -> Bool {
        FundHomeVisibility.isHidden(fundKey: rawValue, hiddenMap: customHidden)
    }

    /// The one-line fund description (build 42 — owner, Nov 17,
    /// 2026: descriptions live behind an info icon in the card
    /// header, not as a text line in the expanded card). The debt
    /// line is the existing text, reused verbatim; the other three
    /// are new one-liners in the same plain voice — the owner did
    /// not supply their wording, so they are easy to reword here.
    public var fundDescription: String {
        switch self {
        case .spending: return "Money for this week's spending, from the weekly allowance."
        case .fund: return "Money set aside for extra spending — add to it, or take from it when you spend."
        case .charity: return "Money set aside for charity, given away as you choose."
        case .debt: return "Money spent over past weekly allowances."
        }
    }

    /// The icon to RENDER (build 41): the stored-or-default icon
    /// when it resolves as an SF Symbol, else the theme default.
    /// The rule lives in the kit (FundIconResolver) so the test
    /// suite can pin it; the app supplies the UIImage check (the
    /// Nov 16 handshake lesson: not every SF Symbol name resolves).
    public func resolvedIconName(customIcons: [String: String]) -> String {
        FundIconResolver.resolved(
            custom: customIcons[rawValue],
            default: theme.iconName
        ) { UIImage(systemName: $0) != nil }
    }

    /// Whether the card shows its DEFAULT glyph — no valid custom
    /// icon stored. The Spending card wears the STAGE S mark
    /// (owner, Nov 29, 2026 — the AppLogo asset, as-is) exactly
    /// when this is true; a stored custom icon wins and keeps its
    /// glyph.
    public func usesDefaultIcon(customIcons: [String: String]) -> Bool {
        resolvedIconName(customIcons: customIcons) == theme.iconName
    }
}

/// Measured fund-card sizes for the reorder drag previews,
/// in a plain reference box (owner, Dec 15, 2026 — build 166
/// first-tap lag): geometry writes land here without
/// publishing, so measuring a card never invalidates the
/// Funds page. Read only when a drag preview is built.
private final class FundCardSizeStore {
    var fund: [FundSectionID: CGSize] = [:]
    var eventFund: [UUID: CGSize] = [:]
}

public struct FundsView: View {
    /// Dec 1, 2026 — Funds 15s: the view model is owned by the
    /// shell (AppShellView.ensureFundsViewModel) so it survives
    /// tab switches — the old @StateObject here was destroyed
    /// with the tab on every switch, so every Funds visit paid
    /// the full reload from skeletons.
    @ObservedObject var viewModel: FundsViewModel
    /// Shared shell state: card expansion, one-open-at-a-time
    /// across Home + Funds.
    @ObservedObject var appState: AppViewModel
    @State private var openForm: FundsForm?
    /// The fund being renamed (build 37 — fund rename, owner Nov
    /// 16, 2026): set by the Rename button in a fund's expanded
    /// detail, opens the rename sheet. Admin-only — the button is
    /// hidden for non-admins.
    @State private var renamingFund: FundSectionID?
    @State private var openMore: FundsMoreSection?
    @State private var correctingIncome: CharityIncome?
    /// The funds' order on this page (build 30 — reorderable with
    /// up/down arrows in reorder mode, build 34). Loaded per
    /// household, saved on every change.
    @State private var fundOrder: [FundSectionID] = FundSectionID.defaultOrder
    @State private var isRearranging = false
    /// The Spending Funds explainer (owner, Nov 30, 2026 —
    /// item 7): the paragraph left the page and now lives behind
    /// the ⓘ icon by the top-right + button (see rearrangeRow).
    @State private var showingEventFundsInfo = false
    /// The fund currently being dragged in reorder mode (build 41).
    /// Build 44 (owner, Nov 18, 2026): the jiggle wobble is removed
    /// — no jiggle phase state any more.
    @State private var draggingId: FundSectionID?
    /// The on-screen size of each regular fund card (owner, Nov
    /// 29, 2026 — the drag preview shrank to a small square):
    /// the preview renders at its ideal size, and a full-width
    /// card's ideal width is far narrower than its on-screen
    /// width, so the tile shrank mid-drag. Measuring each card
    /// and framing the preview to that exact size keeps the tile
    /// the same shape and size as the original.
    @State private var cardSizeStore = FundCardSizeStore()
    /// The Spending fund currently being dragged in reorder mode
    /// (owner, Nov 29, 2026 — the Spending fund cards reorder
    /// among themselves in their own section, with the same grip
    /// and the same full-size drag preview as the regular funds).
    @State private var draggingEventFundId: UUID?
    /// The on-screen size of each Spending fund card — same
    /// measured-preview fix as the regular cards above. Both
    /// live in `cardSizeStore`, a plain reference box: writing
    /// a measured size must never invalidate the page (owner,
    /// Dec 15, 2026 — build 166 first-tap lag: the @State
    /// dictionary write on the expand tap re-rendered the
    /// whole Funds page behind the tap). The drag preview
    /// reads the box at drag start, so no publishing is needed.
    /// The Remove from Savings sheet (build 42, owner Nov 17,
    /// 2026): opened by the grey-tertiary "Remove from Savings"
    /// button on the Savings card, admin only.
    @State private var showRemoveFromSavings = false
    /// The Record a Donation sheet (build 64, B3): opened by the ink
    /// outline "Record a Donation" button on the Tzedaka card, admin
    /// only. Build 68 (item 30): RecordCashGiftSheet is now the ONE
    /// compact Tzedaka sheet (Add / Record a Donation choice) in
    /// CharityIncomeForm.swift — this state only drives the
    /// presentation from the B3 button row.
    @State private var showRecordGift = false
    /// The Weekly Budget Calculator popup (build 44, owner Nov
    /// 18, 2026): opened by the "Calculate" button in the
    /// expanded Spending card.
    @State private var showCalculator = false
    /// Event spending funds (owner, Nov 28, 2026 — core): the
    /// create / edit form target, the expanded event-fund card,
    /// and the End / Delete confirms. Nil means no form open.
    @State private var eventFundForm: EventFundFormTarget?
    @State private var expandedEventFundId: UUID?
    /// Owner, Dec 14, 2026 — ended / date-expired funds leave
    /// the automatic list and sit behind this collapsed
    /// "Previous Funds" button at the bottom of Funds.
    @State private var showPreviousFunds = false
    @State private var endingEventFund: EventFund?
    @State private var deletingEventFund: EventFund?
    /// The merged Adjust This Week's Budget sheet (build 68,
    /// item 29): the ONE entry point for the one-time top-up
    /// and the temporary total on the Spending card.
    @State private var showAdjustWeeklyBudget = false
    /// The ⓘ beside each Spending breakdown row (owner, Dec 9,
    /// 2026): every row carries one, and the whole row is
    /// tappable — tapping the row or the icon opens that row's
    /// info popup, built by the shared `RowInfo` factory, so
    /// this breakdown and the Weekly Allowance sheet can never
    /// disagree.
    @State private var showingRowInfo: RowInfoContent?
    /// The surplus-destination picker (owner, Dec 9, 2026): the
    /// Debt card's "Leftover at week close" row opens it.
    @State private var showSurplusDestinationPicker = false
    /// iPad content width (build 36): the tabs read as a centered
    /// 900pt column on the regular size class.
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    public init(viewModel: FundsViewModel, appState: AppViewModel) {
        self.appState = appState
        self.viewModel = viewModel
        let context = viewModel.context
        // Loading mandate (owner, Nov 26, 2026): the stored order
        // loads HERE, synchronously, so the first paint already
        // shows the user's order — the old `.task { loadFundOrder() }`
        // painted the default order first and then re-sorted the
        // cards once the stored order landed, so the cards visibly
        // jumped. UserDefaults is synchronous, so there is no
        // loading state to gate on.
        self._fundOrder = State(initialValue: Self.storedFundOrder(householdId: context.householdId))
    }

    /// The shared view model, for Review (same data, one refresh).
    public var fundsViewModel: FundsViewModel { viewModel }

    private var isAdmin: Bool { viewModel.context.isAdmin }

    @ViewBuilder
    private var fundsScrollContent: some View {
        // Build 65: the page select lives in the shell
        // (AppShellView) now — one control for all tabs,
        // so Funds no longer renders its own.
        if let form = openForm {
            VStack(spacing: 24) {
            // The balance the open form acts on stays visible
            // above it (F-P2-12); the sections below the cards
            // stay hidden while a form is open.
            formBalanceStrip(for: form)
            switch form {
            case .add:
                AddMoneyForm(viewModel: viewModel, fundName: FundSectionID.fund.displayName(customNames: appState.fundNames), onClose: { openForm = nil })
            case .income:
                CharityIncomeForm(viewModel: viewModel, fundName: FundSectionID.charity.displayName(customNames: appState.fundNames), correcting: $correctingIncome, onClose: { openForm = nil })
            case .temp:
                TemporaryAllowanceView(viewModel: viewModel)
            case .payDebt:
                PayDebtForm(viewModel: viewModel, fundName: FundSectionID.fund.displayName(customNames: appState.fundNames), debtName: FundSectionID.debt.displayName(customNames: appState.fundNames), onClose: { openForm = nil })
            case .payDebtFromAllowance:
                PayDebtFromAllowanceForm(viewModel: viewModel, debtName: FundSectionID.debt.displayName(customNames: appState.fundNames), onClose: { openForm = nil })
            case .addFromAllowance:
                AddFromAllowanceForm(viewModel: viewModel, fundName: FundSectionID.fund.displayName(customNames: appState.fundNames), onClose: { openForm = nil })
            case .manageDebt(let mode):
                DebtManagementSheet(viewModel: viewModel, debtName: FundSectionID.debt.displayName(customNames: appState.fundNames), initialMode: mode, onClose: { openForm = nil })
            }
            }
        } else {
            // Eager feed (owner, Dec 15, 2026 — build 166 video:
            // expanding Extra Spending drew its detail OVER the
            // Tzedaka card below it). The Dec 15 lazy feed put
            // these cards in a LazyVStack: a lazy stack positions
            // each card from its CACHED height, and an expand
            // changes one card's height by hundreds of points in
            // a single tap — the next card kept its old position
            // until a scroll forced a re-measure, so the detail
            // overlapped it. There are four built-in cards plus
            // the event funds: a handful of items, nothing to
            // gain from laziness, and their heights are dynamic
            // by design. A plain VStack always lays out exact
            // heights in the same pass (the pre-166 layout), and
            // a tour target below the fold exists for its anchor
            // frame and scroll-to as well.
            VStack(spacing: 24) {
                fundsFeedContent
            }
        }
    }

    @ViewBuilder
    private var fundsFeedContent: some View {
            // While reordering, the bar lives in the pinned
            // safeAreaInset below (Done is the only way out
            // of the mode) — the in-content row is hidden so
            // it never appears twice.
            if !isRearranging {
                rearrangeRow
            }
            // Four fund sections (owner, Nov 15, 2026): each
            // fund is ONE container — its card heads the
            // block and its rules, info and transactions sit
            // inside the same card, not as loose rows below
            // it. Review is NOT here any more (build 30): it
            // lives on its own page off Transactions, with a
            // count badge on the Review button there.
            // Spending is first by default: the week's
            // allowance is the fund the week runs on
            // (build 30 — moved from Settings). The order is
            // the user's own: reorder mode moves the
            // containers with up/down arrows and remembers
            // it per household.
            ForEach(fundOrder, id: \.rawValue) { id in
                fundContainer(for: id)
            }
            // Event spending funds (owner, Nov 28, 2026 —
            // core): the active funds sit below the four
            // built-in fund cards, each a small card that
            // works like the Spending card (own allowance,
            // spent, left) — plus the Add button, the one
            // Funds-page entry point for creating a fund.
            eventFundsSection
    }

    public var body: some View {
        // Type-erased (Dec 14, 2026): the modifier chain below
        // outgrew the compiler's type-check budget when merged
        // with the Dec 14 branches.
        AnyView(fundsPage)
    }

    private var fundsPage: some View {
        // Build 74 (tour): the ScrollViewReader lets the tour
        // scroll its current target into view on step change
        // (see scrollTourAnchorIntoView).
        ScrollViewReader { proxy in
            fundsPageChain(proxy)
        }
    }

    private func fundsPageChain(_ proxy: ScrollViewProxy) -> some View {
        AnyView(fundsPageTail(proxy))
    }

    private func fundsPageBase(_ proxy: ScrollViewProxy) -> some View {
        AnyView(
            ScrollView {
            // Dec 9, 2026 (owner — the gap above the Chanuka card
            // was smaller than the gaps between the other cards):
            // every card gap on this page is 24pt — the built-in
            // cards' stack, this outer stack (which sets the gap
            // between the built-in stack and the event-fund
            // section), and the event-fund stacks below. The
            // control row above the cards shares the same 24pt
            // rhythm.
            fundsScrollContent
            .padding()
            // Owner, Nov 27, 2026 (item 1 — same as Transactions):
            // bottom content inset equal to the page-select bar's
            // height, so the last card can sit fully above the bar
            // and no card is cut off at the bar by default. The bar
            // is ~70pt on iPhone / ~75pt on iPad (56-61pt pill +
            // 12pt top + 2pt bottom, AppShellView pageSelectRow);
            // with the 16pt padding above this is 76pt of clearance
            // below the last card.
            .padding(.bottom, 60)
        }
        // Owner, Nov 30, 2026 (whole-app audit — the Filters
        // rule): dragging the page dismisses the keyboard too —
        // the inline money forms' amount fields are decimal pads
        // with no return key, so Done + drag are the two ways out.
        .scrollDismissesKeyboard(.interactively)
        // Pinned back button (owner, Nov 30, 2026 — Abi reported
        // some screens hide the back button): when a fund form is
        // open it replaces the whole page, and the back row was
        // the first row INSIDE the ScrollView — scrolling the form
        // scrolled the only way back off-screen. The safeAreaInset
        // pins it above the ScrollView; it never scrolls. The
        // inset's own background keeps scrolled content from
        // showing through it. (The Funds page itself has no back
        // button — it is a tab root — so the inset only exists
        // while a form is open.)
        .safeAreaInset(edge: .top) {
            if openForm != nil {
                // Pinned page header (owner, Nov 30, 2026 —
                // whole-app audit): the shared PinnedPageHeader
                // above the ScrollView — never as its first row.
                PinnedPageHeader(onBack: { openForm = nil })
            }
        }
        // Pinned reorder bar (owner, Nov 30, 2026 — whole-app
        // audit): Done is the only way out of reorder mode, and
        // the bar was inside the ScrollView — scrolling down
        // while reordering hid it. While reordering it pins above
        // the ScrollView (with a "Reordering" indicator); the
        // in-content row is hidden at the same time, so the bar
        // never appears twice. Gated on no open form — a form
        // replaces the page, and the form's own pinned header
        // owns the top then.
        .safeAreaInset(edge: .top) {
            if isRearranging && openForm == nil {
                HStack(spacing: 12) {
                    Text("Reordering")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DesignTokens.muted)
                    Spacer()
                    FundsSmallPrimaryButton("Done") { isRearranging = false }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(DesignTokens.background)
            }
        }
        // Build 74 (tour): scroll the current step's target into
        // view on step change — the rate editor and the fund
        // cards can sit below the fold, where the cutout would
        // point at nothing visible. Settle-aware (Nov 27, 2026 —
        // highlight fix, second attempt): the scroll re-fires
        // once the layout above the anchor has settled.
        .onChange(of: appState.tour.stepIndex) { _, _ in
            scrollTourAnchorIntoViewAfterSettle(proxy, tour: appState.tour, tab: .funds)
        }
        // Ended fund's Home banner tap (owner, Dec 14, 2026):
        // land here with Previous Funds expanded and that fund
        // open, scrolled into view. Consumed on appear, on the
        // handoff arriving, and when the funds finish loading
        // (the banner can be tapped before Funds first loads).
        .onAppear { consumePendingPreviousFund(proxy) }
        .onChange(of: appState.pendingPreviousFundId) { _, _ in
            consumePendingPreviousFund(proxy)
        }
        .onChange(of: viewModel.previousEventFunds.count) { _, _ in
            consumePendingPreviousFund(proxy)
        }
        // The tour's Calculator sheet (Nov 26, 2026 — the tour
        // walks THROUGH the Calculator): `appState.tourSheet`
        // drives `showCalculator`, but ONLY while the tour is
        // active — a manual Calculate tap while the tour is off
        // never fights this. Same best-effort note as Home's
        // Weekly-sheet sync (see syncWeeklySheetForTour).
        .onChange(of: appState.tourSheet) { _, _ in syncCalculatorForTour() }
        .onChange(of: appState.tour.stepIndex) { _, _ in syncCalculatorForTour() }
        )
    }

    private func fundsPageTail(_ proxy: ScrollViewProxy) -> some View {
        AnyView(
        fundsPageBase(proxy)
        .background(DesignTokens.background)
        // Build 36 (owner, Nov 16, 2026 — iPad): the page reads as
        // a centered 900pt column on the regular size class (see
        // mainContentWidth), never stretched edge-to-edge.
        .mainContentWidth(horizontalSizeClass: horizontalSizeClass)
        // Build 36 (owner, Nov 16, 2026 — iPad): fund-editor
        // success messages ("Default charity rate saved…") rendered
        // INLINE inside the card, mid-screen, through the Funds-
        // local toast overlay — not at the bottom. They now go
        // through the ONE root top toast (ContentView
        // .toastOverlay, the standing rule: top popup only, auto-
        // dismiss ~4s, green badge treatment): when the view model
        // raises a success toast, forward it to appState and clear
        // the local one. Errors still use the alert below. The
        // local FundsToastOverlay stays for the Review page, which
        // has no appState to forward to.
        .onChange(of: viewModel.toast) { _, newValue in
            if let toast = newValue {
                appState.showToast(toast.message, kind: toast.kind)
                viewModel.toast = nil
            }
        }
        .alert(
            viewModel.alertTitle ?? "Could Not Complete",
            isPresented: Binding(
                get: { viewModel.alertMessage != nil },
                set: { if !$0 { viewModel.alertMessage = nil; viewModel.alertTitle = nil } }
            )
        ) {
            Button(TitleCase.apply(to: "Close"), role: .cancel) {}
        } message: {
            Text(viewModel.alertMessage ?? "")
        }
        // Closed-week guard (owner, Dec 3, 2026 — v1): the confirm
        // alert lives here next to the failure alert.
        .closedWeekGuardAlert(confirming: viewModel)
        // Rename popup (build 37 — fund rename, owner Nov 16,
        // 2026; build 41 — it is now the combined edit sheet: the
        // pencil opens it for the name AND the icon; build 43,
        // item 17 — full-screen cover, not a detent sheet): a fund's
        // Rename button sets `renamingFund`. On a successful save
        // the shared `appState.fundNames` / `appState.fundIcons`
        // are refreshed from the RPC results, so the new name and
        // icon update everywhere at once (Funds, Home).
        .fullScreenCover(item: $renamingFund) { section in
            RenameFundSheet(
                section: section,
                currentName: section.displayName(customNames: appState.fundNames),
                currentIcon: appState.fundIcons[section.rawValue] ?? "",
                currentProminence: section.prominence(customProminence: appState.fundProminence),
                currentHidden: section.isHidden(customHidden: appState.fundHidden),
                viewModel: viewModel,
                onSaved: { names in
                    appState.fundNames = names
                    // Build 40 (owner, Nov 16, 2026): the new name
                    // must show on the WIDGET too when updated — e.g.
                    // "Charity left" reads "Tzedaka left" after the
                    // rename. The snapshot is normally rewritten on
                    // a Home refresh, but a rename happens on Funds
                    // and the widget may update first — so push the
                    // new names into the STORED snapshot now (the
                    // numbers are unchanged by a rename) and reload
                    // the widget timeline, so the next widget update
                    // shows the new name without waiting for Home.
                    if let snapshot = WidgetSnapshotStore.read() {
                        WidgetSnapshotStore.write(snapshot.withFundNames(names))
                        // Build 54: gated — a rename changes the
                        // snapshot's fund names, so this reloads;
                        // a no-op rename does not burn the budget.
                        appState.reloadWidgetTimelinesIfSnapshotChanged()
                    }
                },
                onIconsSaved: { icons in
                    appState.fundIcons = icons
                },
                onProminenceSaved: { map in
                    appState.fundProminence = map
                },
                onHiddenSaved: { map in
                    appState.fundHidden = map
                },
                onClose: { renamingFund = nil }
            )
        }
        .sheet(item: $eventFundForm) { target in
            EventFundFormSheet(
                target: target,
                viewModel: viewModel,
                onClose: { eventFundForm = nil }
            )
        }
        // End confirm (owner, Nov 28, 2026 — core): ending is a
        // status change, not a delete — the unspent cap disappears
        // with the card and already-tagged purchases stay as they
        // were. The two buttons are different colours (blue
        // primary, grey tertiary) — never two alike.
        .alert(
            "End This Spending Fund?",
            isPresented: Binding(
                get: { endingEventFund != nil },
                set: { if !$0 { endingEventFund = nil } }
            ),
            presenting: endingEventFund
        ) { fund in
            // Audit (funds, Dec 1, 2026): ending is destructive —
            // the unspent allowance disappears — so the confirm
            // carries the destructive role like Delete below it.
            // A plain system-alert button renders blue, so without
            // the role both buttons read the same colour.
            Button("End Fund", role: .destructive) {
                Task { _ = await viewModel.endEventFund(fund) }
                endingEventFund = nil
            }
            Button("Keep It", role: .cancel) { endingEventFund = nil }
        } message: { fund in
            Text("“\(fund.name)” ends. Its unspent allowance disappears with the card — purchases already on it stay as they were.")
        }
        // Delete confirm (owner, Nov 28, 2026 — core): deleting
        // untags the fund's purchases back to regular spending
        // first — the dialog says so. Delete is the standard
        // destructive red; Keep It is the cancel role.
        // Surplus destination (owner, Dec 9, 2026): deleting the
        // fund the leftover goes to is blocked server-side until
        // the setting moves away — so when this fund IS the
        // current surplus destination, the dialog says the delete
        // also moves that setting back to Pay down debt.
        .alert(
            "Delete This Spending Fund?",
            isPresented: Binding(
                get: { deletingEventFund != nil },
                set: { if !$0 { deletingEventFund = nil } }
            ),
            presenting: deletingEventFund
        ) { fund in
            Button("Delete", role: .destructive) {
                Task { _ = await viewModel.deleteEventFund(fund) }
                deletingEventFund = nil
            }
            Button("Keep It", role: .cancel) { deletingEventFund = nil }
        } message: { fund in
            if viewModel.surplusDestination == .eventFund && viewModel.surplusDestinationFundId == fund.id {
                Text("“\(fund.name)” is deleted and its purchases move back to regular spending. It is also where your leftover goes at week close — deleting it moves that setting back to Pay down debt.")
            } else {
                Text("“\(fund.name)” is deleted and its purchases move back to regular spending.")
            }
        }
        .task {
            // Build 43 (owner, Nov 17, 2026 — item 16): the view
            // model composes toasts/alerts with the funds' CURRENT
            // display names, so it reads the same `appState.fundNames`
            // source as the views — synced here and on every rename
            // below.
            viewModel.fundNames = appState.fundNames
            // Dec 1, 2026 — Funds 15s: the guarded entry — a
            // revisit within 60s of a good load shows the cached
            // cards at once instead of paying the full reload.
            // Pull-to-refresh below still calls the full refresh().
            await viewModel.refreshIfNeeded()
        }
        .onAppear {
            // Owner, Nov 29, 2026 — refresh the event funds when
            // the Funds tab appears: the `.task` above loads once,
            // so a fund created on another device (or a load that
            // failed the first time) would otherwise sit stale
            // until a pull-to-refresh or restart. Guarded on
            // `eventFundsReady` so the first appear doesn't
            // double-load — the task owns that one.
            if viewModel.eventFundsReady {
                Task { await viewModel.refreshEventFunds() }
            }
        }
        .onChange(of: appState.fundNames) { _, names in
            viewModel.fundNames = names
        }
        .onChange(of: fundOrder) { _, _ in
            saveFundOrder()
        }
        // Leaving reorder mode clears the drag state. Build 44
        // (owner, Nov 18, 2026): the jiggle wobble is removed, so
        // there is no jiggle driver here any more — the cards sit
        // still in reorder mode.
        .onChange(of: isRearranging) { _, rearranging in
            if !rearranging {
                draggingId = nil
                draggingEventFundId = nil
            }
        }
        .refreshable {
            await viewModel.refresh()
        }
        )
    }

    /// Reorder / Done, above the funds (build 30). Reorder mode
    /// shows up/down arrows above each fund's card; Done exits and
    /// the order is already saved. The Reorder button keeps the
    /// 3-LINES (hamburger / drag-handle) glyph (build 41, owner,
    /// Nov 16, 2026). Build 44 (owner, Nov 18, 2026): the Reorder
    /// button is the ONLY way to enter reorder mode — the
    /// long-press-on-a-card entry is removed, so the cards never
    /// jiggle.
    /// Owner, Nov 29, 2026 — the top-right is two small ICON
    /// buttons, no text: [reorder] [+] — cleaner, nicer, simpler.
    /// Reorder is icon-only (the word is gone); the "+" adds a
    /// new Spending fund (admin only, same action as the old
    /// full-width "Add New Fund" button below the cards, which
    /// is removed). Both are compact 36pt squares in the app's
    /// existing small-button treatments — Reorder solid primary
    /// blue (white icon), "+" tertiary grey (ink icon) — so they
    /// are distinct from each other and from the fund card
    /// buttons, and the same size. In reorder mode only Done
    /// shows (adding while reordering would confuse the order).
    private var rearrangeRow: some View {
        HStack(spacing: 12) {
            Spacer()
            // Owner, Nov 29, 2026 — the Reorder button rendered
            // fully while the fund cards above were still loading
            // skeletons. The whole page reveals on `cardsReady`
            // (see eventFundsSection): until then the buttons'
            // place is a skeleton of the same size, so nothing
            // jumps when the cards land.
            if viewModel.cardsReady {
                if isRearranging {
                    FundsSmallPrimaryButton("Done") { isRearranging = false }
                } else {
                    Button { isRearranging = true } label: {
                        Image(systemName: "line.3.horizontal")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .background(DesignTokens.primaryFill)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Reorder Funds")
                    .accessibilityIdentifier("funds.reorder")
                    if isAdmin {
                        Button { eventFundForm = .create } label: {
                            Image(systemName: "plus")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(DesignTokens.ink)
                                .frame(width: 36, height: 36)
                                .background(DesignTokens.tertiary)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Add New Fund")
                        .accessibilityIdentifier("funds.addNewFund")
                        // Walkthrough anchor (Dec 17, 2026):
                        // the Add an Event Fund step.
                        .tourAnchor(.addEventFund, tour: appState.tour)
                        .id(TourAnchor.addEventFund)
                    }
                    // Owner, Nov 30, 2026 (item 7): the Spending
                    // Funds explainer paragraph left the page — it
                    // now lives behind this ⓘ (standing rule:
                    // explanations hide behind an info icon).
                    // Shown for everyone, not admin-gated: members
                    // see the funds too. Owner, Dec 1, 2026: the
                    // ⓘ sits at the END of the row, after the +
                    // button — the two action buttons sit together
                    // and the info no longer splits them.
                    Button { showingEventFundsInfo = true } label: {
                        Image(systemName: "info.circle")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(DesignTokens.primary)
                            .hitArea44()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("About Spending Funds")
                    .accessibilityIdentifier("funds.spendingFundsInfo")
                    .alert("Spending Funds", isPresented: $showingEventFundsInfo) {
                        Button("OK", role: .cancel) {}
                    } message: {
                        Text("Set aside a spending allowance for one occasion — an anniversary, a holiday, a vacation — so its purchases don't eat your weekly spending.")
                    }
                }
            } else {
                // Reorder 36 + gap 12 + add 36 + gap 12 + info ~29
                // (admin) — the skeleton matches the loaded row so
                // nothing jumps when the cards land.
                SkeletonBlock(width: isAdmin ? 125 : 77, height: 36, cornerRadius: 8)
            }
        }
    }

    /// The user's fund order, per household (build 30): Spending,
    /// Extra Fund, Charity, Carried Debt by default; a stored order
    /// with anything missing or extra is ignored, not repaired
    /// into a wrong order. Read synchronously in `init` (see there)
    /// so the first paint already shows it.
    private static func storedFundOrder(householdId: UUID) -> [FundSectionID] {
        let key = "hb-fund-order-\(householdId.uuidString)"
        guard let raw = UserDefaults.standard.array(forKey: key) as? [String] else { return FundSectionID.defaultOrder }
        let ids = raw.compactMap { FundSectionID(rawValue: $0) }
        guard Set(ids) == Set(FundSectionID.allCases), ids.count == FundSectionID.allCases.count else { return FundSectionID.defaultOrder }
        return ids
    }

    private var fundOrderKey: String {
        "hb-fund-order-\(viewModel.context.householdId.uuidString)"
    }

    private func saveFundOrder() {
        UserDefaults.standard.set(fundOrder.map(\.rawValue), forKey: fundOrderKey)
    }

    /// The balance the open form acts on, kept visible above the
    /// form while it is open (F-P2-12): Add Money keeps its split
    /// preview in the form AND the current Cap / Remaining here;
    /// Charity Income shows charity Available; Temporary Allowance
    /// shows the current base.
    /// Build 77 (owner, Nov 25, 2026): the loading skeleton
    /// blocks are larger (200x20, was 160x16) — the small
    /// boxes read as too small while loading.
    @ViewBuilder
    private func formBalanceStrip(for form: FundsForm) -> some View {
        switch form {
        case .add:
            FundsCard {
                VStack(alignment: .leading, spacing: 8) {
                    if viewModel.fundSummary != nil {
                        FundsBreakdownRow("Cap", value: MoneyFormat.formatCents(viewModel.savingsCapCents), isNegative: viewModel.savingsCapCents < 0)
                        FundsBreakdownRow("Remaining", value: MoneyFormat.formatCents(viewModel.savingsRemainingCents), isNegative: viewModel.savingsRemainingCents < 0)
                    } else if let error = viewModel.fundError {
                        FundsErrorBox(error)
                    } else {
                        SkeletonTextBar(fraction: 0.72, height: 20)
                    }
                }
            }
        case .income:
            FundsCard {
                VStack(alignment: .leading, spacing: 8) {
                    if let summary = viewModel.charitySummary {
                        FundsBreakdownRow("Available", value: MoneyFormat.formatCents(summary.remainingCents), isNegative: summary.remainingCents < 0)
                        FundsBreakdownRow("Given", value: MoneyFormat.formatCents(summary.givenCents))
                    } else if let error = viewModel.charityError {
                        FundsErrorBox(error)
                    } else {
                        SkeletonTextBar(fraction: 0.72, height: 20)
                    }
                }
            }
        case .temp:
            FundsCard {
                VStack(alignment: .leading, spacing: 8) {
                    if let base = viewModel.baseAllowanceCents {
                        FundsBreakdownRow("Current weekly allowance", value: MoneyFormat.formatCents(base))
                    } else if let error = viewModel.allowanceError {
                        FundsErrorBox(error)
                    } else {
                        SkeletonTextBar(fraction: 0.72, height: 20)
                    }
                }
            }
        case .payDebt:
            FundsCard {
                VStack(alignment: .leading, spacing: 8) {
                    if let debt = viewModel.debtBalanceCents {
                        FundsBreakdownRow(FundSectionID.debt.displayName(customNames: appState.fundNames), value: MoneyFormat.formatCents(debt))
                    } else if let error = viewModel.debtError {
                        FundsErrorBox(error)
                    } else {
                        SkeletonTextBar(fraction: 0.72, height: 20)
                    }
                    if let summary = viewModel.fundSummary {
                        FundsBreakdownRow("Available in \(FundSectionID.fund.displayName(customNames: appState.fundNames))", value: MoneyFormat.formatCents(summary.availableCents), isNegative: summary.availableCents < 0)
                    } else if let error = viewModel.fundError {
                        FundsErrorBox(error)
                    } else {
                        // Loading mandate (owner, Nov 26, 2026):
                        // the row below must hold its space — the
                        // old bare `if let` left the strip one row
                        // short until the fund summary landed, so
                        // the form below it jumped down a row.
                        SkeletonTextBar(fraction: 0.72, height: 20)
                    }
                }
            }
        case .manageDebt:
            FundsCard {
                VStack(alignment: .leading, spacing: 8) {
                    if let debt = viewModel.debtBalanceCents {
                        FundsBreakdownRow(FundSectionID.debt.displayName(customNames: appState.fundNames), value: MoneyFormat.formatCents(debt))
                    } else if let error = viewModel.debtError {
                        FundsErrorBox(error)
                    } else {
                        SkeletonTextBar(fraction: 0.72, height: 20)
                    }
                }
            }
        case .payDebtFromAllowance:
            FundsCard {
                VStack(alignment: .leading, spacing: 8) {
                    if let debt = viewModel.debtBalanceCents {
                        FundsBreakdownRow(FundSectionID.debt.displayName(customNames: appState.fundNames), value: MoneyFormat.formatCents(debt))
                    } else if let error = viewModel.debtError {
                        FundsErrorBox(error)
                    } else {
                        SkeletonTextBar(fraction: 0.72, height: 20)
                    }
                    if let available = viewModel.debtWeek?.availableCents {
                        FundsBreakdownRow("This Week's Allowance", value: MoneyFormat.formatCents(available), isNegative: available < 0)
                    } else if let error = viewModel.debtError {
                        FundsErrorBox(error)
                    } else {
                        SkeletonTextBar(fraction: 0.72, height: 20)
                    }
                }
            }
        case .addFromAllowance:
            FundsCard {
                VStack(alignment: .leading, spacing: 8) {
                    if viewModel.fundSummary != nil {
                        FundsBreakdownRow("Cap", value: MoneyFormat.formatCents(viewModel.savingsCapCents), isNegative: viewModel.savingsCapCents < 0)
                        FundsBreakdownRow("Remaining", value: MoneyFormat.formatCents(viewModel.savingsRemainingCents), isNegative: viewModel.savingsRemainingCents < 0)
                    } else if let error = viewModel.fundError {
                        FundsErrorBox(error)
                    } else {
                        SkeletonTextBar(fraction: 0.72, height: 20)
                    }
                    if let available = viewModel.debtWeek?.availableCents {
                        FundsBreakdownRow("This Week's Allowance", value: MoneyFormat.formatCents(available), isNegative: available < 0)
                    } else if let error = viewModel.debtError {
                        FundsErrorBox(error)
                    } else {
                        SkeletonTextBar(fraction: 0.72, height: 20)
                    }
                }
            }
        }
    }

    // MARK: - Spending card (§9.1, build 30)
    //
    // The weekly budget fund (moved from the Settings Budget card):
    // the face is what's LEFT to spend this week — the same
    // Available figure as the Home hero (`WeekResult.availableCents`:
    // this week's total allowance less what was spent) — NOT the
    // total allowance (build 42, owner Nov 17, 2026: the face
    // showed $400.00, the Total, while $74.78 was already spent).
    // The breakdown still reconciles with the Total row: Base ±
    // Temporary increase/decrease − Debt Payment − Set Aside = Total
    // (the set-aside row appears only when one is set, owner Dec 2,
    // 2026 — spec §3.9). The Weekly Allowance editor + Temporary
    // Allowance live INSIDE the section (build 33): the banner heads
    // the section and the detail sits below it on plain white, so the
    // whole thing reads as one group — the editor used to sit below
    // the card, outside it.

    /// The spending-funds block below the four built-in fund
    /// cards: one small card per active fund (own allowance,
    /// spent, left — exactly like the Spending card), in the SAME
    /// list as the other funds, same card treatment — no separate
    /// section, no header (owner, Nov 30, 2026: the "Spending
    /// Funds" label above the cards goes; the earlier decision
    /// only ever renamed the section from "Event Funds" and
    /// matched the card, the header itself stayed until now).
    /// No active funds yet: nothing renders (the explainer lives
    /// behind the ⓘ by the top-right + button). Adding a fund
    /// lives in the top-right "+" beside Reorder (owner, Nov 29,
    /// 2026) — the old full-width "Add New Fund" button below
    /// the cards is gone.
    /// While the funds are still loading, skeletons shaped like
    /// the cards (no "Loading…" text).
    private var eventFundsSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            // Owner, Nov 29, 2026 — the section rendered fully
            // while the four built-in fund cards above were still
            // loading skeletons. The whole page reveals on
            // `cardsReady`: until then this section stays a
            // skeleton, like the cards. Its own `eventFundsReady`
            // still gates the data (a slow funds load shows the
            // skeleton, never a false empty state).
            if !viewModel.eventFundsReady || !viewModel.cardsReady {
                // Owner, Nov 29, 2026 — the section used to load as
                // plain grey bars (FundsDetailSkeleton: three rows
                // + a button block, no card shape at all), while the
                // four regular fund cards load as proper card
                // skeletons. Now it loads as the SAME card skeleton
                // as a regular fund card — a FundsExpandableCard in
                // its loading state (skeleton icon + title + amount
                // in the white card with its shadow), one per
                // last-known active fund, so the page does not shift
                // when the cards land.
                VStack(spacing: 24) {
                    ForEach(0..<viewModel.lastKnownActiveEventFundCount, id: \.self) { _ in
                        FundsExpandableCard(
                            title: "Spending Fund",
                            amountText: "",
                            isExpanded: false,
                            isLoading: true,
                            theme: .spending,
                            iconName: "tag.fill",
                            accessibilityLabel: "Loading spending funds",
                            onToggle: {}
                        ) {
                            EmptyView()
                        }
                    }
                }
            } else if let error = viewModel.eventFundsError {
                // Owner, Nov 29, 2026 — a failed funds load must
                // never render as the empty "Add New Fund" state:
                // a failed fetch looks exactly like "no funds".
                // The error says so out loud, with a retry.
                FundsErrorBox(error)
                FundsTertiaryButton("Try Again") {
                    Task { await viewModel.refreshEventFunds(force: true) }
                }
            } else if viewModel.activeEventFunds.isEmpty && viewModel.previousEventFunds.isEmpty {
                // Owner, Nov 30, 2026 (item 7): no paragraph here
                // any more — the explainer lives behind the ⓘ by
                // the top-right + button (see rearrangeRow) — and
                // no heading either (owner, Nov 30, 2026: the
                // section header goes; the cards sit inline with
                // the rest). Nothing renders until a fund exists.
                EmptyView()
            } else {
                VStack(spacing: 24) {
                    ForEach(Array(viewModel.activeEventFunds.enumerated()), id: \.element.id) { index, fund in
                        eventFundContainer(fund)
                            // Walkthrough anchor (Dec 17, 2026):
                            // the first event fund card (the demo
                            // Family Trip fund).
                            .tourAnchor(index == 0 ? .eventFundCard : nil, tour: appState.tour)
                            .id(index == 0 ? TourAnchor.eventFundCard : nil)
                    }
                    // Owner, Dec 14, 2026: once a fund's time
                    // slot is closed it leaves the automatic
                    // list; previous funds sit behind this
                    // collapsed button at the bottom instead.
                    // No previous funds, no button. The loading
                    // skeleton above deliberately has no button
                    // either — the count is unknown until load,
                    // and a guessed button would jump the page.
                    if !viewModel.previousEventFunds.isEmpty {
                        previousFundsSection
                    }
                }
            }
        }
    }

    /// The collapsed "Previous Funds" group (owner, Dec 14,
    /// 2026): one full-width button naming the count, chevron
    /// showing state, expanding to the ended funds' cards with
    /// their final figures and existing actions. Same header
    /// treatment as the funds' Activity rows (inset fill,
    /// hairline border, brand-blue glyph + chevron). Previous
    /// cards do not reorder and carry no Show-on-Home toggle —
    /// Home never shows a previous fund, so the toggle would
    /// promise something that cannot happen; the stored
    /// hide/show map itself is untouched.
    private var previousFundsSection: some View {
        VStack(alignment: .leading, spacing: 24) {
            Button {
                showPreviousFunds.toggle()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(DesignTokens.primary)
                    Text("Previous Funds (\(viewModel.previousEventFunds.count))")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(DesignTokens.ink)
                        .lineLimit(1)
                    Spacer()
                    Image(systemName: "chevron.down")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DesignTokens.primary)
                        .rotationEffect(.degrees(showPreviousFunds ? 180 : 0))
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity)
                .background(DesignTokens.inset)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(DesignTokens.border, lineWidth: 1)
                )
                .contentShape(Rectangle())
            }
            .buttonStyle(DimOnPressButtonStyle())
            .accessibilityIdentifier("funds.previousFunds")
            .accessibilityLabel("Previous Funds, \(viewModel.previousEventFunds.count) funds")
            .accessibilityValue(showPreviousFunds ? "Expanded" : "Collapsed")
            if showPreviousFunds {
                ForEach(viewModel.previousEventFunds) { fund in
                    eventFundCard(fund, isPrevious: true)
                        .id(fund.id)
                }
            }
        }
    }

    /// Consume the ended-fund banner handoff (owner, Dec 14,
    /// 2026): expand Previous Funds, open that fund, scroll it
    /// into view. Waits until the fund is actually in the
    /// previous list (Funds may not have loaded yet when the
    /// banner is tapped); the handoff stays pending until then.
    private func consumePendingPreviousFund(_ proxy: ScrollViewProxy) {
        guard let id = appState.pendingPreviousFundId,
              viewModel.previousEventFunds.contains(where: { $0.id == id }) else { return }
        appState.pendingPreviousFundId = nil
        showPreviousFunds = true
        expandedEventFundId = id
        // Let the section expand and lay out before scrolling.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
            withAnimation(.easeInOut(duration: 0.25)) {
                proxy.scrollTo(id, anchor: .top)
            }
        }
    }

    /// One Spending fund card, wrapped for reorder mode (owner,
    /// Nov 29, 2026): the Spending fund cards reorder among
    /// themselves in their own section — the FundSectionID order
    /// cannot hold them (they are dynamic, not a fixed enum), so
    /// they carry their own drag/drop + stored order (FundsViewModel
    /// `moveEventFund` / `hb-event-fund-order`). Same behaviour as
    /// the regular funds: the drag grip shows in reorder mode (the
    /// card gets `isReorderMode`, so its info icon hides), the
    /// preview is a full-size tile framed to the measured card
    /// size (no shrink), and the dragged card leaves a dashed
    /// drop slot where it was — one visible tile, no ghost.
    /// Drag is reorder-mode only, so a normal scroll never starts
    /// one; the order saves on every move.
    private func eventFundContainer(_ fund: EventFund) -> some View {
        eventFundCard(fund)
            .opacity(draggingEventFundId == fund.id ? 0 : 1)
            .overlay {
                if draggingEventFundId == fund.id {
                    RoundedRectangle(cornerRadius: 12)
                        .strokeBorder(DesignTokens.muted, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
                }
            }
            .onGeometryChange(for: CGSize.self, of: { $0.size }) { size in
                // Owner, Dec 15, 2026 (build 166 first-tap lag):
                // the measured size only feeds the reorder drag
                // preview. It writes into the non-publishing
                // cardSizeStore box, so measuring on every layout
                // — including the expand tap itself — never
                // invalidates or re-renders the page.
                cardSizeStore.eventFund[fund.id] = size
            }
            .if(isRearranging) { view in
                view
                    .onDrag {
                        draggingEventFundId = fund.id
                        return NSItemProvider(object: fund.id.uuidString as NSString)
                    } preview: {
                        eventFundCard(fund)
                            .frame(width: cardSizeStore.eventFund[fund.id]?.width, height: cardSizeStore.eventFund[fund.id]?.height)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                    }
                    .onDrop(of: [.text], delegate: EventFundReorderDropDelegate(
                        draggingId: $draggingEventFundId,
                        targetId: fund.id,
                        onMove: { draggedId, targetId in
                            withAnimation(.easeInOut(duration: 0.2)) {
                                viewModel.moveEventFund(from: draggedId, to: targetId)
                            }
                        }
                    ))
            }
    }

    /// One Spending fund card: the face shows what is LEFT of the
    /// cap (like the Spending card's Available), the expanded
    /// detail shows Allowance / Spent / Left plus the duration.
    /// Dec 9, 2026 (owner — the Chanuka card hid a $104.08
    /// overspend): when the fund is over its cap the face shows
    /// the plain negative number in the standard error red
    /// (never "$0.00"; owner, Dec 14, 2026 — minus sign, no
    /// "over by"), and the detail's Left row goes negative
    /// in red to match.
    /// Admin-only Edit / End / Delete live in the detail: Edit
    /// is the primary blue, End the ink outline, Delete the
    /// standard destructive red text (no fill) — three buttons,
    /// three different treatments (standing button rule).
    private func eventFundCard(_ fund: EventFund, isPrevious: Bool = false) -> some View {
        let spent = viewModel.eventFundSpentCents(fund)
        let left = fund.leftCents(spent: spent)
        let headline = fund.cardHeadline(spent: spent)
        return FundsExpandableCard(
            title: fund.name,
            amountText: headline.amountText,
            amountColor: headline.isOver ? DesignTokens.errorText : nil,
            isExpanded: expandedEventFundId == fund.id,
            isLoading: !viewModel.eventFundsReady,
            theme: .spending,
            // Owner, Nov 29, 2026 — a Spending fund is NOT a
            // calendar: the tag reads as a custom spending fund
            // and is distinct from Past Weeks' calendar (Home)
            // and from the Spending card's S mark. The same icon
            // on the Home fund card, so the two match.
            iconName: "tag.fill",
            // Owner, Nov 29, 2026 — in reorder mode the card
            // behaves like the four regular funds: the info icon
            // hides and the drag grip shows (FundsExpandableCard
            // renders the grip when isReorderMode is true). The
            // info icon + description still work in normal mode.
            isReorderMode: isRearranging && !isPrevious,
            accessibilityLabel: "\(fund.name), \(headline.amountText) \(headline.suffix)",
            onToggle: {
                expandedEventFundId = expandedEventFundId == fund.id ? nil : fund.id
            },
            fundDescription: "A one-time allowance for \(fund.name). Purchases on this fund count against it, not against weekly spending. Unspent allowance disappears when the fund ends.",
            // Build 140 (owner, Dec 2, 2026 — per-fund hide/show):
            // event funds get the same Show on Home toggle the
            // fixed cards have (admin-only, like Edit / End /
            // Delete). Stored as "event:<fund-uuid>" in the same
            // fund_hidden map; default VISIBLE.
            showHomeVisibility: isAdmin && !isPrevious,
            isHiddenFromHome: FundHomeVisibility.isEventFundHidden(fundId: fund.id, hiddenMap: appState.fundHidden),
            onSetHiddenFromHome: { hidden in
                Task {
                    if let map = await viewModel.setEventFundHidden(fund: fund, hidden: hidden) {
                        appState.fundHidden = map
                    }
                }
            },
        ) {
            if !viewModel.eventFundsReady {
                FundsDetailSkeleton()
            } else {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 12) {
                        FundsBreakdownRow("Allowance", value: MoneyFormat.formatCents(fund.amountCents))
                        FundsBreakdownRow("Spent", value: MoneyFormat.formatCents(spent))
                        // Dec 9, 2026 (owner — the Chanuka card hid
                        // a $104.08 overspend): when the fund is
                        // over its cap the Left row reads $0.00 and
                        // says nothing — show the overspend in red
                        // instead, so the detail agrees with the
                        // card face. Owner, Dec 14, 2026: the Left
                        // row itself goes negative ("-$104.08"),
                        // no "over by" wording anywhere.
                        if headline.isOver {
                            FundsBreakdownRow("Left", value: MoneyFormat.formatCents(-fund.overspendCents(spent: spent)), isNegative: true)
                        } else {
                            FundsBreakdownRow("Left", value: MoneyFormat.formatCents(left))
                        }
                        // Clock (owner, Nov 30, 2026 — the spending
                        // fund is temporary): a small clock on the
                        // Duration row, before the word, where the
                        // time limit is already stated. Same muted
                        // colour as the card's other row glyphs, no
                        // new text, no new line. The COLLAPSED card
                        // is untouched — name + amount only, same
                        // height and layout as the other funds.
                        FundsBreakdownRow("Duration", value: fund.durationLabel, icon: "clock")
                    }
                    // Dec 5, 2026 (Item C, Half 2): "Show
                    // Transactions" — the fund's rows, prefiltered
                    // on the Transactions page (rows stay editable
                    // there). Every role: viewing transactions
                    // needs no admin gate. The grey tertiary is the
                    // distinct treatment here — the admin group
                    // below already holds the primary (Edit Fund),
                    // the ink outline (End Fund) and the danger
                    // outline (Delete), so a second blue button
                    // would break the button rule.
                    FundsTertiaryButton("Show Transactions") {
                        appState.showFundTransactions(.eventFund(id: fund.id, name: fund.name))
                    }
                    .accessibilityIdentifier("funds.event-fund.showTransactions")
                    if isAdmin {
                        Divider()
                        VStack(alignment: .leading, spacing: 12) {
                            FundsPrimaryButton("Edit Fund") { eventFundForm = .edit(fund) }
                            HStack(spacing: 12) {
                                FundsInkOutlineButton("End Fund") { endingEventFund = fund }
                                // Delete is a red OUTLINE button
                                // (owner, Nov 30, 2026 — the bare
                                // red text did not read as a button
                                // beside Edit Fund and End Fund):
                                // same outline shape as End Fund,
                                // in the standard destructive red.
                                // Never the soft-red fill, which
                                // read as a second pale button
                                // beside End Fund. The maxWidth
                                // frame centres it in its half, so
                                // the row keeps the two equal
                                // halves.
                                FundsDangerOutlineButton("Delete") { deletingEventFund = fund }
                                    .frame(maxWidth: .infinity)
                            }
                        }
                    }
                }
            }
        }
        .accessibilityIdentifier("funds.event-fund-\(fund.id.uuidString)")
    }

    private var spendingCard: some View {
        FundsExpandableCard(
            title: FundSectionID.spending.displayName(customNames: appState.fundNames),
            amountText: spendingFaceText,
            isExpanded: appState.expandedCard == .spending,
            amountIsStatus: spendingFaceCents == nil,
            // Build 42 (owner, Nov 17, 2026): the ONE page-ready
            // gate — `!cardsReady` — not this card's own data.
            // Gating on the card's own figures let the first card
            // to load reveal while the others still showed
            // skeletons (a partial page). Every card uses this
            // same condition, so all four reveal together; a failed
            // load still flips `cardsReady` (the view model awaits
            // success-or-failure), so the card shows its error box,
            // never a skeleton forever.
            isLoading: !viewModel.cardsReady,
            theme: .spending,
            iconName: FundSectionID.spending.resolvedIconName(customIcons: appState.fundIcons),
            // Owner, Nov 29, 2026: the Spending card wears the
            // STAGE S mark (the AppLogo asset, as-is) — unless a
            // custom icon was picked for it, which keeps its glyph.
            iconImage: FundSectionID.spending.usesDefaultIcon(customIcons: appState.fundIcons) ? Image("AppLogo") : nil,
            isReorderMode: isRearranging,
            accessibilityLabel: spendingAccessibilityLabel,
            onToggle: { toggleCard(.spending) },
            // Pencil by the name (owner, Nov 16, 2026 — build 40):
            // admin-only, opens the rename sheet. The full-width
            // Rename button in the detail is gone.
            isAdmin: isAdmin,
            onRename: { renamingFund = .spending },
            fundDescription: FundSectionID.spending.fundDescription,
        ) {
            if !viewModel.cardsReady {
                // The page has not revealed yet: skeletons shaped
                // like the breakdown rows, no "Loading…" text
                // (owner loading language, Nov 12, 2026) — even if
                // this card's own figures already arrived, the
                // detail stays hidden until every card is ready.
                FundsDetailSkeleton()
            } else if let error = viewModel.allowanceError ?? viewModel.debtError {
                // The face needs the week's figures (compute-week),
                // so a debt-load failure fails this card too — the
                // face shows the static grey block and the detail
                // carries the error box.
                FundsErrorBox(error)
            } else if viewModel.baseAllowanceCents != nil {
                // Build 36 (owner, Nov 16, 2026): the expanded
                // detail felt cramped — the breakdown rows sit 12pt
                // apart (was 8) and the blocks 16pt apart (was 12),
                // so the rows and the buttons breathe. Same
                // treatment on all four fund cards.
                VStack(alignment: .leading, spacing: 20) {
                    // Dec 9, 2026 — Funds seven-row alignment
                    // (owner): the SAME seven rows as the Weekly
                    // Allowance sheet, from the SAME
                    // `WeekResult.sheetRows` — so the two can never
                    // disagree again. The old reconciliation (Base
                    // / Top Ups / Temporary / Returned / Less Debt
                    // / Set Aside / From Allowance / Total) listed
                    // every action as its own line; the sheet
                    // replaced it with fixed NET rows, and this
                    // card now reads the same way, from the set
                    // allowance down to the Balance. The
                    // Set Aside split lives in the ⓘ popup, not
                    // under the row — the same as the sheet.
                    VStack(alignment: .leading, spacing: 12) {
                        // Enumerated, not indices-then-subscript
                        // (Dec 16, 2026 — Spending card expand
                        // lag): the old shape re-evaluated the
                        // computed `spendingBreakdownRows` once
                        // per row inside the tap's render. This
                        // evaluates it once.
                        ForEach(Array(spendingBreakdownRows.enumerated()), id: \.offset) { _, row in
                            // Owner, Dec 9, 2026: every row carries
                            // the same ⓘ, and the whole row is
                            // tappable — the icon signals it. The ⓘ
                            // sits before the label (owner, Dec 14,
                            // 2026) — the same rule as the Weekly
                            // sheet. The ⓘ is an
                            // InfoGlyphButton: its 44×44 tap area
                            // lives in an overlay, so every row
                            // stays one line of text tall and all
                            // rows are exactly the same height.
                            FundsBreakdownRow(row.label, value: row.value, isNegative: row.isNegative,
                                              isEmphasized: row.isSubtotal, detail: row.detail, onInfo: {
                                showingRowInfo = RowInfo.content(label: row.label, value: row.value, week: viewModel.debtWeek, fundNames: appState.fundNames)
                            })
                            .contentShape(Rectangle())
                            .onTapGesture {
                                showingRowInfo = RowInfo.content(label: row.label, value: row.value, week: viewModel.debtWeek, fundNames: appState.fundNames)
                            }
                        }
                    }
                    .sheet(item: $showingRowInfo) { content in
                        RowInfoSheet(content: content) { showingRowInfo = nil }
                    }
                    Divider()
                    // Build 68 (item 29): "Calculate" sits with
                    // the ONE merged entry point at the bottom of
                    // the card — Calculate, then "Adjust This
                    // Week's Budget" (the old Top Up Budget and
                    // Set Temporary Allowance buttons are gone).
                    // The calculator sheet itself is unchanged and
                    // the button stays visible to every role
                    // (local-only, suggestion-only).
                    SpendingAllowanceSection(viewModel: viewModel, bare: true, onCalculate: { showCalculator = true }, tour: appState.tour) {
                        showAdjustWeeklyBudget = true
                    }
                    // Build 68 (item 29): the merged sheet holds
                    // the Add / Set Total choice; the old separate
                    // Top Up popup and Set This Week's Budget sheet
                    // have no entry point on this card any more.
                    .sheet(isPresented: $showAdjustWeeklyBudget) {
                        AdjustWeeklyBudgetSheet(viewModel: viewModel, onClose: { showAdjustWeeklyBudget = false })
                    }
                    // Build 68 (item 9): the Calculator is a
                    // fitted sheet (detents live in the sheet
                    // itself), not a full-screen cover — the
                    // content is a ScrollView, so it works in a
                    // compact popup on iPad.
                    // Build 67: the Calculator reads its recurring
                    // costs from the tagged expenses (this page's
                    // view model loads them) — the LIVE ones only,
                    // so an expense in the Trash stops counting
                    // at once.
                    .sheet(isPresented: $showCalculator) {
                        WeeklyBudgetCalculatorSheet(
                            householdId: viewModel.context.householdId,
                            charityName: FundSectionID.charity.displayName(customNames: appState.fundNames),
                            fundName: FundSectionID.fund.displayName(customNames: appState.fundNames),
                            viewModel: viewModel,
                            appState: appState,
                            onClose: { showCalculator = false }
                        )
                    }
                    // Dec 5, 2026 (Item C, Half 2): "Show
                    // Transactions" — this fund's rows (the Spending
                    // filter, all time), prefiltered on the
                    // Transactions page. Every role. The grey
                    // tertiary is the third distinct treatment after
                    // the primary Calculate and the ink-outline
                    // Adjust above, so no two buttons in this card
                    // share a colour or look.
                    FundsTertiaryButton("Show Transactions") {
                        appState.showFundTransactions(.spending)
                    }
                    .accessibilityIdentifier("funds.spending.showTransactions")
                }
            } else {
                // Unreachable once the page is ready — every load
                // sets its figures or its error — kept as a safe
                // fallback rather than a blank detail.
                FundsDetailSkeleton()
            }
        }
        .accessibilityIdentifier("funds.spending")
    }

    /// What's left to spend this week (build 42, owner Nov 17,
    /// 2026): the Home hero's Available figure —
    /// `WeekResult.availableCents`, this week's total allowance
    /// less what was spent. Nil while the week's figures are
    /// unknown — there is no fallback to the stored base, because
    /// the base IS the Total, and showing it here was the bug
    /// ($400.00 face with $74.78 already spent).
    private var spendingFaceCents: Int? {
        viewModel.debtWeek?.availableCents
    }

    /// The Spending breakdown's rows (owner, Dec 9, 2026 — Funds
    /// seven-row alignment): the SAME seven rows as the Weekly
    /// Allowance sheet, from the SAME `WeekResult.sheetRows` —
    /// so the two can never disagree again. Signed rows print
    /// their sign so the calculation adds up on sight. Purchases
    /// is a count, not money — same row
    /// shape, no dollar sign (owner, Nov 14, 2026). Empty while
    /// the week's figures are unknown.
    private var spendingBreakdownRows: [(label: String, value: String, detail: String?, isSubtotal: Bool, isNegative: Bool)] {
        guard let week = viewModel.debtWeek else { return [] }
        return FundsSpendingRows.rows(
            week: week,
            baseAllowanceCents: viewModel.baseAllowanceCents,
            purchases: viewModel.purchasesThisWeek
        )
    }

    private var spendingFaceText: String {
        guard let cents = spendingFaceCents else {
            return ""
        }
        return MoneyFormat.formatCents(cents)
    }

    private var spendingAccessibilityLabel: String {
        let name = FundSectionID.spending.displayName(customNames: appState.fundNames)
        guard let cents = spendingFaceCents else {
            return "\(name), could not load allowance, show breakdown"
        }
        return "\(name), \(MoneyFormat.formatCents(cents)) left this week, show breakdown"
    }

    // MARK: - Extra Fund card (§9.1)

    /// The Weekly Set-Aside editor on the Extra Spending fund's
    /// own card (owner, Dec 9, 2026 — "where is the switch?"):
    /// the same On/Off + amount + Apply editor the Spending card
    /// carries, so the switch is where the user is looking at the
    /// fund. The Home Extra Spending card tap lands here
    /// (AppState.openFund expands this card), so there is no
    /// separate Home popup to put it in — this card IS the
    /// destination. The old location stays: the Spending card's
    /// editor and the Calculator's section are kept, because the
    /// set-aside comes off the allowance and the Spending card is
    /// where the allowance lives. All three read the same stored
    /// setting (`weeklySetAsideCents` / `weeklySetAsideOn`) and
    /// save through the same `saveWeeklySetAside` RPC, which
    /// updates the published values at once — so toggling in one
    /// place reflects in the others immediately, and the three can
    /// never disagree. Members see the setting read-only, like the
    /// Spending card's member rows.
    public struct ExtraFundSetAsideSection: View {
        @ObservedObject public var viewModel: FundsViewModel
        public let fundNames: [String: String]

        /// The pending amount + mode (same draft pattern as the
        /// Spending card's editor): synced from the stored values
        /// on appear and whenever they change, and only becoming
        /// the stored values on Apply.
        @State private var setAsideText = ""
        @State private var setAsideError: String?
        @State private var setAsideOnSelection = true
        @State private var showingSetAsideInfo = false

        public init(viewModel: FundsViewModel, fundNames: [String: String] = [:]) {
            self.viewModel = viewModel
            self.fundNames = fundNames
        }

        private var isAdmin: Bool { viewModel.context.isAdmin }
        private var fundName: String { viewModel.fundName }
        private var savedSetAside: Int? { viewModel.weeklySetAsideCents }

        private var setAsideCents: Int? {
            MoneyFormat.parseDollarsStrict(setAsideText)
        }

        private var setAsideDiffers: Bool {
            let amountDiffers: Bool
            if let pending = setAsideCents, let saved = savedSetAside {
                amountDiffers = pending != saved
            } else {
                amountDiffers = false
            }
            // A mode flip is a change too, even when the amount is
            // untouched (owner, Dec 3, 2026 — set-aside redesign,
            // Model B).
            return amountDiffers || setAsideOnSelection != viewModel.weeklySetAsideOn
        }

        private var setAsideStatusLine: String? {
            SetAsideStatusLine.line(
                savedCents: savedSetAside,
                setAsideOn: viewModel.weeklySetAsideOn,
                week: viewModel.debtWeek
            )
        }

        private var setAsideTakesEffectLine: String? {
            SetAsideTakesEffectLine.line(
                pendingCents: setAsideCents,
                pendingOn: setAsideOnSelection,
                savedCents: savedSetAside,
                savedOn: viewModel.weeklySetAsideOn,
                fundName: fundName
            )
        }

        private func syncSetAsideField() {
            if let saved = savedSetAside {
                setAsideText = String(format: "%.2f", Double(saved) / 100)
            }
            setAsideOnSelection = viewModel.weeklySetAsideOn
        }

        public var body: some View {
            Group {
                if isAdmin {
                    if savedSetAside != nil {
                        setAsideEditor
                    } else {
                        // The skeleton while unloaded, never a $0
                        // field — an Apply on a $0 guess would
                        // overwrite a real saved value.
                        VStack(alignment: .leading, spacing: 12) {
                            SkeletonBlock(height: 20)
                            SkeletonBlock(height: 52)
                        }
                    }
                } else if let saved = savedSetAside {
                    VStack(alignment: .leading, spacing: 12) {
                        FundsBreakdownRow(
                            "Weekly Set-Aside",
                            value: "\(MoneyFormat.formatCents(saved)) · \(viewModel.weeklySetAsideOn ? "On" : "Off")"
                        )
                        FundsMuted("Only the admin can change the weekly set-aside.")
                    }
                }
            }
            .accessibilityIdentifier("funds.extraFund.setAside")
            .onAppear { syncSetAsideField() }
            .onChange(of: savedSetAside) { _, _ in syncSetAsideField() }
            .onChange(of: viewModel.weeklySetAsideOn) { _, _ in syncSetAsideField() }
        }

        /// The weekly set-aside editor: the same shape as the
        /// Spending card's editor (label on its own line, On/Off
        /// picker above the $ field + Apply, 52pt). Off pauses the
        /// automatic amount — the amount stays saved, and manual
        /// moves still work. The field stays editable while off
        /// (no greyed-out fields) and Apply saves amount + mode
        /// together.
        private var setAsideEditor: some View {
            VStack(alignment: .leading, spacing: 12) {
                InfoFirstLabel(glyphSize: 14,
                               action: { showingSetAsideInfo = true },
                               accessibilityLabel: "About the weekly set-aside") {
                    Text("Weekly Set-Aside")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DesignTokens.ink)
                }
                SquarishPicker(
                    [(true, "On"), (false, "Off")],
                    selection: $setAsideOnSelection
                )
                HStack(spacing: 10) {
                    DollarTextField(text: $setAsideText, placeholder: "0.00", maxWidth: .infinity, minHeight: 52)
                    FundsEditorPrimaryButton("Apply") {
                        setAsideSaveTapped()
                    }
                    .frame(minHeight: 52)
                }
                // This week's status: the target and what already
                // moved toward it, so the amount reads as a target,
                // not a second deduction.
                if let line = setAsideStatusLine {
                    FundsMuted(line)
                }
                // The takes-effect line: only while the pending
                // amount or mode differs from the saved values.
                if let line = setAsideTakesEffectLine {
                    FundsMuted(line)
                }
                if setAsideCents == nil {
                    FundsMuted("Enter a valid amount (empty is not 0).")
                }
                if let setAsideError {
                    FundsErrorBox(setAsideError)
                }
            }
            .alert(TitleCase.apply(to: "Weekly Set-Aside"), isPresented: $showingSetAsideInfo) {
                Button("OK") {}
            } message: {
                Text("This comes off your weekly allowance and goes to \(fundName). It's the same amount here, under Spending, and in the Calculator. Turn it off to pause it (the amount stays saved); changes start next week.")
            }
        }

        private func setAsideSaveTapped() {
            guard let cents = setAsideCents, cents >= 0 else {
                setAsideError = "Enter a valid amount (empty is not 0)."
                return
            }
            guard setAsideDiffers else {
                setAsideError = "That is already the amount set aside for \(fundName)."
                return
            }
            setAsideError = nil
            Task {
                if await viewModel.saveWeeklySetAside(cents, modeOn: setAsideOnSelection) {
                    viewModel.toast = Toast(message: "\(fundName) amount saved.", kind: .success)
                }
            }
        }
    }

    private var fundCard: some View {
        FundsExpandableCard(
            title: FundSectionID.fund.displayName(customNames: appState.fundNames),
            amountText: fundFaceText,
            isExpanded: appState.expandedCard == .fund,
            amountIsStatus: viewModel.fundSummary == nil,
            // Build 42 (owner, Nov 17, 2026): the ONE page-ready
            // gate — `!cardsReady` (see spendingCard). A fast card
            // must not reveal while the others still show skeletons.
            isLoading: !viewModel.cardsReady,
            theme: .fund,
            iconName: FundSectionID.fund.resolvedIconName(customIcons: appState.fundIcons),
            isReorderMode: isRearranging,
            accessibilityLabel: fundAccessibilityLabel,
            onToggle: { toggleCard(.fund) },
            // Pencil by the name (owner, Nov 16, 2026 — build 40):
            // admin-only, opens the rename sheet. The full-width
            // Rename button in the detail is gone.
            isAdmin: isAdmin,
            onRename: { renamingFund = .fund },
            fundDescription: FundSectionID.fund.fundDescription,
            // Build 68 (item 26): Show on Home lives INSIDE the
            // card (FundsExpandableCard), not in a floating row
            // below it.
            showHomeVisibility: FundSectionID.fund.canHideFromHome,
            isHiddenFromHome: FundSectionID.fund.isHidden(customHidden: appState.fundHidden),
            onSetHiddenFromHome: { hidden in
                Task {
                    if let map = await viewModel.setFundHidden(section: .fund, hidden: hidden) {
                        appState.fundHidden = map
                    }
                }
            },
        ) {
            if !viewModel.cardsReady {
                // The page has not revealed yet: skeletons shaped
                // like the breakdown rows (see spendingCard).
                FundsDetailSkeleton()
            } else if let error = viewModel.fundError {
                FundsErrorBox(error)
            } else if viewModel.fundSummary != nil {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 12) {
                        // Owner, Dec 1, 2026 (Savings is a
                        // spending fund): the card reads Cap /
                        // Spent / Remaining / Pending. Cap is the
                        // ledger sum — the size of the pot.
                        // Remaining is Cap minus Spent and CAN go
                        // negative (tagging beyond the cap is
                        // allowed), so it is not floored at zero.
                        FundsBreakdownRow(
                            "Cap",
                            value: MoneyFormat.formatCents(viewModel.savingsCapCents),
                            isNegative: viewModel.savingsCapCents < 0
                        )
                        FundsBreakdownRow("Spent", value: MoneyFormat.formatCents(viewModel.savingsSpentCents))
                        FundsBreakdownRow(
                            "Remaining",
                            value: MoneyFormat.formatCents(viewModel.savingsRemainingCents),
                            isNegative: viewModel.savingsRemainingCents < 0
                        )
                        // Pending (build 42, owner Nov 17, 2026 —
                        // the $650 live bug): pending releases +
                        // held weeks PLUS pending top-ups
                        // (`savingsPendingCents`). Pending top-ups
                        // used to sit only on a separate
                        // "Pending Top-Ups" row, so Pending read
                        // $0.00 while $650 was on its way in. The
                        // separate row is gone — it would
                        // double-present the same money.
                        FundsBreakdownRow("Pending", value: MoneyFormat.formatCents(viewModel.savingsPendingCents))
                    }
                    // Weekly Set-Aside (owner, Dec 9, 2026 —
                    // "where is the switch?"): the On/Off switch
                    // and amount live on the fund's own page, right
                    // under its Cap / Spent / Remaining / Pending
                    // — the fund card is also where a tap on the
                    // Home Extra Spending card lands.
                    ExtraFundSetAsideSection(viewModel: viewModel, fundNames: appState.fundNames)
                        // Walkthrough anchor (Dec 17, 2026): the
                        // Weekly Set-Aside editor itself.
                        .tourAnchor(.extraSetAside, tour: appState.tour)
                        .id(TourAnchor.extraSetAside)
                    // Two buttons, full width, primary first,
                    // grey tertiary second (the two-button-row
                    // order, Nov 4, 2026 — no two adjacent share
                    // a colour). Owner, Nov 17, 2026 (build 42):
                    // the old Spend button + the old cash-spent
                    // section are ONE button now — "Take Money Out"
                    // (build 56, owner Nov 22, 2026: renamed from
                    // "Remove from Savings" — plain language,
                    // parallel to "Add Money").
                    // Both did the same thing (money out of the
                    // fund, no transaction row) and the pale middle
                    // button of a three-button row is gone with
                    // them. The button opens the remove sheet,
                    // which lowers the cap by the amount — and
                    // refuses when the amount exceeds what is left
                    // (owner, Dec 1, 2026 — Savings is a spending
                    // fund; the old Available → Pending → debt
                    // waterfall is gone).
                    if isAdmin {
                        VStack(alignment: .leading, spacing: 12) {
                            FundsPrimaryButton("Add Money") { openForm = .add }
                            // Add from Allowance (owner, Dec 2,
                            // 2026 — allowance as a funding source):
                            // a one-time transfer from this week's
                            // allowance into the fund — the fund
                            // rises immediately, unlike the weekly
                            // set-aside. The ink outline is the
                            // third distinct treatment in this
                            // group (solid blue Add Money, grey
                            // Take Money Out).
                            FundsInkOutlineButton("Add from Allowance") { openForm = .addFromAllowance }
                            FundsTertiaryButton("Take Money Out") { showRemoveFromSavings = true }
                                .accessibilityIdentifier("funds.removeFromSavings")
                                // Build 43 (owner, Nov 17, 2026 — item 17):
                                // full-screen cover, not a detent sheet.
                                .fullScreenCover(isPresented: $showRemoveFromSavings) {
                                    RemoveFromSavingsSheet(
                                        viewModel: viewModel,
                                        fundName: FundSectionID.fund.displayName(customNames: appState.fundNames),
                                        debtName: FundSectionID.debt.displayName(customNames: appState.fundNames),
                                        onClose: { showRemoveFromSavings = false }
                                    )
                                }
                        }
                        // Walkthrough anchor (Nov 26, 2026): the
                        // Savings actions — Add Money + Take Money
                        // Out. Admin-only, so the step is skipped
                        // for members (see isSkippable).
                        .tourAnchor(.savingsActions, tour: appState.tour)
                        .id(TourAnchor.savingsActions)
                    }
                    // Dec 5, 2026 (Item C, Half 2): "Show
                    // Transactions" — this fund's rows (the Extra
                    // Fund filter), prefiltered on the Transactions
                    // page. Every role — it sits outside the admin
                    // block above. Dec 6, 2026: blue outline, NOT
                    // the grey tertiary — "Take Money Out" above
                    // is grey, and two identical grey buttons with
                    // only a Divider between them still read as
                    // one control (owner, Dec 6). The blue outline
                    // is the fourth distinct treatment after Add
                    // Money (solid blue), Add from Allowance (ink
                    // outline) and Take Money Out (grey).
                    Divider()
                    FundsBlueOutlineButton("Show Transactions") {
                        appState.showFundTransactions(.extraFund)
                    }
                    .accessibilityIdentifier("funds.extraFund.showTransactions")
                    Divider()
                    fundActivitySection
                }
            } else {
                // Loading inside the expanded card: skeleton rows
                // shaped like the breakdown rows, no "Loading…"
                // text (owner loading language, Nov 12, 2026).
                FundsDetailSkeleton()
            }
        }
        .accessibilityIdentifier("funds.extraFund")
    }

    /// Face text is only rendered when loaded: loading shows the
    /// shimmer amount block, failure the static grey block — never
    /// a "Loading…" line or a bare "—" in amount type. Owner,
    /// Dec 1, 2026 (Savings is a spending fund): the face is what
    /// is left to spend — Remaining, not Available.
    private var fundFaceText: String {
        guard viewModel.fundSummary != nil else {
            return ""
        }
        return MoneyFormat.formatCents(viewModel.savingsRemainingCents)
    }

    private var fundAccessibilityLabel: String {
        let name = FundSectionID.fund.displayName(customNames: appState.fundNames)
        guard viewModel.fundSummary != nil else {
            return "\(name), could not load balances, show breakdown"
        }
        let word = isAdmin ? "left to spend" : "left"
        if viewModel.savingsPendingCents > 0 {
            return "\(name), \(MoneyFormat.formatCents(viewModel.savingsRemainingCents)) \(word), \(MoneyFormat.formatCents(viewModel.savingsPendingCents)) pending, show breakdown"
        }
        return "\(name), \(MoneyFormat.formatCents(viewModel.savingsRemainingCents)) \(word), show breakdown"
    }

    // MARK: - Charity card (§9.1)

    private var charityCard: some View {
        FundsExpandableCard(
            title: FundSectionID.charity.displayName(customNames: appState.fundNames),
            amountText: charityFaceText,
            isExpanded: appState.expandedCard == .charity,
            // Build 64 (F-16): the face is a status (static grey
            // block) when the transactions load failed too — the
            // charity summary's pending-gift figure derives from
            // `allTransactions`, so a failed transactions load
            // would leave Available overstated (pending gifts not
            // deducted). A failed load shows an error state, never
            // a wrong number.
            amountIsStatus: viewModel.charitySummary == nil || viewModel.transactionsError != nil,
            // Build 42 (owner, Nov 17, 2026): the ONE page-ready
            // gate — `!cardsReady` (see spendingCard).
            isLoading: !viewModel.cardsReady,
            theme: .charity,
            iconName: FundSectionID.charity.resolvedIconName(customIcons: appState.fundIcons),
            isReorderMode: isRearranging,
            accessibilityLabel: charityAccessibilityLabel,
            onToggle: { toggleCard(.charity) },
            // Pencil by the name (owner, Nov 16, 2026 — build 40):
            // admin-only, opens the rename sheet. The full-width
            // Rename button in the detail is gone.
            isAdmin: isAdmin,
            onRename: { renamingFund = .charity },
            fundDescription: FundSectionID.charity.fundDescription,
        ) {
            if !viewModel.cardsReady {
                // The page has not revealed yet: skeletons shaped
                // like the breakdown rows (see spendingCard).
                FundsDetailSkeleton()
            } else if let error = viewModel.charityError ?? viewModel.transactionsError {
                // Build 64 (F-16): a failed transactions load
                // fails this card too — its pending-gift figure
                // comes from that load, so the summary cannot be
                // trusted without it. Error state, never $0 and
                // never an overstated Available.
                FundsErrorBox(error)
            } else if let summary = viewModel.charitySummary {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 12) {
                        FundsBreakdownRow("Available", value: MoneyFormat.formatCents(summary.remainingCents))
                        FundsBreakdownRow("Given", value: MoneyFormat.formatCents(summary.givenCents))
                        // Pending gifts are computed but were never shown,
                        // so Available looked wrong until gifts post
                        // (F-P2-11).
                        if summary.pendingGiftCents > 0 {
                            FundsBreakdownRow("Pending gifts", value: MoneyFormat.formatCents(summary.pendingGiftCents))
                        }
                        FundsBreakdownRow("Total", value: MoneyFormat.formatCents(summary.committedCents))
                    }
                    // Walkthrough anchor (Dec 17, 2026): the
                    // Available / Given / Pending / Total
                    // breakdown the income step explains.
                    .tourAnchor(.charityBreakdown, tour: appState.tour)
                    .id(TourAnchor.charityBreakdown)
                    // Nov 26, 2026 (owner — Given did not match
                    // the Transactions Tzedaka filter total): Given
                    // includes off-card cash gifts, which have no
                    // transaction row, and the filter total counts
                    // pending gifts too, so it is HIGHER than Given
                    // (filter = Given − cash + Pending). Say so here,
                    // only when there is an off-card gift — the
                    // numbers themselves are unchanged.
                    if summary.cashGiftCents > 0 {
                        Text("Given includes \(MoneyFormat.formatCents(summary.cashGiftCents)) given off-card, with no transaction row — and the Transactions list total counts pending gifts too, so it is higher than Given.")
                            .font(.system(size: 13))
                            .foregroundStyle(DesignTokens.muted)
                    }
                    // Build 56 (owner, Nov 22, 2026): the Default
                    // Tzedaka Rate sits ABOVE the buttons now —
                    // right after the breakdown, like the Spending
                    // and Overspent cards, where the fields already
                    // sit above the buttons.
                    Divider()
                    VStack(alignment: .leading, spacing: 0) {
                        CharityRateSection(viewModel: viewModel, bare: true, fundNames: appState.fundNames)
                    }
                    // Walkthrough anchor (build 48): the rate
                    // editor — "change the rate — set it to 0%
                    // to pause giving" (build 74: no Off switch).
                    // Nov 28, 2026 (tour highlight FALLBACK): this
                    // anchor reports a VALUE-based frame
                    // (GeometryReader + TourAnchorFrameKey — the v2
                    // mechanism), not an anchorPreference — the
                    // shell overlay receives nothing for
                    // .charityRules through TourAnchorKey
                    // (diagnostic runs 46082844316 and 46086053282;
                    // the leaf move onto a Button inside the
                    // section did not arrive either). One child +
                    // spacing 0 sizes exactly to the section, so
                    // the cutout lands on the same rect.
                    .tourFrame(.charityRules, tour: appState.tour)
                    .tourAnchor(.charityRules, tour: appState.tour)
                    .id(TourAnchor.charityRules)
                    // Build 37 (owner, Nov 16, 2026): the grey
                    // "Close" button is gone — the card already
                    // collapses by tapping its header/chevron, so
                    // the button was redundant clutter.
                    // Build 64 (C-3 B3, owner Nov 23, 2026): ONE
                    // solid-blue primary full-width on top ("Add
                    // to Tzedaka"), then "Record a Donation" (ink
                    // outline) below it. Build 65 (owner, Nov 23,
                    // 2026 — item 8): "Record Income" is gone from
                    // this card — recording income is an income
                    // action, not a charity action — it lives in
                    // the "+ Add" flow now (AddTransactionView),
                    // which presents the same CharityIncomeForm.
                    // The correction flow is untouched: Correct in
                    // Activity still opens the form via .income.
                    // Build 66 (owner, Nov 23, 2026): "Record a
                    // Gift" is renamed "Record a Donation",
                    // cross app — same action, same sheet.
                    if isAdmin {
                        VStack(alignment: .leading, spacing: 12) {
                            AddToCharitySection(
                                viewModel: viewModel,
                                fundName: FundSectionID.charity.displayName(customNames: appState.fundNames)
                            )
                            // Owner, Nov 16, 2026 (build 40):
                            // record a cash donation given off-card
                            // — Available decreases, Given
                            // increases, Total unchanged, NO
                            // transaction row. The sheet still
                            // lives in CharityIncomeForm.swift
                            // (RecordCashGiftSheet); the button
                            // here is the B3 ink outline, and
                            // RecordCashGiftSection (pale) is no
                            // longer used on this card.
                            FundsInkOutlineButton("Record a Donation", isLarge: true) {
                                showRecordGift = true
                            }
                            .accessibilityIdentifier("funds.recordCashGift")
                            // Build 68 (item 30): RecordCashGiftSheet
                            // is now the single compact Tzedaka sheet
                            // (Add / Record a Donation choice), so it
                            // presents as a fitted sheet, not a
                            // full-screen cover.
                            .sheet(isPresented: $showRecordGift) {
                                RecordCashGiftSheet(
                                    viewModel: viewModel,
                                    fundName: FundSectionID.charity.displayName(customNames: appState.fundNames),
                                    onClose: { showRecordGift = false }
                                )
                            }
                        }
                        // Walkthrough anchor (Nov 26, 2026 refresh):
                        // the Tzedaka action buttons — Add to
                        // Tzedaka (solid blue) + Record a Donation
                        // (ink outline). Admin-only row: the step
                        // is skipped for members (see isSkippable).
                        .tourAnchor(.charityActions, tour: appState.tour)
                        .id(TourAnchor.charityActions)
                    }
                    // Dec 5, 2026 (Item C, Half 2): "Show
                    // Transactions" — this fund's rows (the Tzedaka
                    // filter), prefiltered on the Transactions page.
                    // Every role — it sits outside the admin block
                    // above. The grey tertiary is the third distinct
                    // treatment after the primary Add to Tzedaka and
                    // the ink-outline Record a Donation, so no two
                    // buttons in this card share a colour or look.
                    FundsTertiaryButton("Show Transactions") {
                        appState.showFundTransactions(.tzedaka)
                    }
                    .accessibilityIdentifier("funds.charity.showTransactions")
                    Divider()
                    charityActivitySection
                }
            } else {
                FundsDetailSkeleton()
            }
        }
        .accessibilityIdentifier("funds.charity")
    }

    private var charityFaceText: String {
        guard let summary = viewModel.charitySummary else {
            return ""
        }
        return MoneyFormat.formatCents(summary.remainingCents)
    }

    private var charityAccessibilityLabel: String {
        let name = FundSectionID.charity.displayName(customNames: appState.fundNames)
        guard let summary = viewModel.charitySummary else {
            return "\(name), could not load, show breakdown"
        }
        if summary.committedCents == 0 && summary.givenCents == 0 {
            return "\(name), no charity tracked yet, show breakdown"
        }
        if summary.remainingCents < 0 {
            return "\(name), ahead by \(MoneyFormat.formatCents(-summary.remainingCents)), show breakdown"
        }
        return "\(name), \(MoneyFormat.formatCents(summary.remainingCents)) remaining, \(MoneyFormat.formatCents(summary.givenCents)) given, \(MoneyFormat.formatCents(summary.committedCents)) committed, show breakdown"
    }

    // MARK: - Carried Debt card (§9.1, build 29)
    //
    // The third fund section (owner, Nov 15, 2026): the debt
    // balance, what it is from, the rule in effect, and its actions.
    // The face is the current balance D, in ink on the white card
    // (build 64, B2 — the black banner is gone).

    private var debtCard: some View {
        FundsExpandableCard(
            title: FundSectionID.debt.displayName(customNames: appState.fundNames),
            amountText: debtFaceText,
            isExpanded: appState.expandedCard == .debt,
            amountIsStatus: viewModel.debtWeek == nil,
            // Build 42 (owner, Nov 17, 2026): the ONE page-ready
            // gate — `!cardsReady` (see spendingCard).
            isLoading: !viewModel.cardsReady,
            theme: .debt,
            iconName: FundSectionID.debt.resolvedIconName(customIcons: appState.fundIcons),
            isReorderMode: isRearranging,
            accessibilityLabel: debtAccessibilityLabel,
            onToggle: { toggleCard(.debt) },
            // Pencil by the name (owner, Nov 16, 2026 — build 40):
            // admin-only, opens the rename sheet. The full-width
            // Rename button in the detail is gone.
            isAdmin: isAdmin,
            onRename: { renamingFund = .debt },
            fundDescription: FundSectionID.debt.fundDescription,
            // Build 68 (item 26): Show on Home lives INSIDE the
            // card (FundsExpandableCard), not in a floating row
            // below it.
            showHomeVisibility: FundSectionID.debt.canHideFromHome,
            isHiddenFromHome: FundSectionID.debt.isHidden(customHidden: appState.fundHidden),
            onSetHiddenFromHome: { hidden in
                Task {
                    if let map = await viewModel.setFundHidden(section: .debt, hidden: hidden) {
                        appState.fundHidden = map
                    }
                }
            },
        ) {
            if !viewModel.cardsReady {
                // The page has not revealed yet: skeletons shaped
                // like the breakdown rows (see spendingCard).
                FundsDetailSkeleton()
            } else if let error = viewModel.debtError {
                FundsErrorBox(error)
            } else if let week = viewModel.debtWeek {
                VStack(alignment: .leading, spacing: 20) {
                    VStack(alignment: .leading, spacing: 12) {
                        // Build 42 (owner, Nov 17, 2026): the
                        // "Money spent over past weekly
                        // allowances." description line is gone
                        // from here — it lives behind the ⓘ in
                        // the card header now.
                        if let payment = week.debtPaymentCents {
                            // Dec 2, 2026 (owner: "no indication of
                            // what it was in the beginning of the
                            // week"): the debt the week opened with —
                            // the last closed week's outgoing debt —
                            // so the drop to the current balance is
                            // visible. Hidden until a week has
                            // closed; never a $0 that would be wrong.
                            if let start = viewModel.debtWeekStartCents {
                                FundsBreakdownRow("\(FundSectionID.debt.displayName(customNames: appState.fundNames)) at Start of Week", value: MoneyFormat.formatCents(start))
                            }
                            FundsBreakdownRow("This Week's Payment", value: MoneyFormat.formatCents(payment))
                            FundsBreakdownRow("Remaining After This Week", value: MoneyFormat.formatCents(max(0, week.carriedDebtCents - payment)))
                        } else {
                            // Old server: the payment is unknown, so only
                            // the balance shows — never a $0 that would be wrong.
                            FundsBreakdownRow(FundSectionID.debt.displayName(customNames: appState.fundNames), value: MoneyFormat.formatCents(week.carriedDebtCents))
                        }
                    }
                    // Build 42 (owner, Nov 17, 2026 — debt card
                    // section order): the Debt Repayment Rule
                    // comes BEFORE the action buttons — Balances
                    // → Rule → Actions → Activity & Transactions.
                    Divider()
                    VStack(alignment: .leading, spacing: 0) {
                        DebtRuleSection(viewModel: viewModel, bare: true, fundNames: appState.fundNames)
                    }
                    // Walkthrough anchor (Nov 26, 2026): the Debt
                    // Repayment Rule — percent / fixed / off / all. Lives
                    // inside the expanded Debt card (goToStep
                    // expands it for this step). Nov 28, 2026 (tour
                    // highlight FALLBACK): this anchor reports a
                    // VALUE-based frame (GeometryReader +
                    // TourAnchorFrameKey — the v2 mechanism), not an
                    // anchorPreference — the shell overlay receives
                    // nothing for .debtRule through TourAnchorKey
                    // (diagnostic runs 46082844316 and 46086053282;
                    // the leaf move onto a Button inside the section
                    // did not arrive either). One child + spacing 0
                    // sizes exactly to the section, so the cutout
                    // lands on the same rect.
                    .tourFrame(.debtRule, tour: appState.tour)
                    .tourAnchor(.debtRule, tour: appState.tour)
                    .id(TourAnchor.debtRule)
                    Divider()
                    // Leftover at week close (owner, Dec 9, 2026 —
                    // surplus destination): ONE row, details behind
                    // the tap — the Debt card must not get
                    // claustrophobic. The close-time surplus-to-debt
                    // step is unchanged; this is where the REMAINDER
                    // goes when it releases. Admin-only (the RPC is
                    // admin-only); the choice applies from the next
                    // week that closes, said plainly under the row.
                    if isAdmin {
                        surplusDestinationRow
                            // Walkthrough anchor (Dec 17, 2026):
                            // where leftover money goes.
                            .tourAnchor(.surplusChoice, tour: appState.tour)
                            .id(TourAnchor.surplusChoice)
                    }
                    Divider()
                    // Three actions cannot sit side by side on an
                    // iPhone — their labels wrap (owner button
                    // audit, build 33). A vertical stack, full
                    // width. Owner, Nov 29, 2026: the hierarchy is
                    // Apply (the MAIN button, solid primary blue —
                    // it lives in the rule section above, below the
                    // amount field) → Pay from Savings (SECONDARY)
                    // → ONE button for Adjust / Clear Debt. Three
                    // buttons, three different treatments (standing
                    // button rule, build 64 C-3 B3): solid blue,
                    // then two OUTLINES in different colours (ink,
                    // then darker grey), so no group of three shares
                    // a colour. The pale middle tier is retired for
                    // three-button groups.
                    // Build 70 (owner, Nov 24, 2026): ONE Debt
                    // sheet — it carries a Clear / Adjust picker
                    // inside, so one card button opens it. The old
                    // separate "Adjust Debt" and "Clear Debt"
                    // buttons are gone; the plain word is "Debt".
                    if isAdmin {
                        VStack(alignment: .leading, spacing: 12) {
                            // "Pay from <Fund>" — the full "Pay
                            // from Savings" wrapped to two lines
                            // on iPhone (owner, Nov 15, 2026 —
                            // build 33), so the label uses the
                            // fund's CURRENT display name
                            // (build 41) and stays short. Build 42
                            // (owner, Nov 17, 2026 — verified):
                            // the button no longer hides when the
                            // repayment rule failed to load — the
                            // `pay_debt_from_fund` RPC never reads
                            // the rule (it checks admin, a debt
                            // balance, and fund cover server-side),
                            // so a failed rule read must not block
                            // paying. It hides only when there is
                            // no debt: no button that cannot work
                            // (owner, Nov 13, 2026). Owner, Nov 29,
                            // 2026: it is the SECONDARY button now
                            // (Apply is the solid blue primary), so
                            // it is the ink outline, not solid blue.
                            if week.carriedDebtCents > 0 {
                                FundsInkOutlineButton("Pay from \(FundSectionID.fund.displayName(customNames: appState.fundNames))") { openForm = .payDebt }
                                // Pay from Allowance (owner, Dec 2,
                                // 2026 — allowance as a funding
                                // source): pay the debt down from
                                // this week's allowance. Owner, Dec
                                // 6, 2026: the grey fill read as a
                                // disabled / greyed-out button, so it
                                // is the brand-blue outline now (the
                                // third distinct treatment in this
                                // group: ink outline Pay from [Fund],
                                // blue outline Pay from Allowance,
                                // slate outline Adjust or Clear
                                // Debt). It hides with no debt, like
                                // Pay from [Fund]: no button that
                                // cannot work.
                                FundsBlueOutlineButton("Pay from Allowance") { openForm = .payDebtFromAllowance }
                            }
                            // ONE button for Adjust / Clear Debt
                            // (owner, Nov 29, 2026): the slate
                            // outline — the third distinct
                            // treatment. It opens the Debt sheet
                            // (default Adjust); the sheet's picker
                            // switches to Clear, and clearing
                            // confirms inside the sheet. It shows
                            // even at $0 debt — Adjust can set a
                            // new total from $0 — so it is never a
                            // button that cannot work.
                            FundsSlateOutlineButton("Adjust or Clear \(FundSectionID.debt.displayName(customNames: appState.fundNames))") { openForm = .manageDebt(.adjust) }
                            // Build 37 (owner, Nov 16, 2026): the
                            // grey "Close" button is gone — the card
                            // collapses by tapping its header/chevron.
                        }
                        // Walkthrough anchor (Nov 26, 2026): the
                        // Debt actions — Pay from [Fund] + Adjust
                        // or Clear Debt. Admin-only, so the step is
                        // skipped for members (see isSkippable).
                        // The Pay button hides at $0 debt (no button
                        // that cannot work), so with no debt only
                        // Adjust or Clear Debt remains — and the
                        // anchor still points at it.
                        .tourAnchor(.debtActions, tour: appState.tour)
                        .id(TourAnchor.debtActions)
                    }
                    Divider()
                    debtActivitySection
                    // Week Breakdown (owner, Dec 2, 2026): the
                    // check-the-math section — how each week added
                    // up — after Activity, last in the card, so
                    // the established order (Balances → Rule →
                    // Actions → Activity) does not move.
                    Divider()
                    debtBreakdownSection
                }
            } else {
                FundsDetailSkeleton()
            }
        }
        .accessibilityIdentifier("funds.carriedDebt")
    }

    /// Leftover at week close (owner, Dec 9, 2026 — surplus
    /// destination): one row naming where the remainder of a
    /// week-close surplus goes when it releases, with the current
    /// choice shown ("Pay down debt" / "Extra Spending" /
    /// "Tzedaka" / the event fund's name). Tapping opens the
    /// picker; the note under the row says plainly that the choice
    /// applies from the next week that closes.
    private var surplusDestinationRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            Button { showSurplusDestinationPicker = true } label: {
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Leftover at week close")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(DesignTokens.ink)
                        Text(viewModel.surplusDestinationDisplayName)
                            .font(.system(size: 15))
                            .foregroundStyle(DesignTokens.muted)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(DesignTokens.muted)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("funds.surplusDestinationRow")
            .accessibilityLabel("Leftover at week close, \(viewModel.surplusDestinationDisplayName). Change where the leftover goes.")
            FundsMuted("Applies from the next week that closes.")
        }
        .sheet(isPresented: $showSurplusDestinationPicker) {
            SurplusDestinationPickerSheet(
                fundNames: appState.fundNames,
                currentDestination: viewModel.surplusDestination,
                currentFundId: viewModel.surplusDestinationFundId,
                activeEventFunds: viewModel.activeEventFunds,
                onPick: { destination, fundId in
                    Task { await viewModel.setSurplusDestination(destination, fundId: fundId) }
                }
            )
        }
    }

    /// Face text is only rendered when loaded: loading shows the
    /// shimmer amount block, failure the static grey block — never
    /// a "Loading…" line or a bare "—" in amount type.
    private var debtFaceText: String {
        guard let week = viewModel.debtWeek else {
            return ""
        }
        return MoneyFormat.formatCents(week.carriedDebtCents)
    }

    private var debtAccessibilityLabel: String {
        let name = FundSectionID.debt.displayName(customNames: appState.fundNames)
        guard let week = viewModel.debtWeek else {
            return "\(name), could not load, show breakdown"
        }
        if week.carriedDebtCents == 0 {
            return "\(name), no debt, show breakdown"
        }
        return "\(name), \(MoneyFormat.formatCents(week.carriedDebtCents)) owed, show breakdown"
    }

    // MARK: - One container per fund (owner, Nov 15, 2026;
    // redesigned build 33)
    //
    // One fund IS one section: the fund's `FundsExpandableCard`
    // carries its coloured name, and the detail — breakdown,
    // actions, editor, Activity — sits below that header on plain
    // white, so the whole thing reads as one group. There is no outer
    // wrapper card any more (build 33): it was a plain white card
    // whose faint shadow was invisible against the page, so the
    // card and the sections below it read as loose rows instead
    // of one block. In reorder mode up/down arrows sit above
    // the card; tapping one moves the fund one step (build 34 —
    // the drag handle did not grab and drag easily).
    @ViewBuilder
    private func fundContainer(for id: FundSectionID) -> some View {
        // Owner, Nov 25, 2026: reorder is drag-only now — the
        // up/down arrows (build 34 fallback) are gone, and so are
        // moveFund / reorderArrows / reorderArrowButton (they had
        // no other caller). The drag grip centred on the card
        // (FundsExpandableCard) is the only reorder affordance.
        // The drag itself (.onDrag/.onDrop below) is unchanged.
        VStack(alignment: .leading, spacing: 12) {
            switch id {
            case .spending:
                spendingCard
            case .fund:
                fundCard
                    // Walkthrough anchor (build 48): the Savings card.
                    .tourAnchor(.savingsCard, tour: appState.tour)
                    .id(TourAnchor.savingsCard)
            case .charity:
                charityCard
                    // Walkthrough anchor (Nov 26, 2026): the
                    // Tzedaka card on the Funds page — the
                    // fundsPage step points here. The same anchor
                    // key as Home's Tzedaka card; only one tab is
                    // in the hierarchy at a time, so the two sites
                    // never conflict.
                    .tourAnchor(.charityCard, tour: appState.tour)
                    .id(TourAnchor.charityCard)
            case .debt:
                debtCard
                    // Walkthrough anchor (build 48): the Debt card.
                    .tourAnchor(.debtCard, tour: appState.tour)
                    .id(TourAnchor.debtCard)
            }
            // Build 68 (item 26): the floating "Hidden from
            // Home." + "Show on Home" row below the card is gone
            // — the control lives INSIDE the fund card itself
            // (FundsExpandableCard's Show on Home toggle), so a
            // hidden fund says so where it belongs.
        }
        // Build 44 (owner, Nov 18, 2026): the long-press entry into
        // reorder mode and the jiggle wobble are removed — the cards
        // never shift or tilt. The ONLY way into reorder mode is the
        // Reorder button above the cards. Owner, Nov 26, 2026: a tap
        // expands the card in reorder mode too
        // (FundsExpandableCard); only a press-and-hold drag
        // reorders it, so nothing here needs to guard the tap.
        // Owner, Nov 29, 2026 (drag preview): the dragged card
        // leaves a GAP where it was — the in-list card becomes a
        // dashed drop slot at its exact size (opacity 0, so the
        // floating preview is the ONE visible card, no ghost or
        // duplicate), and the other cards shift into the slot
        // smoothly as the drop delegate moves the order live. The
        // Nov 27 "no fade" note is superseded for the in-list
        // card: the PREVIEW stays at full opacity (the tile being
        // moved); only its old spot becomes a slot.
        .opacity(draggingId == id ? 0 : 1)
        .overlay {
            if draggingId == id {
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(DesignTokens.muted, style: StrokeStyle(lineWidth: 1.5, dash: [6, 4]))
            }
        }
        // Owner, Nov 29, 2026 (drag preview): measure the card's
        // on-screen size, so the preview below can frame to it.
        .onGeometryChange(for: CGSize.self, of: { $0.size }) { size in
            // Same first-tap rule as the event-fund cards above:
            // the size only feeds the reorder drag preview and
            // writes into the non-publishing box — measuring
            // never re-renders the page behind an expand tap.
            cardSizeStore.fund[id] = size
        }
        // Drag to move (owner, Nov 16, 2026 — build 41): only in
        // reorder mode, so a normal scroll never starts a drag. The
        // drop delegate moves the fund live as it is dragged over
        // another card, like the iOS Home Screen.
        .if(isRearranging) { view in
            view
                .onDrag {
                    draggingId = id
                    return NSItemProvider(object: id.rawValue as NSString)
                } preview: {
                    // Owner, Nov 27, 2026 (item 10a): the dragged
                    // card keeps its EXACT at-rest shape — the
                    // default drag preview dropped the rounded
                    // corners and the card rendered SQUARE while
                    // being moved. The explicit preview is the same
                    // card with the same rounded clip (cornerRadius
                    // 12, FundsExpandableCard), so it never squares
                    // off mid-drag.
                    // Owner, Nov 29, 2026: the clip alone did not
                    // stop the SHRINK — the preview renders at its
                    // ideal size, and a full-width card's ideal
                    // width is far narrower than its on-screen
                    // width, so the tile shrank to a small square.
                    // Framing the preview to the measured on-screen
                    // size keeps the tile the exact shape AND size
                    // of the original.
                    fundCardView(for: id)
                        .frame(width: cardSizeStore.fund[id]?.width, height: cardSizeStore.fund[id]?.height)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                }
                .onDrop(of: [.text], delegate: FundReorderDropDelegate(
                    draggingId: $draggingId,
                    fundOrder: $fundOrder,
                    targetId: id
                ))
        }
    }

    /// The one fund card for `id`, without the tour anchors — so
    /// the drag preview above can render the exact same card (the
    /// anchors stay on the in-list card in `fundContainer`).
    @ViewBuilder
    private func fundCardView(for id: FundSectionID) -> some View {
        switch id {
        case .spending:
            spendingCard
        case .fund:
            fundCard
        case .charity:
            charityCard
        case .debt:
            debtCard
        }
    }

    private func toggleCard(_ card: ExpandedCard) {
        if appState.expandedCard == card {
            appState.expandedCard = nil
        } else {
            appState.expandedCard = card
        }
    }

    /// Open/close the Calculator sheet for the tour (Nov 26,
    /// 2026): open exactly on the Calculator steps, closed on
    /// every other step — but only while the tour is active.
    /// A manual Calculate tap while the tour is off never
    /// reaches here. (HomeView's Weekly sheet is NOT driven
    /// from here — the tour's Calculator steps live on the
    /// Funds tab, and only FundsView's Calculator opens.)
    private func syncCalculatorForTour() {
        guard appState.tour.isActive || appState.tourSheet == nil else { return }
        // Dec 17, 2026: the tour's Calculator opens from Home
        // (Weekly sheet cover), never from Funds — this guard
        // keeps a stale Funds hierarchy from double-presenting.
        showCalculator = (appState.tourSheet == .calculator && appState.selectedTab == .funds)
    }

    // MARK: - Dissolved More sections (§9.2)
    //
    // The old "More" card is gone (owner, Nov 12, 2026 — it was
    // unclear what it was for). Each fund has ONE "Activity &
    // Transactions" expandable (owner, Nov 15, 2026 — build 30,
    // fewer headers; renamed build 36, owner Nov 16, 2026 — the
    // section now includes the TRANSACTIONS that touched the fund,
    // not only fund activity events, in one combined feed): the
    // Extra Fund's top-ups + fund-charge transactions and the past
    // savings records share one, the Debt fund's payments and where
    // the debt came from share one, Charity's income + gift
    // transactions share one. Sub-parts keep a quiet muted inline
    // label, never a bold sub-header. Review is NOT here any more
    // (build 30): it lives on its own page off Transactions. Same
    // expand-in-place row as the old More card; the sections hide
    // while a form is open (the else branch above).

    private var fundActivitySection: some View {
        // ONE activity header per fund (owner, Nov 15, 2026 —
        // build 30): the top-ups and the past savings records share
        // this one expandable. The savings part keeps a quiet inline
        // label ("Past <fund>", muted — not a bold header).
        // Top-ups stay admin-only; the savings records stay visible
        // to every role.
        fundsSectionRow(
            title: "Activity & Transactions",
            section: .fundActivity,
            isAdminOnly: false,
            hPad: 0
        ) {
            VStack(alignment: .leading, spacing: 8) {
                if isAdmin {
                    FundTopupsHistory(viewModel: viewModel)
                    Divider()
                }
                Text("Past \(FundSectionID.fund.displayName(customNames: appState.fundNames))")
                    .font(.system(size: 14))
                    .foregroundStyle(DesignTokens.muted)
                SavingsSection(viewModel: viewModel)
            }
        }
    }

    private var charityActivitySection: some View {
        fundsSectionRow(
            title: "Activity & Transactions",
            section: .charityActivity,
            isAdminOnly: true,
            hPad: 0
        ) {
            CharityIncomeHistory(
                viewModel: viewModel,
                correcting: $correctingIncome,
                openIncomeForm: Binding(
                    get: { openForm == .income },
                    set: { if $0 { openForm = .income } }
                )
            )
        }
    }

    private var debtActivitySection: some View {
        // ONE activity header (build 30): the payments and where
        // the debt came from share this expandable; the origin
        // keeps a quiet inline label, not its own bold header.
        // Build 36: debt has no transaction rows to add — the
        // overspend charges that created the debt are not
        // attributable per week (nothing stored), so the feed stays
        // payments + rule changes; nothing is fabricated to fill a
        // transactions slot. Build 69: the per-week overspend is
        // DERIVED from the closes (DebtLedger) and shown in the
        // ledger below — the old "week closes" list is gone.
        fundsSectionRow(
            title: "Activity & Transactions",
            section: .debtActivity,
            isAdminOnly: false,
            hPad: 0
        ) {
            VStack(alignment: .leading, spacing: 8) {
                DebtActivityView(
                    viewModel: viewModel,
                    fundName: FundSectionID.fund.displayName(customNames: appState.fundNames),
                    debtName: FundSectionID.debt.displayName(customNames: appState.fundNames)
                )
                Divider()
                // Build 69 (owner, Nov 24, 2026): the ledger
                // replaces "Where It Came From" — the old section
                // showed the debt balance at the end of each week,
                // cumulative balances that do not add up, so the
                // owner could not see where the debt came from.
                // The ledger shows what each week/event did to the
                // debt, with +/-, and the rows add up to the
                // current debt; every row is tappable.
                Text("How It Adds Up")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(DesignTokens.ink)
                DebtLedgerView(
                    viewModel: viewModel,
                    fundName: FundSectionID.fund.displayName(customNames: appState.fundNames),
                    debtName: FundSectionID.debt.displayName(customNames: appState.fundNames)
                )
            }
        }
    }

    private var debtBreakdownSection: some View {
        // ONE breakdown header (owner, Dec 2, 2026): the current
        // week's math first, then one expandable row per closed
        // week — the same fundsSectionRow as Activity &
        // Transactions, so the card gains a section, not a new
        // pattern. The section is last in the card, after
        // Activity, so the established order does not move.
        // Owner, Dec 6, 2026 ("Again 2 identical buttons.."):
        // the two rows looked identical (same list icon, same
        // shape, only the title differed), so Week Breakdown
        // carries its own icon (calendar — it is organised by
        // week) and a plain subtitle ("How each week added up"),
        // making it clearly distinct from Activity &
        // Transactions at a glance.
        fundsSectionRow(
            title: "Week Breakdown",
            section: .debtBreakdown,
            isAdminOnly: false,
            hPad: 0,
            icon: "calendar",
            subtitle: "How each week added up"
        ) {
            WeekBreakdownView(viewModel: viewModel)
        }
    }

    /// The expandable row itself (title + chevron + content), with
    /// no card chrome: the caller decides the chrome — bare inside
    /// its fund's card, or its own FundsCard for standalone
    /// Review. `hPad` lines the row's text up with its fund card's
    /// interior text (0 inside a fund — the card's expanded detail
    /// is already padded 20pt; 16 for the standalone Review card).
    ///
    /// Whole-row tap target (owner rule, Nov 11 2026, and the Nov
    /// 15, 2026 app-wide pass): the entire row is the toggle; the
    /// chevron is only a hint. `.contentShape(Rectangle())` makes
    /// the empty space between the title and the chevron respond
    /// too, and the row padding lives inside the Button so the
    /// padded edge toggles as well.
    ///
    /// `icon` / `subtitle` (owner, Dec 6, 2026): two rows in one
    /// card must not look identical — a section that is not a
    /// list of activity carries its own icon (e.g. "calendar"
    /// for the per-week breakdown) and a plain one-line subtitle
    /// saying what it is. Both default to the list row, so the
    /// other call sites are unchanged.
    @ViewBuilder
    private func fundsSectionRow<Content: View>(
        title: String,
        section: FundsMoreSection,
        isAdminOnly: Bool,
        hPad: CGFloat,
        icon: String = "list.bullet",
        subtitle: String? = nil,
        @ViewBuilder content: () -> Content
    ) -> some View {
        if !isAdminOnly || isAdmin {
            VStack(alignment: .leading, spacing: 0) {
                // Build 68 (item 25b): the header is a proper
                // designed row, not a large outlined rectangle —
                // a soft #f8fafc fill with a hairline #e5e7eb
                // border, a brand-blue list icon and chevron, and
                // 14pt vertical padding, so it reads as part of
                // the card instead of a Word-document box.
                Button {
                    openMore = openMore == section ? nil : section
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: icon)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(DesignTokens.primary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(TitleCase.apply(to: title))
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundStyle(DesignTokens.ink)
                            if let subtitle {
                                Text(subtitle)
                                    .font(.system(size: 14))
                                    .foregroundStyle(DesignTokens.muted)
                                    .lineLimit(1)
                            }
                        }
                        Spacer()
                        Image(systemName: "chevron.down")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(DesignTokens.primary)
                            .rotationEffect(.degrees(openMore == section ? 180 : 0))
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 14)
                    .frame(maxWidth: .infinity)
                    .background(DesignTokens.inset)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .overlay(
                        RoundedRectangle(cornerRadius: 12)
                            .stroke(DesignTokens.border, lineWidth: 1)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(DimOnPressButtonStyle())
                .accessibilityIdentifier(section.accessibilityID)
                if openMore == section {
                    // Build 55 (owner, Nov 22, 2026): clear space
                    // between the header button and the first row of
                    // the expanded content — the button and the top
                    // row read as touching with no gap. The 12pt top
                    // padding matches the 12pt bottom padding, so the
                    // content sits centred in the open space. This
                    // is the shared row, so every fund's Activity &
                    // Transactions section gets the same spacing.
                    content()
                        .padding(.horizontal, hPad)
                        .padding(.top, 12)
                        .padding(.bottom, 12)
                }
            }
        }
    }
}

// MARK: - Remove from Savings sheet (build 42, owner Nov 17, 2026)
//
// The Savings card's single remove button opens this sheet: an
// amount field + a note, in the rename sheet's style (iPad 600pt
// centred, 17pt). It replaces the old Record Cash Spent sheet
// (deleted in build 42). Owner, Dec 1, 2026 (Savings is a spending
// fund): Take Money Out lowers the cap and refuses when the amount
// exceeds what is left — the old Available → Pending → debt
// waterfall is gone. Validation lives here: empty / zero / negative
// shows a plain-language error INSIDE the sheet and the sheet stays
// open (the field keeps the typed input). On success the sheet
// closes, the field clears, and the balance updates everywhere. No
// transaction row is created: the spend is a fund_ledger
// 'allocation', and it appears in the Savings Activity feed.

public struct RemoveFromSavingsSheet: View {
    @ObservedObject public var viewModel: FundsViewModel
    public let fundName: String
    public let debtName: String
    public var onClose: () -> Void
    @State private var amountText = ""
    @State private var noteText = ""
    @State private var removeError: String?
    /// Where the money goes (owner, Dec 6, 2026 — "Make it go
    /// back to the spending or to pay off debt.. both options
    /// would be nice.."): Spending is the pre-selected default,
    /// so Remove always works without a prior choice — no
    /// greyed-out buttons, ever.
    @State private var destination: FundReturnDestination = .spending
    /// The "Pay off debt" option shows exactly when there is
    /// debt to pay: the Funds view model already loads the debt
    /// for the Overspent card, so a $0 balance hides the option
    /// outright (never a disabled/greyed-out row). While the
    /// debt has not loaded yet the option still shows — the
    /// view model then refuses with "no debt to pay" in-sheet
    /// if there turns out to be none.
    private var showsDebtOption: Bool { viewModel.debtBalanceCents != 0 }
    /// The ⓘ beside the live figures opens the cap explanation
    /// (build 43, owner Nov 17, 2026 — long explanations live
    /// behind ⓘ, not inline). Owner, Dec 1, 2026: Take Money Out
    /// is a cap reduction that refuses past Remaining — the old
    /// waterfall explanation is gone with it.
    @State private var showCapInfo = false

    public init(viewModel: FundsViewModel, fundName: String, debtName: String = "Overspent (Past)", onClose: @escaping () -> Void = {}) {
        self.viewModel = viewModel
        self.fundName = fundName
        self.debtName = debtName
        self.onClose = onClose
    }

    /// The live figures the cap reduction guards on (client-side
    /// display only — the view model re-reads them server-side
    /// when it runs).
    private var capCents: Int? { viewModel.fundSummary == nil ? nil : viewModel.savingsCapCents }
    private var spentCents: Int { viewModel.savingsSpentCents }
    private var remainingCents: Int { viewModel.savingsRemainingCents }

    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SheetHeader(title: TitleCase.apply(to: "Remove from \(fundName)"), onClose: onClose)
            if let capCents {
                // Build 43 (owner, Nov 17, 2026 — long explanations
                // behind ⓘ): the live figures stay visible; the
                // cap explanation lives behind the info icon.
                InfoFirstLabel(spacing: 8, glyphSize: 17,
                               action: { showCapInfo = true },
                               accessibilityLabel: "How the amount is taken") {
                    FundsMuted("Cap: \(MoneyFormat.formatCents(capCents)) · Spent: \(MoneyFormat.formatCents(spentCents)) · Remaining: \(MoneyFormat.formatCents(remainingCents)).")
                }
            } else if viewModel.fundError == nil {
                // Loading mandate (owner, Nov 26, 2026): the
                // figures line holds its row while the fund
                // summary loads — the old bare `if let` left the
                // sheet without it, so the field, note and button
                // all jumped down a row when the figures landed.
                // A failed load shows nothing here (the remove
                // still validates server-side); the error surfaces
                // on the Funds page behind the sheet.
                // Fractional width (owner, Dec 14, 2026): the
                // figures line scales with the sheet.
                SkeletonTextBar(fraction: 0.78, height: 28)
            }
            DollarTextField(text: $amountText, maxWidth: .infinity, minHeight: 48)
            FundsTextField("Note", text: $noteText)
                .autocorrectionDisabled()
            if showsDebtOption {
                // Owner, Dec 6, 2026 — Take Money Out destination
                // choice: one unified slider (SquarishPicker, the
                // Funds screens' option control — build 64 C-6),
                // NOT two buttons: the button rule forbids two
                // adjacent buttons sharing a colour/treatment, and
                // a single slider with a sliding selected segment
                // reads as one choice, not two actions. Both
                // labels fit on one line, never wrap or clip.
                VStack(alignment: .leading, spacing: 8) {
                    FundsMuted("Where should it go?")
                    SquarishPicker(
                        [(.spending, "Back to Spending"), (.debt, "Pay \(debtName)")],
                        selection: $destination
                    )
                }
            }
            if let removeError {
                FundsErrorBox(removeError)
            }
            // Build 70, item 5 (owner, Nov 24, 2026): the Cancel
            // button is gone — the SheetHeader X + swipe-right
            // dismiss without removing, so Cancel was a third
            // redundant way out.
            FundsPrimaryButton("Remove", isBusy: viewModel.busyAction == "remove-from-savings") {
                remove()
            }
            // Build 43 (owner, Nov 17, 2026 — item 18): the
            // trailing Spacer top-anchors the content in the
            // full-screen cover — without it the short form
            // centres itself vertically in the full screen.
            Spacer()
        }
        .padding()
        // iPad width (owner, Nov 12, 2026): 600pt in the regular
        // size class, full-width on iPhone — same treatment as the
        // rename sheet.
        .popupSheetWidth()
        // Build 43 (owner, Nov 17, 2026): the cap explanation
        // behind the ⓘ above — what taking money out does, in full.
        // Owner, Dec 6, 2026: the amount no longer just "lowers
        // the cap" — it goes back to this week's Spending, or pays
        // down the debt when that destination is chosen.
        .alert(TitleCase.apply(to: "Remove from \(fundName)"), isPresented: $showCapInfo) {
            Button("OK") {}
        } message: {
            if showsDebtOption {
                Text("The amount goes back to this week's Spending, or pays down the debt — whichever you choose above. It refuses when there is not enough left — money already spent against the cap cannot be taken out. No transaction row is created.")
            } else {
                Text("The amount goes back to this week's Spending. It refuses when there is not enough left — money already spent against the cap cannot be taken out. No transaction row is created.")
            }
        }
    }

    private func remove() {
        guard let cents = MoneyFormat.parseDollarsStrict(amountText), cents > 0 else {
            removeError = "Enter an amount above $0.00."
            return
        }
        removeError = nil
        Task {
            // Clear only on success — on failure the typed input
            // stays beside the error (F-P1-4).
            if await viewModel.removeFromSavings(amountCents: cents, note: noteText, destination: destination) {
                amountText = ""
                noteText = ""
                onClose()
            } else {
                // The view model's alert lives on the Funds page
                // BEHIND this sheet, so it would never surface —
                // show the failure inside the sheet instead (the
                // T-P2-1 lesson from the Actions sheet) and clear
                // it there so it cannot pop up later.
                removeError = viewModel.alertMessage ?? "Could not remove from \(fundName). Try again."
                viewModel.alertMessage = nil
                viewModel.alertTitle = nil
            }
        }
    }
}

// MARK: - Past Savings Records (§9.2, read-only)
//
// Four numbers from `savings_ledger` kinds: Balance (latest attested
// `actual_balance_cents` — NEVER a sum of movements; "Not recorded yet"
// if none), Transferred in, Withdrawn, Interest / adjustments.
// Below: latest 20 records + "Showing the latest 20 records." when
// more exist. No form writes savings anymore.

public struct SavingsSection: View {
    @ObservedObject public var viewModel: FundsViewModel

    public init(viewModel: FundsViewModel) {
        self.viewModel = viewModel
    }

    private var latestBalance: Int? {
        viewModel.savings
            .sorted { ($0.createdAt ?? "") > ($1.createdAt ?? "") }
            .compactMap { $0.actualBalanceCents }
            .first
    }

    private func sum(kind: String) -> Int {
        viewModel.savings.filter { $0.kind == kind }.reduce(0) { $0 + $1.amountCents }
    }

    /// Plain words for a stored savings kind, matching the summary
    /// labels above: transfer_in → "Transferred In", withdrawal →
    /// "Withdrawn", interest → "Interest", adjustment → "Adjustments"
    /// (kinds per supabase/savings-movements.sql:19 + 'adjustment'
    /// in live-savings-rpc.sql:35).
    private func kindLabel(_ kind: String) -> String {
        switch kind {
        case "transfer_in": return "Transferred In"
        case "withdrawal": return "Withdrawn"
        case "interest": return "Interest"
        case "adjustment": return "Adjustments"
        default: return kind.capitalized
        }
    }

    /// One savings-ledger line, MINIMAL in the overview (build 36,
    /// owner Nov 16, 2026): kind + amount only — the recorded
    /// balance, date and note expand on tap. Transfer-in and
    /// interest are money in — deep blue with a "+" prefix under
    /// the shared kind rule; withdrawals and adjustments stay muted
    /// and plain. The recorded balance is a balance, never an inflow.
    private func savingsRecordRow(_ row: SavingsLedgerEntry) -> some View {
        let isInflow = row.kind == "transfer_in" || row.kind == "interest"
        let amount = TransactionFormatting.inflowDisplay(cents: row.amountCents)
        return FundsActivityRow {
            HStack(spacing: 4) {
                Text(kindLabel(row.kind))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(DesignTokens.ink)
                Text("·")
                    .foregroundStyle(DesignTokens.muted)
                Text(isInflow ? amount.text : MoneyFormat.formatCents(row.amountCents))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(isInflow ? amount.color : DesignTokens.muted)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
        } detail: {
            VStack(alignment: .leading, spacing: 2) {
                Text("Recorded balance \(row.actualBalanceCents.map { MoneyFormat.formatCents($0) } ?? "—")")
                if let createdAt = row.createdAt {
                    Text(MoneyFormat.fmtDateTime(createdAt))
                }
                if !row.note.isEmpty {
                    Text(row.note)
                }
            }
            .font(.system(size: 14))
            .foregroundStyle(DesignTokens.muted)
        }
    }

    /// The loading skeleton (owner, Nov 26, 2026): breakdown
    /// rows shaped like the Balance / Transferred In / Withdrawn
    /// / Interest rows, plus two record rows — see the body.
    private var savingsSkeleton: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(0..<4, id: \.self) { _ in
                HStack {
                    SkeletonTextBar(fraction: 0.52, height: 18)
                    Spacer()
                    SkeletonBlock(width: 88, height: 18)
                }
            }
            Divider()
            ForEach(0..<2, id: \.self) { _ in
                HStack(spacing: 4) {
                    SkeletonTextBar(fraction: 0.48, height: 18)
                    Spacer()
                    SkeletonBlock(width: 88, height: 18)
                }
                .padding(.vertical, 4)
            }
        }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error = viewModel.savingsError {
                FundsErrorBox(error)
            } else if !viewModel.savingsReady {
                // Loading mandate (owner, Nov 26, 2026): the
                // savings ledger is a supporting load, not in the
                // page gate — the Activity section can open before
                // it lands, and the old body flashed "No past
                // savings records." and then grew four summary
                // rows plus the records. Skeletons shaped like the
                // summary rows + records hold the space until then.
                savingsSkeleton
            } else if viewModel.savings.isEmpty {
                FundsMuted("No past Extra Spending records.")
            } else {
                FundsBreakdownRow(
                    "Balance",
                    value: latestBalance.map { MoneyFormat.formatCents($0) } ?? "Not recorded yet"
                )
                // "Transferred In" is money in: deep blue with a "+"
                // prefix under the shared kind rule (build 64,
                // F-20 — the old green is retired). A zero sum
                // stays plain "$0.00" (inflowDisplay's guard).
                let transferredIn = sum(kind: "transfer_in")
                FundsBreakdownRow(
                    "Transferred In",
                    value: TransactionFormatting.inflowDisplay(cents: transferredIn).text,
                    isInflow: transferredIn > 0
                )
                FundsBreakdownRow("Withdrawn", value: MoneyFormat.formatCents(sum(kind: "withdrawal")))
                FundsBreakdownRow(
                    "Interest / Adjustments",
                    value: MoneyFormat.formatCents(
                        viewModel.savings
                            .filter { $0.kind != "transfer_in" && $0.kind != "withdrawal" }
                            .reduce(0) { $0 + $1.amountCents }
                    )
                )
                if latestBalance == nil {
                    FundsMuted("Past Extra Spending records exist, but no balance was ever recorded for them — that is a missing balance, not $0.")
                }
                Divider()
                let latest = Array(viewModel.savings.prefix(20))
                ForEach(Array(latest.enumerated()), id: \.offset) { _, row in
                    savingsRecordRow(row)
                }
                if viewModel.savings.count > 20 {
                    FundsMuted("Showing the latest 20 records.")
                }
            }
        }
    }
}

/// Surplus destination picker (owner, Dec 9, 2026): the four
/// places a week-close surplus remainder can go when it releases
/// — debt (the default), Extra Spending, Tzedaka, or one of the
/// household's active event funds. The choice is snapshotted when
/// a week closes, so it applies from the next week that closes.
/// The current choice carries a checkmark; picking one saves it
/// at once (the view model toasts success / failure).
private struct SurplusDestinationPickerSheet: View {
    var fundNames: [String: String] = [:]
    let currentDestination: SurplusDestination
    let currentFundId: UUID?
    let activeEventFunds: [EventFund]
    let onPick: (SurplusDestination, UUID?) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Text("Where should the leftover go?")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DesignTokens.ink)
                    FundsMuted("Leftover first pays \(FundSectionID.debt.displayName(customNames: fundNames)). What is left over goes here when it is released. The choice applies from the next week that closes.")
                }
                Section {
                    destinationRow(destination: .debt, fundId: nil)
                    destinationRow(destination: .extraSpending, fundId: nil)
                    destinationRow(destination: .tzedaka, fundId: nil)
                    ForEach(activeEventFunds) { fund in
                        destinationRow(destination: .eventFund, fundId: fund.id, name: fund.name)
                    }
                }
            }
            .navigationTitle("Leftover at Week Close")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        // Dec 17, 2026 popup audit: same 600pt popup column as
        // every other sheet (fills the detent's proposal).
        .popupSheetWidth()
    }

    private func destinationRow(destination: SurplusDestination, fundId: UUID?, name: String? = nil) -> some View {
        Button {
            onPick(destination, fundId)
            dismiss()
        } label: {
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(name ?? destination.label(fundNames: fundNames))
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(DesignTokens.ink)
                    Text(destination.effectNote(fundNames: fundNames))
                        .font(.system(size: 13))
                        .foregroundStyle(DesignTokens.muted)
                }
                Spacer()
                if currentDestination == destination && currentFundId == fundId {
                    Image(systemName: "checkmark")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(DesignTokens.primary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Debt Activity + Where It Came From (§9.2, build 29)
//
// Debt Activity: every debt payment (all sources) plus the audit
// rows for rule changes, newest first, max 20. Where It Came From:
// the week_closes history — which weeks carried debt out, most
// recent first, max 8. Per-week overspend attribution is NOT stored
// anywhere (the engine's newDebt is never persisted), so no
// fabricated "overspent $X" figures — only the carried-out amount
// per week.

public struct DebtActivityView: View {
    @ObservedObject public var viewModel: FundsViewModel
    /// The funds' CURRENT display names (build 43, owner Nov 17,
    /// 2026 — item 16): the payment / adjustment titles read
    /// them, never hardcoded "Extra Fund" / "Debt".
    public let fundName: String
    public let debtName: String

    public init(viewModel: FundsViewModel, fundName: String, debtName: String) {
        self.viewModel = viewModel
        self.fundName = fundName
        self.debtName = debtName
    }

    private struct Entry: Identifiable {
        let id: String
        let title: String
        let detail: String
        /// Running balance after this row (owner, Dec 20,
        /// 2026), from the debt ledger's cumulative sum — the
        /// newest row reconciles to the current debt.
        let balanceAfterCents: Int?
        /// "Balance after" normally; a closed week's weekly
        /// payment reads "Week ended at" (its figure is the
        /// week's outgoing balance, not a mid-week moment).
        var balanceLabel: String = "Balance after"
        /// Plain source: Extra Spending / Surplus / Weekly
        /// allowance / Manual adjustment / Rule change.
        let source: String
    }

    /// The ledger behind the running balances: its rows
    /// telescope to the current debt, so a payment's balance
    /// after is its cumulative sum there.
    private var ledgerEntries: [DebtLedgerEntry] {
        DebtLedger.build(
            closes: viewModel.debtHistory,
            payments: viewModel.debtPayments,
            adjustments: viewModel.debtAdjustments,
            debtName: debtName,
            extraFundName: fundName
        )
    }

    private var entries: [Entry] {
        // Both sources carry ISO timestamps, so a plain string sort
        // is newest-first. The detail line carries the date; the
        // sort key itself is not shown.
        // Owner, Dec 6, 2026 ("your call" on $0 as an action): a
        // $0 payment is not a real action, so $0 payments never
        // appear in the feed — no "Weekly Payment $0.00" noise.
        // (Rule changes and manual Add/Set adjustments are not
        // payments, so they are unaffected.)
        let balances = DebtLedger.runningBalances(ledgerEntries)
        var dated: [(Entry, String)] = viewModel.debtPayments.filter { $0.amountCents != 0 }.map { payment in
            let label: String
            let source: String
            switch payment.source {
            case "extra_fund": label = "Paid from \(fundName)"; source = fundName
            case "surplus": label = "Paid from Surplus"; source = "Surplus"
            case "clear": label = "\(debtName) Cleared"; source = "Cleared"
            default: label = "\(debtName) Payment"; source = "Payment"
            }
            let detail = "\(payment.createdAt.map { MoneyFormat.displayDay($0) } ?? "") · Week of \(MoneyFormat.fmtLong(payment.weekStart))\(payment.note.isEmpty ? "" : " · \(payment.note)")"
            return (Entry(
                id: "payment-\(payment.id.uuidString)",
                title: "\(label) \(MoneyFormat.formatCents(payment.amountCents))",
                detail: detail,
                balanceAfterCents: balances["payment-\(payment.id.uuidString)"],
                source: source
            ), payment.createdAt ?? "")
        }
        dated += viewModel.debtRuleAudit.map { row in
            (Entry(
                id: "audit-\(row.id.uuidString)",
                title: "Rule Changed",
                detail: "\(MoneyFormat.displayDay(row.createdAt)) · \(row.detail)",
                // A rule change moves no money: the balance
                // after it is the running balance at its date.
                balanceAfterCents: DebtLedger.balance(at: row.createdAt, entries: ledgerEntries),
                source: "Rule change"
            ), row.createdAt)
        }
        // Weekly rule payments (owner, Dec 2, 2026 — "show
        // payments as well, not just weekly balances"): the
        // payment the rule took each week. The current week's
        // comes from compute-week (live now); closed weeks read
        // their STORED payment (week_closes.debt_payment_cents —
        // written since the F-13 fix, Nov 23, 2026; older closes
        // stored NULL, so they show no entry rather than a
        // reconstructed figure). The surplus / fund / clear
        // payments above are the same events the ledger shows;
        // the weekly payment was the one that never appeared.
        // Owner, Dec 6, 2026: a $0 weekly payment is not an
        // action, so it never appears — with the rule Off the
        // current week pays $0 and shows no entry at all.
        if let week = viewModel.debtWeek, let payment = week.debtPaymentCents, payment != 0 {
            dated.append((Entry(
                id: "weekly-payment-\(week.weekStart)",
                title: "Weekly Payment \(MoneyFormat.formatCents(payment))",
                detail: "Week of \(MoneyFormat.fmtLong(week.weekStart))",
                balanceAfterCents: viewModel.debtBalanceCents,
                source: "Weekly allowance"
            ), week.weekStart))
        }
        dated += viewModel.debtHistory.compactMap { close in
            guard let payment = close.debtPaymentCents, payment != 0,
                  close.weekStart != viewModel.debtWeek?.weekStart else { return nil }
            return (Entry(
                id: "weekly-payment-\(close.weekStart)",
                title: "Weekly Payment \(MoneyFormat.formatCents(payment))",
                detail: "Week of \(MoneyFormat.fmtLong(close.weekStart))",
                balanceAfterCents: close.outgoingDebtCents,
                balanceLabel: "Week ended at",
                source: "Weekly allowance"
            ), close.weekStart)
        }
        // Manual changes (build 41 — Add/Set debt): an Add shows
        // the amount added; a Set shows the total it was set to,
        // with the before → after in the detail.
        dated += viewModel.debtAdjustments.map { adj in
            let title: String
            if adj.kind == "set" {
                title = "\(debtName) Set to \(MoneyFormat.formatCents(adj.balanceAfterCents))"
            } else {
                title = "\(debtName) Added \(MoneyFormat.formatCents(adj.amountCents))"
            }
            let before = adj.balanceAfterCents - adj.amountCents
            let detail = "\(adj.createdAt.map { MoneyFormat.displayDay($0) } ?? "") · Week of \(MoneyFormat.fmtLong(adj.weekStart)) · \(MoneyFormat.formatCents(before)) → \(MoneyFormat.formatCents(adj.balanceAfterCents))\(adj.note.isEmpty ? "" : " · \(adj.note)")"
            return (Entry(
                id: "adjustment-\(adj.id.uuidString)",
                title: title,
                detail: detail,
                balanceAfterCents: balances["adjustment-\(adj.id.uuidString)"] ?? adj.balanceAfterCents,
                source: "Manual adjustment"
            ), adj.createdAt ?? "")
        }
        return dated.sorted { $0.1 > $1.1 }.map(\.0)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error = viewModel.debtError {
                FundsErrorBox(error)
            } else if entries.isEmpty {
                FundsMuted("No debt payments yet.")
            } else {
                // Reconcile line (owner, Dec 20, 2026): the
                // current balance the rows' running balances
                // lead to. When the ledger total differs from
                // the live balance (a not-yet-closed change is
                // not in these rows), say so plainly with both
                // figures — display only, no math is adjusted
                // to force them equal.
                if let now = viewModel.debtBalanceCents {
                    let ledgerTotal = DebtLedger.totalCents(ledgerEntries)
                    if ledgerTotal == now {
                        FundsMuted("Balance now: \(MoneyFormat.formatCents(now)) — each row shows the balance after it.")
                    } else {
                        FundsMuted("Balance now: \(MoneyFormat.formatCents(now)). These rows add up to \(MoneyFormat.formatCents(ledgerTotal)); the \(MoneyFormat.formatCents(now - ledgerTotal)) difference is not in these rows yet.")
                    }
                }
                // Build 68 (item 25b): the feed is a finished list
                // in a bordered card — a small blue icon, the title
                // in ink, the date/week/note below it in muted
                // grey, always visible — not bare plain-text rows
                // that expand on tap.
                VStack(spacing: 0) {
                    ForEach(Array(entries.prefix(20).enumerated()), id: \.element.id) { index, entry in
                        debtEntryRow(entry)
                        if index < min(entries.count, 20) - 1 {
                            Divider()
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(DesignTokens.surface)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(DesignTokens.border, lineWidth: 1)
                )
                if entries.count > 20 {
                    FundsMuted("Showing the latest 20 entries.")
                }
            }
        }
    }

    /// One payment / rule / adjustment row: icon + title + detail,
    /// the detail always visible.
    private func debtEntryRow(_ entry: Entry) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: entryIconName(entry))
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(DesignTokens.primary)
                .frame(width: 32, height: 32)
                .background(DesignTokens.softFill)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text(entry.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(DesignTokens.ink)
                Text(entry.detail)
                    .font(.system(size: 13))
                    .foregroundStyle(DesignTokens.muted)
                if let balance = entry.balanceAfterCents {
                    Text("\(entry.balanceLabel): \(MoneyFormat.formatCents(balance)) · Source: \(entry.source)")
                        .font(.system(size: 13))
                        .foregroundStyle(DesignTokens.muted)
                }
            }
            Spacer()
        }
        .padding(.vertical, 10)
    }

    private func entryIconName(_ entry: Entry) -> String {
        if entry.id.hasPrefix("audit-") { return "slider.horizontal.3" }
        if entry.id.hasPrefix("adjustment-") { return "pencil" }
        return "checkmark.circle"
    }
}

// MARK: - Debt ledger (build 69, owner Nov 24, 2026)
//
// Replaces DebtHistoryView ("Where It Came From" — build 29/68):
// that showed the debt balance at the END of each closed week,
// cumulative balances that do NOT add up to the current total, so
// the owner could not see where the debt came from ("nothing
// tappable.. a bit unclear"). The ledger shows what each
// week/event DID to the debt, with +/-, so the rows add up exactly
// to the current debt (DebtLedger in OnBudgetKit — the derivation
// lives there, pinned by DebtLedgerTests against the live
// household's real figures). Every row is tappable: a week row
// opens that week's breakdown (spent, budget, refund, overspend /
// surplus); a payment/adjustment row opens the payment detail.

/// Week Breakdown (owner, Dec 2, 2026): how each week added up,
/// so the owner can check the math himself instead of asking Muse
/// — the current week's live lines first, then one expandable row
/// per closed week. The lines come from WeekBreakdownBuilder
/// (OnBudgetKit): the current week from compute-week, past weeks
/// from the stored closes. Nothing here is hardcoded and nothing
/// is recomputed from today's transactions.
public struct WeekBreakdownView: View {
    @ObservedObject public var viewModel: FundsViewModel
    @State private var expandedWeekStart: String?

    public init(viewModel: FundsViewModel) {
        self.viewModel = viewModel
    }

    private var current: WeekBreakdown? {
        guard let week = viewModel.debtWeek else { return nil }
        return WeekBreakdownBuilder.currentWeek(
            week: week, startCents: viewModel.debtWeekStartCents,
            payments: viewModel.debtPayments, adjustments: viewModel.debtAdjustments
        )
    }

    private var past: [WeekBreakdown] {
        WeekBreakdownBuilder.pastWeeks(
            closes: viewModel.debtHistory,
            payments: viewModel.debtPayments,
            adjustments: viewModel.debtAdjustments,
            // Dec 3, 2026 — FD-A8: the snapshot targets + the fund
            // ledger (manual transfers + the current week's
            // set-aside credit) let the builder recover a closed
            // week's spending exactly on set-aside weeks, instead
            // of omitting the line.
            setAsideTargetByWeek: viewModel.setAsideTargetByWeek,
            fundLedger: viewModel.fundLedger,
            currentWeekStart: viewModel.debtWeek?.weekStart
        )
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let current {
                // The current week reads as its own block: the
                // title up top, the lines below it, and the
                // projected note — the week has not closed yet, so
                // the end figure is a projection.
                Text("This Week")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(DesignTokens.ink)
                breakdownCard(current)
                FundsMuted("Projected — the week has not closed yet.")
            }
            if !past.isEmpty {
                Text("Past Weeks")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(DesignTokens.ink)
                VStack(spacing: 0) {
                    ForEach(Array(past.enumerated()), id: \.element.id) { index, week in
                        pastWeekRow(week)
                        if index < past.count - 1 { Divider() }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(DesignTokens.surface)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(DesignTokens.border, lineWidth: 1)
                )
            }
            if current == nil && past.isEmpty {
                FundsMuted("No weeks to break down yet.")
            }
        }
    }

    /// One week's lines in the detail sheet's bordered card: the
    /// title up top, then the rows with hairline dividers. The
    /// sign does the work, both in ink like the ledger —
    /// deductions read negative, additions positive, so the rows
    /// visibly add up to the end figure.
    private func breakdownCard(_ breakdown: WeekBreakdown) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(breakdown.title)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(DesignTokens.ink)
                Spacer()
            }
            .padding(.vertical, 10)
            ForEach(Array(breakdown.lines.enumerated()), id: \.offset) { _, line in
                SheetActionDivider()
                FundsBreakdownRow(line.label, value: valueText(line))
                    .padding(.vertical, 10)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(DesignTokens.surface)
        .clipShape(RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(DesignTokens.border, lineWidth: 1)
        )
    }

    /// One closed week: the title + end figure on the row,
    /// whole-row tap to expand the lines in place (owner rule,
    /// Nov 11, 2026 — the entire row is the toggle; the chevron
    /// is only a hint).
    private func pastWeekRow(_ week: WeekBreakdown) -> some View {
        let isExpanded = expandedWeekStart == week.weekStart
        return VStack(alignment: .leading, spacing: 0) {
            Button {
                expandedWeekStart = isExpanded ? nil : week.weekStart
            } label: {
                HStack(spacing: 10) {
                    Text(week.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DesignTokens.ink)
                    Spacer()
                    Text(MoneyFormat.formatCents(week.endCents))
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DesignTokens.ink)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(DesignTokens.muted)
                        .rotationEffect(.degrees(isExpanded ? 180 : 0))
                }
                .padding(.vertical, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(week.title), ends \(MoneyFormat.formatCents(week.endCents))")
            if isExpanded {
                ForEach(Array(week.lines.enumerated()), id: \.offset) { _, line in
                    SheetActionDivider()
                    FundsBreakdownRow(line.label, value: valueText(line))
                        .padding(.vertical, 10)
                }
            }
        }
    }

    private func valueText(_ line: WeekBreakdownLine) -> String {
        if line.amountCents < 0 { return MoneyFormat.formatCents(line.amountCents) }
        if line.signed && line.amountCents > 0 { return "+\(MoneyFormat.formatCents(line.amountCents))" }
        return MoneyFormat.formatCents(line.amountCents)
    }
}

public struct DebtLedgerView: View {
    @ObservedObject public var viewModel: FundsViewModel
    /// The funds' CURRENT display names (build 43): the payment
    /// subtitles read them, never hardcoded names.
    public let fundName: String
    public let debtName: String
    @State private var selectedEntry: DebtLedgerEntry?

    public init(viewModel: FundsViewModel, fundName: String, debtName: String) {
        self.viewModel = viewModel
        self.fundName = fundName
        self.debtName = debtName
    }

    private var entries: [DebtLedgerEntry] {
        DebtLedger.build(
            closes: viewModel.debtHistory,
            payments: viewModel.debtPayments,
            adjustments: viewModel.debtAdjustments,
            debtName: debtName,
            extraFundName: fundName
        )
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error = viewModel.debtError {
                FundsErrorBox(error)
            } else if entries.isEmpty {
                FundsMuted("No debt changes yet.")
            } else {
                // The ledger in the same bordered card as the
                // payments above — each row a whole-row tap target
                // (owner rule, Nov 11 2026) with a chevron, so it
                // reads as tappable; the total row closes it, so
                // the rows visibly add up to the current debt.
                VStack(spacing: 0) {
                    ForEach(Array(entries.enumerated()), id: \.element.id) { index, entry in
                        ledgerRow(entry)
                        Divider()
                    }
                    HStack(spacing: 6) {
                        Text("Total Now")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(DesignTokens.ink)
                        Spacer()
                        Text(MoneyFormat.formatCents(DebtLedger.totalCents(entries)))
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(DesignTokens.ink)
                    }
                    .padding(.vertical, 12)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(DesignTokens.surface)
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(DesignTokens.border, lineWidth: 1)
                )
            }
        }
        .sheet(item: $selectedEntry) { entry in
            if entry.kind == .week {
                DebtLedgerWeekDetailSheet(entry: entry, transactions: viewModel.allTransactions, onClose: { selectedEntry = nil })
            } else {
                DebtLedgerPaymentDetailSheet(entry: entry, onClose: { selectedEntry = nil })
            }
        }
    }

    /// One ledger row: the title + what it did on the left, the
    /// signed amount + chevron on the right. + is debt added
    /// (overspent), - is debt paid down — the sign does the work,
    /// both in ink, so no colour has to be learned.
    private func ledgerRow(_ entry: DebtLedgerEntry) -> some View {
        Button {
            selectedEntry = entry
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DesignTokens.ink)
                    Text(entry.subtitle)
                        .font(.system(size: 13))
                        .foregroundStyle(DesignTokens.muted)
                }
                Spacer()
                Text(signedAmount(entry.amountCents))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(DesignTokens.ink)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DesignTokens.muted)
            }
            .padding(.vertical, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(entry.title), \(entry.subtitle), \(signedAmount(entry.amountCents))")
    }

    private func signedAmount(_ cents: Int) -> String {
        cents >= 0 ? "+\(MoneyFormat.formatCents(cents))" : MoneyFormat.formatCents(cents)
    }
}

/// The week's breakdown behind a ledger week row: what was spent
/// (charges + fund charges, refunds), the weekly budget, and the
/// resulting overspend or surplus — the figures that make up the
/// row's +amount. The budget is derived so the detail always
/// reconciles to the ledger: overspend = net spending - budget,
/// so budget = net spending - overspend for an overspent week;
/// otherwise the close's stored allowance (base + temp increase)
/// is shown, and when even that is unknown the budget row is
/// omitted rather than guessed. (Only overspent weeks get a
/// ledger row, so the stored-allowance branch is a safety net,
/// not the common path.)
private struct DebtLedgerWeekDetailSheet: View {
    let entry: DebtLedgerEntry
    let transactions: [Transaction]
    let onClose: () -> Void

    private var weekTransactions: [Transaction] {
        transactions.filter { tx in
            guard tx.state == .verified || tx.state == .provisional, !tx.excluded else { return false }
            guard let days = MoneyFormat.daysBetween(entry.weekStart, tx.date) else { return false }
            return days >= 0 && days < 7
        }
    }

    private var chargesCents: Int {
        weekTransactions
            .filter { $0.kind == .charge || $0.kind == .fundCharge }
            .reduce(0) { $0 + $1.amountCents }
    }

    private var refundsCents: Int {
        weekTransactions
            .filter { $0.kind == .refund }
            .reduce(0) { $0 + $1.amountCents }
    }

    private var netSpendingCents: Int { chargesCents + refundsCents }

    private var overspendCents: Int { entry.weekOverspendCents ?? 0 }

    private var budgetCents: Int? {
        if overspendCents > 0 {
            return netSpendingCents - overspendCents
        }
        if let close = entry.weekClose {
            // The stored allowance for the week (base + the
            // temporary increase, when one was in effect). The
            // late adjustment is NOT part of the allowance — it
            // is late-posting spending, not budget.
            let stored = (close.baseAllowanceCents ?? 0)
                + (close.tempIncreaseCents ?? 0)
            if stored > 0 { return stored }
        }
        return nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SheetHeader(title: entry.title, onClose: onClose)
            VStack(spacing: 0) {
                FundsBreakdownRow("Spent", value: MoneyFormat.formatCents(chargesCents))
                    .padding(.vertical, 10)
                SheetActionDivider()
                FundsBreakdownRow("Refunds", value: MoneyFormat.formatCents(refundsCents))
                    .padding(.vertical, 10)
                SheetActionDivider()
                FundsBreakdownRow("Net Spending", value: MoneyFormat.formatCents(netSpendingCents))
                    .padding(.vertical, 10)
                if let budget = budgetCents {
                    SheetActionDivider()
                    FundsBreakdownRow("Weekly Allowance", value: MoneyFormat.formatCents(budget))
                        .padding(.vertical, 10)
                    SheetActionDivider()
                    if overspendCents > 0 {
                        FundsBreakdownRow("Overspent", value: "+\(MoneyFormat.formatCents(overspendCents))")
                            .padding(.vertical, 10)
                    } else {
                        FundsBreakdownRow("Under Allowance By", value: MoneyFormat.formatCents(budget - netSpendingCents))
                            .padding(.vertical, 10)
                    }
                } else if overspendCents > 0 {
                    SheetActionDivider()
                    FundsBreakdownRow("Overspent", value: "+\(MoneyFormat.formatCents(overspendCents))")
                        .padding(.vertical, 10)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(DesignTokens.surface)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(DesignTokens.border, lineWidth: 1)
            )
            Spacer()
        }
        .padding(.horizontal, 24)
        .padding(.top, 20)
        .padding(.bottom, 24)
        .popupSheetWidth()
        // Build 74 (owner, Nov 24, 2026 — popup sizing): a read-only detail sheet opens at its content size, not a 0.45 detent the 5-row card already fills.
        .presentationSizing(.fitted)
        .presentationDragIndicator(.visible)
        .presentationBackground(DesignTokens.surface)
    }
}

/// The payment / adjustment detail behind a ledger payment row:
/// the amount, what it was, when it happened and which week it
/// belongs to — the receipt for the row's -amount.
private struct DebtLedgerPaymentDetailSheet: View {
    let entry: DebtLedgerEntry
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SheetHeader(title: entry.title, onClose: onClose)
            VStack(spacing: 0) {
                FundsBreakdownRow("Amount", value: MoneyFormat.formatCents(entry.amountCents))
                    .padding(.vertical, 10)
                SheetActionDivider()
                FundsBreakdownRow("What", value: entry.subtitle)
                    .padding(.vertical, 10)
                SheetActionDivider()
                FundsBreakdownRow("Week", value: "Week of \(MoneyFormat.fmtLong(entry.weekStart))")
                    .padding(.vertical, 10)
                if let payment = entry.payment, !payment.note.isEmpty {
                    SheetActionDivider()
                    FundsBreakdownRow("Note", value: payment.note)
                        .padding(.vertical, 10)
                }
                if let adjustment = entry.adjustment {
                    SheetActionDivider()
                    FundsBreakdownRow("Balance After", value: MoneyFormat.formatCents(adjustment.balanceAfterCents))
                        .padding(.vertical, 10)
                    if !adjustment.note.isEmpty {
                        SheetActionDivider()
                        FundsBreakdownRow("Note", value: adjustment.note)
                            .padding(.vertical, 10)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .background(DesignTokens.surface)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(DesignTokens.border, lineWidth: 1)
            )
            Spacer()
        }
        .padding(.horizontal, 24)
        .padding(.top, 20)
        .padding(.bottom, 24)
        .popupSheetWidth()
        // Build 74 (owner, Nov 24, 2026 — popup sizing): a read-only detail sheet opens at its content size, not a 0.45 detent the 6-row card already fills.
        .presentationSizing(.fitted)
        .presentationDragIndicator(.visible)
        .presentationBackground(DesignTokens.surface)
    }
}

/// Reorders the Spending fund list as a card is dragged over it
/// (owner, Nov 29, 2026): the Spending fund cards reorder among
/// themselves in their own section. Same live-move behaviour as
/// FundReorderDropDelegate — hovering over another card moves the
/// dragged fund to that spot, so the list follows the finger.
/// The order saves through the view model's `moveEventFund`.
private struct EventFundReorderDropDelegate: DropDelegate {
    @Binding var draggingId: UUID?
    let targetId: UUID
    let onMove: (UUID, UUID) -> Void

    func dropEntered(info: DropInfo) {
        guard let draggingId, draggingId != targetId else { return }
        onMove(draggingId, targetId)
    }

    func performDrop(info: DropInfo) -> Bool {
        draggingId = nil
        return true
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }
}

/// Reorders the fund list as a card is dragged over it (owner, Nov
/// 16, 2026 — build 41: long-press enters reorder mode, drag moves).
/// A standard SwiftUI DropDelegate: hovering over another card moves
/// the dragged fund live to that spot, so the list follows the
/// finger like the iOS Home Screen. The order saves through the
/// existing fundOrder onChange → saveFundOrder.
private struct FundReorderDropDelegate: DropDelegate {
    @Binding var draggingId: FundSectionID?
    @Binding var fundOrder: [FundSectionID]
    let targetId: FundSectionID

    func dropEntered(info: DropInfo) {
        guard let draggingId, draggingId != targetId,
              let from = fundOrder.firstIndex(of: draggingId),
              let to = fundOrder.firstIndex(of: targetId) else { return }
        // The move arithmetic lives in the kit (FundOrderMove) so
        // the test suite pins the offset rule — see there for why
        // the target's index is the slot, with no +1 when moving
        // down.
        withAnimation(.easeInOut(duration: 0.2)) {
            fundOrder = FundOrderMove.moved(fundOrder, from: from, to: to)
        }
    }

    func performDrop(info: DropInfo) -> Bool {
        draggingId = nil
        return true
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }
}

private extension View {
    /// Applies `transform` only when `condition` holds — used to
    /// attach the drag/drop modifiers in reorder mode only, so a
    /// normal scroll never starts a drag (build 41).
    @ViewBuilder func `if`<Content: View>(_ condition: Bool, transform: (Self) -> Content) -> some View {
        if condition {
            transform(self)
        } else {
            self
        }
    }
}

// MARK: - Weekly Budget Calculator (build 43, owner Nov 17, 2026)
//
// From the V2 plan (Nov 15, 2026 — household-budget/
// V2_PLAN_DRAFT.md, "Weekly-budget formula"): expected monthly
// income, expected charity, and recurring charges feed a SUGGESTED
// weekly budget on the Funds page. The suggestion NEVER changes
// the weekly allowance — there is no button that applies or sets
// it; the user changes the allowance in the Spending card if they
// want to. Expected income and recurring charges are entered BY
// HAND here (name + amount + frequency), even before any
// transaction exists — the plan's manual-entry path. Everything
// is stored locally per household (UserDefaults, keyed by
// household id) — NO server migration, no Supabase changes — and
// entries save automatically as they change; there is no Save
// button. The formula explanation lives behind the ⓘ in the card
// header (build 43 — long explanations behind ⓘ).

/// How often a hand-entered calculator item repeats.
public enum CalculatorFrequency: String, Codable, CaseIterable {
    case weekly
    case monthly
    case quarterly
    case yearly

    public var displayName: String {
        switch self {
        case .weekly: return "Weekly"
        case .monthly: return "Monthly"
        case .quarterly: return "Quarterly"
        case .yearly: return "Yearly"
        }
    }

    /// Compact frequency suffix after an amount (build 68):
    /// $7,000/mo, $500/wk — replaces "· Monthly" and "a month".
    public var shortSuffix: String {
        switch self {
        case .weekly: return "/wk"
        case .monthly: return "/mo"
        case .quarterly: return "/qtr"
        case .yearly: return "/yr"
        }
    }

    /// How many of this frequency fit in one month. Weekly uses
    /// 52/12 — 52 weeks in a year over 12 months, the exact month
    /// length (not the 4.33 approximation — owner, Nov 26, 2026:
    /// $160/wk is $693.33/mo, not $692.80), the same divisor as
    /// the formula below — so a weekly item and the weekly
    /// suggestion use one consistent month length.
    public var monthlyFactor: Double {
        switch self {
        case .weekly: return 52.0 / 12.0
        case .monthly: return 1
        case .quarterly: return 1.0 / 3.0
        case .yearly: return 1.0 / 12.0
        }
    }
}

/// One hand-entered expected item for the Weekly Budget
/// Calculator: a name, a dollar amount per occurrence, and how
/// often it repeats. Stored locally per household (UserDefaults,
/// JSON) — never on the server.
public struct CalculatorItem: Codable, Equatable, Identifiable {
    public let id: UUID
    public var name: String
    /// The amount per occurrence, in cents.
    public var amountCents: Int
    public var frequency: CalculatorFrequency

    public init(id: UUID = UUID(), name: String, amountCents: Int, frequency: CalculatorFrequency) {
        self.id = id
        self.name = name
        self.amountCents = amountCents
        self.frequency = frequency
    }

    /// The item's monthly cost, in cents.
    public var monthlyCents: Int {
        Int((Double(amountCents) * frequency.monthlyFactor).rounded())
    }
}

/// The spending-style holdback presets (V2 plan, owner Nov 15,
/// 2026): minimalist 10%, regular 5%, loose 0% are
/// STANDARDS/defaults. Build 68 (item 12): lifestyle + custom
/// holdback are ONE sliding bar with four stops — Min. 10% /
/// Reg. 5% / Max. 0% / Custom (Dec 3, 2026 — C-F8: the % rides
/// on the stop itself, so the factor is visible without opening
/// the ⓘ). Dec 9, 2026 (owner — "It should reflect what kind of
/// spender you are"): the section is now "Spending Style" and
/// the stops are spender types with the keep-back % explicit on
/// each, so the word and the number agree instead of pointing in
/// opposite directions the way "Min. 10%" / "Max. 0%" did —
/// Min. was the tightest (the biggest holdback) and Max. the
/// loosest (no holdback at all). The type keeps its name and the
/// raw values stay, so a stored "loose" still loads as Big
/// spender and the "lifestyle" UserDefaults key is unchanged.
public enum LifestyleHoldback: String, Codable, CaseIterable {
    case minimalist
    case regular
    case loose
    case custom

    public var percent: Double {
        switch self {
        case .minimalist: return 10
        case .regular: return 5
        case .loose: return 0
        case .custom: return 0
        }
    }

    public var displayName: String {
        switch self {
        case .minimalist: return "Careful — keeps 10% back"
        case .regular: return "Regular — keeps 5% back"
        case .loose: return "Big spender — keeps 0% back"
        case .custom: return "Custom"
        }
    }

    /// The dollars kept back per week, in cents, when the weekly
    /// amount before holdback is `weeklyBeforeHoldbackCents` and
    /// the holdback in effect is `holdbackPercent`. Rounded the
    /// same way the suggestion rounds it, so kept-back +
    /// suggestion + set-aside + savings = the weekly amount
    /// before holdback, exactly. Pure math, no view state —
    /// pinned by SpendingStyleHoldbackTests. The view clamps the
    /// displayed figure to $0 when the amount before holdback is
    /// not positive (a negative remainder has nothing to keep
    /// back from).
    static func weeklyKeptBackCents(weeklyBeforeHoldbackCents: Int, holdbackPercent: Double) -> Int {
        let afterHoldbackCents = Int((Double(weeklyBeforeHoldbackCents) * (1.0 - holdbackPercent / 100.0)).rounded())
        return weeklyBeforeHoldbackCents - afterHoldbackCents
    }
}

/// The bank total (owner, Dec 9, 2026): spending + recurring
/// expenses — the amount that needs to be in the bank account at
/// the beginning or end of each month. The suggested weekly
/// allowance is computed AFTER recurring expenses come off
/// (monthlyRemainderCents subtracts monthlyChargesCents), so
/// allowance + expenses = the total monthly outflow. Pure math,
/// no view state — pinned by CalculatorBankTotalTests with the
/// owner's live figures.
enum CalculatorBankTotal {
    /// Monthly bank total, in cents: the monthly allowance
    /// equivalent + the monthly recurring-expenses total.
    static func monthlyCents(monthlyAllowanceCents: Int, monthlyExpensesCents: Int) -> Int {
        monthlyAllowanceCents + monthlyExpensesCents
    }

    /// Weekly bank total, in cents: the weekly allowance + the
    /// weekly equivalent of the monthly expenses (monthly × 12/52,
    /// rounded — the same month length the Calculator uses
    /// everywhere).
    static func weeklyCents(weeklyAllowanceCents: Int, monthlyExpensesCents: Int) -> Int {
        weeklyAllowanceCents + Int((Double(monthlyExpensesCents) * 12.0 / 52.0).rounded())
    }
}

/// The compact Calculator bar's calculation line (owner, Dec 9,
/// 2026 — the top section condensed to one bar): a single line
/// carrying the per-person figure, the bank-total composition
/// (monthly spending + monthly recurring expenses), and the bank
/// per-week equivalent — every figure from the old ~7-line
/// section, abbreviated but present. The composition is the
/// monthly spending first, then the monthly recurring expenses,
/// in that order (the two parts that sum to the bank total).
/// Pure string building, no view state — pinned by
/// CalculatorCompactBarTests with the owner's live figures.
enum CalculatorCompactBar {
    static func calcLine(
        perPersonCents: Int,
        monthlyEquivalentCents: Int,
        monthlyChargesCents: Int,
        bankWeeklyCents: Int
    ) -> String {
        "≈\(MoneyFormat.formatCents(max(0, perPersonCents))) each/wk · \(MoneyFormat.formatCents(monthlyEquivalentCents)) + \(MoneyFormat.formatCents(monthlyChargesCents)) · ≈\(MoneyFormat.formatCents(bankWeeklyCents))/wk"
    }
}

/// The Calculator redesign breakdown (owner, Dec 14, 2026 —
/// separate branch, droppable): every figure the redesigned
/// Calculator shows, derived in ONE place from the same inputs
/// formula: (income − charity − recurring) × 12/52, minus
/// the kept-back percent, minus the Savings plan. The weekly
/// spending headline INCLUDES the Extra Spending set-aside
/// (owner voice, Jan 1, 2027 — Extra is part of regular
/// spending, never counted again on top): leftover − savings
/// − kept back = total spending, of which the set-aside is
/// the Extra portion and the rest is regular spending.
/// Needed each month = Tzedaka + bills + savings + total
/// spending (Extra counted once, inside spending). Kept
/// back is NOT needed
/// (owner, Jan 1, 2027 — "the holdback isn't needed on your
/// account"): holding back more lowers spending AND Needed.
/// Pure math, no view state — pinned by
/// CalculatorRedesignTests with the owner's figures.
struct CalculatorBreakdown: Equatable {
    let monthlyIncomeCents: Int
    let charityCents: Int
    let monthlyChargesCents: Int
    let monthlyRemainderCents: Int
    /// Income minus Tzedaka, before bills/spending (owner
    /// voice, Jan 1, 2027 — Tzedaka comes off FIRST).
    let afterCharityMonthlyCents: Int
    let leftoverWeeklyCents: Int
    let setAsideWeeklyCents: Int
    let savingsPlanWeeklyCents: Int
    let keptBackWeeklyCents: Int
    /// Total weekly spending you can afford, INCLUDING the
    /// Extra Spending set-aside portion (owner, Jan 1, 2027).
    let suggestedWeeklyCents: Int
    let perPersonWeeklyCents: Int
    let monthlySpendingCents: Int
    let neededMonthlyCents: Int
    /// Fixed allocations beyond income (owner refined,
    /// Jan 1, 2027): Needed exceeds income ONLY when fixed
    /// Tzedaka+bills+Extra+savings already exceed
    /// it — then Needed is a red problem and this names how
    /// far short. Affordable spending floors at $0.
    let shortfallMonthlyCents: Int

    static func make(
        monthlyIncomeCents: Int,
        charityCents: Int,
        monthlyChargesCents: Int,
        holdbackPercent: Double,
        setAsideWeeklyCents: Int,
        savingsPlanWeeklyCents: Int,
        householdSize: Int
    ) -> CalculatorBreakdown {
        let remainder = monthlyIncomeCents - charityCents - monthlyChargesCents
        let leftoverWeekly = Int((Double(remainder) * 12.0 / 52.0).rounded())
        let afterHoldback = Int((Double(leftoverWeekly) * (1.0 - holdbackPercent / 100.0)).rounded())
        let keptBack = max(0, leftoverWeekly - afterHoldback)
        // Total affordable spending floors at $0 (owner,
        // Jan 1, 2027) — never negative. The Extra set-aside
        // is NOT subtracted here: it is a portion OF this
        // total (see regularWeeklyCents), not on top of it.
        let suggested = max(0, afterHoldback - savingsPlanWeeklyCents)
        let perPerson = householdSize > 0
            ? Int((Double(suggested) / Double(householdSize)).rounded())
            : suggested
        let monthlySpending = Int((Double(max(0, suggested)) * 52.0 / 12.0).rounded())
        // Needed = what the month actually needs, monthly
        // (Jan 1, 2027): charity + bills + savings plan +
        // total affordable spending, with Extra counted
        // ONCE inside that spending. Only when the total
        // cannot even cover the fixed Extra set-aside does
        // the uncovered Extra stand on its own — that is
        // the red shortfall case. Kept back is excluded —
        // it is not needed, so a bigger holdback lowers
        // spending and lowers Needed with it.
        let spendingAllocMonthly = monthlyFromWeekly(max(suggested, setAsideWeeklyCents))
        let allocations = spendingAllocMonthly + monthlyChargesCents + charityCents
            + monthlyFromWeekly(savingsPlanWeeklyCents)
        // Needed > income only when FIXED allocations exceed
        // income (spending already floored at $0). A <=$1
        // excess is weekly/monthly rounding, not a problem.
        let excess = allocations - max(0, monthlyIncomeCents)
        let needed = excess > 100 ? allocations : min(allocations, max(0, monthlyIncomeCents))
        let shortfall = excess > 100 ? excess : 0
        return CalculatorBreakdown(
            monthlyIncomeCents: monthlyIncomeCents,
            charityCents: charityCents,
            monthlyChargesCents: monthlyChargesCents,
            monthlyRemainderCents: remainder,
            afterCharityMonthlyCents: monthlyIncomeCents - charityCents,
            leftoverWeeklyCents: leftoverWeekly,
            setAsideWeeklyCents: setAsideWeeklyCents,
            savingsPlanWeeklyCents: savingsPlanWeeklyCents,
            keptBackWeeklyCents: keptBack,
            suggestedWeeklyCents: suggested,
            perPersonWeeklyCents: perPerson,
            monthlySpendingCents: monthlySpending,
            neededMonthlyCents: needed,
            shortfallMonthlyCents: shortfall
        )
    }

    /// The charity amount as a percent of income, for the
    /// breakdown line's tap explanation (B1, audit Dec 14,
    /// 2026 — the face label is the charity name only, no
    /// "(10%)"). Nil with no income.
    var charityPercentText: String? {
        guard monthlyIncomeCents > 0 else { return nil }
        let pct = Double(charityCents) / Double(monthlyIncomeCents) * 100.0
        if pct == pct.rounded() { return "\(Int(pct))%" }
        return String(format: "%.1f%%", pct)
    }

    /// The charity breakdown line (B1, audit Dec 14, 2026):
    /// the face label is the charity name only; the percent
    /// lives in the tap explanation (and the editor).
    func charityBreakdownDetail(name: String) -> CalculatorBreakdownDetail {
        CalculatorBreakdownDetail(
            label: name,
            weeklyCents: -charityWeeklyCents,
            monthlyCents: -charityCents,
            explanation: charityPercentText.map {
                "Expected \(name) — \($0) of income each month, split into weeks."
            } ?? "Expected \(name) each month, split into weeks."
        )
    }

    /// Monthly -> weekly (x12/52), the Calculator's one
    /// conversion (build 164: breakdown face is weekly only).
    static func weeklyFromMonthly(_ cents: Int) -> Int {
        Int((Double(cents) * 12.0 / 52.0).rounded())
    }

    /// Weekly -> monthly (x52/12), for the tap popup.
    static func monthlyFromWeekly(_ cents: Int) -> Int {
        Int((Double(cents) * 52.0 / 12.0).rounded())
    }

    /// The Extra Spending portion inside the weekly total
    /// (never more than the total itself).
    var extraPortionWeeklyCents: Int { min(setAsideWeeklyCents, suggestedWeeklyCents) }
    /// Regular weekly spending: the total minus its Extra
    /// Spending portion.
    var regularWeeklyCents: Int { suggestedWeeklyCents - extraPortionWeeklyCents }

    var incomeWeeklyCents: Int { Self.weeklyFromMonthly(monthlyIncomeCents) }
    var charityWeeklyCents: Int { Self.weeklyFromMonthly(charityCents) }
    var chargesWeeklyCents: Int { Self.weeklyFromMonthly(monthlyChargesCents) }

    /// Whole dollars, rounded, for the headline figures
    /// ("$562 a week", "$6,094") — the breakdown below carries
    /// the exact cents, so the headline can stay plain.
    static func wholeDollars(_ cents: Int) -> String {
        let dollars = Int((Double(cents) / 100.0).rounded())
        let formatted = MoneyFormat.formatCents(dollars * 100)
        return formatted.hasSuffix(".00") ? String(formatted.dropLast(3)) : formatted
    }
}

/// One breakdown line's tap detail (owner, Dec 14, 2026):
/// weekly on the face, monthly + how it is worked out in a
/// small fitted popup.
struct CalculatorBreakdownDetail: Identifiable, Equatable {
    let label: String
    let weeklyCents: Int
    let monthlyCents: Int
    let explanation: String
    var id: String { label }
}

/// The Spending breakdown's rows, as pure data (owner, Dec 9,
/// 2026 — Funds seven-row alignment): the SAME seven rows as the
/// Weekly Allowance sheet, from the SAME `WeekResult.sheetRows`
/// — so the two can never disagree again. Signed rows print
/// their sign so the calculation adds up on sight. Purchases
/// is a count, not money — same row shape,
/// no dollar sign (owner, Nov 14, 2026). Pure math, no view
/// state — pinned by FundsSpendingBreakdownTests with the
/// owner's live figures.
enum FundsSpendingRows {
    static func rows(
        week: WeekResult, baseAllowanceCents: Int?, purchases: Int?
    ) -> [(label: String, value: String, detail: String?, isSubtotal: Bool, isNegative: Bool)] {
        var rows = week.sheetRows(baseAllowanceCents: baseAllowanceCents).map { row in
            (label: row.label, value: row.displayValue, detail: row.detail,
             isSubtotal: row.isSubtotal, isNegative: row.isNegative)
        }
        if let purchases {
            rows.append((label: "Purchases", value: String(purchases), detail: nil,
                         isSubtotal: false, isNegative: false))
        }
        return rows
    }
}

/// The set-aside this-week status line (owner, Dec 3, 2026 —
/// Model B; Dec 9, 2026 — P1, shared with the Calculator): the
/// target and what already moved toward it, so the amount reads
/// as a target, not a second deduction — "$75 target, $50 already
/// moved, $25 more at the close." The Funds page's set-aside
/// editor and the Calculator's set-aside section render the SAME
/// line from this one helper, so the two can never disagree.
/// Pure math, no view state — pinned by SetAsideStatusLineTests
/// with the owner's live figures.
enum SetAsideStatusLine {
    /// - `savedCents`: the saved set-aside amount (nil until it
    ///   is known — no line until then).
    /// - `setAsideOn`: whether the set-aside is ON (the stored
    ///   mode; a mid-week flip leaves this week's target in
    ///   place, so a stored OFF with a live week target still
    ///   shows this week as on).
    /// - `week`: this week's `WeekResult` (nil until loaded —
    ///   the target falls back to the saved amount, and the
    ///   moved figure is unknown, so the line reads target-only).
    static func line(savedCents: Int?, setAsideOn: Bool, week: WeekResult?) -> String? {
        guard let saved = savedCents else { return nil }
        // OFF only when the stored mode is off AND this week's
        // snapshot is not still on: a mid-week flip leaves this
        // week's target in place (future-weeks-only), so a stored
        // OFF with a $75 week target still shows this week as on.
        // While the week has not loaded, the target reads as 0 and
        // the stored mode decides — the OFF line is right.
        let weekStillOn = (week?.weeklySetAsideCents ?? 0) > 0
        if !setAsideOn && !weekStillOn {
            return saved > 0
                ? "Off — nothing is set aside automatically. The \(MoneyFormat.formatCents(saved)) stays saved."
                : "Off — nothing is set aside automatically."
        }
        // This week's target is the week's snapshot — the amount
        // locked when the week started — falling back to the saved
        // amount while the week has not loaded yet.
        let target = week?.weeklySetAsideCents ?? saved
        guard let movedRaw = week?.allowanceToFundCents else {
            return "\(MoneyFormat.formatCents(target)) target each week."
        }
        // Already moved = the manual transfers plus the set-aside
        // already credited to the fund for this week (Dec 5, 2026).
        let moved = max(movedRaw, 0) + max(week?.setAsideCreditedCents ?? 0, 0)
        // The remaining top-up straight from the server (PR #153's
        // set_aside_remaining_cents, now max(0, target − moved)
        // since Dec 5, 2026); on an older server it is nil and the
        // line computes the same max(0, target − moved).
        let remaining = week?.setAsideRemainingCents ?? max(target - moved, 0)
        if moved > 0 {
            return "\(MoneyFormat.formatCents(target)) target, \(MoneyFormat.formatCents(moved)) already moved, \(MoneyFormat.formatCents(remaining)) more at the close."
        }
        return "\(MoneyFormat.formatCents(target)) target each week — nothing moved yet this week."
    }
}

/// The set-aside takes-effect line (owner, Dec 3, 2026 — "Should
/// be indicated when setting it"): a change takes effect from NEXT
/// week — this week's amount is locked when the week starts and
/// never moves mid-week — so the line names what this week keeps.
/// The Funds page's set-aside editor, the Calculator's set-aside
/// section, and the Extra Spending fund card's set-aside section
/// render the SAME line from this one helper, so the three can
/// never disagree. Pure math, no view state — pinned by
/// SetAsideSwitchTests with the owner's live figures.
enum SetAsideTakesEffectLine {
    /// - `pendingCents`: the amount typed in the field (nil while
    ///   empty or unparseable — then only a mode flip counts as a
    ///   change, exactly like the editors' `setAsideDiffers`).
    /// - `pendingOn`: the pending on/off selection.
    /// - `savedCents`: the saved set-aside amount (nil until it is
    ///   known — no line until then).
    /// - `savedOn`: the stored on/off mode.
    /// - `fundName`: the Extra Spending fund's display name.
    static func line(pendingCents: Int?, pendingOn: Bool, savedCents: Int?, savedOn: Bool, fundName: String) -> String? {
        let amountDiffers: Bool
        if let pending = pendingCents, let saved = savedCents {
            amountDiffers = pending != saved
        } else {
            amountDiffers = false
        }
        // A mode flip is a change too, even when the amount is
        // untouched (owner, Dec 3, 2026 — set-aside redesign,
        // Model B). Nothing differs: no line at all.
        guard amountDiffers || pendingOn != savedOn, let saved = savedCents else { return nil }
        if !pendingOn {
            if savedOn {
                return "Takes effect next week — this week's \(MoneyFormat.formatCents(saved)) still goes to \(fundName)."
            }
            return "Saved — this week stays off."
        }
        if !savedOn {
            return "Takes effect next week — this week nothing is set aside automatically."
        }
        return "Takes effect next week — this week's amount stays \(MoneyFormat.formatCents(saved))."
    }
}

/// The Weekly Budget Calculator as a full-screen popup (build
/// 44, owner Nov 18, 2026): opened by the "Calculate" button in
/// the expanded Spending card; the open section below the fund
/// cards is gone. Same content, same suggestion-only behaviour —
/// never setting the allowance (the two Apply buttons save the
/// set-aside and the Savings plan only; the allowance itself is
/// set separately). The content is a ScrollView, so it starts at the top
/// (the AddTransactionView forms' pattern); the X in the sheet
/// header dismisses it.
public struct WeeklyBudgetCalculatorSheet: View {
    public let householdId: UUID
    /// The charity fund's CURRENT display name (build 43, owner
    /// Nov 17, 2026 — item 16): the "Expected <fund>" section
    /// reads it, never a hardcoded "Charity".
    public let charityName: String
    /// The Extra Spending fund's CURRENT display name (owner, Dec 1,
    /// 2026 — the fund is a spending fund): the "Set aside for ..."
    /// section reads it, never a hardcoded name.
    public let fundName: String
    /// The Funds view model (build 69 — the Calculator's "Add
    /// Recurring Expense" option and its shared income): the
    /// Calculator reads its expenses AND its income LIVE from it,
    /// so an expense or income added here shows at once, and tags
    /// through it. Non-optional: `@ObservedObject` cannot wrap an
    /// Optional (the build-69 item-4 form, `FundsViewModel?`,
    /// failed Archive — `ObservedObject` requires a type that
    /// conforms to `ObservableObject`, and an Optional does not),
    /// so both presenters guarantee a view model before presenting
    /// (HomeView unwraps `ensureFundsViewModel()` in its cover).
    @ObservedObject public var viewModel: FundsViewModel
    /// The shared app state (Nov 26, 2026 — the tour walks
    /// THROUGH the Calculator): the in-sheet overlay below and
    /// the content's scroll-to read `appState.tour` from it.
    /// Both presenters (FundsView and the Weekly sheet) pass it;
    /// the overlay gates on the Calculator steps, so it only
    /// ever shows over the Funds Calculator the tour opens.
    public var appState: AppViewModel
    public var onClose: () -> Void

    public init(householdId: UUID, charityName: String, fundName: String, viewModel: FundsViewModel, appState: AppViewModel, onClose: @escaping () -> Void = {}) {
        self.householdId = householdId
        self.charityName = charityName
        self.fundName = fundName
        self._viewModel = ObservedObject(wrappedValue: viewModel)
        self.appState = appState
        self.onClose = onClose
    }

    public var body: some View {
        // Owner, Nov 26, 2026 (Calculator items 1 + 3): the
        // SheetHeader AND the suggestion sit fixed above the
        // scrolling inputs — the header used to scroll away with
        // the content, and the suggestion scrolled away when the
        // user edited inputs further down, so the result they
        // were working toward vanished. The ScrollView now lives
        // inside WeeklyBudgetCalculatorContent (below the fixed
        // suggestion); the sheet itself is just the header +
        // content, so both detents still size the sheet and the
        // inputs scroll within it.
        VStack(alignment: .leading, spacing: 16) {
            SheetHeader(title: TitleCase.apply(to: "Weekly Allowance Calculator"), onClose: onClose)
            WeeklyBudgetCalculatorContent(householdId: householdId, charityName: charityName, fundName: fundName, viewModel: viewModel, tour: appState.tour)
        }
        .padding()
        .background(DesignTokens.background)
        // iPad width (owner, Nov 26, 2026 — the sheet felt too
        // thin/narrow at 600pt, ~59% of a 1024pt iPad): up to
        // 800pt — the rename sheet and the Add to Charity popup
        // keep their 600pt. Dec 17, 2026 popup audit: the old
        // regular-size-class pin never fired inside the sheet
        // (an iPad sheet is compact), so the 800pt column only
        // ever appeared in the full-screen cover. The flexible
        // frame fills whatever the detent/cover proposes and
        // caps at 800, so a mini in portrait (768pt) fills its
        // screen instead of clipping at a fixed 800.
        .popupSheetWidth(800)
        // Build 68 (item 9): fitted detents, not a full page —
        // the content is a ScrollView, so it works in a compact
        // popup on iPad.
        // Tour steps open EXPANDED full size (owner, Dec 17,
        // 2026); normal use keeps medium/large.
        .presentationDetents(TourSheetPresentation.detents(
            isTourSheet: appState.tour.isActive && appState.tour.currentStep.sheet == .calculator))
        .presentationDragIndicator(.visible)
        // The walkthrough inside the Calculator (Nov 26, 2026):
        // the sheet's own overlay (the shell overlay sits behind
        // the sheet, invisible), gated on the current step
        // belonging to the Calculator. Attached to the root
        // VStack, so the overlay measures the sheet itself.
        // Nov 27, 2026 (highlight fix, second attempt): the
        // overlay resolves the step's anchor in its own layout
        // pass (see TourAnchorKey) — no stored frames.
        .overlayPreferenceValue(TourAnchorKey.self) { anchors in
            if appState.tour.isActive, appState.tour.currentStep.sheet == .calculator {
                TourOverlayView(tour: appState.tour, appState: appState, anchors: anchors)
            }
        }
    }
}

/// One "Your numbers" row's editor (Dec 14, 2026 redesign):
/// each opens the existing Calculator section for that one
/// thing. Dropping the redesign drops this with it.
enum CalculatorEditor: String, Identifiable {
    case income, expenses, charity, household, style, extraSpending, savings
    var id: String { rawValue }

    /// Build 164 (owner, Dec 14, 2026 — editor popups were
    /// huge tall sheets, mostly empty): short editors size
    /// to their content (fitted); the two list editors
    /// (income, expenses) keep medium/large detents and
    /// scroll inside.
    var sizesToContent: Bool {
        switch self {
        case .income, .expenses: return false
        case .charity, .household, .style, .extraSpending, .savings: return true
        }
    }
}

/// Answer/Needed twin-card layout (owner, Dec 14, 2026):
/// side by side same row where both fit one-line, stacked
/// equal full-width otherwise. B5 (audit, Dec 14, 2026):
/// keyed on the ACTUAL content width only — no screen-width
/// or regular-size-class override, which put the cards side
/// by side in narrow split views / sheets where they did
/// not fit one-line.
enum CalculatorTwinCardsLayout {
    static func usesSideBySide(contentWidth: CGFloat) -> Bool {
        contentWidth >= 560
    }
}

/// Fitted vs detent sizing for Calculator editors (build
/// 164) — the two cannot both apply to one sheet.
private struct CalculatorEditorSizing: ViewModifier {
    let sizesToContent: Bool
    func body(content: Content) -> some View {
        if sizesToContent {
            content.presentationSizing(.fitted)
        } else {
            content.presentationDetents([.medium, .large])
        }
    }
}

public struct WeeklyBudgetCalculatorContent: View {
    public let householdId: UUID
    /// The charity fund's CURRENT display name (build 43, owner
    /// Nov 17, 2026 — item 16): the "Expected <fund>" section
    /// reads it, never a hardcoded "Charity".
    public let charityName: String
    /// The Extra Spending fund's CURRENT display name (owner, Dec 1,
    /// 2026 — the fund is a spending fund): the "Set aside for ..."
    /// section reads it, never a hardcoded name.
    public let fundName: String
    /// The Funds view model (build 69): the Calculator reads its
    /// expenses AND its income LIVE from it — so an expense or
    /// income added here shows at once — and the "Add Recurring
    /// Expense" option tags through it. Non-optional (see the
    /// Sheet above: `@ObservedObject` cannot wrap an Optional).
    @ObservedObject public var viewModel: FundsViewModel
    /// The walkthrough state (Nov 26, 2026 — the tour walks
    /// THROUGH the Calculator): the section anchors report to
    /// it, and the ScrollViewReader below scrolls the current
    /// step's section into view. Observed directly — the
    /// content holds no @ObservedObject of AppViewModel, and
    /// the step changes publish nothing on the Funds view
    /// model, so without this the scroll-to onChange would
    /// never fire on same-sheet step changes.
    @ObservedObject public var tour: TourState
    /// The expenses the Calculator reads: live from the view
    /// model. (Build 67's `expenses` snapshot parameter is gone —
    /// the view model is the single live source now.)
    private var liveExpenses: [RecurringExpense] {
        viewModel.liveExpenses
    }
    /// The tag picker + editor state (build 69): adding a
    /// recurring expense from the Calculator picks a charge to
    /// tag, then opens the editor for the new expense.
    @State private var showExpensePicker = false
    @State private var editorExpense: RecurringExpense?
    /// Owner, Dec 1, 2026 (expense-label rule): whether the
    /// open editor is a TAG DRAFT from the picker (not yet
    /// tagged — Save tags it with the picked frequency) rather
    /// than an existing expense. Set when the picker hands a
    /// draft over, cleared when a list row is tapped instead.
    @State private var editorExpenseIsDraft = false
    /// The blank expense being created from scratch (owner,
    /// Nov 26, 2026): the Calculator's manual "Create a New
    /// Expense" opens the same editor ExpensesListView uses.
    @State private var newExpense: RecurringExpense?
    /// The Add Income sheet (owner, Nov 25, 2026): the inline add
    /// form is gone — a single button opens it instead (see
    /// itemSection).
    @State private var showIncomeSheet = false
    /// The expense the Calculator's trash is about to remove
    /// (build 78, owner Nov 25, 2026): the delete confirm
    /// dialog binds to this. Nil until a trash is tapped.
    @State private var expenseToRemove: RecurringExpense?
    /// The expense tagged in the picker, waiting for the picker
    /// to finish dismissing (build 78): the editor opens from
    /// the picker's onDismiss, not from a sleep — presenting a
    /// sheet while another is still dismissing collides, so the
    /// editor waits until the picker is fully gone. A plain
    /// close (no tag) leaves this nil and opens nothing.
    @State private var pendingExpense: RecurringExpense?
    /// The income sources (build 69, owner Nov 24, 2026 —
    /// "Calculator should be per household"): the shared
    /// household store, owned by the view model — every member
    /// sees the same income and the same suggested budget on
    /// every device. The view model publishes it, so an add or
    /// remove on one device reads through to the others.
    private var incomeItems: [CalculatorItem] {
        viewModel.calculatorIncome
    }
    @State private var charityText = ""
    /// The set-aside $ field's text (owner, Dec 1, 2026 —
    /// Extra Spending is a spending fund): how much to set aside
    /// for the fund each week. It comes off the suggested allowance
    /// after the lifestyle holdback. Empty means $0.
    @State private var weeklySavingsText = ""
    /// The last set-aside value written through to the server
    /// (owner, Dec 1, 2026 — §3.9, and Dec 2, 2026 — FIX 5):
    /// Apply writes the server and records the cents here, and
    /// the background refresh records the fetched server value
    /// too, so the "already the amount" guard can tell an
    /// unchanged field from a new one. Nil until the first Apply
    /// or refresh — an unknown server value always saves.
    @State private var lastSetAsideSyncedCents: Int? = nil
    /// The last set-aside MODE written through to the server
    /// (owner, Dec 3, 2026 — set-aside redesign, Model B): the
    /// same "already" role as the cents above, for the on/off
    /// switch. Nil until the first Apply or refresh — Apply is
    /// refused while it is nil (Dec 5, 2026 — audit S3, the C-F3
    /// mirror: an unknown mode used to save as the toggle's
    /// default ON and could flip the set-aside OFF→ON with no
    /// user action).
    @State private var lastSetAsideSyncedOn: Bool? = nil
    /// The set-aside on/off selection (owner, Dec 3, 2026 —
    /// Model B): the pending mode, synced from the server by
    /// refreshSetAsideFromServer — it only becomes the stored
    /// mode on Apply. The suggestion previews live from it, like
    /// the typed amount.
    @State private var setAsideOnSelection = true
    /// True once the user has flipped the set-aside on/off switch
    /// since the sheet opened — a background server refresh never
    /// clobbers a flipped selection (see
    /// `refreshSetAsideFromServer`).
    @State private var setAsideModeEdited = false
    /// True once the user has typed in the set-aside field since
    /// the sheet opened — a background server refresh never
    /// clobbers a typed value (see `refreshSetAsideFromServer`).
    @State private var setAsideEdited = false
    /// The Tzedaka Custom % field's text (owner, Nov 25, 2026):
    /// what the user typed while the % field is focused. When it
    /// is not focused the field shows the % the $ represents
    /// instead (see customCharityPercentBinding) — never stale.
    @State private var customCharityPercentText = ""
    /// True after tapping Custom until a preset is picked or the
    /// $ is typed to a preset value — keeps the % field visible
    /// when the $ happens to equal a preset (the derived
    /// selection alone would hide it).
    @State private var showingCustomCharityPercent = false
    @FocusState private var isCustomCharityPercentFocused: Bool
    @State private var lifestyle: LifestyleHoldback = .regular
    @State private var customHoldbackText = ""
    @State private var householdSize = 1
    @State private var incomeDraftName = ""
    @State private var incomeDraftAmount = ""
    @State private var incomeDraftFrequency: CalculatorFrequency = .monthly
    @State private var incomeError: String?
    /// The set-aside Apply error (owner, Dec 2, 2026 — FIX 5):
    /// an invalid amount, an unchanged amount, or a failed save
    /// shows here under the field, like the Funds page's
    /// setAsideError — the field is a draft until Apply is tapped.
    @State private var setAsideError: String?
    /// The weekly Savings plan: how much the user plans to put in
    /// savings each week (owner, Dec 2, 2026 — FIX 7). PLANNING-ONLY:
    /// it comes off the suggested allowance like the set-aside, but
    /// there is no savings pot on the app — no server write, no fund,
    /// no ledger. The field is a draft; Apply writes the stored
    /// value (amendment, Dec 2, 2026 — "With an apply button as
    /// well"). Empty means $0.
    @State private var savingsPlanText = ""
    /// The last APPLIED Savings amount, in cents — the stored value
    /// Apply compares against. Always known (read synchronously
    /// from UserDefaults at open; missing/empty means $0), unlike
    /// the set-aside's last-synced value, which is unknown until
    /// the server answers.
    @State private var lastAppliedSavingsPlanCents: Int = 0
    /// The Savings Apply error: an invalid amount or an unchanged
    /// amount shows here under the field.
    @State private var savingsPlanError: String?
    /// The ⓘ in the card header opens the formula explanation.
    @State private var showFormulaInfo = false
    /// The ⓘ beside Recurring Expenses opens the tagged-expenses
    /// note (build 68, item 14): the line used to sit inline.
    @State private var showChargesInfo = false
    /// The ⓘ beside Lifestyle and Expected Income (owner,
    /// Nov 26, 2026): short alerts explaining each section.
    @State private var showLifestyleInfo = false
    @State private var showIncomeInfo = false
    /// The "Your numbers" editor currently open (Dec 14, 2026
    /// redesign): each row opens the existing section for that
    /// one thing in its own sheet.
    @State private var calculatorEditor: CalculatorEditor?
    @State private var breakdownDetail: CalculatorBreakdownDetail?
    /// The Calculator content's actual laid-out width (B5,
    /// audit Dec 14, 2026), measured with GeometryReader via
    /// onGeometryChange — the twin cards and their skeleton
    /// key side-by-side vs stacked on this, never the screen.
    @State private var contentWidth: CGFloat = 0
    /// True once the stored inputs have loaded — saves are
    /// suppressed until then, so loading never overwrites the
    /// stored values with the empty defaults.
    @State private var didLoad = false

    public init(householdId: UUID, charityName: String, fundName: String, viewModel: FundsViewModel, tour: TourState) {
        self.householdId = householdId
        self.charityName = charityName
        self.fundName = fundName
        self._viewModel = ObservedObject(wrappedValue: viewModel)
        self._tour = ObservedObject(wrappedValue: tour)
        // Loading mandate (owner, Nov 26, 2026): the stored
        // inputs load HERE, synchronously, so the first paint
        // already shows them — the old `load()` in `onAppear`
        // painted the defaults first (Regular, household of 1,
        // empty charity $) and then swapped in the saved values,
        // so the fields, the preset highlight and the suggested
        // total all visibly changed after the sheet opened.
        // UserDefaults is synchronous, so there is no loading
        // state to gate on; `load()` below stays as a no-op guard.
        let defaults = UserDefaults.standard
        let prefix = "hb-budget-calc-\(householdId.uuidString)-"
        self._charityText = State(initialValue: defaults.string(forKey: prefix + "charity") ?? "")
        self._weeklySavingsText = State(initialValue: defaults.string(forKey: prefix + "weekly-savings") ?? "")
        // Weekly Savings plan (owner, Dec 2, 2026 — FIX 7): the
        // field opens on the last APPLIED value, and the guard
        // compares against it — missing/empty means $0 planned.
        let savedSavingsPlan = defaults.string(forKey: prefix + "savings-plan") ?? ""
        self._savingsPlanText = State(initialValue: savedSavingsPlan)
        self._lastAppliedSavingsPlanCents = State(initialValue: MoneyFormat.parseDollarsStrict(savedSavingsPlan) ?? 0)
        if let raw = defaults.string(forKey: prefix + "lifestyle"),
           let saved = LifestyleHoldback(rawValue: raw) {
            self._lifestyle = State(initialValue: saved)
        }
        self._customHoldbackText = State(initialValue: defaults.string(forKey: prefix + "custom-holdback") ?? "")
        let size = defaults.integer(forKey: prefix + "household-size")
        if size >= 1 { self._householdSize = State(initialValue: size) }
        self._didLoad = State(initialValue: true)
    }

    // MARK: - Local persistence (per household, no server)

    private func key(_ field: String) -> String {
        "hb-budget-calc-\(householdId.uuidString)-\(field)"
    }

    private func load() {
        guard !didLoad else { return }
        let defaults = UserDefaults.standard
        // Build 69 (owner, Nov 24, 2026 — "Calculator should be
        // per household"): income no longer loads from UserDefaults
        // — it is the shared household store, loaded by the view
        // model (`loadCalculatorIncome`, which also migrates any
        // old local entries once). Only the other inputs still
        // live per device (see the note in `save()`).
        charityText = defaults.string(forKey: key("charity")) ?? ""
        weeklySavingsText = defaults.string(forKey: key("weekly-savings")) ?? ""
        savingsPlanText = defaults.string(forKey: key("savings-plan")) ?? ""
        lastAppliedSavingsPlanCents = MoneyFormat.parseDollarsStrict(savingsPlanText) ?? 0
        if let raw = defaults.string(forKey: key("lifestyle")),
           let saved = LifestyleHoldback(rawValue: raw) {
            lifestyle = saved
        }
        customHoldbackText = defaults.string(forKey: key("custom-holdback")) ?? ""
        let size = defaults.integer(forKey: key("household-size"))
        if size >= 1 { householdSize = size }
        didLoad = true
    }

    private func save() {
        guard didLoad else { return }
        Self.persistDrafts(
            charityText: charityText, weeklySavingsText: weeklySavingsText,
            savingsPlanText: savingsPlanText, lifestyle: lifestyle,
            customHoldbackText: customHoldbackText, householdSize: householdSize,
            householdId: householdId
        )
    }

    /// Write the Calculator's per-device drafts to UserDefaults
    /// (owner, Dec 2, 2026 — FIX 7; Dec 9, 2026 — N-F7): the
    /// single place `save()` persists through. The Savings-plan
    /// draft rides here too, like the set-aside draft — it used
    /// to live only in state, so a background reload (which
    /// re-reads the stored values) discarded a typed-but-
    /// unapplied amount and the field fell back to the last
    /// APPLIED value. Typing now persists the draft on change;
    /// Apply still owns the applied value (see
    /// `savingsPlanSaveTapped`, which records
    /// `lastAppliedSavingsPlanCents` and toasts). Static so the
    /// test can pin the persisted key set without driving the
    /// view. Build 69: income is NOT written here — it lives in
    /// the shared household store and each add/remove writes
    /// through the view model at once. The other inputs (charity
    /// %, lifestyle, holdback, household size, weekly savings)
    /// still save per device — sharing them is a follow-up, not
    /// this build (see supabase/calculator-income.sql).
    /// Weekly set-aside (owner, Dec 1, 2026 — §3.9, and Dec 2,
    /// 2026 — FIX 5): the set-aside MUST reach the server —
    /// week-close reads it there — but it no longer writes
    /// through here. The field silently autosaved on every
    /// keystroke with no button, no toast, no confirmation, so
    /// the owner could never tell it saved. The draft persists
    /// here in UserDefaults; the server write lives behind the
    /// Apply button (see setAsideSaveTapped), which validates,
    /// guards the unchanged case, and toasts on success.
    static func persistDrafts(
        charityText: String, weeklySavingsText: String, savingsPlanText: String,
        lifestyle: LifestyleHoldback, customHoldbackText: String, householdSize: Int,
        householdId: UUID, defaults: UserDefaults = .standard
    ) {
        let prefix = "hb-budget-calc-\(householdId.uuidString)-"
        defaults.set(charityText, forKey: prefix + "charity")
        defaults.set(weeklySavingsText, forKey: prefix + "weekly-savings")
        defaults.set(savingsPlanText, forKey: prefix + "savings-plan")
        defaults.set(lifestyle.rawValue, forKey: prefix + "lifestyle")
        defaults.set(customHoldbackText, forKey: prefix + "custom-holdback")
        defaults.set(householdSize, forKey: prefix + "household-size")
    }

    /// Refresh the set-aside from the server (owner, Dec 1, 2026 —
    /// §3.9): the server value is the source of truth (week-close
    /// reads it), so a value set on another device shows here. The
    /// local UserDefaults value paints first (loading mandate);
    /// this adopts the server value only when it differs AND the
    /// user has not typed since the sheet opened — a typed value is
    /// never clobbered by a background fetch. Best-effort: a failed
    /// fetch leaves the local value in place.
    private func refreshSetAsideFromServer() async {
        guard !setAsideEdited, !setAsideModeEdited else { return }
        do {
            let serverCents = try await viewModel.context.client.postgrest.householdWeeklySetAsideCents(householdId: householdId)
            // Record the fetched server value even when it already
            // matches the field (owner, Dec 2, 2026 — FIX 5): the
            // "already the amount" guard in setAsideSaveTapped
            // compares against this, and the old early-return left
            // it nil on the common first-open path, so Apply would
            // have "saved" an unchanged amount.
            lastSetAsideSyncedCents = serverCents
            // The mode rides the same refresh (owner, Dec 3, 2026
            // — set-aside redesign, Model B): a missing column
            // (migration not yet applied) leaves the selection at
            // its default ON — never a failed Calculator.
            if let serverMode = try? await viewModel.context.client.postgrest.householdWeeklySetAsideMode(householdId: householdId) {
                let on = serverMode != "off"
                lastSetAsideSyncedOn = on
                setAsideOnSelection = on
            }
            guard !setAsideEdited, serverCents != weeklySavingsCents else { return }
            weeklySavingsText = String(format: "%.2f", Double(serverCents) / 100.0)
        } catch {
            // Best-effort: keep the local value.
        }
    }

    // MARK: - Formula
    //
    // (monthly income − expected charity − recurring charges)
    // spread over the year's 52 weeks (monthly × 12/52) = weekly
    // amount before lifestyle; the lifestyle holdback is then
    // kept back; then the weekly set-aside for Extra Spending and
    // the planned weekly Savings both come off (owner, Dec 1, 2026
    // — the set-aside feeds a spending fund; Dec 2, 2026 — FIX 7:
    // the Savings plan is planning-only, no pot on the app; Dec 3,
    // 2026 — Model B: the set-aside comes off only when it is ON).
    // (The old ÷ 4.33 divisor read $36.95/wk for $160/mo instead
    // of $36.92 — owner, Nov 26, 2026.)
    // Household-size scaling
    // (assumption, build 43 — the V2 plan says size scales "only
    // the variable week-to-week part" without giving the factor):
    // income and recurring charges are entered as HOUSEHOLD totals,
    // so the household weekly total does not multiply by size; size
    // scales the variable part in the per-person sense — the
    // per-person weekly figure is the suggested weekly amount
    // divided by the household size. If the owner wants size to
    // multiply a single-person baseline instead, that is a one-line
    // change to `suggestedWeeklyCents`.
    //
    // The set-aside and the Savings plan (owner, Dec 2, 2026 —
    // FIX 7): both come off after the holdback — the set-aside
    // feeds the Extra Spending fund (server, Apply), the Savings
    // plan is planning-only (per-device, Apply, no pot on the app).

    private var monthlyIncomeCents: Int {
        incomeItems.reduce(0) { $0 + $1.monthlyCents }
    }

    /// Build 67: the recurring costs come from the tagged
    /// Expenses list (single source of truth), not from
    /// hand-entered charges — the manual "Recurring Charges"
    /// section is gone, replaced by the expenses below.
    private var monthlyChargesCents: Int {
        liveExpenses.reduce(0) { $0 + $1.monthlyCents }
    }

    private var charityCents: Int {
        // Expected Tzedaka defaults to the household charity
        // rate (owner, Jan 1, 2027) when never set — empty
        // means "use my rate" (10% unless changed), an explicit
        // typed 0 still means $0.
        if charityText.trimmingCharacters(in: .whitespaces).isEmpty {
            let rateBp = viewModel.charitySettings?.defaultRateBp ?? 1000
            return Int((Double(monthlyIncomeCents) * Double(rateBp) / 10000.0).rounded())
        }
        return MoneyFormat.parseDollarsStrict(charityText) ?? 0
    }

    /// The holdback in effect (build 68, item 12): the picked
    /// stop's preset — except Custom, which reads its own %
    /// field and falls back to Regular 5% until a valid % is
    /// typed (the card says so under the field).
    private var holdbackPercent: Double {
        if lifestyle == .custom {
            if let bp = MoneyFormat.parseRatePercent(customHoldbackText) {
                return Double(bp) / 100.0
            }
            return LifestyleHoldback.regular.percent
        }
        return lifestyle.percent
    }

    /// The dollars the holdback keeps back each week, in cents —
    /// the "Keeps back $X/week" line under the Spending Style
    /// control (owner, Dec 9, 2026). Clamped to $0 when the
    /// amount before holdback is not positive: a negative
    /// remainder has nothing to keep back from, and the line
    /// must never read a negative kept-back figure.
    private var holdbackKeptBackCents: Int {
        max(0, LifestyleHoldback.weeklyKeptBackCents(
            weeklyBeforeHoldbackCents: weeklyBeforeHoldbackCents,
            holdbackPercent: holdbackPercent
        ))
    }

    private var monthlyRemainderCents: Int {
        monthlyIncomeCents - charityCents - monthlyChargesCents
    }

    private var weeklyBeforeHoldbackCents: Int {
        Int((Double(monthlyRemainderCents) * 12.0 / 52.0).rounded())
    }

    private var weeklySavingsCents: Int {
        MoneyFormat.parseDollarsStrict(weeklySavingsText) ?? 0
    }

    /// The planned weekly Savings, in cents (owner, Dec 2, 2026 —
    /// FIX 7): parsed from the TYPED value, so the suggestion
    /// previews live as he types — the stored value only changes
    /// on Apply (amendment). Empty means $0.
    private var savingsPlanCents: Int {
        MoneyFormat.parseDollarsStrict(savingsPlanText) ?? 0
    }

    /// Every figure the redesigned Calculator shows, from the
    /// one pure derivation (Dec 14, 2026) — the suggestion, the
    /// breakdown and the needed-monthly total all read it, so
    /// they can never disagree. The set-aside comes off only
    /// when it is ON, previewing live from the PENDING selection
    /// (owner, Dec 3, 2026 — Model B); the stored mode only
    /// changes on Apply.
    private var breakdown: CalculatorBreakdown {
        CalculatorBreakdown.make(
            monthlyIncomeCents: monthlyIncomeCents,
            charityCents: charityCents,
            monthlyChargesCents: monthlyChargesCents,
            holdbackPercent: holdbackPercent,
            setAsideWeeklyCents: setAsideOnSelection ? weeklySavingsCents : 0,
            savingsPlanWeeklyCents: savingsPlanCents,
            householdSize: householdSize
        )
    }

    private var suggestedWeeklyCents: Int {
        breakdown.suggestedWeeklyCents
    }

    private var perPersonCents: Int {
        breakdown.perPersonWeeklyCents
    }

    /// The monthly equivalent of the suggested weekly allowance
    /// (owner, Dec 3, 2026): weekly × 52 ÷ 12, the same month
    /// length the Calculator uses everywhere (see
    /// CalculatorFrequency.monthlyFactor). DISPLAY-ONLY, like the
    /// Calculator itself — it changes no math, no fund, no
    /// set-aside, and no money movement. Weekly is the source of
    /// truth; monthly is derived from it, as a guide for how much
    /// to set aside in the bank account each month to cover this
    /// lifestyle.
    private var monthlyEquivalentCents: Int {
        breakdown.monthlySpendingCents
    }

    /// The bank total (owner, Dec 9, 2026): spending + recurring
    /// expenses — what needs to be in the bank account at the
    /// beginning or end of each month. Monthly is the headline
    /// (the monthly allowance equivalent + the monthly
    /// recurring-expenses total); weekly is the guide. A
    /// non-positive suggestion clamps to $0 here too, so the
    /// total never drops below the expenses — the expenses still
    /// need to be in the bank even when nothing is left for the
    /// week. Display-only, like the monthly equivalent above —
    /// it changes no math, no fund, and no money movement.
    /// Needed each month (Dec 14, 2026 redesign — the old
    /// "Bank" total in plain words): monthly spending plus
    /// recurring bills.
    private var neededMonthlyCents: Int {
        breakdown.neededMonthlyCents
    }

    private var hasItems: Bool {
        !incomeItems.isEmpty || !liveExpenses.isEmpty
    }

    private var customHoldbackInvalid: Bool {
        !customHoldbackText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && MoneyFormat.parseRatePercent(customHoldbackText) == nil
    }

    // MARK: - Body
    //
    // Build 44 (owner, Nov 18, 2026): no FundsCard wrapper and no
    // header row any more — the sheet's SheetHeader supplies the
    // title and the X, and the ⓘ that explained the formula moved
    // to the suggestion block below. State, persistence, formula,
    // sections, and add/remove logic are unchanged from build 43.

    public var body: some View {
        // Dec 14, 2026 redesign (owner — separate branch, so it
        // can be dropped whole): one clear answer on top, the
        // needed-monthly total in plain words (no "Bank"), a
        // "How we got there" breakdown whose lines visibly
        // affect each other, and every input grouped into a
        // "Your numbers" list — each row opens the existing
        // section for that one thing in its own editor sheet,
        // sliding bars and all. Math, persistence and section
        // behaviour are unchanged; presentation only.
        //
        // Loading mandate (owner, Nov 26, 2026): until
        // `calculatorDataReady` the sheet shows a skeleton
        // shaped like the new layout and reveals the whole
        // Calculator at once when the data lands.
        VStack(alignment: .leading, spacing: 16) {
            if viewModel.calculatorDataReady {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            // Owner, Dec 14, 2026 (build 164): the
                            // answer and Needed each month are
                            // SAME SIZE, side by side on the same
                            // row where width allows (iPad, wide
                            // iPhone landscape); narrow iPhone
                            // stacks them equal full-width.
                            if hasItems {
                                twinCardsRow
                                breakdownCard
                            } else {
                                answerCard
                                    .tourAnchor(.calcSuggestion, tour: tour)
                                    .id(TourAnchor.calcSuggestion)
                            }
                            yourNumbersCard
                        }
                        // Build 164: breathing room so the top
                        // card never clips under the title.
                        .padding(.top, 4)
                        .padding(.bottom, 4)
                    }
                    .scrollIndicators(.hidden)
                    .onChange(of: tour.stepIndex) { _, _ in
                        // Calculator steps live in the Home
                        // section now (owner, Dec 17, 2026).
                        scrollTourAnchorIntoViewAfterSettle(proxy, tour: tour, tab: .home)
                    }
                }
            } else {
                ScrollView {
                    redesignSkeleton
                }
                .scrollIndicators(.hidden)
            }
        }
        .accessibilityIdentifier("funds.weeklyBudgetCalculator")
        .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { width in
            contentWidth = width
        }
        .onAppear {
            load()
            Task { await viewModel.ensureCalculatorDataLoaded() }
            Task { await refreshSetAsideFromServer() }
        }
        .onChange(of: charityText) { _, _ in save() }
        .onChange(of: weeklySavingsText) { _, _ in setAsideEdited = true; save() }
        .onChange(of: savingsPlanText) { _, _ in save() }
        .onChange(of: setAsideOnSelection) { _, _ in setAsideModeEdited = true }
        .onChange(of: lifestyle) { _, _ in save() }
        .onChange(of: customHoldbackText) { _, _ in save() }
        .onChange(of: householdSize) { _, _ in save() }
        .sheet(item: $calculatorEditor) { editor in
            editorSheet(editor)
        }
        .sheet(item: $breakdownDetail) { detail in
            breakdownDetailSheet(detail)
        }
        .alert(TitleCase.apply(to: "Weekly Allowance Calculator"), isPresented: $showFormulaInfo) {
            Button("OK") {}
        } message: {
            Text("We start with your monthly income, take off \(charityName) and recurring bills, then split what's left into weeks. Savings and your Spending Style come off that. The weekly spending includes the \(fundName) set-aside — it is part of spending, not extra on top. This only suggests an amount — your allowance doesn't change.")
        }
    }

    // MARK: - Redesign cards (Dec 14, 2026)

    /// Answer + Needed each month, equal size (owner,
    /// Dec 14, 2026): side by side where the width fits both
    /// one-line, stacked equal full-width otherwise.
    @ViewBuilder
    private var twinCardsRow: some View {
        if CalculatorTwinCardsLayout.usesSideBySide(contentWidth: contentWidth) {
            HStack(alignment: .top, spacing: 16) {
                answerCard
                    .tourAnchor(.calcSuggestion, tour: tour)
                    .id(TourAnchor.calcSuggestion)
                neededCard
            }
            .fixedSize(horizontal: false, vertical: true)
        } else {
            VStack(alignment: .leading, spacing: 16) {
                answerCard
                    .tourAnchor(.calcSuggestion, tour: tour)
                    .id(TourAnchor.calcSuggestion)
                neededCard
            }
        }
    }

    /// The one answer: what the household can spend each week,
    /// whole dollars, with the per-person figure under it.
    private var answerCard: some View {
        SettingsCard(title: nil) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    infoButton(label: "How the suggestion is worked out") {
                        showFormulaInfo = true
                    }
                    Text("You can spend")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DesignTokens.muted)
                    Spacer(minLength: 0)
                }
                if hasItems {
                    Text("\(CalculatorBreakdown.wholeDollars(max(0, suggestedWeeklyCents))) a week")
                        .font(.system(size: 36, weight: .bold))
                        .foregroundStyle(DesignTokens.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                    Text("About \(CalculatorBreakdown.wholeDollars(max(0, perPersonCents))) each, for \(householdSize) \(householdSize == 1 ? "person" : "people")")
                        .font(.system(size: 15))
                        .foregroundStyle(DesignTokens.muted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    if breakdown.setAsideWeeklyCents > 0 && suggestedWeeklyCents > 0 {
                        Text("Includes \(MoneyFormat.formatCents(breakdown.extraPortionWeeklyCents))/wk set aside for \(fundName)")
                            .font(.system(size: 15))
                            .foregroundStyle(DesignTokens.muted)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if suggestedWeeklyCents <= 0 {
                        FundsMuted("That leaves nothing for the week — add your expected income below, or reduce the recurring expenses, the set-aside, or the planned savings.")
                    }
                } else {
                    FundsMuted("Add your expected income below — the suggestion appears here once income and expenses are in.")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    /// What the month needs (owner, Jan 1, 2027): Tzedaka +
    /// bills + savings + total spending (Extra inside it,
    /// counted once). Kept back is not needed.
    private var neededCard: some View {
        SettingsCard(title: nil) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    // Same label-row height as the answer card
                    // (its ⓘ hit area), so insides line up.
                    infoButton(label: "How the suggestion is worked out") {
                        showFormulaInfo = true
                    }
                    Text("Needed each month")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DesignTokens.muted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    Spacer(minLength: 0)
                }
                Text(CalculatorBreakdown.wholeDollars(neededMonthlyCents))
                    .font(.system(size: 36, weight: .bold))
                    .foregroundStyle(breakdown.shortfallMonthlyCents > 0 ? DesignTokens.errorText : DesignTokens.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                if breakdown.shortfallMonthlyCents > 0 {
                    Text("Short by \(CalculatorBreakdown.wholeDollars(breakdown.shortfallMonthlyCents)) a month — \(charityName), bills, \(fundName), savings are more than your income, so spending is $0.")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DesignTokens.errorText)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("\(charityName) + bills + savings + spending (incl. \(fundName))")
                        .font(.system(size: 15))
                        .foregroundStyle(DesignTokens.muted)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    /// How we got there: every line visibly affects the next,
    /// exact cents, reconciling to the suggested allowance.
    private var breakdownCard: some View {
        SettingsCard(title: nil) {
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 6) {
                    infoButton(label: "How the suggestion is worked out") {
                        showFormulaInfo = true
                    }
                    Text("How We Got There")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(DesignTokens.ink)
                    Spacer(minLength: 0)
                }
                // Build 164 (owner, Dec 14, 2026): weekly
                // only on the face — monthly behind a tap.
                breakdownRow(CalculatorBreakdownDetail(
                    label: "Income",
                    weeklyCents: breakdown.incomeWeeklyCents,
                    monthlyCents: breakdown.monthlyIncomeCents,
                    explanation: "Your expected income each month, split into weeks."
                ))
                breakdownRow(breakdown.charityBreakdownDetail(name: charityName))
                Divider()
                breakdownRow(CalculatorBreakdownDetail(
                    label: "Left after \(charityName)",
                    weeklyCents: CalculatorBreakdown.weeklyFromMonthly(breakdown.afterCharityMonthlyCents),
                    monthlyCents: breakdown.afterCharityMonthlyCents,
                    explanation: "Income minus \(charityName) — \(charityName) comes off first. Bills and spending come out of what is left."
                ))
                Divider()
                breakdownRow(CalculatorBreakdownDetail(
                    label: "Recurring bills",
                    weeklyCents: -breakdown.chargesWeeklyCents,
                    monthlyCents: -breakdown.monthlyChargesCents,
                    explanation: "Your recurring bills each month, split into weeks."
                ))
                breakdownRow(CalculatorBreakdownDetail(
                    label: "Savings plan",
                    weeklyCents: -breakdown.savingsPlanWeeklyCents,
                    monthlyCents: -CalculatorBreakdown.monthlyFromWeekly(breakdown.savingsPlanWeeklyCents),
                    explanation: "Your planned savings each week."
                ))
                breakdownRow(CalculatorBreakdownDetail(
                    label: "Kept back (\(styleShortLabel))",
                    weeklyCents: -breakdown.keptBackWeeklyCents,
                    monthlyCents: -CalculatorBreakdown.monthlyFromWeekly(breakdown.keptBackWeeklyCents),
                    explanation: "Kept back for surprises by your Spending Style."
                ))
                Divider()
                Button {
                    breakdownDetail = CalculatorBreakdownDetail(
                        label: "Spending you can afford",
                        weeklyCents: breakdown.suggestedWeeklyCents,
                        monthlyCents: CalculatorBreakdown.monthlyFromWeekly(breakdown.suggestedWeeklyCents),
                        explanation: "Income, minus \(charityName), bills, savings and kept back — what is left is the spending you can afford, including the \(fundName) set-aside. This only suggests an amount — your allowance does not change."
                    )
                } label: {
                    HStack {
                        Text("Spending you can afford")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(DesignTokens.ink)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Text("\(signedCents(breakdown.suggestedWeeklyCents))/wk")
                            .font(.system(size: 16, weight: .bold))
                            .foregroundStyle(breakdown.suggestedWeeklyCents < 0 ? DesignTokens.errorText : DesignTokens.primary)
                            .lineLimit(1)
                        Image(systemName: "chevron.right")
                            .font(.system(size: 12, weight: .semibold))
                            .foregroundStyle(DesignTokens.muted)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Spending you can afford, \(signedCents(breakdown.suggestedWeeklyCents)) a week. Monthly detail")
                if breakdown.setAsideWeeklyCents > 0 {
                    breakdownRow(CalculatorBreakdownDetail(
                        label: "Of that, \(fundName) set aside",
                        weeklyCents: breakdown.extraPortionWeeklyCents,
                        monthlyCents: CalculatorBreakdown.monthlyFromWeekly(breakdown.extraPortionWeeklyCents),
                        explanation: "Part of the weekly spending above, set aside for \(fundName) — not counted again on top."
                    ))
                    breakdownRow(CalculatorBreakdownDetail(
                        label: "Regular spending",
                        weeklyCents: breakdown.regularWeeklyCents,
                        monthlyCents: CalculatorBreakdown.monthlyFromWeekly(breakdown.regularWeeklyCents),
                        explanation: "The weekly spending above, minus the \(fundName) portion."
                    ))
                }
            }
        }
    }

    private func signedCents(_ cents: Int) -> String {
        cents < 0 ? "-\(MoneyFormat.formatCents(-cents))" : MoneyFormat.formatCents(cents)
    }

    /// One weekly breakdown line; tap opens the monthly
    /// detail popup.
    private func breakdownRow(_ detail: CalculatorBreakdownDetail) -> some View {
        Button {
            breakdownDetail = detail
        } label: {
            HStack {
                Text(detail.label)
                    .font(.system(size: 15))
                    .foregroundStyle(DesignTokens.muted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Spacer(minLength: 8)
                Text("\(signedCents(detail.weeklyCents))/wk")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(DesignTokens.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(DesignTokens.muted)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(detail.label), \(signedCents(detail.weeklyCents)) a week. Monthly detail")
    }

    /// The monthly detail behind a breakdown line — small
    /// fitted popup, weekly and monthly side by side.
    private func breakdownDetailSheet(_ detail: CalculatorBreakdownDetail) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            SheetHeader(
                title: TitleCase.apply(to: detail.label),
                onClose: { breakdownDetail = nil },
                onBack: { breakdownDetail = nil }
            )
            HStack(spacing: 16) {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Each Week")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(DesignTokens.muted)
                    Text(signedCents(detail.weeklyCents))
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(detail.weeklyCents < 0 ? DesignTokens.errorText : DesignTokens.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Each Month")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(DesignTokens.muted)
                    Text(signedCents(detail.monthlyCents))
                        .font(.system(size: 24, weight: .bold))
                        .foregroundStyle(DesignTokens.ink)
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            FundsMuted(detail.explanation)
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 20)
        .popupSheetWidth()
        .presentationSizing(.fitted)
        .presentationDragIndicator(.visible)
        .presentationBackground(DesignTokens.surface)
    }

    /// "Regular 5%" / "Custom 7%" for the kept-back line.
    private var styleShortLabel: String {
        let name: String
        switch lifestyle {
        case .minimalist: name = "Careful"
        case .regular: name = "Regular"
        case .loose: name = "Big spender"
        case .custom: name = "Custom"
        }
        let pct = holdbackPercent
        let pctText = pct == pct.rounded() ? "\(Int(pct))%" : String(format: "%.1f%%", pct)
        return "\(name) · \(pctText)"
    }

    /// Your numbers: every input in one list, current value on
    /// the row, tap opens that one thing's editor.
    private var yourNumbersCard: some View {
        SettingsCard(title: nil) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Your Numbers")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(DesignTokens.ink)
                    .padding(.bottom, 6)
                yourNumberRow(
                    title: "Expected income",
                    value: "\(MoneyFormat.formatCents(monthlyIncomeCents))/mo",
                    editor: .income
                )
                .tourAnchor(.calcIncome, tour: tour)
                .id(TourAnchor.calcIncome)
                Divider()
                yourNumberRow(
                    title: "Recurring expenses",
                    value: "\(MoneyFormat.formatCents(monthlyChargesCents))/mo",
                    editor: .expenses
                )
                .tourAnchor(.calcExpenses, tour: tour)
                .id(TourAnchor.calcExpenses)
                Divider()
                yourNumberRow(
                    title: "Expected \(charityName)",
                    // Build 164 (owner, Dec 14, 2026): amount
                    // only on the row face; the percentage
                    // lives in the editor popup's bar.
                    value: "\(MoneyFormat.formatCents(charityCents))/mo",
                    editor: .charity
                )
                .tourAnchor(.calcCharity, tour: tour)
                .id(TourAnchor.calcCharity)
                Divider()
                yourNumberRow(
                    title: "Household size",
                    value: "\(householdSize) \(householdSize == 1 ? "person" : "people")",
                    editor: .household
                )
                .tourAnchor(.calcHousehold, tour: tour)
                .id(TourAnchor.calcHousehold)
                Divider()
                yourNumberRow(
                    title: "Spending style",
                    value: styleShortLabel,
                    editor: .style
                )
                Divider()
                // Set-aside editor is admin only (Dec 3, 2026 —
                // C-F1); a member sees the value, no editor.
                yourNumberRow(
                    title: fundName,
                    value: setAsideOnSelection
                        ? "\(MoneyFormat.formatCents(weeklySavingsCents))/wk"
                        : "Off",
                    editor: viewModel.context.isAdmin ? .extraSpending : nil
                )
                Divider()
                yourNumberRow(
                    title: "Savings plan",
                    value: "\(MoneyFormat.formatCents(savingsPlanCents))/wk",
                    editor: .savings
                )
            }
        }
    }

    private func yourNumberRow(title: String, value: String, editor: CalculatorEditor?) -> some View {
        Group {
            if let editor {
                Button {
                    calculatorEditor = editor
                } label: {
                    yourNumberRowContent(title: title, value: value, tappable: true)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(title), \(value). Edit")
            } else {
                yourNumberRowContent(title: title, value: value, tappable: false)
            }
        }
    }

    private func yourNumberRowContent(title: String, value: String, tappable: Bool) -> some View {
        HStack(spacing: 8) {
            Text(title)
                .font(.system(size: 16))
                .foregroundStyle(DesignTokens.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            Spacer(minLength: 8)
            Text(value)
                .font(.system(size: 15))
                .foregroundStyle(DesignTokens.muted)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            if tappable {
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(DesignTokens.muted)
            }
        }
        .padding(.vertical, 10)
        .contentShape(Rectangle())
    }

    /// One "Your numbers" editor: the existing section for
    /// that one thing, sliding bars and all, in its own sheet
    /// with a back chevron to the list.
    private func editorSheet(_ editor: CalculatorEditor) -> some View {
        // Build 164 (owner, Dec 14, 2026): short editors size
        // to their content — no tall empty sheet. A ScrollView
        // reports an unbounded ideal height, so fitted editors
        // lay out in a plain VStack (keyboard avoidance lifts
        // the fitted sheet, field and Apply stay visible);
        // list editors keep scrolling in medium/large detents.
        VStack(alignment: .leading, spacing: 16) {
            SheetHeader(
                title: TitleCase.apply(to: editorTitle(editor)),
                onClose: { calculatorEditor = nil },
                onBack: { calculatorEditor = nil }
            )
            if editor.sizesToContent {
                editorSection(editor)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        editorSection(editor)
                    }
                    .padding(.bottom, 4)
                }
                .scrollIndicators(.hidden)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 20)
        .popupSheetWidth()
        .modifier(CalculatorEditorSizing(sizesToContent: editor.sizesToContent))
        .presentationDragIndicator(.visible)
        .presentationBackground(DesignTokens.surface)
    }

    @ViewBuilder
    private func editorSection(_ editor: CalculatorEditor) -> some View {
        switch editor {
        case .income:
            incomeSection(showHeader: false)
        case .expenses:
            chargesSection(showHeader: false)
        case .charity:
            charitySection(showHeader: false)
        case .household:
            householdSizeSection
        case .style:
            lifestyleSection(showHeader: false)
        case .extraSpending:
            savingsSection(showHeader: false)
        case .savings:
            savingsPlanSection(showHeader: false)
        }
    }

    private func editorTitle(_ editor: CalculatorEditor) -> String {
        switch editor {
        case .income: return "Expected Income"
        case .expenses: return "Recurring Expenses"
        case .charity: return "Expected \(charityName)"
        case .household: return "Household Size"
        case .style: return "Spending Style"
        case .extraSpending: return "Set Aside for \(fundName)"
        case .savings: return "Savings Plan"
        }
    }

    /// The blue ⓘ, before its label (owner, Dec 14, 2026 —
    /// info icons before the words, uniform column).
    private func infoButton(label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: "info.circle")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(DesignTokens.primary)
                .hitArea44()
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var answerSkeletonCard: some View {
        SettingsCard(title: nil) {
            VStack(alignment: .leading, spacing: 12) {
                skeletonBar(0.35, height: 18)
                skeletonBar(0.65, height: 44)
                skeletonBar(0.5, height: 18)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    private var neededSkeletonCard: some View {
        SettingsCard(title: nil) {
            VStack(alignment: .leading, spacing: 12) {
                skeletonBar(0.4, height: 18)
                skeletonBar(0.45, height: 36)
                skeletonBar(0.7, height: 18)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
    }

    /// The redesign skeleton: the same cards in the same
    /// order, thick bars spanning realistic fractions of the
    /// card, shimmering — never small thin stubs.
    private var redesignSkeleton: some View {
        VStack(alignment: .leading, spacing: 16) {
            // Mirror the twin cards (audit, Dec 14, 2026):
            // side by side at the same actual content width
            // the loaded cards use, stacked below it — the
            // skeleton never jumps shape when data lands.
            if CalculatorTwinCardsLayout.usesSideBySide(contentWidth: contentWidth) {
                HStack(alignment: .top, spacing: 16) {
                    answerSkeletonCard
                    neededSkeletonCard
                }
                .fixedSize(horizontal: false, vertical: true)
            } else {
                answerSkeletonCard
                neededSkeletonCard
            }
            SettingsCard(title: nil) {
                VStack(alignment: .leading, spacing: 12) {
                    skeletonBar(0.45, height: 20)
                    ForEach(0..<7, id: \.self) { _ in
                        skeletonBar(0.92, height: 18)
                    }
                    skeletonBar(0.92, height: 20)
                }
            }
            SettingsCard(title: nil) {
                VStack(alignment: .leading, spacing: 12) {
                    skeletonBar(0.4, height: 20)
                    ForEach(0..<7, id: \.self) { _ in
                        skeletonBar(0.92, height: 20)
                    }
                }
            }
        }
    }

    private func skeletonBar(_ fraction: CGFloat, height: CGFloat) -> some View {
        GeometryReader { geometry in
            SkeletonBlock(width: geometry.size.width * fraction, height: height)
        }
        .frame(height: height)
    }

    private func incomeSection(showHeader: Bool = true) -> some View {
        itemSection(
            title: "Expected Income",
            items: incomeItems,
            draftTitle: "Add Income",
            draftName: $incomeDraftName,
            draftAmount: $incomeDraftAmount,
            draftFrequency: $incomeDraftFrequency,
            error: incomeError,
            monthlyTotalCents: monthlyIncomeCents,
            onAdd: addIncomeItem,
            onRemove: removeIncomeItem,
            infoMessage: "Add each person's monthly income here. It's shared with your household.",
            showInfo: $showIncomeInfo,
            showHeader: showHeader
        )
    }

    /// Build 67 (owner, Nov 23, 2026): the "Recurring Charges"
    /// section is GONE as a hand-entered list — the recurring
    /// costs now come from the tagged Expenses list (single source
    /// of truth, derived from real transactions). This section
    /// only READS them: each expense with its frequency and
    /// monthly figure, and the monthly total that feeds the
    /// suggestion above. Nothing is typed here; expenses are
    /// tagged from a transaction's Actions sheet and managed
    /// from Recurring Expenses on the Weekly Budget sheet.
    /// Build 67 (owner, Nov 23, 2026): the manual "Recurring
    /// Charges" section is replaced by a read-only section
    /// driven by tagged expenses. Each row shows the expense
    /// name and the recurring amount with its frequency
    /// suffix ($160.00/mo).
    ///
    /// Build 69 (owner, Nov 24, 2026): an "Add Recurring
    /// Expense" option (admin only) — it opens a picker of
    /// taggable charges, tags the chosen one through the same
    /// tag_transaction_expense RPC the Actions sheet uses, and
    /// opens the editor for the new expense. The new expense is
    /// the SAME row the Recurring Expenses list and the
    /// Calculator read — never a second, disconnected store.
    private func chargesSection(showHeader: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            // Build 68 (item 14): the "From your tagged
            // expenses…" line lives behind this ⓘ now, not
            // inline under the rows. ⓘ before the words
            // (owner, Dec 14, 2026).
            // B2 (audit, Dec 14, 2026): in the editor the sheet
            // title already says Recurring Expenses — no second
            // header; the info access stays as a muted line.
            if showHeader {
                InfoFirstLabel(glyphSize: 17,
                               action: { showChargesInfo = true },
                               accessibilityLabel: "About recurring expenses") {
                    Text("Recurring Expenses")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(DesignTokens.ink)
                }
            } else {
                InfoFirstLabel(glyphSize: 17,
                               action: { showChargesInfo = true },
                               accessibilityLabel: "About recurring expenses") {
                    Text("Your tagged recurring bills.")
                        .font(.system(size: 14))
                        .foregroundStyle(DesignTokens.muted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            // Owner, Dec 2, 2026 — FIX 6: one-time expenses don't
            // show here — this is the Recurring Expenses card. They
            // contribute $0 to the monthly total (monthlyFactor 0),
            // so excluding them changes no math — display only.
            let recurringExpenses = liveExpenses.filter { $0.frequency != .oneTime }
            if recurringExpenses.isEmpty {
                FundsMuted("No expenses yet — create one below, or tag a transaction as an Expense.")
            } else {
                // Owner, Dec 2, 2026 — grouped by frequency like
                // the Recurring Expenses list sheet (ExpensesViews):
                // longest first (Yearly, Monthly, Quarterly, Weekly),
                // amount high-to-low inside each group (FIX 6), with
                // a small header per group. Order only: the Monthly
                // Total below sums all rows.
                let groups = ExpenseFrequency.grouped(recurringExpenses)
                ForEach(groups.indices, id: \.self) { groupIndex in
                    let group = groups[groupIndex]
                    FrequencySectionHeader(group.frequency.displayName)
                    ForEach(group.expenses) { expense in
                    HStack(spacing: 4) {
                        // Owner, Nov 26, 2026: tap a row to EDIT
                        // that expense — the "Recurring Expenses"
                        // row on the Weekly Budget popup is gone
                        // (its only job was opening the full list
                        // for editing), so this is now the edit
                        // path. The trash stays a separate button
                        // beside it, never inside the edit tap
                        // target. Members stay read-only: the
                        // button is disabled for them, and the
                        // editor is admin-only server-side, same
                        // as the create/tag flows.
                        Button {
                            editorExpense = expense
                            editorExpenseIsDraft = false
                        } label: {
                            HStack(spacing: 4) {
                                Text(TransactionFormatting.displayMerchant(expense.name))
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(DesignTokens.ink)
                                    .lineLimit(1)
                                Spacer()
                                // Owner, Dec 1, 2026 (build 140):
                                // the weekly breakdown, not monthly —
                                // a $3,000/mo mortgage reads
                                // $692.31/wk here (monthly × 12/52,
                                // exact). The per-occurrence amount
                                // above stays as-is; the subline only
                                // shows when the frequency is not
                                // already weekly. The monthly total
                                // feeding the suggestion formula is
                                // untouched.
                                VStack(alignment: .trailing, spacing: 2) {
                                    Text("\(MoneyFormat.formatCents(expense.amountCents))\(expense.frequency.shortSuffix)")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(DesignTokens.ink)
                                    if expense.frequency != .weekly {
                                        Text("\(MoneyFormat.formatCents(expense.weeklyCents))/wk")
                                            .font(.system(size: 13))
                                            .foregroundStyle(DesignTokens.muted)
                                    }
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(!viewModel.context.isAdmin)
                        .accessibilityLabel("Edit \(expense.name)")
                        // Build 78 (owner, Nov 25, 2026): delete
                        // from the Calculator — the red trash,
                        // mirroring the Expected Income rows'
                        // trash exactly (15pt semibold, #dc2626,
                        // padding 6, contentShape, plain style).
                        // Admin only (removal is admin-only
                        // server-side). Tapping asks first (the
                        // dialog below); the delete itself is the
                        // same removeExpense the editor's Remove
                        // uses, so a locked week's error surfaces
                        // through its guarded error path.
                        if viewModel.context.isAdmin {
                            Button {
                                expenseToRemove = expense
                            } label: {
                                Image(systemName: "trash")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(DesignTokens.errorText)
                                    .padding(6)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove \(expense.name)")
                        }
                    }
                    }
                }
            }
            // Owner, Nov 26, 2026: the Monthly Total sits ABOVE
            // the buttons, directly under the rows it summarises
            // — it read as an afterthought below them. The total
            // first, then the actions that add to it.
            calculatorTotalRow(value: MoneyFormat.formatCents(monthlyChargesCents))
            // Owner, Nov 26, 2026: manually typing one in is the
            // MAIN way to add a recurring expense — so the manual
            // "Create a New Expense" is the solid-blue primary on
            // top here (the same blank editor ExpensesListView
            // opens), and "Add Recurring Expense" (tag a charge)
            // is the tertiary OUTLINE button below it. The two
            // never share a treatment (standing button rule).
            // Admin only — creating and tagging are admin-only
            // server-side.
            // Owner, Nov 26, 2026: a bit more air around the
            // buttons — the group carries 8pt extra vertical
            // padding, so the gaps above and below it are ~20pt
            // instead of the section's 12pt. The two buttons keep
            // the section's 12pt gap between them.
            if viewModel.context.isAdmin {
                VStack(alignment: .leading, spacing: 12) {
                    Button {
                        newExpense = RecurringExpense(
                            id: UUID(),
                            householdId: householdId,
                            transactionId: nil,
                            name: "",
                            amountCents: 0,
                            frequency: .monthly
                        )
                    } label: {
                        Label("Create a New Expense", systemImage: "plus")
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .accessibilityLabel("Create a new recurring expense")
                    Button {
                        showExpensePicker = true
                    } label: {
                        Label("Add Recurring Expense", systemImage: "plus.circle")
                    }
                    .buttonStyle(OutlineButtonStyle())
                    .accessibilityLabel("Add recurring expense")
                }
                .padding(.vertical, 8)
            }
        }
        .alert("Recurring Expenses", isPresented: $showChargesInfo) {
            Button("OK") {}
        } message: {
            // Owner, Nov 26, 2026: the "Recurring Expenses" row
            // on the Weekly Budget popup is gone — there is no
            // separate list to manage them from anymore. Tap a
            // row here to edit it; the trash removes it.
            Text("These are your tagged recurring bills. Tap one to edit it, or remove it with its trash.")
        }
        // Build 78 (owner, Nov 25, 2026): the delete confirm —
        // a destructive dialog (soft-red Remove Expense primary,
        // grey Keep It secondary — each button a different
        // colour), worded like the editor's Remove confirm.
        // The delete is the same removeExpense the editor uses;
        // a locked week's error surfaces through its guarded
        // error path, never swallowed.
        .appConfirmDialog(item: $expenseToRemove) { expense in
            AppConfirmDialog.Config(
                title: "Remove Expense",
                message: "Remove \(expense.name) (\(MoneyFormat.formatCents(expense.amountCents))\(expense.frequency.shortSuffix))? It counts as a purchase again.",
                primaryTitle: "Remove Expense",
                tone: .destructive,
                secondaryTitle: "Keep It",
                onPrimary: { Task { await viewModel.removeExpense(expense) } }
            )
        }
        .sheet(isPresented: $showExpensePicker, onDismiss: {
            // Build 78 (owner, Nov 25, 2026): the editor opens
            // from the picker's onDismiss — the picker is fully
            // gone by then, so there is no sheet-dismiss
            // collision and no 400ms sleep (see pendingExpense).
            // Owner, Dec 1, 2026 (expense-label rule): the picker
            // hands over a DRAFT, not a tagged expense — nothing
            // is tagged until the editor's Save picks a frequency.
            if let pending = pendingExpense {
                pendingExpense = nil
                editorExpense = pending
                editorExpenseIsDraft = true
            }
        }) {
            ExpenseTagPickerSheet(
                viewModel: viewModel,
                onTagged: { expense in
                    pendingExpense = expense
                },
                onClose: { showExpensePicker = false }
            )
        }
        .sheet(item: $editorExpense) { expense in
            ExpenseEditorSheet(
                expense: expense,
                onSave: { name, amountCents, frequency in
                    // Owner, Dec 1, 2026 (expense-label rule): a
                    // DRAFT saves by tagging the row with the
                    // picked frequency — nothing was tagged when
                    // the picker handed it over. An existing
                    // expense saves the usual way.
                    if editorExpenseIsDraft {
                        guard let transactionId = expense.transactionId,
                              let transaction = viewModel.allTransactions.first(where: { $0.id == transactionId }) else {
                            return false
                        }
                        return await viewModel.tagExpense(transaction, name: name, amountCents: amountCents, frequency: frequency)
                    }
                    return await viewModel.updateExpense(expense, name: name, amountCents: amountCents, frequency: frequency)
                },
                onRemove: {
                    guard !editorExpenseIsDraft else { return false }
                    return await viewModel.removeExpense(expense)
                },
                onClose: { editorExpense = nil },
                isNew: editorExpenseIsDraft,
                requireFrequencyChoice: editorExpenseIsDraft
            )
        }
        // Owner, Nov 26, 2026: create an expense from scratch —
        // blank name, $0.00, frequency unpicked, NO Remove
        // (nothing to remove yet). Save creates it via the view
        // model's createExpense (the create_recurring_expense
        // path) — the same blank editor ExpensesListView opens.
        // Owner, Dec 1, 2026 (expense-label rule): the frequency
        // is required here too — no monthly default.
        .sheet(item: $newExpense) { expense in
            ExpenseEditorSheet(
                expense: expense,
                onSave: { name, amountCents, frequency in
                    await viewModel.createExpense(name: name, amountCents: amountCents, frequency: frequency) != nil
                },
                onRemove: { false },
                onClose: { newExpense = nil },
                isNew: true,
                requireFrequencyChoice: true
            )
        }
    }

    /// The Calculator's Monthly Total row (owner, Nov 25, 2026):
    /// a total, not a plain breakdown row — 17pt bold ink on both
    /// sides (the shared FundsBreakdownRow is 15pt with a grey
    /// label) with 8pt extra vertical padding, so it stands apart
    /// from the rows above it. The shared component is untouched.
    private func calculatorTotalRow(value: String) -> some View {
        HStack {
            Text("Monthly Total")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(DesignTokens.ink)
            Spacer()
            Text(value)
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(DesignTokens.ink)
        }
        .padding(.vertical, 8)
    }

    /// One hand-entered list (income or charges): the saved rows
    /// with their monthly figure, the monthly total, then the add
    /// button. Rows are minimal — name + frequency + monthly
    /// amount — like the activity rows.
    ///
    /// Owner, Nov 25, 2026: the add form is NOT inline any more —
    /// the full form (name + amount + frequency + Add) sat on the
    /// page at all times and read cluttered. It is a single blue
    /// button now, matching Add Recurring Expense, and the same
    /// form opens in a sheet. `draftTitle` titles that sheet.
    private func itemSection(
        title: String,
        items: [CalculatorItem],
        draftTitle: String,
        draftName: Binding<String>,
        draftAmount: Binding<String>,
        draftFrequency: Binding<CalculatorFrequency>,
        error: String?,
        monthlyTotalCents: Int,
        onAdd: @escaping () -> Void,
        onRemove: @escaping (CalculatorItem) -> Void,
        infoMessage: String? = nil,
        showInfo: Binding<Bool> = .constant(false),
        showHeader: Bool = true
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            // Owner, Nov 26, 2026: the ⓘ beside the header —
            // same treatment as Recurring Expenses' ⓘ. Only
            // when the caller passes an info message. ⓘ before
            // the words (owner, Dec 14, 2026); without an info
            // message the header is the bare title, unchanged.
            if !showHeader {
                // B2 (audit, Dec 14, 2026): in the editor the
                // sheet title already names the section — no
                // duplicate header; the info access stays as a
                // muted line (info icon before the words).
                if let infoMessage {
                    InfoFirstLabel(glyphSize: 17,
                                   action: { showInfo.wrappedValue = true },
                                   accessibilityLabel: "About \(title.lowercased())") {
                        Text(infoMessage)
                            .font(.system(size: 14))
                            .foregroundStyle(DesignTokens.muted)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                }
            } else if infoMessage != nil {
                InfoFirstLabel(glyphSize: 17,
                               action: { showInfo.wrappedValue = true },
                               accessibilityLabel: "About \(title.lowercased())") {
                    Text(TitleCase.apply(to: title))
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(DesignTokens.ink)
                }
            } else {
                Text(TitleCase.apply(to: title))
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(DesignTokens.ink)
            }
            if items.isEmpty {
                FundsMuted("Nothing added yet.")
            } else {
                ForEach(items) { item in
                    HStack(spacing: 4) {
                        Text(TransactionFormatting.displayMerchant(item.name))
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(DesignTokens.ink)
                            .lineLimit(1)
                        Spacer()
                        Text("\(MoneyFormat.formatCents(item.amountCents))\(item.frequency.shortSuffix)")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(DesignTokens.ink)
                        Button {
                            onRemove(item)
                        } label: {
                            Image(systemName: "trash")
                                .font(.system(size: 15, weight: .semibold))
                                .foregroundStyle(DesignTokens.errorText)
                                .padding(6)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove \(item.name)")
                    }
                }
            }
            // Owner, Nov 26, 2026: the Monthly Total sits ABOVE
            // the button, directly under the rows it summarises —
            // it read as an afterthought below the button. The
            // total first, then the action that adds to it.
            calculatorTotalRow(value: MoneyFormat.formatCents(monthlyTotalCents))
            // Owner, Nov 25, 2026: one blue full-width button, the
            // same treatment as Add Recurring Expense — the inline
            // form is gone; tapping opens it in a sheet.
            Button {
                showIncomeSheet = true
            } label: {
                Label("Add Income", systemImage: "plus.circle")
            }
            .buttonStyle(PrimaryButtonStyle())
            .accessibilityLabel("Add income")
        }
        .alert(TitleCase.apply(to: title), isPresented: showInfo) {
            Button("OK") {}
        } message: {
            if let infoMessage {
                Text(infoMessage)
            }
        }
        .sheet(isPresented: $showIncomeSheet) {
            // The same add form as before — Name, $ amount,
            // frequency, Add — only the presentation changed
            // (inline → sheet). Validation errors show here,
            // where the form is; a successful add closes the
            // sheet (see addIncomeItem).
            VStack(alignment: .leading, spacing: 16) {
                SheetHeader(title: TitleCase.apply(to: draftTitle), onClose: { showIncomeSheet = false })
                FundsTextField("Name", text: draftName)
                    .autocorrectionDisabled()
                HStack(spacing: 8) {
                    DollarTextField(text: draftAmount, placeholder: "0.00", maxWidth: .infinity, minHeight: 48)
                    Picker("How Often", selection: draftFrequency) {
                        ForEach(CalculatorFrequency.allCases, id: \.self) { frequency in
                            Text(frequency.displayName).tag(frequency)
                        }
                    }
                    .pickerStyle(.menu)
                    // B6 (audit, Dec 14, 2026): field, picker,
                    // and button all 48pt tall on this row.
                    .frame(minHeight: 48)
                    FundsSmallPrimaryButton("Add", minHeight: 48) { onAdd() }
                }
                if let error {
                    FundsErrorBox(error)
                }
            }
            .padding(.horizontal, 20)
            .padding(.top, 16)
            .padding(.bottom, 20)
            .popupSheetWidth()
            // Build 164 audit: short form sizes to content.
            .presentationSizing(.fitted)
            .presentationDragIndicator(.visible)
            .presentationBackground(DesignTokens.surface)
        }
    }

    /// The Tzedaka % presets (owner, Nov 25, 2026): the % row
    /// above the $ field — 5% / 10% / 20% / Custom, the same
    /// SquarishPicker treatment as the debt rule.
    private enum CharityPercentPreset: String, CaseIterable {
        case five, ten, twenty, custom

        var displayName: String {
            switch self {
            case .five: return "5%"
            case .ten: return "10%"
            case .twenty: return "20%"
            case .custom: return "Custom"
            }
        }

        /// The preset's percent, nil for Custom.
        var percent: Double? {
            switch self {
            case .five: return 5
            case .ten: return 10
            case .twenty: return 20
            case .custom: return nil
            }
        }
    }

    /// The $ amount, in cents, for a % of monthly income — the
    /// same math the old "Set to 10% of Income" button used
    /// (monthlyIncomeCents * pct / 100, rounded to the cent).
    private func charityCents(forPercent pct: Double) -> Int {
        Int((Double(monthlyIncomeCents) * pct / 100.0).rounded())
    }

    /// The $ field text for a % of monthly income.
    private func charityAmountText(forPercent pct: Double) -> String {
        String(format: "%.2f", Double(charityCents(forPercent: pct)) / 100.0)
    }

    /// The % the $ field's amount represents of monthly income,
    /// one decimal place (owner, Nov 26, 2026 — typing a $ shows
    /// the % it corresponds to; e.g. $800 of $7,800 is 10.3%).
    /// Empty when there is no income or no $ to reflect.
    private func derivedCharityPercentText() -> String {
        guard monthlyIncomeCents > 0,
              let cents = MoneyFormat.parseDollarsStrict(charityText),
              cents > 0 else { return "" }
        return String(format: "%.1f", Double(cents) / Double(monthlyIncomeCents) * 100.0)
    }

    /// The % row's highlight, DERIVED from the $ field (owner,
    /// Nov 26, 2026): when the $ equals exactly 5%, 10% or 20%
    /// of monthly income (integer-cents compare) that preset is
    /// highlighted, not Custom; anything else is Custom. Never
    /// stored, so it can never go stale when the income changes.
    /// Owner, Nov 26, 2026 (Custom fix): when the Custom field is
    /// open — the user tapped Custom — the selection is Custom
    /// even when the $ happens to equal a preset. Without this,
    /// tapping Custom while the $ was exactly 20% left 20%
    /// highlighted and Custom untappable (the tap set the field
    /// open but the derived selection still returned .twenty).
    /// The raw derivation without this override is
    /// `derivedCharityPercentSelection`, used by the $ onChange
    /// so typing a preset $ still closes the field.
    private var charityPercentSelection: CharityPercentPreset {
        if showingCustomCharityPercent { return .custom }
        return derivedCharityPercentSelection
    }

    /// The preset the $ equals, ignoring whether the Custom field
    /// is open. Used by the $ onChange: typing a preset $ closes
    /// the Custom field even while it is open.
    private var derivedCharityPercentSelection: CharityPercentPreset {
        guard monthlyIncomeCents > 0,
              let cents = MoneyFormat.parseDollarsStrict(charityText) else { return .custom }
        if cents == charityCents(forPercent: 5) { return .five }
        if cents == charityCents(forPercent: 10) { return .ten }
        if cents == charityCents(forPercent: 20) { return .twenty }
        return .custom
    }

    /// The picker's binding: tapping a preset fills the $ and
    /// hides the Custom field; tapping Custom reveals the field
    /// showing the % the current $ represents.
    private var charityPercentBinding: Binding<CharityPercentPreset> {
        Binding(
            get: { self.charityPercentSelection },
            set: { preset in
                if let pct = preset.percent {
                    self.showingCustomCharityPercent = false
                    self.charityText = self.charityAmountText(forPercent: pct)
                } else {
                    self.customCharityPercentText = self.derivedCharityPercentText()
                    self.showingCustomCharityPercent = true
                }
            }
        )
    }

    /// The Custom % field's text: while the user types, the text
    /// is theirs; otherwise it is the % the $ represents (see
    /// derivedCharityPercentText), so typing a $ always shows the
    /// % it corresponds to. Typing a % fills the $ from it.
    private var customCharityPercentBinding: Binding<String> {
        Binding(
            get: {
                self.isCustomCharityPercentFocused
                    ? self.customCharityPercentText
                    : self.derivedCharityPercentText()
            },
            set: { newValue in
                self.customCharityPercentText = newValue
                if let pct = Double(newValue), pct >= 0, pct <= 100 {
                    self.charityText = self.charityAmountText(forPercent: pct)
                }
            }
        )
    }

    private func charitySection(showHeader: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if showHeader {
                Text("Expected \(charityName)")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(DesignTokens.ink)
            }
            // Owner, Nov 25, 2026: the % row ABOVE the $ field —
            // 5% / 10% / 20% / Custom, the same SquarishPicker
            // treatment as the debt rule. It replaces the "Set to 10%
            // of Income" button (build 78). Picking a % fills the
            // $ from it; typing a $ highlights the % it is — or
            // Custom, with the % shown in the field below.
            SquarishPicker(
                CharityPercentPreset.allCases.map { ($0, $0.displayName) },
                selection: charityPercentBinding
            )
            DollarTextField(text: $charityText, placeholder: "0.00", maxWidth: .infinity, minHeight: 48)
            // The Custom % field (owner, Nov 25, 2026 — the same
            // "%" prefix + decimal-pad field Spending Style's Custom
            // reveals): visible when Custom is the row's choice,
            // when the user tapped Custom, or while it is focused
            // (so typing exactly "10" does not hide it under the
            // user mid-typing). The text is the % the $ represents
            // unless the user is typing (see the binding).
            if showingCustomCharityPercent || charityPercentSelection == .custom || isCustomCharityPercentFocused {
                HStack(spacing: 2) {
                    Text("%")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(DesignTokens.ink)
                    TextField("", text: customCharityPercentBinding)
                        .foregroundColor(DesignTokens.ink)
                        .keyboardType(.decimalPad)
                        .font(.system(size: 17))
                        .focused($isCustomCharityPercentFocused)
                }
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                .background(DesignTokens.fieldBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(DesignTokens.border, lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            // Build 67 (owner, Nov 23, 2026 — "so many words"):
            // the "Expected charity each month…" explainer is
            // gone — the field + the row already say it.
        }
        .onChange(of: charityText) { _, _ in
            // The $ was typed to a preset value (or a preset was
            // tapped): the Custom field's reason to stay open is
            // gone — unless the user is typing in it. Uses the raw
            // derivation (not the selection, which returns Custom
            // while the field is open) so a preset $ still closes
            // the field even when Custom was just tapped open.
            if !isCustomCharityPercentFocused && derivedCharityPercentSelection != .custom {
                showingCustomCharityPercent = false
            }
        }
        .onChange(of: isCustomCharityPercentFocused) { _, focused in
            // Entering the % field: start from the % the current
            // $ represents, so the user edits that, not stale text.
            if focused { customCharityPercentText = derivedCharityPercentText() }
        }
    }

    /// Set Aside for Extra Spending (owner, Dec 1, 2026 — the
    /// fund is a spending fund, renamed from Savings): how much to
    /// set aside for the fund each week. It comes off the suggested
    /// allowance AFTER the lifestyle holdback, and feeds the fund —
    /// the planned weekly set-aside. Empty is rejected (Dec 3,
    /// 2026 — C-F4: the same rule as the Funds page — empty is
    /// not 0, so clearing the field can never silently wipe a
    /// real set-aside to $0; type 0.00 to set it to zero). It is
    /// a plan that week-close carries out: when the new week
    /// opens, the set-aside is credited to the fund (ledger kind
    /// 'set_aside'), so it is available to tag against that week.
    /// Admin only (Dec 3, 2026 — C-F1): the Funds page hides this
    /// editor from members, and the Calculator does the same —
    /// a member never sees an Apply that would report success
    /// for a write that did not happen.
    private func savingsSection(showHeader: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if showHeader {
                Text("Set Aside for \(fundName)")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(DesignTokens.ink)
            }
            // Owner, Dec 2, 2026 — FIX 5: the field used to
            // silently autosave on every keystroke, with no button
            // and no confirmation. It is a draft until Apply is
            // tapped — the same field + Apply pattern as the Funds
            // page's setAsideEditor. The suggestion and the
            // "$X comes off" line below still read the typed value
            // live; only the server write waits for Apply. The
            // button is never greyed out (standing rule): a tap
            // with no change shows the "already the amount"
            // message in the error box, like the Funds page.
            // Owner, Dec 3, 2026 — set-aside redesign, Model B:
            // the on/off picker, above the field like the Funds
            // page. Off pauses the automatic amount — the amount
            // stays saved, the suggestion stops subtracting it, and
            // manual moves still work. Apply saves amount + mode.
            SquarishPicker(
                [(true, "On"), (false, "Off")],
                selection: $setAsideOnSelection
            )
            HStack(spacing: 10) {
                DollarTextField(text: $weeklySavingsText, placeholder: "0.00", maxWidth: .infinity, minHeight: 48)
                FundsEditorPrimaryButton("Apply") {
                    setAsideSaveTapped()
                }
                .frame(minHeight: 48)
            }
            if setAsideOnSelection, weeklySavingsCents > 0 {
                FundsMuted("\(MoneyFormat.formatCents(weeklySavingsCents)) comes off the suggested allowance each week and goes to \(fundName).")
            } else if !setAsideOnSelection {
                FundsMuted("Off — nothing comes off the suggested allowance. The amount stays saved.")
            }
            // This week's status (owner, Dec 9, 2026 — P1): the
            // same line the Funds page shows — the target and what
            // already moved toward it — so the Calculator no longer
            // hides this week's progress. Display-only; the
            // figures come straight from the view model's week.
            if let line = calculatorSetAsideStatusLine {
                FundsMuted(line)
            }
            // The takes-effect line (owner, Dec 3, 2026 — "Should
            // be indicated when setting it"): only while the
            // pending amount or mode differs from the synced values.
            if let line = calculatorSetAsideTakesEffectLine {
                FundsMuted(line)
            }
            if let setAsideError {
                FundsErrorBox(setAsideError)
            }
        }
    }

    /// This week's set-aside status (owner, Dec 9, 2026 — P1):
    /// the SAME line the Funds page shows, from the shared
    /// `SetAsideStatusLine` helper — the target, what already
    /// moved, and what is left at the close. The saved amount is
    /// the Calculator's own synced value (nil until the refresh
    /// lands — no line until then); the mode falls back to the
    /// view model's while the Calculator's own synced mode is
    /// still unknown.
    private var calculatorSetAsideStatusLine: String? {
        SetAsideStatusLine.line(
            savedCents: lastSetAsideSyncedCents,
            setAsideOn: lastSetAsideSyncedOn ?? viewModel.weeklySetAsideOn,
            week: viewModel.debtWeek
        )
    }

    /// The Calculator's takes-effect line (owner, Dec 3, 2026):
    /// the same next-week rule as the Funds page's editor, against
    /// the Calculator's own synced values. This week's amount is
    /// locked when the week starts; a change applies from next
    /// week, so the line names what this week keeps. The
    /// computation lives in the shared `SetAsideTakesEffectLine`
    /// helper — the Funds page's editor and the Extra Spending
    /// fund card's section render the same line — so this is only
    /// the Calculator's wiring.
    private var calculatorSetAsideTakesEffectLine: String? {
        SetAsideTakesEffectLine.line(
            pendingCents: weeklySavingsCents,
            pendingOn: setAsideOnSelection,
            savedCents: lastSetAsideSyncedCents,
            savedOn: lastSetAsideSyncedOn ?? viewModel.weeklySetAsideOn,
            fundName: fundName
        )
    }

    /// Apply for the Calculator set-aside (owner, Dec 2, 2026 —
    /// FIX 5; Dec 3, 2026 — set-aside redesign, Model B: the mode
    /// rides the same Apply): the Funds page's setAsideSaveTapped,
    /// adapted — empty is rejected, like the Funds page (Dec 3,
    /// 2026 — C-F4: empty is not 0), so only an unparseable or
    /// negative amount is otherwise invalid. The Apply is refused
    /// while the server value is still unknown (Dec 3, 2026 —
    /// C-F3: the Funds-page-style guard — an empty field on a
    /// fresh device must never wipe a real set-aside to $0) — and
    /// the same refusal covers the mode (Dec 5, 2026 — audit S3:
    /// the C-F3 mirror for lastSetAsideSyncedOn — the toggle
    /// defaults ON, so an unknown mode used to save as ON and
    /// could flip the set-aside OFF→ON with no user action). The
    /// "already" guard covers amount AND mode — a tap with no
    /// change in either shows the message — and it compares
    /// against the Calculator's own synced values, which are also
    /// the mode baseline passed to the save (Dec 3, 2026 — C-F2:
    /// single source of truth). A failed server write also lands
    /// in the error box (the view model fires its own error toast
    /// too); a success records the synced cents AND mode and
    /// toasts.
    private func setAsideSaveTapped() {
        let trimmed = weeklySavingsText.trimmingCharacters(in: .whitespacesAndNewlines)
        // Dec 3, 2026 — C-F3: no Apply until the server value is
        // known. Until the refresh lands, lastSetAsideSyncedCents
        // is nil and the "already" guard below would pass, so a
        // fresh-device empty field would write $0 over a real
        // set-aside.
        guard let syncedCents = lastSetAsideSyncedCents else {
            setAsideError = "Still loading the saved amount — try again in a moment."
            return
        }
        // Dec 5, 2026 — audit S3: the C-F3 mirror for the mode.
        // The toggle defaults ON and is only corrected when the
        // mode fetch succeeds, so until the refresh lands the
        // "already" guard below would pass with an unknown mode
        // and Apply could flip the set-aside OFF→ON with no user
        // action (or record a wrong mode as synced on success).
        guard let syncedOn = lastSetAsideSyncedOn else {
            setAsideError = "Still loading the saved mode — try again in a moment."
            return
        }
        let cents: Int
        if trimmed.isEmpty {
            // Dec 3, 2026 — C-F4: empty is not 0, like the Funds
            // page. Clearing the field and tapping Apply must be
            // refused, not a silent wipe.
            setAsideError = "Enter a valid amount (empty is not 0)."
            return
        } else if let parsed = MoneyFormat.parseDollarsStrict(weeklySavingsText), parsed >= 0 {
            cents = parsed
        } else {
            setAsideError = "Enter a valid amount."
            return
        }
        guard syncedCents != cents || syncedOn != setAsideOnSelection else {
            setAsideError = "That is already the amount set aside for \(fundName)."
            return
        }
        setAsideError = nil
        Task {
            if await viewModel.saveWeeklySetAside(cents, modeOn: setAsideOnSelection, knownModeOn: syncedOn) {
                lastSetAsideSyncedCents = cents
                lastSetAsideSyncedOn = setAsideOnSelection
                viewModel.toast = Toast(message: "\(fundName) amount saved.", kind: .success)
            } else {
                setAsideError = "Couldn't save the amount — try again."
            }
        }
    }

    /// The planned weekly Savings (owner, Dec 2, 2026 — FIX 7,
    /// with the Apply amendment): money the user plans to SAVE,
    /// not spend — distinct from the set-aside above, which feeds
    /// the Extra Spending fund for random spending. Planning-only:
    /// no server write, no fund. The field is a draft until Apply;
    /// the suggestion previews live from the typed value. The
    /// helper line above the field (not a "comes off" line, like
    /// the set-aside's) and the missing fund keep the two from
    /// reading as duplicates.
    private func savingsPlanSection(showHeader: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if showHeader {
                Text("Savings")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(DesignTokens.ink)
            }
            FundsMuted("How much you want to put in savings each week.")
            HStack(spacing: 10) {
                DollarTextField(text: $savingsPlanText, placeholder: "0.00", maxWidth: .infinity, minHeight: 48)
                FundsEditorPrimaryButton("Apply") {
                    savingsPlanSaveTapped()
                }
                .frame(minHeight: 48)
            }
            if let savingsPlanError {
                FundsErrorBox(savingsPlanError)
            }
        }
    }

    /// Apply for the planned weekly Savings (owner, Dec 2, 2026 —
    /// FIX 7 amendment): the set-aside's Apply pattern, adapted —
    /// validate (empty means $0, the Calculator's rule), "already
    /// the amount" guard against the last APPLIED value, then write
    /// the stored value to UserDefaults (per-device; never the
    /// server) and toast. A UserDefaults write has no failure path,
    /// so the error box covers the validation and unchanged cases.
    private func savingsPlanSaveTapped() {
        let trimmed = savingsPlanText.trimmingCharacters(in: .whitespacesAndNewlines)
        let cents: Int
        if trimmed.isEmpty {
            cents = 0
        } else if let parsed = MoneyFormat.parseDollarsStrict(savingsPlanText), parsed >= 0 {
            cents = parsed
        } else {
            savingsPlanError = "Enter a valid amount."
            return
        }
        guard lastAppliedSavingsPlanCents != cents else {
            savingsPlanError = "That is already the amount you plan to save each week."
            return
        }
        savingsPlanError = nil
        UserDefaults.standard.set(savingsPlanText, forKey: key("savings-plan"))
        lastAppliedSavingsPlanCents = cents
        viewModel.toast = Toast(message: "Savings amount saved.", kind: .success)
    }

    private func lifestyleSection(showHeader: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if showHeader {
                InfoFirstLabel(glyphSize: 17,
                               action: { showLifestyleInfo = true },
                               accessibilityLabel: "About spending style") {
                    Text("Spending Style")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundStyle(DesignTokens.ink)
                }
            } else {
                // B3 (audit, Dec 14, 2026): the editor has no
                // header, but the info icon stays reachable —
                // before the muted line, like every label.
                InfoFirstLabel(glyphSize: 17,
                               action: { showLifestyleInfo = true },
                               accessibilityLabel: "About spending style") {
                    Text("Some money is kept back for surprises.")
                        .font(.system(size: 14))
                        .foregroundStyle(DesignTokens.muted)
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
            }
            // Dec 9, 2026 (owner — "It should reflect what kind
            // of spender you are"): the stops are spender types
            // with the keep-back % explicit on each — "Careful —
            // keeps 10% back" / "Regular — keeps 5% back" / "Big
            // spender — keeps 0% back" / Custom — so the word and
            // the number agree instead of pointing in opposite
            // directions the way "Min. 10%" / "Max. 0%" did. The
            // full labels are too long for the four-way
            // SquarishPicker — "Big spender" alone would wrap or
            // clip in a quarter of the card on a narrow phone —
            // so the stops are full-width rows in one container,
            // the picker's unified-track treatment turned
            // vertical: one surface, one hairline border, the
            // selected row a pale-blue fill with semibold ink
            // text, exactly as the picker's sliding thumb reads.
            // Each label is one line (lineLimit 1) at 16pt, so
            // nothing wraps or clips on any screen size. Row
            // height + container radius read the shared
            // segmented-bar tokens (owner, Dec 14, 2026), so this
            // vertical selector matches the horizontal bars.
            VStack(spacing: 0) {
                ForEach(LifestyleHoldback.allCases, id: \.self) { stop in
                    let isSelected = lifestyle == stop
                    Button {
                        if stop == .custom,
                           customHoldbackText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            // Prefill with the percent in effect
                            // (Dec 14, 2026) — never an empty
                            // field secretly using Regular 5%.
                            let pct = holdbackPercent
                            customHoldbackText = pct == pct.rounded()
                                ? "\(Int(pct))" : String(format: "%.1f", pct)
                        }
                        lifestyle = stop
                    } label: {
                        Text(stop.displayName)
                            .font(.system(size: 16, weight: isSelected ? .semibold : .medium))
                            .foregroundStyle(isSelected ? DesignTokens.ink : DesignTokens.segmentInactive)
                            .lineLimit(1)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal, 12)
                            .frame(minHeight: DesignTokens.segmentedBarHeight, alignment: .leading)
                            .background(isSelected ? DesignTokens.softFill : Color.clear)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(stop.displayName + (isSelected ? ", selected" : ""))
                    if stop != LifestyleHoldback.allCases.last {
                        Divider()
                    }
                }
            }
            .background(DesignTokens.surface)
            .clipShape(RoundedRectangle(cornerRadius: DesignTokens.segmentedBarTrackRadius))
            .overlay(
                RoundedRectangle(cornerRadius: DesignTokens.segmentedBarTrackRadius)
                    .stroke(DesignTokens.border, lineWidth: 1)
            )
            if lifestyle == .custom {
                HStack(spacing: 2) {
                    Text("%")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(DesignTokens.ink)
                    TextField("", text: $customHoldbackText)
                        .foregroundColor(DesignTokens.ink)
                        .keyboardType(.decimalPad)
                        .font(.system(size: 17))
                }
                .padding(.horizontal, 14)
                .frame(maxWidth: .infinity, minHeight: 52, alignment: .leading)
                .background(DesignTokens.fieldBackground)
                .overlay(
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(DesignTokens.border, lineWidth: 1)
                )
                .clipShape(RoundedRectangle(cornerRadius: 12))
            }
            // Dec 9, 2026 (owner): the dollar effect, live — the
            // holdback's slice of the weekly amount, so the user
            // sees what the % costs in dollars as the stop (or
            // the custom %) changes. It reads from the same
            // holdbackPercent and weeklyBeforeHoldbackCents the
            // suggestion uses, so it can never disagree with it.
            FundsMuted("Keeps back \(MoneyFormat.formatCents(holdbackKeptBackCents))/week")
            // Build 67 (owner, Nov 23, 2026 — "so many words"):
            // the "Holdback in effect…" line is gone — the preset
            // + the field already show the holdback in effect.
            if lifestyle == .custom, customHoldbackText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                FundsMuted("Enter your percent — using Regular 5% until then.")
            }
            if customHoldbackInvalid {
                FundsMuted("That percent didn't work — using Regular 5% instead. Enter a percent between 0 and 100.")
            }
        }
        .alert("Spending Style", isPresented: $showLifestyleInfo) {
            Button("OK") {}
        } message: {
            Text("Some money is kept back for surprises. Careful keeps 10% back, Regular keeps 5%, Big spender keeps nothing, and Custom is your own percent.")
        }
    }

    private var householdSizeSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            // B4 (audit, Dec 14, 2026): the editor title
            // already says Household Size — the stepper reads
            // the count only ("3 people"), never the title again.
            Stepper("\(householdSize) \(householdSize == 1 ? "person" : "people")", value: $householdSize, in: 1...20)
                .font(.system(size: 17, weight: .bold))
                .accessibilityLabel("Household size, \(householdSize) \(householdSize == 1 ? "person" : "people")")
            // Build 67 (owner, Nov 23, 2026 — "so many words"):
            // the "Shown per person…" line is gone — the
            // per-person figure sits right above in the suggestion.
        }
    }

    // MARK: - Add / remove

    /// Validates one add-row (name + amount). Returns the item, or
    /// sets `error` to a plain-language reason and returns nil —
    /// the typed input stays so the user can fix it (the Add
    /// button is never greyed out; a bad tap explains itself).
    private func validatedDraftItem(
        name: String,
        amountText: String,
        frequency: CalculatorFrequency,
        error: inout String?
    ) -> CalculatorItem? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            error = "Enter a name for this item."
            return nil
        }
        guard let cents = MoneyFormat.parseDollarsStrict(amountText), cents > 0 else {
            error = "Enter an amount above $0.00."
            return nil
        }
        error = nil
        return CalculatorItem(name: trimmed, amountCents: cents, frequency: frequency)
    }

    private func addIncomeItem() {
        guard let item = validatedDraftItem(
            name: incomeDraftName,
            amountText: incomeDraftAmount,
            frequency: incomeDraftFrequency,
            error: &incomeError
        ) else { return }
        // Build 69 (owner, Nov 24, 2026 — "Calculator should be
        // per household"): the add writes to the shared household
        // store through the view model (any member may add), so
        // every device reads the same income at once. The draft
        // fields clear only on success — a failed write keeps the
        // typed input so the user can retry.
        Task {
            if await viewModel.addCalculatorIncome(name: item.name, amountCents: item.amountCents, frequency: item.frequency) != nil {
                incomeDraftName = ""
                incomeDraftAmount = ""
                // Owner, Nov 25, 2026: the add form lives in a
                // sheet now — a successful add closes it. A failed
                // write keeps the sheet open with the typed input
                // and the error, so the user can retry.
                showIncomeSheet = false
            }
        }
    }

    private func removeIncomeItem(_ item: CalculatorItem) {
        // Build 69: the remove deletes from the shared household
        // store through the view model (any member may remove).
        Task { await viewModel.removeCalculatorIncome(item) }
    }
}

// MARK: - Event spending funds (owner, Nov 28, 2026 — core)

/// The event-fund form target: create a new fund, or edit an
/// active one (name, amount, or duration — anytime).
enum EventFundFormTarget: Identifiable {
    case create
    case edit(EventFund)

    var id: String {
        switch self {
        case .create: return "create"
        case .edit(let fund): return fund.id.uuidString
        }
    }

    var fund: EventFund? {
        if case .edit(let fund) = self { return fund }
        return nil
    }
}

/// Create / edit an event spending fund: name, a one-time amount,
/// and a duration — lifetime, a number of days, a week, a month,
/// or exact dates on a calendar. The amount is a SEPARATE cap the
/// user puts in — NOT taken from the weekly allowance, and no
/// money moves (budget cap, not a money pot). The recurring
/// funding schedule is NOT built here (core only).
///
/// Save is the primary blue; Cancel is the grey tertiary — two
/// different treatments, never two alike (standing button rule).
/// Both stay tappable; a bad field shows the soft-red error box
/// instead of greying the button out. A failed save keeps the
/// sheet open with the typed input, so the user can retry.
struct EventFundFormSheet: View {
    let target: EventFundFormTarget
    @ObservedObject public var viewModel: FundsViewModel
    let onClose: () -> Void

    @State private var name: String = ""
    @State private var amountText: String = ""
    @State private var durationType: String = "lifetime"
    @State private var durationDays: Int = 14
    @State private var startsOn: Date = Date()
    @State private var endsOn: Date = Date()
    @State private var fieldError: String?
    /// Which field holds the keyboard (owner, Nov 30, 2026 —
    /// whole-app audit): the amount field is a decimal pad with
    /// no return key, so the keyboard toolbar's Done button is
    /// the way out. One Bool covers every field in this form —
    /// Done resigns whichever holds it.
    @FocusState private var keyboardFocused: Bool

    private var amountCents: Int? { MoneyFormat.parseDollarsStrict(amountText) }
    private var isEdit: Bool { target.fund != nil }

    private static let isoFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = TimeZone(identifier: "America/New_York")
        formatter.locale = Locale(identifier: "en_US_POSIX")
        return formatter
    }()

    private static func date(from iso: String) -> Date? { isoFormatter.date(from: iso) }
    private static func isoString(from date: Date) -> String { isoFormatter.string(from: date) }

    private var durationOptions: [(value: String, label: String)] {
        [
            ("lifetime", "Lifetime"),
            ("days", "Days"),
            ("week", "Week"),
            ("month", "Month"),
            ("dates", "Dates"),
        ]
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SheetHeader(title: isEdit ? "Edit Spending Fund" : "New Spending Fund", onClose: onClose)
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel("Name", required: true)
                        FundsTextField("Anniversary", text: $name, focus: $keyboardFocused)
                    }
                    FundsMoneyField("Amount", text: $amountText, focus: $keyboardFocused)
                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel("Duration", required: true)
                        // Owner, Dec 14, 2026: the shared
                        // SquarishPicker, not the system segmented
                        // control — every segmented bar in the app
                        // is the same height/treatment now.
                        SquarishPicker(
                            durationOptions.map { ($0.value, $0.label) },
                            selection: $durationType
                        )
                    }
                    if durationType == "days" {
                        Stepper("Number of days: \(durationDays)", value: $durationDays, in: 1...365)
                            .font(.system(size: 15))
                            .foregroundStyle(DesignTokens.ink)
                    }
                    if durationType == "dates" {
                        DatePicker("Starts", selection: $startsOn, displayedComponents: .date)
                            .font(.system(size: 15))
                        DatePicker("Ends", selection: $endsOn, in: startsOn..., displayedComponents: .date)
                            .font(.system(size: 15))
                    }
                    Text("Purchases on this fund count against it — not against weekly spending, and not against charity. Unspent allowance disappears when the fund ends.")
                        .font(.system(size: 13))
                        .foregroundStyle(DesignTokens.muted)
                    if let fieldError {
                        FundsErrorBox(fieldError)
                    }
                }
            }
            // Owner, Nov 30, 2026 (whole-app audit — the Filters
            // pattern): Create / Save Changes + Cancel are pinned
            // below the scrolling fields via safeAreaInset, so
            // they can never sit behind the keyboard — they used
            // to sit at the bottom of this ScrollView, past the
            // fields.
            .safeAreaInset(edge: .bottom) {
                VStack(alignment: .leading, spacing: 12) {
                    Divider()
                    // Owner, Nov 30, 2026 (item 8b): just "Create"
                    // — the title already says "New Spending Fund",
                    // so the button must not repeat it (standing
                    // rule: never repeat a word the heading already
                    // says). "Save Changes" on edit is unchanged.
                    FundsPrimaryButton(isEdit ? "Save Changes" : "Create") {
                        save()
                    }
                    FundsTertiaryButton("Cancel") { onClose() }
                }
                .background(DesignTokens.surface)
            }
            // Dragging the form dismisses the keyboard too — the
            // decimal pad has no return key, so Done + drag are
            // the two ways out (owner, Nov 13, 2026 — the Filters
            // rule).
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                // Keyboard Done (owner, Nov 13, 2026): the decimal
                // pad has no return key and no other way to dismiss
                // it — this button resigns whichever field holds it.
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { keyboardFocused = false }
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(DesignTokens.primary)
                }
            }
        }
        .padding()
        .popupSheetWidth()
        .presentationBackground(DesignTokens.surface)
        .presentationDragIndicator(.visible)
        .onAppear {
            if let fund = target.fund {
                name = fund.name
                amountText = String(format: "%.2f", Double(fund.amountCents) / 100.0)
                durationType = fund.durationType
                durationDays = fund.durationDays ?? 14
                startsOn = Self.date(from: fund.startsOn) ?? Date()
                endsOn = Self.date(from: fund.endsOn ?? fund.startsOn) ?? Date()
            }
        }
    }

    private func save() {
        let trimmedName = name.trimmingCharacters(in: .whitespaces)
        guard !trimmedName.isEmpty else {
            fieldError = "Give the fund a name."
            return
        }
        guard let cents = amountCents, cents > 0 else {
            fieldError = "Enter an amount more than $0.00."
            return
        }
        let starts = Self.isoString(from: startsOn)
        let ends: String?
        let days: Int?
        switch durationType {
        case "days":
            days = durationDays
            ends = nil
        case "dates":
            days = nil
            ends = Self.isoString(from: endsOn)
            guard ends! >= starts else {
                fieldError = "The end date must be on or after the start date."
                return
            }
        default:
            days = nil
            ends = nil
        }
        fieldError = nil
        Task {
            if let fund = target.fund {
                if await viewModel.updateEventFund(
                    fund, name: trimmedName, amountCents: cents, durationType: durationType,
                    durationDays: days, startsOn: starts, endsOn: ends
                ) {
                    onClose()
                }
            } else {
                if await viewModel.createEventFund(
                    name: trimmedName, amountCents: cents, durationType: durationType,
                    durationDays: days, startsOn: starts, endsOn: ends
                ) != nil {
                    onClose()
                }
            }
        }
    }
}
