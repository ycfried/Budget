import Combine
import Foundation
import OnBudgetKit

/// Merchant / bank icon lookup — the curated keyword → domain maps
/// from live.js (v66), carried over verbatim, plus the local
/// merchants from the owner's Nov 11, 2026 feedback (Royal Farms,
/// Seven Mile Market, Kosher Town — domains verified by web search,
/// see the merchant map below). Icons come from Google's favicon
/// service (`google.com/s2/favicons`, sz=128); an unmapped merchant,
/// or a failed load, falls back to a monogram tile — a soft neutral
/// tile when no brand colour is known (never a fake brand colour),
/// or the merchant's real brand colour when the map knows one —
/// and never Clearbit (dead since Nov 4, 2026).
public enum TransactionIconLookup {

    // MARK: - Bank logos (live.js:72-84)

    public static let bankDomains: [(keyword: String, domain: String)] = [
        ("american express", "americanexpress.com"),
        ("bank of america", "bankofamerica.com"),
        ("capital one", "capitalone.com"),
        ("chase", "chase.com"),
        ("citi", "citibank.com"),
        ("discover", "discover.com"),
        ("pnc", "pnc.com"),
        ("td", "td.com"),
        ("us bank", "usbank.com"),
        ("wells fargo", "wellsfargo.com"),
    ]

    public static let bankBrandColors: [(keyword: String, hex: String)] = [
        ("american express", "#2e77bc"),
        ("bank of america", "#e31837"),
        ("capital one", "#004977"),
        ("chase", "#117aca"),
        ("citi", "#003b70"),
        ("discover", "#f48120"),
        ("pnc", "#f58025"),
        ("td", "#00a651"),
        ("us bank", "#0c2074"),
        ("wells fargo", "#d71e28"),
    ]

    // MARK: - Merchant logos (live.js:106-124)

