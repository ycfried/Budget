import SwiftUI
import OnBudgetKit

/// Add popup (CLONE_SPEC §8): the Transactions header's + button
/// opens an options popup. Admin sees Purchase (solid blue) /
/// Donation (grey fill) / Record Income (ink outline) — three
/// clearly distinct treatments, no two sharing a colour or looking
/// similar (standing button rule, strengthened Nov 23, 2026);
/// members see Purchase only. Admin also sees Upload below a
/// divider (Dec 3, 2026 — §2.5, the CSV import screen was
/// unreachable): a plain navigation row, not a fourth button —
/// the three button treatments are taken, and any fourth filled
/// or outlined treatment would sit too close to one of them.
/// Choosing an option opens that form; Back returns to the options
/// and keeps the draft; Cancel clears the draft AND closes. A
/// successful submit returns to the list. Popup scroll = popup only
/// (native sheets scroll internally).
///
/// Build 65 (owner, Nov 23, 2026 — item 8): Record Income moved
/// here from the Tzedaka card — recording income is an income
/// action, not a charity action. It presents the same
/// CharityIncomeForm (same fields, validation and
/// `record_charity_income` RPC), driven by a FundsViewModel built
/// from this view model's client + household — the Funds tab's
/// view model is not reachable from this sheet, and the sheet's
/// call site (TransactionsView) passes only a
/// TransactionsViewModel, so the funds view model is built here.
///
/// NOTE: the web options list also has Upload (CSV import, §8.3).
/// Dec 3, 2026 — §2.5: the CSV screen now lands here too (the
/// `.upload` step below); the row is admin-only, like the
/// import itself.
public struct AddTransactionView: View {
    enum Step {
        case options
        case purchase
        case donation
        case income
        case upload
    }

    @Bindable var viewModel: TransactionsViewModel
    let onDismiss: () -> Void
    /// The shared app state (Nov 26, 2026 — the tour walks
    /// THROUGH the Add cover): the in-cover overlay below and
    /// the option anchors read `appState.tour` from it. Nil
    /// keeps the old behaviour when the cover is opened from
    /// anywhere that does not pass it (today only
    /// TransactionsView presents this cover, and it passes it).
    let appState: AppViewModel?

    @State private var step: Step = .options
    /// Audit (Dec 1, 2026 — draft loss on Back): the purchase /
    /// donation field state lives HERE, not in the forms — the
    /// `switch step` below destroys a form (and its @State) the
    /// moment the user goes Back to the options, so a half-typed
    /// purchase was lost even though the header promises Back
    /// "keeps the draft". The forms take these as bindings, so
    /// Back keeps every typed field and closing the cover (which
    /// destroys this view) still clears the draft. The income
    /// step is the Funds-owned CharityIncomeForm, which keeps its
    /// own state — it has the same loss, and belongs to that form's
    /// owner to fix.
    @State private var purchaseMerchant: String = ""
    @State private var purchaseAmountText: String = ""
    @State private var purchaseDate: Date = Date()
    @State private var purchaseCardSuffix: String? = nil
    @State private var donationOrganization: String = ""
    @State private var donationAmountText: String = ""
    @State private var donationDate: Date = Date()
    @State private var donationCardSuffix: String? = nil
    @State private var donationNote: String = ""
    /// Build 65: the funds view model behind the Record Income
    /// step (see the init — built from this view model's client +
    /// household, so the form saves through the same
    /// FundsViewModel.saveIncome RPC path as on the Funds page).
    /// It is a separate instance from the Funds tab's: it loads
    /// only what the income step needs, and nothing else observes
    /// it — its success toast is forwarded through this view
    /// model's confirmation funnel and its failure alert is shown
    /// by the income step itself.
    @StateObject private var fundsViewModel: FundsViewModel
    /// Dec 3, 2026 — §2.5: the Settings bottom toast behind the
    /// Upload step's CSV screen (its toasts render through this
    /// state's overlay, attached on the upload step — the
    /// app-shell top toast is not wired to the CSV view model).
    @StateObject private var csvToast = ToastState()
    /// The income entry being corrected — always nil from this
    /// sheet (there is no Correct path here); the binding exists
    /// because CharityIncomeForm owns one. Kept as state so the
    /// form's correction machinery stays inert, never half-wired.
    @State private var correctingIncome: CharityIncome? = nil
    /// The funds view model loads its charity settings once, when
    /// the income step first appears (its default-rate preview
    /// must read the household's real rate, not the assumed 10%).
    @State private var didLoadFunds = false

