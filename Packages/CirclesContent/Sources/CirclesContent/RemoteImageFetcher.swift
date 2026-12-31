import Foundation

/// A downloaded image whose bytes passed magic-number sniffing.
public struct FetchedImage: Sendable, Equatable {
    public let data: Data
    /// Where the bytes came from after redirects and page lookups.
    public let finalURL: URL
    /// Sniffed from the bytes, never taken from the server.
    public let mimeType: String?

    public init(data: Data, finalURL: URL, mimeType: String?) {
        self.data = data
        self.finalURL = finalURL
        self.mimeType = mimeType
    }
}

/// Why a link could not be turned into an image.
public enum RemoteImageError: Error, LocalizedError, Equatable, Sendable {
    case notAnImage
    case tooLarge
    case unsupportedLink
    case blockedAddress
    /// A transport failure (nil status) or an HTTP error status.
    case network(status: Int?)

    public var errorDescription: String? {
        switch self {
        case .notAnImage: return String(localized: "That link does not lead to an image.")
        case .tooLarge: return String(localized: "That image is too large.")
        case .unsupportedLink: return String(localized: "That kind of link is not supported.")
        case .blockedAddress: return String(localized: "That address is not allowed.")
        case .network(nil): return String(localized: "Could not load the image. Check your connection.")
        case let .network(status?): return "HTTP \(status) · " + String(localized: "This picture could not be opened.")
        }
    }
}

/// Downloads an image from a link someone shared. Treats the link, the server and the bytes as untrusted.
public final class RemoteImageFetcher: Sendable {
    private let session: URLSession

    /// Uses a private session: ephemeral, 20 second request timeout, no cookies, no cache.
    public convenience init() {
        self.init(session: Self.privateSession)
    }

    /// Uses the given session. Meant for tests and custom configurations.
    public init(session: URLSession) {
        self.session = session
    }