    public static let merchantDomains: [(keyword: String, domain: String)] = [
        ("trader joe", "traderjoes.com"),
        ("whole foods", "wholefoodsmarket.com"),
        ("home depot", "homedepot.com"),
        ("lowe", "lowes.com"),
        ("shoprite", "shoprite.com"),
        ("mcdonald", "mcdonalds.com"),
        ("starbucks", "starbucks.com"),
        ("chipotle", "chipotle.com"),
        ("amazon", "amazon.com"),
        ("walmart", "walmart.com"),
        ("target", "target.com"),
        ("costco", "costco.com"),
        ("apple", "apple.com"),
        ("cvs", "cvs.com"),
        ("walgreens", "walgreens.com"),
        ("exxon", "exxon.com"),
        ("shell", "shell.com"),
        ("uber", "uber.com"),
        ("lyft", "lyft.com"),
        ("netflix", "netflix.com"),
        ("spotify", "spotify.com"),
        // Added Nov 14, 2026 (owner: rows showed the bank logo
        // because these merchants were unmapped): PayPal
        // ("MARK PAYPAL" rows contain "paypal"), T-Mobile, Sunoco
        // and Tello. Sunoco / Tello have a domain but no verified
        // brand colour, so their monograms stay on the neutral
        // tile — same rule as the local merchants below.
        ("paypal", "paypal.com"),
        // P2P payment methods (owner, Nov 29, 2026): Zelle,
        // Venmo and Cash App appear in bank descriptions the
        // same way PayPal does — "ZELLE TO ...", "VENMO",
        // "CASH APP*..." — so they get their real brand logos
        // via the same Google favicon mechanism. PayPal (above)
        // is a P2P method too. The P2P detection
        // (`p2pMethods` / `isP2P` below) keys off these same
        // keywords, so the icon and the P2P filter can never
        // disagree about what counts as P2P — keep the two in
        // sync. "cashapp" covers descriptions written as one
        // word ("CASHAPP*..."); "cash app" covers the spaced
        // form ("CASH APP*...").
        ("zelle", "zellepay.com"),
        ("venmo", "venmo.com"),
        ("cash app", "cash.app"),
        ("cashapp", "cash.app"),
        ("t-mobile", "t-mobile.com"),
        ("sunoco", "sunoco.com"),
        ("tello", "tello.com"),
        // Local / regional merchants (owner feedback, Nov 11, 2026).
        // Domains verified by web search Nov 11, 2026 — do not
        // change them without re-verifying:
        // - Royal Farms: royalfarms.com (chain's own site and press
        //   releases; NOT royalfarmsstores.com).
        // - Seven Mile Market (Pikesville): sevenmilemarket.com
        //   (Wikipedia infobox + the store's own ads). "7 mile"
        //   covers bank descriptors written "7 MILE MARKET".
        // - Kosher Town: koshertown.com is Koshertown Supermarket,
        //   459 Albany Ave, Brooklyn, NY — the only "Kosher Town"
        //   with a verifiable website found. No Baltimore Kosher
        //   Town turned up; if the owner's store is a different
        //   local shop, remove this entry rather than guessing.
        ("royal farms", "royalfarms.com"),
        ("seven mile", "sevenmilemarket.com"),
        ("7 mile", "sevenmilemarket.com"),
        ("kosher town", "koshertown.com"),
        ("koshertown", "koshertown.com"),
        // Build 52 (owner, Nov 20, 2026 — the five missing
        // merchants): TJ Maxx, Homegoods, Carters, Erie Insurance
        // and Nordstrom showed the bank logo because they were
        // never in the map. Domains verified live via Google s2
        // favicons Nov 20, 2026 (all 200, real brand favicons).
        // "tjmaxx" covers descriptors written "TJMAXX" (no
        // space); "carter" covers "CARTERS" / "CARTER'S";
        // "erie" is the insurer — erie.com is a different
        // company, so the curated entry is the only mapping
        // (build 57 removed the auto-guess — there is no
        // guessed domain for it to win over any more).
        ("tj maxx", "tjmaxx.com"),
        ("tjmaxx", "tjmaxx.com"),
        ("homegoods", "homegoods.com"),
        // MacKenzie-Childs (owner, Dec 6, 2026 — the icon
        // lagged minutes in the list: the display name
        // "MACKENZIE" has no curated entry, the server-curated
        // "mackenzie childs" does not match the single word,
        // and the rule / internet-lookup path is async. A
        // curated entry makes the display name resolve
        // synchronously, so the row renders the logo as soon
        // as the favicon loads instead of waiting on a lookup.
        ("mackenzie", "mackenzie-childs.com"),
        ("carter", "carters.com"),
        ("erie", "erieinsurance.com"),
        ("nordstrom", "nordstrom.com"),
        // Build 52 — broad expansion (owner, Nov 20, 2026: "make
        // an extensive list of everything we can imagine"). Major
        // national brands, grouped by category. Domains are the
        // brands' well-known sites; no brand colours are added
        // here (not verified) — their monograms stay on the
        // neutral tile when a favicon fails. If a domain turns
        // out wrong, the catch-up loop below is the correction
        // path — fix the entry in the curated map (build 57
        // removed the auto-guess; there is no guessing any
        // more, so a wrong entry is fixed, not re-guessed).
        // Grocery.
        ("kroger", "kroger.com"),
        ("safeway", "safeway.com"),
        ("publix", "publix.com"),
        ("aldi", "aldi.us"),
        ("wegmans", "wegmans.com"),
        ("food lion", "foodlion.com"),
        ("harris teeter", "harristeeter.com"),
        ("meijer", "meijer.com"),
        ("heb", "heb.com"),
        ("sprouts", "sprouts.com"),
        ("winco", "wincofoods.com"),
        ("giant food", "giantfoodstores.com"),
        ("stop & shop", "stopandshop.com"),
        ("stop and shop", "stopandshop.com"),
        // Retail.
        ("best buy", "bestbuy.com"),
        ("kohls", "kohls.com"),
        ("jcpenney", "jcpenney.com"),
        ("macys", "macys.com"),
        ("dicks", "dickssportinggoods.com"),
        ("dollar tree", "dollartree.com"),
        ("dollar general", "dollargeneral.com"),
        ("family dollar", "familydollar.com"),
        ("five below", "fivebelow.com"),
        ("hobby lobby", "hobbylobby.com"),
        ("michaels", "michaels.com"),
        ("joann", "joann.com"),
        ("petsmart", "petsmart.com"),
        ("petco", "petco.com"),
        ("barnes", "barnesandnoble.com"),
        ("gamestop", "gamestop.com"),
        ("office depot", "officedepot.com"),
        ("staples", "staples.com"),
        // Gas.
        ("bp", "bp.com"),
        ("chevron", "chevron.com"),
        ("mobil", "mobil.com"),
        ("speedway", "speedway.com"),
        ("wawa", "wawa.com"),
        ("7-eleven", "7-eleven.com"),
        ("7eleven", "7-eleven.com"),
        ("circle k", "circlek.com"),
        ("marathon", "marathon.com"),
        ("citgo", "citgo.com"),
        ("gulf", "gulf.com"),
        // Restaurants / fast food.
        ("chick-fil-a", "chick-fil-a.com"),
        ("wendy", "wendys.com"),
        ("burger king", "burgerking.com"),
        ("taco bell", "tacobell.com"),
        ("kfc", "kfc.com"),
        ("panera", "panerabread.com"),
        ("dunkin", "dunkindonuts.com"),
        ("subway", "subway.com"),
        ("pizza hut", "pizzahut.com"),
        ("dominos", "dominos.com"),
        ("papa johns", "papajohns.com"),
        ("olive garden", "olivegarden.com"),
        ("applebee", "applebees.com"),
        ("outback", "outback.com"),
        ("red lobster", "redlobster.com"),
        ("cracker barrel", "crackerbarrel.com"),
        ("ihop", "ihop.com"),
        ("denny", "dennys.com"),
        ("sonic", "sonicdrivein.com"),
        ("five guys", "fiveguys.com"),
        ("shake shack", "shakeshack.com"),
        ("jersey mike", "jerseymikes.com"),
        ("firehouse", "firehousesubs.com"),
        // Pharmacy.
        ("rite aid", "riteaid.com"),
        // Streaming / subscriptions.
        ("hulu", "hulu.com"),
        ("disney", "disneyplus.com"),
        ("youtube", "youtube.com"),
        ("audible", "audible.com"),
        ("peloton", "onepeloton.com"),
        // Shipping.
        ("usps", "usps.com"),
        ("ups", "ups.com"),
        ("fedex", "fedex.com"),
        // Telecom / cable.
        ("verizon", "verizon.com"),
        ("at&t", "att.com"),
        ("xfinity", "xfinity.com"),
        ("comcast", "xfinity.com"),
        // Insurance.
        ("geico", "geico.com"),
        ("progressive", "progressive.com"),
        ("state farm", "statefarm.com"),
        ("allstate", "allstate.com"),
        ("nationwide", "nationwide.com"),
        ("liberty mutual", "libertymutual.com"),
        ("usaa", "usaa.com"),
        // Utilities.
        ("bge", "bge.com"),
        ("pepco", "pepco.com"),
        // Walkthrough demo merchants (owner, Dec 17, 2026):
        // every demo row is a recognized name with a real
        // curated logo — no generic Fresh Market / Corner
        // Cafe monograms in the demo household.
        ("delta air", "delta.com"),
        ("chabad", "chabad.org"),
        // Charidy (owner, Dec 20, 2026): the charity-fundraising
        // platform behind "APLPAY CHARIDY JEWISLOS ANGELES" —
        // curated so the cleaned name resolves its real logo
        // synchronously instead of a monogram / internet lookup.
        ("charidy", "charidy.com"),
        ("united way", "unitedway.org"),
        ("adp", "adp.com"),
        ("greystar", "greystar.com"),
        // Famous-merchant audit (owner, Dec 20, 2026 — ROSS
        // STORES had no icon): national chains checked against
        // this map, missing ones added with their well-known
        // domains. Keywords match at word boundaries only
        // (MerchantKeywordMatch), so bare "ross" gives ROSS /
        // ROSS STORES the rossstores.com icon automatically and
        // can never match inside "GROSSMAN". Generic words are
        // kept multi-word ("academy sports", "weis markets",
        // "enterprise rent") so a person or a plain word does
        // not wear a brand. No brand colours here (not
        // verified) — monograms stay neutral if a favicon
        // fails, same rule as the build-52 expansion above.
        // Off-price / department / retail.
        ("ross", "rossstores.com"),
        ("marshalls", "marshalls.com"),
        ("burlington", "burlington.com"),
        ("dillard", "dillards.com"),
        ("belk", "belk.com"),
        ("saks off", "saksoff5th.com"),
        ("saks", "saksfifthavenue.com"),
        ("neiman marcus", "neimanmarcus.com"),
        ("bloomingdale", "bloomingdales.com"),
        ("nordstrom rack", "nordstromrack.com"),
        ("ikea", "ikea.com"),
        ("wayfair", "wayfair.com"),
        ("chewy", "chewy.com"),
        ("sephora", "sephora.com"),
        ("ulta", "ulta.com"),
        ("bath & body", "bathandbodyworks.com"),
        ("bathandbodyworks", "bathandbodyworks.com"),
        ("victoria's secret", "victoriassecret.com"),
        ("victoriassecret", "victoriassecret.com"),
        ("nike", "nike.com"),
        ("adidas", "adidas.com"),
        ("foot locker", "footlocker.com"),
        ("academy sports", "academy.com"),
        ("bass pro", "basspro.com"),
        ("cabela", "cabelas.com"),
        ("rei", "rei.com"),
        ("lululemon", "lululemon.com"),
        ("gap", "gap.com"),
        ("old navy", "oldnavy.com"),
        ("banana republic", "bananarepublic.com"),
        ("athleta", "athleta.com"),
        ("zara", "zara.com"),
        ("h&m", "hm.com"),
        ("uniqlo", "uniqlo.com"),
        ("abercrombie", "abercrombie.com"),
        ("hollister", "hollisterco.com"),
        ("american eagle", "ae.com"),
        ("forever 21", "forever21.com"),
        ("big lots", "biglots.com"),
        ("ollie's", "ollies.us"),
        ("ollies bargain", "ollies.us"),
        ("harbor freight", "harborfreight.com"),
        ("tractor supply", "tractorsupply.com"),
        ("menards", "menards.com"),
        ("ace hardware", "acehardware.com"),
        ("autozone", "autozone.com"),
        ("o'reilly", "oreillyauto.com"),
        ("oreilly", "oreillyauto.com"),
        ("advance auto", "advanceautoparts.com"),
        ("discount tire", "discounttire.com"),
        // Just Tires (owner, Dec 20, 2026): automatic curated
        // logo — multi-word keyword, word-boundary matched, so
        // a plain "tires" word never wears the brand.
        ("just tires", "justtires.com"),
        ("jiffy lube", "jiffylube.com"),
        ("valvoline", "valvoline.com"),
        ("firestone", "firestonecompleteautocare.com"),
        ("childrens place", "childrensplace.com"),
        ("children's place", "childrensplace.com"),
        ("pottery barn", "potterybarn.com"),
        ("crate & barrel", "crateandbarrel.com"),
        ("crate and barrel", "crateandbarrel.com"),
        ("west elm", "westelm.com"),
        ("williams sonoma", "williams-sonoma.com"),
        ("ashley furniture", "ashleyfurniture.com"),
        ("ashley homestore", "ashleyfurniture.com"),
        ("mattress firm", "mattressfirm.com"),
        // Grocery / warehouse.
        ("lidl", "lidl.com"),
        ("albertsons", "albertsons.com"),
        ("vons", "vons.com"),
        ("ralphs", "ralphs.com"),
        ("giant eagle", "gianteagle.com"),
        ("hy-vee", "hy-vee.com"),
        ("hy vee", "hy-vee.com"),
        ("hannaford", "hannaford.com"),
        ("market basket", "shopmarketbasket.com"),
        ("weis markets", "weismarkets.com"),
        ("grocery outlet", "groceryoutlet.com"),
        ("fresh market", "thefreshmarket.com"),
        ("sam's club", "samsclub.com"),
        ("sams club", "samsclub.com"),
        ("bj's", "bjs.com"),
        ("bjs wholesale", "bjs.com"),
        ("winn-dixie", "winndixie.com"),
        ("winn dixie", "winndixie.com"),
        ("smart & final", "smartandfinal.com"),
        ("jewel-osco", "jewelosco.com"),
        ("jewel osco", "jewelosco.com"),
        ("king soopers", "kingsoopers.com"),
        ("fry's food", "frysfood.com"),
        ("h-e-b", "heb.com"),
        // Restaurants.
        ("popeyes", "popeyes.com"),
        ("arby", "arbys.com"),
        ("hardee", "hardees.com"),
        ("carl's jr", "carlsjr.com"),
        ("carls jr", "carlsjr.com"),
        ("jack in the box", "jackinthebox.com"),
        ("whataburger", "whataburger.com"),
        ("in-n-out", "in-n-out.com"),
        ("raising cane", "raisingcanes.com"),
        ("wingstop", "wingstop.com"),
        ("buffalo wild wings", "buffalowildwings.com"),
        ("little caesar", "littlecaesars.com"),
        ("qdoba", "qdoba.com"),
        ("panda express", "pandaexpress.com"),
        ("pf chang", "pfchangs.com"),
        ("jimmy john", "jimmyjohns.com"),
        ("dutch bros", "dutchbros.com"),
        ("tim hortons", "timhortons.com"),
        ("krispy kreme", "krispykreme.com"),
        ("baskin robbins", "baskinrobbins.com"),
        ("dairy queen", "dairyqueen.com"),
        ("culver's", "culvers.com"),
        ("culvers", "culvers.com"),
        ("waffle house", "wafflehouse.com"),
        ("texas roadhouse", "texasroadhouse.com"),
        ("longhorn steakhouse", "longhornsteakhouse.com"),
        ("chili's", "chilis.com"),
        ("chilis", "chilis.com"),
        ("cheesecake factory", "thecheesecakefactory.com"),
        ("red robin", "redrobin.com"),
        ("golden corral", "goldencorral.com"),
        ("bob evans", "bobevans.com"),
        ("first watch", "firstwatch.com"),
        ("nothing bundt", "nothingbundtcakes.com"),
        ("crumbl", "crumblcookies.com"),
        ("sweetgreen", "sweetgreen.com"),
        ("cava", "cava.com"),
        ("noodles & company", "noodles.com"),
        ("noodles and company", "noodles.com"),
        ("mod pizza", "modpizza.com"),
        ("blaze pizza", "blazepizza.com"),
        ("marco's pizza", "marcos.com"),
        ("marcos pizza", "marcos.com"),
        ("hungry howie", "hungryhowies.com"),
        // Gas / convenience.
        ("sheetz", "sheetz.com"),
        ("quiktrip", "quiktrip.com"),
        ("racetrac", "racetrac.com"),
        ("casey's", "caseys.com"),
        ("caseys", "caseys.com"),
        ("buc-ee", "buc-ees.com"),
        ("pilot flying j", "pilotflyingj.com"),
        ("flying j", "pilotflyingj.com"),
        ("loves travel", "loves.com"),
        ("love's travel", "loves.com"),
        ("valero", "valero.com"),
        ("arco", "arco.com"),
        ("phillips 66", "phillips66.com"),
        ("conoco", "conoco.com"),
        ("texaco", "texaco.com"),
        ("kwik trip", "kwiktrip.com"),
        ("kum & go", "kumandgo.com"),
        ("maverik", "maverik.com"),
        ("murphy usa", "murphyusa.com"),
        // Delivery / travel / tech.
        ("doordash", "doordash.com"),
        ("grubhub", "grubhub.com"),
        ("instacart", "instacart.com"),
        ("uber eats", "ubereats.com"),
        ("airbnb", "airbnb.com"),
        ("booking.com", "booking.com"),
        ("expedia", "expedia.com"),
        ("hotels.com", "hotels.com"),
        ("southwest airlines", "southwest.com"),
        ("southwest air", "southwest.com"),
        ("united airlines", "united.com"),
        ("american airlines", "aa.com"),
        ("jetblue", "jetblue.com"),
        ("alaska airlines", "alaskaair.com"),
        ("frontier airlines", "flyfrontier.com"),
        ("spirit airlines", "spirit.com"),
        ("hertz", "hertz.com"),
        ("avis", "avis.com"),
        ("enterprise rent", "enterprise.com"),
        ("budget rent", "budget.com"),
        ("alamo rent", "alamo.com"),
        ("national car rental", "nationalcar.com"),
        ("ebay", "ebay.com"),
        ("etsy", "etsy.com"),
        ("google", "google.com"),
        ("microsoft", "microsoft.com"),
        ("paramount plus", "paramountplus.com"),
        ("paramount+", "paramountplus.com"),
        ("peacock", "peacocktv.com"),
        ("hbo", "max.com"),
        // Health / fitness / telecom.
        ("duane reade", "duanereade.com"),
        ("quest diagnostics", "questdiagnostics.com"),
        ("labcorp", "labcorp.com"),
        ("planet fitness", "planetfitness.com"),
        ("la fitness", "lafitness.com"),
        ("anytime fitness", "anytimefitness.com"),
        ("orangetheory", "orangetheoryfitness.com"),
        ("spectrum", "spectrum.com"),
        ("cox communications", "cox.com"),
        ("cricket wireless", "cricketwireless.com"),
        ("metro by t-mobile", "metrobyt-mobile.com"),
        ("metropcs", "metrobyt-mobile.com"),
        ("boost mobile", "boostmobile.com"),
        ("mint mobile", "mintmobile.com"),
        ("google fi", "fi.google.com"),
    ]

