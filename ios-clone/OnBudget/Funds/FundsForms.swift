import SwiftUI
import OnBudgetKit

// MARK: - Add Money (top-up, admin only — spec §9.3)
//
// "Log cash for the fund."
// Manual top-ups simply add to the fund balance. Top-ups never touch
// weekly allowance / spending room / debt math. Admin-only;
// double-tap protection. Build 41 (owner, Nov 17, 2026): the
// "I have already put this money in checking" toggle no longer
// blocks saving — untoggled, the top-up saves as PENDING and counts
// for nothing until it is confirmed on its Activity-feed entry.
// Build 42 (owner, Nov 17, 2026): the old "owed back" split is
// gone — a top-up adds to the fund, full stop; money owed lives on
// the Debt card (Overspent (Past)), not here.

public struct AddMoneyForm: View {
    @ObservedObject public var viewModel: FundsViewModel
    /// Closes the form back to the Funds list (owned by FundsView).
    public var onClose: () -> Void = {}
    /// The fund's display name for the preview/confirm text (e.g.
    /// "Savings") — rename-aware when the caller passes it, as
    /// PayDebtForm does. Nil falls back to "the fund": the
    /// rename-aware name lives in `appState.fundNames`, which this
    /// form cannot reach (build 42, owner Nov 17, 2026).
    public var fundName: String?
    @State private var amountText = ""
    @State private var note = ""
    @State private var confirmed = false
    @State private var fieldError: String?
    @State private var showConfirm = false
    /// Which field holds the keyboard (owner, Nov 30, 2026 —
    /// whole-app audit): the amount field is a decimal pad with
    /// no return key, so the keyboard toolbar's Done button is
    /// the way out. One Bool covers every field in this form —
    /// Done resigns whichever holds it.
    @FocusState private var keyboardFocused: Bool

    public init(viewModel: FundsViewModel, fundName: String? = nil, onClose: @escaping () -> Void = {}) {
        self.viewModel = viewModel
        self.fundName = fundName
        self.onClose = onClose
    }

    private var amountCents: Int? { MoneyFormat.parseDollarsStrict(amountText) }

    private var fundNameText: String { fundName ?? "the fund" }

    private var previewText: String {
        guard let cents = amountCents, cents > 0 else { return "Enter an amount." }
        // Build 42 (owner, Nov 17, 2026): no "owed back" split — a
        // top-up simply adds to the fund. The old topupPreview call
        // is gone: it fed only the removed split text, and the
        // preview now needs nothing but the typed amount. The save
        // logic, RPCs and pending/confirmed behaviour are untouched.
        if confirmed {
            return "Add \(MoneyFormat.formatCents(cents)) to \(fundNameText)."
        }
        return "Add \(MoneyFormat.formatCents(cents)) to \(fundNameText). It will stay pending until you confirm the money is in checking."
    }

    public var body: some View {
        FundsCard {
            VStack(alignment: .leading, spacing: 12) {
                FundsHeading("Add Money")
                // Build 41 (owner, Nov 17, 2026): a top-up may be
                // saved BEFORE the money is in checking — it saves
                // as PENDING until the toggle is confirmed on the
                // entry. The old "log cash already in checking"
                // wording no longer covers both cases.
                FundsMuted("Log cash for the fund.")
                // Build 42 (owner, Nov 17, 2026): full-width Amount,
                // like the Note field below — FundsMoneyField caps
                // at 220px (spec §1.2), which left this field ~1/3
                // wide. Same "$" prefix, same parsing/validation.
                VStack(alignment: .leading, spacing: 4) {
                    FieldLabel("Amount", required: true)
                    DollarTextField(text: $amountText, maxWidth: .infinity, minHeight: 48, focus: $keyboardFocused)
                }
                VStack(alignment: .leading, spacing: 4) {
                    FieldLabel("Note")
                    FundsTextField("", text: $note, focus: $keyboardFocused)
                        .onChange(of: note) { _, newValue in
                            if newValue.count > 120 { note = String(newValue.prefix(120)) }
                        }
                }
                Toggle(isOn: $confirmed) {
                    Text("I have already put this money in checking")
                        .font(.system(size: 15))
                }
                Text(previewText)
                    .font(.system(size: 14))
                    .foregroundStyle(DesignTokens.muted)
                if let fieldError {
                    FundsErrorBox(fieldError)
                }
                // Build 70, item 5 (owner, Nov 24, 2026): the
                // Cancel button is gone — the back button above
                // the form closes it without saving, so Cancel
                // was a redundant way out.
                FundsPrimaryButton("Save Top-Up", isBusy: viewModel.busyAction == "topup") {
                    saveTapped()
                }
                FundsMuted("Log each deposit only once.")
            }
        }
        // Build 37 (owner, Nov 16, 2026): a CENTERED alert, not a
        // confirmationDialog — on iPad a confirmationDialog is a
        // popover anchored at the top of the screen (same fix as the
        // Clear Debt confirm). An .alert is centred on iPhone and
        // iPad alike.
        .alert(
            "Save Top-Up",
            isPresented: $showConfirm
        ) {
            Button(TitleCase.apply(to: "Save Top-Up")) {
                Task {
                    // On success the form clears AND closes back to
                    // the Funds list with the success toast (owner
                    // decision #9); on failure the typed input stays
                    // put beside the error. The in-flight double-tap
                    // guard lives in addTopup itself.
                    if await viewModel.addTopup(amountCents: amountCents ?? 0, note: note.trimmingCharacters(in: .whitespaces), confirmed: confirmed) {
                        amountText = ""
                        note = ""
                        confirmed = false
                        fieldError = nil
                        onClose()
                    }
                }
            }
            Button(TitleCase.apply(to: "Cancel"), role: .cancel) {}
        } message: {
            Text(previewText)
        }
        .toolbar {
            // Keyboard Done (owner, Nov 13, 2026 — the Filters
            // rule): the amount field is a decimal pad with no
            // return key — this button resigns whichever field
            // holds it, so Save Top-Up is never stuck behind the
            // keyboard with no way out.
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { keyboardFocused = false }
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(DesignTokens.primary)
            }
        }
    }

    private func saveTapped() {
        guard let cents = amountCents, cents > 0 else {
            fieldError = "Enter a valid amount."
            return
        }
        // Build 41 (owner, Nov 17, 2026): the toggle no longer
        // BLOCKS saving — without it the top-up saves as PENDING
        // and counts for nothing until it is confirmed on the
        // entry in the Activity feed. The old red "Confirm you
        // have already put this money in checking." error is gone.
        fieldError = nil
        showConfirm = true
    }
}

