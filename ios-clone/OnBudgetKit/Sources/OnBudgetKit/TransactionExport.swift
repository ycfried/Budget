// OnBudgetKit — TransactionExport.swift
//
// Transaction export (build 45, Nov 18, 2026): the pure, testable
// half of the Transactions-page export. The app target owns the
// popup, the full-history fetch, and the UIGraphicsPDFRenderer
// drawing (UIKit is unavailable to this package's tests, which run
// on macOS/Linux — see FundIcons.swift); everything that decides
// WHAT goes in the file lives here, in plain Foundation, so the
// kit tests pin it exactly.
//
// The export is read-only: it never changes transactions. It takes
// the rows it is given and nothing else — the app applies the
// active `TransactionFilters` (filtered scope) or passes the whole
// household history (Export all) before calling in. A generator
// given a filtered list can never re-expand it.
//
// Amounts: the sign is DERIVED from the same kind rule as
// `TransactionFormatting.amountDisplay` (app target), never copied
// from the stored value — income rows store NEGATIVE cents in the
// DB and read as positive money in. Transfers flip too (Plaid
// stores money-out positive, money-in negative). Every other kind
// keeps its stored sign. Zero is "0.00" / "$0.00" for every kind.
//
// Labels are human-readable Title Case, never raw enum values:
// kind "Fund Charge" (not `fund_charge`), source "Bank" (not
// `plaid`), fund from the household's CURRENT display names
// (`fundNames`, same map as `appState.fundNames` — a renamed fund
// reads under its new name, never a hardcoded default). The
// fund-name resolution mirrors `FundSectionID.displayName(
// customNames:)` (app target) keyed by the same raw strings
// ("spending" / "fund" / "charity"); the kit cannot import the app
// target, so the rule is restated here, not re-derived.

import Foundation

/// Export scope: the filtered list, or the whole household history.
public enum TransactionExportScope: String, Equatable, CaseIterable {
    case filtered
    case all

    public var label: String {
        switch self {
        case .filtered: return "Filtered"
        case .all: return "All"
        }
    }
}

/// Export format, picked at export time. Excel is a real .xlsx
/// workbook (owner, Dec 14, 2026 — the CSV opened in Google Drive
/// as a plain table with narrow clipped columns; he wants a
/// formatted spreadsheet file). CSV stays for compatibility.
public enum TransactionExportFormat: String, Equatable, CaseIterable {
    case pdf
    case excel = "xlsx"
    case word = "docx"
    /// Kept for compatibility; no longer offered in the export
    /// UI (owner, Dec 14, 2026 — PDF / Excel / Word only).
    case csv

    public var label: String {
        switch self {
        case .pdf: return "PDF"
        case .excel: return "Excel"
        case .word: return "Word"
        case .csv: return "CSV"
        }
    }

    /// "STAGE-Transactions-2026-11-18.xlsx" — the share-sheet
    /// filename. The extension is the raw value, so Excel's file
    /// carries the .xlsx extension Drive / Excel / Numbers use to
    /// recognize the workbook (spreadsheetml.sheet).
    public func fileName(generatedDate: String = TransactionExport.todayString()) -> String {
        "STAGE-Transactions-\(generatedDate).\(rawValue)"
    }

    /// "STAGE-Transactions-2026-11-15-to-2026-12-14.xlsx" — the
    /// filename carries the exported set's own date range, so a
    /// saved file says what it covers. One date alone when the
    /// set spans a single day; the generated date when empty.
    public func fileName(transactions: [Transaction], generatedDate: String = TransactionExport.todayString()) -> String {
        let dates = transactions.map(\.date).sorted()
        guard let first = dates.first, let last = dates.last else {
            return fileName(generatedDate: generatedDate)
        }
        if first == last { return "STAGE-Transactions-\(first).\(rawValue)" }
        return "STAGE-Transactions-\(first)-to-\(last).\(rawValue)"
    }
}

/// Totals for one exported set, in cents. "In" is the money-in
/// kinds (income / refund / cashback) plus incoming transfers;
/// "Out" is every other kind (charges, fund charges, charity,
/// payments) plus outgoing transfers; "Net" is In − Out. The
/// direction is kind-based, not sign-based — see `totals`.
public struct TransactionExportTotals: Equatable {
    public let totalInCents: Int
    public let totalOutCents: Int
    public var netCents: Int { totalInCents - totalOutCents }

    public init(totalInCents: Int, totalOutCents: Int) {
        self.totalInCents = totalInCents
        self.totalOutCents = totalOutCents
    }
}

/// One PDF statement row (what the renderer draws, in order).
/// `colorHex` is the transaction's colour from the app's colour
/// code (Income deep blue, Spending ink, Charity primary blue,
/// Excluded grey) — the renderer colours the amount and kind by
/// it, so the PDF reads like the app's transaction list.
public struct TransactionExportPDFRow: Equatable {
    public let date: String
    public let merchant: String
    public let amount: String
    public let kind: String
    public let colorHex: String

    public init(date: String, merchant: String, amount: String, kind: String, colorHex: String) {
        self.date = date
        self.merchant = merchant
        self.amount = amount
        self.kind = kind
        self.colorHex = colorHex
    }
}

/// One slice of a statement chart: a labeled share of a total,
/// in cents, with its brand colour as a hex string. The renderer
/// draws slices as donut wedges and the legend from these.
public struct TransactionExportChartSlice: Equatable {
    public let label: String
    public let cents: Int
    public let colorHex: String
    public let amountText: String

    public init(label: String, cents: Int, colorHex: String, amountText: String) {
        self.label = label
        self.cents = cents
        self.colorHex = colorHex
        self.amountText = amountText
    }
}

