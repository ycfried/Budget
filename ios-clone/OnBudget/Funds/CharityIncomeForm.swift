import SwiftUI
import OnBudgetKit

// MARK: - Charity Income & Rate (admin only — spec §9.3)
//
// "Admin only. Nothing is pulled in automatically."
// Charity is 10% on money actually received + manually entered amounts,
// from November 2026; no pre-November entries. Transfers, refunds,
// reimbursements, loans, and Extra Fund top-ups must NOT auto-accrue —
// this form records income by hand only; it never offers a transaction
// as charity income.
//
// Default rate: changeable, future-only unless correcting an old income.
// Per-single-transaction override REPLACES the default (never stacks).
// All changes are audited server-side.

public struct CharityIncomeForm: View {
    @ObservedObject public var viewModel: FundsViewModel
    /// When non-nil the form corrects this entry instead of adding one.
    /// Owned by the parent (FundsView) so the Correct button in Fund
    /// Activity can open this form prefilled.
    @Binding public var correcting: CharityIncome?
    /// The charity fund's CURRENT display name (build 43, owner Nov
    /// 17, 2026 — item 16): the heading, the rate hint and the
    /// date error read it, never a hardcoded "Charity".
    public let fundName: String
    /// Closes the form back to the Funds list (owned by FundsView).
    public var onClose: () -> Void = {}
    /// Build 65 (owner, Nov 23, 2026 — item 8): called after a
    /// successful save, so a presenter that shows this form as a
    /// step (the + Add sheet) can close itself. Nil by default —
    /// the Funds page keeps its existing behaviour (the form stays
    /// open, cleared, beside the success toast).
    public var onSaved: (() -> Void)? = nil

    @State private var sourceText = ""
    @State private var amountText = ""
    @State private var incomeDate = Date()
    @State private var rateOverrideText = ""
    @State private var note = ""
    @State private var fieldError: String?
    /// Build 46 (owner, Nov 18, 2026 — "even when you go to
    /// correct it.. you can't delete it"): the delete confirm for
    /// the income being corrected — reversing it with no
    /// replacement, beside Cancel.
    @State private var showDeleteConfirm = false
    /// Build 47 (owner, Nov 19, 2026 — page cleanup): the long
    /// explanations live behind ⓘ, not inline — one alert each
    /// for the default-rate note and the correction note.
    @State private var showingRateInfo = false
    @State private var showingCorrectionInfo = false
    /// Build 74 (B17): the delete-confirm paragraph lives behind
    /// ⓘ too — the confirm shows one short line, the full
    /// reversal note in an alert.
    @State private var showingDeleteIncomeInfo = false
    /// Build 47 (owner, Nov 19, 2026 — page cleanup): the Note
    /// field stays collapsed until the owner taps to add one —
    /// an empty note took a full row for nothing. True when a
    /// note is prefilled (correcting an entry that has one) or
    /// the owner opened it.
    @State private var showNoteField = false
    /// Which field holds the keyboard (owner, Nov 30, 2026 —
    /// whole-app audit): the amount field is a decimal pad with
    /// no return key, so the keyboard toolbar's Done button is
    /// the way out. One Bool covers every field in this form —
    /// Done resigns whichever holds it.
    @FocusState private var keyboardFocused: Bool

    public init(viewModel: FundsViewModel, fundName: String, correcting: Binding<CharityIncome?>, onClose: @escaping () -> Void = {}, onSaved: (() -> Void)? = nil) {
        self.viewModel = viewModel
        self.fundName = fundName
        self._correcting = correcting
        self.onClose = onClose
        self.onSaved = onSaved
    }

    private var defaultRateBp: Int { viewModel.charitySettings?.defaultRateBp ?? 1000 }
    private var amountCents: Int? { MoneyFormat.parseDollarsStrict(amountText) }
    /// Owner, Dec 2, 2026: the per-entry rate override lives on
    /// the Correct flow only — Record Income always follows the
    /// default rate, so in add mode there is no override to read
    /// (the Rate field is hidden there).
    private var overrideBp: Int? {
        guard correcting != nil else { return nil }
        return rateOverrideText.trimmingCharacters(in: .whitespaces).isEmpty
            ? nil : MoneyFormat.parseRatePercent(rateOverrideText)
    }
    private var effectiveRateBp: Int { overrideBp ?? defaultRateBp }

    private var previewText: String {
        guard let cents = amountCents, cents > 0 else { return "Enter an amount to see what it commits." }
        // Round HALF-UP, matching the server (r13-charity.sql:180,228)
        // and the model (Models.swift:925): (amount × rate + 5000) /
        // 10000. Truncating was off by 1¢ whenever the remainder hit
        // 5000 (e.g. $10.05 at 10% commits $1.01, not $1.00).
        let committed = Int((Int64(cents) * Int64(effectiveRateBp) + 5000) / 10_000)
        if overrideBp != nil {
            return "This commits \(MoneyFormat.formatCents(committed)) at \(MoneyFormat.formatRateBp(effectiveRateBp))% — this entry only."
        }
        return "This commits \(MoneyFormat.formatCents(committed)) at \(MoneyFormat.formatRateBp(effectiveRateBp))% — the default rate."
    }