    public init(viewModel: TransactionsViewModel, appState: AppViewModel? = nil, onDismiss: @escaping () -> Void) {
        self.viewModel = viewModel
        self.appState = appState
        self.onDismiss = onDismiss
        let fundsContext = FundsContext(
            client: viewModel.client,
            householdId: viewModel.householdId,
            // The income flow only ever consults `isAdmin`
            // (admin-only form; the charity-history guard in the
            // loads) — owner vs admin is not distinguished here.
            role: viewModel.isAdmin ? .admin : .member,
            // The shell always sets currentUserId (AppShellView
            // guards on it before building this view model). The
            // fallback is never sent by this flow: the income
            // RPCs take the household id only, and the loads never
            // read the user id — it is only used by fund-request /
            // audit paths this sheet never calls.
            userId: viewModel.currentUserId ?? UUID()
        )
        let fundsViewModel = FundsViewModel(context: fundsContext)
        fundsViewModel.fundNames = viewModel.fundNames
        self._fundsViewModel = StateObject(wrappedValue: fundsViewModel)
    }

    /// The charity fund's CURRENT display name (build 43, owner
    /// Nov 17, 2026 — item 16): the income form's heading reads
    /// it, never a hardcoded "Charity" — same helper as
    /// AddDonationForm's below.
    private var charityName: String { FundSectionID.charity.displayName(customNames: viewModel.fundNames) }

    /// Detents per step (owner, Dec 31, 2026). Internal (not
    /// private) so PopupSheetSizingTests can pin them.
    static func detents(step: AddTransactionView.Step, isAdmin: Bool) -> Set<PresentationDetent> {
        switch step {
        case .options: return [.height(isAdmin ? 470 : 200)]
        case .upload: return [.medium, .large]
        case .purchase, .donation, .income: return [.large]
        }
    }

    public var body: some View {
        // No NavigationStack root (owner, Nov 14, 2026): the
        // toolbar "Cancel" truncated to "Ca…", and a NavigationStack
        // reports an unbounded ideal height, so a fitted sheet
        // rendered tall and mostly empty (build 24). A plain VStack
        // root + SheetHeader (X close, centred title) keeps the
        // content at the top of the full-screen popup (build 43,
        // item 17 — the cover is full-screen now, so no detents;
        // the forms are ScrollViews, so they start at the top).
        sheetContent
    }