    public static let merchantBrandColors: [(keyword: String, hex: String)] = [
        ("amazon", "#ff9900"),
        ("walmart", "#0071dc"),
        ("target", "#cc0000"),
        ("costco", "#005daa"),
        ("starbucks", "#00704a"),
        ("chipotle", "#a81623"),
        ("mcdonald", "#da291c"),
        ("trader joe", "#d2232a"),
        ("whole foods", "#00674b"),
        ("home depot", "#f96302"),
        ("lowe", "#004990"),
        ("shoprite", "#d71920"),
        ("cvs", "#cc0000"),
        ("walgreens", "#e31837"),
        ("exxon", "#ed1c24"),
        ("shell", "#fbce07"),
        ("uber", "#000000"),
        ("lyft", "#ff00bf"),
        ("netflix", "#e50914"),
        ("spotify", "#1db954"),
        ("apple", "#000000"),
        ("paypal", "#003087"),
        // P2P payment methods (owner, Nov 29, 2026): the brand
        // colours for the monogram fallback, used only when the
        // favicon fails to load — the logo itself is the favicon.
        // Zelle purple, Venmo blue, Cash App green. (Zelle's
        // logo is the bundled real mark since Nov 30, 2026 — the
        // purple here is its tile colour, and the monogram colour
        // when the owner removed the icon.)
        ("zelle", "#6d1ed4"),
        ("venmo", "#008cff"),
        ("cash app", "#00d632"),
        ("cashapp", "#00d632"),
        ("t-mobile", "#e20074"),
        ("staples", "#cc0000"),
    ]

    // No brand colour is invented for the local merchants above
    // (Royal Farms, Seven Mile Market, Kosher Town): their hexes
    // were not verified, so they are deliberately absent here and
    // their monograms use the soft neutral tile below instead.

    /// Dark slate `#475569` — the monogram initial on the soft
    /// fallback tile. (Before Nov 11, 2026 this was the whole tile;
    /// the tile itself is now `fallbackTileHex`.)
    public static let fallbackBrandHex = "#475569"

    /// Soft neutral tile `#e2e8f0` (slate-200) for any merchant or
    /// bank with no known brand colour. Same size and corner radius
    /// as the logo tiles, so a list mixing real logos and monograms
    /// reads as one designed system — a deliberate placeholder,
    /// never a fake brand colour and never a flat grey box.
    public static let fallbackTileHex = "#e2e8f0"

    // MARK: - Resolution caches (speed, Dec 15, 2026)

    /// Icon resolution runs per row, per render — and every logo
    /// arrival re-renders the visible rows. The old shape paid,
    /// per row: two UserDefaults dictionary reads + casts
    /// (picked/custom), a UserDefaults array read + Set build
    /// (removed), a scan of every merchant rule re-squashing
    /// each rule's names, and `.map` allocations rebuilding the
    /// ~130-entry keyword maps before scanning them. Now:
    ///   - the owner-managed maps (picked / custom / removed /
    ///     confirmed / needs-icon) load from UserDefaults ONCE
    ///     into memory and write through on mutation;
    ///   - resolved domains / brand hexes / P2P methods / bank
    ///     lookups / overrides / favicon URLs memoize by name;
    ///   - the keyword maps are pre-mapped and pre-sorted
    ///     longest-first once, so a match stops at the first hit
    ///     (MerchantKeywordMatch.sortedByLengthDescending — the
    ///     same longest-wins / first-on-tie outcome);
    ///   - rule name squashes are precomputed when the rule set
    ///     is installed.
    /// Every mutation that can change a resolution (pick /
    /// custom / removed writes, a new rule set, a server-list
    /// change, a lookup landing) clears the memos, so a changed
    /// icon shows on the next render exactly as before — the
    /// Dec 6 icon-lag rule. The lock guards the memos because
    /// resolution is callable off the main actor (tests, the
    /// widget); the owner-managed maps themselves were already
    /// unsynchronized statics and stay main-actor in practice,
    /// but their cache slots ride the same lock.
    private static let cacheLock = NSLock()
    private static var rawDomainMemo: [String: String?] = [:]
    private static var brandHexMemo: [String: String?] = [:]
    private static var p2pMemo: [String: String?] = [:]
    private static var bankDomainMemo: [String: String?] = [:]
    private static var bankBrandHexMemo: [String: String?] = [:]
    private static var overrideMemo: [String: String?] = [:]
    private static var faviconURLMemo: [String: URL] = [:]
    /// Merchants already checked for the catch-up list this
    /// session (see `recordNeedsIcon`) — cleared with the memos.
    private static var needsIconChecked: Set<String> = []

    /// Drop every in-memory icon cache (owner-managed maps,
    /// needs-icon list, resolution memos) so the next read
    /// reloads from UserDefaults. For tests that clear the
    /// UserDefaults keys directly — production code mutates
    /// through the record/clear functions above, which keep
    /// the caches in step and never need this.
    public static func resetInMemoryIconCaches() {
        pickedIconDomainsCache = nil
        customIconDomainsCache = nil
        removedIconDomainsCache = nil
        iconSuppressedMerchantsCache = nil
        confirmedIconDomainsCache = nil
        needsIconCache = nil
        invalidateResolutionMemo()
    }

    private static func invalidateResolutionMemo() {
        cacheLock.lock()
        rawDomainMemo.removeAll()
        brandHexMemo.removeAll()
        p2pMemo.removeAll()
        overrideMemo.removeAll()
        needsIconChecked.removeAll()
        cacheLock.unlock()
    }

    /// Memo read/write under the lock. A nil result is cached
    /// too (an unmapped merchant stays unmapped until a
    /// mutation clears the memo) — `updateValue` stores the
    /// nil instead of removing the key. Oversized memos clear
    /// whole, like MerchantDisplayName's normalized cache.
    private static func memoValue(
        _ memo: inout [String: String?], key: String, compute: () -> String?
    ) -> String? {
        cacheLock.lock()
        if let hit = memo[key] {
            cacheLock.unlock()
            return hit
        }
        cacheLock.unlock()
        let value = compute()
        cacheLock.lock()
        if memo.count > 2000 { memo.removeAll() }
        memo.updateValue(value, forKey: key)
        cacheLock.unlock()
        return value
    }

    /// The keyword maps in match form, mapped + sorted ONCE.
    private static let bankDomainEntries = MerchantKeywordMatch.sortedByLengthDescending(
        bankDomains.map { (keyword: $0.keyword, value: $0.domain) })
    private static let bankBrandEntries = MerchantKeywordMatch.sortedByLengthDescending(
        bankBrandColors.map { (keyword: $0.keyword, value: $0.hex) })
    private static let merchantDomainEntries = MerchantKeywordMatch.sortedByLengthDescending(
        merchantDomains.map { (keyword: $0.keyword, value: $0.domain) })
    private static let merchantBrandEntries = MerchantKeywordMatch.sortedByLengthDescending(
        merchantBrandColors.map { (keyword: $0.keyword, value: $0.hex) })
    private static let p2pEntries = MerchantKeywordMatch.sortedByLengthDescending(
        p2pMethods.map { (keyword: $0.keyword, value: $0.keyword) })
    private static let overrideEntries = MerchantKeywordMatch.sortedByLengthDescending(
        merchantIconOverrides.map { (keyword: $0.keyword, value: $0.url) })
    /// The server-curated map in match form, rebuilt whenever
    /// the list is installed (see `serverCuratedDomains`).
    private static var serverCuratedEntries: [(keyword: String, value: String)] = []

    // MARK: - Lookups

    /// Build 53 (audit C2): word-boundary, longest-first matching
    /// (MerchantKeywordMatch) — a plain substring first-match made
    /// "apple" win over "applebee", "sonic" match "PANASONIC",
    /// "ups" match "CUPS". The same helper serves all four maps.
    public static func bankDomain(for institutionName: String?) -> String? {
        guard let name = institutionName?.lowercased(), !name.isEmpty else { return nil }
        return memoValue(&bankDomainMemo, key: name) {
            MerchantKeywordMatch.bestMatch(in: name, sortedByLengthDescending: bankDomainEntries)
        }
    }