    private static let privateSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 120
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.urlCredentialStorage = nil
        return URLSession(configuration: config)
    }()

    /// Fetches the image at `url`, or the main image of the web page at `url`.
    ///
    /// Accepts https, http (tried as https first, plain http only when `allowInsecure` is true) and
    /// base64 `data:` URLs. Downloads stop at `maxBytes`. A page is followed to its image once, never further.
    /// Throws `RemoteImageError`, or `CancellationError` when the task is cancelled.
    public func fetch(_ url: URL, maxBytes: Int = 40 * 1024 * 1024, allowInsecure: Bool = false) async throws -> FetchedImage {
        if url.scheme?.lowercased() == "data" {
            return try Self.decodeDataURL(url, maxBytes: maxBytes)
        }
        switch try await load(url, maxBytes: maxBytes, allowInsecure: allowInsecure) {
        case let .image(image):
            return image
        case let .page(html, pageURL):
            guard let imageURL = Self.extractImageURL(fromHTML: html, baseURL: pageURL),
                  case let .image(image) = try await load(imageURL, maxBytes: maxBytes, allowInsecure: allowInsecure)
            else { throw RemoteImageError.notAnImage }
            return image
        }
    }

    /// The http and https links in a piece of shared text, in order, without duplicates.
    public static func links(in text: String) -> [URL] {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return [] }
        let text = String(text.prefix(20_000))
        var seen = Set<URL>()
        return detector.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .compactMap(\.url)
            .filter { isWeb($0) && seen.insert($0).inserted }
    }

    /// The best image a web page offers: og:image:secure_url, og:image, twitter:image, twitter:image:src,
    /// link rel image_src, then the first img that is not declared small. Relative links resolve against `baseURL`.
    public static func extractImageURL(fromHTML html: String, baseURL: URL) -> URL? {
        var meta: [String: String] = [:], linked: [String] = [], images: [String] = []
        scanTags(html) { name, attributes in
            switch name {
            case "meta":
                if let key = (attributes["property"] ?? attributes["name"])?.lowercased(),
                   let content = attributes["content"], meta[key] == nil {
                    meta[key] = content
                }
            case "link":
                if let href = attributes["href"],
                   attributes["rel"]?.lowercased().split(separator: " ").contains("image_src") == true {
                    linked.append(href)
                }
            default:
                /// A declared size in pixels. Percentages and missing values are unknown.
                func pixels(_ key: String) -> Int? {
                    guard let value = attributes[key], !value.contains("%") else { return nil }
                    return Int(value.prefix { ("0"..."9").contains($0) })
                }
                guard images.count < 50, let source = attributes["src"] ?? attributes["data-src"],
                      !source.lowercased().hasPrefix("data:"),
                      !source.lowercased().prefix(while: { $0 != "?" }).hasSuffix(".svg"),
                      pixels("width").map({ $0 >= 200 }) ?? true, pixels("height").map({ $0 >= 200 }) ?? true
                else { return }
                images.append(source)
            }
        }
        let preferred = ["og:image:secure_url", "og:image", "og:image:url", "twitter:image", "twitter:image:src"].compactMap { meta[$0] }
        for candidate in preferred + linked + images {
            let text = decodeEntities(candidate).trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty, text.utf8.count <= 4096,
               let url = URL(string: text, relativeTo: baseURL)?.absoluteURL, isWeb(url), url.host?.isEmpty == false {
                return url
            }
        }
        return nil
    }

    /// The image type the bytes start with ("image/jpeg", "image/png", "image/gif", "image/webp", "image/heic",
    /// "image/heif", "image/avif", "image/tiff", "image/bmp"), or nil when they are not a supported image.
    public static func imageMIMEType(for data: Data) -> String? {
        sniff([UInt8](data.prefix(64)))
    }

    // MARK: - Loading

    private enum Payload {
        case image(FetchedImage)
        case page(html: String, url: URL)
    }

    /// How much of a web page is read while looking for its image.
    static let maxPageBytes = 512 * 1024

    private func load(_ url: URL, maxBytes: Int, allowInsecure: Bool) async throws -> Payload {
        try Self.validate(url)
        guard url.scheme?.lowercased() == "http" else {
            return try await get(url, maxBytes: maxBytes, allowInsecure: allowInsecure)
        }
        do {
            return try await get(Self.upgraded(url), maxBytes: maxBytes, allowInsecure: allowInsecure)
        } catch RemoteImageError.network where allowInsecure {
            return try await get(url, maxBytes: maxBytes, allowInsecure: true)
        }
    }

    private func get(_ url: URL, maxBytes: Int, allowInsecure: Bool) async throws -> Payload {
        var request = URLRequest(url: url)
        request.setValue("image/*,text/html;q=0.9,*/*;q=0.5", forHTTPHeaderField: "Accept")
        do {
            let (bytes, response) = try await session.bytes(for: request, delegate: RedirectGuard(allowInsecure: allowInsecure))
            guard let http = response as? HTTPURLResponse else { throw RemoteImageError.unsupportedLink }
            if (300..<400).contains(http.statusCode) {
                // The redirect guard refused the next hop. Say why.
                if let location = http.value(forHTTPHeaderField: "Location"), let next = URL(string: location, relativeTo: url) {
                    try Self.validate(next.absoluteURL)
                }
                throw RemoteImageError.unsupportedLink
            }
            guard (200..<300).contains(http.statusCode) else { throw RemoteImageError.network(status: http.statusCode) }
            let declaredPage = ["text/html", "application/xhtml"].contains { type in
                http.value(forHTTPHeaderField: "Content-Type")?.lowercased().contains(type) == true
            }
            if !declaredPage, http.expectedContentLength > Int64(maxBytes) { throw RemoteImageError.tooLarge }

            // ponytail: one byte at a time, fine for photos. Move to a data delegate if profiling says so.
            var buffer: [UInt8] = []
            buffer.reserveCapacity(max(0, min(Int(clamping: http.expectedContentLength), maxBytes, 8 << 20)))
            var mimeType: String?, isPage = false, sniffed = false
            /// Decides what the body is from its first bytes. The server's Content-Type only breaks ties.
            func classify() throws {
                sniffed = true
                mimeType = Self.sniff(buffer)
                isPage = mimeType == nil && (declaredPage || Self.looksLikeHTML(buffer))
                if mimeType == nil, !isPage { throw RemoteImageError.notAnImage }
            }
            for try await byte in bytes {
                buffer.append(byte)
                if !sniffed, buffer.count == 512 { try classify() }
                if isPage {
                    if buffer.count >= Self.maxPageBytes { break }
                } else if buffer.count > maxBytes {
                    throw RemoteImageError.tooLarge
                }
            }
            if !sniffed { try classify() }
            let finalURL = http.url ?? url
            return isPage ? .page(html: String(decoding: buffer, as: UTF8.self), url: finalURL)
                : .image(FetchedImage(data: Data(buffer), finalURL: finalURL, mimeType: mimeType))
        } catch let error as URLError {
            if error.code == .cancelled { throw CancellationError() }
            throw RemoteImageError.network(status: nil)
        }
    }

    // MARK: - Link checks

    private static func isWeb(_ url: URL) -> Bool {
        ["http", "https"].contains(url.scheme?.lowercased() ?? "")
    }

    /// Throws unless the URL is http or https with a host that is not obviously local or private.
    static func validate(_ url: URL) throws {
        guard isWeb(url), let host = url.host(percentEncoded: false), !host.isEmpty else { throw RemoteImageError.unsupportedLink }
        if isBlockedHost(host) { throw RemoteImageError.blockedAddress }
        // Never allow URLs containing credentials. This also covers image URLs found on a page
        // and each redirect, before URLSession can construct a credentialed request.
        guard let parts = URLComponents(url: url, resolvingAgainstBaseURL: true),
              parts.user == nil, parts.password == nil,
              host.rangeOfCharacter(from: forbiddenInHost) == nil
        else { throw RemoteImageError.unsupportedLink }
    }

    private static let forbiddenInHost = CharacterSet.whitespacesAndNewlines
        .union(.controlCharacters)
        .union(CharacterSet(charactersIn: "/\\?#@%"))

    /// The https form of an http URL.
    static func upgraded(_ url: URL) -> URL {
        guard var parts = URLComponents(url: url, resolvingAgainstBaseURL: true) else { return url }
        parts.scheme = "https"
        if parts.port == 80 { parts.port = nil }
        return parts.url ?? url
    }

    /// True for localhost, local-only names and literal addresses in loopback, private or link-local ranges.
    /// Names that resolve to such addresses through DNS are not caught.
    static func isBlockedHost(_ rawHost: String) -> Bool {
        var host = rawHost.lowercased()
        if host.hasPrefix("["), host.hasSuffix("]") { host = String(host.dropFirst().dropLast()) }
        if let zone = host.firstIndex(of: "%") { host = String(host[..<zone]) }
        while host.hasSuffix(".") { host.removeLast() }
        if host.isEmpty || host == "localhost" || [".localhost", ".local", ".internal"].contains(where: host.hasSuffix) { return true }

        // inet_aton also reads the short, hex and octal spellings that resolvers accept, such as 127.1 or 0x7f000001.
        var v4 = in_addr()
        if inet_aton(host, &v4) != 0 { return isPrivate(UInt32(bigEndian: v4.s_addr)) }
        var v6 = in6_addr()
        guard inet_pton(AF_INET6, host, &v6) == 1 else { return false }
        let b = withUnsafeBytes(of: v6) { [UInt8]($0) }
        if b[0] & 0xFE == 0xFC || (b[0] == 0xFE && b[1] & 0xC0 == 0x80) { return true } // fc00::/7, fe80::/10
        // ::, ::1, ::a.b.c.d and ::ffff:a.b.c.d all carry an IPv4 address in the last four bytes.
        let embedsV4 = b[..<10].allSatisfy { $0 == 0 } && (b[10] == b[11] && (b[10] == 0 || b[10] == 0xFF))
        return embedsV4 && isPrivate(b[12...].reduce(0) { $0 << 8 | UInt32($1) })
    }

    private static func isPrivate(_ v4: UInt32) -> Bool {
        let second = (v4 >> 16) & 0xFF
        switch v4 >> 24 {
        case 0, 10, 127: return true
        case 169: return second == 254
        case 172: return (16...31).contains(second)
        case 192: return second == 168
        default: return false
        }
    }

    /// Refuses redirects to blocked hosts, to other schemes, and to plain http unless that was allowed.
    final class RedirectGuard: NSObject, URLSessionTaskDelegate {
        private let allowInsecure: Bool

        init(allowInsecure: Bool) { self.allowInsecure = allowInsecure }

        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
            let allowed = request.url.map { url in
                (try? RemoteImageFetcher.validate(url)) != nil && (allowInsecure || url.scheme?.lowercased() == "https")
            } ?? false
            completionHandler(allowed ? request : nil)
        }
    }

    // MARK: - Bytes

    static func decodeDataURL(_ url: URL, maxBytes: Int) throws -> FetchedImage {
        let text = url.absoluteString
        guard let comma = text.firstIndex(of: ","), text[..<comma].lowercased().hasSuffix(";base64") else {
            throw RemoteImageError.unsupportedLink
        }
        let payload = text[text.index(after: comma)...]
        // Four characters carry three bytes. Reject before decoding anything huge.
        guard payload.utf8.count / 4 <= maxBytes / 3 + 1 else { throw RemoteImageError.tooLarge }
        guard let data = Data(base64Encoded: payload.removingPercentEncoding ?? String(payload), options: .ignoreUnknownCharacters),
              let mimeType = imageMIMEType(for: data) else { throw RemoteImageError.notAnImage }
        guard data.count <= maxBytes else { throw RemoteImageError.tooLarge }
        return FetchedImage(data: data, finalURL: url, mimeType: mimeType)
    }

    /// Image type from magic numbers.
    static func sniff(_ b: [UInt8]) -> String? {
        func has(_ magic: [UInt8], at offset: Int = 0) -> Bool {
            b.count >= offset + magic.count && b[offset..<offset + magic.count].elementsEqual(magic)
        }
        func text(_ magic: String, at offset: Int = 0) -> Bool { has(Array(magic.utf8), at: offset) }

        if has([0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if has([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return "image/png" }
        if text("GIF87a") || text("GIF89a") { return "image/gif" }
        if text("RIFF"), text("WEBP", at: 8) { return "image/webp" }
        if has([0x49, 0x49, 0x2A, 0x00]) || has([0x4D, 0x4D, 0x00, 0x2A]) { return "image/tiff" }
        // "BM" alone is too weak, so the DIB header size must be a known one.
        if text("BM"), b.count >= 18, [12, 40, 52, 56, 108, 124].contains(b[14]), b[15...17].allSatisfy({ $0 == 0 }) { return "image/bmp" }
        if text("ftyp", at: 4) {
            // The major brand sits at 8, compatible brands follow the minor version at 16, all inside the ftyp box.
            let boxSize = Int(b[..<4].reduce(0) { $0 << 8 | UInt32($1) })
            let boxEnd = min(b.count, max(12, min(64, boxSize)))
            let brands = stride(from: 8, to: boxEnd - 3, by: 4).filter { $0 != 12 }.map { String(decoding: b[$0..<$0 + 4], as: UTF8.self) }
            if brands.contains(where: ["avif", "avis"].contains) { return "image/avif" }
            if brands.contains(where: ["heic", "heix", "heim", "heis", "hevc", "hevx", "hevm", "hevs"].contains) { return "image/heic" }
            if brands.contains(where: ["mif1", "msf1"].contains) { return "image/heif" }
        }
        return nil
    }

    static func looksLikeHTML(_ head: [UInt8]) -> Bool {
        let text = String(decoding: head.prefix(512), as: UTF8.self).lowercased()
        return ["<!doctype html", "<html", "<head", "<meta", "<body"].contains(where: text.contains)
    }

    // MARK: - HTML

    /// Calls `visit` with the lowercased attributes of every meta, link and img tag.
    /// One pass, each byte read once, so hostile markup cannot make it slow.
    private static func scanTags(_ html: String, _ visit: (_ name: String, _ attributes: [String: String]) -> Void) {
        let s = Array(html.utf8)
        let lt = UInt8(ascii: "<"), gt = UInt8(ascii: ">"), eq = UInt8(ascii: "="), slash = UInt8(ascii: "/")
        func isSpace(_ byte: UInt8) -> Bool { byte == 0x20 || (0x09...0x0D).contains(byte) }
        func string(_ range: Range<Int>) -> String { String(decoding: s[range], as: UTF8.self) }
        var i = 0
        while i < s.count {
            guard s[i] == lt else { i += 1; continue }
            i += 1
            let nameStart = i
            while i < s.count, (s[i] | 0x20) >= UInt8(ascii: "a"), (s[i] | 0x20) <= UInt8(ascii: "z") { i += 1 }
            let name = string(nameStart..<i).lowercased()
            guard ["meta", "link", "img"].contains(name) else { continue }

            var attributes: [String: String] = [:]
            while i < s.count, s[i] != gt {
                if isSpace(s[i]) || s[i] == slash { i += 1; continue }
                let keyStart = i
                while i < s.count, !isSpace(s[i]), s[i] != eq, s[i] != gt, s[i] != slash { i += 1 }
                let key = string(keyStart..<i).lowercased()
                while i < s.count, isSpace(s[i]) { i += 1 }
                guard i < s.count, s[i] == eq else { continue }
                i += 1
                while i < s.count, isSpace(s[i]) { i += 1 }
                let valueStart: Int, valueEnd: Int
                if i < s.count, s[i] == UInt8(ascii: "\"") || s[i] == UInt8(ascii: "'") {
                    let quote = s[i]
                    i += 1
                    valueStart = i
                    while i < s.count, s[i] != quote { i += 1 }
                    valueEnd = i
                    if i < s.count { i += 1 }
                } else {
                    valueStart = i
                    while i < s.count, !isSpace(s[i]), s[i] != gt { i += 1 }
                    valueEnd = i
                }
                if attributes[key] == nil { attributes[key] = string(valueStart..<valueEnd) }
            }
            visit(name, attributes)
        }
    }

    /// Decodes the entities that show up in URLs: named basics plus decimal and hex references. One pass, no double decoding.
    static func decodeEntities(_ text: String) -> String {
        var out = "", rest = Substring(text)
        while let amp = rest.firstIndex(of: "&") {
            out += rest[..<amp]
            let tail = rest[amp...]
            if let semi = tail.prefix(10).firstIndex(of: ";"), let character = entity(tail[tail.index(after: amp)..<semi]) {
                out.append(character)
                rest = tail[tail.index(after: semi)...]
            } else {
                out.append("&")
                rest = tail.dropFirst()
            }
        }
        return out + rest
    }

    private static func entity(_ name: Substring) -> Character? {
        switch name {
        case "amp": return "&"
        case "quot": return "\""
        case "apos": return "'"
        case "lt": return "<"
        case "gt": return ">"
        default:
            guard name.hasPrefix("#") else { return nil }
            let digits = name.dropFirst()
            let value = digits.hasPrefix("x") || digits.hasPrefix("X") ? UInt32(digits.dropFirst(), radix: 16) : UInt32(digits)
            return value.flatMap(Unicode.Scalar.init).map(Character.init)
        }
    }
}
