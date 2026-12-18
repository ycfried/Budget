// STAGE — In-app walkthrough (build 48, owner Nov 19, 2026;
// refreshed Nov 26, 2026 — owner: "update walkthrough for new
// users to be perfect and up to date with sizing, pages, pop ups,
// style etc."; expanded Nov 26, 2026 — owner: a THOROUGH tour
// that actually USES the allowance and the Calculator, in the
// owner's own order: the 3 main pages first, then connecting the
// bank (Plaid, email optional), then the allowance, then Tzedaka,
// then everything else — with a full debt section and the Savings
// system explained as saving toward something specific, not a
// general savings account).
//
// The first-run guided tour: one element at a time, arrows pointing,
// one short plain line each. 39 steps, ~5 minutes — long enough
// that nobody is lost, short enough that nobody loses patience.
// Shows once on first entry to Home after sign-up AND the
// household is set (invite-only — join-by-code),
// skippable at any point, re-playable from Settings ("Replay Tutorial").
//
// The v3 plan (owner's order, Nov 26, 2026):
//   Welcome — the core idea: the app suggests, from your own
//     rules, what to spend, what to put aside, and what to give —
//     and tracks it all in one place.
//   Section 1 — the 3 main pages: Home, Transactions, Funds.
//   Section 2 — connect: the bank through Plaid (Settings >
//     Connections), email alerts as an optional second layer.
//   Section 3 — the allowance: the Weekly Allowance sheet (the
//     week's numbers, the week close, Adjust / Set New) and the
//     Calculator (income, household + lifestyle, recurring
//     expenses, giving rate, the suggestion — which never applies
//     itself; Set New Allowance is how a suggestion is used).
//   Section 4 — Tzedaka: 10% of what comes in, the Available
//     figure on the card, the rate, the actions.
//   Section 5 — everything else: + Add (purchase / donation /
//     record income), open a row (and tag a charge as a recurring
//     expense from its Actions), search + filters, Needs Review,
//     Export, merchant names + rules, Savings (saving toward
//     something specific, or covering a week that goes over),
//     Debt (what carried debt is, the weekly payment rule, paying
//     it down / clearing it).
//   Close — "That's the app — you're set."
// Cut (recorded in the plan file): sign-up / household / rules /
// members (onboarding guides those), profile & settings
// (discoverable — except Connections, which the tour opens),
// bank & Gmail beyond the Connect steps (explained on the
// Connect screen), reorder / hide-show (power feature).
//
// How it works: each target view reports its bounds as an
// `Anchor<CGRect>` via `.tourAnchor(_:)` (see TourAnchorKey); the
// overlay in that container resolves the current step's anchor in
// its own layout pass and draws a dim overlay with a cutout around
// the target, a border, and a tooltip card with the one line +
// Back / Skip tour / Next (or Done). The tour drives
// `appState.selectedTab` as it moves between screens, and opens
// the Charity card / expands the first row where the step needs
// it. The lines are name-agnostic, so no fund-name substitution
// is needed — but any line added later must read the household's
// CURRENT display names from `appState.fundNames`, never hardcode
// defaults.
//
// Sheets (Nov 26, 2026 — the tour walks THROUGH them, not just
// at their entry buttons): a step's `sheet` says which sheet it
// lives in (nil for shell steps). `goToStep` drives
// `appState.tourSheet` (and `showSettings` for the Settings
// steps); each presenting view observes it and opens/closes its
// sheet only while the tour is active, so manual sheet use is
// never fought. Each sheet/cover renders its own
// `TourOverlayView` inside itself, gated on the current step
// belonging to that sheet — and the SHELL overlay is gated OFF
// for sheet steps (`currentStep.sheet == nil`, AppShellView): a
// medium-detent / fitted sheet leaves the presenting view
// visible above it, so an ungated shell overlay rendered a SECOND
// tooltip over Home (owner, Nov 27, 2026 — duplicate tooltip +
// huge empty highlight box, e.g. step 15). If the user dismisses
// a tour sheet by hand, the anchors leave with the sheet, so the
// shell overlay shows the tooltip with no cutout and Next still
// advances — no auto-advance on manual dismiss, by design.
// The Weekly sheet's overlay lives in `FittedSheetOnIPad`
// (HomeView), so its GeometryReader measures the sheet viewport,
// not the iPhone scroll content; the Calculator's lives on
// `WeeklyBudgetCalculatorSheet`'s root; the Add cover's on
// `AddTransactionView`'s root; the Settings one on the shell's
// settingsCover NavigationStack.

import SwiftUI
import OnBudgetKit

/// The walkthrough's anchor points — the real UI elements the tour
/// points at. Views report their bounds as anchors via `.tourAnchor(_:)`.
public enum TourAnchor: String, CaseIterable {
    /// Home — the Spending hero (the one number).
    case spendingHero
    /// Home — the Tzedaka card.
    case charityCard
    /// Funds — the Charity rate editor (change the rate; 0%
    /// pauses giving — there is no Off switch, 0% IS off).
    case charityRules
    /// Funds — the Tzedaka action buttons in the expanded
    /// Tzedaka card: Add to Tzedaka (solid blue) + Record a
    /// Donation (ink outline). Admin-only: the row does not
    /// exist for members, so the step is skipped for them.
    case charityActions
    /// Funds — the Spending card's blue Calculate button, which
    /// opens the Weekly Budget Calculator. The tour expands the
    /// Spending card for this step.
    case calculatorButton
    /// Transactions — the + Add button.
    case addButton
    /// Transactions — the list.
    case transactionsList
    /// Transactions — the first row.
    case firstRow
    /// Transactions — the search field (live-as-you-type; there
    /// is no Search button — Filters is a separate header button).
    case searchBar
    /// Transactions — the Filters button in the header. The
    /// Search + Filters step spotlights it as its OWN white
    /// box, separate from the search bar's (owner, Dec 17,
    /// 2026 — one big box over header + count + search read
    /// as pointing at everything and nothing).
    case filtersButton
    /// Funds — the Savings card.
    case savingsCard
    /// Funds — the Debt card (renamed from "Overspent (Past)"
    /// in build 70).
    case debtCard
    /// The shell's PageSelectControl (Home / Transactions /
    /// Funds) — build 65, the single page select, rendered by
    /// the shell above the tab content. The Funds-tab step
    /// points at it; it used to point at the bottom tab bar's
    /// Funds item, which no longer exists (no TabView).
    case pageSelect
    /// Weekly sheet — the numbers card (Allowance / Base /
    /// Spent / Balance / debt rows). Shared by the weekClose
    /// step, which talks about the same numbers.
    case weeklyNumbers
    /// Weekly sheet — the "Adjust This Week's Allowance" row.
    /// Admin-only: the row does not exist for members.
    case weeklyAdjust
    /// Weekly sheet — the "Set New Allowance" row. Admin-only.
    case weeklySetNew
    /// Weekly sheet — the "Weekly Allowance Calculator" row.
    case weeklyCalcRow
    /// Calculator — the fixed suggestion block at the top
    /// ("Suggested Weekly Allowance"). Shared by the calcApply
    /// step, which talks about the same suggestion.
    case calcSuggestion
    /// Calculator — the Expected Income card.
    case calcIncome
    /// Calculator — the Household Size + Spending Style card (one
    /// card holding both).
    case calcHousehold
    /// Calculator — the Recurring Expenses card.
    case calcExpenses
    /// Calculator — the Expected Tzedaka (giving rate) section.
    case calcCharity
    /// Add cover — the Purchase option button.
    case addPurchase
    /// Add cover — the Donation option button. Admin-only.
    case addDonation
    /// Add cover — the Record Income option button. Admin-only.
    case addIncome
    /// Funds — the expanded Savings card's Add / Take actions
    /// ("Add Money" + "Take Money Out"). Admin-only: the row
    /// does not exist for members.
    case savingsActions
    /// Funds — the expanded Debt card's Pay / Clear actions
    /// ("Pay from [Fund]" + Adjust / Clear Debt). Admin-only.
    case debtActions
    /// Funds — the Debt Repayment Rule section inside the
    /// expanded Debt card (percent / fixed / off / all).
    case debtRule
    /// Settings > Connections — the Bank Connection card
    /// (Plaid). Lives on the Connections subpage, which the
    /// tour opens by driving the shell's Settings path.
    case bankConnection
    /// Settings > Connections — the Email Alerts card (Gmail).
    /// Same subpage as the bank card.
    case emailAlerts
    /// Transactions — the Needs Review banner (admin-only, only
    /// rendered when review items exist).
    case needsReviewBanner
    /// Transactions — the ⋯ "More" menu button in the header.
    /// The Merchants row lives inside that menu (admin-only),
    /// so the Merchant Names step spotlights the menu itself.
    /// Reported by a clear overlay on the Menu (Dec 17, 2026)
    /// — an anchor inside the Menu label never delivered.
    case merchantsChip
    /// Home — the banner stack (unlinked refund / money-move /
    /// late / surplus). Dec 17, 2026: demo mode seeds an
    /// unlinked refund, so this banner always renders in the
    /// tour and the step spotlights the real banner.
    case homeBanner
    /// Review page — the Possible Duplicates section card.
    /// Demo mode seeds a pending duplicate pair.
    case reviewDuplicates
    /// Review page — the Refunds section card. Demo mode
    /// seeds an unlinked refund waiting there.
    case reviewRefunds
    /// Funds — the first active event fund card. Demo mode
    /// seeds a Family Trip fund with money spent.
    case eventFundCard
    /// Funds — the "Leftover at week close" row inside the
    /// expanded Debt card (where leftover money goes).
    case surplusChoice
    /// Funds — the Weekly Set-Aside editor inside the
    /// expanded Extra Spending card.
    case extraSetAside
    /// Funds — the Tzedaka breakdown (Available / Given /
    /// Pending / Total) inside the expanded Tzedaka card.
    case charityBreakdown
    /// Settings > Connections — the Sync button in the Bank
    /// Connection card (the Syncing step points at the button,
    /// not the whole card).
    case bankSyncButton
    /// Settings > App — the App Walkthrough card (replay).
    case helpCard
    /// Export sheet — the Format picker (PDF / Excel / Word)
    /// at the top of the sheet ONLY (owner, Dec 17, 2026: the
    /// anchor used to wrap the preview list too, so the
    /// highlight box covered the preview and the format
    /// buttons sat offscreen).
    case exportChoices
    /// Actions sheet — the counting rows (Purchase / Income /
    /// Tzedaka / Expense / Split / Edit Merchant).
    case actionsCounting
    /// Actions sheet — the Spending Fund tag section
    /// (Extra Spending + event funds).
    case actionsTagFund
    /// Actions sheet — the Remove group (Exclude + Delete).
    case actionsRemove
    /// Funds — the + Add New Fund button (top row).
    case addEventFund
    /// Settings > Household & Members — the invite code row
    /// (code + Copy + Share).
    case householdInvite
    /// Settings > Household & Members — the members list
    /// (roles + Make Admin / Remove buttons).
    case householdMembers
    /// Actions sheet Split flow — the Tzedaka / Exclude
    /// amount fields and the Spending remainder.
    case actionsSplitFields
    /// Merchant rule editor — the name / Show As fields at
    /// the top of the editor page.
    case merchantEditorFields
}