    /// The brand colour hex for an institution name, or nil when
    /// the bank is unmapped or has no known brand colour — the
    /// caller then uses the soft neutral fallback tile.
    public static func bankBrandHex(for institutionName: String?) -> String? {
        guard let name = institutionName?.lowercased(), !name.isEmpty else { return nil }
        return memoValue(&bankBrandHexMemo, key: name) {
            MerchantKeywordMatch.bestMatch(in: name, sortedByLengthDescending: bankBrandEntries)
        }
    }

    /// The curated domain for a merchant, or nil when the merchant
    /// is unmapped. Build 99 (owner, Nov 26, 2026 — Merchant
    /// Rules, Known Icons): a domain the owner REMOVED (see
    /// `removedIconDomains`) returns nil here, so the merchant
    /// falls back to the monogram everywhere — the curated map
    /// itself is unchanged, this is a runtime exclusion on top of
    /// it. A custom icon key recorded by an Upload (see
    /// `customIconDomains`) is consulted when the curated map has
    /// no entry, so a merchant the owner gave an icon to resolves
    /// even without a curated domain.
    public static func merchantDomain(for merchant: String, cardSuffix: String? = nil) -> String? {
        // Owner-removed for THIS merchant (Dec 20, 2026): the
        // monogram, whatever the source — curated, server list,
        // internet lookup, rule, or pick. See
        // `recordIconSuppressed`.
        if isIconSuppressed(forMerchant: merchant) { return nil }
        guard let domain = rawMerchantDomain(for: merchant, cardSuffix: cardSuffix) else { return nil }
        return removedIconDomains().contains(domain) ? nil : domain
    }

    /// The map lookup without the removed-icon exclusion — the
    /// owner's PICKED icon first (see `pickedIconDomain`: a pick
    /// wins over the curated map, otherwise choosing could never
    /// change a merchant that already has a curated icon), then
    /// the rule's icon (see `ruleIconDomain`: saved with the
    /// rule, so it survives a rename), then the server-curated
    /// list, then the built-in curated keyword map, then a
    /// resolved internet lookup, then a custom icon key recorded
    /// by an Upload. `merchantDomain` above is the public entry
    /// point; `iconURL` uses this one so a removed domain can
    /// suppress even a curated override (HomeGoods).
    private static func rawMerchantDomain(for merchant: String, cardSuffix: String? = nil) -> String? {
        // Memoized per (merchant, card suffix) — the suffix
        // matters: a scoped rule's icon applies only to its
        // accounts. Cleared by every icon-state mutation.
        memoValue(&rawDomainMemo, key: merchant + "\u{1}" + (cardSuffix ?? "")) {
            // Readable name (owner, Dec 20, 2026 — APLPAY /
            // CASH APP*PERSON): icon lookup runs from the
            // CLEANED name as well as the stored one. The stored
            // spelling is tried first for picked / rule / curated
            // (a "CASH APP*MOTTI BROOK" bank name still resolves
            // the Cash App mark, a rule taught on the wrapper
            // still matches), then the cleaned spelling
            // ("CHARIDY JEWIS LOS ANGELES" resolves charidy.com
            // even though the stored row says APLPAY ...).
            let cleaned = MerchantNameCleaning.readable(merchant)
            if let picked = pickedIconDomain(for: merchant) ?? pickedIconDomain(for: cleaned) {
                return picked
            }
            if let rule = ruleIconDomain(for: merchant, cardSuffix: cardSuffix)
                ?? ruleIconDomain(for: cleaned, cardSuffix: cardSuffix) {
                return rule
            }
            if let domain = MerchantKeywordMatch.bestMatch(in: merchant, sortedByLengthDescending: serverCuratedEntries)
                ?? MerchantKeywordMatch.bestMatch(in: cleaned, sortedByLengthDescending: serverCuratedEntries) {
                return domain
            }
            if let domain = MerchantKeywordMatch.bestMatch(in: merchant, sortedByLengthDescending: merchantDomainEntries)
                ?? MerchantKeywordMatch.bestMatch(in: cleaned, sortedByLengthDescending: merchantDomainEntries) {
                return domain
            }
            let squashKey = MerchantDisplayName.squash(cleaned)
            if !squashKey.isEmpty, let domain = lookupFoundDomains[squashKey] {
                return domain
            }
            if let custom = customIconDomains()[customIconKey(for: merchant)] {
                return custom
            }
            return customIconDomains()[customIconKey(for: cleaned)]
        }
    }

    /// The brand colour hex for a merchant, or nil when the merchant
    /// is unmapped or has no known brand colour — the caller then
    /// uses the soft neutral fallback tile.
    public static func merchantBrandHex(for merchant: String) -> String? {
        memoValue(&brandHexMemo, key: merchant) {
            MerchantKeywordMatch.bestMatch(in: merchant, sortedByLengthDescending: merchantBrandEntries)
        }
    }

    // MARK: - P2P payment methods (owner, Nov 29, 2026)

    /// The P2P payment methods whose names appear in bank
    /// descriptions the same way ("ZELLE TO ...", "VENMO",
    /// "CASH APP*...", "PAYPAL ..."), each with the domain whose
    /// favicon is the brand mark. These keywords are ALSO in
    /// `merchantDomains` above, so the icon resolves through the
    /// normal path; this list is the single P2P definition the
    /// filter and the icon both key off. Keep the two in sync.
    /// Only methods that really show up in bank descriptions are
    /// here — no detector is invented for a method that does not
    /// appear that way.
    public static let p2pMethods: [(keyword: String, domain: String)] = [
        ("zelle", "zellepay.com"),
        ("paypal", "paypal.com"),
        ("venmo", "venmo.com"),
        ("cash app", "cash.app"),
        ("cashapp", "cash.app"),
    ]

    /// The P2P method for a merchant name ("zelle" / "paypal" /
    /// "venmo" / "cash app"), or nil when it is not a P2P payment.
    /// The method keyword at a word boundary in the merchant name
    /// (MerchantKeywordMatch) — the same match the icon map uses.
    public static func p2pMethod(for merchant: String) -> String? {
        memoValue(&p2pMemo, key: merchant) {
            MerchantKeywordMatch.bestMatch(in: merchant, sortedByLengthDescending: p2pEntries)
        }
    }

    /// True when this merchant is a P2P payment (Zelle, PayPal,
    /// Venmo, Cash App) — the payment-method tag, independent of
    /// the transaction's kind/classification. A P2P payment keeps
    /// its tag when reclassified (purchase / income / excluded),
    /// so the P2P filter and the icon both key off this, never
    /// off the kind.
    public static func isP2P(merchant: String) -> Bool {
        p2pMethod(for: merchant) != nil
    }

    // MARK: - Server-side P2P marker (owner, Nov 29, 2026 — "do it all")

    /// The server-stamped P2P methods (`transactions.p2p_method`,
    /// PR #111): the exact slugs the server stores at ingestion
    /// from the raw Plaid description, before the merchant name
    /// is cleaned. The name-match keywords above spell Cash App
    /// two ways ("cash app" / "cashapp"); the server stores one
    /// slug, 'cash_app'.
    public static let p2pMethodSlugs: [String] = ["zelle", "paypal", "venmo", "cash_app"]

    /// The favicon domain for a server marker slug.
    public static let p2pMethodDomains: [(method: String, domain: String)] = [
        ("zelle", "zellepay.com"),
        ("paypal", "paypal.com"),
        ("venmo", "venmo.com"),
        ("cash_app", "cash.app"),
    ]

    /// The monogram brand colour for a server marker slug (the
    /// same colours as the name-match map above).
    public static let p2pMethodBrandColors: [(method: String, hex: String)] = [
        ("zelle", "#6d1ed4"),
        ("paypal", "#003087"),
        ("venmo", "#008cff"),
        ("cash_app", "#00d632"),
    ]

