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

    /// A 1×1 transparent PNG (decodable by UIImage) standing in
    /// for a real s2 logo body.
    private static let pngData = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==")!

    private final class StubURLProtocol: URLProtocol {
        static var handler: ((URLRequest) -> (statusCode: Int, data: Data))?
        static var lastRequest: URLRequest?

        override class func canInit(with request: URLRequest) -> Bool { true }
        override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

        override func startLoading() {
            Self.lastRequest = request
            guard let handler = Self.handler else {
                client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
                return
            }
            let (statusCode, data) = handler(request)
            let response = HTTPURLResponse(
                url: request.url!, statusCode: statusCode,
                httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "image/png"])!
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
}