    private var sheetContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            SheetHeader(
                title: "Add Transaction",
                onClose: { onDismiss() },
                onBack: step == .options ? nil : { step = .options }
            )
            switch step {
            case .options:
                optionsContent
            case .purchase:
                AddPurchaseForm(
                    viewModel: viewModel,
                    merchant: $purchaseMerchant,
                    amountText: $purchaseAmountText,
                    date: $purchaseDate,
                    cardSuffix: $purchaseCardSuffix,
                    onDone: onDismiss
                )
            case .donation:
                AddDonationForm(
                    viewModel: viewModel,
                    organization: $donationOrganization,
                    amountText: $donationAmountText,
                    date: $donationDate,
                    cardSuffix: $donationCardSuffix,
                    note: $donationNote,
                    onDone: onDismiss
                )
            case .income:
                incomeStep
            case .upload:
                uploadStep
            }
        }
        .padding()
        // Top-anchored in its detent (owner, Dec 31, 2026): the
        // CSV step used to float centred in a huge empty cover
        // because this VStack reported only its content height.
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        // Small fitted popup for the chooser, medium/large for
        // CSV (preview can grow), large for the forms. Explicit
        // heights, not .presentationSizing(.fitted): the form
        // steps are ScrollView-rooted and fitted sizing measures
        // a ScrollView's near-zero ideal (Dec 16 strip class).
        .presentationDetents(Self.detents(step: step, isAdmin: viewModel.isAdmin))
        // iPad width (owner, Nov 12, 2026): 600pt in the regular
        // size class, full-width on iPhone — same treatment as the
        // Weekly Budget sheet. The trailing Spacer is gone: it
        // stretched the middle empty against the tall form sheet
        // (most visible on the two-button options screen).
        .popupSheetWidth()
        // The walkthrough inside the Add cover (Nov 26, 2026):
        // the cover's own overlay (the shell overlay sits behind
        // the cover, invisible), gated on the current step
        // belonging to the Add cover. Attached to the root
        // VStack, so the overlay measures the cover itself.
        // Nov 27, 2026 (highlight fix, second attempt): the
        // overlay resolves the step's anchor in its own layout
        // pass (see TourAnchorKey) — no stored frames.
        // Fallback frames (owner, Dec 17, 2026): the Purchase
        // button's highlight must land even if anchorPreference
        // does not deliver inside this cover — same value-based
        // path as the first transaction row.
        .tourFrameCollector(tour: appState?.tour)
        .overlayPreferenceValue(TourAnchorKey.self) { anchors in
            if let appState, appState.tour.isActive, appState.tour.currentStep.sheet == .add {
                // The real transactions view model, not nil: the
                // overlay's Next from the last Add step evaluates
                // the open-row step, and with nil it would read
                // "no transactions" and wrongly skip it when rows
                // exist (see isSkippable).
                TourOverlayView(tour: appState.tour, appState: appState, transactionsViewModel: viewModel, anchors: anchors)
            }
        }
    }

    private var optionsContent: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button {
                step = .purchase
            } label: {
                optionRow(
                    title: "Purchase",
                    subtitle: "Add a transaction by hand"
                )
            }
            .buttonStyle(PrimaryButtonStyle())
            // Walkthrough anchor (Nov 26, 2026): the Purchase
            // option. The options fit without scrolling, so no
            // scroll-to is needed.
            .tourAnchor(.addPurchase, tour: appState?.tour)
            .id(TourAnchor.addPurchase)
            .tourFrame(.addPurchase, tour: appState?.tour)

            if viewModel.isAdmin {
                Button {
                    step = .donation
                } label: {
                    optionRow(
                        title: "Donation",
                        subtitle: "Record a donation by hand"
                    )
                }
                // Walkthrough anchor (Nov 26, 2026): the Donation
                // option — admin-only, so the step is skipped for
                // members (see isSkippable).
                .tourAnchor(.addDonation, tour: appState?.tour)
                .id(TourAnchor.addDonation)
                .tourFrame(.addDonation, tour: appState?.tour)
                // Grey tertiary, not pale (audit SH-P2-2, Nov 12
                // 2026; B3, Nov 23, 2026): the pale middle tier is
                // retired for three-button groups, and pale blue
                // would sit too close to the solid-blue Purchase
                // under the strengthened rule. Grey fill is
                // clearly distinct from solid blue and from the
                // ink outline below.
                .buttonStyle(TertiaryButtonStyle())
                // Build 65 (owner, Nov 23, 2026 — item 8): Record
                // Income moved here from the Tzedaka card. Admin
                // only, like Donation — the form itself is
                // admin-only by construction.
                Button {
                    step = .income
                } label: {
                    optionRow(
                        title: "Record Income",
                        subtitle: "Record money received by hand"
                    )
                }
                // Ink outline (white bg, ink border + text) — the
                // third treatment in this stack. Solid blue
                // (Purchase) and grey fill (Donation) are taken;
                // a brand-blue outline would sit too close to the
                // solid blue, and a pale fill too close to it as
                // well, so the outline is ink — clearly distinct
                // from both under the strengthened button rule.
                .buttonStyle(InkOutlineButtonStyle())
                // Walkthrough anchor (Nov 26, 2026): the Record
                // Income option — admin-only, like Donation.
                .tourAnchor(.addIncome, tour: appState?.tour)
                .id(TourAnchor.addIncome)
                .tourFrame(.addIncome, tour: appState?.tour)

                // Dec 3, 2026 — §2.5 (Blocking): Upload opens the
                // CSV import screen, which existed but had zero
                // callers. Admin-only — the import itself refuses
                // non-admins. A plain navigation row below a
                // divider, NOT a fourth button: the three button
                // treatments above are taken, and any fourth
                // filled or outlined treatment would sit too close
                // to one of them under the strengthened rule.
                Divider()
                Button {
                    step = .upload
                } label: {
                    optionRow(
                        title: "Upload",
                        subtitle: "Import transactions from a CSV file"
                    )
                }
                .buttonStyle(.plain)
                .foregroundStyle(DesignTokens.ink)
                // Same height/padding as the three buttons above
                // (adjacent buttons same size); plain/no-fill is
                // its distinct treatment.
                .padding(.vertical, 13)
                .padding(.horizontal, 18)
                .frame(maxWidth: .infinity, minHeight: DesignTokens.primaryButtonHeight)
            }
        }
    }

    /// Build 65 (owner, Nov 23, 2026 — item 8): Record Income,
    /// moved here from the Tzedaka card. The same CharityIncomeForm
    /// the Funds page uses — same fields, validation and
    /// `record_charity_income` RPC — driven by the funds view model
    /// built in the init. The form is NOT a ScrollView itself, so
    /// this step wraps it in one (the Funds page scrolls it; the
    /// sheet does not). Back returns to the options; the form's
    /// Cancel closes the whole sheet, like Purchase/Donation.
    private var incomeStep: some View {
        ScrollView {
            CharityIncomeForm(
                viewModel: fundsViewModel,
                fundName: charityName,
                correcting: $correctingIncome,
                onClose: onDismiss,
                onSaved: {
                    // The form's save raises the success toast on
                    // the funds view model; forward it through
                    // this view model's confirmation funnel
                    // (app-shell toast when wired, else the local
                    // one) BEFORE dismissing — dismissing first
                    // would drop the observation, and
                    // Purchase/Donation confirm the same way.
                    if let toast = fundsViewModel.toast {
                        viewModel.showConfirmation(toast.message, kind: toast.kind)
                        fundsViewModel.toast = nil
                    }
                    onDismiss()
                }
            )
        }
        .scrollIndicators(.hidden)
        // Owner, Nov 30, 2026 (whole-app audit — the Filters
        // rule): dragging the form dismisses the keyboard too —
        // the amount field is a decimal pad with no return key,
        // so Done + drag are the two ways out.
        .scrollDismissesKeyboard(.interactively)
        // The funds view model's default-rate preview needs the
        // household's real charity settings (not the assumed 10%):
        // load them once, when this step first appears. A failed
        // load leaves the 10% fallback — the save itself still
        // uses the server's default rate. Settings only (Dec 15,
        // 2026): this step used to pay the full Funds refresh
        // (whole history, every card, review queues) for one row.
        .task {
            if !didLoadFunds {
                didLoadFunds = true
                await fundsViewModel.loadCharitySettingsOnly()
            }
        }
        // A failed save raises an alert on the funds view model
        // (same as on the Funds page); show it here, since nothing
        // else observes that view model from this sheet. The typed
        // input stays in the form (F-P1-4).
        .alert(
            fundsViewModel.alertTitle ?? "Could Not Complete",
            isPresented: Binding(
                get: { fundsViewModel.alertMessage != nil },
                set: { if !$0 { fundsViewModel.alertMessage = nil; fundsViewModel.alertTitle = nil } }
            )
        ) {
            Button(TitleCase.apply(to: "Close"), role: .cancel) {}
        } message: {
            Text(fundsViewModel.alertMessage ?? "")
        }
    }

    /// Dec 3, 2026 — §2.5 (Blocking): the CSV import screen,
    /// reachable at last. The Settings context is built from this
    /// sheet's view model (the CSV view model only reads client,
    /// household, admin flag, user id and email; the Settings
    /// callbacks default to no-ops). Its toasts render through the
    /// csvToast overlay attached here — the app-shell top toast is
    /// not wired to the CSV view model. After a successful import
    /// the list reloads and a week recompute is requested, so the
    /// new provisional rows appear without a manual refresh.
    /// Back returns to the options (the sheet header's Back does
    /// this for every step); closing the sheet keeps the import.
    private var uploadStep: some View {
        CSVImportView(
            context: SettingsContext(
                client: viewModel.client,
                householdId: viewModel.householdId,
                isAdmin: viewModel.isAdmin,
                currentUserId: viewModel.currentUserId
            ),
            toast: csvToast,
            onImported: {
                Task {
                    await viewModel.load(force: true)
                    appState?.requestWeekRecompute()
                }
            }
        )
        .toastOverlay(csvToast)
    }

    private func optionRow(title: String, subtitle: String) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.system(size: 16, weight: .bold))
                Text(subtitle)
                    .font(.system(size: 14))
                    .opacity(0.75)
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.system(size: 13, weight: .semibold))
                .opacity(0.6)
        }
    }
}