    /// Normalize a raw `p2p_method` value to a known slug, or nil
    /// when it is absent, blank, or not a method the server
    /// stores. Case-insensitive — the server writes lowercase
    /// slugs, but a manually set value must not break the lookup.
    public static func normalizedP2PMethod(_ raw: String?) -> String? {
        guard let slug = raw?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines),
              !slug.isEmpty, p2pMethodSlugs.contains(slug) else { return nil }
        return slug
    }

    /// The P2P method for a row, canonical slug ('zelle' /
    /// 'paypal' / 'venmo' / 'cash_app'): the server marker wins
    /// when present — it was stamped from the raw bank
    /// description before the name was cleaned, so it catches
    /// clean-name rows ("CHONI MARASOW") the name match cannot
    /// see. A missing or unknown marker falls back to the name
    /// match, whose keyword is normalized to the same slug
    /// ("cash app" / "cashapp" → 'cash_app'). Nil when neither
    /// the marker nor the name says P2P.
    public static func p2pMethod(for merchant: String, marker: String?) -> String? {
        if let method = normalizedP2PMethod(marker) { return method }
        guard let keyword = p2pMethod(for: merchant) else { return nil }
        switch keyword {
        case "cash app", "cashapp": return "cash_app"
        default: return keyword
        }
    }

    /// True when this row is a P2P payment — the server marker
    /// first, the merchant-name match as fallback. The marker is
    /// the payment-method tag, independent of the transaction's
    /// kind/classification, exactly like the name match before it.
    public static func isP2P(merchant: String, marker: String?) -> Bool {
        p2pMethod(for: merchant, marker: marker) != nil
    }

    /// The icon URL for a row: the server marker's brand favicon
    /// first (a clean-name Zelle row still resolves here — the view
    /// renders the bundled real Zelle mark instead of fetching it,
    /// Nov 30, 2026), otherwise the merchant-name icon as before.
    /// An owner-removed domain suppresses the marker icon too,
    /// exactly like a removed curated domain (build 99).
    public static func iconURL(for merchant: String, marker: String?, cardSuffix: String? = nil) -> URL? {
        if let method = normalizedP2PMethod(marker),
           let domain = p2pMethodDomains.first(where: { $0.method == method })?.domain {
            guard !removedIconDomains().contains(domain) else { return nil }
            return faviconURL(forDomain: domain)
        }
        return iconURL(for: merchant, cardSuffix: cardSuffix)
    }

    /// The icon URL for a row that carries a Plaid logo
    /// (`transactions.logo_url`, stored at sync): the same order
    /// as `iconURL(for:marker:)` above, with the Plaid logo
    /// slotted in after the P2P marker and before the curated
    /// favicon —
    ///   1. the P2P marker's brand favicon (a clean-name Zelle
    ///      row still resolves here);
    ///   2. a user-removed icon stays a monogram — a Plaid logo
    ///      never resurrects an icon the owner removed (the
    ///      removal is recorded against the curated domain or
    ///      the custom slug; either way `rawMerchantDomain`
    ///      finds it);
    ///   3. a user-set custom icon wins — the existing path is
    ///      used so the Storage layer serves the uploaded bytes
    ///      (the custom slug resolves through `resolvedDomain`);
    ///      returning the Plaid URL here would let the disk
    ///      cache (keyed by that URL) shadow the upload. A
    ///      PICKED icon (Choose) wins here too (owner, Dec 1,
    ///      2026 — the picked icon is a user custom icon, and
    ///      the precedence puts user custom icons before the
    ///      Plaid logo);
    ///   4. the Plaid logo itself;
    ///   5. the curated domain favicon (or higher-resolution
    ///      override), then the monogram fallback when nothing
    ///      resolves.
    /// The bundled Zelle / Cash App marks are NOT decided here —
    /// the view checks `isBundledZelle` / `isBundledCashApp`
    /// before this, so a Zelle or Cash App row never reaches the
    /// Plaid logo even when Plaid also sent one.
    public static func iconURL(for merchant: String, marker: String?, logoURL: URL?, cardSuffix: String? = nil) -> URL? {
        if let method = normalizedP2PMethod(marker),
           let domain = p2pMethodDomains.first(where: { $0.method == method })?.domain {
            guard !removedIconDomains().contains(domain) else { return nil }
            return faviconURL(forDomain: domain)
        }
        // Owner-removed for this merchant (Dec 20, 2026): a
        // Plaid logo never resurrects a removed icon either.
        if isIconSuppressed(forMerchant: merchant) { return nil }
        // Perf (Dec 14, 2026 — tab-switch freeze): resolve the
        // raw domain ONCE and thread it through. The old shape
        // re-ran the whole resolution (picked/rule/server/
        // curated scans + UserDefaults reads) two to three
        // times per call, and every row render calls this.
        let raw = rawMerchantDomain(for: merchant, cardSuffix: cardSuffix)
        if let raw, removedIconDomains().contains(raw) {
            return nil
        }
        if customIconDomains()[customIconKey(for: merchant)] != nil
            || pickedIconDomain(for: merchant) != nil {
            return iconURL(merchant: merchant, rawDomain: raw)
        }
        if let logoURL { return logoURL }
        return iconURL(merchant: merchant, rawDomain: raw)
    }

    /// The curated domain for a row, marker first: the Storage
    /// key (`<domain>.png`) the logo layer uses. Mirrors iconURL
    /// above — a removed domain returns nil here too.
    public static func resolvedDomain(for merchant: String, marker: String?, cardSuffix: String? = nil) -> String? {
        if let method = normalizedP2PMethod(marker),
           let domain = p2pMethodDomains.first(where: { $0.method == method })?.domain {
            return removedIconDomains().contains(domain) ? nil : domain
        }
        return resolvedDomain(for: merchant, cardSuffix: cardSuffix)
    }

    /// The brand colour for a row, marker first (the monogram
    /// fallback when the favicon fails): a clean-name Zelle row
    /// keeps the Zelle purple tile instead of the neutral one.
    public static func merchantBrandHex(for merchant: String, marker: String?) -> String? {
        if let method = normalizedP2PMethod(marker),
           let hex = p2pMethodBrandColors.first(where: { $0.method == method })?.hex {
            return hex
        }
        return merchantBrandHex(for: merchant)
    }

    /// Google favicon URL for a domain (live.js uses
    /// `google.com/s2/favicons?sz=128&domain=…`).
    public static func faviconURL(forDomain domain: String) -> URL? {
        // Memoized: built per row render, and the loader keys
        // its caches by this URL — one stable instance per
        // domain (speed, Dec 15, 2026).
        cacheLock.lock()
        if let hit = faviconURLMemo[domain] {
            cacheLock.unlock()
            return hit
        }
        cacheLock.unlock()
        guard let url = URL(string: "https://www.google.com/s2/favicons?sz=128&domain=\(domain)") else {
            return nil
        }
        cacheLock.lock()
        if faviconURLMemo.count > 2000 { faviconURLMemo.removeAll() }
        faviconURLMemo[domain] = url
        cacheLock.unlock()
        return url
    }

    /// Curated higher-resolution logo sources (build 60, owner
    /// Nov 22, 2026). Google's favicon service caps at sz=128
    /// but serves each site's own favicon — HomeGoods' is only
    /// 48×48, so upscaling it to the ~40pt tile (80–120px at
    /// 2x/3x) blurs it, and no larger sz exists. A curated
    /// override points at a larger logo asset instead. Only
    /// entries verified here belong in this map — no guessing,
    /// no Clearbit (dead Nov 4, 2026).
    public static let merchantIconOverrides: [(keyword: String, url: String)] = [
        // HomeGoods: the site's own favicon is a 48×48 "HG"
        // tile (Google s2, verified Nov 22, 2026). Wikimedia
        // Commons hosts the real wordmark (280×94, public-domain
        // text logo, source www.homegoods.com) — wide enough to
        // render crisp at 3x in a 40pt tile. Verified Nov 22,
        // 2026 (fetched, 200, 280×94, the dark-red "HomeGoods"
        // wordmark with the roofline).
        ("homegoods", "https://upload.wikimedia.org/wikipedia/commons/8/88/Homegoods_logo.png"),
    ]

    /// The icon URL for a merchant: a curated higher-resolution
    /// override when one exists, otherwise the Google s2 favicon
    /// for the curated domain. Nil when the merchant is unmapped
    /// — the caller falls back to the monogram (build 57).
    /// Build 99 (owner, Nov 26, 2026 — Merchant Rules): a domain
    /// the owner REMOVED suppresses the icon entirely, even a
    /// curated override (HomeGoods has both a domain and an
    /// override URL) — the override check runs only after the
    /// removed-domain check.
    public static func iconURL(for merchant: String, cardSuffix: String? = nil) -> URL? {
        // Owner-removed for this merchant (Dec 20, 2026):
        // suppresses even a curated override URL.
        if isIconSuppressed(forMerchant: merchant) { return nil }
        let raw = rawMerchantDomain(for: merchant, cardSuffix: cardSuffix)
        if let raw, removedIconDomains().contains(raw) {
            return nil
        }
        return iconURL(merchant: merchant, rawDomain: raw)
    }

    /// The override-or-favicon tail of `iconURL`, given the
    /// already-resolved raw domain (perf, Dec 14, 2026): the
    /// old tail re-resolved the domain through
    /// `resolvedDomain` — a second full scan — even though the
    /// caller had just computed it for the removed check. A
    /// removed raw domain never reaches here (both callers
    /// return nil first), so the favicon domain is the raw
    /// domain itself, exactly what `resolvedDomain` returned.
    private static func iconURL(merchant: String, rawDomain: String?) -> URL? {
        let override = memoValue(&overrideMemo, key: merchant) {
            MerchantKeywordMatch.bestMatch(in: merchant, sortedByLengthDescending: overrideEntries)
        }
        if let override {
            return URL(string: override)
        }
        guard let rawDomain else { return nil }
        return faviconURL(forDomain: rawDomain)
    }

    /// The monogram initial for a merchant name.
    public static func initial(for merchant: String) -> String {
        merchant.trimmingCharacters(in: .whitespaces).first.map { String($0).uppercased() } ?? "?"
    }

    // MARK: - Resolved domain (build 57, owner Nov 22, 2026)

    /// The domain to fetch a favicon for: the CURATED map above,
    /// ONLY. The auto-guess (build 52 — name → .com) and the
    /// remembered guesses are REMOVED: a guessed domain can be the
    /// wrong company, or a blurry generic image — THE Timepiece
    /// wore a blurry clock from thetimepiece.com, and the owner
    /// ruled (Nov 22, 2026) that a transaction with no merchant
    /// or available logo should rely on the DEFAULT monogram
    /// rather than a made-up or improper icon. So an unmapped
    /// merchant resolves to nil and the caller falls back to the
    /// monogram (build 53, owner Nov 21, 2026 — the bank logo is
    /// NOT a fallback for merchant rows any more; only bank rows
    /// show the bank logo, see TransactionIconView). The curated
    /// map is the only source of merchant domains now; a merchant
    /// that needs a logo gets a curated entry in a later build
    /// (the catch-up list below is how it is found).
    public static func resolvedDomain(for merchant: String, cardSuffix: String? = nil) -> String? {
        merchantDomain(for: merchant, cardSuffix: cardSuffix)
    }

    /// One-time cleanup (build 57): remove the retired guessed-
    /// icon data left by builds 52–53 — the remembered guesses
    /// ("hb-merchant-guessed-domains") and the cleared-guess list
    /// ("hb-merchant-rejected-guesses"). Nothing reads them any
    /// more (resolvedDomain is curated-only now), so they are
    /// inert — but a device that remembered THE Timepiece's clock
    /// still carries it, and clearing it guarantees no stale
    /// guessed icon can ever resurface. Idempotent; safe to call
    /// on every launch (removing a missing key is a no-op).
    /// Called once from OnBudgetApp.init().
    public static func clearStaleGuessedIconData() {
        UserDefaults.standard.removeObject(forKey: "hb-merchant-guessed-domains")
        UserDefaults.standard.removeObject(forKey: "hb-merchant-rejected-guesses")
    }

    // MARK: - Server icon lists (owner, Dec 1, 2026 — merchant icons)

    /// A shared bump counter the icon views observe: when a
    /// lookup or a list refresh resolves a new icon, the rows
    /// re-render with it — the row shows the monogram until the
    /// lookup lands, never a delay, and the icon appears without
    /// a reload.
    public final class IconRefresh: ObservableObject {
        @Published public var version = 0
    }

    public static let iconRefresh = IconRefresh()

    private static func bumpIconRefresh() {
        Task { @MainActor in iconRefresh.version += 1 }
    }

    /// The household's merchant rules, for the rule-icon step:
    /// the icon is part of the rule, so it survives a rename
    /// (the row wears the display name; the old per-device pick,
    /// keyed by the bank name, stopped matching once the row
    /// wore the new name). The view models fill this from
    /// `merchant_rules` on load (the list load and the editor
    /// load both do); the resolver reads it synchronously.
    /// Owner, Dec 6, 2026 (icon lag): a rule created AFTER the
    /// list loaded left the list's snapshot stale, and nothing
    /// re-rendered the rows when the snapshot changed — the
    /// icon only appeared after a reload or an unrelated lookup
    /// bump. So a changed rule set bumps the shared
    /// icon-refresh observable: any row whose icon now resolves
    /// re-renders immediately, instead of waiting. An identical
    /// set is a no-op (no churn on every load).
    private static var ruleIconRulesStorage: [MerchantRule] = []
    /// Rule-name squashes precomputed at install (speed,
    /// Dec 15, 2026): `ruleIconDomain` used to re-squash every
    /// rule's display name + pattern for every row.
    private static var ruleIconIndex: [(rule: MerchantRule, displaySquash: String, patternSquash: String)] = []

    public static var ruleIconRules: [MerchantRule] {
        get { ruleIconRulesStorage }
        set {
            ruleIconRulesStorage = newValue
            ruleIconIndex = newValue.compactMap { rule in
                guard let domain = rule.iconDomain, !domain.isEmpty else { return nil }
                return (rule: rule,
                        displaySquash: MerchantDisplayName.squash(rule.displayName),
                        patternSquash: MerchantDisplayName.squash(rule.patternText))
            }
            invalidateResolutionMemo()
        }
    }

    public static func setRuleIconRules(_ rules: [MerchantRule]) {
        guard rules != ruleIconRules else { return }
        ruleIconRules = rules
        bumpIconRefresh()
    }

    /// The server-curated list (global), fetched once a day and
    /// cached on-device so the resolver works offline and before
    /// the first fetch of the session. Keywords match the
    /// hardcoded map's way (word-boundary, longest-first).
    private static let serverCuratedDomainsKey = "hb-server-curated-domains"
    private static let serverCuratedFetchedAtKey = "hb-server-curated-domains-fetched-at"
    private static let serverIconListsTTL: TimeInterval = 24 * 60 * 60

    private static var serverCuratedDomainsStorage: [(keyword: String, domain: String)] = []
    /// Server-curated domains as a set, for `isKnownIconDomain`.
    private static var serverCuratedDomainSet: Set<String> = []

    public static var serverCuratedDomains: [(keyword: String, domain: String)] {
        get { serverCuratedDomainsStorage }
        set {
            serverCuratedDomainsStorage = newValue
            serverCuratedEntries = MerchantKeywordMatch.sortedByLengthDescending(
                newValue.map { (keyword: $0.keyword, value: $0.domain) })
            serverCuratedDomainSet = Set(newValue.map(\.domain))
            invalidateResolutionMemo()
        }
    }

    /// The internet lookup's FOUND rows (global), same caching
    /// as the curated list. Keyed by the squashed merchant name.
    private static let lookupFoundDomainsKey = "hb-lookup-found-domains"
    private static let lookupFoundFetchedAtKey = "hb-lookup-found-domains-fetched-at"

    private static var lookupFoundDomainsStorage: [String: String] = [:]

    public static var lookupFoundDomains: [String: String] {
        get { lookupFoundDomainsStorage }
        set {
            lookupFoundDomainsStorage = newValue
            invalidateResolutionMemo()
        }
    }

    /// Merchants the lookup was already attempted for this
    /// session (found or not) — the server cache answers
    /// repeats, and this keeps the app from calling at all.
    public static var lookedUpThisSession: Set<String> = []

    /// Warm the in-memory server lists from the on-device cache
    /// (no network). Called once at launch, so the resolver has
    /// them before the first fetch completes.
    public static func warmServerIconLists() {
        if let data = UserDefaults.standard.data(forKey: serverCuratedDomainsKey),
           let rows = try? JSONDecoder().decode([CuratedMerchantDomain].self, from: data) {
            serverCuratedDomains = rows.map { (keyword: $0.keyword, domain: $0.domain) }
        }
        if let data = UserDefaults.standard.data(forKey: lookupFoundDomainsKey),
           let rows = try? JSONDecoder().decode([String: String].self, from: data) {
            lookupFoundDomains = rows
        }
    }

    /// Fetch the global server icon lists (curated + found
    /// lookups), once a day — a second call inside the day is a
    /// no-op. Best-effort: a failed fetch leaves the cached
    /// lists in place, never the resolver.
    public static func refreshServerIconLists(client: SupabaseClient) async {
        let now = Date().timeIntervalSince1970
        let curatedAt = UserDefaults.standard.double(forKey: serverCuratedFetchedAtKey)
        if serverCuratedDomains.isEmpty || now - curatedAt > serverIconListsTTL {
            if let rows = try? await client.postgrest.curatedMerchantDomains() {
                let fresh = rows.map { (keyword: $0.keyword, domain: $0.domain) }
                if fresh.map(\.keyword) != serverCuratedDomains.map(\.keyword)
                    || fresh.map(\.domain) != serverCuratedDomains.map(\.domain) {
                    serverCuratedDomains = fresh
                    bumpIconRefresh()
                }
                if let data = try? JSONEncoder().encode(rows) {
                    UserDefaults.standard.set(data, forKey: serverCuratedDomainsKey)
                }
                UserDefaults.standard.set(now, forKey: serverCuratedFetchedAtKey)
            }
        }
        let lookupAt = UserDefaults.standard.double(forKey: lookupFoundFetchedAtKey)
        if lookupFoundDomains.isEmpty || now - lookupAt > serverIconListsTTL {
            if let rows = try? await client.postgrest.foundMerchantDomainLookups() {
                var fresh: [String: String] = [:]
                for row in rows { fresh[row.merchantKey] = row.domain }
                if fresh != lookupFoundDomains {
                    lookupFoundDomains = fresh
                    bumpIconRefresh()
                }
                if let data = try? JSONEncoder().encode(lookupFoundDomains) {
                    UserDefaults.standard.set(data, forKey: lookupFoundDomainsKey)
                }
                UserDefaults.standard.set(now, forKey: lookupFoundFetchedAtKey)
            }
        }
    }

    /// The icon domain saved on the rule that governs this row
    /// (owner, Dec 1, 2026 — merchant icons). Matched by display
    /// name or pattern, inside the rule's scope — a scoped rule's
    /// icon applies only to rows on a picked account, and a nil
    /// suffix (the caller doesn't know the account) matches
    /// all-accounts rules only. An exact name match beats an
    /// Includes match; a scoped rule beats an unscoped one.
    /// Nil when no rule with an icon governs the row.
    public static func ruleIconDomain(for merchant: String, cardSuffix: String?) -> String? {
        let merchantSquash = MerchantDisplayName.squash(merchant)
        guard !merchantSquash.isEmpty else { return nil }
        var best: MerchantRule?
        var bestScore = 0
        // Precomputed squashes (see ruleIconIndex) — only rules
        // carrying an icon are indexed, the same set the old
        // guard kept.
        for entry in ruleIconIndex {
            let rule = entry.rule
            if let scope = rule.scopeSuffixes {
                guard let suffix = cardSuffix, scope.contains(suffix) else { continue }
            }
            var score = 0
            if entry.displaySquash == merchantSquash { score += 4 }
            if entry.patternSquash == merchantSquash { score += 4 }
            if rule.matchType == "includes" {
                let words = entry.patternSquash
                if !words.isEmpty, merchantSquash.contains(words) { score += 2 }
            }
            if rule.scopeSuffixes != nil { score += 1 }
            if score > bestScore {
                bestScore = score
                best = rule
            }
        }
        return best?.iconDomain
    }

    /// Look a merchant up on the internet, once per session: the
    /// server searches, gates on confidence, fetches the favicon,
    /// and caches the result (negatives too). Returns the found
    /// domain, or nil — never a guess, so nil means the monogram
    /// stays. Called by the view models for merchants with no
    /// icon from any other source, never by the row renderer.
    public static func lookupDomain(for merchant: String, client: SupabaseClient) async -> String? {
        // Owner-removed icon (Dec 20, 2026) stays removed: never
        // spend a lookup on a suppressed merchant, and never let
        // a found domain resurrect it. Checked under both the
        // bank name and the cleaned name, the two keys the
        // editor records suppression under.
        guard !isIconSuppressed(forMerchant: merchant) else { return nil }
        // Search the cleaned name (Dec 20, 2026): "APLPAY
        // CHARIDY JEWISLOS ANGELES" searches CHARIDY JEWIS LOS
        // ANGELES, never APLPAY; the found domain caches under
        // the cleaned squash rawMerchantDomain reads.
        let merchant = MerchantNameCleaning.readable(merchant)
        guard !isIconSuppressed(forMerchant: merchant) else { return nil }
        let key = MerchantDisplayName.squash(merchant)
        guard !key.isEmpty else { return nil }
        if let found = lookupFoundDomains[key] { return found }
        guard !lookedUpThisSession.contains(key) else { return nil }
        lookedUpThisSession.insert(key)
        struct ResolveResult: Decodable {
            let domain: String?
            let status: String
        }
        guard let result: ResolveResult = try? await client.functions.invoke(name: "resolve-merchant-domain", body: ["merchant": merchant]),
              result.status == "found",
              let domain = result.domain, !domain.isEmpty else { return nil }
        lookupFoundDomains[key] = domain
        if let data = try? JSONEncoder().encode(lookupFoundDomains) {
            UserDefaults.standard.set(data, forKey: lookupFoundDomainsKey)
        }
        bumpIconRefresh()
        return domain
    }

    /// Merchant → icon-domain map the owner PICKED from the known
    /// icons (owner, Dec 1, 2026 — merchant-editor rethink): the
    /// editor's Choose lets a merchant wear any built-in brand or
    /// bank icon. The value is a real domain ("amazon.com"), and
    /// domains are shared freely between merchants — unlike the
    /// upload slugs in `customIconDomains`, which must stay unique
    /// as Storage keys. A pick wins over the curated map (see
    /// `rawMerchantDomain`); choosing also clears any earlier
    /// removal of that domain, so a re-picked icon always shows.
    private static let pickedIconDomainsKey = "hb-merchant-picked-icon-domains"
    /// In-memory copy, loaded from UserDefaults once and
    /// written through on mutation (speed, Dec 15, 2026) —
    /// resolution reads this per row, never UserDefaults.
    private static var pickedIconDomainsCache: [String: String]?

    public static func pickedIconDomains() -> [String: String] {
        if let cached = pickedIconDomainsCache { return cached }
        let loaded = UserDefaults.standard.dictionary(forKey: pickedIconDomainsKey) as? [String: String] ?? [:]
        pickedIconDomainsCache = loaded
        return loaded
    }

    public static func pickedIconDomain(for merchant: String) -> String? {
        pickedIconDomains()[customIconKey(for: merchant)]
    }

    public static func recordPickedIconDomain(_ domain: String, forMerchant merchant: String) {
        var stored = pickedIconDomains()
        stored[customIconKey(for: merchant)] = domain.lowercased()
        pickedIconDomainsCache = stored
        UserDefaults.standard.set(stored, forKey: pickedIconDomainsKey)
        invalidateResolutionMemo()
        clearRemovedIconDomain(domain)
        // Choosing an icon ends an earlier removal (owner,
        // Dec 20, 2026 — suppressed until the user chooses).
        clearIconSuppressed(forMerchant: merchant)
        bumpIconRefresh()
    }

    public static func clearPickedIconDomain(forMerchant merchant: String) {
        var stored = pickedIconDomains()
        stored.removeValue(forKey: customIconKey(for: merchant))
        pickedIconDomainsCache = stored
        UserDefaults.standard.set(stored, forKey: pickedIconDomainsKey)
        invalidateResolutionMemo()
        bumpIconRefresh()
    }

    /// Every icon the app already knows, for the editor's Choose
    /// picker (owner, Dec 1, 2026): the built-in merchant brands
    /// plus the banks — the keyword the row wears and the domain
    /// its favicon comes from. Deduped by domain, so one row per
    /// icon, not per keyword ("cash app" / "cashapp" share one).
    public static var knownIcons: [(keyword: String, domain: String, isBank: Bool)] {
        cachedKnownIcons
    }

    /// Built once — the maps behind it are static.
    private static let cachedKnownIcons: [(keyword: String, domain: String, isBank: Bool)] = {
        var seen = Set<String>()
        var out: [(keyword: String, domain: String, isBank: Bool)] = []
        for entry in merchantDomains {
            guard seen.insert(entry.domain).inserted else { continue }
            out.append((keyword: entry.keyword, domain: entry.domain, isBank: false))
        }
        for entry in bankDomains {
            guard seen.insert(entry.domain).inserted else { continue }
            out.append((keyword: entry.keyword, domain: entry.domain, isBank: true))
        }
        return out
    }()

    /// Built-in known domains as a set (merchant + bank + P2P).
    private static let builtInKnownIconDomains: Set<String> =
        Set(merchantDomains.map(\.domain))
            .union(bankDomains.map(\.domain))
            .union(p2pMethodDomains.map(\.domain))

    /// True when this domain is one the app already knows and has
    /// verified — a built-in merchant or bank domain, a P2P
    /// brand domain, or a server-curated domain (audit, Dec 1,
    /// 2026). The editor's Website liveness check skips these:
    /// they were verified when they were added, and the check
    /// cannot tell "no favicon" from "no network", so offline it
    /// refused to save even a picked known icon.
    public static func isKnownIconDomain(_ domain: String) -> Bool {
        let needle = domain.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard !needle.isEmpty else { return false }
        return builtInKnownIconDomains.contains(needle)
            || serverCuratedDomainSet.contains(needle)
    }

    // MARK: - Owner-managed icon state (build 99, Merchant Rules)

    /// Domains whose icon the owner REMOVED from the Merchant
    /// Rules page ("Known Icons" → Remove Icon). `merchantDomain`
    /// returns nil for these, so the merchant shows the monogram
    /// instead of re-fetching the favicon, and `iconURL` returns
    /// nil even for a curated override. The curated map is NOT
    /// edited — this is a runtime exclusion on top of it. A
    /// removed domain can come back only by uploading a new icon
    /// for that merchant (Change / Upload clears the exclusion).
    private static let removedIconDomainsKey = "hb-merchant-removed-icon-domains"
    private static var removedIconDomainsCache: Set<String>?

    public static func removedIconDomains() -> Set<String> {
        if let cached = removedIconDomainsCache { return cached }
        let loaded = Set(UserDefaults.standard.stringArray(forKey: removedIconDomainsKey) ?? [])
        removedIconDomainsCache = loaded
        return loaded
    }

    public static func recordRemovedIconDomain(_ domain: String) {
        var stored = removedIconDomains()
        stored.insert(domain.lowercased())
        removedIconDomainsCache = stored
        UserDefaults.standard.set(Array(stored).sorted(), forKey: removedIconDomainsKey)
        invalidateResolutionMemo()
        bumpIconRefresh()
    }

    public static func clearRemovedIconDomain(_ domain: String) {
        var stored = removedIconDomains()
        stored.remove(domain.lowercased())
        removedIconDomainsCache = stored
        UserDefaults.standard.set(Array(stored).sorted(), forKey: removedIconDomainsKey)
        invalidateResolutionMemo()
        bumpIconRefresh()
    }

    /// Merchants whose icon the owner REMOVED (owner, Dec 20,
    /// 2026 — Remove Icon failed on auto icons). The old path
    /// deleted the shared Storage file for the curated domain
    /// and recorded the DOMAIN removed: the delete could fail
    /// (no token, storage rules refuse a shared seed file), so
    /// the icon stayed with an error toast; and a domain-wide
    /// record poisons every merchant sharing that domain.
    /// Removal is per MERCHANT now: this set suppresses the
    /// auto icon — curated, server-curated, internet lookup,
    /// rule, pick, curated override, Plaid logo — permanently,
    /// until the user chooses or uploads an icon for that
    /// merchant (`recordPickedIconDomain` /
    /// `recordCustomIconDomain` clear it). The row shows the
    /// monogram meanwhile. Keyed like the pick/custom maps
    /// (store number stripped), so store variants share one
    /// removal; the editor records both the bank name and the
    /// display name, since rows wear either. A P2P method's
    /// brand tile is not an auto merchant icon and is not
    /// suppressed here — it leaves with the method.
    private static let iconSuppressedMerchantsKey = "hb-merchant-icon-suppressed"
    private static var iconSuppressedMerchantsCache: Set<String>?

    public static func iconSuppressedMerchants() -> Set<String> {
        if let cached = iconSuppressedMerchantsCache { return cached }
        let loaded = Set(UserDefaults.standard.stringArray(forKey: iconSuppressedMerchantsKey) ?? [])
        iconSuppressedMerchantsCache = loaded
        return loaded
    }

    public static func isIconSuppressed(forMerchant merchant: String) -> Bool {
        iconSuppressedMerchants().contains(customIconKey(for: merchant))
    }

    public static func recordIconSuppressed(forMerchant merchant: String) {
        var stored = iconSuppressedMerchants()
        stored.insert(customIconKey(for: merchant))
        iconSuppressedMerchantsCache = stored
        UserDefaults.standard.set(Array(stored).sorted(), forKey: iconSuppressedMerchantsKey)
        invalidateResolutionMemo()
        bumpIconRefresh()
    }

    public static func clearIconSuppressed(forMerchant merchant: String) {
        var stored = iconSuppressedMerchants()
        guard stored.remove(customIconKey(for: merchant)) != nil else { return }
        iconSuppressedMerchantsCache = stored
        UserDefaults.standard.set(Array(stored).sorted(), forKey: iconSuppressedMerchantsKey)
        invalidateResolutionMemo()
        bumpIconRefresh()
    }

    /// Domains whose icon the owner CONFIRMED ("Known Icons" →
    /// Confirm Icon). Confirming changes nothing about how the
    /// icon resolves — the bucket / disk cache already wins — it
    /// only records that the owner verified this icon, so the
    /// Merchant Rules page can show it as confirmed.
    private static let confirmedIconDomainsKey = "hb-merchant-confirmed-icon-domains"
    private static var confirmedIconDomainsCache: Set<String>?

    public static func confirmedIconDomains() -> Set<String> {
        if let cached = confirmedIconDomainsCache { return cached }
        let loaded = Set(UserDefaults.standard.stringArray(forKey: confirmedIconDomainsKey) ?? [])
        confirmedIconDomainsCache = loaded
        return loaded
    }

    public static func recordConfirmedIconDomain(_ domain: String) {
        var stored = confirmedIconDomains()
        stored.insert(domain.lowercased())
        confirmedIconDomainsCache = stored
        UserDefaults.standard.set(Array(stored).sorted(), forKey: confirmedIconDomainsKey)
    }

    /// Clear a confirmation (Remove Icon clears it — a
    /// replacement icon uploaded later must be confirmed
    /// afresh, not inherit the old icon's confirmation).
    public static func clearConfirmedIconDomain(_ domain: String) {
        var stored = confirmedIconDomains()
        stored.remove(domain.lowercased())
        confirmedIconDomainsCache = stored
        UserDefaults.standard.set(Array(stored).sorted(), forKey: confirmedIconDomainsKey)
    }

    /// Merchant → icon-key map for merchants with NO curated
    /// domain, recorded when the owner uploads an icon for one
    /// ("Merchants Without an Icon" → Upload Icon). The key is
    /// the store-number-stripped, lowercased merchant name, so
    /// "WALMART #1234" and "WALMART #5678" share one entry; the
    /// value is the Storage key's domain part — a slug of the
    /// merchant name (see `iconSlug`), NOT a real DNS domain.
    /// The slug only matters as a Storage key (`<slug>.png`):
    /// the Storage layer is consulted before Google, so the
    /// uploaded icon resolves from the bucket and the Google
    /// favicon for the slug (which 404s) is never reached. The
    /// curated map always wins over this map — a later curated
    /// entry for the same merchant takes over.
    private static let customIconDomainsKey = "hb-merchant-custom-icon-domains"
    private static var customIconDomainsCache: [String: String]?

    public static func customIconDomains() -> [String: String] {
        if let cached = customIconDomainsCache { return cached }
        let loaded = UserDefaults.standard.dictionary(forKey: customIconDomainsKey) as? [String: String] ?? [:]
        customIconDomainsCache = loaded
        return loaded
    }

    /// The custom-map key for a merchant: store number stripped,
    /// lowercased, trimmed — the same normalisation the
    /// needs-icon list uses, so variants of one merchant share
    /// one entry.
    public static func customIconKey(for merchant: String) -> String {
        stripStoreNumber(merchant.lowercased().trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Record a slug as the icon key for a merchant (Upload Icon
    /// for a merchant with no curated domain). Returns false when
    /// the slug is already claimed by a DIFFERENT merchant — a
    /// slug collision must not silently steal another merchant's
    /// icon; the caller surfaces that as an error instead.
    @discardableResult
    public static func recordCustomIconDomain(_ slug: String, forMerchant merchant: String) -> Bool {
        let key = customIconKey(for: merchant)
        var stored = customIconDomains()
        if stored[key] == slug {
            clearIconSuppressed(forMerchant: merchant)
            return true
        }
        if stored.contains(where: { $0.value == slug && $0.key != key }) {
            return false
        }
        stored[key] = slug
        customIconDomainsCache = stored
        UserDefaults.standard.set(stored, forKey: customIconDomainsKey)
        invalidateResolutionMemo()
        // Uploading an icon ends an earlier removal.
        clearIconSuppressed(forMerchant: merchant)
        bumpIconRefresh()
        return true
    }

    /// The Storage-key slug for a merchant name: lowercase
    /// alphanumerics joined with hyphens ("BELLUNO CAFE" →
    /// "belluno-cafe"). Nil when nothing slug-worthy remains
    /// (a name of pure punctuation) — the caller then cannot
    /// upload under a slug and must say so.
    public static func iconSlug(for merchant: String) -> String? {
        let stripped = stripStoreNumber(merchant.lowercased().trimmingCharacters(in: .whitespacesAndNewlines))
        let parts = stripped.components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: "-")
    }

    // MARK: Catch-up list (merchants with no icon yet)

    private static let needsIconKey = "hb-merchants-needing-icon"
    private static let needsIconCap = 100

    /// Strip a trailing store-number suffix (" #1234" / " 1234") —
    /// the digits are a store number, not part of the brand. Case
    /// is preserved; the caller lowercases for the key. A name
    /// that IS a number, or digits glued to a word ("7-eleven"),
    /// is left alone.
    private static func stripStoreNumber(_ name: String) -> String {
        var digitStart = name.endIndex
        while digitStart > name.startIndex, name[name.index(before: digitStart)].isNumber {
            digitStart = name.index(before: digitStart)
        }
        guard digitStart < name.endIndex, digitStart > name.startIndex else { return name }
        let before = name[name.index(before: digitStart)]
        guard before == " " || before == "#" else { return name }
        var cut = digitStart
        while cut > name.startIndex {
            let ch = name[name.index(before: cut)]
            guard ch == "#" || ch == " " else { break }
            cut = name.index(before: cut)
        }
        return String(name[..<cut])
    }

    private static func normalizedMerchant(_ merchant: String) -> String {
        // Build 53 (audit C4): the key is the brand, not the
        // store — "WALMART #1234" and "WALMART #5678" are the same
        // merchant, so their variants collapse to one catch-up
        // entry instead of one per store. (Keys stored before
        // this change keep their old full-string form — they
        // simply re-record once.)
        stripStoreNumber(merchant.lowercased().trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Record a merchant that has NO curated domain, so it can be
    /// added to the list in a later build. Idempotent; capped at
    /// the 100 most recent. The Merchants screen reads this back
    /// via `needsIconMerchants`. Build 53 (audit C4): a merchant
    /// already on the list is left alone — the old code rewrote
    /// UserDefaults on EVERY row appearance (moving the merchant
    /// to the front even when already listed). The stored display
    /// drops the store number ("WALMART #1234" → "WALMART"), so
    /// variants collapse to one row instead of one per store.
    /// In-memory copy of the catch-up list, loaded once and
    /// written through (speed, Dec 15, 2026).
    private static var needsIconCache: [String]?

    private static func needsIconStored() -> [String] {
        if let cached = needsIconCache { return cached }
        let loaded = UserDefaults.standard.stringArray(forKey: needsIconKey) ?? []
        needsIconCache = loaded
        return loaded
    }

    /// True when this merchant was already checked for the
    /// catch-up list this session (speed, Dec 15, 2026): row
    /// appearance used to re-resolve the icon AND re-read +
    /// re-scan the stored list for every row, every scroll
    /// back. The checked set clears with the resolution memos
    /// on any icon-state mutation, so a merchant whose icon
    /// is removed is checked (and recorded) again — the
    /// editor's Remove path relies on exactly that.
    private static func needsIconAlreadyChecked(_ key: String) -> Bool {
        cacheLock.lock()
        defer { cacheLock.unlock() }
        if needsIconChecked.count > 2000 { needsIconChecked.removeAll() }
        return !needsIconChecked.insert(key).inserted
    }

    public static func recordNeedsIcon(_ merchant: String, cardSuffix: String? = nil) {
        let checkKey = normalizedMerchant(merchant) + "\u{1}" + (cardSuffix ?? "")
        guard !needsIconAlreadyChecked(checkKey) else { return }
        guard merchantDomain(for: merchant, cardSuffix: cardSuffix) == nil else { return }
        // Removed on purpose (Dec 20, 2026) is not "needs an
        // icon" — never re-suggest or re-look-up a removed one.
        guard !isIconSuppressed(forMerchant: merchant) else { return }
        let display = stripStoreNumber(merchant.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !display.isEmpty else { return }
        var stored = needsIconStored()
        guard !stored.contains(where: { normalizedMerchant($0) == normalizedMerchant(display) }) else { return }
        stored.insert(display, at: 0)
        if stored.count > needsIconCap { stored = Array(stored.prefix(needsIconCap)) }
        needsIconCache = stored
        UserDefaults.standard.set(stored, forKey: needsIconKey)
    }

    /// Marker-aware catch-up recording: a row whose server
    /// marker resolves to an icon already HAS one, so it is never
    /// added to the Merchants Without an Icon list — a clean-name
    /// Zelle row ("CHONI MARASOW") is not a merchant missing a
    /// logo. Rows without a resolving marker keep the old
    /// behaviour exactly.
    public static func recordNeedsIcon(_ merchant: String, marker: String?, cardSuffix: String? = nil) {
        let checkKey = normalizedMerchant(merchant) + "\u{1}marker:" + (marker ?? "")
            + "\u{1}" + (cardSuffix ?? "")
        guard !needsIconAlreadyChecked(checkKey) else { return }
        guard iconURL(for: merchant, marker: marker, cardSuffix: cardSuffix) == nil else { return }
        recordNeedsIcon(merchant, cardSuffix: cardSuffix)
    }

    /// Marker- and logo-aware catch-up recording: a row whose
    /// Plaid logo resolves already HAS an icon, so it is never
    /// added to the Merchants Without an Icon list — same rule
    /// as the marker variant above.
    public static func recordNeedsIcon(_ merchant: String, marker: String?, logoURL: URL?, cardSuffix: String? = nil) {
        let checkKey = normalizedMerchant(merchant) + "\u{1}marker:" + (marker ?? "")
            + "\u{1}logo:" + (logoURL == nil ? "0" : "1") + "\u{1}" + (cardSuffix ?? "")
        guard !needsIconAlreadyChecked(checkKey) else { return }
        guard iconURL(for: merchant, marker: marker, logoURL: logoURL, cardSuffix: cardSuffix) == nil else { return }
        recordNeedsIcon(merchant, cardSuffix: cardSuffix)
    }

    /// Merchants that still have no icon — the catch-up list for
    /// the Merchants screen. Filtered to those that STILL have no
    /// curated domain, so a merchant drops off the list as soon
    /// as a later build maps it.
    public static func needsIconMerchants() -> [String] {
        needsIconStored().filter {
            merchantDomain(for: $0) == nil && !isIconSuppressed(forMerchant: $0)
        }
    }
}