extension TourAnchor {
    /// Extra bottom padding added to a FALLBACK (value-based)
    /// frame in `TourState.setFrame`. The charity/debt rule
    /// sections keep 12pt (their frames can land ~11pt short
    /// while the card settles — Nov 28, 2026); the first
    /// transaction row gets NONE, because 12pt + the cutout's
    /// air drew the Open-a-Row spotlight over the next row
    /// (owner, Dec 17, 2026). Every other anchor reports
    /// through anchorPreference and never reads this.
    var fallbackBottomPad: CGFloat {
        switch self {
        case .charityRules, .debtRule: return 12
        default: return 0
        }
    }

    /// Air between the target and the spotlight border. The
    /// first row sits directly above the next row, so its
    /// cutout is tight (4pt) and never overlaps the row below;
    /// everything else keeps the roomy 10pt.
    var spotlightPadding: CGFloat {
        self == .firstRow ? 4 : 10
    }
}

/// One step of the walkthrough (v3 plan, 39 steps — grouped
/// by page, Nov 27, 2026). The `line` is the one short plain line
/// the tooltip shows; `tab` is the screen the step lives on (nil
/// for the Settings steps, which present over the current tab);
/// `anchor` is the element the arrow points at (nil only for
/// Welcome and Close, which have no target); `sheet` is the sheet
/// the step lives in (nil for shell steps — the overlay drives
/// `appState.tourSheet` from it, and `showSettings` for the
/// Settings steps).
///
/// Nov 27, 2026 (owner — the video "looks a bit out of
/// order"): the steps used to run by TOPIC (pages, connect,
/// allowance, Tzedaka, everything else), which hopped between
/// pages 14 times in 30 steps — Home, Transactions, Funds,
/// Settings, back to Home, Funds, Home, Funds, Transactions,
/// Funds, Home — so the viewer was yanked around and the
/// giving story was split across a tab hop (charityCard on
/// Home, charityRules on Funds). The order is now grouped BY
/// PAGE, so each page is visited exactly once: every Home step,
/// then every Transactions step, then every Funds step, then
/// Connect (Settings), then Close. Each page's overview leads
/// its own section, and the sheets (Weekly, Calculator, Add)
/// sit inside their page's section. Same 39 steps, same lines —
/// only the order changed.
///
/// The through-line (owner, Nov 26, 2026 — the CORE IDEA): the
/// app suggests, from the user's OWN rules, what to spend each
/// week, what to put aside, and what to give — and tracks it all
/// in one place. The Welcome step opens with it, the Close step
/// closes with it, and the three strands run through the tour:
/// the allowance steps are the "what to spend" suggestion, the
/// Savings steps are the "what to put aside" suggestion, the
/// Tzedaka steps are the "what to give" suggestion.
public enum TourStep: Int, CaseIterable {
    // Dec 17, 2026 (owner — spotlights inaccurate, steps out
    // of page order; walkthrough now runs in the seeded demo
    // household, so every element below is on screen): steps
    // follow the VISUAL order of each page, top to bottom, in
    // the demo household's default layout — Home (banner,
    // Spending, Weekly sheet, Tzedaka, widget note), then
    // Transactions (header, search, banner, Review page, list
    // row), then Funds in card order (Spending/Calculator,
    // Extra Spending, Tzedaka, Debt, event funds below the
    // built-in cards), then Settings, then Close.
    // Owner final order (Dec 17, 2026): everything in its
    // right place, no page hopping — Home + Calculator, then
    // Transactions in visual order (header menu, Export,
    // Review banner/page, row Actions), then Funds (add
    // button at the top), then Settings in hub order
    // (Profile, Household, Connections, Help).
    // Section 1 — Home + Calculator.
    case welcome
    case homePage
    case homeBanners
    case spendingNumber
    case weeklyBudget
    case weeklyNumbers
    case weekClose
    case weeklyAdjust
    case weeklySetNew
    case weeklyCalculatorRow
    case calcSuggestion
    case calcIncome
    case calcExpenses
    case calcCharity
    case calcHousehold
    case calcApply
    case charityCard
    case widget
    // Section 2 — Transactions + Actions + Export + Review.
    case transactionsPage
    case addButton
    case addPurchase
    case addDonation
    case addIncome
    case searchFilters
    case merchantRules
    case export
    case needsReview
    case reviewDuplicates
    case reviewRefunds
    case openRow
    case actionsCounting
    case actionsSplit
    case merchantEditor
    case actionsRemove
    case actionsTagFund
    // Section 3 — Funds, in the demo's card order.
    case fundsPage
    case addEventFund
    case savingsCard
    case extraSetAside
    case savingsActions
    case charityIncome
    case charityRules
    case charityActions
    case debtCard
    case debtIdea
    case debtRule
    case surplusChoice
    case debtActions
    case eventFunds
    // Section 4 — Settings: Connections, Profile, Household.
    case householdInvite
    case householdMembers
    case connectBank
    case bankSync
    case connectEmail
    case helpReplay
    case close

    public var title: String {
        switch self {
        case .welcome: return "Welcome to STAGE"
        case .homePage: return "Home"
        case .spendingNumber: return "What You Can Spend"
        case .weeklyBudget: return "Weekly Allowance"
        case .weeklyNumbers: return "The Week's Numbers"
        case .weekClose: return "When the Week Ends"
        case .weeklyAdjust: return "Adjust This Week"
        case .weeklySetNew: return "Set a New Allowance"
        case .weeklyCalculatorRow: return "The Calculator"
        case .charityCard: return "Tzedaka"
        case .homeBanners: return "Banners Explain"
        case .widget: return "The Widget"
        case .transactionsPage: return "Transactions"
        case .addButton: return "Add by Hand"
        case .addPurchase: return "Add a Purchase"
        case .addDonation: return "Record a Donation"
        case .addIncome: return "Record Income"
        case .openRow: return "Open a Row"
        case .searchFilters: return "Search and Filters"
        case .needsReview: return "Needs Review"
        case .reviewDuplicates: return "Duplicates"
        case .reviewRefunds: return "Refunds"
        case .export: return "Export"
        case .merchantRules: return "Merchant Names and Rules"
        case .actionsSplit: return "Split a Purchase"
        case .merchantEditor: return "The Merchant Editor"
        case .fundsPage: return "Funds"
        case .charityRules: return "Your Tzedaka Rate"
        case .charityActions: return "Add to Tzedaka"
        case .charityIncome: return "Income Sets Aside Tzedaka"
                case .calcSuggestion: return "The Suggestion"
        case .calcIncome: return "Expected Income"
        case .calcHousehold: return "Household and Lifestyle"
        case .calcExpenses: return "Recurring Expenses"
        case .calcCharity: return "Tzedaka in the Math"
        case .calcApply: return "Using the Suggestion"
        case .savingsCard: return "Extra Spending"
        case .savingsActions: return "Add and Take Out"
        case .extraSetAside: return "Weekly Set-Aside"
        case .eventFunds: return "Event Funds"
        case .debtCard: return "Overspent (Past)"
        case .debtIdea: return "Overspent (Past)"
        case .debtRule: return "Overspent (Past) Payment Rule"
        case .debtActions: return "Paying Overspent (Past) Down"
        case .surplusChoice: return "Leftover Money"
        case .connectBank: return "Connect Your Bank"
        case .connectEmail: return "Email Alerts (Optional)"
        case .bankSync: return "Syncing"
        case .actionsCounting: return "Transaction Actions"
        case .actionsTagFund: return "Tag It to a Fund"
        case .actionsRemove: return "Exclude or Delete"
        case .addEventFund: return "Add an Event Fund"
        case .householdInvite: return "Share Your Household"
        case .householdMembers: return "Members and Roles"
        case .helpReplay: return "Help, Any Time"
        case .close: return "You're Set"
        }
    }