/// One chart in the statement: a titled set of slices that sum
/// to a total. Built from the same transactions as the table, so
/// the charts and the rows can never disagree.
public struct TransactionExportChart: Equatable {
    public let title: String
    public let slices: [TransactionExportChartSlice]
    public var totalCents: Int { slices.reduce(0) { $0 + $1.cents } }

    public init(title: String, slices: [TransactionExportChartSlice]) {
        self.title = title
        self.slices = slices
    }
}

/// The PDF statement's content, as data — the app renderer draws
/// exactly these lines, in this order, and nothing else. No IDs,
/// no raw enum names, no internal machinery.
public struct TransactionExportPDFStatement: Equatable {
    /// Household name, as stored.
    public let householdName: String
    /// "Nov 1, 2026 – Nov 18, 2026", one date, or "All Transactions".
    public let dateRange: String
    /// "Generated Nov 18, 2026".
    public let generatedLine: String
    /// The active filter, as the user sees it ("Tzedaka gifts"),
    /// when the export is filtered — nil for an unfiltered export.
    /// Drawn under the date range so the document reads as what
    /// it is. The date range itself stays its own line; a "when"
    /// chip is never part of this (it would duplicate the range).
    public let filterLine: String?
    public let rows: [TransactionExportPDFRow]
    public let totals: TransactionExportTotals
    /// "$1,234.56" forms of the totals, for the footer.
    public let totalInText: String
    public let totalOutText: String
    public let netText: String
    /// The summary charts (donuts), built from the same
    /// transactions as `rows` — In vs Out, Out by kind, Charity
    /// share. Empty when the set has nothing to chart.
    public let charts: [TransactionExportChart]

    public init(
        householdName: String, dateRange: String, generatedLine: String,
        filterLine: String? = nil,
        rows: [TransactionExportPDFRow], totals: TransactionExportTotals,
        totalInText: String, totalOutText: String, netText: String,
        charts: [TransactionExportChart]
    ) {
        self.householdName = householdName
        self.dateRange = dateRange
        self.generatedLine = generatedLine
        self.filterLine = filterLine
        self.rows = rows
        self.totals = totals
        self.totalInText = totalInText
        self.totalOutText = totalOutText
        self.netText = netText
        self.charts = charts
    }
}

public enum TransactionExport {

    // MARK: - Display-signed amounts (the amountDisplay rule, pure)

    /// The cents as the file shows them: money-in kinds (income /
    /// refund / cashback) flip to positive, transfers flip (Plaid
    /// stores money-out positive, money-in negative), payments and
    /// trashed rows keep their stored sign, everything else keeps
    /// its stored sign. Zero stays zero.
    public static func displaySignedCents(for transaction: Transaction) -> Int {
        if transaction.amountCents == 0 { return 0 }
        if transaction.kind == .transfer {
            return -transaction.amountCents
        }
        if transaction.isInflow {
            return abs(transaction.amountCents)
        }
        return transaction.amountCents
    }

    /// "$12.34" / "-$10.00" / "+$75.00" — the app's display text
    /// for the row (money-in kinds get the "+" prefix).
    public static func amountText(for transaction: Transaction) -> String {
        let signed = displaySignedCents(for: transaction)
        if signed == 0 { return MoneyFormat.formatCents(0) }
        if signed > 0, transaction.isInflow || transaction.kind == .transfer {
            return "+" + MoneyFormat.formatCents(signed)
        }
        return MoneyFormat.formatCents(signed)
    }

    /// Plain number for the CSV amount column: "75.00", "-100.00",
    /// "12.34" — two decimals, no "$", no commas (so the amount
    /// never needs quoting), sign per the display rule above.
    public static func amountDecimalText(for transaction: Transaction) -> String {
        let signed = displaySignedCents(for: transaction)
        let sign = signed < 0 ? "-" : ""
        let absolute = abs(signed)
        return "\(sign)\(absolute / 100).\(String(format: "%02d", absolute % 100))"
    }

    // MARK: - Human-readable labels (never raw enum values)

    /// "Charge" / "Refund" / "Fund Charge" / "Payment" /
    /// "Cashback" / "Transfer" / "Income" / "Charity". An unknown
    /// kind reads Title-Cased from its raw value ("fund_charge"
    /// would read "Fund Charge" the same way).
    public static func kindName(for transaction: Transaction) -> String {
        // A4 (audit, Dec 14, 2026): an excluded row says so in
        // the Kind column of every export format — in Excel it
        // also renders in the Excluded grey (see xlsx styles) —
        // so it can never read as a live charge in the file.
        transaction.isInTrash
            ? "\(kindName(forKind: transaction.kind)) (Excluded)"
            : kindName(forKind: transaction.kind)
    }

    /// The same human-readable name from the kind alone (the
    /// charts group by kind, with no single transaction to name).
    public static func kindName(forKind kind: TransactionKind) -> String {
        switch kind {
        case .charge: return "Charge"
        case .refund: return "Refund"
        case .fundCharge: return "Fund Charge"
        case .payment: return "Payment"
        case .cashback: return "Cashback"
        case .transfer: return "Transfer"
        case .income: return "Income"
        case .charity: return "Charity"
        case .expense: return "Expense"
        case .other(let raw):
            return TitleCase.apply(to: raw.replacingOccurrences(of: "_", with: " "))
        }
    }

    /// "Bank" (plaid) / "Email" (amex_alert) / "CSV" (csv) /
    /// "Manual" (manual) / "Restored" (restored).
    public static func sourceName(for transaction: Transaction) -> String {
        switch transaction.source {
        case .plaid: return "Bank"
        case .amexAlert: return "Email"
        case .csv: return "CSV"
        case .manual: return "Manual"
        case .restored: return "Restored"
        }
    }

