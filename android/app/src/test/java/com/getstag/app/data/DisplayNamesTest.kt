package com.getstag.app.data

import org.junit.Assert.assertEquals
import org.junit.Test

/**
 * Custom fund names + merchant Show-as resolution, mirroring
 * iOS `FundSectionID.displayName(customNames:)` and
 * `MerchantDisplayName` / `MerchantNameCleaning`: exact rule,
 * includes/prefix, squash, alias tier only when no direct rule
 * matches, card scope, readable fallback.
 */
class DisplayNamesTest {

    private fun rule(
        pattern: String,
        displayName: String,
        matchType: String = "exact",
        scopeSuffixes: List<String>? = null,
    ) = MerchantRule(
        id = "rule-$pattern-$displayName",
        householdId = "household",
        patternText = pattern,
        matchType = matchType,
        displayName = displayName,
        fixedKind = null,
        p2pMethod = null,
        expenseFrequency = null,
        scopeSuffixes = scopeSuffixes,
        iconDomain = null,
        createdAt = null,
        sourceMerchant = null,
    )

    private fun alias(nameA: String, nameB: String) = MerchantAlias(
        id = null,
        householdId = "household",
        nameA = nameA,
        nameB = nameB,
        confirmedBy = null,
        createdAt = null,
    )

    // MARK: - Fund names

    @Test
    fun `custom fund name wins and blank falls back to default`() {
        val names = mapOf(
            FundKeys.CHARITY to "Maaser",
            FundKeys.FUND to "  ",
            FundKeys.DEBT to "Owed",
        )
        assertEquals("Maaser", customFundName(names, FundKeys.CHARITY, "Tzedaka"))
        assertEquals(
            "Extra Spending",
            customFundName(names, FundKeys.FUND, "Extra Spending"),
        )
        assertEquals("Owed", customFundName(names, FundKeys.DEBT, "Debt"))
        assertEquals(
            "Spending",
            customFundName(names, FundKeys.SPENDING, "Spending"),
        )
        assertEquals(
            "Tzedaka",
            HouseholdDisplayNames.EMPTY.fundName(FundKeys.CHARITY, "Tzedaka"),
        )
    }

    @Test
    fun `household display name is real with Household only as fallback`() {
        assertEquals(
            "Friedman Family",
            HouseholdDisplayNames(householdName = " Friedman Family ")
                .householdDisplayName,
        )
        assertEquals(
            "Household",
            HouseholdDisplayNames(householdName = " ").householdDisplayName,
        )
        assertEquals(
            "Household",
            HouseholdDisplayNames.EMPTY.householdDisplayName,
        )
    }

    // MARK: - Merchant rules

    @Test
    fun `exact show-as rule renames the merchant`() {
        val resolver = MerchantDisplayResolver(
            rules = listOf(rule("TOIREMORG", "Toiremorg")),
        )
        assertEquals("Toiremorg", resolver.displayName("TOIREMORG"))
        assertEquals("Toiremorg", resolver.displayName("toiremorg"))
        // Leading junk keys the same way the server keys it.
        assertEquals(
            "Tenyad",
            MerchantDisplayResolver(
                rules = listOf(rule("TENYADKALLAHGEMACH", "Tenyad")),
            ).displayName("=TENYADKALLAHGEMACH"),
        )
    }

    @Test
    fun `includes rule and squash equality match like iOS`() {
        val includes = MerchantDisplayResolver(
            rules = listOf(
                rule("TOIREMORG", "Toiremorg", matchType = "includes"),
            ),
        )
        assertEquals(
            "Toiremorg",
            includes.displayName("TOIREM.ORG CHARITY"),
        )
        // Exact-type rule still matches on squash equality.
        val exact = MerchantDisplayResolver(
            rules = listOf(rule("TOIREMORGCHARITY", "Toiremorg")),
        )
        assertEquals("Toiremorg", exact.displayName("TOIREM.ORG CHARITY"))
    }

