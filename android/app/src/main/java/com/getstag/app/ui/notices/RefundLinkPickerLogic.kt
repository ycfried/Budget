package com.getstag.app.ui.notices

import com.getstag.app.data.Transaction
import kotlin.math.abs

/**
 * Pure refund-link picker logic (Review + Home popup share it):
 * which server query a picker state means, and how pages merge.
 * No Android/Compose imports, so every rule is unit-testable
 * (RefundLinkPickerTest).
 *
 * Efficiency contract: opening the picker fetches ONE page
 * ([PAGE_SIZE] rows + a one-row probe), never the whole history.
 * Search is debounced by the UI ([DEBOUNCE_MS]) and runs on the
 * server over the whole eligible history (merchant / amount /
 * date), paginated with Load More — there is no top-10 cut.
 *
 * Suggested (blank search) keeps the iOS ordering lesson: exact
 * amount, same merchant first, then the rest of that merchant —
 * an exact purchase buried under newer same-merchant charges
 * still surfaces on the first page.
 */
object RefundLinkPickerLogic {
    /** Rows per page; each fetch asks for one probe row more. */
    const val PAGE_SIZE = 25

    /** Search typing pause before a server query fires. */
    const val DEBOUNCE_MS = 350L

    /** Same-merchant stem: the merchant's first word, or null. */
    fun merchantStem(merchant: String): String? =
        merchant.trim().split(Regex("\\s+")).firstOrNull()
            ?.let { sanitizeSearch(it) }
            ?.takeIf { it.isNotEmpty() }

    /**
     * Search text safe for a PostgREST `ilike` inside an `or=(…)`
     * operand: wildcards and operand separators are stripped, so
     * user typing can never widen the query or break its shape.
     */
    fun sanitizeSearch(raw: String): String =
        raw.trim().map { if (it in "%_*(),\\") ' ' else it }
            .joinToString("")
            .replace(Regex("\\s+"), " ")
            .trim()

    /**
     * Amounts a search could mean, in cents (iOS SearchMatch
     * parity: the formatted amount and the raw cents both match).
     * "$148.28" / "148.28" mean exactly 14828; a plain integer
     * means that many dollars AND that many cents ("148" finds
     * $148.00 and $1.48); anything else means no amount.
     */
    fun searchAmountCents(raw: String): List<Int> {
        val clean = raw.trim().removePrefix("$").replace(",", "")
        if (clean.isEmpty() || !clean.all { it.isDigit() || it == '.' }) {
            return emptyList()
        }
        val parts = clean.split(".")
        if (parts.size > 2 || parts[0].isEmpty()) return emptyList()
        val dollars = parts[0].toLongOrNull() ?: return emptyList()
        if (dollars > 10_000_000L) return emptyList()
        return if (parts.size == 2) {
            val centsPart = parts[1]
            if (centsPart.isEmpty() || centsPart.length > 2) {
                emptyList()
            } else {
                listOf(
                    (dollars * 100 + centsPart.padEnd(2, '0').toLong()).toInt(),
                )
            }
        } else {
            listOf((dollars * 100).toInt(), dollars.toInt())
                .filter { it > 0 }
                .distinct()
        }
    }

    /** A `YYYY-MM-DD` search, or null when it is not a real date shape. */
    fun searchDate(raw: String): String? {
        val clean = raw.trim()
        val match = Regex("""(\d{4})-(\d{2})-(\d{2})""").matchEntire(clean)
            ?: return null
        val month = match.groupValues[2].toInt()
        val day = match.groupValues[3].toInt()
        return if (month in 1..12 && day in 1..31) clean else null
    }

    /** True when a candidate is the refund's exact amount. */
    fun isExactAmount(refund: Transaction, purchase: Transaction): Boolean =
        purchase.amountCents == abs(refund.amountCents) &&
            purchase.amountCents > 0
}

/**
 * What one picker fetch means. The composable turns each into a
 * single paginated `refundLinkCandidates` server query:
 * - [EXACT]: same merchant (stem), exact refund amount.
 * - [GENERAL]: same merchant (stem), any amount.
 * - [SEARCH]: the typed search over the whole eligible history,
 *   or (browse-all) every eligible purchase, newest first.
 */