    public var line: String {
        switch self {
        case .welcome:
            return "This is a demo household with sample numbers, so you can see everything. STAGE suggests what to spend each week, what to put aside, and what to give to Tzedaka — and tracks it all in one place. Your own account is untouched."
        case .homePage:
            return "This is Home — your week at a glance: what is left to spend, and what is set aside for Tzedaka."
        case .transactionsPage:
            return "This is Transactions — everything that came in and went out, all in one place."
        case .fundsPage:
            return "This is Funds — Spending, Extra Spending, Tzedaka, Overspent (Past), and event funds. Tap a card to open it."
        case .connectBank:
            return "Connect your bank here, and your purchases show up on their own."
        case .connectEmail:
            return "Email alerts are optional. Connect them too, and purchases can show up faster."
        case .spendingNumber:
            return "This is what you have left to spend this week."
        case .weeklyBudget:
            return "Tap this card to open the Weekly Allowance — the week's numbers, and the Calculator that works them out."
        case .weeklyNumbers:
            return "Here is the week, line by line — what you started with, what was set aside, what you spent, and what is left."
        case .weekClose:
            return "When the week ends, leftover money goes where you chose — paying down debt is the usual choice. A banner on Home always says what moved."
        case .weeklyAdjust:
            return "Need more or less just this week? Change this week only. Next week goes back to normal."
        case .weeklySetNew:
            return "This changes your allowance for every week from now on."
        case .weeklyCalculatorRow:
            return "Not sure what your allowance should be? The Calculator works it out from your income and regular expenses."
        case .charityCard:
            return "This is your Tzedaka money — 10% of what comes in, to start. The big number is what is available to give."
        case .charityRules:
            return "You set the Tzedaka rate. Set it to 0% to pause it."
        case .charityActions:
            return "Tap Add to Tzedaka to put in extra, or Record a Donation for a gift you gave in cash."
        case .calcSuggestion:
            return "This is the suggested weekly allowance, worked out from your own numbers below."
        case .calcIncome:
            return "Put in what your household expects to earn each month."
        case .calcHousehold:
            return "How many people the money covers, and how much to hold back so life stays comfortable."
        case .calcExpenses:
            return "Your regular monthly costs — rent, bills, subscriptions. These come off before the suggestion."
        case .calcCharity:
            return "Your Tzedaka rate is part of the math. Change it here and the suggestion updates."
        case .calcApply:
            return "The Calculator only suggests. It never changes your allowance by itself — to use this number, set it as your new allowance."
        case .addButton:
            // Nov 26, 2026: + Add opens the options popup
            // (Purchase / Donation / Record Income — members see
            // Purchase only), it no longer adds a purchase
            // directly, so the line stays role-neutral.
            return "Tap here to add something by hand — a purchase, a donation, or income."
        case .addPurchase:
            return "Add a purchase by hand — what you bought, and how much it cost."
        case .addDonation:
            return "Record a donation you gave in cash, so it comes off your Tzedaka balance."
        case .addIncome:
            return "Record money that came in, like a paycheck. Income sets aside Tzedaka on its own."
        case .openRow:
            // Tag-as-Expense lives only behind the row's Actions
            // sheet (TransactionActionsSheet), never in the row
            // itself — so there is no tagExpense step; the idea
            // is folded into this line instead.
            return "Tap any row to open it. From Actions you can split it between Spending, Tzedaka, and Exclude, tag it to a fund, mark it a recurring expense, or exclude it."
        case .searchFilters:
            return "Search looks through your whole history. Filters narrow the list by week, kind, card, or fund. Load More shows the next rows."
        case .needsReview:
            return "When something needs a look — a possible duplicate, a refund to place — this banner shows up. Tap it to sort it out."
        case .export:
            // Export lives inside the ⋯ menu (there is no
            // standalone Export button), so the step points at
            // the menu and says so.
            return "Export sends your transactions out as a file — pick PDF, Excel, or Word up top. The preview underneath shows exactly what the file will contain. You open Export from the ⋯ menu on Transactions."
        case .merchantRules:
            // Merchant Names lives inside the same ⋯ menu
            // (admin-only), so this step points at the menu too.
            return "Merchant names are in this menu too. The Merchant page lists all your merchants and their rules in one place. Rename a merchant or set its rule once — name, kind, icon — and it applies to every matching row, past and future."
        case .actionsSplit:
            return "Split divides one purchase between categories: part Spending, part Tzedaka, part Exclude. Type the Tzedaka and Exclude amounts — the rest is Spending, and the parts always add up to the full charge."
        case .merchantEditor:
            return "This is the merchant rule editor, opened from a transaction: Actions, then Edit Merchant. Set the name, kind, and icon once, and it applies to every matching row, past and future. The Merchant page in the ⋯ menu lists all merchants and rules together."
        case .savingsCard:
            // Owner, Nov 26, 2026 — the Savings system is NOT a
            // general savings account: it is saving toward a
            // SPECIFIC purchase, or covering a week that goes
            // over. The line says so, never "cushion".
            return "Extra Spending is for a specific purchase, or to cover a week that goes over. It is not a general savings account."
        case .savingsActions:
            return "Add money any time, or take money out — back to Spending, or to pay debt. A purchase tagged to Extra Spending does not count against your week."
        case .debtCard:
            return "Overspent (Past) lives here — what past weeks cost over your allowance. Open the card to pay it down or change the rule."
        case .debtIdea:
            return "This is the total still owed from past weeks that cost more than your allowance."
        case .debtRule:
            return "Part of each week's allowance pays the debt down before you spend — a percent, a fixed amount, or off."
        case .debtActions:
            return "Pay the debt down from Extra Spending or from this week's allowance, or adjust the total here."
        case .homeBanners:
            return "When money moves on its own — a week closing, a refund that needs a home — a banner here says what happened. Tap it to see why, or to change it."
        case .widget:
            return "Want these two numbers on your phone's Home Screen? Add the STAGE widget there, and Spending and Tzedaka stay in front of you without opening the app."
        case .reviewDuplicates:
            return "You get here by tapping the Needs Review banner on Transactions. Possible duplicates wait here. The same amount a few days apart might be one charge reported twice — weekly or monthly recurring charges are not flagged. Choose Same Purchase or Separate."
        case .reviewRefunds:
            return "You get here by tapping the Needs Review banner on Transactions. Refunds wait here too. Link a refund to the purchase it came from, or leave it unlinked and choose where the money goes — Spending, Tzedaka, Extra Spending, or Overspent (Past). Every choice stays listed under Refunds."
        case .charityIncome:
            return "When income comes in, your Tzedaka rate is set aside on its own. Available is what is ready to give; Given is what you already gave."
        case .extraSetAside:
            return "Extra Spending can take a set amount from every week on its own — the Weekly Set-Aside. Turn it on, pick the amount, and it leaves your allowance at the start of the week."
        case .eventFunds:
            return "For a trip, a simcha, or a season, make an event fund with a cap and dates. Tag purchases to it and it tracks what is left. Over the cap shows as a red negative number."
        case .surplusChoice:
            return "When a week ends with money left over, you choose where it goes — Overspent (Past), Extra Spending, Tzedaka, or an event fund. It never moves quietly; Home tells you."
        case .bankSync:
            return "Your bank syncs on its own. If a charge is missing, tap Sync — it pulls fresh from the bank. New charges can take a little while to appear."
        case .actionsCounting:
            return "Actions is where you fix how a row counts: Purchase, Income, Tzedaka, or a recurring Expense. Split divides one purchase between Spending, Tzedaka, and Exclude, and Edit Merchant renames it and sets its rule."
        case .actionsTagFund:
            return "Tag a purchase to Extra Spending or an event fund, and it counts against that fund instead of your week. Regular Spending untags it."
        case .actionsRemove:
            return "Exclude takes a row out of the spending math without deleting it. Delete moves it to the Trash, where the admin can bring it back."
        case .addEventFund:
            return "Tap + to make a new event fund — give it a name, a cap, and dates, then tag purchases to it from Actions."
        case .householdInvite:
            return "Share your household with this invite code — Copy it or Share it, and they join with the code when they sign up. Only the owner sees the code."
        case .householdMembers:
            return "Everyone in the household is listed with their role. The owner can make a member an Admin or remove them; Admins have full access except removing members."
        case .helpReplay:
            return "Forgot how something works? The walkthrough lives here in Settings, under App. Replay it any time — it always runs in the demo household."
        case .close:
            return "That is the whole app. This was the demo household — your own account is exactly as you left it. Replay the walkthrough any time from Settings, under App."
        }
    }

    public var tab: AppTab? {
        switch self {
        case .welcome, .homePage, .spendingNumber, .weeklyBudget, .weeklyNumbers, .weekClose, .weeklyAdjust, .weeklySetNew, .weeklyCalculatorRow, .calcSuggestion, .calcIncome, .calcHousehold, .calcExpenses, .calcCharity, .calcApply, .charityCard, .homeBanners, .widget:
            return .home
        case .connectBank, .connectEmail, .bankSync, .householdInvite, .householdMembers, .helpReplay:
            // Settings presents over the current tab — no switch.
            return nil
        case .transactionsPage, .addButton, .addPurchase, .addDonation, .addIncome, .openRow, .actionsCounting, .actionsSplit, .merchantEditor, .actionsTagFund, .actionsRemove, .searchFilters, .needsReview, .reviewDuplicates, .reviewRefunds, .export, .merchantRules:
            return .transactions
        case .fundsPage, .charityRules, .charityActions, .charityIncome, .savingsCard, .savingsActions, .extraSetAside, .eventFunds, .addEventFund, .debtCard, .debtIdea, .debtRule, .debtActions, .surplusChoice:
            return .funds
        case .close:
            return .home
        }
    }