    public var body: some View {
        FundsCard {
            VStack(alignment: .leading, spacing: 12) {
                FundsHeading("\(fundName) Income & Rate")
                // Build 47 (owner, Nov 19, 2026 — page cleanup):
                // the "Admin only" line is gone (the form is
                // admin-only by construction) and the
                // change-the-default-rate note lives behind the ⓘ
                // — the current default rate is the fact the owner
                // needs, since new income always follows the
                // default rate (owner, Dec 2, 2026 — the Rate
                // field lives on the Correct flow only).
                HStack(spacing: 6) {
                    // Loading mandate (owner, Nov 26, 2026): the
                    // rate reads from the charity settings, which
                    // can still be loading when this form opens
                    // from the + Add flow (its view model refreshes
                    // on appear) — the old row printed the 10%
                    // fallback as if it were the rate, then changed
                    // when the settings landed, and the preview
                    // below changed with it. Until the first load
                    // finishes (`cardsReady`) the row is a skeleton
                    // shaped like it; a household with genuinely
                    // no settings row still reads the fallback
                    // after the load, never a skeleton forever.
                    if viewModel.charitySettings == nil, !viewModel.cardsReady {
                        SkeletonBlock(width: 220, height: 20)
                    } else {
                        Text("Current default rate: \(MoneyFormat.formatRateBp(defaultRateBp))%.")
                            .font(.system(size: 15))
                    }
                    Button(action: { showingRateInfo = true }) {
                        Image(systemName: "info.circle")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(DesignTokens.primary)
                            .hitArea44()
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("About the default rate")
                }

                Divider()

                Text("Record Income")
                    .font(.system(size: 17, weight: .bold))
                // Build 47: adding needs no mode line — the
                // "Record Income" heading and the empty fields
                // already say it. Correcting shows one short line;
                // the reversal detail lives behind the ⓘ.
                if correcting != nil {
                    HStack(spacing: 6) {
                        Text("Correcting an earlier entry.")
                            .font(.system(size: 14))
                            .foregroundStyle(DesignTokens.muted)
                        Button(action: { showingCorrectionInfo = true }) {
                            Image(systemName: "info.circle")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(DesignTokens.primary)
                                .hitArea44()
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("About correcting an entry")
                    }
                }
                VStack(alignment: .leading, spacing: 4) {
                    FieldLabel("Source", required: true)
                    FundsTextField("", text: $sourceText, focus: $keyboardFocused)
                        .onChange(of: sourceText) { _, newValue in
                            if newValue.count > 80 { sourceText = String(newValue.prefix(80)) }
                        }
                }
                FundsMoneyField("Amount", text: $amountText, focus: $keyboardFocused)
                VStack(alignment: .leading, spacing: 4) {
                    FieldLabel("Date")
                    DateField(date: $incomeDate)
                }
                // Owner, Dec 2, 2026: the Rate field is gone from
                // Record Income — new income always follows the
                // default rate, and the field was ugly there. The
                // per-entry override survives here on the Correct
                // flow only (exceptions via the Tzedaka card).
                if correcting != nil {
                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel("Rate % (blank = default)")
                        FundsTextField("", text: $rateOverrideText, focus: $keyboardFocused)
                            .keyboardType(.decimalPad)
                            .frame(maxWidth: 120)
                    }
                }
                // Build 47 (owner, Nov 19, 2026 — page cleanup):
                // the Note field stays collapsed until the owner
                // taps to add one — an empty note took a full row
                // for nothing. The capability stays: tap "Add a
                // Note" and the field appears; a prefilled note
                // (correcting an entry that has one) shows the
                // field with the note.
                if showNoteField {
                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel("Note")
                        FundsTextField("", text: $note, focus: $keyboardFocused)
                    }
                } else {
                    FundsQuietButton("Add a Note") {
                        showNoteField = true
                    }
                }
                // Loading mandate (owner, Nov 26, 2026): the
                // commits figure derives from the default rate,
                // so while the settings are still loading (see the
                // rate row above) it is a skeleton, not a figure
                // computed at the 10% fallback that then changes.
                // With no amount typed the line is static text and
                // needs no skeleton.
                if let cents = amountCents, cents > 0, viewModel.charitySettings == nil, !viewModel.cardsReady {
                    SkeletonBlock(width: 260, height: 18)
                } else {
                    Text(previewText)
                        .font(.system(size: 14))
                        .foregroundStyle(DesignTokens.muted)
                }
                if let fieldError {
                    FundsErrorBox(fieldError)
                }
                HStack(spacing: 12) {
                    FundsPrimaryButton("Save Income", isBusy: viewModel.busyAction == "income") {
                        saveIncome()
                    }
                    if correcting != nil {
                        // Build 47 (owner, Nov 19, 2026): just
                        // "Cancel" — "Correction" struck through.
                        // It reverts to add mode; the back button
                        // above the form closes it. KEPT in build
                        // 70, item 5: this Cancel is a mode revert,
                        // not a dismiss — the back button closes
                        // the form, it does not revert the mode.
                        FundsTertiaryButton("Cancel") {
                            correcting = nil
                            clearIncomeFields()
                        }
                    }
                    // Build 70, item 5: the plain (non-correcting)
                    // Cancel is gone — the back button above the
                    // form closes it without saving.
                }
                if correcting != nil {
                    // Build 47 (owner, Nov 19, 2026 — "even when
                    // you go to correct it.. you can't delete it",
                    // build 46): Delete this income — reverse it
                    // with NO replacement, so a mistaken income
                    // can simply be removed instead of corrected.
                    // The entry stays, marked reversed; its
                    // committed figure drops out of Total. A proper
                    // RED button (FundsDangerButton — the app's
                    // error red #dc2626 on #fef2f2), full-width,
                    // right below the Save/Cancel row — not a quiet
                    // link at the bottom. Two-step confirm, as
                    // before.
                    if showDeleteConfirm {
                        VStack(alignment: .leading, spacing: 8) {
                            // Build 74 (B17): one short line + ⓘ —
                            // the full reversal note lives in the
                            // alert, not as an inline paragraph.
                            HStack(spacing: 6) {
                                Text("Reverse this income?")
                                    .font(.system(size: 14))
                                    .foregroundStyle(DesignTokens.ink)
                                Button(action: { showingDeleteIncomeInfo = true }) {
                                    Image(systemName: "info.circle")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(DesignTokens.primary)
                                        .hitArea44()
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("About reversing this income")
                            }
                            HStack(spacing: 12) {
                                FundsDangerButton("Delete Income", isBusy: viewModel.busyAction == "delete-income") {
                                    Task {
                                        guard let income = correcting else { return }
                                        if await viewModel.reverseCharityIncome(income) {
                                            correcting = nil
                                            clearIncomeFields()
                                            onClose()
                                        }
                                    }
                                }
                                .accessibilityIdentifier("funds.confirmDeleteIncome")
                                FundsTertiaryButton("Keep It") {
                                    showDeleteConfirm = false
                                }
                            }
                        }
                        .alert("Reverse This Income", isPresented: $showingDeleteIncomeInfo) {
                            Button("OK") {}
                        } message: {
                            Text("This reverses the income — the \(MoneyFormat.formatCents(correcting?.committedCents ?? 0)) it committed no longer counts toward \(fundName). The entry stays, marked reversed.")
                        }
                    } else {
                        FundsDangerButton("Delete This Income") {
                            showDeleteConfirm = true
                        }
                        .accessibilityIdentifier("funds.deleteIncome")
                    }
                    // Build 47 (owner, Nov 19, 2026 — page
                    // cleanup): the page ends cleanly after the
                    // Delete button. The quiet Cancel that sat
                    // below it read as a stray partial "Cancel"
                    // line with dead space around it — it is gone.
                    // Closing the form is the back button above
                    // it; the row Cancel reverts to add mode.
                }
            }
        }
        .onAppear {
            if let correcting { prefill(correcting) }
        }
        .onChange(of: correcting) { _, newValue in
            if let newValue { prefill(newValue) } else { clearIncomeFields() }
        }
        // Build 47: the long explanations live behind ⓘ, not
        // inline — the default-rate note and the correction note.
        .alert(TitleCase.apply(to: "Default \(fundName) Rate"), isPresented: $showingRateInfo) {
            Button("OK") {}
        } message: {
            Text("Change the default rate in Default \(fundName) Rate under \(fundName) on the Funds page. A change affects future incomes only.")
        }
        .alert("Correcting an Entry", isPresented: $showingCorrectionInfo) {
            Button("OK") {}
        } message: {
            Text("Saving reverses it and adds a replacement. The old entry stays, marked reversed.")
        }
        .toolbar {
            // Keyboard Done (owner, Nov 13, 2026 — the Filters
            // rule): the amount and rate fields are decimal pads
            // with no return key — this button resigns whichever
            // field holds the keyboard, so Save Income is never
            // stuck behind it with no way out.
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { keyboardFocused = false }
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(DesignTokens.primary)
            }
        }
    }

    private func prefill(_ income: CharityIncome) {
        sourceText = income.sourceLabel
        amountText = String(format: "%.2f", Double(income.amountCents) / 100.0)
        incomeDate = MoneyFormat.date(from: income.incomeDate) ?? Date()
        rateOverrideText = MoneyFormat.formatRateBp(income.rateBp)
        note = income.note
        showNoteField = !income.note.isEmpty
    }