    @Test
    fun `exact tier beats includes and longest pattern wins ties`() {
        val resolver = MerchantDisplayResolver(
            rules = listOf(
                rule("AMAZON", "Includes Name", matchType = "includes"),
                rule("AMAZON MKTPLACE", "Exact Name"),
            ),
        )
        assertEquals("Exact Name", resolver.displayName("AMAZON MKTPLACE"))

        val tied = MerchantDisplayResolver(
            rules = listOf(
                rule("AMAZON", "Short", matchType = "includes"),
                rule("AMAZON MKT", "Longer", matchType = "includes"),
            ),
        )
        assertEquals("Longer", tied.displayName("AMAZON MKTPLACE"))
    }

    @Test
    fun `alias tier names a merged bank row from the email spelling`() {
        val resolver = MerchantDisplayResolver(
            rules = listOf(rule("COMCAST XFINITY", "XFINITY")),
            aliases = listOf(alias("COMCAST", "COMCAST XFINITY")),
        )
        assertEquals("XFINITY", resolver.displayName("COMCAST"))
        assertEquals("XFINITY", resolver.displayName("comcast."))
    }

    @Test
    fun `direct rule always beats the alias tier`() {
        val resolver = MerchantDisplayResolver(
            rules = listOf(
                rule("COMCAST XFINITY", "XFINITY"),
                rule("COMCAST", "Comcast Direct"),
            ),
            aliases = listOf(alias("COMCAST", "COMCAST XFINITY")),
        )
        assertEquals("Comcast Direct", resolver.displayName("COMCAST"))
    }

    @Test
    fun `alias without a rule leaves the merchant readable`() {
        val resolver = MerchantDisplayResolver(
            aliases = listOf(alias("COMCAST", "COMCAST XFINITY")),
        )
        assertEquals("COMCAST", resolver.displayName("COMCAST"))
        assertEquals("WALMART", resolver.displayName("WALMART"))
    }

    @Test
    fun `card-scoped rule never matches another card`() {
        val resolver = MerchantDisplayResolver(
            rules = listOf(
                rule("AMAZON", "Amazon", scopeSuffixes = listOf("1005")),
                rule("AMAZON", "Amazon Other"),
            ),
        )
        // Scoped beats unscoped on its own card…
        assertEquals("Amazon", resolver.displayName("AMAZON", "1005"))
        // …and never applies to a different card.
        assertEquals("Amazon Other", resolver.displayName("AMAZON", "2222"))

        val scopedOnly = MerchantDisplayResolver(
            rules = listOf(
                rule("AMAZON", "Amazon", scopeSuffixes = listOf("1005")),
            ),
        )
        assertEquals("AMAZON", scopedOnly.displayName("AMAZON", "2222"))
    }

    // MARK: - Readable fallback

    @Test
    fun `readable form strips payment and P2P wrappers`() {
        val resolver = MerchantDisplayResolver()
        assertEquals(
            "MOTTI BROOK",
            resolver.displayName("CASH APP*MOTTI BROOK"),
        )
        assertEquals(
            "CHARIDY JEWIS LOS ANGELES",
            resolver.displayName("APLPAY CHARIDY JEWISLOS ANGELES"),
        )
        assertEquals(
            "360K FOR YALD BROOKLYN",
            resolver.displayName("APLPAY 360K FOR YALDBROOKLYN"),
        )
        // A bare method name is the merchant — never stripped away.
        assertEquals("CASH APP", resolver.displayName("CASH APP"))
        assertEquals("APLPAY", resolver.displayName("APLPAY"))
        assertEquals("", resolver.displayName(""))
    }

    @Test
    fun `rule taught on the wrapped spelling matches the person`() {
        val resolver = MerchantDisplayResolver(
            rules = listOf(rule("CASH APP*MOTTI BROOK", "Motti")),
        )
        assertEquals("Motti", resolver.displayName("MOTTI BROOK"))
        assertEquals("Motti", resolver.displayName("CASH APP*MOTTI BROOK"))
    }
}