/// Ink outline option (build 65): white bg, ink #0f172a border +
/// text, same sizing as Primary / Tertiary. The third treatment in
/// the + Add three-option stack — solid blue and grey fill are
/// taken, and a brand-blue outline would sit too close to the solid
/// blue under the strengthened button rule.
private struct InkOutlineButtonStyle: ButtonStyle {
    func makeBody(configuration: ButtonStyle.Configuration) -> some View {
        configuration.label
            .font(.system(size: 15, weight: .semibold))
            .foregroundStyle(DesignTokens.ink)
            .padding(.vertical, 13)
            .padding(.horizontal, 18)
            .frame(maxWidth: .infinity)
            .background(DesignTokens.surface)
            .overlay(
                RoundedRectangle(cornerRadius: 10)
                    .stroke(DesignTokens.ink, lineWidth: 1.5)
            )
            .clipShape(RoundedRectangle(cornerRadius: 10))
            .opacity(configuration.isPressed ? 0.85 : 1)
    }
}

// MARK: - Shared form pieces

private struct FormField<Content: View>: View {
    let label: String
    let required: Bool
    let content: Content

    init(_ label: String, required: Bool = false, @ViewBuilder content: () -> Content) {
        self.label = label
        self.required = required
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            FieldLabel(label, required: required)
            content
        }
    }
}

/// Card / Account dropdown (owner, Nov 15, 2026): replaces the
/// free-text Card Suffix field. Options are the household's
/// connected accounts (institution + ••mask, from the view model),
/// Cash ("0000"), and an "Add last 4…" entry that types 4 digits
/// in context and adds them to the list (persisted per household
/// in the view model). The saved value stays just the 4 digits,
/// as before. `selection` is nil until the user picks — nil reads
/// as `defaultSuffix`, so the first connected account (purchase)
/// or Cash (donation) is used when the picker is never touched.
/// Full-width, so a long institution name never truncates.
private struct CardAccountField: View {
    @Bindable var viewModel: TransactionsViewModel
    @Binding var selection: String?
    let defaultSuffix: String

