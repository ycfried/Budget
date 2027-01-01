import XCTest
@testable import OnBudget
import OnBudgetKit

/// No guessed merchant icons (owner, Nov 22, 2026 — build 57).
/// THE Timepiece wore a blurry clock from the auto-guessed
/// thetimepiece.com; the owner ruled that a transaction with no
/// merchant or available logo should rely on the DEFAULT monogram
/// rather than a made-up or improper icon. The auto-guess and the
/// remembered guesses are removed — resolvedDomain is curated-only.
/// These tests pin that: an unmapped merchant resolves to nil (so
/// the row shows its monogram initial), while curated merchants
/// still resolve to their real domains. The bank/email dedupe
/// merge is a separate path and is NOT covered here.
final class TransactionIconLookupTests: XCTestCase {
    func testUnmappedMerchantResolvesToNil() {
        // THE Timepiece is the reported case: no curated entry,
        // so no favicon is fetched and the row shows the monogram.
        XCTAssertNil(TransactionIconLookup.resolvedDomain(for: "THE Timepiece"))
        XCTAssertNil(TransactionIconLookup.resolvedDomain(for: "Avraham Friedman"))
        XCTAssertNil(TransactionIconLookup.resolvedDomain(for: "Fraida Grossman"))
    }

    func testCuratedMerchantsStillResolve() {
        XCTAssertEqual(TransactionIconLookup.resolvedDomain(for: "Amazon"), "amazon.com")
        XCTAssertEqual(TransactionIconLookup.resolvedDomain(for: "Royal Farms"), "royalfarms.com")
        XCTAssertEqual(TransactionIconLookup.resolvedDomain(for: "Carter's"), "carters.com")
        // Erie must resolve to the insurer, not erie.com.
        XCTAssertEqual(TransactionIconLookup.resolvedDomain(for: "Erie Insurance"), "erieinsurance.com")
    }

    func testTimepieceMonogramInitial() {
        // The fallback tile for THE Timepiece is a monogram "T".
        XCTAssertEqual(TransactionIconLookup.initial(for: "THE Timepiece"), "T")
    }

    func testCuratedBrandColourStillKnown() {
        XCTAssertEqual(TransactionIconLookup.merchantBrandHex(for: "Amazon"), "#ff9900")
        // An unmapped merchant has no brand colour — its monogram
        // uses the soft neutral tile, never an invented colour.
        XCTAssertNil(TransactionIconLookup.merchantBrandHex(for: "THE Timepiece"))
    }

    // MARK: - Build 60 — logo fit + HomeGoods high-res source
    // (owner, Nov 22, 2026)

    func testFittedSizeKeepsWideLogoWhole() {
        // Seven Mile Market's favicon is 168×107 (wide): fit
        // keeps the full width and shrinks the height — it must
        // NOT come back as the whole 40×40 tile (that would be
        // the old fill-by-cropping, which cut it to "MIL"/"ARKE").
        let wide = TransactionIconView.fittedSize(imageSize: CGSize(width: 168, height: 107), tileSize: 40)
        XCTAssertEqual(wide.width, 40, accuracy: 0.01)
        XCTAssertEqual(wide.height, 40 * 107 / 168, accuracy: 0.01)
        // A square source fills the tile exactly, as before.
        let square = TransactionIconView.fittedSize(imageSize: CGSize(width: 48, height: 48), tileSize: 40)
        XCTAssertEqual(square.width, 40, accuracy: 0.01)
        XCTAssertEqual(square.height, 40, accuracy: 0.01)
        // A tall source keeps its full height and narrows.
        let tall = TransactionIconView.fittedSize(imageSize: CGSize(width: 107, height: 168), tileSize: 40)
        XCTAssertEqual(tall.width, 40 * 107 / 168, accuracy: 0.01)
        XCTAssertEqual(tall.height, 40, accuracy: 0.01)
        // A degenerate source falls back to the whole tile.
        let zero = TransactionIconView.fittedSize(imageSize: .zero, tileSize: 40)
        XCTAssertEqual(zero.width, 40, accuracy: 0.01)
        XCTAssertEqual(zero.height, 40, accuracy: 0.01)
    }

    func testHomeGoodsUsesHigherResOverride() {
        // The site's own favicon is only 48×48 ("HG" tile), so
        // the curated override points at the 280×94 wordmark on
        // Wikimedia Commons instead (verified Nov 22, 2026:
        // fetched, 200, the dark-red "HomeGoods" wordmark).
        XCTAssertEqual(
            TransactionIconLookup.iconURL(for: "HomeGoods")?.absoluteString,
            "https://upload.wikimedia.org/wikipedia/commons/8/88/Homegoods_logo.png"
        )
        // The curated domain map itself is untouched — the
        // override is layered on top of it.
        XCTAssertEqual(TransactionIconLookup.resolvedDomain(for: "HomeGoods"), "homegoods.com")
    }

