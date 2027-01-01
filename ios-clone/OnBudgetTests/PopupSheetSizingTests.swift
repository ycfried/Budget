import XCTest
import SwiftUI
import UIKit
@testable import OnBudget
import OnBudgetKit

/// Popup/sheet sizing audit (owner, Dec 17, 2026): every popup
/// must render at a sane width on every screen size. The bug
/// class: a width pin keyed on the regular size class
/// (`frame(width: horizontalSizeClass == .regular ? 600 : nil)`)
/// never fires inside a presented sheet — an iPad sheet is
/// compact even though the presenting page is regular — so a
/// `.presentationSizing(.fitted)` sheet measured the content's
/// narrow ideal width (a ScrollView's ideal width is near zero)
/// and rendered a skinny column with the text wrapping
/// vertically (the Connections section; builds 171–172's
/// money-move strip was the same class).
///
/// These hosted tests pin the replacement, `popupSheetWidth()`:
/// at REAL sheet proposals — compact 390pt (iPhone) and 540pt
/// (iPad sheet), regular 600pt — the content fills the proposed
/// width exactly (never a strip, never overflowing), and at an
/// unbounded proposal (what a fitted sheet measures) it reports
/// the 600pt ideal, capped. No unrealistic forced size class:
/// the compact cases are the ones that failed on device.
@MainActor
final class PopupSheetSizingTests: XCTestCase {

    /// (size class, proposed sheet size) pairs a real device
    /// produces: iPhone sheet, iPad sheet (compact!), and a
    /// regular-width 600pt column.
    private let sheetProposals: [(UIUserInterfaceSizeClass, CGSize)] = [
        (.compact, CGSize(width: 390, height: 700)),
        (.compact, CGSize(width: 540, height: 700)),
        (.regular, CGSize(width: 600, height: 800)),
    ]

    private func hostedSize<Content: View>(
        _ content: Content,
        sizeClass: UIUserInterfaceSizeClass,
        proposed: CGSize
    ) -> CGSize {
        let host = UIHostingController(rootView: content)
        host.traitOverrides.horizontalSizeClass = sizeClass
        return host.sizeThatFits(in: proposed)
    }