    private static let addCustomTag = "__add_custom__"
    @State private var showingAddCustom = false
    @State private var customText = ""
    @State private var customError: String?

    private var effectiveSuffix: String { selection ?? defaultSuffix }

    private var selectionBinding: Binding<String> {
        Binding(
            get: { effectiveSuffix },
            set: { new in
                if new == Self.addCustomTag {
                    customText = ""
                    customError = nil
                    showingAddCustom = true
                } else {
                    selection = new
                }
            }
        )
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Picker("Card / Account", selection: selectionBinding) {
                ForEach(viewModel.cardAccountOptions, id: \.suffix) { option in
                    Text(option.label).tag(option.suffix)
                }
                Text("Add last 4…").tag(Self.addCustomTag)
            }
            .pickerStyle(.menu)
            .tint(DesignTokens.ink)
            .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
            .padding(.horizontal, 14)
            .background(DesignTokens.surface)
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .stroke(DesignTokens.border, lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 12))

            if showingAddCustom {
                VStack(alignment: .leading, spacing: 8) {
                    TextField("Last 4 digits", text: $customText)
                        .foregroundColor(DesignTokens.ink)
                        .keyboardType(.numberPad)
                        .padding(.horizontal, 14)
                        .frame(maxWidth: 220, minHeight: 48, alignment: .leading)
                        .background(DesignTokens.fieldBackground)
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .stroke(DesignTokens.border, lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .onChange(of: customText) { _, new in
                            let digits = new.filter(\.isNumber)
                            customText = String(digits.prefix(4))
                        }
                    if let customError {
                        SoftErrorBox(customError)
                    }
                    HStack(spacing: 12) {
                        Button("Add") {
                            let digits = customText.filter(\.isNumber)
                            guard digits.count == 4 else {
                                customError = "Enter exactly 4 digits."
                                return
                            }
                            viewModel.addCustomCardSuffix(digits)
                            selection = digits
                            showingAddCustom = false
                        }
                        .buttonStyle(SmallPrimaryButtonStyle())
                        Button("Cancel") { showingAddCustom = false }
                            .buttonStyle(SmallTertiaryButtonStyle())
                    }
                }
            }
        }
    }
}

// MARK: - Purchase — Add a Transaction by Hand (§8.1)

/// Heading "Add a Transaction by Hand". Note: "Counts as pending
/// until the bank confirms it."
/// Fields: Merchant (max 80, required), Amount (required),
/// Date (required), Card / Account (connected account, Cash, or an
/// added last 4; required — defaults to the first connected
/// account).
/// Buttons: Add Transaction (primary) + Cancel (tertiary).
/// Footnote: "Never enter a full card number."
/// Validation, in order, each naming the field: amount must be a
/// positive number ("Amount: enter a positive amount."); suffix
/// exactly 4 digits ("Card Suffix: enter exactly 4 digits. Never
/// enter a full card number."); merchant required; date required;
/// date must be ≥ 2026-11-01 ("Date: transactions start Nov 1, 2026.
/// Pick a date on or after Nov 1, 2026."); date must not be in the
/// future (native-only guard, T-P2-13 — the web spec has none).
/// Duplicate warning: "Possible Duplicate" — "A transaction already
/// exists for MERCHANT $X on DATE. Add it again anyway?", Confirm
/// "Add Anyway".
/// Purchases-only: no refund option here (owner decision Nov 3).
public struct AddPurchaseForm: View {
    @Bindable var viewModel: TransactionsViewModel
    let onDone: () -> Void

    /// Draft fields — bindings to the parent's state (audit,
    /// Dec 1, 2026: Back to the options must keep the draft, so
    /// these live in AddTransactionView, not here).
    @Binding var merchant: String
    @Binding var amountText: String
    @Binding var date: Date
    /// Nil until the user picks — nil reads as the first connected
    /// account (`viewModel.defaultCardSuffix`).
    @Binding var cardSuffix: String?
    @State private var errorMessage: String?
    @State private var showingDuplicateConfirm: Bool = false
    @State private var duplicateLabel: String = ""
    /// Which field holds the keyboard (owner, Nov 30, 2026 —
    /// whole-app audit): the amount field is a decimal pad with
    /// no return key, so the keyboard toolbar's Done button is
    /// the way out. One Bool covers every field in this form —
    /// Done resigns whichever holds it.
    @FocusState private var keyboardFocused: Bool