// MARK: - Pay Carried Debt from Extra Fund (admin only, build 29)
//
// Mirrors the fund-spending form: amount + note + confirmation dialog.
// The server refuses an amount over the remaining debt (never
// silently partial) and returns the debt left after the payment.
// Owner, Dec 1, 2026 (Savings is a spending fund): paying from
// Savings is a cap reduction — it refuses when the amount exceeds
// the REMAINING cap (Cap − Spent). The old "Fund Is Short"
// typed-reason override sheet is gone: it would let a payment
// exceed the remaining cap, which the guard forbids.

public struct PayDebtForm: View {
    @ObservedObject public var viewModel: FundsViewModel
    /// The funds' CURRENT display names (e.g. "Savings" /
    /// "Overspent (Past)" when renamed) — button labels and the
    /// heading read them, never hardcoded defaults (build 41).
    public let fundName: String
    public let debtName: String
    /// Closes the form back to the Funds list (owned by FundsView).
    public var onClose: () -> Void = {}
    @State private var amountText = ""
    @State private var note = ""
    @State private var fieldError: String?
    /// The pending confirm IS the presentation state (Dec 17,
    /// 2026 popup audit): a boolean flag set in the same tap as
    /// the amount can capture the old nil amount.
    @State private var pendingConfirm: PendingCentsConfirm?
    /// Which field holds the keyboard (owner, Nov 30, 2026 —
    /// whole-app audit): the amount field is a decimal pad with
    /// no return key, so the keyboard toolbar's Done button is
    /// the way out. One Bool covers every field in this form —
    /// Done resigns whichever holds it.
    @FocusState private var keyboardFocused: Bool

    public init(viewModel: FundsViewModel, fundName: String, debtName: String, onClose: @escaping () -> Void = {}) {
        self.viewModel = viewModel
        self.fundName = fundName
        self.debtName = debtName
        self.onClose = onClose
    }

    private var amountCents: Int? { MoneyFormat.parseDollarsStrict(amountText) }

    /// The preview line: what leaves the fund and what the
    /// debt becomes. Client-side only — the server's remaining debt
    /// (returned by the RPC) is authoritative.
    private var previewText: String? {
        guard let cents = amountCents, cents > 0,
              let debt = viewModel.debtBalanceCents else { return nil }
        return "\(MoneyFormat.formatCents(cents)) leaves the \(fundName), debt becomes \(MoneyFormat.formatCents(max(0, debt - cents)))."
    }

    public var body: some View {
        FundsCard {
            VStack(alignment: .leading, spacing: 12) {
                FundsHeading("Pay \(debtName) from \(fundName)")
                FundsMuted("Lowers the \(debtName) and the \(fundName) balance.")
                FundsMoneyField("Amount", text: $amountText, focus: $keyboardFocused)
                VStack(alignment: .leading, spacing: 4) {
                    FieldLabel("Note")
                    FundsTextField("", text: $note, focus: $keyboardFocused)
                }
                if let previewText {
                    FundsMuted(previewText)
                }
                if let fieldError {
                    FundsErrorBox(fieldError)
                }
                // Build 70, item 5 (owner, Nov 24, 2026): the
                // Cancel button is gone — the back button above
                // the form closes it without saving, so Cancel
                // was a redundant way out.
                FundsPrimaryButton("Pay \(debtName)") {
                    guard let cents = amountCents, cents > 0 else {
                        fieldError = "Enter a valid amount."
                        return
                    }
                    if let debt = viewModel.debtBalanceCents, cents > debt {
                        fieldError = "That is more than the \(MoneyFormat.formatCents(debt)) debt left."
                        return
                    }
                    // Owner, Dec 1, 2026: Pay from Savings refuses
                    // when the amount exceeds the remaining cap
                    // (Cap − Spent) — checked here for immediate
                    // feedback, and again in the view model before
                    // the RPC runs.
                    if cents > viewModel.savingsRemainingCents {
                        fieldError = "That is more than the \(MoneyFormat.formatCents(viewModel.savingsRemainingCents)) left in \(fundName)."
                        return
                    }
                    fieldError = nil
                    pendingConfirm = PendingCentsConfirm(cents: cents)
                }
            }
        }
        // Build 37 (owner, Nov 16, 2026): a CENTERED alert, not a
        // confirmationDialog — on iPad a confirmationDialog is a
        // popover anchored at the top of the screen (same fix as the
        // Clear Debt confirm). An .alert is centred on iPhone and
        // iPad alike.
        .alert(
            "Pay \(debtName) from \(fundName)",
            isPresented: Binding(
                get: { pendingConfirm != nil },
                set: { if !$0 { pendingConfirm = nil } }
            ),
            presenting: pendingConfirm
        ) { confirm in
            Button(TitleCase.apply(to: "Pay \(debtName)")) {
                Task { await record(cents: confirm.cents) }
            }
            Button(TitleCase.apply(to: "Cancel"), role: .cancel) {}
        } message: { confirm in
            Text(previewText ?? "Pay \(MoneyFormat.formatCents(confirm.cents)) toward the carried debt?")
        }
        .toolbar {
            // Keyboard Done (owner, Nov 13, 2026 — the Filters
            // rule): the amount field is a decimal pad with no
            // return key — this button resigns whichever field
            // holds it, so the pay button is never stuck behind
            // the keyboard with no way out.
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { keyboardFocused = false }
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(DesignTokens.primary)
            }
        }
    }

    private func record(cents: Int) async {
        do {
            // No override reason, ever: Pay from Savings refuses
            // when the amount exceeds the remaining cap (owner,
            // Dec 1, 2026) — the override path would defeat that
            // guard, so every failure is a plain alert.
            _ = try await viewModel.payDebtFromFund(amountCents: cents, note: note.trimmingCharacters(in: .whitespaces), overrideReason: nil)
            amountText = ""
            note = ""
        } catch let error as OnBudgetError {
            viewModel.alertTitle = "Could Not Pay \(debtName)"
            viewModel.alertMessage = error.displayMessage
        } catch {
            viewModel.alertTitle = "Could Not Pay \(debtName)"
            viewModel.alertMessage = OnBudgetError.displayMessage(for: error)
        }
    }
}