    func testOtherMerchantsStillUseFaviconService() {
        XCTAssertEqual(
            TransactionIconLookup.iconURL(for: "Amazon")?.absoluteString,
            "https://www.google.com/s2/favicons?sz=128&domain=amazon.com"
        )
        XCTAssertEqual(
            TransactionIconLookup.iconURL(for: "Seven Mile Market")?.absoluteString,
            "https://www.google.com/s2/favicons?sz=128&domain=sevenmilemarket.com"
        )
        XCTAssertNil(TransactionIconLookup.iconURL(for: "THE Timepiece"))
    }

    // MARK: - Build 99 — owner-managed icon state (Merchant Rules)

    /// The removed / confirmed / custom sets live in
    /// UserDefaults, shared with the app — every test here
    /// clears them first and last, so a recorded removal can
    /// never leak into the curated-map tests above. The
    /// needs-icon list is cleared too (the Plaid-logo tests
    /// record into it).
    override func tearDown() {
        UserDefaults.standard.removeObject(forKey: "hb-merchant-removed-icon-domains")
        UserDefaults.standard.removeObject(forKey: "hb-merchant-confirmed-icon-domains")
        UserDefaults.standard.removeObject(forKey: "hb-merchant-custom-icon-domains")
        UserDefaults.standard.removeObject(forKey: "hb-merchant-picked-icon-domains")
        UserDefaults.standard.removeObject(forKey: "hb-merchants-needing-icon")
        // Speed (Dec 15, 2026): the owner-managed maps are
        // cached in memory now — clearing UserDefaults alone
        // would leave the caches holding the last test's state.
        TransactionIconLookup.resetInMemoryIconCaches()
        super.tearDown()
    }

    func testRemovedDomainSuppressesIcon() {
        // Amazon resolves, then the owner removes it: the
        // lookup returns nil (monogram) and even the icon URL
        // is gone. Clearing the removal brings it back — the
        // curated map itself is never edited.
        XCTAssertEqual(TransactionIconLookup.merchantDomain(for: "Amazon"), "amazon.com")
        TransactionIconLookup.recordRemovedIconDomain("amazon.com")
        XCTAssertNil(TransactionIconLookup.merchantDomain(for: "Amazon"))
        XCTAssertNil(TransactionIconLookup.iconURL(for: "Amazon"))
        TransactionIconLookup.clearRemovedIconDomain("amazon.com")
        XCTAssertEqual(TransactionIconLookup.merchantDomain(for: "Amazon"), "amazon.com")
    }

    func testRemovedDomainSuppressesOverrideToo() {
        // HomeGoods has both a curated domain AND an override
        // URL — removing the domain must suppress the override
        // as well, or Remove would leave the wordmark showing.
        XCTAssertNotNil(TransactionIconLookup.iconURL(for: "HomeGoods"))
        TransactionIconLookup.recordRemovedIconDomain("homegoods.com")
        XCTAssertNil(TransactionIconLookup.iconURL(for: "HomeGoods"))
        TransactionIconLookup.clearRemovedIconDomain("homegoods.com")
        XCTAssertNotNil(TransactionIconLookup.iconURL(for: "HomeGoods"))
    }

    func testConfirmedDomainIsRecorded() {
        XCTAssertFalse(TransactionIconLookup.confirmedIconDomains().contains("amazon.com"))
        TransactionIconLookup.recordConfirmedIconDomain("amazon.com")
        XCTAssertTrue(TransactionIconLookup.confirmedIconDomains().contains("amazon.com"))
        TransactionIconLookup.clearConfirmedIconDomain("amazon.com")
        XCTAssertFalse(TransactionIconLookup.confirmedIconDomains().contains("amazon.com"))
    }

    func testCustomSlugResolvesForUnmappedMerchant() {
        // Belluno Cafe has no curated domain (it sits on the
        // Merchants Without an Icon list). Uploading an icon
        // records its slug, and the lookup then resolves it —
        // the curated map is consulted first, so a later
        // curated entry would still win.
        XCTAssertNil(TransactionIconLookup.merchantDomain(for: "BELLUNO CAFE"))
        XCTAssertEqual(TransactionIconLookup.iconSlug(for: "BELLUNO CAFE"), "belluno-cafe")
        XCTAssertTrue(TransactionIconLookup.recordCustomIconDomain("belluno-cafe", forMerchant: "BELLUNO CAFE"))
        XCTAssertEqual(TransactionIconLookup.merchantDomain(for: "BELLUNO CAFE"), "belluno-cafe")
        // A slug already claimed by another merchant is refused.
        XCTAssertFalse(TransactionIconLookup.recordCustomIconDomain("belluno-cafe", forMerchant: "NORIBAR"))
        // A name of pure punctuation cannot be slugged.
        XCTAssertNil(TransactionIconLookup.iconSlug(for: "!!!"))
    }

    // MARK: - Server-side P2P marker (owner, Nov 29, 2026 — "do it all")