enum class RefundLinkFetchKind { EXACT, GENERAL, SEARCH }

data class RefundLinkFetch(
    val kind: RefundLinkFetchKind,
    val limit: Int,
    val offset: Int,
)

/**
 * Paging cursors for one picker session. Offsets count raw server
 * rows consumed (probe rows are re-fetched, never skipped);
 * [seenIds] dedupes the general stream against exact rows already
 * shown, so a purchase never appears twice.
 */
data class RefundLinkPagingState(
    val exactOffset: Int = 0,
    val generalOffset: Int = 0,
    val searchOffset: Int = 0,
    val exactExhausted: Boolean = false,
    val generalExhausted: Boolean = false,
    val searchExhausted: Boolean = false,
    val seenIds: Set<String> = emptySet(),
)

data class RefundLinkPage(
    val rows: List<Transaction>,
    val state: RefundLinkPagingState,
    val hasMore: Boolean,
)

/**
 * Load one display page. [searching] (typed search or browse-all)
 * is a single server stream; suggested fills the page from the
 * exact stream first, then the general stream, skipping rows
 * already shown. Every fetch is bounded to the rows still needed
 * plus one probe row — the whole history is never pulled.
 */
suspend fun loadRefundLinkPage(
    state: RefundLinkPagingState,
    searching: Boolean,
    pageSize: Int = RefundLinkPickerLogic.PAGE_SIZE,
    fetch: suspend (RefundLinkFetch) -> List<Transaction>,
): RefundLinkPage {
    if (searching) {
        if (state.searchExhausted) {
            return RefundLinkPage(emptyList(), state, hasMore = false)
        }
        val fetched = fetch(
            RefundLinkFetch(
                RefundLinkFetchKind.SEARCH,
                limit = pageSize + 1,
                offset = state.searchOffset,
            ),
        )
        val rows = fetched.take(pageSize).filterNot { it.isInTrash }
            .filterNot { it.id in state.seenIds }
        val next = state.copy(
            searchOffset = state.searchOffset + minOf(fetched.size, pageSize),
            searchExhausted = fetched.size <= pageSize,
            seenIds = state.seenIds + rows.map { it.id },
        )
        return RefundLinkPage(rows, next, hasMore = !next.searchExhausted)
    }

    var next = state
    val rows = mutableListOf<Transaction>()
    // Bounded fill loop: dedupe can leave slots open, but a page
    // load never becomes an unbounded walk — Load More continues.
    var fetches = 0
    while (rows.size < pageSize && fetches < 4) {
        val kind = when {
            !next.exactExhausted -> RefundLinkFetchKind.EXACT
            !next.generalExhausted -> RefundLinkFetchKind.GENERAL
            else -> break
        }
        val slots = pageSize - rows.size
        val fetched = fetch(
            RefundLinkFetch(
                kind = kind,
                limit = slots + 1,
                offset = if (kind == RefundLinkFetchKind.EXACT) {
                    next.exactOffset
                } else {
                    next.generalOffset
                },
            ),
        )
        fetches++
        val consumed = minOf(fetched.size, slots)
        val fresh = fetched.take(consumed).filterNot { it.isInTrash }
            .filterNot { it.id in next.seenIds || rows.any { row -> row.id == it.id } }
        rows += fresh
        // Fewer raw rows than the probe asked for = stream ended.
        val exhausted = fetched.size <= slots
        next = when (kind) {
            RefundLinkFetchKind.EXACT -> next.copy(
                exactOffset = next.exactOffset + consumed,
                exactExhausted = exhausted,
                seenIds = next.seenIds + fresh.map { it.id },
            )
            else -> next.copy(
                generalOffset = next.generalOffset + consumed,
                generalExhausted = exhausted,
                seenIds = next.seenIds + fresh.map { it.id },
            )
        }
        // A probe row (not exhausted) with a full page ends the
        // loop by size; dedupe leaving slots open fetches the
        // next chunk instead of returning a short page.
    }
    return RefundLinkPage(
        rows = rows,
        state = next,
        hasMore = !next.exactExhausted || !next.generalExhausted,
    )
}