// MARK: - Pay debt from this week's allowance (owner, Dec 2, 2026)
//
// Allowance as a funding source, item 1: pay the carried debt
// down from THIS WEEK'S allowance instead of the fund. The money
// leaves the week's allowance (Available drops by the amount)
// and the debt drops by the same amount. Modeled on PayDebtForm:
// the amount field, a note, a preview, and a centered
// confirmation alert. The cap is visible — this week's Available
// is shown above the field — and the form refuses above the
// remaining debt or above this week's Available (the view model
// checks again, and the RPC refuses above either, plus its
// server-side capacity ceiling).

public struct PayDebtFromAllowanceForm: View {
    @ObservedObject public var viewModel: FundsViewModel
    /// The debt's CURRENT display name (e.g. "Overspent (Past)"
    /// when renamed) — the heading and buttons read it, never a
    /// hardcoded default (build 41).
    public let debtName: String
    /// Closes the form back to the Funds list (owned by FundsView).
    public var onClose: () -> Void = {}
    @State private var amountText = ""
    @State private var note = ""
    @State private var fieldError: String?
    /// The pending confirm IS the presentation state (Dec 17,
    /// 2026 popup audit): a boolean flag set in the same tap as
    /// the amount can capture the old nil amount.
    @State private var pendingConfirm: PendingCentsConfirm?
    @FocusState private var keyboardFocused: Bool

    public init(viewModel: FundsViewModel, debtName: String, onClose: @escaping () -> Void = {}) {
        self.viewModel = viewModel
        self.debtName = debtName
        self.onClose = onClose
    }

    private var amountCents: Int? { MoneyFormat.parseDollarsStrict(amountText) }

    private var availableCents: Int? { viewModel.debtWeek?.availableCents }

    /// What's already been paid toward the debt out of this
    /// week's allowance (owner, Dec 3, 2026 — FIX 9, split
    /// per-destination Dec 3, 2026 — FD-A7): the amount is
    /// ADDITIONAL, so the form shows the running total before the
    /// user picks a new amount. The split comes from
    /// `allowanceToFundCents` — the fund transfers inside the
    /// combined `allowanceOutCents` — so the debt figure is
    /// allowance-out minus transfers, the same figure the Weekly
    /// sheet's "From Allowance" row shows. On an old server
    /// (no transfers figure) the split is unknown and the line
    /// falls back to the combined total, saying so.
    private var alreadyPaidToDebtCents: Int? {
        guard let week = viewModel.debtWeek, let transfers = week.allowanceToFundCents else { return nil }
        return week.allowanceOutCents - min(max(transfers, 0), week.allowanceOutCents)
    }

    /// The per-destination total for the preview/confirm lines —
    /// debt-only when the split is known, the combined total on
    /// an old server.
    private var alreadyMovedCents: Int {
        alreadyPaidToDebtCents ?? viewModel.debtWeek?.allowanceOutCents ?? 0
    }

    /// The preview line: what leaves the week's allowance and what
    /// the debt becomes. Client-side only — the server's remaining
    /// debt (returned by the RPC) is authoritative.
    private var previewText: String? {
        guard let cents = amountCents, cents > 0,
              let debt = viewModel.debtBalanceCents else { return nil }
        let base = "\(MoneyFormat.formatCents(cents)) more leaves this week's allowance, debt becomes \(MoneyFormat.formatCents(max(0, debt - cents)))"
        if alreadyMovedCents > 0 {
            if alreadyPaidToDebtCents != nil {
                return base + " (already paid \(MoneyFormat.formatCents(alreadyMovedCents)) toward \(debtName) this week)."
            }
            return base + " (already moved \(MoneyFormat.formatCents(alreadyMovedCents)) this week)."
        }
        return base + "."
    }

    /// The confirm line: the amount is ADDITIONAL — "$X more" on
    /// top of what already moved out of this week's allowance
    /// (owner, Dec 3, 2026 — FIX 9). The total is the week's
    /// debt payments from the allowance after this tap, the same
    /// figure the Weekly sheet's "From Allowance" row sums (or
    /// the combined total on an old server).
    private func confirmText(cents pending: Int) -> String? {
        guard pending > 0 else { return nil }
        if alreadyPaidToDebtCents != nil {
            return "Pay \(MoneyFormat.formatCents(pending)) more toward \(debtName)? \(MoneyFormat.formatCents(alreadyMovedCents + pending)) total paid toward \(debtName) this week."
        }
        return "Pay \(MoneyFormat.formatCents(pending)) more toward \(debtName)? \(MoneyFormat.formatCents(alreadyMovedCents + pending)) total this week."
    }

    public var body: some View {
        FundsCard {
            VStack(alignment: .leading, spacing: 12) {
                FundsHeading("Pay \(debtName) from Allowance")
                FundsMuted("Lowers the \(debtName) and this week's allowance.")
                if let availableCents {
                    FundsMuted("This week's allowance: \(MoneyFormat.formatCents(availableCents)).")
                }
                if alreadyMovedCents > 0 {
                    if alreadyPaidToDebtCents != nil {
                        FundsMuted("Already paid \(MoneyFormat.formatCents(alreadyMovedCents)) toward \(debtName) from this week's allowance.")
                    } else {
                        FundsMuted("Already moved \(MoneyFormat.formatCents(alreadyMovedCents)) from this week's allowance.")
                    }
                }
                FundsMoneyField("Additional amount", text: $amountText, focus: $keyboardFocused)
                VStack(alignment: .leading, spacing: 4) {
                    FieldLabel("Note")
                    FundsTextField("", text: $note, focus: $keyboardFocused)
                }
                if let previewText {
                    FundsMuted(previewText)
                }
                if let fieldError {
                    FundsErrorBox(fieldError)
                }
                FundsPrimaryButton("Pay \(debtName)") {
                    guard let cents = amountCents, cents > 0 else {
                        fieldError = "Enter a valid amount."
                        return
                    }
                    if let debt = viewModel.debtBalanceCents, cents > debt {
                        fieldError = "That is more than the \(MoneyFormat.formatCents(debt)) debt left."
                        return
                    }
                    if let availableCents, cents > availableCents {
                        fieldError = "That is more than the \(MoneyFormat.formatCents(availableCents)) left in this week's allowance."
                        return
                    }
                    fieldError = nil
                    pendingConfirm = PendingCentsConfirm(cents: cents)
                }
            }
        }
        .alert(
            "Pay \(debtName) from Allowance",
            isPresented: Binding(
                get: { pendingConfirm != nil },
                set: { if !$0 { pendingConfirm = nil } }
            ),
            presenting: pendingConfirm
        ) { confirm in
            Button(TitleCase.apply(to: "Pay \(debtName)")) {
                Task { await record(cents: confirm.cents) }
            }
            Button(TitleCase.apply(to: "Cancel"), role: .cancel) {}
        } message: { confirm in
            Text(confirmText(cents: confirm.cents) ?? previewText ?? "Pay \(MoneyFormat.formatCents(confirm.cents)) toward the carried debt?")
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { keyboardFocused = false }
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(DesignTokens.primary)
            }
        }
    }

    private func record(cents: Int) async {
        do {
            _ = try await viewModel.payDebtFromAllowance(amountCents: cents, note: note.trimmingCharacters(in: .whitespaces))
            amountText = ""
            note = ""
        } catch let error as OnBudgetError {
            viewModel.alertTitle = "Could Not Pay \(debtName)"
            viewModel.alertMessage = error.displayMessage
        } catch {
            viewModel.alertTitle = "Could Not Pay \(debtName)"
            viewModel.alertMessage = OnBudgetError.displayMessage(for: error)
        }
    }
}