    func testMarkerResolvesChoniRow() {
        // The live case: the Choni Marasow $16.08 Zelle (Nov 21,
        // 2026) carries p2p_method 'zelle' in the database but its
        // merchant name is clean ("CHONI MARASOW") — no keyword
        // matches it. The marker alone must resolve the Zelle icon
        // and the P2P filter.
        XCTAssertEqual(TransactionIconLookup.p2pMethod(for: "CHONI MARASOW", marker: "zelle"), "zelle")
        XCTAssertTrue(TransactionIconLookup.isP2P(merchant: "CHONI MARASOW", marker: "zelle"))
        XCTAssertEqual(
            TransactionIconLookup.iconURL(for: "CHONI MARASOW", marker: "zelle")?.absoluteString,
            "https://www.google.com/s2/favicons?sz=128&domain=zellepay.com"
        )
        XCTAssertEqual(TransactionIconLookup.resolvedDomain(for: "CHONI MARASOW", marker: "zelle"), "zellepay.com")
        XCTAssertEqual(TransactionIconLookup.merchantBrandHex(for: "CHONI MARASOW", marker: "zelle"), "#6d1ed4")
    }

    func testNilMarkerFallsBackToNameMatch() {
        // No marker: the name match is the fallback, exactly as
        // before — Choni stays a monogram, a "ZELLE TO ..." row
        // still resolves.
        XCTAssertNil(TransactionIconLookup.p2pMethod(for: "CHONI MARASOW", marker: nil))
        XCTAssertFalse(TransactionIconLookup.isP2P(merchant: "CHONI MARASOW", marker: nil))
        XCTAssertNil(TransactionIconLookup.iconURL(for: "CHONI MARASOW", marker: nil))
        XCTAssertNil(TransactionIconLookup.merchantBrandHex(for: "CHONI MARASOW", marker: nil))
        XCTAssertEqual(
            TransactionIconLookup.iconURL(for: "ZELLE TO ALICE", marker: nil)?.absoluteString,
            "https://www.google.com/s2/favicons?sz=128&domain=zellepay.com"
        )
    }

    func testMarkerWinsOverNameMatch() {
        // The marker is authoritative: a row whose name says Zelle
        // but whose marker says Venmo wears the Venmo logo.
        XCTAssertEqual(
            TransactionIconLookup.iconURL(for: "ZELLE TO ALICE", marker: "venmo")?.absoluteString,
            "https://www.google.com/s2/favicons?sz=128&domain=venmo.com"
        )
        XCTAssertEqual(TransactionIconLookup.p2pMethod(for: "ZELLE TO ALICE", marker: "venmo"), "venmo")
    }

    func testUnknownMarkerFallsBackToNameMatch() {
        // A marker the server never stores is ignored — the name
        // match decides, and a clean name stays non-P2P.
        XCTAssertEqual(
            TransactionIconLookup.iconURL(for: "ZELLE TO ALICE", marker: "bogus")?.absoluteString,
            "https://www.google.com/s2/favicons?sz=128&domain=zellepay.com"
        )
        XCTAssertFalse(TransactionIconLookup.isP2P(merchant: "CHONI MARASOW", marker: "bogus"))
        XCTAssertNil(TransactionIconLookup.p2pMethod(for: "CHONI MARASOW", marker: "bogus"))
    }

    func testCashAppMarkerSlug() {
        // The server stores one slug, 'cash_app'; the name match
        // spells it two ways. Both resolve to the same favicon,
        // and the name match normalizes to the slug.
        XCTAssertEqual(
            TransactionIconLookup.iconURL(for: "CHAI FRIEDMAN", marker: "cash_app")?.absoluteString,
            "https://www.google.com/s2/favicons?sz=128&domain=cash.app"
        )
        XCTAssertEqual(TransactionIconLookup.p2pMethod(for: "CASH APP*CHAI", marker: nil), "cash_app")
        XCTAssertEqual(TransactionIconLookup.p2pMethod(for: "CASHAPP", marker: nil), "cash_app")
        XCTAssertEqual(TransactionIconLookup.merchantBrandHex(for: "CHAI FRIEDMAN", marker: "cash_app"), "#00d632")
    }

    func testRemovedDomainSuppressesMarkerIcon() {
        // Build 99: removing the Zelle icon suppresses the marker
        // icon too — the monogram comes back instead.
        XCTAssertNotNil(TransactionIconLookup.iconURL(for: "CHONI MARASOW", marker: "zelle"))
        TransactionIconLookup.recordRemovedIconDomain("zellepay.com")
        XCTAssertNil(TransactionIconLookup.iconURL(for: "CHONI MARASOW", marker: "zelle"))
        TransactionIconLookup.clearRemovedIconDomain("zellepay.com")
        XCTAssertNotNil(TransactionIconLookup.iconURL(for: "CHONI MARASOW", marker: "zelle"))
    }

