package com.getstag.app.data

import kotlinx.coroutines.async
import kotlinx.coroutines.supervisorScope
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import java.util.concurrent.ConcurrentHashMap

/**
 * Custom display names, plumbed from the same server rows iOS
 * reads:
 *
 * - `households.fund_names` — fund key ("spending" / "fund" /
 *   "charity" / "debt") → the household's own name for that fund
 *   (iOS `FundSectionID.displayName(customNames:)`). A missing or
 *   blank value means the caller's default name.
 * - `merchant_rules.display_name` — the "Show as" name taught for
 *   a merchant pattern, resolved with the iOS tiers
 *   (`MerchantDisplayName`): exact key, then includes/prefix
 *   containment, then squash equality; a card-scoped rule beats an
 *   unscoped one in the same tier and never matches another card.
 * - `merchant_aliases` — confirmed same-merchant spellings. Only
 *   when NO rule matches the row's own spelling is the other
 *   side of an alias pair tried (one hop), so a merged bank row
 *   ("COMCAST") reads under the name taught from the email
 *   spelling ("COMCAST XFINITY" → "XFINITY").
 *
 * With no matching rule the readable form shows (payment/P2P
 * wrapper stripped — iOS `MerchantNameCleaning`), never a raw
 * bank descriptor. Display only: stored rows are untouched.
 */

/** Fund keys in `households.fund_names` (iOS `FundSectionID`). */
object FundKeys {
    const val SPENDING = "spending"
    const val FUND = "fund"
    const val CHARITY = "charity"
    const val DEBT = "debt"
}

/** The household's custom name for [key], or [fallback] when none
 * is stored (missing/blank = default, shown exactly as typed). */
fun customFundName(
    fundNames: Map<String, String>,
    key: String,
    fallback: String,
): String = fundNames[key]?.trim()?.takeIf { it.isNotEmpty() } ?: fallback

/**
 * Readable merchant names (iOS `MerchantNameCleaning`, mirroring
 * the server cleaner): "APLPAY CHARIDY JEWISLOS ANGELES" reads
 * "CHARIDY JEWIS LOS ANGELES", "CASH APP*MOTTI BROOK" reads
 * "MOTTI BROOK". Conservative: only known wrappers strip, a bare
 * "CASH APP" keeps its name, and a glued token splits only at a
 * known place/org word. Spelling is never invented.
 */
object MerchantNameCleaning {

    private val concatenatedSuffixWords = listOf(
        "FOUNDATION", "UNIVERSITY", "SYNAGOGUE", "MANHATTAN", "BROOKLYN",
        "HOSPITAL", "INSTITUTE", "RESTAURANT", "PHARMACY", "ACADEMY",
        "COLLEGE", "YESHIVA", "CHARITY", "JEWISH", "SCHOOL", "CENTER",
        "CENTRE", "TEMPLE", "CHURCH", "MOSQUE", "MARKET", "BAKERY",
        "CHABAD", "TORAH", "QUEENS", "BRONX", "ANGELES", "COFFEE",
        "PIZZA", "YORK",
    )

    private val concatenatedPrefixWords = listOf(
        "CHARIDY", "JEWISH", "YESHIVA", "CHABAD",
    )

    private val paymentPrefix = Regex(
        "^(?:APLPAY|APL\\s+PAY|APPLE\\s*PAY|SQ\\s*\\*|TST\\s*\\*|PYMT\\s*\\*)[\\s*:\\-]*",
        RegexOption.IGNORE_CASE,
    )
    private val p2pWrapper = Regex(
        "^(?:CASH\\s*APP|PAYPAL|VENMO)\\s*\\*\\s*",
        RegexOption.IGNORE_CASE,
    )
    private val zelleWrapper = Regex(
        "^(?:ZELLE(?:\\s+PAYMENT)?|ZEL)\\s+(?:TO|FROM)\\s+",
        RegexOption.IGNORE_CASE,
    )

    /** Upper-cased, whitespace collapsed, wrapper stripped,
     * glued place/org words split. Never empties a name. */
    fun readable(merchant: String): String {
        var name = merchant.uppercase()
            .split(Regex("\\s+"))
            .filter { it.isNotEmpty() }
            .joinToString(" ")
        val stripped = name
            .replaceFirst(paymentPrefix, "")
            .replaceFirst(p2pWrapper, "")
            .replaceFirst(zelleWrapper, "")
            .trim()
        if (stripped.isNotEmpty()) name = stripped
        val tokens = name.split(' ').filter { it.isNotEmpty() }
        return tokens.mapIndexed { index, token ->
            splitConcatenatedToken(token, tokens.getOrNull(index + 1))
        }.joinToString(" ")
    }