// MARK: - Add to Extra Spending from this week's allowance (owner, Dec 2, 2026)
//
// Allowance as a funding source, item 2: a ONE-TIME transfer from
// this week's allowance into the Extra Spending fund. Unlike the
// weekly set-aside (which lands at the week close), this credits
// the fund IMMEDIATELY and drops this week's Available
// immediately. Modeled on PayDebtForm: the amount field, a note,
// a preview, and a centered confirmation dialog
// (appConfirmDialog — solid brand-blue primary + tertiary-outline
// Cancel, per the Dec 7 two-button rule; a fullScreenCover, so it
// stays centered on iPad like the old .alert it replaced). The cap is
// visible — this week's Available is shown above the field —
// and the form refuses above it (the view model checks again,
// and the RPC refuses above it, plus its server-side capacity
// ceiling).

public struct AddFromAllowanceForm: View {
    @ObservedObject public var viewModel: FundsViewModel
    /// The fund's CURRENT display name (e.g. "Extra Spending"
    /// when renamed) — the heading and buttons read it, never a
    /// hardcoded default (build 41).
    public let fundName: String
    /// Closes the form back to the Funds list (owned by FundsView).
    public var onClose: () -> Void = {}
    @State private var amountText = ""
    @State private var note = ""
    @State private var fieldError: String?
    /// The pending confirm IS the presentation state (Dec 17,
    /// 2026 popup audit): a boolean flag set in the same tap as
    /// the amount can capture the old nil amount.
    @State private var pendingConfirm: PendingCentsConfirm?
    @FocusState private var keyboardFocused: Bool

    public init(viewModel: FundsViewModel, fundName: String, onClose: @escaping () -> Void = {}) {
        self.viewModel = viewModel
        self.fundName = fundName
        self.onClose = onClose
    }

    private var amountCents: Int? { MoneyFormat.parseDollarsStrict(amountText) }

    private var availableCents: Int? { viewModel.debtWeek?.availableCents }

    /// What's already been moved to the fund out of this week's
    /// allowance (owner, Dec 3, 2026 — FIX 9, split
    /// per-destination Dec 3, 2026 — FD-A7): the amount is
    /// ADDITIONAL, so the form shows the running total before the
    /// user picks a new amount. The split comes from
    /// `allowanceToFundCents` — the fund transfers inside the
    /// combined `allowanceOutCents` — so the fund figure is the
    /// transfers themselves, the same figure the Weekly sheet's
    /// Set Aside row notes as "already moved". On an old server
    /// (no transfers figure) the split is unknown and the line
    /// falls back to the combined total, saying so.
    private var alreadyMovedToFundCents: Int? {
        guard let week = viewModel.debtWeek, let transfers = week.allowanceToFundCents else { return nil }
        return min(max(transfers, 0), week.allowanceOutCents)
    }

    /// The per-destination total for the preview/confirm lines —
    /// fund-only when the split is known, the combined total on
    /// an old server.
    private var alreadyMovedCents: Int {
        alreadyMovedToFundCents ?? viewModel.debtWeek?.allowanceOutCents ?? 0
    }

    /// The preview line: what leaves the week's allowance and what
    /// the fund gains. Client-side only — the server's remaining
    /// Available (returned by the RPC) is authoritative.
    private var previewText: String? {
        guard let cents = amountCents, cents > 0 else { return nil }
        let base = "\(MoneyFormat.formatCents(cents)) more leaves this week's allowance, \(fundName) gains \(MoneyFormat.formatCents(cents))"
        if alreadyMovedCents > 0 {
            if alreadyMovedToFundCents != nil {
                return base + " (already moved \(MoneyFormat.formatCents(alreadyMovedCents)) to \(fundName) this week)."
            }
            return base + " (already moved \(MoneyFormat.formatCents(alreadyMovedCents)) this week)."
        }
        return base + "."
    }

    /// The confirm line: the amount is ADDITIONAL — "$X more" on
    /// top of what already moved out of this week's allowance
    /// (owner, Dec 3, 2026 — FIX 9). The total is the week's
    /// transfers to the fund after this tap, the same figure the
    /// Weekly sheet's Set Aside row notes as "already moved" (or
    /// the combined total on an old server).
    private func confirmText(cents pending: Int) -> String? {
        guard pending > 0 else { return nil }
        if alreadyMovedToFundCents != nil {
            return "Add \(MoneyFormat.formatCents(pending)) more to \(fundName)? \(MoneyFormat.formatCents(alreadyMovedCents + pending)) total moved to \(fundName) this week."
        }
        return "Add \(MoneyFormat.formatCents(pending)) more to \(fundName)? \(MoneyFormat.formatCents(alreadyMovedCents + pending)) total this week."
    }