    func testTransactionDecodesP2PMethod() {
        // The fetches select `*`, so `p2p_method` arrives with the
        // row; the model must decode it — and rows fetched before
        // the column existed (key absent) must still decode as nil.
        let withMarker = """
        {"id":"2289a594-22fb-4c34-b550-8aae87ca1a5d","household_id":"647d1f23-606f-43af-92e5-1de2f1f34377","date":"2026-11-21","merchant":"CHONI MARASOW","amount_cents":1608,"card_suffix":"0000","source":"plaid","state":"verified","kind":"charge","fund_allocation_cents":0,"excluded":false,"exclude_reason":"","late":false,"dedupe_hash":"x","created_at":"2026-11-21T00:00:00Z","p2p_method":"zelle"}
        """.data(using: .utf8)!
        let decoded = try! JSONDecoder().decode(Transaction.self, from: withMarker)
        XCTAssertEqual(decoded.p2pMethod, "zelle")
        let withoutMarker = """
        {"id":"2289a594-22fb-4c34-b550-8aae87ca1a5d","household_id":"647d1f23-606f-43af-92e5-1de2f1f34377","date":"2026-11-21","merchant":"CHONI MARASOW","amount_cents":1608,"card_suffix":"0000","source":"plaid","state":"verified","kind":"charge","fund_allocation_cents":0,"excluded":false,"exclude_reason":"","late":false,"dedupe_hash":"x","created_at":"2026-11-21T00:00:00Z"}
        """.data(using: .utf8)!
        let legacy = try! JSONDecoder().decode(Transaction.self, from: withoutMarker)
        XCTAssertNil(legacy.p2pMethod)
    }

    // MARK: - Plaid logo (owner, Dec 1, 2026 — most merchants
    // have no icon because only big brands are on the curated
    // list; Plaid sends a logo with many transactions and the
    // sync used to throw it away)

    private var plaidLogo: URL { URL(string: "https://plaid-merchant-logos.plaid.com/abc123.png")! }

    func testPlaidLogoResolvesForUnmappedMerchant() {
        // THE Timepiece has no curated domain — with a Plaid logo
        // it resolves to that logo; without one it stays a
        // monogram, exactly as before.
        XCTAssertEqual(
            TransactionIconLookup.iconURL(for: "THE Timepiece", marker: nil, logoURL: plaidLogo)?.absoluteString,
            "https://plaid-merchant-logos.plaid.com/abc123.png"
        )
        XCTAssertNil(TransactionIconLookup.iconURL(for: "THE Timepiece", marker: nil, logoURL: nil))
    }

    func testPlaidLogoBeforeCuratedFavicon() {
        // A mapped merchant with a Plaid logo wears the Plaid
        // logo, not the Google favicon for its curated domain.
        XCTAssertEqual(
            TransactionIconLookup.iconURL(for: "Amazon", marker: nil, logoURL: plaidLogo)?.absoluteString,
            "https://plaid-merchant-logos.plaid.com/abc123.png"
        )
        // Without a logo the curated favicon is unchanged.
        XCTAssertEqual(
            TransactionIconLookup.iconURL(for: "Amazon", marker: nil, logoURL: nil)?.absoluteString,
            "https://www.google.com/s2/favicons?sz=128&domain=amazon.com"
        )
    }

    func testMarkerWinsOverPlaidLogo() {
        // The P2P marker is first: a Zelle row with a Plaid logo
        // still wears the Zelle brand favicon.
        XCTAssertEqual(
            TransactionIconLookup.iconURL(for: "CHONI MARASOW", marker: "zelle", logoURL: plaidLogo)?.absoluteString,
            "https://www.google.com/s2/favicons?sz=128&domain=zellepay.com"
        )
    }

    func testRemovedDomainSuppressesPlaidLogo() {
        // A removed icon stays a monogram — the Plaid logo must
        // not resurrect a logo the owner took away.
        XCTAssertNotNil(TransactionIconLookup.iconURL(for: "Amazon", marker: nil, logoURL: plaidLogo))
        TransactionIconLookup.recordRemovedIconDomain("amazon.com")
        XCTAssertNil(TransactionIconLookup.iconURL(for: "Amazon", marker: nil, logoURL: plaidLogo))
        TransactionIconLookup.clearRemovedIconDomain("amazon.com")
        XCTAssertNotNil(TransactionIconLookup.iconURL(for: "Amazon", marker: nil, logoURL: plaidLogo))
    }

    func testCustomIconWinsOverPlaidLogo() {
        // A user-set custom icon wins over the Plaid logo: the
        // lookup falls through to the existing path, which
        // resolves the custom slug (the Storage layer serves the
        // uploaded bytes for it).
        XCTAssertTrue(TransactionIconLookup.recordCustomIconDomain("belluno-cafe", forMerchant: "BELLUNO CAFE"))
        XCTAssertEqual(
            TransactionIconLookup.iconURL(for: "BELLUNO CAFE", marker: nil, logoURL: plaidLogo)?.absoluteString,
            "https://www.google.com/s2/favicons?sz=128&domain=belluno-cafe"
        )
    }