    private fun splitConcatenatedToken(token: String, nextToken: String?): String {
        if (token.length < 7 ||
            !token.all { it in 'A'..'Z' }
        ) {
            return token
        }
        // "JEWISLOS ANGELES": only with ANGELES following.
        if (nextToken == "ANGELES" && token.endsWith("LOS") &&
            token.length - 3 >= 3
        ) {
            return "${token.dropLast(3)} LOS"
        }
        for (suffix in concatenatedSuffixWords) {
            if (token.endsWith(suffix) && token.length - suffix.length >= 3) {
                val head = splitConcatenatedToken(
                    token.dropLast(suffix.length), null,
                )
                return "$head $suffix"
            }
        }
        for (prefix in concatenatedPrefixWords) {
            if (token.startsWith(prefix) &&
                token.length - prefix.length >= 3
            ) {
                val tail = splitConcatenatedToken(
                    token.drop(prefix.length), nextToken,
                )
                return "$prefix $tail"
            }
        }
        return token
    }
}

/**
 * Resolves a stored merchant to its Show-as name under one
 * household's rules + aliases. Patterns and alias counterparts
 * are normalized ONCE at construction and results are cached per
 * merchant+card, so row rendering never re-normalizes rules.
 * Build one per household load (see [HouseholdDisplayNamesCache])
 * and reuse it; it is safe to read from any thread.
 */
class MerchantDisplayResolver(
    rules: List<MerchantRule> = emptyList(),
    aliases: List<MerchantAlias> = emptyList(),
) {
    private class PreparedRule(
        val rule: MerchantRule,
        val patternKey: String,
        val patternSquash: String,
    )

    private val prepared: List<PreparedRule> = rules.mapNotNull { rule ->
        val key = merchantRuleKey(rule.patternText)
        if (key.isEmpty()) {
            null
        } else {
            PreparedRule(rule, key, squashOf(key))
        }
    }

    /** Squashed spelling → the other side(s) of its alias pairs. */
    private val counterparts: Map<String, List<String>> = buildMap {
        for (alias in aliases) {
            val aSquash = merchantRuleSquash(alias.nameA)
            val bSquash = merchantRuleSquash(alias.nameB)
            if (aSquash.isEmpty() || bSquash.isEmpty()) continue
            put(aSquash, get(aSquash).orEmpty() + alias.nameB)
            put(bSquash, get(bSquash).orEmpty() + alias.nameA)
        }
    }

    private val resultCache = ConcurrentHashMap<String, String>()

    /** True when the household has taught no names at all. */
    val isEmpty: Boolean get() = prepared.isEmpty() && counterparts.isEmpty()

    /**
     * The name to show for [merchant] on card [cardSuffix]
     * (null = card unknown, every rule applies): the best
     * matching rule's Show-as name, else the readable form.
     */
    fun displayName(merchant: String, cardSuffix: String? = null): String {
        val cacheKey = merchant + "\u0000" + (cardSuffix ?: "")
        resultCache[cacheKey]?.let { return it }
        val resolved = matchingRule(merchant, cardSuffix)?.displayName
            ?.trim()?.takeIf { it.isNotEmpty() }
            ?: MerchantNameCleaning.readable(merchant)
        if (resultCache.size > 2000) resultCache.clear()
        resultCache[cacheKey] = resolved
        return resolved
    }

    /** The rule [displayName] would use, or null. Direct tiers
     * first; the alias tier only when nothing matches directly. */
    fun matchingRule(merchant: String, cardSuffix: String? = null): MerchantRule? {
        val merchantKey = merchantRuleKey(merchant)
        if (merchantKey.isEmpty()) return null
        bestDirectMatch(merchantKey, squashOf(merchantKey), cardSuffix)
            ?.let { return it.rule }
        var best: Match? = null
        for (counterpart in counterparts[squashOf(merchantKey)].orEmpty()) {
            val counterpartKey = merchantRuleKey(counterpart)
            if (counterpartKey.isEmpty()) continue
            val candidate = bestDirectMatch(
                counterpartKey, squashOf(counterpartKey), cardSuffix,
            ) ?: continue
            if (best == null || candidate.isBetterThan(best)) best = candidate
        }
        return best?.rule
    }

    private class Match(
        val rule: MerchantRule,
        val tier: Int,
        val scoped: Boolean,
        val patternLength: Int,
    ) {
        /** Lowest tier, then card-scoped, then longest pattern. */
        fun isBetterThan(other: Match): Boolean =
            tier < other.tier ||
                (tier == other.tier && scoped && !other.scoped) ||
                (tier == other.tier && scoped == other.scoped &&
                    patternLength > other.patternLength)
    }

    private fun bestDirectMatch(
        merchantKey: String,
        merchantSquash: String,
        cardSuffix: String?,
    ): Match? {
        var best: Match? = null
        for (preparedRule in prepared) {
            val rule = preparedRule.rule
            if (!scopeApplies(rule, cardSuffix)) continue
            val tier = when {
                preparedRule.patternKey == merchantKey -> 0
                (rule.matchType == "includes" || rule.matchType == "prefix") &&
                    preparedRule.patternSquash.isNotEmpty() &&
                    merchantSquash.contains(preparedRule.patternSquash) -> 1
                preparedRule.patternSquash == merchantSquash -> 2
                else -> continue
            }
            val candidate = Match(
                rule = rule,
                tier = tier,
                scoped = cardSuffix != null &&
                    !rule.scopeSuffixes.isNullOrEmpty(),
                patternLength = preparedRule.patternKey.length,
            )
            if (best == null || candidate.isBetterThan(best)) best = candidate
        }
        return best
    }

    companion object {
        /** `merchantRuleKey`: readable cleaning first, then strip
         * leading non-alphanumerics ("=TENYAD…" → "TENYAD…"). */
        fun merchantRuleKey(name: String): String =
            MerchantNameCleaning.readable(name)
                .dropWhile { !it.isAsciiAlphanumeric() }

        /** The key with every non-alphanumeric removed
         * ("TOIREM.ORG CHARITY" → "TOIREMORGCHARITY"). */
        fun merchantRuleSquash(name: String): String =
            squashOf(merchantRuleKey(name))

        private fun squashOf(key: String): String =
            key.filter { it.isAsciiAlphanumeric() }

        /** ASCII only — the server's `[A-Z0-9]` class. */
        private fun Char.isAsciiAlphanumeric(): Boolean =
            this in 'A'..'Z' || this in 'a'..'z' || this in '0'..'9'

        /** Nil/empty scope = all accounts; otherwise the row's
         * last 4 must be in scope. Unknown card = applies. */
        fun scopeApplies(rule: MerchantRule, cardSuffix: String?): Boolean {
            val scope = rule.scopeSuffixes
            if (scope.isNullOrEmpty()) return true
            if (cardSuffix == null) return true
            val wanted = cardSuffix.takeLast(4)
            return scope.any { it.takeLast(4) == wanted }
        }
    }
}