    public var anchor: TourAnchor? {
        switch self {
        case .welcome:
            return nil
        // Nov 27, 2026 (accurate-rebuild): the three page-overview
        // steps have NO spotlight — just a centred tooltip, exactly
        // like `welcome`. They used to anchor to a single card
        // (homePage → .spendingHero, transactionsPage →
        // .transactionsList, fundsPage → .charityCard) while their
        // lines describe the WHOLE page, so the highlight lit one
        // card for a whole-page line (owner, Nov 27 — "very
        // inaccurate", "completely off"), and the Transactions list
        // frame pulled the bottom tab bar into the highlight. A
        // page-overview step has no single element to point at,
        // so there is no cutout — the dim + centred tooltip is
        // the accurate presentation. The spotlight stays only for
        // specific-element steps, where the anchor is one element
        // that can be measured exactly.
        // Dec 17, 2026: only the page overviews (and Welcome /
        // Close) have no spotlight. Every other step anchors to
        // a real element the demo household always renders.
        case .homePage, .transactionsPage, .fundsPage:
            return nil
        case .homeBanners:
            return .homeBanner
        case .widget:
            // Text only (owner, Dec 17, 2026): the widget lives
            // on the phone's Home Screen, not in the app, so
            // there is no card to spotlight — the Home page
            // stays bright behind the explainer.
            return nil
        case .reviewDuplicates:
            return .reviewDuplicates
        case .reviewRefunds:
            return .reviewRefunds
        case .eventFunds:
            return .eventFundCard
        case .surplusChoice:
            return .surplusChoice
        case .helpReplay:
            return .helpCard
        case .spendingNumber, .weeklyBudget:
            return .spendingHero
        case .connectBank:
            return .bankConnection
        case .bankSync:
            return .bankSyncButton
        case .connectEmail:
            return .emailAlerts
        case .weeklyNumbers, .weekClose:
            return .weeklyNumbers
        case .weeklyAdjust:
            return .weeklyAdjust
        case .weeklySetNew:
            return .weeklySetNew
        case .weeklyCalculatorRow:
            return .weeklyCalcRow
        case .calcSuggestion, .calcApply:
            return .calcSuggestion
        case .calcIncome:
            return .calcIncome
        case .calcHousehold:
            return .calcHousehold
        case .calcExpenses:
            return .calcExpenses
        case .calcCharity:
            return .calcCharity
        case .charityCard:
            return .charityCard
        case .charityRules:
            return .charityRules
        case .charityActions:
            return .charityActions
        case .charityIncome:
            return .charityBreakdown
        case .addButton:
            return .addButton
        case .addPurchase:
            return .addPurchase
        case .addDonation:
            return .addDonation
        case .addIncome:
            return .addIncome
        case .openRow:
            return .firstRow
        case .searchFilters:
            return .searchBar
        case .needsReview:
            return .needsReviewBanner
        case .export:
            return .exportChoices
        case .actionsCounting:
            return .actionsCounting
        case .actionsTagFund:
            return .actionsTagFund
        case .actionsRemove:
            return .actionsRemove
        case .addEventFund:
            return .addEventFund
        case .householdInvite:
            return .householdInvite
        case .householdMembers:
            return .householdMembers
        case .merchantRules:
            return .merchantsChip
        case .actionsSplit:
            return .actionsSplitFields
        case .merchantEditor:
            return .merchantEditorFields
        case .savingsCard:
            return .savingsCard
        case .savingsActions:
            return .savingsActions
        case .extraSetAside:
            return .extraSetAside
        case .debtCard, .debtIdea:
            return .debtCard
        case .debtRule:
            return .debtRule
        case .debtActions:
            return .debtActions
        case .close:
            return nil
        }
    }

    /// The sheet this step lives in, if any — the tour drives
    /// `appState.tourSheet` from it on every step change (and
    /// `showSettings` for `.settings`), so the tour walks
    /// THROUGH the Weekly sheet, the Calculator, the Add cover
    /// and Settings, instead of only pointing at their entry
    /// buttons. Nil for shell steps.
    public var sheet: TourSheet? {
        switch self {
        case .weeklyNumbers, .weekClose, .weeklyAdjust, .weeklySetNew, .weeklyCalculatorRow:
            return .weekly
        case .calcSuggestion, .calcIncome, .calcHousehold, .calcExpenses, .calcCharity, .calcApply:
            return .calculator
        case .addPurchase, .addDonation, .addIncome:
            return .add
        case .export:
            return .export
        case .actionsCounting, .actionsSplit, .merchantEditor, .actionsTagFund, .actionsRemove:
            return .actions
        case .connectBank, .connectEmail, .bankSync, .householdInvite, .householdMembers, .helpReplay:
            return .settings
        default:
            return nil
        }
    }

    /// Which Settings subpage a Settings step lives on (Dec 16,
    /// 2026 — full walkthrough): Connections for bank/email/sync,
    /// Profile for profile/delete, App for replaying help.
    var settingsSubpage: SettingsSubpage? {
        switch self {
        case .connectBank, .connectEmail, .bankSync: return .connections
        case .householdInvite, .householdMembers: return .household
        case .helpReplay: return .app
        default: return nil
        }
    }

    /// True for the steps that live on the Review page (Dec 17,
    /// 2026): the shell pushes Review for these steps and pops
    /// it for every other step, so the spotlight lands on the
    /// real section card in the demo household.
    var showsReviewPage: Bool {
        self == .reviewDuplicates || self == .reviewRefunds
    }


    /// Whether this step dims the page (owner, Dec 17, 2026):
    /// whole-page overview steps (Welcome, Home, Transactions,
    /// Funds, Close, and the text-only Widget note) show the page BRIGHT — tooltip only, no
    /// scrim at all. Only spotlight steps dim, and only
    /// outside the cutout.
    var dimsBackground: Bool { anchor != nil }

    /// The anchor the scroll-to should bring into view. The
    /// first row carries no `.id` (transaction identity — see
    /// TransactionsView), so Open a Row scrolls to the list;
    /// every other step scrolls to its own anchor.
    var scrollAnchor: TourAnchor? {
        self == .openRow ? .transactionsList : anchor
    }

    /// A second, separate spotlight box for steps that point
    /// at two elements (owner, Dec 17, 2026): Search + Filters
    /// boxes the search bar and the Filters button separately,
    /// never one box over the whole header.
    var secondaryAnchor: TourAnchor? {
        self == .searchFilters ? .filtersButton : nil
    }
}

/// Which sheet a tour step lives in (Nov 26, 2026 — the tour
/// walks through sheets, not just at them). `goToStep` drives
/// `appState.tourSheet` from `TourStep.sheet` on every step
/// change; each presenting view observes it and opens/closes its
/// sheet only while the tour is active. `.settings` is driven
/// the same way via `appState.showSettings` (the Settings cover
/// is shell-owned, not a per-view sheet).
/// Sheet sizing during the tour (owner, Dec 17, 2026):
/// popups/sheets the tour walks through open EXPANDED full
/// size (large detent) so content + spotlight + tooltip are
/// all visible — never a medium detent clipping the target.
/// Outside the tour the sheet keeps its normal detents.
public enum TourSheetPresentation {
    public static func detents(isTourSheet: Bool) -> Set<PresentationDetent> {
        isTourSheet ? [.large] : [.medium, .large]
    }
}

public enum TourSheet: Equatable {
    /// The Weekly Allowance sheet (Home).
    case weekly
    /// The Weekly Allowance Calculator sheet (Funds).
    case calculator
    /// The + Add full-screen cover (Transactions).
    case add
    /// The Settings full-screen cover (shell).
    case settings
    /// The Export full-screen cover (Transactions).
    case export
    /// The transaction Actions sheet (Transactions).
    case actions
}

/// The walkthrough's live state, owned by `AppViewModel` (`appState.tour`)
/// so Home, Transactions, Funds, the shell and Settings all read the
/// same tour. The "seen" flag is per household per device
/// (UserDefaults), so a new family member on their own device gets
/// the tour once, and a new household gets it once too.
///
/// Frames are NOT stored here for the anchor-based anchors (Nov 27,
/// 2026 — highlight fix, second attempt): the overlay resolves the
/// current step's anchor synchronously in its own layout pass (see
/// TourAnchorKey / TourOverlayView), so a stored frame can never go
/// stale when content above the anchor grows or a card expands. The
/// first attempt (Nov 27, 52acdde) stored frames reported by a
/// preference and re-collected on every layout pass — but the
/// preference only re-fired on scroll, never on a layout-driven move,
/// so the overlay kept drawing the frame from the first measurement
/// (loading / pre-expansion layout), up to ~85pt above the real
/// target. EXCEPTION (Nov 28, 2026 — fallback): three anchors
/// (.charityRules, .debtRule, .firstRow) never reach the overlay
/// through anchorPreference at all — the shell overlay receives
/// nothing for them (diagnostic runs 46082844316 and 46086053282;
/// the leaf move onto a Button inside the section did not arrive
/// either) — so THOSE THREE report value-based frames instead
/// (GeometryReader + TourAnchorFrameKey, the v2 mechanism) and the
/// overlay reads them from `frames` when the anchor is absent. The
/// step-change scroll-to re-scrolls 0.4s after the step change, and
/// scrolling re-fires the frame preference — but a frame captured
/// while the card / data is still settling does NOT correct itself
/// inside the step's dwell (run 46095315065: step 22's stored frame
/// stayed ~11pt short at the bottom for the whole dwell), so
/// `setFrame` pads every stored frame's bottom by 12pt (Nov 28,
/// 2026 — frame capture fix) to guarantee the cutout contains the
/// target's last text row.
@MainActor
public final class TourState: ObservableObject {
    @Published public var isActive = false
    @Published public var stepIndex = 0
    /// Anchor key → frame in the shell's "tourSpace" coordinate
    /// space — FALLBACK ONLY, for the three anchors anchorPreference
    /// never delivers (see the class comment). Written by the
    /// frame collector (tourFrameCollector) and by the reporting
    /// modifier's onAppear/onChange; read by TourOverlayView when
    /// the anchor is absent from its anchor dict.
    @Published public var frames: [TourAnchor: CGRect] = [:]

    public var steps: [TourStep] { TourStep.allCases }

    public var currentStep: TourStep {
        steps[min(max(stepIndex, 0), steps.count - 1)]
    }

    public var stepNumber: Int { stepIndex + 1 }

    public func start() {
        stepIndex = 0
        isActive = true
    }

    public func end() {
        isActive = false
        stepIndex = 0
    }