    func testNeedsIconSkipsMerchantWithPlaidLogo() {
        // A merchant whose Plaid logo resolves is not a merchant
        // missing an icon — it never lands on the Merchants
        // Without an Icon list. Without a logo it is recorded,
        // exactly as before.
        TransactionIconLookup.recordNeedsIcon("BELLUNO CAFE", marker: nil, logoURL: plaidLogo)
        XCTAssertFalse(TransactionIconLookup.needsIconMerchants().contains("BELLUNO CAFE"))
        TransactionIconLookup.recordNeedsIcon("BELLUNO CAFE", marker: nil, logoURL: nil)
        XCTAssertTrue(TransactionIconLookup.needsIconMerchants().contains("BELLUNO CAFE"))
    }

    func testTransactionDecodesLogoURL() {
        // The fetches select `*`, so `logo_url` arrives with the
        // row; the model must decode it — and rows fetched before
        // the column existed (key absent) must still decode as
        // nil. Only https links count as a usable logo URL.
        let withLogo = """
        {"id":"2289a594-22fb-4c34-b550-8aae87ca1a5d","household_id":"647d1f23-606f-43af-92e5-1de2f1f34377","date":"2026-11-21","merchant":"BELLUNO CAFE","amount_cents":1608,"card_suffix":"0000","source":"plaid","state":"verified","kind":"charge","fund_allocation_cents":0,"excluded":false,"exclude_reason":"","late":false,"dedupe_hash":"x","created_at":"2026-11-21T00:00:00Z","logo_url":"https://plaid-merchant-logos.plaid.com/abc123.png"}
        """.data(using: .utf8)!
        let decoded = try! JSONDecoder().decode(Transaction.self, from: withLogo)
        XCTAssertEqual(decoded.logoUrl, "https://plaid-merchant-logos.plaid.com/abc123.png")
        XCTAssertEqual(decoded.plaidLogoURL?.absoluteString, "https://plaid-merchant-logos.plaid.com/abc123.png")
        let withoutLogo = """
        {"id":"2289a594-22fb-4c34-b550-8aae87ca1a5d","household_id":"647d1f23-606f-43af-92e5-1de2f1f34377","date":"2026-11-21","merchant":"BELLUNO CAFE","amount_cents":1608,"card_suffix":"0000","source":"plaid","state":"verified","kind":"charge","fund_allocation_cents":0,"excluded":false,"exclude_reason":"","late":false,"dedupe_hash":"x","created_at":"2026-11-21T00:00:00Z"}
        """.data(using: .utf8)!
        let legacy = try! JSONDecoder().decode(Transaction.self, from: withoutLogo)
        XCTAssertNil(legacy.logoUrl)
        XCTAssertNil(legacy.plaidLogoURL)
        let nonHttps = """
        {"id":"2289a594-22fb-4c34-b550-8aae87ca1a5d","household_id":"647d1f23-606f-43af-92e5-1de2f1f34377","date":"2026-11-21","merchant":"BELLUNO CAFE","amount_cents":1608,"card_suffix":"0000","source":"plaid","state":"verified","kind":"charge","fund_allocation_cents":0,"excluded":false,"exclude_reason":"","late":false,"dedupe_hash":"x","created_at":"2026-11-21T00:00:00Z","logo_url":"http://example.com/logo.png"}
        """.data(using: .utf8)!
        let plain = try! JSONDecoder().decode(Transaction.self, from: nonHttps)
        XCTAssertEqual(plain.logoUrl, "http://example.com/logo.png")
        XCTAssertNil(plain.plaidLogoURL)
    }

    // MARK: - Icon lag (owner, Dec 6, 2026 — the MacKenzie-Childs
    // logo took minutes to appear in the list: the display name
    // "MACKENZIE" had no curated entry, the server-curated
    // "mackenzie childs" does not match the single word, the
    // rule was created after the list loaded so the list's rule
    // snapshot was stale, and nothing re-rendered the rows when
    // the snapshot changed — the icon only appeared after a
    // reload or an unrelated lookup bump. The fix: a curated
    // entry so the name resolves synchronously, and a refresh
    // bump whenever the rule set changes.)

    /// The live MC KENZIE rule (household 647d1f23): exact,
    /// display MACKENZIE, icon mackenzie-childs.com, unscoped.
    private func mcKenzieRule() -> MerchantRule {
        let json = """
        {"id":"3e96dad1-373d-4ca2-a1e6-f375ef667b08","household_id":"647d1f23-606f-43af-92e5-1de2f1f34377","pattern_text":"MC KENZIE","match_type":"exact","display_name":"MACKENZIE","icon_domain":"mackenzie-childs.com","source_merchant":"MC KENZIE"}
        """.data(using: .utf8)!
        return try! JSONDecoder().decode(MerchantRule.self, from: json)
    }