    public init(
        viewModel: TransactionsViewModel,
        merchant: Binding<String>,
        amountText: Binding<String>,
        date: Binding<Date>,
        cardSuffix: Binding<String?>,
        onDone: @escaping () -> Void
    ) {
        self.viewModel = viewModel
        self._merchant = merchant
        self._amountText = amountText
        self._date = date
        self._cardSuffix = cardSuffix
        self.onDone = onDone
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Add a Transaction by Hand")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(DesignTokens.ink)
                Text("Counts as pending until the bank confirms it.")
                    .font(.system(size: 14))
                    .foregroundStyle(DesignTokens.muted)

                FormField("Merchant", required: true) {
                    TextField("Merchant", text: $merchant)
                        .foregroundColor(DesignTokens.ink)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 48, alignment: .leading)
                        .background(DesignTokens.fieldBackground)
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .stroke(DesignTokens.border, lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .textInputAutocapitalization(.words)
                        .focused($keyboardFocused)
                }
                .onChange(of: merchant) { _, new in
                    if new.count > 80 { merchant = String(new.prefix(80)) }
                }

                FormField("Amount", required: true) {
                    DollarTextField(text: $amountText, minHeight: 48, focus: $keyboardFocused)
                }

                FormField("Date") {
                    DateField(date: $date)
                    .frame(minHeight: 48)
                }

                FormField("Card / Account") {
                    CardAccountField(
                        viewModel: viewModel,
                        selection: $cardSuffix,
                        defaultSuffix: viewModel.defaultCardSuffix
                    )
                }

                if let errorMessage {
                    SoftErrorBox(errorMessage)
                }

                Text("Never enter a full card number.")
                    .font(.system(size: 13))
                    .foregroundStyle(DesignTokens.muted)
            }
        }
        .scrollIndicators(.hidden)
        // Owner, Nov 30, 2026 (whole-app audit — the Filters
        // pattern): the Save button is pinned below the scrolling
        // fields via safeAreaInset, so it can never sit behind
        // the keyboard — it used to sit at the bottom of this
        // ScrollView, past the fields. The footnote stays in the
        // scroll content above it.
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                Divider()
                // Build 70, item 5 (owner, Nov 24, 2026): the
                // Cancel button is gone — the SheetHeader X +
                // swipe-right dismiss without saving, so Cancel
                // was a third redundant way out.
                Button("Add Transaction") { save() }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(viewModel.isSaving)
            }
            .background(DesignTokens.surface)
        }
        // Dragging the form dismisses the keyboard too — the
        // decimal pad has no return key, so Done + drag are the
        // two ways out (owner, Nov 13, 2026 — the Filters rule).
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
        // No toolbar Back here (owner, Nov 14, 2026): the sheet
        // has no NavigationStack any more — the back chevron lives
        // in the SheetHeader above this form.
        .alert("Possible Duplicate", isPresented: $showingDuplicateConfirm) {
            Button("Add Anyway") {
                Task { await save(force: true) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("A transaction already exists for \(duplicateLabel). Add it again anyway?")
        }
    }

    private var dateString: String {
        TransactionFormatting.string(from: date)
    }

    private func clearAndClose() {
        merchant = ""
        amountText = ""
        cardSuffix = nil
        errorMessage = nil
        onDone()
    }

    /// Validation in the web's order (live.js:2724-2743).
    private func validated() -> (merchant: String, amountCents: Int, date: String, suffix: String)? {
        guard let cents = TransactionFormatting.parseDollarsStrict(amountText), cents > 0 else {
            errorMessage = "Amount: enter a positive amount."
            return nil
        }
        // The dropdown only ever yields a 4-digit suffix, so this
        // guard is defense-in-depth; it never fires from the picker.
        let suffix = cardSuffix ?? viewModel.defaultCardSuffix
        guard suffix.count == 4, suffix.allSatisfy(\.isNumber) else {
            errorMessage = "Card / Account: enter exactly 4 digits. Never enter a full card number."
            return nil
        }
        let trimmedMerchant = merchant.trimmingCharacters(in: .whitespaces)
        guard !trimmedMerchant.isEmpty else {
            errorMessage = "Merchant: enter a merchant."
            return nil
        }
        let dateStr = dateString
        guard dateStr >= TransactionFormatting.dataFloorDate else {
            errorMessage = "Date: transactions start Nov 1, 2026. Pick a date on or after Nov 1, 2026."
            return nil
        }
        // T-P2-13: no future dates on hand-entered rows (a deliberate
        // native divergence — the web spec has no upper-bound check).
        guard dateStr <= TransactionFormatting.nyTodayString() else {
            errorMessage = "Date can't be in the future."
            return nil
        }
        return (trimmedMerchant, cents, dateStr, suffix)
    }

    private func save(force: Bool = false) {
        guard let values = validated() else { return }
        errorMessage = nil
        Task {
            let outcome = await viewModel.savePurchase(
                merchant: values.merchant,
                amountCents: values.amountCents,
                date: values.date,
                cardSuffix: values.suffix,
                force: force
            )
            switch outcome {
            case .saved:
                clearAndClose()
            case .possibleDuplicate:
                duplicateLabel = "\(TransactionFormatting.displayMerchant(values.merchant)) \(TransactionFormatting.formatCents(values.amountCents)) on \(TransactionFormatting.fmtLong(values.date))"
                showingDuplicateConfirm = true
            case .failed(let error):
                errorMessage = error.displayMessage
            }
        }
    }
}