    public var body: some View {
        FundsCard {
            VStack(alignment: .leading, spacing: 12) {
                FundsHeading("Add to \(fundName) from Allowance")
                FundsMuted("Moves money from this week's allowance into \(fundName) right away.")
                if let availableCents {
                    FundsMuted("This week's allowance: \(MoneyFormat.formatCents(availableCents)).")
                }
                if alreadyMovedCents > 0 {
                    if alreadyMovedToFundCents != nil {
                        FundsMuted("Already moved \(MoneyFormat.formatCents(alreadyMovedCents)) to \(fundName) from this week's allowance.")
                    } else {
                        FundsMuted("Already moved \(MoneyFormat.formatCents(alreadyMovedCents)) from this week's allowance.")
                    }
                }
                FundsMoneyField("Additional amount", text: $amountText, focus: $keyboardFocused)
                VStack(alignment: .leading, spacing: 4) {
                    FieldLabel("Note")
                    FundsTextField("", text: $note, focus: $keyboardFocused)
                }
                if let previewText {
                    FundsMuted(previewText)
                }
                if let fieldError {
                    FundsErrorBox(fieldError)
                }
                FundsPrimaryButton("Add to \(fundName)") {
                    guard let cents = amountCents, cents > 0 else {
                        fieldError = "Enter a valid amount."
                        return
                    }
                    if let availableCents, cents > availableCents {
                        fieldError = "That is more than the \(MoneyFormat.formatCents(availableCents)) left in this week's allowance."
                        return
                    }
                    fieldError = nil
                    pendingConfirm = PendingCentsConfirm(cents: cents)
                }
            }
        }
        .appConfirmDialog(item: $pendingConfirm) { confirm in
            AppConfirmDialog.Config(
                title: "Add to \(fundName) from Allowance",
                message: confirmText(cents: confirm.cents) ?? previewText ?? "Add \(MoneyFormat.formatCents(confirm.cents)) to \(fundName)?",
                primaryTitle: "Add to \(fundName)",
                tone: .primary,
                secondaryTitle: "Cancel",
                onPrimary: {
                    Task { await record(cents: confirm.cents) }
                }
            )
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { keyboardFocused = false }
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(DesignTokens.primary)
            }
        }
    }

    private func record(cents: Int) async {
        do {
            _ = try await viewModel.addToFundFromAllowance(amountCents: cents, note: note.trimmingCharacters(in: .whitespaces))
            amountText = ""
            note = ""
        } catch let error as OnBudgetError {
            viewModel.alertTitle = "Could Not Add to \(fundName)"
            viewModel.alertMessage = error.displayMessage
        } catch {
            viewModel.alertTitle = "Could Not Add to \(fundName)"
            viewModel.alertMessage = OnBudgetError.displayMessage(for: error)
        }
    }
}

// MARK: - Debt management: Clear + Adjust in ONE sheet (build 70)
//
// Owner, Nov 24, 2026: the "Edit Overspent (Past)" screen was
// confusing — TWO redundant fields ("Amount to Add" and "New Total
// Overspent (Past)"), each with its own Note, on a separate screen
// from Clear Debt. This ONE sheet replaces BOTH the old Clear Debt
// form and the Edit Debt sheet: the debt is managed in one place,
// titled with the plain word "Debt" (the owner named the flow
// "Debt"; the "Edit Overspent (Past)" name is gone — the sheet's
// title and buttons read "Debt", not the fund's stored display
// name, by the owner's explicit rename). A mode slider (the
// unified slider) offers:
//   - Clear Debt: write off part or all of the debt — the slider,
//     % buttons and amount field from the old Clear form. No money
//     moves; the amount is recorded in the activity log.
//   - Adjust Debt: correct the total when the real debt differs
//     from the app's calculated weeks total (e.g. after a cash
//     payment). The server stores the delta (set_debt).
// ONE amount field (its meaning follows the mode) and ONE Note
// field, shared. The confirm is a centered .alert (the Clear Debt
// precedent, build 37). No Cancel button — the form is inline on
// the Funds page with a back button above it (build 70, item 5:
// the back button IS the cancel). Setting the debt to $0 is not
// offered in Adjust — that is Clear Debt.
// The debt math and the ledger are untouched (build 69, item 1);
// this is the management UI only.
public struct DebtManagementSheet: View {
    public enum Mode: Hashable {
        case clear
        case adjust
    }

    @ObservedObject public var viewModel: FundsViewModel
    /// The fund's display name (Dec 17, 2026): the demo reads
    /// "Overspent (Past)" everywhere, this sheet included.
    public let debtName: String
    public let initialMode: Mode
    /// Closes the form back to the Funds list (owned by FundsView).
    public var onClose: () -> Void = {}

    @State private var mode: Mode
    @State private var amountCents = 0
    @State private var amountText = "0"
    @State private var note = ""
    /// The pending change IS the presentation state (Dec 17,
    /// 2026 popup audit — no boolean flag beside the data).
    @State private var pending: PendingChange?
    /// iPad (build 37, owner Nov 16, 2026): the % and action
    /// buttons are larger/taller on the tablet form factor.
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    private var isIPad: Bool { horizontalSizeClass == .regular }

    public init(viewModel: FundsViewModel, debtName: String = "Overspent (Past)", initialMode: Mode = .clear, onClose: @escaping () -> Void = {}) {
        self.viewModel = viewModel
        self.debtName = debtName
        self.initialMode = initialMode
        self._mode = State(initialValue: initialMode)
        self.onClose = onClose
    }

    private struct PendingChange: Identifiable {
        let id = UUID()
        let mode: Mode
        let cents: Int
        let note: String
    }

    private var debtCents: Int? { viewModel.debtBalanceCents }
    private var debtDollars: Double { Double(debtCents ?? 0) / 100 }
    private var currentCents: Int { debtCents ?? 0 }

    /// The slider's value in dollars, two-way bound to
    /// `amountCents` (Clear mode only — the Adjust field writes
    /// `amountCents` directly). Same clamping as the old Clear
    /// form (build 37): after a full clear `refresh()` drops the
    /// debt to $0 while this form is still open, and an unclamped
    /// value outside a range that has collapsed to 0...0 is a
    /// degenerate Slider state — the getter CLAMPS to the current
    /// debt so the re-render in between never hands the Slider an
    /// out-of-range value.
    private var sliderDollars: Binding<Double> {
        Binding(
            get: { min(max(Double(amountCents) / 100, 0), debtDollars) },
            set: { newValue in
                amountCents = Int((newValue * 100).rounded())
                amountText = dollarsText(amountCents)
            }
        )
    }