    func testMacKenzieResolvesFromCuratedMap() {
        // The display name the list passes ("MACKENZIE") now
        // resolves synchronously — no rule and no internet
        // lookup needed, so the row renders the logo as soon
        // as the favicon loads.
        XCTAssertEqual(TransactionIconLookup.merchantDomain(for: "MACKENZIE"), "mackenzie-childs.com")
        XCTAssertEqual(TransactionIconLookup.resolvedDomain(for: "MACKENZIE"), "mackenzie-childs.com")
        XCTAssertEqual(
            TransactionIconLookup.iconURL(for: "MACKENZIE")?.absoluteString,
            "https://www.google.com/s2/favicons?sz=128&domain=mackenzie-childs.com"
        )
    }

    func testRossStoresResolvesAutomatically() {
        // Owner, Dec 20, 2026: ROSS STORES gets the
        // rossstores.com icon automatically — the bare display
        // name and the full bank name alike, no rule, no
        // Choose/Upload. Word-boundary matching keeps the
        // person FRAIDA GROSSMAN icon-less: "ross" inside
        // "GROSSMAN" is letters, not a word.
        XCTAssertEqual(TransactionIconLookup.merchantDomain(for: "ROSS"), "rossstores.com")
        XCTAssertEqual(TransactionIconLookup.merchantDomain(for: "ROSS STORES"), "rossstores.com")
        XCTAssertEqual(TransactionIconLookup.merchantDomain(for: "ROSS STORES #1042"), "rossstores.com")
        XCTAssertNil(TransactionIconLookup.merchantDomain(for: "FRAIDA GROSSMAN"))
    }

    func testJustTiresResolvesAutomatically() {
        // Owner, Dec 20, 2026: JUST TIRES gets the
        // justtires.com curated logo automatically — full bank
        // name and store-number variants alike. The multi-word
        // keyword means a plain "tires" word wears no brand.
        XCTAssertEqual(TransactionIconLookup.merchantDomain(for: "JUST TIRES"), "justtires.com")
        XCTAssertEqual(TransactionIconLookup.merchantDomain(for: "JUST TIRES #1234"), "justtires.com")
        XCTAssertNil(TransactionIconLookup.merchantDomain(for: "TIRES PLUS"))
    }

    func testRemovedAutoIconSuppressesUntilUserChooses() {
        // Owner, Dec 20, 2026: Remove Icon on an AUTO icon
        // (curated ROSS STORES) must stick — monogram fallback,
        // permanently, until the user chooses an icon again.
        // Per merchant, never domain-wide: AMAZON is untouched,
        // and a Plaid logo cannot resurrect the removed icon.
        defer {
            TransactionIconLookup.clearIconSuppressed(forMerchant: "ROSS STORES")
            TransactionIconLookup.clearPickedIconDomain(forMerchant: "ROSS STORES")
        }
        XCTAssertEqual(TransactionIconLookup.merchantDomain(for: "ROSS STORES"), "rossstores.com")
        TransactionIconLookup.recordIconSuppressed(forMerchant: "ROSS STORES")
        XCTAssertNil(TransactionIconLookup.merchantDomain(for: "ROSS STORES"))
        XCTAssertNil(TransactionIconLookup.resolvedDomain(for: "ROSS STORES"))
        XCTAssertNil(TransactionIconLookup.iconURL(for: "ROSS STORES"))
        XCTAssertNil(TransactionIconLookup.iconURL(
            for: "ROSS STORES", marker: nil,
            logoURL: URL(string: "https://example.com/ross.png")))
        // Store variants share the removal; other merchants
        // sharing nothing with it keep their icons.
        XCTAssertNil(TransactionIconLookup.merchantDomain(for: "ROSS STORES #1042"))
        XCTAssertEqual(TransactionIconLookup.merchantDomain(for: "AMAZON"), "amazon.com")
        // A P2P method's brand tile is not the auto merchant
        // icon — it still resolves (it leaves with the method).
        XCTAssertEqual(
            TransactionIconLookup.resolvedDomain(for: "ROSS STORES", marker: "zelle"),
            "zellepay.com")
        // Choosing an icon ends the removal.
        TransactionIconLookup.recordPickedIconDomain("rossstores.com", forMerchant: "ROSS STORES")
        XCTAssertEqual(TransactionIconLookup.merchantDomain(for: "ROSS STORES"), "rossstores.com")
    }