    public func setFrame(_ anchor: TourAnchor, _ frame: CGRect) {
        // Ignore degenerate frames (a view reporting before layout).
        guard frame.width > 0, frame.height > 0 else { return }
        // Nov 28, 2026 (tour highlight — frame capture fix): the
        // stored frame's bottom is padded by 12pt. The value-based
        // fallback frames are captured while the card / data above
        // the anchor is still settling (the Funds tab is on
        // skeletons at step 21 and the Charity / Debt card expands
        // exactly on the step change), and the step-change
        // scroll-to's re-fire does not deliver a corrected frame
        // inside the step's dwell — so the stored frame can land
        // ~11pt short of the target's last text row at the bottom
        // (run 46095315065, step 22: the cutout ended 33px / ~11pt
        // above the "Default Charity Rate / 10%" row's true bottom
        // and sliced the glyph tops; step 35 sat ~4px short the
        // same way). The cutout's own 10pt air does not cover a
        // short FRAME — it only pads a correct one — so the pad
        // lives here, on the stored frame. Dec 17, 2026: the pad
        // is per-anchor (`fallbackBottomPad`) — charity/debt
        // rules keep 12pt, the first row gets none (12pt + the
        // cutout air overlapped the next row). 12pt covers the
        // measured shortfall with room to spare and reproduces the
        // v3 geometry (footnote + rate row inside the cutout),
        // which passed. The tooltip sits 24pt below the padded
        // maxY, so the pad only moves it further clear. Top and
        // sides are untouched — only the bottom grows.
        let padded = CGRect(
            x: frame.origin.x,
            y: frame.origin.y,
            width: frame.width,
            height: frame.height + anchor.fallbackBottomPad
        )
        if frames[anchor] != padded {
            // Dec 1, 2026 (Transactions scroll glitch): when no
            // tour is running, the stored frames are only a
            // pre-capture for the tour's first step — do not chase
            // the scroll. The first row's frame in "tourSpace"
            // changes on every scroll tick, and every write here
            // publishes `frames`, re-rendering the shell on every
            // tick while the user scrolls. The first write per
            // anchor still lands (pre-capture), and once a tour
            // starts every write lands, so the highlight keeps
            // its live frame.
            if !isActive, frames[anchor] != nil { return }
            frames[anchor] = padded
        }
    }

    public func frame(for anchor: TourAnchor) -> CGRect? {
        frames[anchor]
    }

    /// The walkthrough's "seen" flag (build 50, Nov 20, 2026 —
    /// tutorial one-time fix): a STABLE per-household, per-device
    /// key via `TourSeen` (OnBudgetKit). The old key folded in the
    /// session user UUID, which can be nil during a session-store
    /// swap, so the flag was read back under a different key and
    /// the tour showed on every open. The household id is set
    /// once at boot and never changes; UserDefaults is per device.
    public func hasSeen(householdId: UUID?, userId: UUID? = nil) -> Bool {
        TourSeen.hasSeen(householdId: householdId, userId: userId)
    }

    public func markSeen(householdId: UUID?, userId: UUID? = nil) {
        TourSeen.markSeen(householdId: householdId, userId: userId)
    }
}

/// Tags a view with a walkthrough anchor, so the overlay can point
/// at it. The anchor is reported as an `Anchor<CGRect>` (see
/// TourAnchorKey) — NOT as a stored frame: the overlay resolves it
/// synchronously in its own layout pass (TourOverlayView), so the
/// cutout always draws the anchor's CURRENT rect, even when content
/// above it grows (the Weekly sheet's Purchases row, the Charity
/// card's off-card footnote, the Spending card's Temporary Allowance
/// note, the Debt card's This Week's Payment row), a card expands,
/// or the list scrolls. A nil anchor is a no-op — the call site stays
/// unconditional and the anchor is chosen by the section. A nil tour
/// is likewise a no-op (Nov 26, 2026: sections that only sometimes
/// carry the tour, e.g. SpendingAllowanceSection, pass nil when they
/// have none). The `tour` parameter is kept so the call sites don't
/// change; the anchor is reported unconditionally and the overlay
/// only reads it while the tour is active.
public struct TourAnchorModifier: ViewModifier {
    public let anchor: TourAnchor?
    /// Plain stored reference, NOT @ObservedObject: the modifier
    /// only TAGS the view with its anchor and never reads
    /// published state, and @ObservedObject requires ObservableObject
    /// conformance, which Optional does not have (compile error,
    /// Nov 26, 2026 fix-up).
    public let tour: TourState?

    public init(anchor: TourAnchor?, tour: TourState?) {
        self.anchor = anchor
        self.tour = tour
    }

    public func body(content: Content) -> some View {
        content.anchorPreference(key: TourAnchorKey.self, value: .bounds) { bounds in
            self.anchor.map { [$0: bounds] } ?? [:]
        }
    }
}

