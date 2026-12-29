import XCTest
@testable import CirclesInbox

final class SharedInboxTests: XCTestCase {
    private var directory: URL!
    private var inbox: SharedInbox!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("CirclesInboxTests-\(UUID().uuidString)", isDirectory: true)
        inbox = SharedInbox(directory: directory)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: directory)
    }

    private func fileNames() -> [String] {
        (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
    }

    func testRoundTrip() throws {
        XCTAssertEqual(inbox.pending(), [], "a missing folder is an empty inbox")

        let bytes = Data([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3])
        let image = try inbox.add(imageData: bytes, fileExtension: ".JPG")
        let link = try inbox.add(link: URL(string: "https://example.com/a.png?x=1&y=2")!)
        XCTAssertEqual(image.kind, .image(filename: "\(image.id.uuidString).jpg"))

        // A second instance stands in for the other process.
        let reader = SharedInbox(directory: directory)
        XCTAssertEqual(reader.pending(), [image, link])
        XCTAssertEqual(reader.data(for: image), bytes)
        XCTAssertNil(reader.data(for: link))

        reader.remove(image)
        XCTAssertEqual(inbox.pending(), [link])
        XCTAssertNil(inbox.data(for: image))
        XCTAssertEqual(fileNames().count, 1, "removing an image deletes its file and its sidecar")

        try inbox.add(imageData: bytes, fileExtension: "png")
        inbox.removeAll()
        XCTAssertEqual(inbox.pending(), [])
        XCTAssertEqual(fileNames(), [])
    }

    func testPrune() throws {
        let image = try inbox.add(imageData: Data([1]), fileExtension: "png")
        let link = try inbox.add(link: URL(string: "http://example.com")!)
        try Data([9]).write(to: directory.appendingPathComponent("orphan.jpg"))
        try Data("not json".utf8).write(to: directory.appendingPathComponent("\(UUID().uuidString).inboxitem"))
        XCTAssertEqual(inbox.pending(), [image, link], "a corrupt sidecar is ignored")

        inbox.prune()
        XCTAssertEqual(inbox.pending(), [image, link])
        XCTAssertEqual(fileNames().count, 5, "fresh files survive, strays included")

        inbox.prune(olderThan: 3600, now: Date().addingTimeInterval(1800))
        XCTAssertEqual(inbox.pending(), [image, link])

        inbox.prune(now: Date().addingTimeInterval(8 * 24 * 3600))
        XCTAssertEqual(fileNames(), [], "old items and old strays are all deleted")
    }

    func testCaps() throws {
        XCTAssertThrowsError(try inbox.add(imageData: Data(), fileExtension: "png")) {
            XCTAssertEqual($0 as? InboxError, .emptyImage)
        }
        XCTAssertThrowsError(try inbox.add(imageData: Data(count: SharedInbox.maxImageBytes + 1), fileExtension: "png")) {
            XCTAssertEqual($0 as? InboxError, .imageTooLarge)
        }
        XCTAssertEqual(fileNames(), [], "a refused image leaves nothing behind")

        let links = (0..<SharedInbox.maxItems + 5).map { URL(string: "https://example.com/\($0)")! }
        for link in links { try inbox.add(link: link) }
        let kept = inbox.pending().map(\.kind)
        XCTAssertEqual(kept, links.dropFirst(5).map { .link($0) }, "the oldest items are dropped")
        XCTAssertEqual(fileNames().count, SharedInbox.maxItems)
    }

    func testDroppingAnImageOverTheCapDeletesItsFile() throws {
        try inbox.add(imageData: Data([1]), fileExtension: "png")
        for index in 0..<SharedInbox.maxItems {
            try inbox.add(link: URL(string: "https://example.com/\(index)")!)
        }
        XCTAssertEqual(fileNames().count, SharedInbox.maxItems)
        XCTAssertFalse(fileNames().contains { $0.hasSuffix(".png") })
    }

    func testExtensionSanitizing() {
        let cases = [
            "jpg": "jpg", ".JPG": "jpg", "heic": "heic", "jpeg2000": "jpeg2", "tar.gz": "targz",
            "../../x": "x", "p ng": "png", "pñg": "pg", "": "img", "...": "img", "/": "img", "日本": "img",
        ]
        for (raw, expected) in cases {
            XCTAssertEqual(SharedInbox.sanitizedExtension(raw), expected, "input \(raw.debugDescription)")
        }
    }

    func testRejectedLinks() {
        let rejected = [
            "file:///etc/passwd", "javascript:alert(1)", "ftp://example.com/a.png", "circles://inbox",
            "data:image/png;base64,AAAA", "mailto:a@example.com", "https://", "http:///a.png",
            "https:example.com", "example.com/a.png", "https://example.com/" + String(repeating: "a", count: 2048),
        ]
        for string in rejected {
            guard let url = URL(string: string) else { continue }
            XCTAssertThrowsError(try inbox.add(link: url), string) {
                XCTAssertEqual($0 as? InboxError, .unsupportedLink)
            }
        }
        XCTAssertEqual(fileNames(), [])
        XCTAssertNoThrow(try inbox.add(link: URL(string: "HTTPS://Example.com/a.png")!))
    }

    func testForgedItemsCannotLeaveTheFolder() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let secret = directory.deletingLastPathComponent().appendingPathComponent("secret-\(UUID().uuidString).png")
        try Data([7]).write(to: secret)
        defer { try? FileManager.default.removeItem(at: secret) }

        // A sidecar that names a file outside the folder, and one whose id does not match its name.
        let forged = InboxItem(kind: .image(filename: "../\(secret.lastPathComponent)"))
        try JSONEncoder().encode(forged)
            .write(to: directory.appendingPathComponent("\(forged.id.uuidString).inboxitem"))
        let real = try inbox.add(imageData: Data([1]), fileExtension: "png")
        try JSONEncoder().encode(real)
            .write(to: directory.appendingPathComponent("\(UUID().uuidString).inboxitem"))
        let fileLink = InboxItem(kind: .link(URL(string: "file:///etc/passwd")!))
        try JSONEncoder().encode(fileLink)
            .write(to: directory.appendingPathComponent("\(fileLink.id.uuidString).inboxitem"))

        XCTAssertEqual(inbox.pending(), [real])
        XCTAssertNil(inbox.data(for: forged))
        inbox.remove(forged)
        XCTAssertTrue(FileManager.default.fileExists(atPath: secret.path))

        // Another item's file is off limits too.
        let borrowed = InboxItem(kind: .image(filename: "\(real.id.uuidString).png"))
        XCTAssertNil(inbox.data(for: borrowed))
    }

    func testFallbackLocation() {
        XCTAssertEqual(SharedInbox.fallback().directory.lastPathComponent, "Inbox")
    }

    func testRelativeLinkIsStoredAbsolute() throws {
        let relative = try XCTUnwrap(URL(string: "a.png", relativeTo: URL(string: "https://example.com/dir/")))
        let item = try inbox.add(link: relative)
        XCTAssertEqual(item.kind, .link(URL(string: "https://example.com/dir/a.png")!))
        XCTAssertEqual(inbox.pending(), [item], "the returned item equals the one read back")
    }

    func testNewItemIsNeverTheOneDroppedByTheCap() throws {
        // The clock moved back: everything already waiting is dated after the new item.
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for index in 0..<SharedInbox.maxItems {
            let later = InboxItem(date: Date().addingTimeInterval(3600 + Double(index)),
                                  kind: .link(URL(string: "https://example.com/\(index)")!))
            try JSONEncoder().encode(later)
                .write(to: directory.appendingPathComponent("\(later.id.uuidString).inboxitem"))
        }
        let fresh = try inbox.add(link: URL(string: "https://example.com/fresh")!)
        let pending = inbox.pending()
        XCTAssertTrue(pending.contains(fresh), "add must not delete the item it returns")
        XCTAssertEqual(pending.count, SharedInbox.maxItems)
    }

    func testOversizedFilesAreIgnored() throws {
        let image = try inbox.add(imageData: Data([1, 2, 3]), fileExtension: "png")
        let link = try inbox.add(link: URL(string: "https://example.com")!)

        // A sidecar padded past its cap is skipped without being decoded.
        let padded = InboxItem(kind: .link(URL(string: "https://example.com/padded")!))
        try (JSONEncoder().encode(padded) + Data(repeating: 0x20, count: 16 * 1024))
            .write(to: directory.appendingPathComponent("\(padded.id.uuidString).inboxitem"))
        XCTAssertEqual(inbox.pending(), [image, link])

        // An image file that grew past the cap is not handed to the app. The file is sparse, so this is cheap.
        let handle = try FileHandle(forWritingTo: directory.appendingPathComponent("\(image.id.uuidString).png"))
        try handle.truncate(atOffset: UInt64(SharedInbox.maxImageBytes))
        try handle.close()
        XCTAssertEqual(inbox.data(for: image)?.count, SharedInbox.maxImageBytes)
        let grown = try FileHandle(forWritingTo: directory.appendingPathComponent("\(image.id.uuidString).png"))
        try grown.truncate(atOffset: UInt64(SharedInbox.maxImageBytes) + 1)
        try grown.close()
        XCTAssertNil(inbox.data(for: image))
    }
}