    /// Plain dollars for the field (`parseDollarsStrict` takes no
    /// commas or $): whole dollars bare, cents with two decimals.
    private func dollarsText(_ cents: Int) -> String {
        if cents % 100 == 0 { return "\(cents / 100)" }
        return String(format: "%.2f", Double(cents) / 100)
    }

    private func setAmount(_ cents: Int) {
        let debt = debtCents ?? 0
        amountCents = min(max(cents, 0), debt)
        amountText = dollarsText(amountCents)
    }

    private var remainingCents: Int? {
        guard let debt = debtCents else { return nil }
        return max(0, debt - amountCents)
    }

    /// The confirm only renders for a valid amount (no greyed-out
    /// buttons, owner Nov 13): Clear needs an amount above $0;
    /// Adjust needs a total above $0 that differs from the
    /// current balance (the server refuses a zero delta, and $0
    /// is Clear Debt's job).
    private var isConfirmValid: Bool {
        switch mode {
        case .clear: return amountCents > 0
        case .adjust: return amountCents > 0 && amountCents != currentCents
        }
    }

    private var confirmLabel: String {
        switch mode {
        case .clear: return "Clear \(MoneyFormat.formatCents(amountCents))"
        case .adjust: return "Set \(debtName) to \(MoneyFormat.formatCents(amountCents))"
        }
    }

    private var confirmTitle: String {
        mode == .clear ? "Clear \(debtName)" : "Adjust \(debtName)"
    }

    public var body: some View {
        FundsCard {
            VStack(alignment: .leading, spacing: 12) {
                FundsHeading(debtName)
                // Mode choice — the unified slider (one track,
                // sliding thumb), like the Tzedaka and Adjust
                // Budget sheets. Switching modes clears the
                // amount: its meaning follows the mode (an amount
                // to clear vs a new total), so a Clear amount must
                // never carry into Adjust.
                SquarishPicker(
                    [(Mode.clear, "Clear \(debtName)"), (Mode.adjust, "Adjust \(debtName)")],
                    selection: $mode
                )
                if let debt = debtCents {
                    if mode == .clear {
                        FundsMoneyField("Amount to Clear", text: $amountText)
                            .onChange(of: amountText) { _, newValue in
                                // Typing moves the slider. A value
                                // that does not parse yet (mid-type)
                                // leaves the slider where it was.
                                if let cents = MoneyFormat.parseDollarsStrict(newValue) {
                                    amountCents = min(max(cents, 0), debt)
                                }
                            }
                        // The range is never zero-width (build 37 —
                        // see sliderDollars): at $0 debt the range is
                        // 0...0.01, not 0...0.
                        Slider(value: sliderDollars, in: 0...max(debtDollars, 0.01), step: 0.01)
                            .tint(DesignTokens.primary)
                        HStack {
                            Text("$0")
                                .font(.system(size: 13))
                                .foregroundStyle(DesignTokens.muted)
                            Spacer()
                            Text(MoneyFormat.formatCents(debt))
                                .font(.system(size: 13))
                                .foregroundStyle(DesignTokens.muted)
                        }
                        HStack(spacing: 8) {
                            // Build 37 (owner, Nov 16, 2026): a 100%
                            // button joins 10 / 25 / 50 / 75% — one tap
                            // clears the full debt instead of sliding to
                            // the end.
                            ForEach([10, 25, 50, 75, 100], id: \.self) { pct in
                                FundsSmallTertiaryButton("\(pct)%", isLarge: isIPad) {
                                    setAmount((debt * pct) / 100)
                                }
                            }
                        }
                        if amountCents > 0, let remaining = remainingCents {
                            FundsBreakdownRow("Remaining \(debtName)", value: MoneyFormat.formatCents(remaining))
                        } else {
                            FundsMuted("Drag the slider or type an amount.")
                        }
                    } else {
                        // Adjust — ONE amount field: the corrected
                        // TOTAL (not an amount to add). A correction
                        // can be larger than the current balance, so
                        // there is no upper clamp, only a floor at $0.
                        FundsMoneyField("New Total", text: $amountText)
                            .onChange(of: amountText) { _, newValue in
                                if let cents = MoneyFormat.parseDollarsStrict(newValue) {
                                    amountCents = max(cents, 0)
                                }
                            }
                    }
                    // ONE Note field, shared by both modes.
                    VStack(alignment: .leading, spacing: 4) {
                        FieldLabel("Note")
                        FundsTextField("", text: $note)
                            .onChange(of: note) { _, newValue in
                                if newValue.count > 120 { note = String(newValue.prefix(120)) }
                            }
                    }
                    if isConfirmValid {
                        FundsPrimaryButton(confirmLabel, isLarge: isIPad) {
                            pending = PendingChange(mode: mode, cents: amountCents, note: note.trimmingCharacters(in: .whitespaces))
                        }
                    }
                } else if let error = viewModel.debtError {
                    FundsErrorBox(error)
                } else {
                    // Loading mandate (owner, Nov 26, 2026): the
                    // old single 200x16 block stood in for the
                    // whole form (mode picker + amount field +
                    // slider + note + confirm), so the form jumped
                    // from one thin line to full height when the
                    // debt loaded. Skeletons shaped like the form
                    // hold its space instead.
                    VStack(alignment: .leading, spacing: 12) {
                        SkeletonBlock(height: 52)
                        SkeletonBlock(height: 52)
                        SkeletonBlock(height: 48)
                        SkeletonBlock(height: 56, cornerRadius: 10)
                    }
                }
            }
        }
        .onChange(of: mode) { _, _ in
            amountCents = 0
            amountText = "0"
        }
        // Build 37 (owner, Nov 16, 2026): a CENTERED alert, not a
        // confirmationDialog — on iPad a confirmationDialog is a
        // popover anchored at the top of the screen, and the owner
        // reported the Clear Debt confirm floating up there. An
        // .alert is centred on iPhone and iPad alike. The bottom
        // success toast is untouched.
        .alert(
            confirmTitle,
            isPresented: Binding(
                get: { pending != nil },
                set: { if !$0 { pending = nil } }
            ),
            presenting: pending
        ) { change in
            // Owner, Nov 29, 2026: clearing is destructive, so its
            // confirm inside this sheet is the red destructive
            // button; Adjust's confirm stays the default blue.
            // The presented change is passed in, never re-read
            // from state: dismissal nils `pending` before the
            // button's Task runs (the ClosedWeekGuard race).
            Button(TitleCase.apply(to: confirmLabel), role: change.mode == .clear ? .destructive : nil) {
                Task {
                    let ok: Bool
                    if change.mode == .clear {
                        ok = await viewModel.clearDebt(amountCents: change.cents, note: change.note)
                    } else {
                        ok = await viewModel.setDebt(amountCents: change.cents, note: change.note)
                    }
                    if ok { onClose() }
                }
            }
            Button(TitleCase.apply(to: "Cancel"), role: .cancel) {}
        } message: { change in
            if change.mode == .clear {
                Text("Write off \(MoneyFormat.formatCents(change.cents)) of the Debt? \(MoneyFormat.formatCents(max(0, currentCents - change.cents))) will remain. No money moves.")
            } else {
                Text("Set Debt to \(MoneyFormat.formatCents(change.cents))? This replaces the current \(MoneyFormat.formatCents(currentCents)).")
            }
        }
    }
}