    private func clearIncomeFields() {
        sourceText = ""
        amountText = ""
        incomeDate = Date()
        rateOverrideText = ""
        note = ""
        fieldError = nil
        showDeleteConfirm = false
        showNoteField = false
    }

    private func saveIncome() {
        let source = sourceText.trimmingCharacters(in: .whitespaces)
        guard !source.isEmpty else {
            fieldError = "Enter a source for this income."
            return
        }
        guard let cents = amountCents, cents > 0 else {
            fieldError = "Enter a valid amount."
            return
        }
        let dateString = MoneyFormat.dateString(from: incomeDate)
        guard dateString >= MoneyFormat.dataFloor else {
            fieldError = "\(fundName) starts November 2026 — income before then cannot accrue."
            return
        }
        if correcting != nil, !rateOverrideText.trimmingCharacters(in: .whitespaces).isEmpty, overrideBp == nil {
            fieldError = "Enter a rate between 0 and 100, or leave it blank for the default."
            return
        }
        fieldError = nil
        Task {
            // Clear only on success — on failure the typed input
            // (and the correction, if any) stays beside the error
            // (F-P1-4).
            if await viewModel.saveIncome(
                correcting: correcting,
                amountCents: cents,
                date: dateString,
                sourceLabel: source,
                rateBp: overrideBp,
                note: note.trimmingCharacters(in: .whitespaces)
            ) {
                correcting = nil
                clearIncomeFields()
                onSaved?()
            }
        }
    }
}

// MARK: - Add to Charity (manual top-up, admin only)
//
// Build 39 (owner, Nov 16, 2026): the owner decides to give an
// amount (e.g. $25) and adds it by hand to the available charity
// balance. Build 40 (owner, Nov 16, 2026): the button opens a
// POPUP (sheet) to fill out the amount — the inline $ field +
// button in the detail is gone ("This button should bring up a
// popup to fill out."). The button keeps its label (with the
// fund's CURRENT name, e.g. "Add to Tzedaka"), full-width,
// primary blue, and stays primary blue vs the grey "Record
// Income" below it. The popup has the amount field + Add/Cancel;
// validation lives INSIDE the popup (amount must be above $0.00 —
// the error shows in the popup in plain language and the popup
// does not close on a bad amount). On success the popup closes,
// the field clears and the view model refreshes, so the new
// Available shows on Funds, Home and the widget from the same
// server source (record_charity_income, 100% rate override,
// source "Manual add"). The 10% default rate, the Record Income
// flow and Given/Pending are untouched.

public struct AddToCharitySection: View {
    @ObservedObject public var viewModel: FundsViewModel
    /// The fund's CURRENT display name (e.g. "Tzedaka" when
    /// renamed) — the button and the popup title use it, so the
    /// action reads with the name the owner chose.
    public let fundName: String
    @State private var showPopup = false

    public init(viewModel: FundsViewModel, fundName: String) {
        self.viewModel = viewModel
        self.fundName = fundName
    }

    public var body: some View {
        FundsPrimaryButton("Add to \(fundName)", isBusy: viewModel.busyAction == "add-charity", isLarge: true) {
            showPopup = true
        }
        .accessibilityIdentifier("funds.addToCharity")
        // Build 67 (owner, Nov 23, 2026 — item 3): a fitted sheet,
        // not a full-screen cover — the form is one amount field
        // and two buttons, and the full screen left a huge empty
        // area below it. Same treatment as the Actions sheet's
        // confirms (C-4 fitted detents).
        .sheet(isPresented: $showPopup) {
            AddToCharitySheet(
                viewModel: viewModel,
                fundName: fundName,
                onClose: { showPopup = false }
            )
        }
    }
}

// MARK: - Tzedaka: one compact sheet (build 68, item 30)
//
// "Add to Tzedaka" (money IN to Available) and "Record a
// Donation" (money OUT — off Available, into Given) are opposite
// directions, so they were two sheets — one fitted, one
// full-screen, both mostly empty white space. They are now ONE
// compact fitted sheet with the choice at the top: "Add Money" vs
// "Record a Donation", each with its own direction line so the
// choice is unmistakable. Each choice wires to the existing
// operation (addToCharity / recordCharityCashGift); no new
// backend API. The old AddToCharitySheet and RecordCashGiftSheet
// below are thin wrappers that open this sheet pre-set to their
// mode, so the Weekly Budget / Tzedaka sheets (HomeView) keep
// compiling until they are rewired to this one directly.
public struct TzedakaActionSheet: View {
    public enum Mode: Hashable {
        case add
        case record
    }

    @ObservedObject public var viewModel: FundsViewModel
    public let fundName: String
    public var onClose: () -> Void
    @State private var mode: Mode
    @State private var amountText = ""
    @State private var noteText = ""
    @State private var actionError: String?
    @State private var showModeInfo = false
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    /// Which field holds the keyboard (owner, Nov 30, 2026 —
    /// whole-app audit): the amount field is a decimal pad with
    /// no return key, so the keyboard toolbar's Done button is
    /// the way out. One Bool covers both fields — Done resigns
    /// whichever holds it.
    @FocusState private var keyboardFocused: Bool

    public init(viewModel: FundsViewModel, fundName: String, initialMode: Mode = .add, onClose: @escaping () -> Void = {}) {
        self.viewModel = viewModel
        self.fundName = fundName
        self.onClose = onClose
        self._mode = State(initialValue: initialMode)
    }

    /// The Available charity balance, for the over-Available check
    /// (client-side; the RPC re-checks server-side and refuses too).
    private var availableCents: Int? { viewModel.charitySummary?.remainingCents }

