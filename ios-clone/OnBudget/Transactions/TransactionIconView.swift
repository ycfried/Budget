import CryptoKit
import SwiftUI
import UIKit
import OnBudgetKit

/// Shared favicon loader (build 34): one in-flight fetch per URL,
/// in-memory cache, one retry after a short delay. Bare AsyncImage
/// fired a fetch per row and never retried a failure, so a burst of
/// list rows (or one flaky fetch) left merchant logos as monograms
/// permanently — the bank logo rendered only because it was already
/// cached from earlier screens. A load that still fails after the
/// retry simply never publishes an image, so the monogram stays —
/// the fallback for merchants with genuinely no logo. Rows that
/// reappear re-trigger a load (deduped while in flight), so a
/// transient failure recovers when the user scrolls back.
///
/// Build 94 (owner, Nov 25, 2026 — the BP logo disappeared): the
/// in-memory cache alone meant one failed Google fetch left the
/// monogram until the row reappeared, and an app restart lost every
/// logo. The loader is now TWO-LAYER persistent — load order, first
/// hit wins:
///   1. In-memory cache (fastest, as before).
///   2. On-device disk cache — Library/Caches/merchant-icons/,
///      keyed by the SHA-256 of the favicon URL. Survives restarts,
///      works offline. No expiry (logos rarely change); a curated
///      map change that changes the favicon URL changes the key.
///   3. Supabase Storage bucket `merchant-logos` (public read),
///      keyed by the curated domain (`bp.com.png`), so one device
///      seeding a logo makes it available to every device.
///   4. Google's favicon service (last resort, as before).
/// A Google fetch saves to disk AND seeds Storage in the background
/// (best-effort, deduped, never blocking, never loud on failure).
@MainActor
final class FaviconImageLoader: ObservableObject {
    static let shared = FaviconImageLoader()

    /// JWT provider for the authenticated Storage upload, wired once
    /// from AppState at launch (the client's validAccessToken, which
    /// refreshes when stale). Nil in previews / the widget — uploads
    /// are then skipped silently; reads from public Storage and
    /// Google still work.
    var tokenProvider: (() async throws -> String)?

    @Published private(set) var images: [URL: UIImage] = [:]
    private var inFlight: Set<URL> = []
    /// Logos that landed but have not published yet (perf,
    /// Dec 14, 2026 — tab-switch freeze): every row observes
    /// this ONE loader, so publishing each logo as it arrives
    /// re-rendered the whole visible list per logo — a page of
    /// ~25 rows landing together paid ~25 full re-renders (each
    /// re-resolving every row's icon) in the first second on
    /// the tab. Arrivals now batch for a beat and publish
    /// together; the monogram covers the wait, exactly as it
    /// covers the fetch itself.
    private var pendingImages: [URL: UIImage] = [:]
    private var publishScheduled = false
    /// Domains confirmed present in Storage this session (downloaded
    /// from it, or uploaded successfully) — no further seed checks.
    private var storageSeededDomains: Set<String> = []
    /// Domains with a seed check/upload currently running.
    private var storageSeedInFlight: Set<String> = []
    /// Domains already tried for a hi-res site icon this session
    /// (owner, Jan 1, 2027 — KSCVK blurry favicon): one attempt
    /// per domain per session, never a homepage fetch per row.
    private var hiResAttemptedDomains: Set<String> = []

    func image(for url: URL) -> UIImage? { images[url] }

    /// Load a logo through the four layers. `domain` is the curated
    /// merchant/bank domain (the Storage key); nil skips the Storage
    /// layer — the disk cache (keyed by the favicon URL) still works.
    func load(_ url: URL, domain: String? = nil) {
        if images[url] != nil || pendingImages[url] != nil || inFlight.contains(url) { return }
        inFlight.insert(url)
        Task {
            let image = await resolve(url: url, domain: domain)
            inFlight.remove(url)
            if let image { stage(image, for: url) }
        }
    }

    /// Hold a landed logo for the batched publish (see
    /// `pendingImages`): the first arrival schedules one flush
    /// ~100ms out; everything landing in that window publishes
    /// in the same render pass.
    private func stage(_ image: UIImage, for url: URL) {
        pendingImages[url] = image
        guard !publishScheduled else { return }
        publishScheduled = true
        Task {
            try? await Task.sleep(nanoseconds: 100_000_000)
            publishScheduled = false
            guard !pendingImages.isEmpty else { return }
            // ONE published assignment for the whole batch.
            var merged = images
            for (url, image) in pendingImages {
                merged[url] = image
            }
            pendingImages = [:]
            images = merged
        }
    }

    /// The four layers, first hit wins. A disk or Storage hit needs
    /// nothing further (disk already has it / Storage already has
    /// it); a Google hit saves to disk and seeds Storage.
    /// Pixel size of the smaller side (quality gate).
    static func minPixelDimension(_ image: UIImage) -> Int {
        guard let cg = image.cgImage else { return 0 }
        return min(cg.width, cg.height)
    }
    /// Below this a favicon is a blurry smear at tile size —
    /// worse than the monogram (owner, Jan 1, 2027).
    static let minimumIconPixels = 32
    /// At/above this a cached icon needs no upgrade attempt.
    static let goodIconPixels = 96

