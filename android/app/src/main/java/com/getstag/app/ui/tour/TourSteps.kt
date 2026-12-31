package com.getstag.app.ui.tour

// Walkthrough steps, mirrored 1:1 from iOS
// ios-clone/OnBudget/Tour/WalkthroughTour.swift (TourStep, 56 steps,
// owner final order Dec 17, 2026): Home + Calculator, Transactions +
// Actions + Export + Review, Funds, Settings, Close — grouped by
// page, no page hopping. Titles and lines are the iOS strings
// verbatim. `highlight` is the iOS TourAnchor name: the demo element
// the step spotlights. Welcome, the three page overviews, the
// text-only Widget note, and Close have no highlight and show the
// whole page bright, exactly as on iOS.

/** The demo page a step lives on. Settings steps present over the shell. */
enum class TourPage { Home, Transactions, Funds, Settings }

/**
 * The full-size popup a step lives in, if any. The tour walks
 * THROUGH popups (Weekly Allowance, Calculator, Add, Export,
 * Actions, Settings) opened expanded full size, never a clipped
 * medium sheet. [Review] mirrors iOS `showsReviewPage`: the Review
 * page pushed for the Duplicates / Refunds steps.
 */
enum class TourSheet { None, Weekly, Calculator, Add, Export, Actions, Review, Settings }

data class TourStep(
    val id: String,
    val title: String,
    val line: String,
    val page: TourPage,
    val sheet: TourSheet,
    /** Demo element key to spotlight, or null for whole-page steps. */
    val highlight: String?,
    /** Second spotlight box (Search + Filters), as on iOS. */
    val secondaryHighlight: String? = null,
) {
    /** Whole-page overview steps show the page bright — no dim. */
    val dimsBackground: Boolean get() = highlight != null
}