    /// Build 69 (owner, Nov 24, 2026 — the same cleanup as the
    /// Adjust This Week's Budget sheet, item 5): the mode choice
    /// is the unified slider (SquarishPicker, item 2), the
    /// confirm reads as the action ("Add to Tzedaka" / "Record
    /// Donation" — never the mode name "Add Money" twice), the mode's
    /// description lives behind an ⓘ (never inline — and the
    /// inline record line truncated mid-word, "goe…", which an
    /// alert's wrapping text cannot do), and the sheet is fitted
    /// to its content (`.presentationSizing(.fitted)` — the
    /// build-68 fitted-sheet pattern — instead of the
    /// `.fraction(0.45)` detent that left empty space).
    /// Behaviour is unchanged (Add = money into Available;
    /// Record a Donation = money off Available, into Given).
    public var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            SheetHeader(title: TitleCase.apply(to: fundName), onClose: onClose)
            // The mode slider (the build-69 unified slider), with
            // the mode's description behind an ⓘ — the standing
            // rule (explanations behind an info icon, never
            // inline). The mode choice is the slider, not two
            // separate boxes.
            HStack(spacing: 6) {
                // Build 77 (owner, Nov 25, 2026): the Add mode
                // reads "Add Money" — the bare "Add" did not say
                // what it adds. The confirm still reads
                // "Add to Tzedaka".
                SquarishPicker(
                    [(Mode.add, "Add Money"), (Mode.record, "Record a Donation")],
                    selection: $mode
                )
                Button { showModeInfo = true } label: {
                    Image(systemName: "info.circle")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(DesignTokens.primary)
                        .hitArea44()
                }
                .buttonStyle(.plain)
                .accessibilityLabel("About this mode")
            }
            // Build 78 (owner, Nov 25, 2026): the balance line
            // shows in BOTH modes — Add Money and Record a
            // Donation look identical, and the line is renamed
            // "Current Balance" (the owner's pick). The amount
            // text stays; the mode ⓘ above is the one explainer.
            if let availableCents {
                Text("Current Balance: \(MoneyFormat.formatCents(availableCents)).")
                    .font(.system(size: 15))
                    .foregroundStyle(DesignTokens.ink)
            } else if viewModel.charityError == nil {
                // Loading mandate (owner, Nov 26, 2026): the
                // balance line holds its row while the charity
                // summary loads — the old bare `if let` left the
                // fitted sheet without it, so the field, note and
                // button all jumped down a row when the balance
                // landed. A failed load shows nothing here (the
                // over-available check is skipped then, as before).
                SkeletonBlock(width: 220, height: 20)
            }
            DollarTextField(text: $amountText, maxWidth: .infinity, minHeight: 52, focus: $keyboardFocused)
            // Build 78 (owner, Nov 25, 2026): the Note field
            // shows in BOTH modes — Add Money and Record a
            // Donation look identical. The note typed in Add
            // mode is saved (save() passes it through
            // addToCharity's note parameter).
            FundsTextField("Note", text: $noteText, focus: $keyboardFocused)
                .autocorrectionDisabled()
            if let actionError {
                FundsErrorBox(actionError)
            }
            // Build 70, item 5 (owner, Nov 24, 2026): the Cancel
            // button is gone — the SheetHeader X + swipe-right
            // dismiss without saving, so Cancel was a third
            // redundant way out.
            // The confirm reads as the ACTION, not the mode:
            // "Add to Tzedaka" in Add mode (the mode is
            // "Add Money"), "Record Donation" in Record mode.
            // Owner, Nov 27, 2026 (item 5b): NEVER busy — the
            // submit is optimistic (see save()), so the sheet is
            // already dismissing on tap and the button must not
            // grey out while the RPC runs. The view model's
            // guarded() double-tap guard still prevents a
            // double-submit.
            FundsPrimaryButton(mode == .add ? "Add to \(fundName)" : "Record Donation", isBusy: false) {
                save()
            }
        }
        .padding()
        .frame(width: horizontalSizeClass == .regular ? 600 : nil)
        .presentationSizing(.fitted)
        .presentationDragIndicator(.visible)
        .presentationBackground(DesignTokens.surface)
        .toolbar {
            // Keyboard Done (owner, Nov 13, 2026 — the Filters
            // rule): the amount field is a decimal pad with no
            // return key — this button resigns whichever field
            // holds it, so the Save button is never stuck behind
            // the keyboard with no way out. (A fitted sheet has
            // no ScrollView to pin the button in — Done + the
            // sheet's own keyboard avoidance are the way out.)
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { keyboardFocused = false }
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(DesignTokens.primary)
            }
        }
        .alert(mode == .add ? "Add Money" : "Record a Donation", isPresented: $showModeInfo) {
            Button("OK") {}
        } message: {
            Text(mode == .add
                 ? "Puts money into \(fundName) Available."
                 : "Records a donation given — it comes off Available and goes into Given.")
        }
    }

    private func save() {
        guard let cents = MoneyFormat.parseDollarsStrict(amountText), cents > 0 else {
            actionError = "Enter an amount above $0.00."
            return
        }
        // Owner, Nov 27, 2026 (item 5a): the Note is mandatory in
        // BOTH modes, like everywhere else — a blank note stops the
        // save with an inline error, the same pattern as the amount
        // validation above. The button is NOT disabled while the
        // note is empty (standing rule: no greyed-out buttons, only
        // buttons that work) — the error is the enforcement. The
        // sheet stays open and the typed input stays.
        if noteText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            actionError = "Add a note."
            return
        }
        if mode == .record, let availableCents, cents > availableCents {
            actionError = "That is more than the \(MoneyFormat.formatCents(availableCents)) available to give."
            return
        }
        actionError = nil
        // Owner, Nov 27, 2026 (item 5b/c — optimistic submit, the
        // build-111 reclassify pattern): the sheet dismisses and
        // the toast fires IMMEDIATELY on tap, and the RPC runs in
        // the background. The old await-then-close left the confirm
        // greyed out while the RPC ran and the toast lagging behind
        // the still-open sheet, so it showed on the Funds page
        // behind the sheet. The view model's `silent` path
        // suppresses its own later toast (no duplicate) and turns a
        // failure into an error toast (never silently swallowed);
        // the sheet is already closed, so the error toast is the
        // signal. The typed input is cleared on tap — the sheet is
        // gone either way.
        let amount = cents
        let note = noteText
        let leftAfterGift = availableCents.map { $0 - amount }
        amountText = ""
        noteText = ""
        onClose()
        if mode == .add {
            viewModel.toast = Toast(message: "Added \(MoneyFormat.formatCents(amount)) to \(fundName).", kind: .success)
        } else if let leftAfterGift {
            viewModel.toast = Toast(message: "Recorded a \(MoneyFormat.formatCents(amount)) donation.", kind: .success)
        } else {
            viewModel.toast = Toast(message: "Recorded a \(MoneyFormat.formatCents(amount)) donation.", kind: .success)
        }
        Task {
            if mode == .add {
                // Build 78 (owner, Nov 25, 2026): the note typed
                // in Add Money mode is passed through to the RPC
                // (addToCharity's note parameter) instead of
                // being dropped — the Record path already did
                // this. The over-available check above stays
                // Record-only.
                _ = await viewModel.addToCharity(amountCents: amount, note: note, silent: true)
            } else {
                _ = await viewModel.recordCharityCashGift(amountCents: amount, note: note, silent: true)
            }
        }
    }
}

/// The Add to Charity popup (owner, Nov 16, 2026 — build 40).
/// Build 68 (item 30): the popup itself is TzedakaActionSheet
/// above (pre-set to Add) — see there for the behaviour.
public struct AddToCharitySheet: View {
    @ObservedObject public var viewModel: FundsViewModel
    public let fundName: String
    public var onClose: () -> Void

    public init(viewModel: FundsViewModel, fundName: String, onClose: @escaping () -> Void = {}) {
        self.viewModel = viewModel
        self.fundName = fundName
        self.onClose = onClose
    }

    // Build 68 (item 30): this sheet IS the single compact
    // Tzedaka sheet now (TzedakaActionSheet, pre-set to Add) —
    // the old amount-only popup is gone. Kept as a wrapper so
    // the Tzedaka sheet (HomeView) keeps compiling until it
    // opens TzedakaActionSheet directly.
    public var body: some View {
        TzedakaActionSheet(viewModel: viewModel, fundName: fundName, initialMode: .add, onClose: onClose)
    }
}