    func testFamousMerchantAuditBatchResolves() {
        // Owner, Dec 20, 2026 famous-merchant audit: a sample
        // across every added group resolves from the curated
        // map, and the longest keyword wins where a sub-brand
        // shares the parent's name.
        let expected: [(String, String)] = [
            ("MARSHALLS", "marshalls.com"),
            ("BURLINGTON", "burlington.com"),
            ("IKEA", "ikea.com"),
            ("SEPHORA", "sephora.com"),
            ("NIKE", "nike.com"),
            ("OLD NAVY", "oldnavy.com"),
            ("H&M", "hm.com"),
            ("HARBOR FREIGHT", "harborfreight.com"),
            ("LIDL", "lidl.com"),
            ("SAM'S CLUB", "samsclub.com"),
            ("POPEYES", "popeyes.com"),
            ("PANDA EXPRESS", "pandaexpress.com"),
            ("SHEETZ", "sheetz.com"),
            ("DOORDASH", "doordash.com"),
            ("AIRBNB", "airbnb.com"),
            ("SOUTHWEST AIRLINES", "southwest.com"),
            ("EBAY", "ebay.com"),
            ("PLANET FITNESS", "planetfitness.com"),
            // Longest keyword wins over the parent brand.
            ("NORDSTROM RACK", "nordstromrack.com"),
            ("UBER EATS", "ubereats.com"),
            ("SAKS OFF 5TH", "saksoff5th.com"),
            ("GOOGLE FI", "fi.google.com"),
        ]
        for (merchant, domain) in expected {
            XCTAssertEqual(
                TransactionIconLookup.merchantDomain(for: merchant), domain, merchant)
        }
    }

    func testRuleIconDomainResolvesForPostedRow() {
        // The posted row (display "MACKENZIE", card ••1005,
        // no Plaid logo) resolves through its rule: the rule's
        // display name matches the row's display name, so the
        // rule's icon domain wins.
        TransactionIconLookup.setRuleIconRules([mcKenzieRule()])
        defer { TransactionIconLookup.ruleIconRules = [] }
        XCTAssertEqual(
            TransactionIconLookup.ruleIconDomain(for: "MACKENZIE", cardSuffix: "1005"),
            "mackenzie-childs.com"
        )
        // End to end: the row's icon URL is the MacKenzie-Childs
        // favicon, with no Plaid logo and no marker.
        XCTAssertEqual(
            TransactionIconLookup.iconURL(for: "MACKENZIE", marker: nil, logoURL: nil, cardSuffix: "1005")?.absoluteString,
            "https://www.google.com/s2/favicons?sz=128&domain=mackenzie-childs.com"
        )
    }

    func testSetRuleIconRulesBumpsRefreshOnChange() async {
        // A changed rule set bumps the shared icon-refresh
        // observable, so list rows re-render with any newly
        // resolvable icon immediately. An identical set is a
        // no-op — no churn on every load.
        TransactionIconLookup.ruleIconRules = []
        // Flush any bump still queued from an earlier test.
        await MainActor.run { }
        let baseline = TransactionIconLookup.iconRefresh.version
        TransactionIconLookup.setRuleIconRules([mcKenzieRule()])
        await MainActor.run { }
        XCTAssertEqual(TransactionIconLookup.iconRefresh.version, baseline + 1)
        // Same rules again: no bump.
        TransactionIconLookup.setRuleIconRules([mcKenzieRule()])
        await MainActor.run { }
        XCTAssertEqual(TransactionIconLookup.iconRefresh.version, baseline + 1)
        TransactionIconLookup.ruleIconRules = []
    }

    // MARK: - Speed (Dec 15, 2026) — resolution memoization

    /// Resolution is memoized per merchant now; every
    /// icon-state mutation must clear the memo so the NEXT
    /// read sees the change (the Dec 6 icon-lag rule). Each
    /// step below reads first (warming the memo), mutates,
    /// and reads again.
    func testMemoizedResolutionSeesMutations() {
        XCTAssertEqual(TransactionIconLookup.merchantDomain(for: "Amazon"), "amazon.com")
        // Pick wins over the curated map, memo notwithstanding.
        TransactionIconLookup.recordPickedIconDomain("target.com", forMerchant: "Amazon")
        XCTAssertEqual(TransactionIconLookup.merchantDomain(for: "Amazon"), "target.com")
        TransactionIconLookup.clearPickedIconDomain(forMerchant: "Amazon")
        XCTAssertEqual(TransactionIconLookup.merchantDomain(for: "Amazon"), "amazon.com")
        // Removal suppresses, clearing restores.
        TransactionIconLookup.recordRemovedIconDomain("amazon.com")
        XCTAssertNil(TransactionIconLookup.merchantDomain(for: "Amazon"))
        XCTAssertNil(TransactionIconLookup.iconURL(for: "Amazon"))
        TransactionIconLookup.clearRemovedIconDomain("amazon.com")
        XCTAssertEqual(TransactionIconLookup.merchantDomain(for: "Amazon"), "amazon.com")
        // A custom slug resolves an unmapped merchant whose
        // nil was memoized.
        XCTAssertNil(TransactionIconLookup.merchantDomain(for: "NORIBAR"))
        XCTAssertTrue(TransactionIconLookup.recordCustomIconDomain("noribar", forMerchant: "NORIBAR"))
        XCTAssertEqual(TransactionIconLookup.merchantDomain(for: "NORIBAR"), "noribar")
    }