/// The walkthrough anchors' CURRENT rects, as anchors (Nov 27, 2026 —
/// highlight fix, second attempt): each anchor reports its bounds
/// as an `Anchor<CGRect>` (see TourAnchorModifier); the values merge
/// (one entry per anchor) and the overlay in that container resolves
/// them in its own layout pass (TourOverlayView, via
/// `overlayPreferenceValue`). An anchor is resolved fresh on every
/// layout pass — when a sibling above the anchor grows, when the card
/// expands, and when the list scrolls — so the overlay always draws
/// the CURRENT rect. This replaces the stored-frame mechanism
/// (TourAnchorFrameKey / tourFrameCollector, Nov 27, 52acdde), whose
/// preference only re-fired on scroll, never on a layout-driven
/// move, leaving the overlay drawing the frame from the first
/// measurement (loading / pre-expansion layout).
struct TourAnchorKey: PreferenceKey {
    static var defaultValue: [TourAnchor: Anchor<CGRect>] = [:]
    static func reduce(value: inout [TourAnchor: Anchor<CGRect>], nextValue: () -> [TourAnchor: Anchor<CGRect>]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// The walkthrough anchors' CURRENT frames, as VALUES (Nov 28,
/// 2026 — fallback): the v2 mechanism (52acdde), kept ONLY for the
/// three anchors anchorPreference never delivers (.charityRules,
/// .debtRule, .firstRow — the shell overlay receives nothing for
/// them through TourAnchorKey, diagnostic runs 46082844316 and
/// 46086053282, and the leaf move did not arrive either). Each
/// fallback anchor reports its frame in its container's
/// "tourSpace" via a GeometryReader; the values merge (one entry
/// per anchor) and the shell's frame collector stores them into
/// the tour state (tourFrameCollector). A preference is
/// re-collected on every layout pass — and the step-change
/// scroll-to re-scrolls 0.4s after the step change, and scrolling
/// re-fires the preference — but a frame captured while the card /
/// data is still settling does not correct itself inside the step's
/// dwell (run 46095315065), so `setFrame` pads every stored
/// frame's bottom by 12pt (Nov 28, 2026 — frame capture fix).
/// Every other anchor stays on the anchor-based path
/// above; only these three use this one.
private struct TourAnchorFrameKey: PreferenceKey {
    static var defaultValue: [TourAnchor: CGRect] = [:]
    static func reduce(value: inout [TourAnchor: CGRect], nextValue: () -> [TourAnchor: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// Reports a fallback anchor's frame as a VALUE (Nov 28, 2026 —
/// fallback, see TourAnchorFrameKey): a GeometryReader in the
/// background measures the view in its container's "tourSpace"
/// and reports it through the preference, and also writes it
/// directly to the tour state on appear and on frame change.
/// Attached ONLY to the three anchors anchorPreference never
/// delivers; every other anchor uses TourAnchorModifier.
public struct TourFrameModifier: ViewModifier {
    public let anchor: TourAnchor?
    /// Plain stored reference, NOT @ObservedObject: the modifier
    /// only WRITES frames (setFrame) and never reads published
    /// state, and @ObservedObject requires ObservableObject
    /// conformance, which Optional does not have (compile error,
    /// Nov 26, 2026 fix-up).
    public let tour: TourState?

    public init(anchor: TourAnchor?, tour: TourState?) {
        self.anchor = anchor
        self.tour = tour
    }

    public func body(content: Content) -> some View {
        content.background(
            GeometryReader { proxy in
                // Dec 17, 2026 (debt / Tzedaka anchors offset):
                // report in GLOBAL coordinates. The old
                // "tourSpace" frame was in the shell VStack's
                // space, but the overlay draws in its own
                // GeometryReader space (which ignores the safe
                // area), so the two origins differed and the
                // cutout landed shifted. Global is the one
                // space both sides can convert from exactly —
                // the overlay subtracts its own global origin.
                let frame = proxy.frame(in: .global)
                Color.clear
                    .preference(
                        key: TourAnchorFrameKey.self,
                        value: anchor.map { [$0: frame] } ?? [:]
                    )
                    .onAppear {
                        if let anchor, let tour {
                            tour.setFrame(anchor, frame)
                        }
                    }
                    .onChange(of: frame) { _, new in
                        if let anchor, let tour {
                            tour.setFrame(anchor, new)
                        }
                    }
            }
        )
    }
}

/// Collects the fallback anchors' preference frames into the tour
/// state (Nov 28, 2026 — fallback, see TourAnchorFrameKey):
/// attached to the shell content (next to its "tourSpace"), so the
/// shell overlay reads the three fallback frames from there. A
/// no-op when there is no tour.
public struct TourFrameCollectorModifier: ViewModifier {
    public let tour: TourState?

    public init(tour: TourState?) {
        self.tour = tour
    }

    public func body(content: Content) -> some View {
        content.onPreferenceChange(TourAnchorFrameKey.self) { frames in
            guard let tour else { return }
            for (anchor, frame) in frames {
                tour.setFrame(anchor, frame)
            }
        }
    }
}

public extension View {
    /// Attach a walkthrough anchor to a view (no-op when nil).
    func tourAnchor(_ anchor: TourAnchor?, tour: TourState?) -> some View {
        modifier(TourAnchorModifier(anchor: anchor, tour: tour))
    }

    /// Attach a FALLBACK walkthrough anchor to a view (no-op when
    /// nil): value-based frame reporting (see TourAnchorFrameKey).
    /// Only for the three anchors anchorPreference never delivers
    /// (.charityRules, .debtRule, .firstRow).
    func tourFrame(_ anchor: TourAnchor?, tour: TourState?) -> some View {
        modifier(TourFrameModifier(anchor: anchor, tour: tour))
    }

    /// Collect the fallback walkthrough anchors' frames (see
    /// TourAnchorFrameKey) into the tour state. Attach to the
    /// container that renders the TourOverlayView for those
    /// anchors, next to its "tourSpace".
    func tourFrameCollector(tour: TourState?) -> some View {
        modifier(TourFrameCollectorModifier(tour: tour))
    }
}

// MARK: - Overlay

/// The dim + cutout: the whole screen dimmed, with a rounded-rect
/// hole around the target frame (even-odd fill), so the target reads
/// as the one lit thing on the screen. Nov 27, 2026 (highlight
/// fix): 10pt of air around the target (was 6pt), so the highlight
/// never clips the target's edge text when the frame is a few
/// points off — the cutout and the white stroke match (target + 20).
private struct TourDimCutout: View {
    let frames: [CGRect]
    let containerSize: CGSize
    /// Air around the target (Dec 17, 2026): 10pt generally,
    /// 4pt for the first transaction row so the cutout never
    /// overlaps the row below it.
    var padding: CGFloat = 10

    var body: some View {
        Path { path in
            path.addRect(CGRect(origin: .zero, size: containerSize))
            for frame in frames {
                path.addRoundedRect(
                    in: frame.insetBy(dx: -padding, dy: -padding),
                    cornerSize: CGSize(width: 14, height: 14)
                )
            }
        }
        // Build 68 (item 6): a LIGHTER dim (0.32, was 0.55) so
        // the dimmed background fits the light, airy theme — the
        // page behind the tour still reads through it.
        .fill(Color.black.opacity(0.32), style: FillStyle(eoFill: true))
    }
}

/// The arrow: a small triangle pointing at the target, sitting on the
/// tooltip card's edge. Drawn as a Path so it is a real shape, not a
/// text glyph (the "⌄" text chevron is what made the Funds Activity
/// control read like a Word document).
private struct TourArrow: View {
    /// True when the card sits BELOW the target (arrow points up).
    let pointsUp: Bool

    var body: some View {
        Path { path in
            if pointsUp {
                path.move(to: CGPoint(x: 0, y: 10))
                path.addLine(to: CGPoint(x: 8, y: 0))
                path.addLine(to: CGPoint(x: 16, y: 10))
            } else {
                path.move(to: CGPoint(x: 0, y: 0))
                path.addLine(to: CGPoint(x: 8, y: 10))
                path.addLine(to: CGPoint(x: 16, y: 0))
            }
            path.closeSubpath()
        }
        .fill(DesignTokens.surface)
        .frame(width: 16, height: 10)
    }
}

/// Tooltip placement, pure so tests can pin it (owner,
/// Dec 17, 2026 — Connections steps: the bank tooltip was
/// clipped at the sheet's bottom edge and the email tooltip
/// covered the sheet above its spotlight). Rules: below the
/// target when it fits, else above when it fits, else the
/// roomier side CLAMPED inside the container — the tooltip
/// is always fully visible, never clipped, on iPhone and
/// iPad sheet sizes alike. No target (overview steps) sits
/// at the bottom.
enum TourTooltipPlacement {
    static func cardTop(
        containerHeight: CGFloat,
        target: CGRect?,
        cardHeight: CGFloat,
        bottomInset: CGFloat
    ) -> CGFloat {
        let topSafe: CGFloat = 8
        let bottomLimit = containerHeight - bottomInset - 8
        let lowestTop = max(topSafe, bottomLimit - cardHeight)
        guard let target else { return lowestTop }
        let gap: CGFloat = 24
        let belowTop = target.maxY + gap
        if belowTop + cardHeight <= bottomLimit {
            return belowTop
        }
        let aboveTop = target.minY - gap - cardHeight
        if aboveTop >= topSafe {
            return aboveTop
        }
        // Neither side fits whole (a tall target in a sheet):
        // the roomier side, clamped so the card never clips.
        let roomBelow = bottomLimit - belowTop
        let roomAbove = target.minY - gap - topSafe
        let preferred = roomBelow >= roomAbove ? belowTop : aboveTop
        return min(max(preferred, topSafe), lowestTop)
    }
}

/// The walkthrough overlay: dim + cutout + border around the current
/// target, and the tooltip card with the one line, the step count,
/// and Back / Skip tour / Next (Done on the last step). The card sits below the
/// target when it fits there, else above it, else flush against the
/// target on the roomier side — never over the target — with the
/// arrow pointing at the target. When a step has no target yet (the new tab is still
/// laying out) or no target at all (Close), the card sits at the
/// bottom of the screen with no cutout.
public struct TourOverlayView: View {
    @ObservedObject var tour: TourState
    @ObservedObject var appState: AppViewModel
    var transactionsViewModel: TransactionsViewModel?
    /// The shell-owned Review view model (FundsViewModel):
    /// the Needs Review step is skippable when there is
    /// nothing to review (`reviewCount == 0`). Only the shell
    /// overlay carries it — the in-sheet overlays pass nil
    /// and never evaluate that step (their Next/Back paths
    /// cannot reach it), so nil reads as "nothing to review".
    var reviewViewModel: FundsViewModel?
    /// The current step's container's anchors, resolved by the
    /// container via `overlayPreferenceValue(TourAnchorKey.self)`
    /// (Nov 27, 2026 — highlight fix, second attempt): the overlay
    /// resolves the current step's anchor from these in its own
    /// layout pass (see targetFrame), so the cutout always draws
    /// the anchor's CURRENT rect. Empty when the container has no
    /// anchors to report — the tooltip then renders with no cutout,
    /// exactly like a step with no target yet.
    var anchors: [TourAnchor: Anchor<CGRect>] = [:]

    /// The tooltip card's measured height (140 is the estimate
    /// used before the first measurement; the preference below
    /// reports the real height per step). Nov 27, 2026 (tour
    /// tooltip invisible — run 46023933549): the card used to
    /// stay HIDDEN until the height for the CURRENT step was
    /// measured (`measuredStepIndex` + `tooltipReady`), and a
    /// step-change reset cleared that flag AFTER the preference
    /// had already fired for the new step — so the flag stayed
    /// nil, the preference value never changed again, and the
    /// tooltip never appeared; at opacity 0 its buttons are not
    /// hittable (UIKit skips alpha < 0.01), so the dim swallowed
    /// every tap and the tour deadlocked. The gate is gone: the
    /// tooltip ALWAYS renders (opacity 1) — the measurement now
    /// only positions the card, so a missed or late measurement
    /// can misplace it by a few points, never hide it.
    @State private var cardHeight: CGFloat = 140

    public init(tour: TourState, appState: AppViewModel, transactionsViewModel: TransactionsViewModel? = nil, reviewViewModel: FundsViewModel? = nil, anchors: [TourAnchor: Anchor<CGRect>] = [:]) {
        self.tour = tour
        self.appState = appState
        self.transactionsViewModel = transactionsViewModel
        self.reviewViewModel = reviewViewModel
        self.anchors = anchors
    }

    public var body: some View {
        GeometryReader { proxy in
            let size = proxy.size
            let step = tour.currentStep
            let targets = targetFrames(for: step, proxy: proxy)
            // Placement/arrow use the union of the spotlight
            // boxes; the boxes themselves stay separate.
            let target = targets.reduce(nil as CGRect?) { partial, frame in
                partial.map { $0.union(frame) } ?? frame
            }
            let cardTop = cardTopY(containerSize: size, target: target, bottomInset: bottomInset(proxy: proxy))
            // The tooltip + arrow ALWAYS render (Nov 27, 2026 —
            // the old `measuredStepIndex` readiness gate hid them
            // until a measurement landed, and the gate deadlocked:
            // see `cardHeight` above. The card appears at the 140
            // estimate's position on the first frame and shifts to
            // its measured position once the preference lands — a
            // small one-time shift, far better than invisible).
            // Build 54 (owner, Nov 21, 2026): the tooltip card is
            // capped at 600pt and centred — on iPad the uncapped
            // `size.width - 32` made a ~788pt (portrait) / ~1148pt
            // (landscape) banner, far wider than the content it
            // points at and wider than the app's own iPad sheet
            // convention (600pt). On iPhone the cap does not bite
            // (358pt on a 390pt phone).
            let cardWidth = min(size.width - 32, 600)
            let cardMinX = size.width / 2 - cardWidth / 2
            let cardMaxX = size.width / 2 + cardWidth / 2
            ZStack(alignment: .topLeading) {
                // Owner, Dec 17, 2026: the demo underneath is
                // NOT tappable. This full-size clear layer sits
                // below the explainer card and consumes every
                // tap and drag, including inside the spotlight
                // cutout, so only Back / Skip / Next / Close on
                // the card receive touches. Programmatic
                // ScrollViewProxy scrolling is unaffected.
                Color.clear
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0))
                    .onTapGesture {}
                    .accessibilityHidden(true)
                if !targets.isEmpty, step.dimsBackground {
                    // Spotlight step: dim ONLY outside the
                    // cutout(s) (owner, Dec 17, 2026). Two-box
                    // steps (Search + Filters) get two separate
                    // white boxes, one per element.
                    let pad = step.anchor?.spotlightPadding ?? 10
                    TourDimCutout(frames: targets, containerSize: size, padding: pad)
                    ForEach(Array(targets.enumerated()), id: \.offset) { _, frame in
                        RoundedRectangle(cornerRadius: 14)
                            .stroke(Color.white, lineWidth: 2)
                            .frame(width: frame.width + pad * 2, height: frame.height + pad * 2)
                            .position(x: frame.midX, y: frame.midY)
                    }
                } else {
                    // Overview / no-anchor step (owner, Dec 17,
                    // 2026): the page stays BRIGHT — no scrim,
                    // no dim, tooltip only. The interaction
                    // blocker above still consumes touches; it
                    // draws nothing. The same bright fallback
                    // covers an anchored step whose target has
                    // not reported yet.
                    Color.clear
                }
                // Arrow on the card's edge, pointing at the target.
                if let target {
                    let pointsUp = cardTop > target.maxY
                    // Build 54: clamp the arrow to the CARD's span
                    // as well as to the screen — with the card
                    // capped at 600pt and centred, a target near
                    // the edge of the 900pt content column can put
                    // the arrow outside the card (e.g. iPad
                    // landscape, target midX ~200, card spans
                    // ~290–890). The 20pt margin keeps the 16pt
                    // arrow off the card's edge. On iPhone the
                    // card-span clamp equals the old screen clamp
                    // ([36, size.width - 36]).
                    let arrowX = min(max(target.midX, cardMinX + 20), cardMaxX - 20)
                    TourArrow(pointsUp: pointsUp)
                        .position(
                            x: arrowX,
                            y: pointsUp ? cardTop - 5 : cardTop + cardHeight + 5
                        )
                }
                tooltipCard(step: step)
                    .frame(width: cardWidth)
                    .position(x: size.width / 2, y: cardTop + cardHeight / 2)
                    // Nov 27, 2026 (owner — the sheets "slide/dip
                    // down mid-load" in the tour video): the card
                    // first renders at the 140pt estimate's
                    // position, then JUMPS to its measured
                    // position once the height preference lands —
                    // a ~30pt drop a beat after each sheet opens,
                    // which reads as the sheet dipping. The
                    // position change is now a 0.2s ease, so the
                    // card settles smoothly instead of jumping.
                    // Only cardHeight drives it — a step change
                    // still moves the card at once via its new
                    // target, and the 0.2s settle is far shorter
                    // than the step's dwell.
                    .animation(.easeOut(duration: 0.2), value: cardHeight)
            }
            // The card height, reported per step (see
            // TourCardHeightKey): the step rides along so a
            // step change whose line wraps to the same height
            // still re-fires the preference and re-asserts the
            // height. Nov 27, 2026: this ONLY positions the
            // card now — it no longer gates visibility (see
            // `cardHeight` above), so a missed or late
            // measurement can never hide the tooltip.
            .onPreferenceChange(TourCardHeightKey.self) { value in
                guard let value else { return }
                cardHeight = value.height
            }
        }
        .ignoresSafeArea()
    }

    /// The bottom inset below the tab content: the bottom safe
    /// area ONLY (build 74 — the old `tabBarHeight()` returned
    /// 49 + safe area for a bottom tab bar that no longer exists;
    /// build 65 replaced the TabView with the shell's
    /// PageSelectControl at the TOP, so the Close card sat 49pt
    /// too high, floating above the bottom with a dead gap, and
    /// every near-bottom target lost 49pt of room below it).
    private func bottomInset(proxy: GeometryProxy) -> CGFloat {
        proxy.safeAreaInsets.bottom
    }

    /// The current step's target rect: the anchor resolved
    /// synchronously in the overlay's own layout pass (Nov 27,
    /// 2026 — highlight fix, second attempt). The anchor is
    /// re-resolved on every layout pass, so the cutout always draws
    /// the anchor's CURRENT rect — never a stored frame from the
    /// first measurement. Nil for Close (no target) and while a new
    /// tab is still laying out (the anchor has not reported yet).
    /// FALLBACK (Nov 28, 2026): when the anchor is absent from the
    /// overlay's anchor dict — the three anchors anchorPreference
    /// never delivers (.charityRules, .debtRule, .firstRow) — the
    /// stored value-based frame is used instead (see
    /// TourAnchorFrameKey). The stored frame's bottom is padded by
    /// 12pt in `setFrame` (frame capture fix) because a frame
    /// captured while the card / data is still settling can land
    /// ~11pt short of the target's last text row and does not
    /// correct itself inside the step's dwell (run 46095315065).
    /// Build 65: the Funds-tab step used to
    /// compute the bottom tab bar's Funds item from the container
    /// geometry — that branch is gone with the tab bar; the step now
    /// points at the shell's PageSelectControl via the `.pageSelect`
    /// anchor instead.
    private func targetFrames(for step: TourStep, proxy: GeometryProxy) -> [CGRect] {
        [step.anchor, step.secondaryAnchor].compactMap { anchor in
            guard let anchor else { return nil }
            if let resolved = anchors[anchor] {
                return proxy[resolved]
            }
            guard let global = tour.frame(for: anchor) else { return nil }
            let origin = proxy.frame(in: .global).origin
            return global.offsetBy(dx: -origin.x, dy: -origin.y)
        }
    }

    /// The tooltip card's top edge: below the target when it fits
    /// there, else above the target, else flush against the target
    /// on the side with more room. The last branch NEVER slides
    /// the card over the target: the old fallback clamped the card
    /// to the bottom of the screen, which pulled it up over a
    /// near-bottom target (steps 9, 22, 35 in the Nov 27 video —
    /// the tooltip covered the very row it pointed at). A card
    /// taller than the room on its side runs past the far edge
    /// instead of covering what the tour is pointing at. The
    /// scroll-to (scrollTourAnchorIntoView, .center) lands the
    /// target where a side fits for every real target, so the
    /// flush branch is a safety net, not a placement. No target →
    /// the bottom of the screen.
    ///
    /// Clearance (Nov 28, 2026 — steps 22/35): the gap is 24pt,
    /// not 16. The white highlight border extends 10pt beyond the
    /// target, and the value-based fallback frames for
    /// .charityRules/.debtRule sit ~16pt above the true bottom of
    /// the last text row (measured in the v3 video, run
    /// 46091412384: the tooltip at target.maxY + 16 landed exactly
    /// on the row's descenders — "Default Charity Rate" and "Debt
    /// Repayment Rule" both sliced), so a 16pt gap from the
    /// reported maxY left the tooltip covering the row it points
    /// at. 24pt from the reported maxY clears the border (10) +
    /// the frame offset (~16) with room to spare. The same
    /// clearance applies above and below, so the rule holds for
    /// every step — including the ones that already pass, whose
    /// tooltip simply sits 8pt lower — and a step that no longer
    /// fits below flips above instead of crowding its target.
    private func cardTopY(containerSize: CGSize, target: CGRect?, bottomInset: CGFloat) -> CGFloat {
        TourTooltipPlacement.cardTop(
            containerHeight: containerSize.height,
            target: target,
            cardHeight: cardHeight,
            bottomInset: bottomInset
        )
    }

    /// The tooltip card: the one line, the step count, Back /
    /// Skip tour / Next (Done on the last step). White, squarish rounded edges
    /// (cornerRadius 14, the app's card treatment), shadow so it
    /// lifts off the dim.
    private func tooltipCard(step: TourStep) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Step \(tour.stepNumber) of \(tour.steps.count)")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(DesignTokens.muted)
                Spacer()
                // Build 74 (owner, Nov 24, 2026 — "the skip/x
                // should work"): an explicit × close button beside
                // the step count, the same dismiss as "Skip tour"
                // below. There was no × before — only the quiet
                // "Skip tour" text link — so a user looking for
                // the close affordance had nothing to tap.
                Button { skip() } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 13, weight: .semibold))
                }
                .foregroundStyle(DesignTokens.muted)
                .accessibilityLabel("Close tour")
                .accessibilityIdentifier("tour.closeButton")
            }
            Text(step.title)
                .font(.system(size: 18, weight: .bold))
                .foregroundStyle(DesignTokens.ink)
            Text(step.line)
                .font(.system(size: 16))
                .foregroundStyle(DesignTokens.ink)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 12) {
                // Build 64 (F-9): one "Skip tour" (quiet text
                // link — muted, not blue) + "Next"; the two
                // near-identical blue Skips are gone (a mis-tap
                // on "Skip" used to kill the whole tour), and a
                // Back chevron returns to the previous step.
                // "Skip this tip" is dropped outright — it did
                // the same thing as "Next" (advance one step).
                if tour.stepIndex > 0 {
                    Button { back() } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 15, weight: .semibold))
                            // Build 124 (owner, Nov 29, 2026): the
                            // bare glyph was ~9x15pt and nearly
                            // untappable — 44x44 hit area, same
                            // ink chevron. (Not the shared
                            // BackButton: that one is blue; the
                            // tour's Back is deliberately ink.)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    // Nov 26, 2026 (walkthrough refresh — standing
                    // button rule, strengthened Nov 23): the Back
                    // chevron was primary blue, the same colour as
                    // the solid-blue Next — two of the three
                    // controls sharing a colour. Ink now: Back
                    // (ink chevron), Skip tour (muted text), Next
                    // (solid blue) are three distinct treatments.
                    .foregroundStyle(DesignTokens.ink)
                    .accessibilityLabel("Back")
                }
                Button("Skip tour") { skip() }
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(DesignTokens.muted)
                Spacer()
                Button(step == .close ? "Done" : "Next") { next() }
                    .buttonStyle(PrimaryButtonStyle())
                    .frame(width: 110)
            }
            // Owner, Dec 18, 2026: "no way to turn off the
            // walkthrough" — an explicit off switch inside the
            // tour itself. Sets the auto-show preference OFF and
            // ends the tour (which also marks it seen), so it
            // never auto-shows again. Manual replay from
            // Settings → App → App Walkthrough still works.
            Button("Don't show again") { dontShowAgain() }
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(DesignTokens.errorText)
                .accessibilityIdentifier("tour.dontShowAgain")
        }
        .padding(16)
        .background(DesignTokens.surface)
        .clipShape(RoundedRectangle(cornerRadius: 14))
        .shadow(color: Color.black.opacity(0.2), radius: 12, x: 0, y: 4)
        .background(
            GeometryReader { cardProxy in
                Color.clear
                    // Nov 26, 2026 (loading audit): report the
                    // height together with the step it was
                    // measured for — the overlay gates the
                    // tooltip on the measurement for the CURRENT
                    // step, so the card never renders at a stale
                    // height and jumps (see TourCardHeightKey).
                    .preference(key: TourCardHeightKey.self, value: TourCardHeight(step: tour.stepIndex, height: cardProxy.size.height))
            }
        )
        .accessibilityIdentifier("tour.tooltip")
    }

    // MARK: - Advancing

    /// Whether a step has nothing to point at for this user, so
    /// the tour steps over it (forward in `goToStep`, backward in
    /// `back()` — the two must agree, or Back lands on a step that
    /// immediately skips forward again). Admin-only steps (the
    /// Weekly sheet's Adjust / Set New rows, the Add cover's
    /// Donation / Record Income options, the Tzedaka actions,
    /// the Savings / Debt action rows, the Merchants row) are
    /// skipped for members, who never see those buttons. The
    /// open-row step is skipped with no transactions, and the
    /// Needs Review step when there is nothing to review
    /// (admin-only banner, only rendered when review items
    /// exist — `reviewCount == 0` also covers the count not
    /// having loaded yet).
    private func isSkippable(_ step: TourStep) -> Bool {
        switch step {
        case .openRow:
            return transactionsViewModel?.shownTransactions.first == nil
        case .charityActions, .charityIncome, .weeklyAdjust, .weeklySetNew, .addDonation, .addIncome, .savingsActions, .extraSetAside, .debtActions, .merchantRules, .merchantEditor:
            return !appState.isAdmin
        case .needsReview:
            guard appState.isAdmin else { return true }
            return (reviewViewModel?.reviewCount ?? 0) == 0
        default:
            return false
        }
    }

    /// Move to a step: switch to its tab (keeping the Charity card
    /// open across the switch into the rules step), drive the
    /// step's sheet (`tourSheet`, plus `showSettings` for the
    /// Settings steps), run the step's action (open the Charity
    /// card, expand the first row), and collapse the first row
    /// again when leaving its step.
    private func goToStep(_ index: Int) {
        // Skip steps with nothing to point at — a brand-new
        // household with zero rows has no first row, and a member
        // has no Tzedaka action buttons — instead of pointing at
        // nothing. Only skippable steps recurse, so this advances
        // at most past the run of them.
        let step = tour.steps[index]
        if isSkippable(step) {
            let nextIndex = index + 1
            if nextIndex >= tour.steps.count {
                finish()
            } else {
                goToStep(nextIndex)
            }
            return
        }
        tour.stepIndex = index
        // Sheets (Nov 26, 2026): the presenting views observe
        // `tourSheet` and open/close only while the tour is
        // active — setting it here on EVERY step change is what
        // walks the tour through the Weekly sheet, the
        // Calculator, the Add cover and Settings. The Settings
        // cover is shell-owned, so it rides `showSettings`.
        appState.tourSheet = step.sheet
        appState.tourShowsReviewPage = step.showsReviewPage
        appState.showSettings = (step.sheet == .settings)
        if let tab = step.tab, appState.selectedTab != tab {
            if step == .charityRules || step == .charityActions || step == .charityIncome
                || step == .extraSetAside || step == .savingsActions
                || step == .debtRule || step == .surplusChoice || step == .debtActions {
                // Keep the fund card open across this switch —
                // the tab-change reset would collapse it otherwise.
                appState.suppressNextTabReset = true
            }
            appState.selectedTab = tab
        }
        switch step {
        case .charityRules, .charityActions, .charityIncome:
            appState.expandedCard = .charity
        case .fundsPage, .savingsCard, .debtCard, .debtIdea, .eventFunds, .addEventFund:
            // Card-overview steps spotlight the COLLAPSED card
            // (owner, Dec 17, 2026 — buttons audit): coming
            // BACK from an expanded-card step left the card
            // open, so the whole expanded card was the target
            // and the tooltip had nowhere to sit but over it.
            appState.expandedCard = nil
        case .savingsActions, .extraSetAside:
            // The set-aside editor and Add / Take actions live
            // in the expanded Extra Spending card.
            appState.expandedCard = .fund
        case .debtRule, .surplusChoice, .debtActions:
            // The rule section and the Pay / Clear actions live
            // in the expanded Debt card.
            appState.expandedCard = .debt
        case .openRow:
            // Owner, Dec 17, 2026: do NOT expand the row for
            // this step. The expanded row is about three rows
            // tall, so the highlight box covered three
            // transactions' worth of list and read as pointing
            // at the wrong thing. The spotlight sits on the
            // single collapsed row the line talks about; the
            // Actions steps next show what opening it gives.
            transactionsViewModel?.expandedTransactionId = nil
        default:
            break
        }
        if step != .openRow {
            transactionsViewModel?.expandedTransactionId = nil
        }
    }

    private func next() {
        let nextIndex = tour.stepIndex + 1
        if nextIndex >= tour.steps.count {
            finish()
        } else {
            goToStep(nextIndex)
        }
    }

    /// Build 64 (F-9): back one step. Steps over skippable steps
    /// (`isSkippable` — the open-row step with no transactions,
    /// the admin-only steps for members, the Needs Review step
    /// with nothing to review) — `goToStep` would skip forward
    /// past them again, landing back where we started. No-op on
    /// the first step (no Back button there).
    private func back() {
        var target = tour.stepIndex - 1
        while target >= 0 {
            if isSkippable(tour.steps[target]) {
                target -= 1
                continue
            }
            break
        }
        guard target >= 0 else { return }
        goToStep(target)
    }

    /// Skip and Done both end the tour and count as seen — the user
    /// chose not to take it (Skip) or finished it (Done); it must
    /// not auto-show again on the next Home entry. Re-playable from
    /// Settings ("Replay Tutorial"). Returns to Home, clean.
    private func skip() {
        finish()
    }

    /// "Don't show again" (owner, Dec 18, 2026): turn the
    /// auto-show preference OFF for good on this device, then
    /// finish (marks seen too). Settings replay still works.
    private func dontShowAgain() {
        appState.tourAutoShow = false
        finish()
    }

    private func finish() {
        appState.markTourSeen()
        // The walkthrough replaces the video tutorial for this
        // user (Dec 16, 2026) — never spring the video after it.
        appState.markVideoTutorialSeen()
        transactionsViewModel?.expandedTransactionId = nil
        // Sheets (Nov 26, 2026): close any open tour sheet and
        // the Settings cover BEFORE ending the tour, so the
        // presenting views' tourSheet/showSettings observers
        // close them while the tour is still active (their
        // sync guards on `tour.isActive`).
        appState.tourSheet = nil
        appState.tourShowsReviewPage = false
        appState.showSettings = false
        tour.end()
        // Dec 17, 2026: the tour ran in the demo household —
        // leaving it restores the real account, tab included,
        // exactly as it was before the tour started.
        if appState.isDemoMode {
            appState.exitDemoMode()
        } else if appState.selectedTab != .home {
            appState.selectedTab = .home
        }
    }
}