    /// The fund the row belongs to, under its CURRENT display name
    /// (a renamed fund reads under its new name): charge →
    /// Spending, fund_charge → the fund's name, charity → Tzedaka.
    /// Income, refunds, cashback, payments and transfers belong to
    /// no fund: "—", never a guessed fund.
    public static func fundName(for transaction: Transaction, fundNames: [String: String] = [:]) -> String {
        switch transaction.kind {
        case .charge: return displayFundName(key: "spending", fallback: "Spending", fundNames: fundNames)
        case .fundCharge: return displayFundName(key: "fund", fallback: "Extra Fund", fundNames: fundNames)
        case .charity: return displayFundName(key: "charity", fallback: "Charity", fundNames: fundNames)
        default: return "—"
        }
    }

    /// Same resolution as `FundSectionID.displayName(customNames:)`
    /// (app target): the stored custom name when present and
    /// non-blank, else the default. The custom name is shown
    /// exactly as typed.
    public static func displayFundName(key: String, fallback: String, fundNames: [String: String]) -> String {
        if let custom = fundNames[key]?.trimmingCharacters(in: .whitespacesAndNewlines), !custom.isEmpty {
            return custom
        }
        return fallback
    }

    /// The row's merchant exactly as the Transactions list shows
    /// it (owner, Dec 14, 2026 — a PDF of six Avraham Zelles read
    /// "TRANSFER FROM" on every row): the resolved display name
    /// through the household's rules + aliases, ALL CAPS, for
    /// EVERY kind — transfers included. A rule-renamed person
    /// exports under the name the owner set ("AVRAHAM FRIEDMAN"),
    /// never the raw bank merchant and never a derived
    /// "Transfer from" title (that rendering is detail-panel
    /// only in the app, build 50). With no rule or alias the
    /// stored merchant is shown uppercased, as the list shows it.
    public static func merchantDisplay(for transaction: Transaction, rules: [MerchantRule] = [], aliases: [MerchantAlias] = []) -> String {
        MerchantDisplayName.displayName(for: transaction.merchant, rules: rules, aliases: aliases, cardSuffix: transaction.cardSuffix).uppercased()
    }

    /// The OTHER account's last 4 digits from the bank's merchant
    /// string: the last run of exactly 4 digits, skipping a run
    /// equal to this row's own `cardSuffix` (that names this
    /// account, not the other one). Longer runs are not last-4s.
    public static func otherAccountLast4(for transaction: Transaction) -> String? {
        var found: String? = nil
        var run = ""
        func flushRun() {
            if run.count == 4, run != transaction.cardSuffix {
                found = run
            }
            run = ""
        }
        for character in transaction.merchant {
            if character.isNumber {
                run.append(character)
            } else {
                flushRun()
            }
        }
        flushRun()
        return found
    }

    /// "••1005"; cash / no card ("0000") reads "Cash", never
    /// "••0000".
    public static func cardDisplay(for transaction: Transaction) -> String {
        if transaction.cardSuffix == "0000" { return "Cash" }
        return "••\(transaction.cardSuffix)"
    }

    // MARK: - CSV

    public static let csvHeader = "Date,Merchant,Amount,Kind,Source,Fund,Card"

    /// One CSV field, quoted exactly when it must be: a field
    /// containing a comma, quote, or newline is wrapped in quotes
    /// and its internal quotes are doubled. Anything else is
    /// written bare.
    public static func csvField(_ value: String) -> String {
        let needsQuotes = value.contains(",") || value.contains("\"")
            || value.contains("\n") || value.contains("\r")
        guard needsQuotes else { return value }
        return "\"" + value.replacingOccurrences(of: "\"", with: "\"\"") + "\""
    }