    func testMemoizedResolutionSeesRuleSetChange() {
        // Warm the memo with no rules installed, then install
        // a rule whose icon must win on the next read.
        TransactionIconLookup.ruleIconRules = []
        XCTAssertEqual(TransactionIconLookup.merchantDomain(for: "MACKENZIE"), "mackenzie-childs.com")
        TransactionIconLookup.setRuleIconRules([mcKenzieRule()])
        defer { TransactionIconLookup.ruleIconRules = [] }
        XCTAssertEqual(
            TransactionIconLookup.ruleIconDomain(for: "MACKENZIE", cardSuffix: "1005"),
            "mackenzie-childs.com"
        )
        XCTAssertEqual(TransactionIconLookup.merchantDomain(for: "MACKENZIE", cardSuffix: "1005"), "mackenzie-childs.com")
    }

    /// The catch-up check runs once per merchant per session
    /// now — but removing an icon clears the checked set, so
    /// the editor's Remove path still records the merchant.
    func testNeedsIconCheckedOnceUntilIconRemoved() {
        TransactionIconLookup.recordNeedsIcon("Amazon")
        XCTAssertFalse(TransactionIconLookup.needsIconMerchants().contains("Amazon"))
        TransactionIconLookup.recordRemovedIconDomain("amazon.com")
        TransactionIconLookup.recordNeedsIcon("Amazon")
        XCTAssertTrue(TransactionIconLookup.needsIconMerchants().contains("Amazon"))
        TransactionIconLookup.clearRemovedIconDomain("amazon.com")
    }

    /// Owner-removed icon stays removed (Dec 26, 2026): the
    /// internet lookup must not run for a suppressed merchant —
    /// no network call, no found domain resurrecting the icon.
    /// The client here has no session/transport stub, so any
    /// attempted invoke would be a real call; the guard returns
    /// before it and the merchant is not marked looked-up.
    func testSuppressedMerchantNeverLooksUp() async {
        let merchant = "KEREN SIMCHAS CHOSSON V'KALLAH"
        TransactionIconLookup.recordIconSuppressed(forMerchant: merchant)
        defer { TransactionIconLookup.clearIconSuppressed(forMerchant: merchant) }
        let result = await TransactionIconLookup.lookupDomain(
            for: merchant, client: SupabaseClient(store: InMemorySessionStore()))
        XCTAssertNil(result)
        XCTAssertFalse(
            TransactionIconLookup.lookedUpThisSession.contains(
                MerchantDisplayName.squash(merchant)))
    }

    func testBankLookupAndKnownIconsUnchanged() {
        XCTAssertEqual(TransactionIconLookup.bankDomain(for: "American Express"), "americanexpress.com")
        XCTAssertEqual(TransactionIconLookup.bankDomain(for: "Chase"), "chase.com")
        XCTAssertNil(TransactionIconLookup.bankDomain(for: "Local Credit Union"))
        XCTAssertEqual(TransactionIconLookup.bankBrandHex(for: "Chase"), "#117aca")
        XCTAssertTrue(TransactionIconLookup.isKnownIconDomain("amazon.com"))
        XCTAssertTrue(TransactionIconLookup.isKnownIconDomain("chase.com"))
        XCTAssertTrue(TransactionIconLookup.isKnownIconDomain("zellepay.com"))
        XCTAssertFalse(TransactionIconLookup.isKnownIconDomain("not-a-brand.example"))
        XCTAssertFalse(TransactionIconLookup.knownIcons.isEmpty)
        XCTAssertEqual(
            TransactionIconLookup.faviconURL(forDomain: "chase.com")?.absoluteString,
            "https://www.google.com/s2/favicons?sz=128&domain=chase.com"
        )
    }

    /// Hi-res site icons (owner, Jan 1, 2027 — KSCVK blurry):
    /// homepage icon links + manifest are found for the
    /// largest-icon upgrade; tiny favicons fail the gate.
    @MainActor
    func testHiResIconLinkParsingAndQualityGate() {
        let html = """
        <link rel="apple-touch-icon" sizes="180x180" href="/touch.png">
        <link rel="icon" type="image/png" sizes="32x32" href="/favicon-32.png">
        <link rel="manifest" href="/site.webmanifest">
        <meta property="og:image" content="https://kscvk.org/logo.png">
        """
        let base = URL(string: "https://kscvk.org/")!
        let urls = FaviconImageLoader.iconLinkURLs(inHTML: html, base: base).map(\.absoluteString)
        XCTAssertTrue(urls.contains("https://kscvk.org/touch.png"))
        XCTAssertTrue(urls.contains("https://kscvk.org/favicon-32.png"))
        XCTAssertTrue(urls.contains("https://kscvk.org/logo.png"))
        XCTAssertEqual(FaviconImageLoader.manifestURL(inHTML: html, base: base)?.absoluteString,
                       "https://kscvk.org/site.webmanifest")
        XCTAssertEqual(FaviconImageLoader.minimumIconPixels, 32)
    }
}
