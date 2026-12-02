import SwiftUI
import OnBudgetKit

// MARK: - Temporary Allowance (admin only — spec §10.4)
//
// The amount is a NEW TOTAL weekly allowance, REPEATING each week for
// the chosen 1–4 weeks — not a total split across weeks (owner, Nov 4).
// Each week gets its own override row via `set_weekly_allowance_override`
// — never `add_temp_increase`, which cannot represent a lower total
// and must not be used as a fallback.
//
// Lives on the Funds page, as a form opened from the Spending fund
// (build 30 — the Settings Budget card is gone); built here because
// the Funds workstream owns the allowance-override wiring.
// Build 68 (item 29): the Funds page's entry point moved to the
// merged AdjustWeeklyBudgetSheet (FundsRulesView) — this form
// remains for the Weekly Budget sheet (HomeView) until that sheet
// is rewired to the merged one.

public struct TemporaryAllowanceView: View {
    @ObservedObject public var viewModel: FundsViewModel
    @State private var newTotalText = ""
    @State private var weeks = 1
    @State private var fieldError: String?
    @State private var showConfirm = false
    /// Audit (funds, Dec 1, 2026): removing the override used to
    /// fire on one tap with no confirm — the same action in the
    /// merged Adjust This Week's Allowance sheet confirms first.
    /// The override covers up to 4 weeks, so the removal confirms
    /// here too.
    @State private var showRemoveConfirm = false

    public init(viewModel: FundsViewModel) {
        self.viewModel = viewModel
    }

    private var newTotalCents: Int? { MoneyFormat.parseDollarsStrict(newTotalText) }

    /// Preview: "Base `$B` · New total `$N` · `W` week(s) · `Mon D, …`."
    /// Empty until values are entered. Dates render short ("Nov 15,
    /// Nov 22"), never raw ISO (F-P2-1).
    private var previewText: String {
        guard let base = viewModel.baseAllowanceCents,
              let total = newTotalCents, total >= 0 else { return "" }
        let dates = MoneyFormat.sundays(from: MoneyFormat.currentSundayNY(), count: weeks)
            .map { MoneyFormat.fmtShort($0) }
        return "Base \(MoneyFormat.formatCents(base)) · New total \(MoneyFormat.formatCents(total)) · \(weeks) week(s) · \(dates.joined(separator: ", "))."
    }