// MARK: - Record a Transaction (cash given off-card, admin only)
//
// Build 40 (owner, Nov 16, 2026): the owner gives charity in CASH
// and wants to take it off what he owes — Available decreases,
// Given increases, Total (committed) unchanged — WITHOUT creating a
// transaction row (cash is not traceable as a bank/email transaction
// and would confuse the transaction history). The gift IS recorded
// on the charity fund and appears in the Charity Activity &
// Transactions feed. The button opens a POPUP (sheet, like the Add
// to Charity popup: iPad 600pt, 17pt) with an amount field + an
// a note + Record/Cancel. Validation lives INSIDE the popup:
// the amount must be above $0.00 and must not exceed the Available
// balance (the RPC refuses when it would take Available below $0) —
// the error shows in the popup in plain language and the popup does
// not close on a bad amount. On success the popup closes, the field
// clears, and the balances update everywhere (record_charity_cash_gift).
// The button and the popup title use the fund's CURRENT name (e.g.
// "Record a Transaction to Tzedaka").

public struct RecordCashGiftSection: View {
    @ObservedObject public var viewModel: FundsViewModel
    /// The fund's CURRENT display name (e.g. "Tzedaka" when renamed).
    public let fundName: String
    @State private var showPopup = false

    public init(viewModel: FundsViewModel, fundName: String) {
        self.viewModel = viewModel
        self.fundName = fundName
    }

    public var body: some View {
        // The Charity card now stacks THREE full-width buttons
        // (Add to Charity / Record a Transaction / Record Income). The
        // standing no-adjacent-same-color rule (Nov 4, 2026) puts
        // pale #bfdbfe as the middle tier of a three-button row, so
        // this middle button is PALE — blue, pale, grey, no two
        // adjacent share a color — and isLarge so all three are the
        // same size (17pt, full width).
        FundsPaleButton("Record a Transaction", isLarge: true) {
            showPopup = true
        }
        .accessibilityIdentifier("funds.recordCashGift")
        // Build 67 (owner, Nov 23, 2026 — item 3): a fitted sheet,
        // not a full-screen cover — the form is two fields and two
        // buttons, and the full screen left a huge empty area
        // below it. Same treatment as the Actions sheet's confirms
        // (C-4 fitted detents).
        .sheet(isPresented: $showPopup) {
            RecordCashGiftSheet(
                viewModel: viewModel,
                fundName: fundName,
                onClose: { showPopup = false }
            )
        }
    }
}

/// The Record a Transaction popup (owner, Nov 16, 2026 — build 40).
/// Build 68 (item 30): the popup itself is TzedakaActionSheet
/// above (pre-set to Record a Donation) — see there for the
/// behaviour, including the over-Available check.
public struct RecordCashGiftSheet: View {
    @ObservedObject public var viewModel: FundsViewModel
    public let fundName: String
    public var onClose: () -> Void

    public init(viewModel: FundsViewModel, fundName: String, onClose: @escaping () -> Void = {}) {
        self.viewModel = viewModel
        self.fundName = fundName
        self.onClose = onClose
    }

    // Build 68 (item 30): this sheet IS the single compact
    // Tzedaka sheet now (TzedakaActionSheet, pre-set to Record
    // a Donation) — the old full-screen sheet with its inline
    // explainer is gone. Kept as a wrapper so the Tzedaka sheet
    // (HomeView) keeps compiling until it opens
    // TzedakaActionSheet directly.
    public var body: some View {
        TzedakaActionSheet(viewModel: viewModel, fundName: fundName, initialMode: .record, onClose: onClose)
    }
}

// MARK: - Charity income history (Fund Activity, admin only — spec §9.2)
//
// Build 36 (owner, Nov 16, 2026): "Activity & Transactions" — ONE
// combined feed, newest first: the income events AND the charity
// gift transactions themselves (kind == .charity), capped at 20.
// Overview rows are MINIMAL — source + amount only — and tapping a
// row expands the full detail inline (date, rate, commits, note,
// reversed status). The full sentence per row is gone from the
// overview. Active rows keep their Correct button, in the expanded
// detail (never nested inside the row toggle).

public struct CharityIncomeHistory: View {
    @ObservedObject public var viewModel: FundsViewModel
    @Binding public var correcting: CharityIncome?
    @Binding public var openIncomeForm: Bool
    /// Build 46 (owner, Nov 18, 2026): the cash gift whose delete
    /// confirm is open in the feed — one at a time, like the
    /// fund-transaction confirm inside FundTransactionRow.
    @State private var confirmingCashGiftId: UUID?
    /// Build 74 (B17): the delete-confirm paragraph lives behind
    /// ⓘ too (same as the income delete above).
    @State private var showingDeleteCashGiftInfo = false

    public init(viewModel: FundsViewModel, correcting: Binding<CharityIncome?>, openIncomeForm: Binding<Bool>) {
        self.viewModel = viewModel
        self._correcting = correcting
        self._openIncomeForm = openIncomeForm
    }

    /// One combined feed item. Both dates are `YYYY-MM-DD`, so a
    /// plain string sort is newest-first.
    private enum FeedItem: Identifiable {
        case income(CharityIncome)
        case gift(Transaction)
        /// A cash donation given off-card (build 40, Nov 16, 2026):
        /// recorded on the charity fund, NOT a transaction row.
        case cashGift(CharityCashGift)

        var id: String {
            switch self {
            case .income(let row): return "income-\(row.id.uuidString)"
            case .gift(let tx): return "gift-\(tx.id.uuidString)"
            case .cashGift(let gift): return "cashgift-\(gift.id.uuidString)"
            }
        }

        var sortDate: String {
            switch self {
            case .income(let row): return row.incomeDate
            case .gift(let tx): return tx.date
            case .cashGift(let gift): return gift.giftDate
            }
        }
    }

    /// The charity gift transactions in this feed: verified or
    /// pending gifts, never trash or reversed, November 2026 onward
    /// (the same filter the charity summary uses).
    private var giftTransactions: [Transaction] {
        viewModel.allTransactions.filter {
            $0.kind == .charity && !$0.isInTrash && $0.state != .reversed && $0.date >= MoneyFormat.dataFloor
        }
    }

