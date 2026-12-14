import XCTest
@testable import OnBudget

/// The merchant-editor Website save gate agrees with the display
/// path (owner, Dec 8, 2026 — Market Maven): the editor refused
/// https://marketmavenmd.com/Baltimore with "That site has no
/// icon we can use" because the site's own favicon files are
/// dead (/favicon.ico 404, declared icon 404), while Google's
/// favicon service returns the real 128×128 logo — and the rows
/// render from Google s2. The gate falls back to s2 after the
/// direct check fails. Only a 2xx s2 response carrying a
/// decodable image counts: s2 answers a 404 WITH a decodable
/// 16×16 globe PNG for a nonexistent domain (build 53, audit
/// C1), so the status decides — a 404 globe body must not pass.
/// These tests stub s2 with URLProtocol, no network.
final class MerchantEditorFaviconTests: XCTestCase {

    /// A 32×32 PNG (decodable by UIImage, at the gate's minimum
    /// icon size) standing in for a real logo body.
    private static let pngData = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAACAAAAAgCAYAAABzenr0AAAALklEQVR4nO3OIQEAAAgDsDciGP31iYGZmF9m208REBAQEBAQEBAQEBAQEBD4DhzuvGCXAQsjywAAAABJRU5ErkJggg==")!

    private final class StubURLProtocol: URLProtocol {
        static var handler: ((URLRequest) -> (statusCode: Int, data: Data))?
        static var lastRequest: URLRequest?
        static var requestedURLs: [String] = []
        static var contentType = "image/png"

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            Self.lastRequest = request
            if let url = request.url { Self.requestedURLs.append(url.absoluteString) }
            guard let handler = Self.handler else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            let (statusCode, data) = handler(request)
            let response = HTTPURLResponse(
                url: request.url!, statusCode: statusCode,
                httpVersion: "HTTP/1.1", headerFields: ["Content-Type": Self.contentType])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        }