    /// Confirm-dialog text: the new total + weeks + dates, calling
    /// out $0 explicitly — $0 is allowed only when confirmed here
    /// (F-P2-3).
    private var confirmMessage: String {
        guard let total = newTotalCents else { return "" }
        let dates = MoneyFormat.sundays(from: MoneyFormat.currentSundayNY(), count: weeks)
            .map { MoneyFormat.fmtShort($0) }
        var message = "Set the weekly allowance to \(MoneyFormat.formatCents(total)) for \(weeks) week\(weeks == 1 ? "" : "s") (\(dates.joined(separator: ", ")))."
        if total == 0 {
            message += " That is $0.00 — no spending room for those weeks."
        }
        return message
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Temporary Allowance")
                .font(.system(size: 17, weight: .bold))
                .foregroundStyle(DesignTokens.ink)
            // Two compact fields side by side, symmetrical: same label
            // style, control height 46px, border, radius, padding,
            // 4px gap under the label, aligned baselines (spec §10.4).
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    FieldLabel("New Total", required: true)
                    DollarTextField(text: $newTotalText, maxWidth: 200, minHeight: 52)
                }
                VStack(alignment: .leading, spacing: 4) {
                    FieldLabel("Weeks")
                    Picker("Weeks", selection: $weeks) {
                        ForEach(1...4, id: \.self) { week in
                            Text("\(week)").tag(week)
                        }
                    }
                    .pickerStyle(.menu)
                    .frame(width: 64, height: 52)
                    .background(DesignTokens.surface)
                    .overlay(
                        RoundedRectangle(cornerRadius: 8)
                            .stroke(DesignTokens.border, lineWidth: 1)
                    )
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                }
            }
            // F-P2-14: the preview is empty until the base loads, so
            // say so — with a retry when the load failed — instead of
            // a bare amount field with no preview.
            if viewModel.baseAllowanceCents == nil {
                if let allowanceError = viewModel.allowanceError {
                    FundsErrorBox(allowanceError)
                    FundsEditorTertiaryButton("Try Again") {
                        Task { await viewModel.reloadAllowance() }
                    }
                } else {
                    // Build 74 (B5): skeletons shaped like the
                    // preview line below, not "Loading…" text.
                    // Loading mandate (owner, Nov 26, 2026): the
                    // old 20+48 block stood in for a one-line
                    // preview — the buttons jumped ~60pt when the
                    // base loaded and the block was replaced by
                    // one line (or nothing).
                    SkeletonBlock(height: 20)
                }
            } else if !previewText.isEmpty {
                Text(previewText)
                    .font(.system(size: 14))
                    .foregroundStyle(DesignTokens.muted)
            }
            if let fieldError {
                FundsErrorBox(fieldError)
            }
            FundsPrimaryButton("Set New Total", isBusy: viewModel.busyAction == "temp") {
                // Non-negative, matching the preview (the kit's
                // web-faithful parse accepts negatives; a new total
                // can never be one).
                guard let cents = newTotalCents, cents >= 0 else {
                    fieldError = "Enter a valid amount."
                    return
                }
                fieldError = nil
                // F-P2-3: confirm before setting — one tap used to
                // set a 1–4 week allowance with no dialog, and $0
                // was accepted silently.
                showConfirm = true
            }
            // F-P2-2: remove the override for the current week
            // onward, so the base allowance applies again. Until
            // supabase/remove-weekly-allowance-override.sql is
            // applied live this fails with a plain-language error.
            // Build 68 (item 8): a remove action in the exact
            // remove red #dc2626 — never grey quiet text.
            FundsEditorDangerButton("Remove Override", isBusy: viewModel.busyAction == "remove-temp") {
                showRemoveConfirm = true
            }
        }
        // Build 67 (owner, Nov 23, 2026 — item 3): a fitted sheet
        // sized to the content (C-4 fitted detents), not a
        // full-screen page — the form is two fields and two
        // buttons, and the full screen left a huge empty area.
        // (No effect when this form rides in the Funds page's
        // full-screen form flow — detents only apply to sheets.)
        .presentationDetents([.fraction(0.45), .medium])
        .presentationDragIndicator(.visible)
        // Build 37 (owner, Nov 16, 2026): a CENTRED dialog, not a
        // confirmationDialog — on iPad a confirmationDialog is a
        // popover anchored at the top of the screen (same fix as the
        // Clear Debt confirm). Build 74: the app-styled choice
        // dialog (AppConfirmDialog) — the system alert rendered
        // both buttons blue.
        .appConfirmDialog(
            isPresented: $showConfirm,
            title: "Set New Total",
            message: confirmMessage,
            primaryTitle: "Set New Total",
            onPrimary: {
                Task {
                    guard let cents = newTotalCents else { return }
                    // Clear only on success — on failure the typed
                    // input stays beside the error (F-P1-4).
                    if await viewModel.setTemporaryAllowance(newTotalCents: cents, weeks: weeks) {
                        newTotalText = ""
                        weeks = 1
                    }
                }
            }
        )
        // Audit (funds, Dec 1, 2026): the removal confirms first —
        // the merged Adjust sheet confirms the same action, and a
        // one-tap removal of a 1–4 week override is not undoable.
        .appConfirmDialog(
            isPresented: $showRemoveConfirm,
            title: "Remove Override",
            message: "The base allowance applies again from this week.",
            primaryTitle: "Remove",
            onPrimary: {
                Task { await viewModel.removeTemporaryAllowance() }
            }
        )
    }
}