    private var feed: [FeedItem] {
        // Build 55 (owner, Nov 22, 2026): an accrual whose linked
        // transaction is excluded does not appear in this feed —
        // excluded income is not income at all. The server reverses
        // the accrual on exclude; the feed hides the row so it
        // cannot read as live income. (Reversed rows whose
        // transaction is NOT excluded stay visible, marked
        // "(Reversed)" — the audit trail for a reclassification
        // or a correction.)
        var items: [FeedItem] = CharityIncome.visibleIncomeRows(viewModel.charityIncome, allTransactions: viewModel.allTransactions).map { .income($0) }
        items += giftTransactions.map { .gift($0) }
        // Cash gifts given off-card (build 40): recorded on the
        // charity fund, not transaction rows — this feed is their
        // audit trail, so they appear here with the "Cash donation"
        // label.
        items += viewModel.charityCashGifts.map { .cashGift($0) }
        // Build 52 (owner, Nov 20, 2026 — the same pattern as the
        // Transactions week list): the full feed shows at once,
        // no 20-cap and no "Showing the latest 20" note. The rows
        // are already fully loaded in memory (charity income,
        // gifts, cash gifts), so nothing is fetched to show them
        // all — and a header that only reflects the first 20
        // would repeat the week-list mistake.
        return items.sorted { $0.sortDate > $1.sortDate }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error = viewModel.charityIncomeError {
                FundsErrorBox(error)
            } else if let transactionsError = viewModel.transactionsError, feed.isEmpty {
                // The gift half of the feed could not load — say so
                // instead of silently showing income only.
                FundsErrorBox(transactionsError)
            } else if feed.isEmpty {
                FundsMuted("No income recorded yet.")
            } else {
                ForEach(Array(feed.enumerated()), id: \.element.id) { index, item in
                    switch item {
                    case .income(let row):
                        incomeRow(row)
                    case .gift(let tx):
                        // Build 46 (owner, Nov 18, 2026): Delete
                        // from the feed itself — the gift rows had
                        // no Actions button, so Delete was only
                        // reachable from the Transactions list.
                        FundTransactionRow(
                            tx,
                            merchantRules: viewModel.merchantRules,
                            merchantAliases: viewModel.merchantAliases,
                            fundName: viewModel.fundName,
                            isAdmin: viewModel.context.isAdmin,
                            isDeleting: viewModel.busyAction == "delete-fund-tx",
                            onDelete: { tx, reason in
                                await viewModel.deleteFundTransaction(tx, reason: reason)
                            }
                        )
                    case .cashGift(let gift):
                        cashGiftRow(gift)
                    }
                    if index < feed.count - 1 {
                        Divider()
                    }
                }
            }
        }
    }

    /// Minimal overview (source + amount); the full detail — date,
    /// rate, commits, note, reversed status — expands on tap, with
    /// the Correct action in the expanded detail.
    private func incomeRow(_ row: CharityIncome) -> some View {
        // The income amount is money in: green with a "+" prefix
        // under the shared kind rule (inflowDisplay). The committed
        // figure stays plain — it is an obligation, not an inflow.
        let display = TransactionFormatting.inflowDisplay(cents: row.amountCents)
        return FundsActivityRow {
            HStack(spacing: 4) {
                Text(TransactionFormatting.displayMerchant(
                    MerchantDisplayName.displayName(for: row.sourceLabel, rules: viewModel.merchantRules, aliases: viewModel.merchantAliases)
                ))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(DesignTokens.ink)
                    .lineLimit(1)
                Text("·")
                    .foregroundStyle(DesignTokens.muted)
                Text(display.text)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(display.color)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
                if row.status == "reversed" {
                    Text("(Reversed)")
                        .font(.system(size: 13))
                        .foregroundStyle(DesignTokens.muted)
                }
            }
        } detail: {
            // Dec 1, 2026 (owner — the Correct button rendered as
            // a huge empty dark card): the detail used to return
            // TWO top-level views (text VStack + bare Button), so
            // the button was a TupleView child under
            // FundsActivityRow's .frame(maxWidth: .infinity) and
            // stretched to the full panel width — and its tertiary
            // fill (#2c2c2e in Dark Mode) is pixel-identical to the
            // panel's inset fill, so no edge read as a button at
            // all: one big empty dark slab with a floating word.
            // Now one explicit VStack (like the cash-gift row
            // below), the shared small tertiary button — the same
            // size as Delete in this feed — pinned to its content
            // by a trailing Spacer, with a hairline border so its
            // edge reads against the panel in both modes. The
            // Correct flow itself is untouched: it still sets
            // correcting + opens the income form.
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("On \(MoneyFormat.fmtLong(row.incomeDate)) at \(MoneyFormat.formatRateBp(row.rateBp))% → commits \(MoneyFormat.formatCents(row.committedCents)).")
                    if !row.note.isEmpty {
                        Text(row.note)
                    }
                    if row.status == "reversed" {
                        Text("Reversed — replaced by a correction.")
                    }
                }
                .font(.system(size: 14))
                .foregroundStyle(DesignTokens.muted)
                if row.status == "active" {
                    HStack(spacing: 0) {
                        FundsSmallTertiaryButton("Correct") {
                            correcting = row
                            openIncomeForm = true
                        }
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(DesignTokens.border, lineWidth: 1)
                        )
                        .accessibilityIdentifier("charity.correctIncomeButton")
                        Spacer()
                    }
                }
            }
        }
    }

    /// A cash donation given off-card (build 40, Nov 16, 2026): money
    /// given, so it shows in charity BLUE by kind — the same
    /// treatment as a gift transaction. Minimal overview (label +
    /// amount); the full detail — date, note, "cash, no transaction
    /// row" — expands on tap. Build 46 (owner, Nov 18, 2026 —
    /// "you can't delete it once it was added"): the detail offers
    /// Delete (admin only, two-step) — this row had NO delete path
    /// at all before, which is what the owner hit. Reversing the
    /// gift takes it out of Given and puts the money back in
    /// Available; the row stays in the audit trail, marked reversed.
    private func cashGiftRow(_ gift: CharityCashGift) -> some View {
        FundsActivityRow {
            HStack(spacing: 4) {
                Text("Cash donation")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(DesignTokens.ink)
                    .lineLimit(1)
                Text("·")
                    .foregroundStyle(DesignTokens.muted)
                Text(MoneyFormat.formatCents(gift.amountCents))
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(DesignTokens.charity)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
        } detail: {
            VStack(alignment: .leading, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Given in cash on \(MoneyFormat.fmtLong(gift.giftDate)). No transaction row — cash is not traceable as a bank/email transaction.")
                    if !gift.note.isEmpty {
                        Text(gift.note)
                    }
                }
                .font(.system(size: 14))
                .foregroundStyle(DesignTokens.muted)
                if viewModel.context.isAdmin, gift.status == "active" {
                    if confirmingCashGiftId == gift.id {
                        VStack(alignment: .leading, spacing: 8) {
                            // Build 74 (B17): one short line + ⓘ —
                            // the full removal note lives in the
                            // alert, not as an inline paragraph.
                            HStack(spacing: 6) {
                                Text("Remove this donation?")
                                    .font(.system(size: 14))
                                    .foregroundStyle(DesignTokens.ink)
                                Button(action: { showingDeleteCashGiftInfo = true }) {
                                    Image(systemName: "info.circle")
                                        .font(.system(size: 14, weight: .semibold))
                                        .foregroundStyle(DesignTokens.primary)
                                        .hitArea44()
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("About removing this donation")
                            }
                            HStack(spacing: 12) {
                                FundsDangerButton("Delete", isBusy: viewModel.busyAction == "delete-cash-gift") {
                                    Task {
                                        if await viewModel.deleteCharityCashGift(gift) {
                                            confirmingCashGiftId = nil
                                        }
                                    }
                                }
                                .accessibilityIdentifier("funds.confirmDeleteCashGift")
                                FundsTertiaryButton("Keep It") {
                                    confirmingCashGiftId = nil
                                }
                            }
                        }
                        .alert("Remove This Donation", isPresented: $showingDeleteCashGiftInfo) {
                            Button("OK") {}
                        } message: {
                            Text("This removes the cash donation — the money goes back to \(viewModel.charityName) Available. The donation stays in the record, marked reversed.")
                        }
                    } else {
                        FundsSmallTertiaryButton("Delete") {
                            confirmingCashGiftId = gift.id
                        }
                        .accessibilityIdentifier("funds.deleteCashGift")
                    }
                }
            }
        }
    }
}


