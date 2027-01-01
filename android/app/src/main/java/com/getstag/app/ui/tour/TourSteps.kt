package com.getstag.app.ui.tour

// Walkthrough steps for ANDROID, over the real screens running on
// the demo transport (DemoTransport). Only features the Android app
// actually has are described — no Weekly Allowance popup, no
// Calculator, no merchant editor, no email alerts (iOS-only today).
// Grouped by page, no page hopping: Home, Transactions, Review,
// Funds, Settings, Close.

enum class TourPage { Home, Transactions, Review, Funds, Settings }

data class TourStep(
    val id: String,
    val title: String,
    val line: String,
    val page: TourPage,
)

object WalkthroughSteps {
    val all: List<TourStep> = listOf(
        TourStep("welcome", "Welcome to STAGE", "This is a demo household with sample numbers, so you can see everything. STAGE suggests what to spend each week, what to put aside, and what to give to Tzedaka — and tracks it all in one place. Your own account is untouched.", TourPage.Home),
        TourStep("homePage", "Home", "This is Home — your week at a glance: what is left to spend, and what is set aside for Tzedaka.", TourPage.Home),
        TourStep("homeBanners", "Banners Explain", "When money moves on its own — a week closing, a refund that needs a home — a banner here says what happened. Tap it to see why, or to change it.", TourPage.Home),
        TourStep("spendingNumber", "What You Can Spend", "This is what you have left to spend this week, after the weekly set-aside and the Overspent (Past) payment.", TourPage.Home),
        TourStep("charityCard", "Tzedaka", "This is your Tzedaka money — 10% of what comes in, to start. The big number is what is available to give. Tap it to open Funds.", TourPage.Home),
        TourStep("extraRow", "Extra Spending", "Extra Spending is for a specific purchase, or to cover a week that goes over. It is not a general savings account.", TourPage.Home),
        TourStep("recent", "Recent", "Your latest transactions. Excluded rows still show, marked Excluded. See All opens the full list.", TourPage.Home),
        TourStep("widget", "The Widget", "Want these two numbers on your phone's Home Screen? Add the STAGE widget there, and Spending and Tzedaka stay in front of you without opening the app.", TourPage.Home),
        TourStep("transactionsPage", "Transactions", "This is Transactions — everything that came in and went out, all in one place. Load More shows the next rows.", TourPage.Transactions),
        TourStep("search", "Search", "Search looks through your whole history by merchant name.", TourPage.Transactions),
        TourStep("addPurchase", "Add by Hand", "Add Purchase records something by hand — what you bought, and how much it cost.", TourPage.Transactions),
        TourStep("export", "Export", "Export sends your transactions out as a file — PDF, Excel, or Word — with a preview of exactly what the file will contain.", TourPage.Transactions),
        TourStep("openRow", "Open a Row", "Tap any row to open its actions: change how it counts — Purchase, Income, Tzedaka, or Expense — exclude it, restore it, or delete it.", TourPage.Transactions),
        TourStep("reviewPage", "Review", "When something needs a look, it waits in Review — possible duplicates and refunds to place.", TourPage.Review),
        TourStep("reviewDuplicates", "Duplicates", "The same amount a few days apart might be one charge reported twice. Choose Same Charge or Keep Both.", TourPage.Review),
        TourStep("reviewRefunds", "Refunds", "Link a refund to the purchase it came from — search your whole history — or choose where the money goes: Spending, Tzedaka, Extra Spending, or Overspent (Past).", TourPage.Review),
        TourStep("fundsPage", "Funds", "This is Funds — Tzedaka, Extra Spending, Debt, and event funds, each with its own card.", TourPage.Funds),
        TourStep("charityFund", "Tzedaka in Funds", "When income comes in, your Tzedaka rate is set aside on its own. Record Income adds income by hand; Record Cash Gift records a gift you gave in cash.", TourPage.Funds),
        TourStep("extraFund", "Extra Spending in Funds", "Extra Spending can take a set amount from every week on its own — the Weekly Set-Aside. Add money any time, or take money out.", TourPage.Funds),
        TourStep("debtCard", "Debt", "Debt is what past weeks cost over your allowance. Part of each week's allowance pays it down before you spend — a percent, a fixed amount, or off.", TourPage.Funds),
        TourStep("eventFunds", "Event Funds", "For a trip, a simcha, or a season, an event fund tracks what is left of its cap. Over the cap shows as a red negative number.", TourPage.Funds),
        TourStep("settingsPage", "Settings", "Settings holds your profile, your household, and your bank connection.", TourPage.Settings),
        TourStep("householdInvite", "Share Your Household", "Share your household with this invite code — they join with the code when they sign up. Only the owner sees the code.", TourPage.Settings),
        TourStep("householdMembers", "Members and Roles", "Everyone in the household is listed with their role.", TourPage.Settings),
        TourStep("connectBank", "Connect Your Bank", "Connect your bank here, and your purchases show up on their own. Sync pulls fresh from the bank when a charge is missing.", TourPage.Settings),
        TourStep("helpReplay", "Help, Any Time", "Forgot how something works? The walkthrough lives in Settings, under App Walkthrough. Replay it any time — it always runs in the demo household.", TourPage.Settings),
        TourStep("close", "You're Set", "That is the whole app. This was the demo household — your own account is exactly as you left it. Replay the walkthrough any time from Settings, under App Walkthrough.", TourPage.Home),
    )

    fun byId(id: String): TourStep? = all.firstOrNull { it.id == id }
}