// MARK: - Donation — Give to Charity (§8.2)

/// Heading "Give to Charity". Note: "Counts as given at once, never
/// as weekly spending. Admin only." Admin-only (server-enforced).
/// Fields: Organization (max 80, required), Amount, Date,
/// Card / Account (connected account, Cash, or an added last 4 —
/// defaults to Cash), Note (max 120). Submit: Record Donation.
/// Validation: positive amount; organization required; date required;
/// date ≥ 2026-11-01 ("Date: donations before November 2026 are outside
/// the charity period."); date must not be in the future (native-only
/// guard, T-P2-13 — the web spec has none); suffix if present exactly
/// 4 digits.
/// Duplicate warning mirrors the manual form ("Record this donation anyway?").
/// Missing-RPC error → "Charity isn't live yet — the database step
/// still needs approval."; admin-only refusal → "Only the admin can
/// record charity donations."
public struct AddDonationForm: View {
    @Bindable var viewModel: TransactionsViewModel
    let onDone: () -> Void

    /// Draft fields — bindings to the parent's state (audit,
    /// Dec 1, 2026: Back to the options must keep the draft, so
    /// these live in AddTransactionView, not here).
    @Binding var organization: String
    @Binding var amountText: String
    @Binding var date: Date
    /// Nil until the user picks — nil reads as Cash ("0000").
    @Binding var cardSuffix: String?
    @Binding var note: String
    @State private var errorMessage: String?
    @State private var showingDuplicateConfirm: Bool = false
    @State private var duplicateLabel: String = ""
    /// Which field holds the keyboard (owner, Nov 30, 2026 —
    /// whole-app audit): the amount field is a decimal pad with
    /// no return key, so the keyboard toolbar's Done button is
    /// the way out. One Bool covers every field in this form —
    /// Done resigns whichever holds it.
    @FocusState private var keyboardFocused: Bool

    public init(
        viewModel: TransactionsViewModel,
        organization: Binding<String>,
        amountText: Binding<String>,
        date: Binding<Date>,
        cardSuffix: Binding<String?>,
        note: Binding<String>,
        onDone: @escaping () -> Void
    ) {
        self.viewModel = viewModel
        self._organization = organization
        self._amountText = amountText
        self._date = date
        self._cardSuffix = cardSuffix
        self._note = note
        self.onDone = onDone
    }

    /// The charity fund's CURRENT display name (build 43, owner
    /// Nov 17, 2026 — item 16): the heading and the missing-RPC
    /// error read it, never a hardcoded "Charity". The view model
    /// carries the household's fund names (synced by
    /// TransactionsView).
    private var charityName: String { FundSectionID.charity.displayName(customNames: viewModel.fundNames) }