        override func stopLoading() {}
    }

    private func stubbedSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: config)
    }

    override func tearDown() {
        StubURLProtocol.handler = nil
        StubURLProtocol.lastRequest = nil
        StubURLProtocol.requestedURLs = []
        StubURLProtocol.contentType = "image/png"
        super.tearDown()
    }

    func testGoogleFavicon200WithImagePasses() async {
        // The Market Maven case: s2 returns 200 with the real
        // logo, so the gate must accept the domain.
        StubURLProtocol.handler = { _ in (200, Self.pngData) }
        let passed = await MerchantEditorViewModel.googleFaviconExists(
            for: "marketmavenmd.com", session: stubbedSession())
        XCTAssertTrue(passed)
        XCTAssertEqual(
            StubURLProtocol.lastRequest?.url?.absoluteString,
            "https://www.google.com/s2/favicons?sz=128&domain=marketmavenmd.com")
    }

    func testGoogleFavicon200WithImagePassesForNoribar() async {
        // Second confirmed case (owner, Dec 8, 2026): noribar.com
        // blocks direct fetching (homepage and /favicon.ico both
        // 403), so the direct check fails — but s2 returns 200
        // with the real red Noribar logo (a JPEG, not the globe),
        // so the fallback must pass the gate. The stub body is
        // the PNG fixture; the code path is identical (UIImage
        // decodes either).
        StubURLProtocol.handler = { _ in (200, Self.pngData) }
        let passed = await MerchantEditorViewModel.googleFaviconExists(
            for: "noribar.com", session: stubbedSession())
        XCTAssertTrue(passed)
        XCTAssertEqual(
            StubURLProtocol.lastRequest?.url?.absoluteString,
            "https://www.google.com/s2/favicons?sz=128&domain=noribar.com")
    }

    func testGoogleFavicon404WithGlobeBodyFails() async {
        // Build 53, audit C1: s2 answers a 404 WITH a decodable
        // 16×16 globe PNG for a nonexistent domain — the status
        // decides, so the globe body must NOT pass the gate.
        StubURLProtocol.handler = { _ in (404, Self.pngData) }
        let passed = await MerchantEditorViewModel.googleFaviconExists(
            for: "no-such-merchant-xyz.com", session: stubbedSession())
        XCTAssertFalse(passed)
    }

    func testGoogleFavicon200WithNonImageFails() async {
        // A 2xx response whose body does not decode as an image
        // is not a usable icon.
        StubURLProtocol.handler = { _ in (200, Data("not an image".utf8)) }
        let passed = await MerchantEditorViewModel.googleFaviconExists(
            for: "example.com", session: stubbedSession())
        XCTAssertFalse(passed)
    }

    // MARK: - Website icon stages (owner, Dec 14, 2026)

    func testOnlyFaviconIcoPasses() async {
        StubURLProtocol.handler = { request in
            request.url?.path == "/favicon.ico" ? (200, Self.pngData) : (404, Data())
        }
        let passed = await MerchantEditorViewModel.websiteHasFavicon(
            "only-ico.example.org", session: stubbedSession())
        XCTAssertTrue(passed)
    }

    func testOnlyAppleTouchIconPasses() async {
        StubURLProtocol.handler = { request in
            request.url?.path == "/apple-touch-icon.png" ? (200, Self.pngData) : (404, Data())
        }
        let passed = await MerchantEditorViewModel.websiteHasFavicon(
            "only-touch.example.org", session: stubbedSession())
        XCTAssertTrue(passed)
    }

    func testWordPressDeclaredIconPasses() async {
        // WordPress site icons live at declared upload paths,
        // case-sensitive, not at the root.
        let html = """
        <html><head>
        <link rel="icon" href="/wp-content/uploads/cropped-Logo-32x32.png" sizes="32x32">
        <link rel="apple-touch-icon" href="/wp-content/uploads/cropped-Logo-180x180.png">
        </head></html>
        """
        StubURLProtocol.handler = { request in
            let path = request.url?.path ?? ""
            if path == "/" { return (200, Data(html.utf8)) }
            if path == "/wp-content/uploads/cropped-Logo-32x32.png" { return (200, Self.pngData) }
            return (404, Data())
        }
        let passed = await MerchantEditorViewModel.websiteHasFavicon(
            "wp-shul.example.org", session: stubbedSession())
        XCTAssertTrue(passed)
        XCTAssertTrue(StubURLProtocol.requestedURLs.contains(
            "https://wp-shul.example.org/wp-content/uploads/cropped-Logo-32x32.png"))
    }

    func testHomepageFailureStillReachesGoogleFallback() async {
        // The rabbitaubsshul.org regression: the site itself
        // refuses direct fetching (403 everywhere), but Google
        // s2 serves the icon — the gate must still pass. The old
        // code returned false at the failed homepage fetch and
        // never reached s2.
        StubURLProtocol.handler = { request in
            request.url?.host == "www.google.com" ? (200, Self.pngData) : (403, Data())
        }
        let passed = await MerchantEditorViewModel.websiteHasFavicon(
            "rabbitaubsshul.org", session: stubbedSession())
        XCTAssertTrue(passed)
    }

    func testWwwOnlySitePasses() async {
        StubURLProtocol.handler = { request in
            (request.url?.host == "www.www-only.example.org"
                && request.url?.path == "/favicon.ico")
                ? (200, Self.pngData) : (404, Data())
        }
        let passed = await MerchantEditorViewModel.websiteHasFavicon(
            "www-only.example.org", session: stubbedSession())
        XCTAssertTrue(passed)
    }

    func testNoIconAnywhereFails() async {
        StubURLProtocol.handler = { request in
            // s2's 404 globe body included: status decides.
            (404, Self.pngData)
        }
        let passed = await MerchantEditorViewModel.websiteHasFavicon(
            "no-icon.example.org", session: stubbedSession())
        XCTAssertFalse(passed)
    }

    func testHTMLErrorPageAtFaviconPathFails() async {
        StubURLProtocol.contentType = "text/html"
        StubURLProtocol.handler = { request in
            request.url?.path == "/favicon.ico"
                ? (200, Data("<html>not found</html>".utf8)) : (404, Data())
        }
        let passed = await MerchantEditorViewModel.websiteHasFavicon(
            "html-error.example.org", session: stubbedSession())
        XCTAssertFalse(passed)
    }

    func testDeclaredIconURLsParsing() {
        let html = """
        <link href=/Icons/Fav.PNG rel=icon>
        <meta property="og:image" content="https://cdn.example.org/og.png?a=1&amp;b=2">
        <meta name="msapplication-TileImage" content="/tile.png">
        <link rel="stylesheet" href="/icon.css">
        """
        let urls = MerchantEditorViewModel.declaredIconURLs(
            inHTML: html, pageURL: URL(string: "https://example.org/")!)
        XCTAssertEqual(urls.map(\.absoluteString), [
            "https://example.org/Icons/Fav.PNG",
            "https://cdn.example.org/og.png?a=1&b=2",
            "https://example.org/tile.png",
        ])
    }
}