// MARK: - Money Added history (Fund Activity, admin only — spec §9.2)
//
// Build 36 (owner, Nov 16, 2026): "Activity & Transactions" — ONE
// combined feed, newest first: the top-ups AND the transactions
// that touched the Extra Fund (kind == .fundCharge, or any charge
// with fundAllocationCents > 0 — partly covered by the fund),
// capped at 20. Overview rows are MINIMAL — amount only for a
// top-up — and tapping expands the full split detail.

public struct FundTopupsHistory: View {
    @ObservedObject public var viewModel: FundsViewModel

    /// The top-up awaiting a reverse confirm (owner, Dec 2, 2026):
    /// the destructive dialog is item-driven, like Remove Expense.
    @State private var topupToReverse: FundTopup?

    public init(viewModel: FundsViewModel) {
        self.viewModel = viewModel
    }

    /// The transactions that touched the Extra Fund: spent-from-fund
    /// charges, plus charges partly covered by the fund. Never trash
    /// or reversed, November 2026 onward.
    private var fundTransactions: [Transaction] {
        viewModel.allTransactions.filter {
            ($0.kind == .fundCharge || $0.fundAllocationCents > 0)
                && !$0.isInTrash && $0.state != .reversed && $0.date >= MoneyFormat.dataFloor
        }
    }

    /// The fund-ledger 'allocation' entries (build 40, Nov 16,
    /// 2026): direct fund spending — "Spend from Fund" and cash
    /// spent out of Savings — recorded as negative fund_ledger
    /// rows, NOT transaction rows, so they appear nowhere until now.
    /// Only negative allocations (money out).
    private var fundAllocations: [FundLedgerEntry] {
        viewModel.fundLedger.filter { $0.kind == "allocation" && $0.amountCents < 0 }
    }

    /// The fund-ledger CREDIT entries (build 140, owner Dec 2,
    /// 2026 — Activity restore): positive ledger rows that are
    /// NOT transaction rows and NOT top-ups, so they had NO feed
    /// item until now — a week-close surplus credit ("Surplus
    /// released for week …", kind 'release'), the weekly set-aside
    /// credit (kind 'set_aside', PR #131), a positive 'adjustment'
    /// or 'reversal'. The one exclusion: an 'adjustment' whose
    /// note starts "Manual top-up" is the ledger mirror of a
    /// fund_topups row — the top-up feed item already shows it,
    /// and a second row would double-count the feed (verified in
    /// the fixture household: +$740.00 adjustment == the $740.00
    /// confirmed top-up, same second, same note).
    private var fundCredits: [FundLedgerEntry] {
        viewModel.fundLedger.filter { entry in
            guard entry.amountCents > 0 else { return false }
            switch entry.kind {
            case "release", "set_aside", "reversal", "allowance_transfer":
                return true
            case "adjustment":
                return !entry.note.hasPrefix("Manual top-up")
            default:
                return false
            }
        }
    }

    /// One combined feed item. Top-ups sort by their created date;
    /// transactions by their date — both `YYYY-MM-DD` prefixes, so
    /// a plain string sort is newest-first.
    private enum FeedItem: Identifiable {
        case topup(FundTopup)
        case transaction(Transaction)
        /// A fund-ledger 'allocation' (build 40): money spent out of
        /// the fund directly — "Spend from Fund" / cash spent — not
        /// a transaction row.
        case allocation(FundLedgerEntry)
        /// A fund-ledger CREDIT (build 140): money into the fund
        /// that is neither a transaction row nor a top-up — a
        /// week-close surplus release, a weekly set-aside credit,
        /// a positive adjustment or reversal.
        case credit(FundLedgerEntry)

        var id: String {
            switch self {
            case .topup(let row): return "topup-\(row.clientKey)"
            case .transaction(let tx): return "tx-\(tx.id.uuidString)"
            case .allocation(let entry): return "allocation-\(entry.id?.uuidString ?? "\(entry.createdAt ?? "")-\(entry.amountCents)-\(entry.note)")"
            case .credit(let entry): return "credit-\(entry.id?.uuidString ?? "\(entry.createdAt ?? "")-\(entry.amountCents)-\(entry.note)")"
            }
        }

        var sortDate: String {
            switch self {
            case .topup(let row): return String(row.createdAt?.prefix(10) ?? "")
            case .transaction(let tx): return tx.date
            case .allocation(let entry): return String(entry.createdAt?.prefix(10) ?? "")
            case .credit(let entry): return String(entry.createdAt?.prefix(10) ?? "")
            }
        }
    }