    private func resolve(url: URL, domain: String?) async -> UIImage? {
        var cached: (image: UIImage, data: Data)?
        // Layer 2 (phone): the disk cache — survives restarts, works offline.
        if let data = await Task.detached { Self.readDiskData(for: url) }.value,
           let image = UIImage(data: data) {
            cached = (image, data)
        } else if let domain,
                  let data = await Self.fetchStorageData(forDomain: domain),
                  let image = UIImage(data: data) {
            // Layer 3 (platform): Supabase Storage, keyed by domain.
            storageSeededDomains.insert(domain)
            await Self.saveToDisk(data, for: url)
            cached = (image, data)
        }
        if let cached, Self.minPixelDimension(cached.image) >= Self.goodIconPixels {
            return cached.image
        }
        // Hi-res upgrade (owner, Jan 1, 2027 — KSCVK's seeded
        // low-res favicon won forever): a small cached/Google
        // icon triggers ONE attempt at the site's own
        // apple-touch-icon / manifest / homepage icon links,
        // largest first. A bigger find replaces disk + Storage.
        if let domain, !hiResAttemptedDomains.contains(domain) {
            hiResAttemptedDomains.insert(domain)
            if let hi = await Self.fetchHiResSiteIcon(domain: domain),
               Self.minPixelDimension(hi.image) > (cached.map { Self.minPixelDimension($0.image) } ?? 0) {
                await Self.saveToDisk(hi.data, for: url)
                storageSeededDomains.remove(domain)
                Task { _ = await Self.uploadToStorage(hi.data, domain: domain, tokenProvider: tokenProvider) }
                return hi.image
            }
        }
        if let cached {
            // Quality gate: a tiny cached icon is worse than the
            // monogram — do not render (or re-seed) it.
            guard Self.minPixelDimension(cached.image) >= Self.minimumIconPixels else { return nil }
            if let domain { ensureInStorage(cached.data, domain: domain) }
            return cached.image
        }
        // Layer 4 (last resort): Google's favicon service, as before.
        guard let result = await Self.fetch(url, retries: 1),
              Self.minPixelDimension(result.image) >= Self.minimumIconPixels else { return nil }
        await Self.saveToDisk(result.data, for: url)
        if let domain { ensureInStorage(result.data, domain: domain) }
        return result.image
    }

    /// The site's own highest-resolution icon: apple-touch-icon
    /// (usually 180px), then homepage <link rel=icon> hrefs and
    /// manifest icons, largest decodable near-square image wins.
    /// og:image only when near-square (banners are not logos).
    private static func fetchHiResSiteIcon(domain: String) async -> (image: UIImage, data: Data)? {
        var candidates: [URL] = []
        for host in [domain, "www.\(domain)"] {
            if let u = URL(string: "https://\(host)/apple-touch-icon.png") { candidates.append(u) }
            if let u = URL(string: "https://\(host)/apple-touch-icon-precomposed.png") { candidates.append(u) }
        }
        if let home = URL(string: "https://\(domain)/"),
           let (data, response) = try? await URLSession.shared.data(from: home),
           let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
           let html = String(data: data.prefix(300_000), encoding: .utf8) {
            candidates += Self.iconLinkURLs(inHTML: html, base: http.url ?? home)
            if let manifest = Self.manifestURL(inHTML: html, base: http.url ?? home),
               let (mdata, _) = try? await URLSession.shared.data(from: manifest),
               let json = try? JSONSerialization.jsonObject(with: mdata) as? [String: Any],
               let icons = json["icons"] as? [[String: Any]] {
                for icon in icons {
                    if let src = icon["src"] as? String,
                       let u = URL(string: src, relativeTo: manifest)?.absoluteURL {
                        candidates.append(u)
                    }
                }
            }
        }
        var best: (image: UIImage, data: Data)?
        var seen: Set<String> = []
        for candidate in candidates where seen.insert(candidate.absoluteString).inserted {
            guard let result = await fetch(candidate, retries: 0) else { continue }
            guard let cg = result.image.cgImage else { continue }
            let aspect = Double(cg.width) / Double(max(cg.height, 1))
            guard aspect >= 0.5, aspect <= 2.0 else { continue }
            if best == nil || minPixelDimension(result.image) > minPixelDimension(best!.image) {
                best = result
            }
            if let best, minPixelDimension(best.image) >= 180 { break }
        }
        return best
    }

    static func iconLinkURLs(inHTML html: String, base: URL) -> [URL] {
        var urls: [URL] = []
        let pattern = #"<link[^>]+rel=["'][^"']*icon[^"']*["'][^>]*>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else { return [] }
        for match in regex.matches(in: html, range: NSRange(html.startIndex..., in: html)) {
            guard let range = Range(match.range, in: html) else { continue }
            let tag = String(html[range])
            if let href = attribute("href", in: tag),
               let url = URL(string: href, relativeTo: base)?.absoluteURL {
                urls.append(url)
            }
        }
        // og:image, only kept later if near-square.
        if let og = html.range(of: #"property=["']og:image["'][^>]*content=["']([^"']+)["']"#,
                               options: [.regularExpression, .caseInsensitive]) {
            let tag = String(html[og])
            if let content = attribute("content", in: tag),
               let url = URL(string: content, relativeTo: base)?.absoluteURL {
                urls.append(url)
            }
        }
        return urls
    }

    static func manifestURL(inHTML html: String, base: URL) -> URL? {
        let pattern = #"<link[^>]+rel=["']manifest["'][^>]*>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let range = Range(match.range, in: html),
              let href = attribute("href", in: String(html[range])) else { return nil }
        return URL(string: href, relativeTo: base)?.absoluteURL
    }