// MARK: - Rename Fund (admin only, build 37)
//
// Rename a fund (owner, Nov 16, 2026): renaming was a confirmed rule
// (Nov 15) but never built — the owner asked how to rename the
// funds. The editor is a sheet with one field, pre-filled with the
// current name, + Save / Cancel at the build-36 editor sizing
// (17pt, proper height). The name is stored exactly as typed (no
// Title Case forcing) via the `set_fund_name` RPC
// (supabase/fund-names.sql), per household, so it persists and syncs
// — the caller updates the shared `appState.fundNames`, the ONE
// source every view reads from, so the new name updates everywhere
// (Funds, Home, Transactions filters, buttons, widget). An empty
// name resets that fund to its default. Admin-only: the Rename
// button that opens this sheet is hidden for non-admins.
//
// Build 41 (owner, Nov 16, 2026 — customizable fund icons): the
// same sheet also picks the fund's ICON. An Icon section shows the
// picker grid (FundIconOptions.all); the pick saves with the name
// via the `set_fund_icon` RPC (supabase/fund-icons.sql) and the
// caller updates the shared `appState.fundIcons`, so the new icon
// updates everywhere the fund's header shows (Funds, Home). An
// empty pick resets that fund to its default icon.

/// The icon picker options live in the kit (FundIconOptions) so
/// the test suite can pin them; the sheet below renders the grid.

public struct RenameFundSheet: View {
    public let section: FundSectionID
    /// The name to show, pre-filled (the current display name —
    /// custom when set, else the default).
    public let currentName: String
    /// The stored custom icon ("" when none — the default icon
    /// shows). Pre-fills the picker selection.
    public let currentIcon: String
    /// The fund's current Home prominence (build 46 — the simpler
    /// Home, owner Nov 18, 2026). Pre-fills the picker selection.
    public let currentProminence: FundProminence
    /// Whether the fund is hidden from Home (build 47 — owner Nov
    /// 19, 2026). Only Savings and Overspent (Past) can be hidden;
    /// Spending and Tzedaka are built in and always false here.
    /// Pre-fills the Show on Home toggle.
    public let currentHidden: Bool
    @ObservedObject public var viewModel: FundsViewModel
    /// Called with the household's updated fund_names map on a
    /// successful save, so the caller refreshes the shared source.
    public var onSaved: ([String: String]) -> Void
    /// Called with the household's updated fund_icons map on a
    /// successful icon save, so the caller refreshes the shared
    /// source.
    public var onIconsSaved: ([String: String]) -> Void
    /// Called with the household's updated fund_prominence map on
    /// a successful prominence save, so the caller refreshes the
    /// shared source (build 46).
    public var onProminenceSaved: ([String: String]) -> Void
    /// Called with the household's updated fund_hidden map on a
    /// successful hide/show save, so the caller refreshes the
    /// shared source (build 47).
    public var onHiddenSaved: ([String: Bool]) -> Void
    public var onClose: () -> Void
    @State private var nameText: String
    /// The picked icon ("" = the default icon for this fund).
    @State private var selectedIcon: String
    /// The picked Home prominence (build 46).
    @State private var selectedProminence: FundProminence
    /// Show this fund on Home (build 47 — only Savings and
    /// Overspent (Past) get the toggle; Spending and Tzedaka are
    /// built in and this stays on).
    @State private var showOnHome: Bool
    @State private var fieldError: String?

    public init(
        section: FundSectionID,
        currentName: String,
        currentIcon: String = "",
        currentProminence: FundProminence,
        currentHidden: Bool = false,
        viewModel: FundsViewModel,
        onSaved: @escaping ([String: String]) -> Void,
        onIconsSaved: @escaping ([String: String]) -> Void = { _ in },
        onProminenceSaved: @escaping ([String: String]) -> Void = { _ in },
        onHiddenSaved: @escaping ([String: Bool]) -> Void = { _ in },
        onClose: @escaping () -> Void = {}
    ) {
        self.section = section
        self.currentName = currentName
        self.currentIcon = currentIcon
        self.currentProminence = currentProminence
        self.currentHidden = currentHidden
        self.viewModel = viewModel
        self.onSaved = onSaved
        self.onIconsSaved = onIconsSaved
        self.onProminenceSaved = onProminenceSaved
        self.onHiddenSaved = onHiddenSaved
        self.onClose = onClose
        self._nameText = State(initialValue: currentName)
        self._selectedIcon = State(initialValue: currentIcon)
        self._selectedProminence = State(initialValue: currentProminence)
        self._showOnHome = State(initialValue: !currentHidden)
    }

    /// The icon the grid highlights: the pick, or the fund's
    /// default when nothing custom is picked.
    private var effectiveIcon: String {
        selectedIcon.isEmpty ? section.theme.iconName : selectedIcon
    }