    private var feed: [FeedItem] {
        var items: [FeedItem] = viewModel.topups.map { .topup($0) }
        items += fundTransactions.map { .transaction($0) }
        // Fund-ledger allocations (build 40): direct fund spending
        // — "Spend from Fund" and cash spent out of Savings — which
        // are NOT transaction rows, so this feed is their audit
        // trail.
        items += fundAllocations.map { .allocation($0) }
        // Fund-ledger credits (build 140): money into the fund
        // with no transaction row and no top-up row — surplus
        // releases, set-aside credits, positive adjustments and
        // reversals — which until now appeared nowhere.
        items += fundCredits.map { .credit($0) }
        // Build 52 (owner, Nov 20, 2026 — the same pattern as the
        // Transactions week list): the full feed shows at once,
        // no 20-cap and no "Showing the latest 20" note. The rows
        // are already fully loaded in memory (top-ups, fund
        // transactions, ledger allocations), so nothing is fetched
        // to show them all.
        return items.sorted { $0.sortDate > $1.sortDate }
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let error = viewModel.topupsError {
                FundsErrorBox(error)
            } else if feed.isEmpty {
                FundsMuted("No fund activity yet.")
            } else {
                ForEach(Array(feed.enumerated()), id: \.element.id) { index, item in
                    switch item {
                    case .topup(let row):
                        topupRow(row)
                    case .transaction(let tx):
                        // Build 46 (owner, Nov 18, 2026): Delete
                        // from the feed itself, like the charity
                        // feed — these rows had no Actions button.
                        FundTransactionRow(
                            tx,
                            merchantRules: viewModel.merchantRules,
                            merchantAliases: viewModel.merchantAliases,
                            fundName: viewModel.fundName,
                            isAdmin: viewModel.context.isAdmin,
                            isDeleting: viewModel.busyAction == "delete-fund-tx",
                            onDelete: { tx, reason in
                                await viewModel.deleteFundTransaction(tx, reason: reason)
                            }
                        )
                    case .allocation(let entry):
                        allocationRow(entry)
                    case .credit(let entry):
                        creditRow(entry)
                    }
                    if index < feed.count - 1 {
                        Divider()
                    }
                }
            }
        }
        // Reverse confirm (owner, Dec 2, 2026): a destructive
        // dialog — soft-red Reverse primary, grey Keep It
        // secondary — each button a different colour. The dialog
        // names what reversing does: a pending top-up moves no
        // money; a confirmed one takes its money back out.
        .appConfirmDialog(item: $topupToReverse) { row in
            AppConfirmDialog.Config(
                title: "Reverse Top-Up",
                message: row.isPending
                    ? "Reverse the \(MoneyFormat.formatCents(row.amountCents)) top-up? It was pending, so no money moves."
                    : "Reverse the \(MoneyFormat.formatCents(row.amountCents)) top-up? \(MoneyFormat.formatCents(row.fundAddedCents)) comes back out of the fund.",
                primaryTitle: "Reverse Top-Up",
                tone: .destructive,
                secondaryTitle: "Keep It",
                onPrimary: { Task { await viewModel.reverseTopup(row) } }
            )
        }
    }

    /// Minimal overview (amount only); the full detail —
    /// date, added to fund, note — expands on tap. Old rows
    /// (confirmed before the Dec 1, 2026 F-01 removal of the
    /// shortfall-first split) keep their recorded split in the
    /// detail: it is honest history. A reversed row (owner, Dec 2,
    /// 2026) stays in the feed as history — muted, tagged
    /// Reversed, no actions — so the reversal is visible, not a
    /// silent disappearance.
    private func topupRow(_ row: FundTopup) -> some View {
        // The top-up is money into the fund: green with a "+"
        // prefix under the shared kind rule (inflowDisplay) — but
        // only once it is CONFIRMED. A pending top-up is not in
        // checking yet, so it reads in ink with a Pending tag, not
        // green (build 41 — pending top-ups, owner Nov 17, 2026).
        // A reversed top-up counts for nothing: muted with a
        // Reversed tag.
        let display = TransactionFormatting.inflowDisplay(cents: row.amountCents)
        return FundsActivityRow {
            HStack(spacing: 4) {
                Text(display.text)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(row.isReversed ? DesignTokens.muted : (row.isPending ? DesignTokens.ink : display.color))
                if row.isReversed {
                    Text("· Reversed")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DesignTokens.muted)
                } else if row.isPending {
                    Text("· Pending")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DesignTokens.muted)
                }
            }
        } detail: {
            // The split detail stays muted and plain — its parts are
            // destinations of the top-up, not standalone inflows.
            // A pending row has no split yet (it runs at confirm
            // time): the detail says so and offers the confirm.
            // Every live row offers the reverse (owner, Dec 2,
            // 2026): the soft-red Reverse sits below the blue
            // Confirm, never beside it in the same colour.
            VStack(alignment: .leading, spacing: 6) {
                if row.isReversed {
                    Text("Reversed — it no longer counts toward the fund.")
                    Text("\(row.createdAt.map { MoneyFormat.displayDay($0) } ?? "")")
                    if !row.note.isEmpty {
                        Text(row.note)
                    }
                } else if row.isPending {
                    Text("Pending — not in checking yet. It does not count toward Available until you confirm it.")
                    Text("\(row.createdAt.map { MoneyFormat.displayDay($0) } ?? "")")
                    if !row.note.isEmpty {
                        Text(row.note)
                    }
                    FundsPrimaryButton("Confirm in Checking", isBusy: viewModel.busyAction == "confirm-topup") {
                        Task { await viewModel.confirmTopup(row) }
                    }
                    FundsDangerButton("Reverse Top-Up", isBusy: viewModel.busyAction == "reverse-topup") {
                        topupToReverse = row
                    }
                } else {
                    Text(topupDetailText(row))
                    if !row.note.isEmpty {
                        Text(row.note)
                    }
                    FundsDangerButton("Reverse Top-Up", isBusy: viewModel.busyAction == "reverse-topup") {
                        topupToReverse = row
                    }
                }
            }
            .font(.system(size: 14))
            .foregroundStyle(DesignTokens.muted)
        }
    }

    /// The confirmed top-up's detail line: date + what was added
    /// to the fund. Owner, Dec 1, 2026 (F-01): new top-ups never
    /// cover a shortfall — the split is gone — so the detail shows
    /// only what was added. Old rows keep their recorded split.
    private func topupDetailText(_ row: FundTopup) -> String {
        let date = row.createdAt.map { MoneyFormat.displayDay($0) } ?? ""
        let added = "\(MoneyFormat.formatCents(row.fundAddedCents)) added to fund"
        if row.shortfallCoveredCents > 0 {
            return "\(date) · \(MoneyFormat.formatCents(row.shortfallCoveredCents)) covered owed back · \(added) · Owed back after \(MoneyFormat.formatCents(row.shortfallAfterCents))"
        }
        return "\(date) · \(added)"
    }

    /// A fund-ledger CREDIT (build 140, owner Dec 2, 2026 —
    /// Activity restore): money into the fund with no transaction
    /// row and no top-up row — a week-close surplus release, a
    /// weekly set-aside credit, a positive adjustment or reversal.
    /// Green with a "+" prefix under the shared kind rule
    /// (inflowDisplay), like a confirmed top-up. Minimal overview
    /// (label + amount); the full detail — date, note — expands
    /// on tap.
    private func creditRow(_ entry: FundLedgerEntry) -> some View {
        let display = TransactionFormatting.inflowDisplay(cents: entry.amountCents)
        let label: String = {
            switch entry.kind {
            case "release": return "Surplus Released"
            case "set_aside": return "Set Aside"
            case "allowance_transfer": return "From Allowance"
            case "reversal": return "Reversal"
            default: return "Adjustment"
            }
        }()
        return FundsActivityRow {
            HStack(spacing: 4) {
                Text(label)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(DesignTokens.ink)
                    .lineLimit(1)
                Text("·")
                    .foregroundStyle(DesignTokens.muted)
                Text(display.text)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(display.color)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
        } detail: {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(entry.createdAt.map { MoneyFormat.displayDay($0) } ?? "") · \(MoneyFormat.formatCents(entry.amountCents)) added to the fund.")
                if !entry.note.isEmpty {
                    Text(entry.note)
                }
                Text("No transaction row — recorded on the fund only.")
            }
            .font(.system(size: 14))
            .foregroundStyle(DesignTokens.muted)
        }
    }

    /// A fund-ledger 'allocation' (build 40, Nov 16, 2026): money
    /// spent out of the fund directly — "Spend from Fund" or cash
    /// spent out of Savings. The amount is a negative ledger entry;
    /// it shows as a plain (ink) outflow with a "−" prefix — NOT
    /// green (it is money out, not in) and NOT red (it is a planned
    /// fund use, not an over-budget error). Minimal overview (label
    /// + amount); the full detail — date, note — expands on tap.
    private func allocationRow(_ entry: FundLedgerEntry) -> some View {
        FundsActivityRow {
            HStack(spacing: 4) {
                Text(entry.note.hasPrefix("Cash spent") ? "Cash spent" : "Spent from fund")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(DesignTokens.ink)
                    .lineLimit(1)
                Text("·")
                    .foregroundStyle(DesignTokens.muted)
                Text("−\(MoneyFormat.formatCents(-entry.amountCents))")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(DesignTokens.ink)
                    .lineLimit(1)
                    .fixedSize(horizontal: true, vertical: false)
            }
        } detail: {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(entry.createdAt.map { MoneyFormat.displayDay($0) } ?? "") · \(MoneyFormat.formatCents(-entry.amountCents)) taken out of the fund.")
                if !entry.note.isEmpty {
                    Text(entry.note)
                }
                Text("No transaction row — recorded on the fund only.")
            }
            .font(.system(size: 14))
            .foregroundStyle(DesignTokens.muted)
        }
    }
}