/**
 * Everything a screen needs to name things the household's way,
 * loaded together and cached: the real household name, the
 * custom fund names, and the merchant Show-as resolver.
 */
data class HouseholdDisplayNames(
    val householdName: String? = null,
    val fundNames: Map<String, String> = emptyMap(),
    val merchants: MerchantDisplayResolver = MerchantDisplayResolver(),
) {
    /** Real household name; "Household" only when unknown/blank. */
    val householdDisplayName: String
        get() = householdName?.trim()?.takeIf { it.isNotEmpty() } ?: "Household"

    fun fundName(key: String, fallback: String): String =
        customFundName(fundNames, key, fallback)

    fun merchantName(transaction: Transaction): String =
        merchants.displayName(transaction.merchant, transaction.cardSuffix)

    companion object {
        val EMPTY = HouseholdDisplayNames()
    }
}

/**
 * Process-wide cache for [HouseholdDisplayNames]: one entry per
 * household, refreshed after [TTL_MILLIS] or on demand (a screen's
 * Refresh). Loads run the three small queries in parallel —
 * never a transaction history — and a failed piece falls back to
 * the last good value (or defaults) instead of failing the
 * screen: a name lookup must never blank Funds/Transactions.
 * Concurrent callers coalesce onto one load.
 */
object HouseholdDisplayNamesCache {

    private const val TTL_MILLIS = 5 * 60 * 1000L

    private class Entry(
        val names: HouseholdDisplayNames,
        val loadedAtMillis: Long,
    )

    private val mutex = Mutex()
    private val entries = mutableMapOf<String, Entry>()

    suspend fun load(
        client: SupabaseClient,
        householdId: String,
        forceRefresh: Boolean = false,
    ): HouseholdDisplayNames = mutex.withLock {
        val cached = entries[householdId]
        if (!forceRefresh && cached != null &&
            System.currentTimeMillis() - cached.loadedAtMillis < TTL_MILLIS
        ) {
            return@withLock cached.names
        }
        val previous = cached?.names ?: HouseholdDisplayNames.EMPTY
        val loaded = supervisorScope {
            val householdInfo = async {
                runCatching {
                    client.postgrest.householdDisplayInfo(householdId)
                }.getOrNull()
            }
            val rules = async {
                runCatching { client.postgrest.merchantRules(householdId) }
                    .getOrNull()
            }
            val aliases = async {
                runCatching { client.postgrest.merchantAliases(householdId) }
                    .getOrNull()
            }
            val info = householdInfo.await()
            val loadedRules = rules.await()
            val loadedAliases = aliases.await()
            HouseholdDisplayNames(
                householdName = info?.first ?: previous.householdName,
                fundNames = info?.second ?: previous.fundNames,
                // Keep the previous resolver unless BOTH halves
                // loaded — a half-loaded resolver would rename
                // rows wrongly (rules without their aliases).
                merchants = if (loadedRules != null && loadedAliases != null) {
                    MerchantDisplayResolver(loadedRules, loadedAliases)
                } else {
                    previous.merchants
                },
            )
        }
        entries[householdId] = Entry(loaded, System.currentTimeMillis())
        loaded
    }

    /** Drop a household's entry (sign-out / household switch). */
    suspend fun invalidate(householdId: String) {
        mutex.withLock { entries.remove(householdId) }
    }
}