object WalkthroughSteps {
    val all: List<TourStep> = listOf(
        TourStep("welcome", "Welcome to STAGE", "This is a demo household with sample numbers, so you can see everything. STAGE suggests what to spend each week, what to put aside, and what to give to Tzedaka — and tracks it all in one place. Your own account is untouched.", TourPage.Home, TourSheet.None, null),
        TourStep("homePage", "Home", "This is Home — your week at a glance: what is left to spend, and what is set aside for Tzedaka.", TourPage.Home, TourSheet.None, null),
        TourStep("homeBanners", "Banners Explain", "When money moves on its own — a week closing, a refund that needs a home — a banner here says what happened. Tap it to see why, or to change it.", TourPage.Home, TourSheet.None, "homeBanner"),
        TourStep("spendingNumber", "What You Can Spend", "This is what you have left to spend this week.", TourPage.Home, TourSheet.None, "spendingHero"),
        TourStep("weeklyBudget", "Weekly Allowance", "Tap this card to open the Weekly Allowance — the week's numbers, and the Calculator that works them out.", TourPage.Home, TourSheet.None, "spendingHero"),
        TourStep("weeklyNumbers", "The Week's Numbers", "Here is the week, line by line — what you started with, what was set aside, what you spent, and what is left.", TourPage.Home, TourSheet.Weekly, "weeklyNumbers"),
        TourStep("weekClose", "When the Week Ends", "When the week ends, leftover money goes where you chose — paying down debt is the usual choice. A banner on Home always says what moved.", TourPage.Home, TourSheet.Weekly, "weeklyNumbers"),
        TourStep("weeklyAdjust", "Adjust This Week", "Need more or less just this week? Change this week only. Next week goes back to normal.", TourPage.Home, TourSheet.Weekly, "weeklyAdjust"),
        TourStep("weeklySetNew", "Set a New Allowance", "This changes your allowance for every week from now on.", TourPage.Home, TourSheet.Weekly, "weeklySetNew"),
        TourStep("weeklyCalculatorRow", "The Calculator", "Not sure what your allowance should be? The Calculator works it out from your income and regular expenses.", TourPage.Home, TourSheet.Weekly, "weeklyCalcRow"),
        TourStep("calcSuggestion", "The Suggestion", "This is the suggested weekly allowance, worked out from your own numbers below.", TourPage.Home, TourSheet.Calculator, "calcSuggestion"),
        TourStep("calcIncome", "Expected Income", "Put in what your household expects to earn each month.", TourPage.Home, TourSheet.Calculator, "calcIncome"),
        TourStep("calcExpenses", "Recurring Expenses", "Your regular monthly costs — rent, bills, subscriptions. These come off before the suggestion.", TourPage.Home, TourSheet.Calculator, "calcExpenses"),
        TourStep("calcCharity", "Tzedaka in the Math", "Your Tzedaka rate is part of the math. Change it here and the suggestion updates.", TourPage.Home, TourSheet.Calculator, "calcCharity"),
        TourStep("calcHousehold", "Household and Lifestyle", "How many people the money covers, and how much to hold back so life stays comfortable.", TourPage.Home, TourSheet.Calculator, "calcHousehold"),
        TourStep("calcApply", "Using the Suggestion", "The Calculator only suggests. It never changes your allowance by itself — to use this number, set it as your new allowance.", TourPage.Home, TourSheet.Calculator, "calcSuggestion"),
        TourStep("charityCard", "Tzedaka", "This is your Tzedaka money — 10% of what comes in, to start. The big number is what is available to give.", TourPage.Home, TourSheet.None, "charityCard"),
        TourStep("widget", "The Widget", "Want these two numbers on your phone's Home Screen? Add the STAGE widget there, and Spending and Tzedaka stay in front of you without opening the app.", TourPage.Home, TourSheet.None, null),
        TourStep("transactionsPage", "Transactions", "This is Transactions — everything that came in and went out, all in one place.", TourPage.Transactions, TourSheet.None, null),
        TourStep("addButton", "Add by Hand", "Tap here to add something by hand — a purchase, a donation, or income.", TourPage.Transactions, TourSheet.None, "addButton"),
        TourStep("addPurchase", "Add a Purchase", "Add a purchase by hand — what you bought, and how much it cost.", TourPage.Transactions, TourSheet.Add, "addPurchase"),
        TourStep("addDonation", "Record a Donation", "Record a donation you gave in cash, so it comes off your Tzedaka balance.", TourPage.Transactions, TourSheet.Add, "addDonation"),
        TourStep("addIncome", "Record Income", "Record money that came in, like a paycheck. Income sets aside Tzedaka on its own.", TourPage.Transactions, TourSheet.Add, "addIncome"),
        TourStep("searchFilters", "Search and Filters", "Search looks through your whole history. Filters narrow the list by week, kind, card, or fund. Load More shows the next rows.", TourPage.Transactions, TourSheet.None, "searchBar", secondaryHighlight = "filtersButton"),
        TourStep("merchantRules", "Merchant Names and Rules", "Merchant names are in this menu too. The Merchant page lists all your merchants and their rules in one place. Rename a merchant or set its rule once — name, kind, icon — and it applies to every matching row, past and future.", TourPage.Transactions, TourSheet.None, "merchantsChip"),
        TourStep("export", "Export", "Export sends your transactions out as a file — pick PDF, Excel, or Word up top. The preview underneath shows exactly what the file will contain. You open Export from the ⋯ menu on Transactions.", TourPage.Transactions, TourSheet.Export, "exportChoices"),
        TourStep("needsReview", "Needs Review", "When something needs a look — a possible duplicate, a refund to place — this banner shows up. Tap it to sort it out.", TourPage.Transactions, TourSheet.None, "needsReviewBanner"),
        TourStep("reviewDuplicates", "Duplicates", "You get here by tapping the Needs Review banner on Transactions. Possible duplicates wait here. The same amount a few days apart might be one charge reported twice — weekly or monthly recurring charges are not flagged. Choose Same Purchase or Separate.", TourPage.Transactions, TourSheet.Review, "reviewDuplicates"),
        TourStep("reviewRefunds", "Refunds", "You get here by tapping the Needs Review banner on Transactions. Refunds wait here too. Link a refund to the purchase it came from, or leave it unlinked and choose where the money goes — Spending, Tzedaka, Extra Spending, or Overspent (Past). Every choice stays listed under Refunds.", TourPage.Transactions, TourSheet.Review, "reviewRefunds"),
        TourStep("openRow", "Open a Row", "Tap any row to open it. From Actions you can split it between Spending, Tzedaka, and Exclude, tag it to a fund, mark it a recurring expense, or exclude it.", TourPage.Transactions, TourSheet.None, "firstRow"),
        TourStep("actionsCounting", "Transaction Actions", "Actions is where you fix how a row counts: Purchase, Income, Tzedaka, or a recurring Expense. Split divides one purchase between Spending, Tzedaka, and Exclude, and Edit Merchant renames it and sets its rule.", TourPage.Transactions, TourSheet.Actions, "actionsCounting"),
        TourStep("actionsSplit", "Split a Purchase", "Split divides one purchase between categories: part Spending, part Tzedaka, part Exclude. Type the Tzedaka and Exclude amounts — the rest is Spending, and the parts always add up to the full charge.", TourPage.Transactions, TourSheet.Actions, "actionsSplitFields"),
        TourStep("merchantEditor", "The Merchant Editor", "This is the merchant rule editor, opened from a transaction: Actions, then Edit Merchant. Set the name, kind, and icon once, and it applies to every matching row, past and future. The Merchant page in the ⋯ menu lists all merchants and rules together.", TourPage.Transactions, TourSheet.Actions, "merchantEditorFields"),
        TourStep("actionsRemove", "Exclude or Delete", "Exclude takes a row out of the spending math without deleting it. Delete moves it to the Trash, where the admin can bring it back.", TourPage.Transactions, TourSheet.Actions, "actionsRemove"),
        TourStep("actionsTagFund", "Tag It to a Fund", "Tag a purchase to Extra Spending or an event fund, and it counts against that fund instead of your week. Regular Spending untags it.", TourPage.Transactions, TourSheet.Actions, "actionsTagFund"),
        TourStep("fundsPage", "Funds", "This is Funds — Spending, Extra Spending, Tzedaka, Overspent (Past), and event funds. Tap a card to open it.", TourPage.Funds, TourSheet.None, null),
        TourStep("addEventFund", "Add an Event Fund", "Tap + to make a new event fund — give it a name, a cap, and dates, then tag purchases to it from Actions.", TourPage.Funds, TourSheet.None, "addEventFund"),
        TourStep("savingsCard", "Extra Spending", "Extra Spending is for a specific purchase, or to cover a week that goes over. It is not a general savings account.", TourPage.Funds, TourSheet.None, "savingsCard"),
        TourStep("extraSetAside", "Weekly Set-Aside", "Extra Spending can take a set amount from every week on its own — the Weekly Set-Aside. Turn it on, pick the amount, and it leaves your allowance at the start of the week.", TourPage.Funds, TourSheet.None, "extraSetAside"),
        TourStep("savingsActions", "Add and Take Out", "Add money any time, or take money out — back to Spending, or to pay debt. A purchase tagged to Extra Spending does not count against your week.", TourPage.Funds, TourSheet.None, "savingsActions"),
        TourStep("charityIncome", "Income Sets Aside Tzedaka", "When income comes in, your Tzedaka rate is set aside on its own. Available is what is ready to give; Given is what you already gave.", TourPage.Funds, TourSheet.None, "charityBreakdown"),
        TourStep("charityRules", "Your Tzedaka Rate", "You set the Tzedaka rate. Set it to 0% to pause it.", TourPage.Funds, TourSheet.None, "charityRules"),
        TourStep("charityActions", "Add to Tzedaka", "Tap Add to Tzedaka to put in extra, or Record a Donation for a gift you gave in cash.", TourPage.Funds, TourSheet.None, "charityActions"),
        TourStep("debtCard", "Overspent (Past)", "Overspent (Past) lives here — what past weeks cost over your allowance. Open the card to pay it down or change the rule.", TourPage.Funds, TourSheet.None, "debtCard"),
        TourStep("debtIdea", "Overspent (Past)", "This is the total still owed from past weeks that cost more than your allowance.", TourPage.Funds, TourSheet.None, "debtCard"),
        TourStep("debtRule", "Overspent (Past) Payment Rule", "Part of each week's allowance pays the debt down before you spend — a percent, a fixed amount, or off.", TourPage.Funds, TourSheet.None, "debtRule"),
        TourStep("surplusChoice", "Leftover Money", "When a week ends with money left over, you choose where it goes — Overspent (Past), Extra Spending, Tzedaka, or an event fund. It never moves quietly; Home tells you.", TourPage.Funds, TourSheet.None, "surplusChoice"),
        TourStep("debtActions", "Paying Overspent (Past) Down", "Pay the debt down from Extra Spending or from this week's allowance, or adjust the total here.", TourPage.Funds, TourSheet.None, "debtActions"),
        TourStep("eventFunds", "Event Funds", "For a trip, a simcha, or a season, make an event fund with a cap and dates. Tag purchases to it and it tracks what is left. Over the cap shows as a red negative number.", TourPage.Funds, TourSheet.None, "eventFundCard"),
        TourStep("householdInvite", "Share Your Household", "Share your household with this invite code — Copy it or Share it, and they join with the code when they sign up. Only the owner sees the code.", TourPage.Settings, TourSheet.Settings, "householdInvite"),
        TourStep("householdMembers", "Members and Roles", "Everyone in the household is listed with their role. The owner can make a member an Admin or remove them; Admins have full access except removing members.", TourPage.Settings, TourSheet.Settings, "householdMembers"),
        TourStep("connectBank", "Connect Your Bank", "Connect your bank here, and your purchases show up on their own.", TourPage.Settings, TourSheet.Settings, "bankConnection"),
        TourStep("bankSync", "Syncing", "Your bank syncs on its own. If a charge is missing, tap Sync — it pulls fresh from the bank. New charges can take a little while to appear.", TourPage.Settings, TourSheet.Settings, "bankSyncButton"),
        TourStep("connectEmail", "Email Alerts (Optional)", "Email alerts are optional. Connect them too, and purchases can show up faster.", TourPage.Settings, TourSheet.Settings, "emailAlerts"),
        TourStep("helpReplay", "Help, Any Time", "Forgot how something works? The walkthrough lives here in Settings, under App. Replay it any time — it always runs in the demo household.", TourPage.Settings, TourSheet.Settings, "helpCard"),
        TourStep("close", "You're Set", "That is the whole app. This was the demo household — your own account is exactly as you left it. Replay the walkthrough any time from Settings, under App.", TourPage.Home, TourSheet.None, null),
    )

    fun byId(id: String): TourStep? = all.firstOrNull { it.id == id }
}