    /// The whole CSV file: header row + one row per transaction, in
    /// the order given (the app sorts before calling — the
    /// generator never re-sorts, so a filtered list stays filtered
    /// and ordered). Dates stay `YYYY-MM-DD` (sortable,
    /// unambiguous); amounts are plain display-signed numbers.
    /// Merchant names resolve through the rules + aliases, like
    /// the list, so the CSV reads the same names the app shows.
    public static func csvString(transactions: [Transaction], fundNames: [String: String] = [:], rules: [MerchantRule] = [], aliases: [MerchantAlias] = []) -> String {
        var lines = [csvHeader]
        for transaction in transactions {
            let fields = [
                transaction.date,
                merchantDisplay(for: transaction, rules: rules, aliases: aliases),
                amountDecimalText(for: transaction),
                kindName(for: transaction),
                sourceName(for: transaction),
                fundName(for: transaction, fundNames: fundNames),
                cardDisplay(for: transaction),
            ]
            lines.append(fields.map(csvField).joined(separator: ","))
        }
        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - Excel (.xlsx)

    /// The whole Excel workbook: a real Office Open XML .xlsx
    /// generated in-app with no external dependency (owner,
    /// Dec 14, 2026 — the CSV opened in Google Drive as a plain
    /// table with narrow clipped columns; he wants a formatted
    /// spreadsheet). One sheet, "Transactions": a bold brand-blue
    /// header row (frozen, and repeated as print titles), column
    /// widths fitted to the content so nothing clips, dates as
    /// real Excel dates, amounts as numeric currency cells (not
    /// text), display merchant names exactly as the list shows
    /// them, and a bold Total row whose amount is a live SUM
    /// formula over the amount column with the computed value
    /// cached. The package parts are stored uncompressed in the
    /// zip, which every reader (Excel, Google Sheets, Numbers)
    /// accepts.
    public static func xlsxData(transactions: [Transaction], fundNames: [String: String] = [:], rules: [MerchantRule] = [], aliases: [MerchantAlias] = []) -> Data {
        let headers = ["Date", "Merchant", "Amount", "Kind", "Source", "Fund", "Card"]
        let rows: [[String]] = transactions.map { transaction in
            [
                transaction.date,
                merchantDisplay(for: transaction, rules: rules, aliases: aliases),
                amountDecimalText(for: transaction),
                kindName(for: transaction),
                sourceName(for: transaction),
                fundName(for: transaction, fundNames: fundNames),
                cardDisplay(for: transaction),
            ]
        }
        let sheet = xlsxSheetXML(headers: headers, rows: rows, transactions: transactions)
        let parts: [(name: String, contents: String)] = [
            ("[Content_Types].xml", """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/><Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/><Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/></Types>
            """),
            ("_rels/.rels", """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/></Relationships>
            """),
            ("xl/workbook.xml", """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main" xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships"><sheets><sheet name="Transactions" sheetId="1" r:id="rId1"/></sheets><definedNames><definedName name="_xlnm.Print_Titles" localSheetId="0">Transactions!$1:$1</definedName></definedNames><calcPr fullCalcOnLoad="1"/></workbook>
            """),
            ("xl/_rels/workbook.xml.rels", """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet" Target="worksheets/sheet1.xml"/><Relationship Id="rId2" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles" Target="styles.xml"/></Relationships>
            """),
            ("xl/styles.xml", xlsxStylesXML),
            ("xl/worksheets/sheet1.xml", sheet),
        ]
        return zipStored(parts: parts)
    }

    /// Styles: 1 = header (bold white on brand blue #0288dd),
    /// 2 = date, 3 = currency, 4 = total label (bold),
    /// 5 = total currency (bold), 6 = excluded text (grey
    /// #6b7280), 7 = excluded date, 8 = excluded currency
    /// (grey, no red negatives). Currency shows the sign the
    /// list shows — money in positive, money out negative where
    /// the display rule signs it — with red negatives.
    private static let xlsxStylesXML = """
    <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
    <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><numFmts count="3"><numFmt numFmtId="164" formatCode="yyyy-mm-dd"/><numFmt numFmtId="165" formatCode="$#,##0.00;[Red]-$#,##0.00"/><numFmt numFmtId="166" formatCode="$#,##0.00;-$#,##0.00"/></numFmts><fonts count="4"><font><sz val="11"/><name val="Calibri"/></font><font><b/><sz val="11"/><color rgb="FFFFFFFF"/><name val="Calibri"/></font><font><b/><sz val="11"/><name val="Calibri"/></font><font><sz val="11"/><color rgb="FF6B7280"/><name val="Calibri"/></font></fonts><fills count="3"><fill><patternFill patternType="none"/></fill><fill><patternFill patternType="gray125"/></fill><fill><patternFill patternType="solid"><fgColor rgb="FF0288DD"/><bgColor rgb="FF0288DD"/></patternFill></fill></fills><borders count="1"><border><left/><right/><top/><bottom/><diagonal/></border></borders><cellStyleXfs count="1"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/></cellStyleXfs><cellXfs count="9"><xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/><xf numFmtId="0" fontId="1" fillId="2" borderId="0" xfId="0" applyFont="1" applyFill="1"/><xf numFmtId="164" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/><xf numFmtId="165" fontId="0" fillId="0" borderId="0" xfId="0" applyNumberFormat="1"/><xf numFmtId="0" fontId="2" fillId="0" borderId="0" xfId="0" applyFont="1"/><xf numFmtId="165" fontId="2" fillId="0" borderId="0" xfId="0" applyNumberFormat="1" applyFont="1"/><xf numFmtId="0" fontId="3" fillId="0" borderId="0" xfId="0" applyFont="1"/><xf numFmtId="164" fontId="3" fillId="0" borderId="0" xfId="0" applyNumberFormat="1" applyFont="1"/><xf numFmtId="166" fontId="3" fillId="0" borderId="0" xfId="0" applyNumberFormat="1" applyFont="1"/></cellXfs><cellStyles count="1"><cellStyle name="Normal" xfId="0" builtinId="0"/></cellStyles></styleSheet>
    """

    private static func xlsxSheetXML(headers: [String], rows: [[String]], transactions: [Transaction]) -> String {
        // Column widths fitted to the longest content in each
        // column (clamped), so nothing clips the way the CSV
        // did in Drive. Amounts get room for "$1,000.00".
        let minimums = [12, 18, 14, 10, 10, 10, 10]
        let maximums = [12, 44, 16, 24, 12, 22, 10]
        var widths = headers.indices.map { max(minimums[$0], headers[$0].count + 2) }
        for row in rows {
            for index in headers.indices where index != 2 {
                widths[index] = max(widths[index], row[index].count + 2)
            }
        }
        let cols = headers.indices.map { index in
            let width = min(maximums[index], widths[index])
            return "<col min=\"\(index + 1)\" max=\"\(index + 1)\" width=\"\(width)\" customWidth=\"1\"/>"
        }.joined()

        func textCell(_ ref: String, _ value: String, style: Int? = nil) -> String {
            let styleAttribute = style.map { " s=\"\($0)\"" } ?? ""
            return "<c r=\"\(ref)\"\(styleAttribute) t=\"inlineStr\"><is><t xml:space=\"preserve\">\(xmlEscaped(value))</t></is></c>"
        }
        let letters = ["A", "B", "C", "D", "E", "F", "G"]

        var sheetRows: [String] = []
        let headerCells = headers.indices.map { textCell("\(letters[$0])1", headers[$0], style: 1) }.joined()
        sheetRows.append("<row r=\"1\">\(headerCells)</row>")
        for (offset, row) in rows.enumerated() {
            let rowNumber = offset + 2
            // A4 (audit, Dec 14, 2026): an excluded row renders
            // whole in the Excluded grey, like the list.
            let excluded = transactions.indices.contains(offset) && transactions[offset].isInTrash
            var cells: [String] = []
            // Date: a real Excel date (serial), not text, so the
            // sheet can sort and filter by it.
            if let serial = excelDateSerial(row[0]) {
                cells.append("<c r=\"A\(rowNumber)\" s=\"\(excluded ? 7 : 2)\"><v>\(serial)</v></c>")
            } else {
                cells.append(textCell("A\(rowNumber)", row[0], style: excluded ? 6 : nil))
            }
            cells.append(textCell("B\(rowNumber)", row[1], style: excluded ? 6 : nil))
            // Amount: a numeric currency cell, never text.
            cells.append("<c r=\"C\(rowNumber)\" s=\"\(excluded ? 8 : 3)\"><v>\(row[2])</v></c>")
            for index in 3..<headers.count {
                cells.append(textCell("\(letters[index])\(rowNumber)", row[index], style: excluded ? 6 : nil))
            }
            sheetRows.append("<row r=\"\(rowNumber)\">\(cells.joined())</row>")
        }
        // Total row: bold label + live SUM over the amount column
        // with the computed value cached for readers that do not
        // recalculate on open. The total adds up the amounts as
        // shown, like the Transactions header total.
        let totalRow = rows.count + 2
        let totalCents = transactions.reduce(0) { $0 + displaySignedCents(for: $1) }
        let totalSign = totalCents < 0 ? "-" : ""
        let totalAbsolute = abs(totalCents)
        let totalText = "\(totalSign)\(totalAbsolute / 100).\(String(format: "%02d", totalAbsolute % 100))"
        let formula = rows.isEmpty ? "" : "<f>SUM(C2:C\(rows.count + 1))</f>"
        sheetRows.append(
            "<row r=\"\(totalRow)\">"
                + textCell("B\(totalRow)", "Total", style: 4)
                + "<c r=\"C\(totalRow)\" s=\"5\">\(formula)<v>\(totalText)</v></c>"
                + "</row>"
        )

        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"><sheetPr><pageSetUpPr fitToPage="1"/></sheetPr><sheetViews><sheetView workbookViewId="0"><pane ySplit="1" topLeftCell="A2" activePane="bottomLeft" state="frozen"/><selection pane="bottomLeft" activeCell="A2" sqref="A2"/></sheetView></sheetViews><cols>\(cols)</cols><sheetData>\(sheetRows.joined())</sheetData><pageSetup orientation="portrait" fitToWidth="1" fitToHeight="0"/></worksheet>
        """
    }

    private static func xmlEscaped(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    /// Excel date serial for a `YYYY-MM-DD` date (days since
    /// 1899-12-30, Excel's epoch including its 1900 leap-year
    /// bug). Nil for anything that is not a plain ISO date.
    private static func excelDateSerial(_ isoDate: String) -> Int? {
        let parts = isoDate.split(separator: "-")
        guard parts.count == 3,
              let year = Int(parts[0]), let month = Int(parts[1]), let day = Int(parts[2]),
              (1...12).contains(month), (1...31).contains(day) else { return nil }
        func daysFromCivil(_ y: Int, _ m: Int, _ d: Int) -> Int {
            let adjustedYear = m <= 2 ? y - 1 : y
            let era = (adjustedYear >= 0 ? adjustedYear : adjustedYear - 399) / 400
            let yearOfEra = adjustedYear - era * 400
            let shiftedMonth = m > 2 ? m - 3 : m + 9
            let dayOfYear = (153 * shiftedMonth + 2) / 5 + d - 1
            let dayOfEra = yearOfEra * 365 + yearOfEra / 4 - yearOfEra / 100 + dayOfYear
            return era * 146097 + dayOfEra - 719468
        }
        return daysFromCivil(year, month, day) - daysFromCivil(1899, 12, 30)
    }

    /// A minimal zip archive with stored (uncompressed) entries —
    /// all an .xlsx package needs, and every reader accepts it.
    /// Fixed DOS timestamp keeps the output deterministic.
    private static func zipStored(parts: [(name: String, contents: String)]) -> Data {
        var archive = Data()
        var central = Data()
        func append16(_ value: UInt16, to data: inout Data) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        func append32(_ value: UInt32, to data: inout Data) {
            var little = value.littleEndian
            withUnsafeBytes(of: &little) { data.append(contentsOf: $0) }
        }
        for part in parts {
            let name = Data(part.name.utf8)
            let contents = Data(part.contents.utf8)
            let crc = crc32(contents)
            let offset = UInt32(archive.count)
            // Local file header.
            append32(0x04034b50, to: &archive)
            append16(20, to: &archive)          // version needed
            append16(0x0800, to: &archive)      // UTF-8 names
            append16(0, to: &archive)           // stored
            append16(0, to: &archive)           // mod time
            append16(0x21, to: &archive)        // mod date 1980-01-01
            append32(crc, to: &archive)
            append32(UInt32(contents.count), to: &archive)
            append32(UInt32(contents.count), to: &archive)
            append16(UInt16(name.count), to: &archive)
            append16(0, to: &archive)           // extra length
            archive.append(name)
            archive.append(contents)
            // Central directory entry.
            append32(0x02014b50, to: &central)
            append16(20, to: &central)          // version made by
            append16(20, to: &central)          // version needed
            append16(0x0800, to: &central)
            append16(0, to: &central)
            append16(0, to: &central)
            append16(0x21, to: &central)
            append32(crc, to: &central)
            append32(UInt32(contents.count), to: &central)
            append32(UInt32(contents.count), to: &central)
            append16(UInt16(name.count), to: &central)
            append16(0, to: &central)           // extra
            append16(0, to: &central)           // comment
            append16(0, to: &central)           // disk number
            append16(0, to: &central)           // internal attrs
            append32(0, to: &central)           // external attrs
            append32(offset, to: &central)
            central.append(name)
        }
        let centralOffset = UInt32(archive.count)
        archive.append(central)
        append32(0x06054b50, to: &archive)
        append16(0, to: &archive)
        append16(0, to: &archive)
        append16(UInt16(parts.count), to: &archive)
        append16(UInt16(parts.count), to: &archive)
        append32(UInt32(central.count), to: &archive)
        append32(centralOffset, to: &archive)
        append16(0, to: &archive)
        return archive
    }

    private static func crc32(_ data: Data) -> UInt32 {
        var table: [UInt32] = []
        table.reserveCapacity(256)
        for index in 0..<256 {
            var value = UInt32(index)
            for _ in 0..<8 {
                value = value & 1 != 0 ? 0xEDB88320 ^ (value >> 1) : value >> 1
            }
            table.append(value)
        }
        var crc: UInt32 = 0xFFFF_FFFF
        for byte in data {
            crc = table[Int((crc ^ UInt32(byte)) & 0xFF)] ^ (crc >> 8)
        }
        return crc ^ 0xFFFF_FFFF
    }

    // MARK: - Word (.docx)

    /// The whole Word document: a real Office Open XML .docx
    /// generated in-app with no external dependency (owner,
    /// Dec 14, 2026 — PDF / Excel / Word are the three export
    /// formats). It carries the same statement content as the
    /// PDF — STAGE header, household, date range, filter line,
    /// generated date — as a formatted table (Date, Merchant
    /// display name, Amount, Kind) with a brand-blue header row,
    /// then the Total In / Total Out / Net lines. Built from the
    /// same `pdfStatement` model as the PDF, so the Word file,
    /// the PDF, and the list can never disagree on names or
    /// amounts. Opens in Word, Google Docs, and Pages.
    public static func docxData(
        transactions: [Transaction],
        householdName: String,
        generatedDate: String = todayString(),
        filterLine: String? = nil,
        rules: [MerchantRule] = [],
        aliases: [MerchantAlias] = []
    ) -> Data {
        let statement = pdfStatement(
            transactions: transactions,
            householdName: householdName,
            generatedDate: generatedDate,
            filterLine: filterLine,
            rules: rules,
            aliases: aliases
        )
        let parts: [(name: String, contents: String)] = [
            ("[Content_Types].xml", """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>
            """),
            ("_rels/.rels", """
            <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
            <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>
            """),
            ("word/document.xml", docxDocumentXML(statement: statement)),
        ]
        return zipStored(parts: parts)
    }

    private static func docxDocumentXML(statement: TransactionExportPDFStatement) -> String {
        func paragraph(_ text: String, size: Int, bold: Bool = false, color: String = "0F172A", alignment: String? = nil, spaceAfter: Int = 60) -> String {
            let alignmentXML = alignment.map { "<w:jc w:val=\"\($0)\"/>" } ?? ""
            let boldXML = bold ? "<w:b/>" : ""
            return "<w:p><w:pPr>\(alignmentXML)<w:spacing w:after=\"\(spaceAfter)\"/></w:pPr>"
                + "<w:r><w:rPr>\(boldXML)<w:color w:val=\"\(color)\"/><w:sz w:val=\"\(size)\"/></w:rPr>"
                + "<w:t xml:space=\"preserve\">\(xmlEscaped(text))</w:t></w:r></w:p>"
        }
        func cell(_ text: String, width: Int, bold: Bool = false, color: String = "0F172A", shading: String? = nil, alignment: String? = nil) -> String {
            let shadingXML = shading.map { "<w:shd w:val=\"clear\" w:color=\"auto\" w:fill=\"\($0)\"/>" } ?? ""
            return "<w:tc><w:tcPr><w:tcW w:w=\"\(width)\" w:type=\"dxa\"/>\(shadingXML)</w:tcPr>"
                + paragraph(text, size: 20, bold: bold, color: color, alignment: alignment, spaceAfter: 0)
                + "</w:tc>"
        }

        let widths = [1800, 4200, 1800, 1800]
        var tableRows: [String] = []
        let header = ["Date", "Merchant", "Amount", "Kind"].indices.map { index in
            cell(["Date", "Merchant", "Amount", "Kind"][index], width: widths[index], bold: true, color: "FFFFFF", shading: "0288DD", alignment: index == 2 ? "right" : nil)
        }.joined()
        tableRows.append("<w:tr><w:trPr><w:tblHeader w:val=\"true\"/></w:trPr>\(header)</w:tr>")
        for row in statement.rows {
            let amountColor = row.colorHex.replacingOccurrences(of: "#", with: "").uppercased()
            tableRows.append(
                "<w:tr>"
                    + cell(row.date, width: widths[0])
                    + cell(row.merchant, width: widths[1])
                    + cell(row.amount, width: widths[2], color: amountColor, alignment: "right")
                    + cell(row.kind, width: widths[3], color: amountColor)
                    + "</w:tr>"
            )
        }
        let borders = ["top", "left", "bottom", "right", "insideH", "insideV"]
            .map { "<w:\($0) w:val=\"single\" w:sz=\"4\" w:space=\"0\" w:color=\"E5E7EB\"/>" }
            .joined()
        let grid = widths.map { "<w:gridCol w:w=\"\($0)\"/>" }.joined()
        let table = "<w:tbl><w:tblPr><w:tblW w:w=\"\(widths.reduce(0, +))\" w:type=\"dxa\"/><w:tblBorders>\(borders)</w:tblBorders></w:tblPr><w:tblGrid>\(grid)</w:tblGrid>\(tableRows.joined())</w:tbl>"

        var body: [String] = []
        body.append(paragraph("S T A G E", size: 36, bold: true, color: "0288DD", spaceAfter: 40))
        body.append(paragraph("TRANSACTION STATEMENT", size: 20, bold: true, color: "6B7280", spaceAfter: 120))
        body.append(paragraph(statement.householdName, size: 36, bold: true, spaceAfter: 60))
        body.append(paragraph(statement.dateRange, size: 26, color: "6B7280", spaceAfter: 40))
        if let filterLine = statement.filterLine {
            body.append(paragraph(filterLine, size: 26, bold: true, color: "0288DD", spaceAfter: 40))
        }
        body.append(paragraph(statement.generatedLine, size: 24, color: "6B7280", spaceAfter: 240))
        body.append(table)
        body.append(paragraph("", size: 20, spaceAfter: 120))
        if statement.totals.totalInCents > 0 {
            body.append(paragraph("Total In    \(statement.totalInText)", size: 24, color: "1D4ED8", spaceAfter: 40))
        }
        if statement.totals.totalOutCents > 0 {
            body.append(paragraph("Total Out    \(statement.totalOutText)", size: 24, spaceAfter: 40))
        }
        body.append(paragraph("Net    \(statement.netText)", size: 26, bold: true, color: "0288DD", spaceAfter: 40))

        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body>\(body.joined())<w:sectPr><w:pgSz w:w="12240" w:h="15840"/><w:pgMar w:top="720" w:right="720" w:bottom="720" w:left="720"/></w:sectPr></w:body></w:document>
        """
    }

    // MARK: - Totals

    /// Total in / total out / net over the exported set. The
    /// direction is decided by KIND, not by the display sign: a
    /// charge displays as a bare "$12.34" (no minus), but it is
    /// still money out — a sign-based split would count every
    /// charge as money in. Money-in kinds (income / refund /
    /// cashback) count toward In at their display magnitude;
    /// transfers split by their flipped display sign (money in
    /// vs money out); every other kind (charge, fund charge,
    /// charity, payment) counts toward Out at its display
    /// magnitude. Zero rows count toward neither.
    public static func totals(transactions: [Transaction]) -> TransactionExportTotals {
        var totalIn = 0
        var totalOut = 0
        for transaction in transactions {
            let signed = displaySignedCents(for: transaction)
            if transaction.isInflow {
                totalIn += abs(signed)
            } else if transaction.kind == .transfer {
                if signed > 0 {
                    totalIn += signed
                } else if signed < 0 {
                    totalOut += -signed
                }
            } else if signed != 0 {
                totalOut += abs(signed)
            }
        }
        return TransactionExportTotals(totalInCents: totalIn, totalOutCents: totalOut)
    }

    // MARK: - Row colour + charts (build 59, Nov 22, 2026)

    /// The row's colour from the app's transaction colour code
    /// (owner, Nov 22, 2026 — the branded PDF reads like the
    /// app's list): money-in kinds deep blue #1d4ed8, Charity
    /// primary blue #2f6bff, transfers muted grey #6b7280,
    /// excluded rows muted grey, a zero amount ink, everything
    /// else Spending ink #0f172a. Mirrors the app's
    /// `amountDisplay` colour rule (kit-pinned here so the PDF
    /// and the list can never drift apart).
    public static func rowColorHex(for transaction: Transaction) -> String {
        if transaction.excluded || transaction.state == .excluded {
            return DesignTokens.mutedHex
        }
        if transaction.amountCents == 0 { return DesignTokens.inkHex }
        if let fixed = transaction.kind.fixedAmountColorHex { return fixed }
        if transaction.isInflow { return DesignTokens.deepHex }
        return DesignTokens.inkHex
    }

    /// The donut-slice colour for one money-out kind: Charge is
    /// Spending ink, Charity primary blue, Payment muted grey,
    /// Fund Charge fund amber, Transfer mid blue, anything else
    /// light blue. All brand tokens — never a guessed hex. Build
    /// 67: Expense is Spending ink, like a charge — it is money
    /// out, and the list and detail render it ink too.
    public static func chartColorHex(for kind: TransactionKind) -> String {
        switch kind {
        case .charge: return DesignTokens.inkHex
        case .charity: return DesignTokens.primaryHex
        case .payment: return DesignTokens.mutedHex
        case .fundCharge: return DesignTokens.fundHex
        case .transfer: return DesignTokens.midHex
        case .expense: return DesignTokens.inkHex
        default: return DesignTokens.lightHex
        }
    }

    /// The statement's summary charts, built from the same
    /// transactions as the table — so the charts and the rows
    /// always agree. Three donuts, in order: Money In vs Money
    /// Out; Money Out by kind; Tzedaka's share of Money Out.
    /// A chart is left out when it has nothing to show (no money
    /// in or out at all; no charity yet), and a slice is left out
    /// when its amount is zero — a donut never carries an empty
    /// wedge. Build 74 (owner, Nov 25, 2026): a chart is ALSO left
    /// out when it would be a SINGLE slice — a 100% donut (or the
    /// build-68 single-slice dot) reads as ugly and
    /// claustrophobic, and a donations-only set needs no Summary
    /// at all: the table + totals tell the story. So every chart
    /// needs 2+ slices to appear; when all three would be
    /// single-slice the Summary section is omitted entirely (the
    /// renderer draws it only when `charts` is non-empty).
    /// Slices are biggest first, so the legend reads in size order.
    public static func charts(transactions: [Transaction]) -> [TransactionExportChart] {
        let totals = totals(transactions: transactions)
        var result: [TransactionExportChart] = []

        // 1. Money In vs Money Out.
        var inOutSlices: [TransactionExportChartSlice] = []
        if totals.totalInCents > 0 {
            inOutSlices.append(TransactionExportChartSlice(
                label: "Money In", cents: totals.totalInCents,
                colorHex: DesignTokens.deepHex,
                amountText: MoneyFormat.formatCents(totals.totalInCents)
            ))
        }
        if totals.totalOutCents > 0 {
            inOutSlices.append(TransactionExportChartSlice(
                label: "Money Out", cents: totals.totalOutCents,
                colorHex: DesignTokens.inkHex,
                amountText: MoneyFormat.formatCents(totals.totalOutCents)
            ))
        }
        if inOutSlices.count >= 2 {
            result.append(TransactionExportChart(title: "Money In vs Out", slices: inOutSlices))
        }

        // 2. Money Out by kind (the spending breakdown).
        var byKind: [TransactionKind: Int] = [:]
        for transaction in transactions {
            let signed = displaySignedCents(for: transaction)
            let outCents: Int
            if transaction.isInflow {
                continue
            } else if transaction.kind == .transfer {
                guard signed < 0 else { continue }
                outCents = -signed
            } else {
                guard signed != 0 else { continue }
                outCents = abs(signed)
            }
            byKind[transaction.kind, default: 0] += outCents
        }
        let kindSlices = byKind
            .filter { $0.value > 0 }
            .sorted { $0.value > $1.value }
            .map { kind, cents in
                TransactionExportChartSlice(
                    label: kindName(forKind: kind),
                    cents: cents,
                    colorHex: chartColorHex(for: kind),
                    amountText: MoneyFormat.formatCents(cents)
                )
            }
        if kindSlices.count >= 2 {
            result.append(TransactionExportChart(title: "Spending by Kind", slices: kindSlices))
        }

        // 3. Tzedaka's share of Money Out — only when there is
        // something to compare it against. A donations-only set
        // (Tzedaka is 100% of Money Out) has no second slice, so
        // the chart is omitted, not drawn as a single dot.
        let charityCents = byKind[.charity] ?? 0
        if totals.totalOutCents > 0, charityCents > 0 {
            let rest = totals.totalOutCents - charityCents
            if rest > 0 {
                result.append(TransactionExportChart(title: "Tzedaka Share", slices: [
                    TransactionExportChartSlice(
                        label: "Tzedaka", cents: charityCents,
                        colorHex: DesignTokens.primaryHex,
                        amountText: MoneyFormat.formatCents(charityCents)
                    ),
                    TransactionExportChartSlice(
                        label: "Everything Else", cents: rest,
                        colorHex: DesignTokens.tertiaryHex,
                        amountText: MoneyFormat.formatCents(rest)
                    ),
                ]))
            }
        }

        return result
    }

    // MARK: - Date range + PDF statement model

    /// Today's date as `YYYY-MM-DD` in New York.
    public static func todayString(date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.timeZone = TimeZone(identifier: "America/New_York") ?? .current
        return formatter.string(from: date)
    }

    /// The range the exported set covers, from its own dates:
    /// "Nov 1, 2026 – Nov 18, 2026", one date alone, or "All
    /// Transactions" when the set is empty (nothing to range over).
    public static func dateRangeLabel(transactions: [Transaction]) -> String {
        let dates = transactions.map(\.date).sorted()
        guard let first = dates.first, let last = dates.last else {
            return "All Transactions"
        }
        if first == last { return MoneyFormat.fmtLong(first) }
        return "\(MoneyFormat.fmtLong(first)) – \(MoneyFormat.fmtLong(last))"
    }

    /// The statement content the PDF renderer draws: header
    /// (household, range, generated date), one row per transaction
    /// (date, merchant, amount, kind), footer totals. Rows keep
    /// the order given. Merchant names resolve through the rules
    /// + aliases, like the list, so the statement reads the same
    /// names the app shows.
    public static func pdfStatement(
        transactions: [Transaction],
        householdName: String,
        generatedDate: String = todayString(),
        filterLine: String? = nil,
        rules: [MerchantRule] = [],
        aliases: [MerchantAlias] = []
    ) -> TransactionExportPDFStatement {
        let totals = totals(transactions: transactions)
        let rows = transactions.map { transaction in
            TransactionExportPDFRow(
                date: MoneyFormat.fmtLong(transaction.date),
                merchant: merchantDisplay(for: transaction, rules: rules, aliases: aliases),
                amount: amountText(for: transaction),
                kind: kindName(for: transaction),
                colorHex: rowColorHex(for: transaction)
            )
        }
        return TransactionExportPDFStatement(
            householdName: householdName,
            dateRange: dateRangeLabel(transactions: transactions),
            generatedLine: "Generated \(MoneyFormat.fmtLong(generatedDate))",
            filterLine: filterLine,
            rows: rows,
            totals: totals,
            totalInText: MoneyFormat.formatCents(totals.totalInCents),
            totalOutText: MoneyFormat.formatCents(totals.totalOutCents),
            netText: MoneyFormat.signedNetText(cents: totals.netCents),
            charts: charts(transactions: transactions)
        )
    }
}