    public var body: some View {
        // No NavigationStack root (owner, Nov 14, 2026 — same
        // sheet-sizing rule as the Actions sheet): a NavigationStack
        // reports an unbounded ideal height, so the fitted sheet
        // rendered tall and mostly empty. Plain VStack + SheetHeader
        // keeps the content at the top of the full-screen popup.
        VStack(alignment: .leading, spacing: 16) {
            SheetHeader(title: TitleCase.apply(to: "Edit \(section.displayName)"), onClose: onClose)
            // Build 74 (owner, Nov 24, 2026 — popup sizing):
            // the tallest form in the app (the icon grid alone
            // is several rows) with no ScrollView — on a short
            // iPhone the Save button fell below the fold with no
            // way to reach it. The fields now scroll under a
            // pinned header.
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    FundsTextField("Fund name", text: $nameText)
                        .autocorrectionDisabled()
                    FundsMuted("Leave blank to use the default name (\(section.displayName)).")
                    // Icon picker (build 41 — customizable fund icons,
                    // owner Nov 16, 2026): the pencil opens this one sheet
                    // for name AND icon. A grid of picker symbols; the
                    // picked one saves with the name. Tapping a symbol
                    // only selects it — nothing saves until Save.
                    Text("Icon")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(DesignTokens.ink)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 4), spacing: 12) {
                        ForEach(FundIconOptions.all, id: \.self) { symbol in
                            Button { selectedIcon = symbol } label: {
                                Image(systemName: symbol)
                                    .font(.system(size: 20, weight: .semibold))
                                    .foregroundStyle(symbol == effectiveIcon ? DesignTokens.primary : DesignTokens.ink)
                                    .frame(width: 52, height: 52)
                                    .background(symbol == effectiveIcon ? DesignTokens.pale : DesignTokens.chip)
                                    .clipShape(RoundedRectangle(cornerRadius: 10))
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(symbol == effectiveIcon ? "\(symbol), selected" : symbol)
                        }
                    }
                    // Reset shows only when a custom icon is picked — an
                    // action the user cannot perform must not appear (owner
                    // rule, Nov 13, 2026): with the default showing there
                    // is nothing to reset.
                    if !selectedIcon.isEmpty {
                        Button("Reset to Default Icon") { selectedIcon = "" }
                            .buttonStyle(.plain)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(DesignTokens.primary)
                    }
                    // Show on Home (build 47 — owner, Nov 19, 2026:
                    // "The only ones that stay and are built in are
                    // spending & Charity"). Only Savings and Overspent
                    // (Past) can be taken off Home and put back; Spending
                    // and Tzedaka always stay, so they get no toggle.
                    // Hiding never touches the prominence below — showing
                    // the fund again puts it back where it was.
                    if section.canHideFromHome {
                        Toggle("Show on Home", isOn: $showOnHome)
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(DesignTokens.ink)
                            .accessibilityIdentifier("funds.showOnHomeToggle")
                    }
                    // Home prominence (build 46 — the simpler Home, owner
                    // Nov 18, 2026): the owner sets how THIS card shows on
                    // Home — the star hero, a full card, or a quiet row.
                    // The same edit sheet already holds the name and the
                    // icon, so the prominence lives here too, not on a
                    // separate screen. The pick saves with the name and
                    // icon below. Build 47: the picker is "Size on Home"
                    // now — "Show on Home" is the toggle above — and it
                    // only shows while the fund shows on Home (no point
                    // picking a size for a hidden fund).
                    if showOnHome {
                        Text("Size on Home")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(DesignTokens.ink)
                        // Build 64 (C-6): the segmented picker is gone —
                        // a squarish control (8pt radius, ink text,
                        // pale-blue selected cell), no pill track.
                        SquarishPicker(
                            [(FundProminence.hero, "Hero"), (FundProminence.card, "Card"), (FundProminence.quiet, "Quiet Row")],
                            selection: $selectedProminence
                        )
                        .accessibilityIdentifier("funds.prominencePicker")
                    }
                    if let fieldError {
                        FundsErrorBox(fieldError)
                    }
                    // Build 70, item 5 (owner, Nov 24, 2026): the Cancel
                    // button is gone — the SheetHeader X + swipe-right
                    // dismiss without saving, so Cancel was a third
                    // redundant way out.
                    FundsPrimaryButton("Save", isBusy: viewModel.busyAction == "fund-rename" || viewModel.busyAction == "fund-icon" || viewModel.busyAction == "fund-prominence" || viewModel.busyAction == "fund-hidden") {
                        saveTapped()
                    }
                    // No trailing Spacer (build 74): inside a
                    // ScrollView the content top-anchors on its own.
                }
            }
        }
        .padding()
        // iPad width (owner, Nov 12, 2026): 600pt in the regular
        // size class, full-width on iPhone — same treatment as the
        // Weekly Budget sheet.
        .popupSheetWidth()
    }

    private func saveTapped() {
        let trimmed = nameText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count <= 40 else {
            fieldError = "Keep the name to 40 characters or fewer."
            return
        }
        let nameChanged = trimmed != currentName.trimmingCharacters(in: .whitespacesAndNewlines)
        let iconChanged = selectedIcon != currentIcon
        let prominenceChanged = selectedProminence != currentProminence
        // Build 47: hiding is a change too — the toggle flips
        // `hidden`; a built-in fund never changes here (no toggle,
        // showOnHome stays on).
        let newHidden = section.canHideFromHome ? !showOnHome : false
        let hiddenChanged = newHidden != currentHidden
        guard nameChanged || iconChanged || prominenceChanged || hiddenChanged else {
            fieldError = "Nothing to change."
            return
        }
        fieldError = nil
        Task {
            // Each save is idempotent, so a retry after a partial
            // success only re-saves what still differs.
            var ok = true
            if nameChanged {
                if let names = await viewModel.renameFund(section: section, name: nameText) {
                    onSaved(names)
                } else {
                    ok = false
                }
            }
            if ok, iconChanged {
                if let icons = await viewModel.setFundIcon(section: section, icon: selectedIcon) {
                    onIconsSaved(icons)
                } else {
                    ok = false
                }
            }
            if ok, prominenceChanged {
                if let map = await viewModel.setFundProminence(section: section, prominence: selectedProminence) {
                    onProminenceSaved(map)
                } else {
                    ok = false
                }
            }
            if ok, hiddenChanged {
                if let map = await viewModel.setFundHidden(section: section, hidden: newHidden) {
                    onHiddenSaved(map)
                } else {
                    ok = false
                }
            }
            if ok { onClose() }
            // On failure the view model raises its alert (FundsView
            // presents it) and this sheet stays open with the typed
            // name and picked icon intact.
        }
    }
}