final class CirclesLinkTests: XCTestCase {
    func testInbox() {
        XCTAssertEqual(CirclesLink.inbox.absoluteString, "circles://inbox")
        XCTAssertEqual(CirclesLink.parse(CirclesLink.inbox), .openInbox)
        XCTAssertEqual(CirclesLink.parse(URL(string: "CIRCLES://Inbox/")!), .openInbox)
    }

    func testImportLinkRoundTrip() {
        let remotes = [
            "https://example.com/a.png",
            "http://example.com:8080/path/to%20file.jpg?size=large&v=2&next=https%3A%2F%2Fb.example%2F#top",
            "https://xn--bcher-kva.example/%E2%9C%93+plus",
            "https://example.com/?q=a=b&c=d%26e",
        ]
        for string in remotes {
            let remote = URL(string: string)!
            let link = CirclesLink.importLink(remote)
            XCTAssertTrue(link.absoluteString.hasPrefix("circles://open?url=https%3A%2F%2F")
                || link.absoluteString.hasPrefix("circles://open?url=http%3A%2F%2F"), link.absoluteString)
            XCTAssertEqual(CirclesLink.parse(link), .importRemote(remote), string)
        }
        let longest = URL(string: "https://example.com/" + String(repeating: "%20", count: 676))!
        XCTAssertEqual(longest.absoluteString.utf8.count, CirclesLink.maxLinkLength)
        XCTAssertEqual(CirclesLink.parse(CirclesLink.importLink(longest)), .importRemote(longest))
    }