/// The tooltip card's measured height, tagged with the step it
/// was measured for (Nov 26, 2026 — loading audit). The overlay
/// positions the card from the height, so the measurement must
/// carry its step: on a step change the height alone may not
/// change (two lines wrapping to the same height), and a bare
/// height preference would not fire — leaving the tooltip hidden
/// under the per-step readiness gate. A small struct (not a
/// tuple) because a tuple cannot satisfy PreferenceKey's
/// Equatable Value requirement here — the change fires when
/// either half changes.
private struct TourCardHeight: Equatable {
    let step: Int
    let height: CGFloat
}

private struct TourCardHeightKey: PreferenceKey {
    static var defaultValue: TourCardHeight? = nil
    static func reduce(value: inout TourCardHeight?, nextValue: () -> TourCardHeight?) {
        value = nextValue() ?? value
    }
}

/// Build 74: scrolls the current tour step's anchor into view —
/// the tour's targets (the Funds rate editor, the Savings/Debt
/// cards) can sit below the fold, where the cutout would point at
/// nothing visible. Called from the tab's ScrollViewReader on
/// step change; a no-op unless the tour is running on this tab.
/// The anchored views carry the matching `.id(TourAnchor)` so
/// `scrollTo` can find them. @MainActor: TourState is
/// main-actor-isolated, so its properties cannot be read from a
/// nonisolated free function (compile error, build 74 fix-up).
@MainActor
public func scrollTourAnchorIntoView(_ proxy: ScrollViewProxy, tour: TourState, tab: AppTab) {
    guard tour.isActive, tour.currentStep.tab == tab, let anchor = tour.currentStep.scrollAnchor else { return }
    withAnimation(.none) { proxy.scrollTo(anchor, anchor: .center) }
}