    /// The shared width frame itself, around the exact shape
    /// that collapsed: a header over a ScrollView of wrapping
    /// text (the Settings/Connections section shape).
    func testPopupSheetWidthFillsSheetProposalsAndCapsIdeal() {
        let content = VStack(alignment: .leading, spacing: 16) {
            SheetHeader(title: "Connections", onClose: {})
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Bank Connection")
                        .font(.system(size: 17, weight: .semibold))
                    Text("Connect a bank account so transactions sync automatically. Past transactions stay in the list when you disconnect.")
                        .font(.system(size: 15))
                    Text("Email Alerts")
                        .font(.system(size: 17, weight: .semibold))
                    Text("Optional: connect Gmail so card alerts arrive even before the bank posts them.")
                        .font(.system(size: 15))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding()
        .popupSheetWidth()

        for (sizeClass, proposed) in sheetProposals {
            let size = hostedSize(content, sizeClass: sizeClass, proposed: proposed)
            XCTAssertEqual(size.width, proposed.width, accuracy: 1,
                "popup width \(size.width)pt at \(sizeClass) / \(proposed.width)pt — strip or overflow")
            XCTAssertGreaterThan(size.height, 300,
                "popup height collapsed to \(size.height)pt at \(proposed.width)pt")
            XCTAssertLessThanOrEqual(size.height, proposed.height + 1)
        }

        // What a fitted sheet measures: an unbounded proposal
        // must report the 600pt ideal width, not the
        // ScrollView's near-zero ideal and not an unbounded
        // single-line text width.
        let ideal = hostedSize(
            content,
            sizeClass: .compact,
            proposed: CGSize(width: 10_000, height: 10_000)
        )
        XCTAssertEqual(ideal.width, 600, accuracy: 1,
            "fitted ideal width \(ideal.width)pt, expected the 600pt popup column")
    }

    /// A real fitted sheet (RowInfoSheet, presented item-based
    /// from Home and Funds): fills every sheet width, and its
    /// fitted ideal is the 600pt column.
    func testRowInfoSheetFillsSheetWidths() {
        let sheet = RowInfoSheet(
            content: RowInfoContent(
                title: "Set Aside",
                explanation: "This left at the start of the week. It's already gone from what you can spend.",
                lines: [
                    RowInfoLine(label: "Debt Payment", value: "$78.95"),
                    RowInfoLine(label: "Extra Spending", value: "$125.00",
                                detail: "= $75.00 weekly target + $50.00 moved by hand"),
                ],
                total: RowInfoLine(label: "Total set aside", value: "$203.95")
            ),
            onClose: {}
        )
        for (sizeClass, proposed) in sheetProposals {
            let size = hostedSize(sheet, sizeClass: sizeClass, proposed: proposed)
            XCTAssertEqual(size.width, proposed.width, accuracy: 1,
                "RowInfo width \(size.width)pt at \(sizeClass) / \(proposed.width)pt")
            XCTAssertGreaterThan(size.height, 200,
                "RowInfo height collapsed to \(size.height)pt")
            XCTAssertLessThanOrEqual(size.height, proposed.height + 1)
        }
        let ideal = hostedSize(
            sheet,
            sizeClass: .compact,
            proposed: CGSize(width: 10_000, height: 10_000)
        )
        XCTAssertEqual(ideal.width, 600, accuracy: 1,
            "RowInfo fitted ideal width \(ideal.width)pt, expected 600")
    }

    /// A real fitted sheet whose root contains a ScrollView
    /// (ExpenseEditorSheet): the ScrollView must not collapse
    /// the fitted width or height at any sheet proposal.
    func testExpenseEditorSheetFillsSheetWidths() {
        let sheet = ExpenseEditorSheet(
            expense: RecurringExpense(
                id: UUID(), householdId: UUID(), transactionId: nil,
                name: "Mortgage", amountCents: 300_000, frequency: .monthly
            ),
            onSave: { _, _, _ in true },
            onRemove: { true },
            onClose: {}
        )
        for (sizeClass, proposed) in sheetProposals {
            let size = hostedSize(sheet, sizeClass: sizeClass, proposed: proposed)
            XCTAssertEqual(size.width, proposed.width, accuracy: 1,
                "ExpenseEditor width \(size.width)pt at \(sizeClass) / \(proposed.width)pt")
            XCTAssertGreaterThan(size.height, 300,
                "ExpenseEditor height collapsed to \(size.height)pt")
            XCTAssertLessThanOrEqual(size.height, proposed.height + 1)
        }
        let ideal = hostedSize(
            sheet,
            sizeClass: .compact,
            proposed: CGSize(width: 10_000, height: 10_000)
        )
        XCTAssertEqual(ideal.width, 600, accuracy: 1,
            "ExpenseEditor fitted ideal width \(ideal.width)pt, expected 600")
    }

    /// The app-styled confirm dialog (full-screen cover, centred
    /// card): fills the cover width at phone and iPad sizes,
    /// card capped — never a narrow vertical strip of text.
    func testAppConfirmDialogFillsCoverWidths() {
        let dialog = AppConfirmDialog(
            config: AppConfirmDialog.Config(
                title: "Add to Extra Spending from Allowance",
                message: "Add $75.00 more to Extra Spending? $150.00 total moved to Extra Spending this week.",
                primaryTitle: "Add to Extra Spending",
                secondaryTitle: "Cancel",
                onPrimary: {}
            ),
            onDismiss: {}
        )
        for (sizeClass, proposed) in sheetProposals {
            let size = hostedSize(dialog, sizeClass: sizeClass, proposed: proposed)
            XCTAssertEqual(size.width, proposed.width, accuracy: 1,
                "dialog width \(size.width)pt at \(sizeClass) / \(proposed.width)pt")
            XCTAssertGreaterThan(size.height, 300,
                "dialog height collapsed to \(size.height)pt")
        }
    }

    /// Connections full size (owner, Dec 17, 2026): the
    /// section opens at the large detent in the tour AND in
    /// normal use, and its content — bank card + email card
    /// with Connect/Sync button rows — fills iPhone and iPad
    /// sheet widths without squeezing or clipping.
    func testConnectionsSectionFillsFullSheetWidths() {
        XCTAssertEqual(TourSheetPresentation.detents(isTourSheet: true), [.large])
        let content = VStack(alignment: .leading, spacing: 16) {
            SheetHeader(title: "Connections", onClose: {})
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text("Bank Connection").font(.system(size: 17, weight: .semibold))
                    HStack(spacing: 12) {
                        Button("Connect") {}.buttonStyle(PrimaryButtonStyle())
                        Button("Sync") {}.buttonStyle(TertiaryButtonStyle())
                    }
                    Text("Last synced 10 minutes ago. Transactions sync automatically.")
                        .font(.system(size: 15))
                    Text("Email Alerts").font(.system(size: 17, weight: .semibold))
                    HStack(spacing: 12) {
                        Button("Add Another Email") {}.buttonStyle(PrimaryButtonStyle())
                        Button("Check Now") {}.buttonStyle(TertiaryButtonStyle())
                    }
                    Text("Optional: connect Gmail so card alerts arrive before the bank posts them.")
                        .font(.system(size: 15))
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding()
        .popupSheetWidth()

        for (sizeClass, proposed) in sheetProposals {
            let size = hostedSize(content, sizeClass: sizeClass, proposed: proposed)
            XCTAssertEqual(size.width, proposed.width, accuracy: 1,
                "Connections width \(size.width)pt at \(proposed.width)pt — squeezed")
            XCTAssertGreaterThan(size.height, 300,
                "Connections height collapsed to \(size.height)pt")
            XCTAssertLessThanOrEqual(size.height, proposed.height + 1)
        }
    }

    /// The item-based money confirm: identified by its amount,
    /// so presentation state and data are one value.
    func testPendingCentsConfirmIdentityIsTheAmount() {
        XCTAssertEqual(PendingCentsConfirm(cents: 7_500).id, 7_500)
        XCTAssertEqual(PendingCentsConfirm(cents: 7_500), PendingCentsConfirm(cents: 7_500))
        XCTAssertNotEqual(PendingCentsConfirm(cents: 7_500), PendingCentsConfirm(cents: 7_501))
    }

    /// Add Transaction chooser (owner, Dec 31, 2026): small
    /// fitted height, not full-screen; forms large; CSV
    /// medium/large so the preview can grow.
    func testAddTransactionDetents() {
        XCTAssertEqual(AddTransactionView.detents(step: .options, isAdmin: true), [.height(470)])
        XCTAssertEqual(AddTransactionView.detents(step: .options, isAdmin: false), [.height(200)])
        XCTAssertEqual(AddTransactionView.detents(step: .upload, isAdmin: true), [.medium, .large])
        XCTAssertEqual(AddTransactionView.detents(step: .purchase, isAdmin: true), [.large])
        XCTAssertEqual(AddTransactionView.detents(step: .donation, isAdmin: true), [.large])
        XCTAssertEqual(AddTransactionView.detents(step: .income, isAdmin: true), [.large])
    }

    /// CSV Confirm only exists when it can import (owner,
    /// Dec 31, 2026): no file = no button.
    func testCSVConfirmOnlyWhenNewRows() {
        let vm = CSVImportViewModel(
            context: SettingsContext(client: SupabaseClient(), householdId: UUID(), isAdmin: true),
            toast: ToastState()
        )
        XCTAssertFalse(vm.canConfirmImport)
        XCTAssertFalse(vm.hasFile)
    }

    /// Error toasts wrap to the full message, never truncate
    /// (owner, Dec 31, 2026); success stays one slim line.
    /// Errors also stay up longer to be read.
    func testErrorToastWrapsFullMessage() {
        let long = "Sync failed: the bank connection timed out while checking for new transactions. Your existing transactions are unchanged. Try Sync again in a few minutes."
        for (sizeClass, proposed) in sheetProposals {
            let error = hostedSize(ToastBanner(toast: Toast(message: long, kind: .error), onDismiss: {}),
                                   sizeClass: sizeClass, proposed: proposed)
            let success = hostedSize(ToastBanner(toast: Toast(message: "Saved.", kind: .success), onDismiss: {}),
                                     sizeClass: sizeClass, proposed: proposed)
            XCTAssertGreaterThan(error.height, success.height + 20,
                "error toast did not wrap at \(proposed.width)pt: \(error.height) vs \(success.height)")
            XCTAssertLessThanOrEqual(error.width, proposed.width + 1)
        }
        XCTAssertGreaterThan(ToastStyle.autoDismissSeconds(kind: .error, message: long), 4)
        XCTAssertEqual(ToastStyle.autoDismissSeconds(kind: .success, message: long), 4)
    }
}