    /// Detents per step (owner, Dec 31, 2026). Internal (not
    /// private) so PopupSheetSizingTests can pin them.
    static func detents(step: AddTransactionView.Step, isAdmin: Bool) -> Set<PresentationDetent> {
        switch step {
        case .options: return [.height(isAdmin ? 470 : 200)]
        case .upload: return [.medium, .large]
        case .purchase, .donation, .income: return [.large]
        }
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("Give to \(charityName)")
                    .font(.system(size: 22, weight: .bold))
                    .foregroundStyle(DesignTokens.ink)
                Text("Counts as given at once, never as weekly spending. Admin only.")
                    .font(.system(size: 14))
                    .foregroundStyle(DesignTokens.muted)

                FormField("Organization", required: true) {
                    TextField("Organization", text: $organization)
                        .foregroundColor(DesignTokens.ink)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 48, alignment: .leading)
                        .background(DesignTokens.fieldBackground)
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .stroke(DesignTokens.border, lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .textInputAutocapitalization(.words)
                        .focused($keyboardFocused)
                }
                .onChange(of: organization) { _, new in
                    if new.count > 80 { organization = String(new.prefix(80)) }
                }

                FormField("Amount", required: true) {
                    DollarTextField(text: $amountText, minHeight: 48, focus: $keyboardFocused)
                }

                FormField("Date") {
                    DateField(date: $date)
                    .frame(minHeight: 48)
                }

                FormField("Card / Account") {
                    CardAccountField(
                        viewModel: viewModel,
                        selection: $cardSuffix,
                        defaultSuffix: "0000"
                    )
                }

                FormField("Note") {
                    TextField("Note", text: $note, axis: .vertical)
                        .foregroundColor(DesignTokens.ink)
                        .padding(.horizontal, 14)
                        .frame(minHeight: 48, alignment: .leading)
                        .background(DesignTokens.fieldBackground)
                        .overlay(
                            RoundedRectangle(cornerRadius: 12)
                                .stroke(DesignTokens.border, lineWidth: 1)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                        .focused($keyboardFocused)
                }
                .onChange(of: note) { _, new in
                    if new.count > 120 { note = String(new.prefix(120)) }
                }

                if let errorMessage {
                    SoftErrorBox(errorMessage)
                }
            }
        }
        .scrollIndicators(.hidden)
        // Owner, Nov 30, 2026 (whole-app audit — the Filters
        // pattern): the Save button is pinned below the scrolling
        // fields via safeAreaInset, so it can never sit behind
        // the keyboard — it used to sit at the bottom of this
        // ScrollView, past the fields.
        .safeAreaInset(edge: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                Divider()
                // Build 70, item 5 (owner, Nov 24, 2026): the
                // Cancel button is gone — the SheetHeader X +
                // swipe-right dismiss without saving, so Cancel
                // was a third redundant way out.
                Button("Record Donation") { save() }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(viewModel.isSaving)
            }
            .background(DesignTokens.surface)
        }
        // Dragging the form dismisses the keyboard too — the
        // decimal pad has no return key, so Done + drag are the
        // two ways out (owner, Nov 13, 2026 — the Filters rule).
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
        // No toolbar Back here (owner, Nov 14, 2026): the sheet
        // has no NavigationStack any more — the back chevron lives
        // in the SheetHeader above this form.
        .alert("Possible Duplicate", isPresented: $showingDuplicateConfirm) {
            Button("Record Anyway") {
                Task { await save(force: true) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("A donation already exists for \(duplicateLabel). Record this donation anyway?")
        }
    }

    private var dateString: String {
        TransactionFormatting.string(from: date)
    }

    private func clearAndClose() {
        organization = ""
        amountText = ""
        cardSuffix = nil
        note = ""
        errorMessage = nil
        onDone()
    }

    private func validated() -> (organization: String, amountCents: Int, date: String, suffix: String, note: String)? {
        guard let cents = TransactionFormatting.parseDollarsStrict(amountText), cents > 0 else {
            errorMessage = "Amount: enter a positive amount."
            return nil
        }
        let trimmedOrg = organization.trimmingCharacters(in: .whitespaces)
        guard !trimmedOrg.isEmpty else {
            errorMessage = "Organization: enter an organization."
            return nil
        }
        let dateStr = dateString
        guard dateStr >= TransactionFormatting.dataFloorDate else {
            errorMessage = "Date: donations before November 2026 are outside the charity period."
            return nil
        }
        // T-P2-13: no future dates on hand-entered rows (a deliberate
        // native divergence — the web spec has no upper-bound check).
        guard dateStr <= TransactionFormatting.nyTodayString() else {
            errorMessage = "Date can't be in the future."
            return nil
        }
        // The dropdown only ever yields a 4-digit suffix ("0000"
        // for Cash), so this guard is defense-in-depth.
        let suffix = cardSuffix ?? "0000"
        if !(suffix.count == 4 && suffix.allSatisfy(\.isNumber)) {
            errorMessage = "Card / Account: enter exactly 4 digits. Never enter a full card number."
            return nil
        }
        return (trimmedOrg, cents, dateStr, suffix, note.trimmingCharacters(in: .whitespaces))
    }

    private func save(force: Bool = false) {
        guard let values = validated() else { return }
        errorMessage = nil
        Task {
            let outcome = await viewModel.saveDonation(
                organization: values.organization,
                amountCents: values.amountCents,
                date: values.date,
                cardSuffix: values.suffix,
                note: values.note,
                force: force
            )
            switch outcome {
            case .saved:
                clearAndClose()
            case .possibleDuplicate:
                duplicateLabel = "\(TransactionFormatting.displayMerchant(values.organization)) \(TransactionFormatting.formatCents(values.amountCents)) on \(TransactionFormatting.fmtLong(values.date))"
                showingDuplicateConfirm = true
            case .failed(let error):
                errorMessage = donationErrorMessage(error)
            }
        }
    }

    /// Missing-RPC and admin-only refusals get the web's exact
    /// wording (live.js:4300-4310); other refusals go through
    /// `displayMessage` (specific refusals keep their text; raw
    /// server text becomes a generic line).
    private func donationErrorMessage(_ error: OnBudgetError) -> String {
        if case .notFound = error {
            return "\(charityName) isn't live yet — the database step still needs approval."
        }
        if case .adminOnly = error {
            return "Only the admin can record charity donations."
        }
        return error.displayMessage
    }
}