    func testPlay() {
        XCTAssertEqual(CirclesLink.parse(URL(string: "circles://play?pack=city-lights-2")!), .play(pack: "city-lights-2"))
        let longest = String(repeating: "a", count: 40)
        XCTAssertEqual(CirclesLink.parse(URL(string: "circles://play?pack=\(longest)")!), .play(pack: longest))
    }

    func testHostileLinksAreRefused() {
        let tooLong = "https%3A%2F%2Fexample.com%2F" + String(repeating: "a", count: 3000)
        let hostile = [
            "https://inbox", "http://open?url=https%3A%2F%2Fexample.com", "circles:inbox", "circles:///inbox",
            "circles://", "circles://unknown", "circles://inbox/extra", "circles://user@inbox",
            "circles://user:pass@inbox", "circles://inbox:80", "circles://inbox?x=1", "circles://inbox#top",
            "circles://open?url=https%3A%2F%2Fexample.com#top",
            "circles://open", "circles://open?url=", "circles://open?link=https%3A%2F%2Fexample.com",
            "circles://open?url=javascript:alert(1)", "circles://open?url=javascript%3Aalert(1)%2F%2Fhttps%3A%2F%2Fa.com",
            "circles://open?url=file%3A%2F%2F%2Fetc%2Fpasswd", "circles://open?url=data%3Aimage%2Fpng%3Bbase64%2CAAAA",
            "circles://open?url=circles%3A%2F%2Fopen%3Furl%3Dhttps%253A%252F%252Fexample.com",
            "circles://open?url=https%3A%2F%2F", "circles://open?url=https%3A%2Fexample.com",
            "circles://open?url=https%3Aexample.com", "circles://open?url=%2F%2Fexample.com%2Fa.png",
            "circles://open?url=example.com%2Fa.png", "circles://open?url=%20https%3A%2F%2Fexample.com",
            "circles://open?url=https%3A%2F%2Fexample.com%2F%0Aevil", "circles://open?url=https%3A%2F%2Fa.com%20%40b.com",
            "circles://open?url=https%3A%2F%2Fa.com&url=https%3A%2F%2Fb.com",
            "circles://open?url=https%3A%2F%2Fa.com&extra=1", "circles://open/path?url=https%3A%2F%2Fa.com",
            "circles://open?url=\(tooLong)",
            "circles://play", "circles://play?pack=", "circles://play?pack=UPPER", "circles://play?pack=a%2Fb",
            "circles://play?pack=..", "circles://play?pack=a%20b", "circles://play?pack=%C3%A9",
            "circles://play?pack=\(String(repeating: "a", count: 41))", "circles://play?pack=a&pack=b",
        ]
        for string in hostile {
            guard let url = URL(string: string) else { continue }
            XCTAssertNil(CirclesLink.parse(url), string)
        }
        let huge = URL(string: "circles://inbox?x=" + String(repeating: "a", count: 10_000))!
        XCTAssertNil(CirclesLink.parse(huge))
    }