/// The sheet version of the helper above (Nov 26, 2026): the
/// Settings steps have no tab (`TourStep.tab` is nil — Settings
/// presents over the current tab), so the scroll gate is the
/// step's sheet instead. Used by the Settings subpage scaffold
/// for the Connections steps.
@MainActor
public func scrollTourSheetAnchorIntoView(_ proxy: ScrollViewProxy, tour: TourState, sheet: TourSheet) {
    guard tour.isActive, tour.currentStep.sheet == sheet, let anchor = tour.currentStep.scrollAnchor else { return }
    withAnimation(.none) { proxy.scrollTo(anchor, anchor: .center) }
}

/// The settle-aware version of `scrollTourAnchorIntoView` (Nov 27,
/// 2026 — highlight fix, second attempt): scrolls now, then scrolls
/// AGAIN once the layout above the anchor has settled. The first
/// scroll lands the anchor where the layout stands at the step
/// change; async content that lands after it (the Weekly sheet's
/// Purchases row, the Charity card's off-card footnote, the
/// Calculator's Temporary Allowance block) pushes the anchor down,
/// so the second scroll — 0.4s later, still inside the step's ~2.5s
/// dwell — re-centres it. A no-op unless the tour is still on the
/// same step when the second scroll fires.
@MainActor
public func scrollTourAnchorIntoViewAfterSettle(_ proxy: ScrollViewProxy, tour: TourState, tab: AppTab) {
    scrollTourAnchorIntoView(proxy, tour: tour, tab: tab)
    let step = tour.stepIndex
    Task {
        try? await Task.sleep(nanoseconds: 400_000_000)
        guard tour.isActive, tour.stepIndex == step else { return }
        scrollTourAnchorIntoView(proxy, tour: tour, tab: tab)
    }
}

/// The sheet version of the settle-aware helper above — the same
/// re-scroll after the layout settles, gated on the step's sheet.
@MainActor
public func scrollTourSheetAnchorIntoViewAfterSettle(_ proxy: ScrollViewProxy, tour: TourState, sheet: TourSheet) {
    scrollTourSheetAnchorIntoView(proxy, tour: tour, sheet: sheet)
    let step = tour.stepIndex
    Task {
        try? await Task.sleep(nanoseconds: 400_000_000)
        guard tour.isActive, tour.stepIndex == step else { return }
        scrollTourSheetAnchorIntoView(proxy, tour: tour, sheet: sheet)
    }
}
