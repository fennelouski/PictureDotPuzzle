import Foundation
import ImageIO
import XCTest
@testable import CirclesContent

/// Serves canned replies so no test touches the network. The table never changes, so tests can share it.
final class StubProtocol: URLProtocol {
    struct Reply {
        var status = 200
        var headers: [String: String] = [:]
        var body = Data()
        /// When set, the stub reports a real redirect to the session instead of answering.
        var redirect: String?
    }

    static let png = pngData()
    static let bigJPEG = Data([0xFF, 0xD8, 0xFF, 0xE0]) + Data((0..<300_000).map { UInt8(truncatingIfNeeded: $0) })
    static let page = Data("""
        <!DOCTYPE html><html><head><title>Cat</title>
        <meta name="twitter:image" content="https://site.test/wrong.png">
        <meta content='/img/cat.png?a=1&amp;b=2' property='og:image'>
        </head><body><img src="/also-wrong.png"></body></html>
        """.utf8)

    static let routes: [String: Reply] = [
        "https://site.test/cat.png": Reply(headers: ["Content-Type": "text/html"], body: png),
        "https://site.test/page": Reply(headers: ["Content-Type": "text/html; charset=utf-8"], body: page),
        "https://site.test/img/cat.png?a=1&b=2": Reply(headers: ["Content-Type": "application/octet-stream"], body: png),
        // No Content-Type: the body alone says this is a page.
        "https://site.test/untyped": Reply(body: page),
        "https://site.test/loop": Reply(body: Data(#"<html><meta property="og:image" content="/page"></html>"#.utf8)),
        "https://site.test/empty-page": Reply(headers: ["Content-Type": "text/html"], body: Data("<html><body>No pictures</body></html>".utf8)),
        "https://site.test/private-image": Reply(body: Data(#"<html><meta property="og:image" content="http://192.168.1.10/cam.jpg"></html>"#.utf8)),
        "https://site.test/long-page": Reply(headers: ["Content-Type": "text/html"],
                                             body: Data(#"<html><meta property="og:image" content="/cat.png">"#.utf8) + Data(repeating: 0x20, count: 2_000_000)),
        "https://site.test/data.json": Reply(headers: ["Content-Type": "image/png"], body: Data(#"{"image": false}"#.utf8)),
        "https://site.test/empty": Reply(),
        "https://site.test/missing": Reply(status: 404, body: Data("<html>gone</html>".utf8)),
        "https://site.test/hop": Reply(status: 302, headers: ["Location": "http://127.0.0.1/secret.png"]),
        "https://site.test/declared-big.jpg": Reply(headers: ["Content-Length": "\(bigJPEG.count)"], body: bigJPEG),
        "https://site.test/streamed-big.jpg": Reply(body: bigJPEG),
        "https://site.test/moved": Reply(redirect: "https://up.test/a.png"),
        "https://site.test/moved-inside": Reply(redirect: "https://10.0.0.5/a.png"),
        "https://site.test/moved-down": Reply(redirect: "http://plain.test/a.png"),
        "https://up.test/a.png": Reply(body: png),
        "http://plain.test/a.png": Reply(body: png),
        "https://10.0.0.5/a.png": Reply(body: png),
        "https://localhost/a.png": Reply(body: png),
    ]

    static func fetcher() -> RemoteImageFetcher {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubProtocol.self]
        // A stub that never answers should fail a test fast, not after the default minute.
        config.timeoutIntervalForRequest = 5
        return RemoteImageFetcher(session: URLSession(configuration: config))
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url, let reply = Self.routes[url.absoluteString],
              let response = HTTPURLResponse(url: url, statusCode: reply.status, httpVersion: "HTTP/1.1", headerFields: reply.headers) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        if let target = reply.redirect.flatMap(URL.init(string:)),
           let moved = HTTPURLResponse(url: url, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: ["Location": target.absoluteString]) {
            client?.urlProtocol(self, wasRedirectedTo: URLRequest(url: target), redirectResponse: moved)
            // A followed redirect stops this load and ignores the rest. A refused one needs the 302
            // delivered as the answer, the way the real HTTP loader does, or the task never ends.
            client?.urlProtocol(self, didReceive: moved, cacheStoragePolicy: .notAllowed)
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        // Deliver in pieces, the way a real download arrives.
        for start in stride(from: 0, to: reply.body.count, by: 16_384) {
            client?.urlProtocol(self, didLoad: reply.body.subdata(in: start..<min(start + 16_384, reply.body.count)))
        }
        client?.urlProtocolDidFinishLoading(self)
    }
}

final class RemoteImageFetcherTests: XCTestCase {
    private let fetcher = StubProtocol.fetcher()
    private let base = URL(string: "https://example.com/news/story.html")!

    private func url(_ text: String) -> URL { URL(string: text)! }

    private func assertFails(_ expected: RemoteImageError, _ link: String, maxBytes: Int = 40 << 20, allowInsecure: Bool = false,
                             file: StaticString = #filePath, line: UInt = #line) async {
        do {
            let image = try await fetcher.fetch(url(link), maxBytes: maxBytes, allowInsecure: allowInsecure)
            XCTFail("expected \(expected), got \(image.data.count) bytes from \(image.finalURL)", file: file, line: line)
        } catch {
            XCTAssertEqual(error as? RemoteImageError, expected, "\(error)", file: file, line: line)
        }
    }

    // MARK: Page parsing

    func testExtractPrefersOpenGraphInTheDocumentedOrder() {
        let html = """
            <html><head>
            <link rel="image_src" href="/link.jpg">
            <meta name="twitter:image:src" content="/twitter-src.jpg">
            <meta name="twitter:image" content="/twitter.jpg">
            <meta property="og:image" content="/og.jpg">
            <meta property="og:image:secure_url" content="https://cdn.example.com/secure.jpg">
            </head><body><img src="/body.jpg"></body></html>
            """
        func extract(dropping lines: [String]) -> String? {
            let kept = html.split(separator: "\n").filter { line in !lines.contains { line.contains($0) } }.joined(separator: "\n")
            return RemoteImageFetcher.extractImageURL(fromHTML: kept, baseURL: base)?.absoluteString
        }
        XCTAssertEqual(extract(dropping: []), "https://cdn.example.com/secure.jpg")
        XCTAssertEqual(extract(dropping: ["secure_url"]), "https://example.com/og.jpg")
        XCTAssertEqual(extract(dropping: ["og:image"]), "https://example.com/twitter.jpg")
        XCTAssertEqual(extract(dropping: ["og:image", "\"twitter:image\""]), "https://example.com/twitter-src.jpg")
        XCTAssertEqual(extract(dropping: ["og:image", "twitter:image"]), "https://example.com/link.jpg")
        XCTAssertEqual(extract(dropping: ["og:image", "twitter:image", "image_src"]), "https://example.com/body.jpg")
        XCTAssertNil(extract(dropping: ["og:image", "twitter:image", "image_src", "<img"]))
    }

    func testExtractHandlesQuotesOrderCaseEntitiesAndRelativeLinks() {
        let cases: [(html: String, expected: String?)] = [
            ("<meta property='og:image' content='pic.jpg?w=1&amp;h=2'>", "https://example.com/news/pic.jpg?w=1&h=2"),
            ("<META CONTENT=\"../up.png\" PROPERTY=\"OG:IMAGE\" />", "https://example.com/up.png"),
            ("<meta property=og:image content=/bare.gif>", "https://example.com/bare.gif"),
            ("<meta  property = \"og:image\"\n   content = \"//cdn.example.org/p.webp\" >", "https://cdn.example.org/p.webp"),
            ("<meta property=\"og:image\" content=\"https://a.test/x.jpg?a=1&#38;b=2&#x26;c=3&quot;\">", "https://a.test/x.jpg?a=1&b=2&c=3%22"),
            ("<meta property=\"og:image\" content=\"  https://a.test/spaced.jpg \n\">", "https://a.test/spaced.jpg"),
            ("<meta content=\"a > b\" name=\"description\"><meta property=\"og:image\" content=\"/after.jpg\">", "https://example.com/after.jpg"),
            ("<link href='/l.png' rel='icon image_src'>", "https://example.com/l.png"),
            ("<link rel=\"stylesheet\" href=\"/style.css\">", nil),
            // Unusable candidates are skipped in favor of the next one.
            ("<meta property=\"og:image\" content=\"javascript:alert(1)\"><meta name=\"twitter:image\" content=\"/t.jpg\">", "https://example.com/t.jpg"),
            ("<meta property=\"og:image\" content=\"\"><img src=\"/fallback.jpg\">", "https://example.com/fallback.jpg"),
            ("<meta property=\"og:image\" content=\"data:image/png;base64,AAAA\">", nil),
            ("<metadata property=\"og:image\" content=\"/not-meta.jpg\">", nil),
            ("", nil),
        ]
        for (html, expected) in cases {
            XCTAssertEqual(RemoteImageFetcher.extractImageURL(fromHTML: html, baseURL: base)?.absoluteString, expected, html)
        }
    }

    func testExtractSkipsSmallAndUnusableImages() {
        let html = """
            <img src="data:image/gif;base64,R0lGOD">
            <img src="/pixel.gif" width="1" height="1">
            <img src="/logo.svg?v=2">
            <img src="">
            <img width=120 src="/thumb.jpg">
            <img src='/hero.jpg' width="100%" height="480px" alt="a > b">
            <img src="/later.jpg">
            """
        XCTAssertEqual(RemoteImageFetcher.extractImageURL(fromHTML: html, baseURL: base)?.absoluteString, "https://example.com/hero.jpg")
        XCTAssertEqual(RemoteImageFetcher.extractImageURL(fromHTML: "<img data-src=\"lazy.jpg\">", baseURL: base)?.absoluteString,
                       "https://example.com/news/lazy.jpg")
    }

    func testExtractSurvivesBrokenAndHostileMarkup() {
        for html in ["<", "<meta", "<img src=", "<img src=\"unterminated", "<meta property='og:image' content=", "<<<>>>", "<img =x>", "<img / / >",
                     "<meta property=\"og:image\" content=\"http://[bad\">", "\u{0}<img\u{0}src=\u{0}>"] {
            _ = RemoteImageFetcher.extractImageURL(fromHTML: html, baseURL: base)
        }
        XCTAssertEqual(RemoteImageFetcher.extractImageURL(fromHTML: "<img src=\"/open.jpg", baseURL: base)?.absoluteString, "https://example.com/open.jpg")
        // Half a megabyte of unclosed tags must stay linear.
        let started = Date()
        XCTAssertNil(RemoteImageFetcher.extractImageURL(fromHTML: String(repeating: "<img \"<img '", count: 45_000), baseURL: base))
        XCTAssertNil(RemoteImageFetcher.extractImageURL(fromHTML: String(repeating: "<img ", count: 100_000), baseURL: base))
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
    }

    func testEntityDecodingIsSinglePass() {
        XCTAssertEqual(RemoteImageFetcher.decodeEntities("a&amp;b&lt;c&gt;d&quot;e&apos;f&#39;g&#x2F;h"), "a&b<c>d\"e'f'g/h")
        XCTAssertEqual(RemoteImageFetcher.decodeEntities("&amp;lt; &amp;#39; &unknown; & &#xZZ; &#99999999999; &"), "&lt; &#39; &unknown; & &#xZZ; &#99999999999; &")
        XCTAssertEqual(RemoteImageFetcher.decodeEntities("no entities"), "no entities")
    }

    func testLinksFindsWebLinksOnly() {
        let text = "Look at https://example.com/a.png and http://foo.org/x?y=1, mail me@example.com or ftp://files.test/z. Again: https://example.com/a.png"
        XCTAssertEqual(RemoteImageFetcher.links(in: text).map(\.absoluteString), ["https://example.com/a.png", "http://foo.org/x?y=1"])
        XCTAssertEqual(RemoteImageFetcher.links(in: "no links here"), [])
        XCTAssertEqual(RemoteImageFetcher.links(in: ""), [])
    }

    // MARK: Sniffing

    func testSniffRecognizesImageFormatsByMagicNumber() {
        func ftyp(_ major: String, _ compatible: [String] = []) -> Data {
            let size = UInt32(16 + 4 * compatible.count)
            return Data([UInt8(size >> 24), UInt8(size >> 16 & 0xFF), UInt8(size >> 8 & 0xFF), UInt8(size & 0xFF)])
                + Data("ftyp\(major)".utf8) + Data([0, 0, 0, 0]) + Data(compatible.joined().utf8) + Data("moov....".utf8)
        }
        let cases: [(Data, String?)] = [
            (Data([0xFF, 0xD8, 0xFF, 0xE1, 0, 0]), "image/jpeg"),
            (StubProtocol.png, "image/png"),
            (Data("GIF89a....".utf8), "image/gif"),
            (Data("GIF87a....".utf8), "image/gif"),
            (Data("RIFF\u{1}\u{2}\u{3}\u{4}WEBPVP8 ".utf8), "image/webp"),
            (Data("RIFF\u{1}\u{2}\u{3}\u{4}WAVEfmt ".utf8), nil),
            (Data([0x49, 0x49, 0x2A, 0x00, 8, 0]), "image/tiff"),
            (Data([0x4D, 0x4D, 0x00, 0x2A, 0, 8]), "image/tiff"),
            (Data("BM".utf8) + Data(repeating: 0, count: 12) + Data([40, 0, 0, 0, 1, 0]), "image/bmp"),
            (Data("BMW makes cars, not bitmaps".utf8), nil),
            (ftyp("heic", ["mif1", "heic"]), "image/heic"),
            (ftyp("mif1", ["mif1", "heic"]), "image/heic"),
            (ftyp("mif1", ["miaf"]), "image/heif"),
            (ftyp("avif", ["avif", "mif1", "miaf"]), "image/avif"),
            (ftyp("mif1", ["avif", "miaf"]), "image/avif"),
            (ftyp("isom", ["isom", "iso2", "avc1", "mp41"]), nil),
            (ftyp("qt  "), nil),
            // Brands past the end of the ftyp box do not count.
            (ftyp("isom") + Data("avif".utf8), nil),
            (Data("<html><body>hi</body></html>".utf8), nil),
            (Data([0xFF, 0xD8]), nil),
            (Data("....ftyp".utf8), nil),
            (Data(), nil),
        ]
        for (data, expected) in cases {
            XCTAssertEqual(RemoteImageFetcher.imageMIMEType(for: data), expected, "\(Array(data.prefix(16)))")
        }
        XCTAssertTrue(RemoteImageFetcher.looksLikeHTML(Array("\u{FEFF}  \n<!DOCTYPE HTML><html>".utf8)))
        XCTAssertTrue(RemoteImageFetcher.looksLikeHTML(Array("<HTML lang=en>".utf8)))
        XCTAssertFalse(RemoteImageFetcher.looksLikeHTML(Array("{\"a\": 1}".utf8)))
    }

    // MARK: Addresses

    func testBlocksLocalAndPrivateHosts() {
        let blocked = ["localhost", "LOCALHOST", "localhost.", "printer.local", "api.localhost", "db.internal", "",
                       "127.0.0.1", "127.255.255.254", "127.1", "2130706433", "0x7f.0.0.1", "0177.0.0.1", "0.0.0.0",
                       "10.1.2.3", "172.16.0.1", "172.31.255.255", "192.168.1.1", "169.254.169.254",
                       "::1", "[::1]", "::", "fc00::1", "fd12:3456:789a::1", "fe80::1", "fe80::1%en0", "febf::1",
                       "::ffff:192.168.0.1", "::ffff:7f00:1", "::127.0.0.1", "::a00:1"]
        for host in blocked { XCTAssertTrue(RemoteImageFetcher.isBlockedHost(host), host) }
        let allowed = ["example.com", "local.example.com", "mylocal", "localhost.example.com", "8.8.8.8", "11.0.0.1",
                       "172.15.0.1", "172.32.0.1", "192.169.0.1", "169.253.1.1", "126.255.255.255", "128.0.0.1",
                       "2001:4860:4860::8888", "fec0::1", "::ffff:8.8.8.8", "::8.8.8.8", "::fffe:127.0.0.1", "1.2.3.4.5", "10.example.com"]
        for host in allowed { XCTAssertFalse(RemoteImageFetcher.isBlockedHost(host), host) }
    }

    func testValidateAndUpgrade() {
        func error(_ link: String) -> RemoteImageError? {
            do { try RemoteImageFetcher.validate(url(link)); return nil } catch { return error as? RemoteImageError }
        }
        XCTAssertNil(error("https://example.com/a.png"))
        XCTAssertNil(error("HTTP://Example.COM/a.png"))
        for link in ["ftp://example.com/a.png", "file:///etc/passwd", "javascript:alert(1)", "https:///nohost", "mailto:a@b.c", "a.png"] {
            XCTAssertEqual(error(link), .unsupportedLink, link)
        }
        for link in ["http://192.168.0.1/a", "https://[::1]/a", "https://user@127.0.0.1:8443/a", "https://LOCALHOST/a", "https://%31%32%37.0.0.1/a"] {
            XCTAssertEqual(error(link), .blockedAddress, link)
        }
        XCTAssertEqual(RemoteImageFetcher.upgraded(url("http://example.com:80/a?b=1#c")).absoluteString, "https://example.com/a?b=1#c")
        XCTAssertEqual(RemoteImageFetcher.upgraded(url("http://example.com:8080/a")).absoluteString, "https://example.com:8080/a")
    }

    func testCredentialedURLIsRefusedBeforeTransport() async {
        // No matching URLProtocol route; .unsupportedLink proves validation rejects it before fetch.
        for link in ["https://name:password@example.com/a.png", "https://name@example.com/a.png",
                     "https://name%40other.example@example.com/a.png", "https://@example.com/a.png"] {
            await assertFails(.unsupportedLink, link)
        }
        // Preserve ordinary query parameters and escaped @ signs in the path.
        XCTAssertNoThrow(try RemoteImageFetcher.validate(url("https://example.com/a%40b.png?name=user%40site.example")))
    }

    func testRedirectGuardRefusesUnsafeHops() throws {
        let task = URLSession.shared.dataTask(with: url("https://site.test/"))
        let response = try XCTUnwrap(HTTPURLResponse(url: url("https://site.test/"), statusCode: 302, httpVersion: nil, headerFields: nil))
        func follows(_ link: String, allowInsecure: Bool = false) -> Bool {
            var result: URLRequest?
            RemoteImageFetcher.RedirectGuard(allowInsecure: allowInsecure)
                .urlSession(.shared, task: task, willPerformHTTPRedirection: response, newRequest: URLRequest(url: url(link))) { result = $0 }
            return result != nil
        }
        XCTAssertTrue(follows("https://cdn.site.test/a.png"))
        XCTAssertFalse(follows("https://name:password@cdn.site.test/a.png"))
        XCTAssertFalse(follows("https://127.0.0.1/a.png"))
        XCTAssertFalse(follows("https://[fe80::1]/a.png"))
        XCTAssertFalse(follows("file:///etc/passwd"))
        XCTAssertFalse(follows("http://cdn.site.test/a.png"), "no silent downgrade")
        XCTAssertTrue(follows("http://cdn.site.test/a.png", allowInsecure: true))
        XCTAssertFalse(follows("http://10.0.0.1/a.png", allowInsecure: true))
    }

    func testRedirectsAreFollowedOnlyToSafePlaces() async throws {
        let moved = try await fetcher.fetch(url("https://site.test/moved"))
        XCTAssertEqual(moved.finalURL.absoluteString, "https://up.test/a.png")
        XCTAssertEqual(moved.data, StubProtocol.png)
        await assertFails(.blockedAddress, "https://site.test/moved-inside")
        await assertFails(.unsupportedLink, "https://site.test/moved-down")
        let allowed = try await fetcher.fetch(url("https://site.test/moved-down"), allowInsecure: true)
        XCTAssertEqual(allowed.finalURL.absoluteString, "http://plain.test/a.png")
    }

    // MARK: data: URLs

    func testDataURLs() async throws {
        let png = StubProtocol.png, encoded = png.base64EncodedString()
        let image = try await fetcher.fetch(url("data:image/png;base64,\(encoded)"))
        XCTAssertEqual(image.data, png)
        XCTAssertEqual(image.mimeType, "image/png")
        XCTAssertEqual(image.finalURL.scheme, "data")

        // The declared type is ignored and percent-encoding is undone.
        let escaped = encoded.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!
        let lying = try await fetcher.fetch(url("DATA:text/plain;charset=x;BASE64,\(escaped)"))
        XCTAssertEqual(lying.data, png)
        XCTAssertEqual(lying.mimeType, "image/png")

        await assertFails(.tooLarge, "data:image/png;base64,\(encoded)", maxBytes: png.count - 1)
        await assertFails(.tooLarge, "data:image/png;base64,\(String(repeating: "A", count: 4000))", maxBytes: 100)
        await assertFails(.notAnImage, "data:image/png;base64,\(Data("just text".utf8).base64EncodedString())")
        await assertFails(.notAnImage, "data:image/png;base64,")
        await assertFails(.unsupportedLink, "data:image/svg+xml,%3Csvg%3E%3C/svg%3E")
        await assertFails(.unsupportedLink, "data:nothing")
        let exact = try await fetcher.fetch(url("data:;base64,\(encoded)"), maxBytes: png.count)
        XCTAssertEqual(exact.data.count, png.count)
    }

    // MARK: Downloads through the stub

    func testFetchesAnImageAndIgnoresTheDeclaredType() async throws {
        let image = try await fetcher.fetch(url("https://site.test/cat.png"))
        XCTAssertEqual(image.data, StubProtocol.png)
        XCTAssertEqual(image.mimeType, "image/png")
        XCTAssertEqual(image.finalURL.absoluteString, "https://site.test/cat.png")
        // The bytes are a real, decodable picture.
        let source = try XCTUnwrap(CGImageSourceCreateWithData(image.data as CFData, nil))
        XCTAssertEqual(CGImageSourceCreateImageAtIndex(source, 0, nil)?.width, 4)
    }

    func testFollowsAPageToItsImageOnce() async throws {
        for page in ["https://site.test/page", "https://site.test/untyped", "https://site.test/long-page"] {
            let image = try await fetcher.fetch(url(page))
            XCTAssertEqual(image.data, StubProtocol.png, page)
            XCTAssertEqual(image.mimeType, "image/png", page)
            XCTAssertEqual(image.finalURL.host, "site.test", page)
            XCTAssertTrue(image.finalURL.path.hasSuffix("cat.png"), page)
        }
        let resolved = try await fetcher.fetch(url("https://site.test/page"))
        XCTAssertEqual(resolved.finalURL.absoluteString, "https://site.test/img/cat.png?a=1&b=2")
        // A page that points at another page is not chased.
        await assertFails(.notAnImage, "https://site.test/loop")
        await assertFails(.notAnImage, "https://site.test/empty-page")
        await assertFails(.blockedAddress, "https://site.test/private-image")
    }

    func testRejectsWhatIsNotAnImage() async {
        await assertFails(.notAnImage, "https://site.test/data.json")
        await assertFails(.notAnImage, "https://site.test/empty")
        await assertFails(.network(status: 404), "https://site.test/missing")
        await assertFails(.network(status: nil), "https://site.test/no-such-route")
        await assertFails(.unsupportedLink, "ftp://site.test/cat.png")
        await assertFails(.blockedAddress, "https://site.test/hop")
        // These hosts have working routes in the stub, so only the blocklist can stop them.
        await assertFails(.blockedAddress, "https://10.0.0.5/a.png")
        await assertFails(.blockedAddress, "http://localhost/a.png", allowInsecure: true)
    }

    func testStopsAtTheSizeCap() async throws {
        await assertFails(.tooLarge, "https://site.test/declared-big.jpg", maxBytes: 100_000)
        await assertFails(.tooLarge, "https://site.test/streamed-big.jpg", maxBytes: 100_000)
        await assertFails(.tooLarge, "https://site.test/streamed-big.jpg", maxBytes: 100)
        await assertFails(.tooLarge, "https://site.test/streamed-big.jpg", maxBytes: StubProtocol.bigJPEG.count - 1)
        let whole = try await fetcher.fetch(url("https://site.test/streamed-big.jpg"), maxBytes: StubProtocol.bigJPEG.count)
        XCTAssertEqual(whole.data, StubProtocol.bigJPEG)
        XCTAssertEqual(whole.mimeType, "image/jpeg")
    }

    func testUpgradesToHTTPSAndFallsBackOnlyWhenAllowed() async throws {
        let upgraded = try await fetcher.fetch(url("http://up.test/a.png"))
        XCTAssertEqual(upgraded.finalURL.absoluteString, "https://up.test/a.png")
        // plain.test only answers over http.
        await assertFails(.network(status: nil), "http://plain.test/a.png")
        let insecure = try await fetcher.fetch(url("http://plain.test/a.png"), allowInsecure: true)
        XCTAssertEqual(insecure.finalURL.absoluteString, "http://plain.test/a.png")
        XCTAssertEqual(insecure.data, StubProtocol.png)
        // An https link is never downgraded.
        await assertFails(.network(status: nil), "https://plain.test/a.png", allowInsecure: true)
    }

    func testErrorsReadAsShortPlainSentences() {
        let all: [RemoteImageError] = [.notAnImage, .tooLarge, .unsupportedLink, .blockedAddress, .network(status: nil), .network(status: 503)]
        let messages = all.map(\.localizedDescription)
        XCTAssertEqual(Set(messages).count, all.count)
        for message in messages {
            XCTAssertTrue(message.hasSuffix(".") && message.count < 60 && !message.contains("—"), message)
        }
        XCTAssertTrue(messages[5].contains("503"))
    }
}