    func testIsWebLink() {
        XCTAssertTrue(CirclesLink.isWebLink(URL(string: "https://example.com")!))
        XCTAssertTrue(CirclesLink.isWebLink(URL(string: "http://[::1]/a.png")!))
        XCTAssertFalse(CirclesLink.isWebLink(URL(fileURLWithPath: "/tmp/a.png")))
        XCTAssertFalse(CirclesLink.isWebLink(URL(string: "https://example.com/" + String(repeating: "a", count: 2029))!))
    }

    func testCredentialedWebLinksAreRefused() throws {
        for string in ["https://name:password@example.com/a.png", "https://name@example.com/a.png",
                       "https://name%40other.example@example.com/a.png", "https://@example.com/a.png"] {
            let url = try XCTUnwrap(URL(string: string, encodingInvalidCharacters: false))
            XCTAssertFalse(CirclesLink.isWebLink(url))
            XCTAssertNil(CirclesLink.parse(CirclesLink.importLink(url)))
        }
        XCTAssertTrue(CirclesLink.isWebLink(URL(string: "https://example.com/a.png?name=user%40site.example")!))
    }

    func testMisleadingHostsAreRefused() throws {
        // Percent-encoded hosts that decode to a newline, a space, a NUL, a slash, a text direction override
        // and an interface name: nothing a picture is served from, only ways to mislead whoever reads the host.
        let hostile = [
            "https://%0Aevil.com/", "https://%20/a.png", "https://example.com%00.evil.com/",
            "https://example.com%2F.evil.com/a.png", "https://example.com%E2%80%AE.evil.com/", "http://[fe80::1%25en0]/",
        ]
        for string in hostile {
            let url = try XCTUnwrap(URL(string: string, encodingInvalidCharacters: false), string)
            XCTAssertFalse(CirclesLink.isWebLink(url), string)
            XCTAssertNil(CirclesLink.parse(CirclesLink.importLink(url)), string)
        }
        XCTAssertNil(CirclesLink.parse(URL(string: "circles://open?url=https%3A%2F%2F%250Aevil.com%2F")!))

        // International hosts stay welcome, typed either way.
        for string in ["https://bücher.example/a.png", "https://b%C3%BCcher.example/a.png", "https://日本語.jp/"] {
            let url = try XCTUnwrap(URL(string: string), string)
            XCTAssertTrue(CirclesLink.isWebLink(url), string)
            XCTAssertEqual(CirclesLink.parse(CirclesLink.importLink(url)), .importRemote(url), string)
        }
    }
}