    private static func attribute(_ name: String, in tag: String) -> String? {
        let pattern = "\(name)=[\"']([^\"']+)[\"']"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
              let match = regex.firstMatch(in: tag, range: NSRange(tag.startIndex..., in: tag)),
              let range = Range(match.range(at: 1), in: tag) else { return nil }
        return String(tag[range])
    }

    // MARK: - Disk cache (phone layer)

    /// Library/Caches/merchant-icons/ — the OS may purge it under
    /// storage pressure, but it survives app restarts; the Storage
    /// layer is the backstop if it is ever purged.
    private nonisolated static var diskDirectory: URL? {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent("merchant-icons", isDirectory: true)
    }

    /// Stable filename for a favicon URL: SHA-256 of the URL string.
    /// Merchants sharing a domain share a favicon URL, so they share
    /// a file; a curated override URL gets its own file (it is a
    /// different image than the Google favicon for that domain).
    private nonisolated static func diskURL(for faviconURL: URL) -> URL? {
        guard let directory = diskDirectory else { return nil }
        let digest = SHA256.hash(data: Data(faviconURL.absoluteString.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent("\(hex).png")
    }

    private nonisolated static func readDiskData(for faviconURL: URL) -> Data? {
        guard let file = diskURL(for: faviconURL) else { return nil }
        return try? Data(contentsOf: file)
    }

    private nonisolated static func writeDiskData(_ data: Data, for faviconURL: URL) {
        guard let file = diskURL(for: faviconURL) else { return }
        try? FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? data.write(to: file, options: [.atomic])
    }

    /// Disk writes run on a detached task — never on the main thread.
    private static func saveToDisk(_ data: Data, for faviconURL: URL) async {
        await Task.detached { Self.writeDiskData(data, for: faviconURL) }.value
    }

    // MARK: - Supabase Storage (platform layer)

    /// Public download URL for a domain's logo (`<domain>.png`).
    private static func storagePublicURL(forDomain domain: String) -> URL? {
        URL(string: "\(Configuration.supabaseURL)/storage/v1/object/public/merchant-logos/\(domain).png")
    }

    /// Upload endpoint for a domain's logo.
    private static func storageUploadURL(forDomain domain: String) -> URL? {
        URL(string: "\(Configuration.supabaseURL)/storage/v1/object/merchant-logos/\(domain).png")
    }

    /// Download a logo from Storage (public read, no auth). Only a
    /// 2xx response is a hit — anything else (404, network error)
    /// is a miss and the caller falls through to Google.
    private static func fetchStorageData(forDomain domain: String) async -> Data? {
        guard let url = storagePublicURL(forDomain: domain) else { return nil }
        do {
            let (data, response) = try await URLSession.shared.data(from: url)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else { return nil }
            return data
        } catch {
            return nil
        }
    }

    /// Best-effort seed: upload these bytes to Storage ONLY if
    /// Storage does not already hold a decodable logo for the
    /// domain (the GET is the dedup — a logo downloaded from
    /// Storage, or uploaded earlier this session, never re-uploads).
    /// Returns true when Storage now holds the logo. Every failure
    /// (no token, no network, bucket missing, denied) returns false
    /// silently — the logo already displays from disk/Google, and
    /// the next row appearance retries the seed.
    private static func uploadIfMissing(
        _ data: Data,
        domain: String,
        tokenProvider: (() async throws -> String)?
    ) async -> Bool {
        if let existing = await fetchStorageData(forDomain: domain),
           UIImage(data: existing) != nil {
            return true
        }
        return await uploadToStorage(data, domain: domain, tokenProvider: tokenProvider)
    }

    /// The raw Storage upload (POST + x-upsert, so it overwrites
    /// an existing file): the shared body of the best-effort seed
    /// above and the owner's explicit icon upload below. Returns
    /// false on any failure (no token, no network, denied) —
    /// the caller decides how loudly to fail.
    private static func uploadToStorage(
        _ data: Data,
        domain: String,
        tokenProvider: (() async throws -> String)?
    ) async -> Bool {
        guard let tokenProvider,
              let token = try? await tokenProvider(),
              let url = storageUploadURL(forDomain: domain) else { return false }
        do {
            var request = URLRequest(url: url)
            request.httpMethod = "POST"
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue(Configuration.supabaseAnonKey, forHTTPHeaderField: "apikey")
            request.setValue("image/png", forHTTPHeaderField: "Content-Type")
            request.setValue("true", forHTTPHeaderField: "x-upsert")
            request.httpBody = data
            let (_, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else { return false }
            return true
        } catch {
            return false
        }
    }

    /// Owner upload (build 99 — Merchant Rules, Known Icons):
    /// upload these PNG bytes as the merchant's icon, overwriting
    /// whatever the bucket holds for the domain. Used by Change
    /// Icon / Upload Icon — unlike the seed, this one is explicit
    /// and its result is shown to the owner (toast on success,
    /// error on failure). Marks the domain seeded on success so
    /// a later row appearance never re-uploads over it.
    public static func uploadIcon(data: Data, domain: String) async -> Bool {
        let ok = await uploadToStorage(data, domain: domain, tokenProvider: shared.tokenProvider)
        if ok { shared.storageSeededDomains.insert(domain) }
        return ok
    }

    /// Owner remove (build 99 — Merchant Rules, Known Icons):
    /// delete the bucket file for the domain. A 404 counts as
    /// success — the file is already gone, which is the end state
    /// the caller wants (e.g. the icon came from Google, not the
    /// bucket). Any other failure returns false and the caller
    /// shows the error.
    public static func deleteIcon(domain: String) async -> Bool {
        guard let tokenProvider = shared.tokenProvider,
              let token = try? await tokenProvider(),
              let url = storageUploadURL(forDomain: domain) else { return false }
        do {
            var request = URLRequest(url: url)
            request.httpMethod = "DELETE"
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue(Configuration.supabaseAnonKey, forHTTPHeaderField: "apikey")
            let (_, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse else { return false }
            if (200...299).contains(http.statusCode) || http.statusCode == 404 {
                shared.storageSeededDomains.remove(domain)
                return true
            }
            return false
        } catch {
            return false
        }
    }

    /// Evict a logo from the in-memory and on-device disk caches
    /// (build 99 — Merchant Rules): after the owner uploads a
    /// replacement or removes the icon, the stale cached image
    /// must not keep rendering. The Storage layer is untouched —
    /// the caller uploads / deletes there. Pass the favicon URL
    /// the row actually renders (`TransactionIconLookup.iconURL`
    /// for the merchant, or the domain's Google favicon URL).
    public func evict(url: URL) {
        images.removeValue(forKey: url)
        // A staged-but-unpublished copy must not resurrect the
        // evicted logo on the next batched flush.
        pendingImages.removeValue(forKey: url)
        Task.detached {
            guard let file = Self.diskURL(for: url) else { return }
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// Fire-and-forget seed for a domain, deduped per session:
    /// skipped when the domain is already confirmed in Storage or a
    /// seed is already running; a failed seed retries the next time
    /// the row appears. Never blocks the UI, never fails loudly.
    private func ensureInStorage(_ data: Data, domain: String) {
        guard !storageSeededDomains.contains(domain),
              !storageSeedInFlight.contains(domain) else { return }
        storageSeedInFlight.insert(domain)
        Task {
            let ok = await Self.uploadIfMissing(data, domain: domain, tokenProvider: tokenProvider)
            storageSeedInFlight.remove(domain)
            if ok { storageSeededDomains.insert(domain) }
        }
    }

    private static func fetch(_ url: URL, retries: Int) async -> (image: UIImage, data: Data)? {
        for attempt in 0...retries {
            do {
                // Build 53 (audit C1): the HTTP status decides —
                // Google s2 answers a 404 WITH a decodable 16×16
                // globe PNG for a nonexistent domain, so decoding
                // without checking the status treated the globe as
                // a loaded favicon and a guessed domain got
                // remembered as confirmed. Only a 2xx response
                // carrying a decodable image is a real favicon.
                let (data, response) = try await URLSession.shared.data(from: url)
                if let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                   let image = UIImage(data: data) {
                    return (image, data)
                }
                // A non-2xx response, or a body that does not
                // decode, is a miss — fall through to the retry
                // below (a transient miss may succeed on retry; a
                // 404 simply fails again and returns nil).
            } catch {
                // Fall through to the retry below.
            }
            if attempt < retries {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
            }
        }
        return nil
    }
}

/// Transaction icon: the MERCHANT's Google favicon first — the
/// row is about where the money went, not which card paid (owner,
/// Nov 14, 2026: every row showed the Amex logo instead of the
/// merchant's). The bank favicon is ONLY for bank rows (a transfer
/// / card payment — the descriptor IS the bank's); an unmapped
/// merchant falls back to the monogram tile, never the bank logo
/// (owner, Nov 21, 2026: "Avraham Friedman" and "THE Timepiece"
/// wore the Amex logo, which said the bank was the merchant). A
/// loaded logo FITS the whole tile (owner, Nov 22, 2026 — this
/// REVERSES the Nov 12 edge-to-edge fill rule: fill cropped wide
/// logos, so Seven Mile Market showed "MIL" / "ARKE"): aspect-fit
/// / contain, the full logo visible, never cropped, never
/// stretched. A wide logo letterboxes on white; a square logo
/// (Amex) fills the tile exactly, as before. Showing the whole
/// logo matters more than filling the tile edge-to-edge. The 1pt
/// border and corner radius stay. The source is
/// Google's favicon service at sz=128, which returns each site's
/// largest icon (measured Nov 11, 2026: Amex 32px, Walmart / Amazon
/// 48px, Royal Farms 128px, Seven Mile Market 168×107) — small
/// sources are upscaled with high interpolation, and sz=128 is
/// already the max. (HomeGoods' own favicon is only 48×48, so
/// its icon comes from a curated higher-resolution override —
/// see TransactionIconLookup.merchantIconOverrides, build 60.
/// Zelle's favicon is also only 48×48 — its logo is the bundled
/// real mark instead, see `zelleTile` below, Nov 30, 2026.)
/// Build 94 (owner, Nov 25, 2026): a fetched logo is no longer
/// memory-only — it persists in TWO layers (on-device disk cache
/// + Supabase Storage bucket `merchant-logos`, keyed by the curated
/// domain), so a known logo can never disappear again when the
/// live Google fetch fails; see FaviconImageLoader above.
/// The Amex source itself carries no built-in white padding
/// (verified Nov 12, 2026 from the served bytes: 32×32, mark
/// touches all four edges), so the margin the owner saw then
/// came entirely from this view's old 14% inner padding. Any
/// unmapped name, or a failed favicon load, falls back to a
/// monogram tile: white initial on the real brand colour when
/// the map knows one, else a soft neutral tile (light slate
/// `#e2e8f0`, dark slate initial) — one designed system with
/// the logo tiles (same size, same corner radius), never a fake
/// brand colour, never a blank tile, and never Clearbit (dead
/// Nov 4, 2026).
public struct TransactionIconView: View {
    /// Institution name for the card suffix, when known (from the
    /// Settings bank list). When nil, the merchant icon is used.
    let institutionName: String?
    let merchant: String
    /// True when this row is a BANK row (a transfer / card
    /// payment): the descriptor is the bank's, not a merchant's,
    /// so the bank logo is the right icon. False for merchant rows
    /// — an unmapped merchant gets the monogram, never the bank
    /// logo (owner, Nov 21, 2026).
    let isBankRow: Bool
    /// The server-stamped P2P method for this row
    /// (`transactions.p2p_method`, PR #111): 'zelle' | 'paypal' |
    /// 'venmo' | 'cash_app', or nil when the row has none. The
    /// marker wins over the merchant-name match — a clean-name
    /// Zelle row ("CHONI MARASOW") still wears the Zelle logo.
    /// Nil falls back to the name match exactly as before.
    let p2pMethod: String?
    /// The merchant logo Plaid sent with this row
    /// (`transactions.logo_url`, stored at sync — `Transaction.
    /// plaidLogoURL`, nil when Plaid sent no logo). It sits after
    /// the P2P marker and before the curated favicon in the
    /// resolution order (see `TransactionIconLookup.iconURL(for:
    /// marker:logoURL:)`): a user-set custom icon and a removed
    /// icon both still win over it.
    let plaidLogoURL: URL?
    /// The row's card suffix (`transactions.card_suffix`), when
    /// known. A scoped rule's icon applies only to rows on a
    /// picked account (owner, Dec 1, 2026 — merchant icons), so
    /// the resolver needs the suffix to match the rule's scope.
    /// Nil matches all-accounts rules only.
    let cardSuffix: String?
    let size: CGFloat

    /// The shared favicon loader (build 34): cached images render
    /// instantly, and a failed load retries instead of leaving
    /// the monogram forever (see FaviconImageLoader above).
    @ObservedObject private var faviconLoader = FaviconImageLoader.shared

    /// The shared icon-refresh bump (owner, Dec 1, 2026 —
    /// merchant icons): when a server lookup resolves an icon
    /// for a merchant that had none, this view re-renders with
    /// it — the row shows the monogram until the lookup lands,
    /// never a delay.
    @ObservedObject private var iconRefresh = TransactionIconLookup.iconRefresh

    /// Single initializer (merchant-first, the spelling every call
    /// site uses). A second institutionName-first init existed here
    /// and made a merchant-only call ambiguous — both inits matched
    /// it — so it was removed (CI run 42721951443); the one
    /// institutionName-first call site was reordered instead.
    public init(merchant: String, institutionName: String? = nil, isBankRow: Bool = false, p2pMethod: String? = nil, plaidLogoURL: URL? = nil, cardSuffix: String? = nil, size: CGFloat = 40) {
        self.institutionName = institutionName
        self.merchant = merchant
        self.isBankRow = isBankRow
        self.p2pMethod = p2pMethod
        self.plaidLogoURL = plaidLogoURL
        self.cardSuffix = cardSuffix
        self.size = size
    }

    public var body: some View {
        // Perf (Dec 14, 2026 — tab-switch freeze): resolve the
        // row's icon ONCE per render. The old body re-ran the
        // resolution for every branch it touched — bundled
        // checks, favicon URL, fitted size, monogram colours —
        // each a scan of the ~200-entry keyword maps plus
        // UserDefaults reads, per row, per render (and every
        // logo arrival re-renders the visible rows).
        let bundled = bundledTileMethod
        let bundledZelle = bundled == "zelle"
        let bundledCashApp = bundled == "cash_app"
        let url = bundled == nil ? faviconURL : nil
        let loadedImage = url.flatMap { faviconLoader.image(for: $0) }
        let fitted = loadedImage.map { Self.fittedSize(imageSize: $0.size, tileSize: size) }
            ?? CGSize(width: size, height: size)
        // The brand colour is only read by the bundled tiles
        // and the monogram — a loaded logo never pays for it.
        let hex = loadedImage == nil ? brandHex : nil
        return ZStack {
            if bundledZelle {
                // Real Zelle logo (owner, Nov 30, 2026 — "the real
                // logo, just clear and optimized"): the bundled
                // white Z from Zelle's own logo on the brand-purple
                // tile. Google's zellepay.com favicon is only 48px,
                // so it rendered blurry and the thin Z read like a
                // lightning bolt. This is the real mark, not a
                // redraw. PayPal / Venmo stay on their favicons
                // (128px, crisp); Cash App has its own bundled
                // tile below (owner, Dec 1, 2026).
                zelleTile(hex: hex)
            } else if bundledCashApp {
                // Real Cash App mark (owner, Dec 1, 2026): the
                // bundled white $ from Cash App's own logo on the
                // flat brand-green tile (#00d632 — the live
                // favicon itself is a #00c244 → #00d64b gradient,
                // so flat #00d632 is the judgment call). Same
                // treatment as the Zelle tile above: the real mark,
                // not a redraw.
                cashAppTile(hex: hex)
            } else if let url {
                if let uiImage = loadedImage {
                    // Aspect fit (owner, Nov 22, 2026 — reverses
                    // the Nov 12 fill rule): the FULL logo is
                    // visible, never cropped — for this logo and
                    // for all current and future logos. A wide
                    // logo (Seven Mile Market, 168×107)
                    // letterboxes on white instead of losing its
                    // sides ("MIL" / "ARKE"); a square logo
                    // (Amex, Amazon) fills the tile exactly, as
                    // before. The white tile behind the image
                    // hides the monogram underneath, so the
                    // letterbox reads clean, never as a letter
                    // peeking out around the logo. The fitted
                    // size is pure math (fittedSize below) so
                    // the fit — not fill — is unit-tested. High
                    // interpolation softens the upscale of the
                    // small sources Google serves.
                    // Build 68 (owner, Nov 23, 2026 — item 2):
                    // the STAPLES logo rendered off-centre and
                    // clipped at the tile edges. The image is now
                    // drawn centred in the tile on both axes
                    // (explicit centred frame + scaledToFit, not
                    // just the ZStack default) at 90% of the
                    // fitted size, so no logo — Staples or any
                    // other — touches or crosses a tile edge.
                    // `fittedSize` itself is unchanged (its
                    // values are pinned by unit tests); the 10%
                    // breathing room is a render-only inset.
                    Color.white
                    Image(uiImage: uiImage)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFit()
                        .frame(width: fitted.width * 0.9, height: fitted.height * 0.9, alignment: .center)
                        // Owner, Nov 27, 2026 (item 8 — the Amex
                        // icon showed square corners with its text
                        // cut off): the logo IMAGE itself is clipped
                        // to the tile's rounded rectangle, not just
                        // the tile — a tight-cropped square source
                        // (Amex) filled the tile with its own sharp
                        // corners showing. The radius scales with
                        // the shorter side (never above the tile's
                        // 10pt), so a short wide logo keeps its
                        // artwork while a square one rounds exactly
                        // like the tile. The monogram fallback is
                        // untouched.
                        .clipShape(RoundedRectangle(cornerRadius: min(10, min(fitted.width, fitted.height) * 0.9 * 0.25)))
                        .frame(width: size, height: size, alignment: .center)
                } else {
                    // Loading or failed: the monogram stays
                    // visible — never a blank tile. The task
                    // triggers the (deduped, retried) load when
                    // the row appears; a cached image replaces
                    // this on the next render.
                    monogram(hex: hex)
                    Color.clear
                        .task(id: url) { faviconLoader.load(url, domain: logoDomain(for: url)) }
                }
            } else {
                monogram(hex: hex)
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(DesignTokens.border, lineWidth: 1)
        )
        .accessibilityHidden(true)
        // Build 52 (owner, Nov 20, 2026 — the smart plan's
        // catch-up loop): when this row appears, a merchant with
        // no curated domain is recorded (idempotent) so the
        // Merchants screen can list it for a later build. A
        // merchant drops off that list as soon as it gets a
        // curated domain. (Build 57 removed the auto-guess: no
        // guessed domain is ever fetched or remembered — an
        // unmapped merchant keeps the monogram.)
        .task(id: merchant) { TransactionIconLookup.recordNeedsIcon(merchant, marker: p2pMethod, logoURL: plaidLogoURL, cardSuffix: cardSuffix) }
    }

    /// The bundled-tile P2P method for this row — "zelle" /
    /// "cash_app" when the bundled mark renders, nil when the
    /// favicon / monogram path does (including a removed icon,
    /// which falls back to the favicon path exactly as the body
    /// always did). One definition for the body and the idle
    /// icon preload below, so the preload never warms a favicon
    /// a bundled tile makes unnecessary — and never skips one
    /// the row will actually request.
    private var bundledTileMethod: String? {
        let method = TransactionIconLookup.p2pMethod(for: merchant, marker: p2pMethod)
        let removed = TransactionIconLookup.removedIconDomains()
        if method == "zelle", !removed.contains("zellepay.com") { return "zelle" }
        if method == "cash_app", !removed.contains("cash.app") { return "cash_app" }
        return nil
    }

    /// Merchant icon first — a curated higher-resolution
    /// override when one exists (HomeGoods, build 60), otherwise
    /// the Google s2 favicon for the curated domain; the bank
    /// favicon only for a BANK row (owner, Nov 21, 2026 — the
    /// icon fallback rule: an unmapped merchant gets the
    /// monogram, never the bank logo).
    /// Build 57: the merchant domain is the CURATED one only —
    /// the auto-guess and remembered guesses are removed, so a
    /// merchant with no curated entry shows the monogram instead
    /// of a guessed logo. The institution name is still passed
    /// in: it is the bank row's logo, and the Settings bank
    /// tiles are untouched.
    /// Server P2P marker (owner, Nov 29, 2026 — "do it all"):
    /// the marker wins over the merchant name — a clean-name
    /// Zelle row ("CHONI MARASOW", marker 'zelle') resolves to
    /// the Zelle favicon even though no keyword matches its
    /// name. A nil marker falls back to the name match exactly
    /// as before.
    /// Plaid logo (owner, Dec 1, 2026): a row that carries one
    /// resolves to it after the marker and before the curated
    /// favicon — an unmapped merchant Plaid knows wears its
    /// real logo instead of the monogram. A user-set custom
    /// icon and a removed icon both still win over it (see
    /// `TransactionIconLookup.iconURL(for:marker:logoURL:)`).
    private var faviconURL: URL? {
        if let url = TransactionIconLookup.iconURL(for: merchant, marker: p2pMethod, logoURL: plaidLogoURL, cardSuffix: cardSuffix) {
            return url
        }
        guard isBankRow,
              let domain = TransactionIconLookup.bankDomain(for: institutionName) else {
            return nil
        }
        return TransactionIconLookup.faviconURL(forDomain: domain)
    }

    /// The curated domain this logo is keyed by in the platform
    /// layer (Storage file `<domain>.png`). Mirrors faviconURL:
    /// merchant domain first, bank domain for bank rows. Nil when
    /// the merchant is unmapped (monogram) or the icon came from a
    /// curated override with no domain — the disk cache still works
    /// (it is keyed by the favicon URL), only the Storage layer is
    /// skipped.
    /// Plaid logo (owner, Dec 1, 2026): the Storage key stays the
    /// resolved domain (curated domain, or the custom slug for an
    /// owner-uploaded icon) — never the Plaid URL itself. That is
    /// what lets a user-set custom icon win over the Plaid logo:
    /// the Storage layer serves the upload before the loader ever
    /// fetches the Plaid URL. An unmapped merchant has no domain,
    /// so its Plaid logo loads straight from the URL (disk cache
    /// + direct fetch, no Storage layer). A mapped merchant whose
    /// favicon was already seeded in Storage keeps rendering that
    /// seeded copy — the same brand's logo, and the Plaid logo
    /// only ever changes what an UNMAPPED merchant shows.
    /// Audit, Dec 1, 2026: the key is returned ONLY when the
    /// resolved URL actually is that domain's Google favicon.
    /// The old code returned the resolved domain whenever any
    /// icon URL resolved — so for a row whose URL is the Plaid
    /// logo (or a curated override, e.g. HomeGoods' Wikimedia
    /// wordmark), the loader's Storage layer fetched
    /// `<domain>.png` and served THAT file for the Plaid /
    /// override URL instead: the rule-domain favicon shadowed
    /// the Plaid logo, and the override never rendered while
    /// the bucket held the domain file — and the wrong bytes
    /// were then cached on disk under the Plaid / override URL.
    /// A custom slug still returns its key: its URL IS the
    /// Google favicon URL for the slug (which 404s), so the
    /// Storage layer is exactly how the upload resolves.
    private func logoDomain(for url: URL) -> String? {
        if let domain = TransactionIconLookup.resolvedDomain(for: merchant, marker: p2pMethod, cardSuffix: cardSuffix),
           url == TransactionIconLookup.faviconURL(forDomain: domain) {
            return domain
        }
        guard isBankRow else { return nil }
        return TransactionIconLookup.bankDomain(for: institutionName)
    }

    /// The bundled Zelle tile shows when this row is a Zelle
    /// payment AND the owner has not removed the Zelle icon
    /// (Merchant Rules → Remove Icon) — decided once in `body`
    /// from `p2pMethod(for:marker:)`, the single definition, so
    /// the bundled mark and the P2P filter can never disagree.
    /// Otherwise the row falls through to the favicon /
    /// monogram path exactly as before.
    /// The real Zelle mark on the brand-purple tile: the bundled
    /// white Z (Zelle's own logo, `ZelleZ` imageset) centred on
    /// the same tile the monogram fallback uses — same size, same
    /// 10pt corner radius (the outer clip), same 1pt border. The
    /// Z is drawn at 62% of the tile height; the asset carries
    /// ~10px of transparent padding, so the visible glyph lands
    /// at ~60% with ~20% margins top and bottom — the approved
    /// preview (~/workspace/zelle-tile.png).
    private func zelleTile(hex: String?) -> some View {
        ZStack {
            Color(hex: hex ?? "#6d1ed4")
            Image("ZelleZ")
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: size * 0.62 * (421.0 / 698.0), height: size * 0.62, alignment: .center)
        }
    }

    /// The bundled Cash App tile shows when this row is a Cash
    /// App payment AND the owner has not removed the Cash App
    /// icon — decided once in `body`, mirroring the Zelle tile
    /// (owner, Dec 1, 2026).
    /// The real Cash App mark on the flat brand-green tile: the
    /// bundled white $ (Cash App's own logo, `CashApp` imageset)
    /// centred on the same tile the monogram fallback uses. The
    /// asset is 497×698, so the frame keeps its aspect at 62% of
    /// the tile height, exactly like the Zelle tile above.
    private func cashAppTile(hex: String?) -> some View {
        ZStack {
            Color(hex: hex ?? "#00d632")
            Image("CashApp")
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: size * 0.62 * (497.0 / 698.0), height: size * 0.62, alignment: .center)
        }
    }

    /// The aspect-fit size of the loaded logo inside this tile
    /// is computed once in `body` from the loaded image
    /// (`fittedSize` below) — the full logo is visible, never
    /// cropped (owner, Nov 22, 2026).
    /// Aspect-fit size for a source image inside a square tile —
    /// pure math, unit-tested in TransactionIconLookupTests.
    /// A wide source (168×107 in a 40pt tile) becomes 40×25.5;
    /// a square source fills the tile exactly; a tall source
    /// becomes 25.5×40. A fill would return the whole tile for
    /// a wide source — these tests pin fit, not fill. Ships in
    /// build 60 with the HomeGoods high-res override and the
    /// pending-gifts-off-Available rule.
    static func fittedSize(imageSize: CGSize, tileSize: CGFloat) -> CGSize {
        guard imageSize.width > 0, imageSize.height > 0, tileSize > 0 else {
            return CGSize(width: tileSize, height: tileSize)
        }
        let scale = min(tileSize / imageSize.width, tileSize / imageSize.height)
        return CGSize(width: imageSize.width * scale, height: imageSize.height * scale)
    }

    private func monogram(hex: String?) -> some View {
        ZStack {
            monogramBackground(hex: hex)
            // The generic merchant icon: the merchant's initial as a
            // proper icon (rounded bold letter on the soft tile), not
            // a bare grey square (owner, Nov 11, 2026).
            Text(TransactionIconLookup.initial(for: merchant))
                .font(.system(size: size * 0.45, weight: .bold, design: .rounded))
                .foregroundStyle(monogramForeground(hex: hex))
        }
    }

    /// Real brand colour when the map knows one; otherwise the soft
    /// neutral fallback tile — never an invented brand colour.
    private func monogramBackground(hex: String?) -> Color {
        if let hex {
            return Color(hex: hex)
        }
        return Color(hex: TransactionIconLookup.fallbackTileHex)
    }

    /// White initial on a brand colour; dark slate initial on the
    /// soft fallback tile so it stays readable.
    private func monogramForeground(hex: String?) -> Color {
        if hex != nil {
            return .white
        }
        return Color(hex: TransactionIconLookup.fallbackBrandHex)
    }

    /// The brand colour for this row, when the map knows one —
    /// merchant only. Build 53 (owner, Nov 21, 2026): the bank's
    /// brand colour is NOT a fallback — it made an unmapped
    /// merchant's monogram look like a bank brand tile (an Amex-blue
    /// "A" for "Avraham Friedman"). An unmapped merchant gets the
    /// soft neutral tile; a bank row shows the bank logo, so its
    /// tile colour never renders.
    /// Server P2P marker (owner, Nov 29, 2026 — "do it all"): the
    /// marker's brand colour wins — a clean-name Zelle row wears
    /// the bundled Z on the Zelle purple tile (Nov 30, 2026), and
    /// falls back to the purple monogram only when the owner
    /// removed the Zelle icon, instead of the neutral tile.
    private var brandHex: String? {
        TransactionIconLookup.merchantBrandHex(for: merchant, marker: p2pMethod)
    }
}

extension TransactionIconView {
    /// One icon the idle preload should warm: the exact URL the
    /// row will request, keyed by the same Storage domain the
    /// row's load would pass.
    struct IconPreloadTarget: Equatable {
        let url: URL
        let domain: String?
    }

    /// The deduped icon loads for a page of rows (owner, Dec 16,
    /// 2026 — first-switch lag): resolved through a throwaway
    /// `TransactionIconView` per row, so the URL, the Storage
    /// domain and the bundled-tile skip are the row's own
    /// resolution, never a second copy of the rules. The
    /// institution rule mirrors the list's row builder (suffix
    /// "0000" is no institution). Rows that resolve to a
    /// monogram contribute nothing. Pure resolution only — no
    /// load starts here, so tests can pin the target set
    /// without touching the network.
    static func iconPreloadTargets(
        for rows: [Transaction],
        institutionBySuffix: [String: String]
    ) -> [IconPreloadTarget] {
        var seen: Set<URL> = []
        var targets: [IconPreloadTarget] = []
        for row in rows {
            let view = TransactionIconView(
                merchant: row.merchant,
                institutionName: row.cardSuffix == "0000"
                    ? nil : institutionBySuffix[row.cardSuffix],
                isBankRow: row.kind == .transfer || row.kind == .payment,
                p2pMethod: row.p2pMethod,
                plaidLogoURL: row.plaidLogoURL,
                cardSuffix: row.cardSuffix
            )
            guard view.bundledTileMethod == nil,
                  let url = view.faviconURL,
                  seen.insert(url).inserted else { continue }
            targets.append(IconPreloadTarget(url: url, domain: view.logoDomain(for: url)))
        }
        return targets
    }

    /// Warm the shared favicon loader for a page of rows during
    /// Home idle (Dec 16, 2026): before this, every first-page
    /// logo started its disk / Storage / Google load only when
    /// the row first rendered on the first tab switch, and the
    /// batched publish then re-rendered the list in that same
    /// first second. The loader dedupes in-flight and cached
    /// URLs itself, so warming a logo Home already showed is a
    /// no-op. Fire-and-forget, like the row's own load trigger.
    @MainActor
    static func preloadIcons(for rows: [Transaction], institutionBySuffix: [String: String]) {
        for target in iconPreloadTargets(for: rows, institutionBySuffix: institutionBySuffix) {
            FaviconImageLoader.shared.load(target.url, domain: target.domain)
        }
    }
}

/// State label: Posted / Pending / Reversed / Excluded as plain grey
/// text (owner, Nov 17, 2026 — build 42, badge Version A: no pills,
/// no tint). Was a coloured pill (Posted green, Pending amber,
/// Reversed red) — retired with the transaction colour code.
public struct StatePill: View {
    let transaction: Transaction

    public init(_ transaction: Transaction) {
        self.transaction = transaction
    }

    public var body: some View {
        Text(TransactionFormatting.stateWord(for: transaction))
            .font(.system(size: 12, weight: .semibold))
            .foregroundStyle(DesignTokens.muted)
    }
}

