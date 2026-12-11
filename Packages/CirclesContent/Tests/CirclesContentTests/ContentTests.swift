import CoreGraphics
import XCTest
@testable import CirclesContent
#if canImport(AppKit)
import AppKit
#endif

final class EmojiRendererTests: XCTestCase {
    private let blue = EmojiRenderer.Backdrop.solid(r: 0, g: 0, b: 1)

    func testRenderHasRequestedSizeAndDrawsOverTheBackdrop() throws {
        let image = try XCTUnwrap(EmojiRenderer.render(emoji: "🍎", pixelSize: CGSize(width: 128, height: 96), backdrop: blue))
        XCTAssertEqual(image.width, 128)
        XCTAssertEqual(image.height, 96)
        XCTAssertEqual(image.alphaInfo, .noneSkipLast, "a painted backdrop gives an opaque image")
        XCTAssertEqual(pixel(image, 1, 1), [0, 0, 255, 255])
        XCTAssertEqual(pixel(image, 126, 94), [0, 0, 255, 255])
        // The middle of the canvas must be glyph, not backdrop.
        var changed = 0
        for y in 44..<52 { for x in 60..<68 where pixel(image, x, y) != [0, 0, 255, 255] { changed += 1 } }
        XCTAssertEqual(changed, 64)
    }

    func testGlyphIsCenteredAndScaledByFill() throws {
        let image = try XCTUnwrap(EmojiRenderer.render(emoji: "🌕", pixelSize: CGSize(width: 200, height: 300), backdrop: .clear, fill: 0.5))
        XCTAssertEqual(image.alphaInfo, .premultipliedLast, "a clear backdrop keeps alpha")
        XCTAssertEqual(pixel(image, 0, 0)[3], 0)
        let bytes = rgba(image)
        var minX = Int.max, maxX = -1, minY = Int.max, maxY = -1
        for y in 0..<300 { for x in 0..<200 where bytes[(y * 200 + x) * 4 + 3] > 0 {
            minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
        } }
        // Half of the shorter side is 100 px. The font's bitmap carries a little padding inside its bounds.
        let extent = max(maxX - minX, maxY - minY) + 1
        XCTAssertTrue((80...101).contains(extent), "extent \(extent)")
        XCTAssertEqual(Double(minX + maxX) / 2, 100, accuracy: 6)
        XCTAssertEqual(Double(minY + maxY) / 2, 150, accuracy: 6)
    }

    func testMultiScalarSequencesRender() {
        for emoji in ["🇯🇵", "👍🏽", "👨‍👩‍👧‍👦", "1️⃣", "☀️"] {
            XCTAssertTrue(EmojiRenderer.isSingleEmoji(emoji), emoji)
            XCTAssertTrue(EmojiRenderer.isRenderable(emoji), emoji)
            XCTAssertNotNil(EmojiRenderer.render(emoji: emoji, pixelSize: CGSize(width: 64, height: 64), backdrop: .auto), emoji)
        }
    }

    func testBadInputGivesNilInsteadOfCrashing() {
        let size = CGSize(width: 32, height: 32)
        XCTAssertNil(EmojiRenderer.render(emoji: "", pixelSize: size, backdrop: blue))
        XCTAssertNil(EmojiRenderer.compose(emojis: [], pixelSize: size, backdrop: blue, layout: .grid, seed: 1))
        XCTAssertNil(EmojiRenderer.compose(emojis: [""], pixelSize: size, backdrop: blue, layout: .row, seed: 1))
        for bad in [CGSize.zero, CGSize(width: -4, height: 10), CGSize(width: CGFloat.nan, height: 10),
                    CGSize(width: CGFloat.infinity, height: 10), CGSize(width: 1e300, height: 1e300), CGSize(width: 9000, height: 10)] {
            XCTAssertNil(EmojiRenderer.render(emoji: "🍎", pixelSize: bad, backdrop: blue), "\(bad)")
            XCTAssertNil(SampleArt.all[0].render(pixelSize: bad), "\(bad)")
        }
        XCTAssertNil(EmojiRenderer.render(emoji: "🍎", pixelSize: size, backdrop: blue, fill: .nan))
        // A very long string is cut down, not laid out in full.
        XCTAssertNotNil(EmojiRenderer.render(emoji: String(repeating: "🍎", count: 5000), pixelSize: size, backdrop: blue))
    }

    func testMalformedBackdropsStillRender() throws {
        let size = CGSize(width: 16, height: 16)
        let odd: [EmojiRenderer.Backdrop] = [
            .gradient(colors: [], angleDegrees: 0), .gradient(colors: [[]], angleDegrees: .nan),
            .gradient(colors: [[9, -3], [.nan, 0.5, 0.5, 0.5, 0.5]], angleDegrees: .infinity),
            .radial(inner: [], outer: [2]), .solid(r: .nan, g: -1, b: 7),
        ]
        for backdrop in odd {
            XCTAssertNotNil(EmojiRenderer.render(emoji: "🍎", pixelSize: size, backdrop: backdrop), "\(backdrop)")
        }
        let one = try XCTUnwrap(EmojiRenderer.render(emoji: "🍎", pixelSize: size, backdrop: .gradient(colors: [[0, 1, 0]], angleDegrees: 0)))
        XCTAssertEqual(pixel(one, 0, 0), [0, 255, 0, 255], "a one-color gradient is a solid fill")
    }

    func testGradientAngleRunsTopToBottomAtNinetyDegrees() throws {
        let down = EmojiRenderer.Backdrop.gradient(colors: [[1, 0, 0], [0, 0, 1]], angleDegrees: 90)
        let image = try XCTUnwrap(EmojiRenderer.render(emoji: "🍎", pixelSize: CGSize(width: 64, height: 64), backdrop: down, fill: 0.1))
        XCTAssertGreaterThan(pixel(image, 2, 1)[0], 240)
        XCTAssertGreaterThan(pixel(image, 2, 62)[2], 240)
        let across = EmojiRenderer.Backdrop.gradient(colors: [[1, 0, 0], [0, 0, 1]], angleDegrees: 0)
        let wide = try XCTUnwrap(EmojiRenderer.render(emoji: "🍎", pixelSize: CGSize(width: 64, height: 64), backdrop: across, fill: 0.1))
        XCTAssertGreaterThan(pixel(wide, 1, 2)[0], 240)
        XCTAssertGreaterThan(pixel(wide, 62, 2)[2], 240)
    }

    func testAutoBackdropOpposesTheEmojiColor() throws {
        let apple = EmojiRenderer.Backdrop.auto(for: "🍎")
        XCTAssertEqual(apple, .auto(for: "🍎"))
        XCTAssertNotEqual(apple, .auto(for: "🥦"))
        guard case let .gradient(colors, _) = apple else { return XCTFail("expected a gradient") }
        XCTAssertEqual(colors.count, 2)
        XCTAssertTrue(colors.allSatisfy { $0.count == 3 && $0.allSatisfy((0...1).contains) })
        // A red apple gets a backdrop from the green and blue side of the wheel.
        XCTAssertLessThan(colors[0][0], colors[0][1])
        // Text with no glyph coverage falls back to the neutral gradient.
        guard case .gradient = EmojiRenderer.Backdrop.auto(for: "") else { return XCTFail("expected a gradient") }
    }

    func testBackdropSurvivesCoding() throws {
        let all: [EmojiRenderer.Backdrop] = [.clear, .auto, blue, .gradient(colors: [[1, 0, 0], [0, 1, 0]], angleDegrees: 30), .radial(inner: [1, 1, 1], outer: [0, 0, 0])]
        let decoded = try JSONDecoder().decode([EmojiRenderer.Backdrop].self, from: JSONEncoder().encode(all))
        XCTAssertEqual(decoded, all)
    }

    func testComposeIsDeterministicPerSeed() throws {
        let emojis = ["🐶", "🍕", "🚀", "🌈", "⚽"], size = CGSize(width: 160, height: 120)
        func bytes(_ layout: EmojiRenderer.Layout, _ seed: UInt64) throws -> [UInt8] {
            let image = try XCTUnwrap(EmojiRenderer.compose(emojis: emojis, pixelSize: size, backdrop: blue, layout: layout, seed: seed))
            XCTAssertEqual([image.width, image.height], [160, 120])
            return rgba(image)
        }
        for layout in EmojiRenderer.Layout.allCases {
            XCTAssertEqual(try bytes(layout, 7), try bytes(layout, 7), "\(layout)")
        }
        XCTAssertNotEqual(try bytes(.scatter, 7), try bytes(.scatter, 8))
        XCTAssertEqual(try bytes(.grid, 7), try bytes(.grid, 8), "only scatter uses the seed")
        XCTAssertNotEqual(try bytes(.grid, 7), try bytes(.row, 7))
        // Extreme shapes and long lists stay bounded.
        let many = Array(repeating: "🐶", count: 500)
        for layout in EmojiRenderer.Layout.allCases {
            XCTAssertNotNil(EmojiRenderer.compose(emojis: many, pixelSize: CGSize(width: 2000, height: 2), backdrop: .auto, layout: layout, seed: 1))
        }
    }

    func testRowKeepsTypedOrder() throws {
        // Left third shows the first emoji, so it must match that emoji rendered alone in the same cell.
        let size = CGSize(width: 300, height: 100)
        let row = try XCTUnwrap(EmojiRenderer.compose(emojis: ["🍎", "🥦", "🌕"], pixelSize: size, backdrop: blue, layout: .row, seed: 0))
        func isReddish(_ p: [UInt8]) -> Bool { p[0] > 150 && p[1] < 110 }
        func isGreenish(_ p: [UInt8]) -> Bool { p[1] > p[0] && p[1] > p[2] }
        XCTAssertTrue(isReddish(pixel(row, 50, 55)), "\(pixel(row, 50, 55))")
        XCTAssertTrue(isGreenish(pixel(row, 150, 40)), "\(pixel(row, 150, 40))")
    }

    func testStickerIsAspectFitOnTheBackdrop() throws {
        let ctx = try XCTUnwrap(makeContext(CGSize(width: 40, height: 20), opaque: false))
        ctx.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: 40, height: 20))
        let sticker = try XCTUnwrap(ctx.makeImage())
        let white = EmojiRenderer.Backdrop.solid(r: 1, g: 1, b: 1)
        let image = try XCTUnwrap(EmojiRenderer.render(sticker: sticker, pixelSize: CGSize(width: 100, height: 100), backdrop: white))
        // 40x20 at 0.8 of a 100 px canvas is 80x40, centered.
        XCTAssertEqual(pixel(image, 50, 50), [255, 0, 0, 255])
        XCTAssertEqual(pixel(image, 13, 50), [255, 0, 0, 255])
        XCTAssertEqual(pixel(image, 86, 33), [255, 0, 0, 255])
        XCTAssertEqual(pixel(image, 50, 26), [255, 255, 255, 255])
        XCTAssertEqual(pixel(image, 6, 50), [255, 255, 255, 255])

        let auto = try XCTUnwrap(EmojiRenderer.render(sticker: sticker, pixelSize: CGSize(width: 50, height: 80), backdrop: .auto))
        XCTAssertEqual(auto.alphaInfo, .noneSkipLast)
        let corner = pixel(auto, 0, 0)
        XCTAssertLessThan(corner[0], corner[1], "a red sticker gets a backdrop away from red")
    }

    func testEmojiParsing() {
        XCTAssertEqual(EmojiRenderer.emojis(in: "Hi 🐶! 1 #️⃣ x👨‍👩‍👧‍👦🇯🇵 ok ❤️ 2+2 👍🏽"), ["🐶", "#️⃣", "👨‍👩‍👧‍👦", "🇯🇵", "❤️", "👍🏽"])
        XCTAssertEqual(EmojiRenderer.emojis(in: "plain text 123 #*"), [])
        for single in ["🐶", "👍🏽", "🇯🇵", "❤️", "\u{2764}", "⭐"] { XCTAssertTrue(EmojiRenderer.isSingleEmoji(single), single) }
        for other in ["", "a", "1", "#", "🐶🐱", "🐶 ", "é"] { XCTAssertFalse(EmojiRenderer.isSingleEmoji(other), other) }
    }

    func testIsRenderableRejectsWhatTheFontCannotDraw() {
        XCTAssertTrue(EmojiRenderer.isRenderable("🦜"))
        XCTAssertFalse(EmojiRenderer.isRenderable("🦜\u{200D}🍎"), "an unjoined ZWJ pair is two glyphs")
        XCTAssertFalse(EmojiRenderer.isRenderable("\u{1FBFF}"), "unassigned code point")
        XCTAssertFalse(EmojiRenderer.isRenderable("A"))
        XCTAssertFalse(EmojiRenderer.isRenderable(""))
    }
}

final class SampleArtTests: XCTestCase {
    func testEveryPieceRendersAndAllDiffer() throws {
        XCTAssertGreaterThanOrEqual(SampleArt.all.count, 10)
        XCTAssertEqual(Set(SampleArt.all.map(\.id)).count, SampleArt.all.count)
        XCTAssertEqual(Set(SampleArt.all.map(\.title)).count, SampleArt.all.count)
        var seen: [[UInt8]: String] = [:]
        for art in SampleArt.all {
            let image = try XCTUnwrap(art.render(pixelSize: CGSize(width: 256, height: 256)), art.id)
            XCTAssertEqual([image.width, image.height], [256, 256], art.id)
            let bytes = rgba(image)
            XCTAssertNil(seen.updateValue(art.id, forKey: bytes), "\(art.id) matches another piece")
            XCTAssertEqual(bytes, rgba(try XCTUnwrap(art.render(pixelSize: CGSize(width: 256, height: 256)))), "\(art.id) is not deterministic")
            // A coarse sample must show several colors and no unpainted (black) holes at the corners.
            var colors = Set<[UInt8]>()
            for y in stride(from: 8, to: 256, by: 16) { for x in stride(from: 8, to: 256, by: 16) {
                colors.insert(Array(bytes[(y * 256 + x) * 4..<(y * 256 + x) * 4 + 3]))
            } }
            XCTAssertGreaterThanOrEqual(colors.count, 5, art.id)
            for (x, y) in [(0, 0), (255, 0), (0, 255), (255, 255)] {
                XCTAssertNotEqual(Array(bytes[(y * 256 + x) * 4..<(y * 256 + x) * 4 + 3]), [0, 0, 0], "\(art.id) left a corner unpainted")
            }
        }
    }

    func testNonSquareSizesCropTheSquareDesign() throws {
        let art = try XCTUnwrap(SampleArt.artwork(id: "rings"))
        let square = try XCTUnwrap(art.render(pixelSize: CGSize(width: 200, height: 200)))
        let wide = try XCTUnwrap(art.render(pixelSize: CGSize(width: 200, height: 100)))
        XCTAssertEqual([wide.width, wide.height], [200, 100])
        // The wide image is the middle band of the square one.
        XCTAssertEqual(pixel(wide, 100, 50), pixel(square, 100, 100))
        XCTAssertEqual(pixel(wide, 20, 10), pixel(square, 20, 60))
        XCTAssertNil(SampleArt.artwork(id: "missing"))
    }
}

final class EmojiBankTests: XCTestCase {
    func testEntriesAreUniqueSupportedAndWellFormed() {
        let all = EmojiBank.all
        XCTAssertGreaterThanOrEqual(all.count, 160)
        XCTAssertEqual(Set(all.map(\.emoji)).count, all.count, "duplicate emoji")
        XCTAssertEqual(Set(all.map(\.name)).count, all.count, "duplicate name")
        XCTAssertEqual(EmojiBank.categories, ["animals", "food", "nature", "objects", "travel", "sports", "weather"])
        for category in EmojiBank.categories {
            XCTAssertGreaterThanOrEqual(all.filter { $0.category == category }.count, 12, category)
        }
        for entry in all {
            let scalars = Array(entry.emoji.unicodeScalars)
            XCTAssertTrue(EmojiRenderer.isSingleEmoji(entry.emoji), entry.name)
            XCTAssertTrue(EmojiRenderer.isRenderable(entry.emoji), "\(entry.name) is not drawn by the emoji font")
            XCTAssertNotNil(EmojiRenderer.render(emoji: entry.emoji, pixelSize: CGSize(width: 24, height: 24), backdrop: .clear), entry.name)
            // Symbols that default to text need the emoji selector or labels show them in black and white.
            XCTAssertTrue(scalars[0].properties.isEmojiPresentation || scalars.contains { $0.value == 0xFE0F }, "\(entry.name) needs U+FE0F")
            XCTAssertFalse(scalars.contains { $0.properties.isEmojiModifier || (0x1F1E6...0x1F1FF).contains($0.value) || $0.value == 0x200D }, entry.name)
            XCTAssertTrue(scalars.allSatisfy { $0.properties.age.map { $0.major <= 13 } ?? false }, "\(entry.name) is newer than Unicode 13")
            XCTAssertTrue(entry.name.first?.isUppercase == true, entry.name)
            XCTAssertEqual(entry.name, entry.name.trimmingCharacters(in: .whitespaces))
            XCTAssertFalse(entry.name.contains("—") || entry.name.contains("|"), entry.name)
        }
    }

    func testGeneratorMatchesThePublishedSplitMix64Sequence() {
        var rng = SplitMix64(seed: 0)
        XCTAssertEqual([rng.next(), rng.next(), rng.next()], [0xE220_A839_7B1D_CDAF, 0x6E78_9E6A_A1B9_65F4, 0x06C4_5D18_8009_454F])
        var other = SplitMix64(seed: 99)
        XCTAssertEqual(other.shuffled(Array(0..<50)).sorted(), Array(0..<50))
        for _ in 0..<1000 {
            XCTAssertTrue((0..<7).contains(other.below(7)))
            XCTAssertTrue((0..<1).contains(other.unit()))
        }
    }

    func testRoundIsDeterministicWithDistinctSameCategoryOptions() {
        var positions = Set<Int>(), answers = Set<EmojiEntry>()
        for index in 0..<EmojiBank.all.count {
            let round = EmojiBank.round(seed: 42, index: index)
            let again = EmojiBank.round(seed: 42, index: index)
            XCTAssertEqual(round.answer, again.answer)
            XCTAssertEqual(round.options, again.options)
            XCTAssertEqual(round.options.count, 4)
            XCTAssertEqual(Set(round.options).count, 4)
            XCTAssertTrue(round.options.allSatisfy { $0.category == round.answer.category })
            positions.insert(round.options.firstIndex(of: round.answer) ?? -1)
            answers.insert(round.answer)
        }
        XCTAssertEqual(positions, [0, 1, 2, 3], "the answer lands in every slot")
        XCTAssertEqual(answers.count, EmojiBank.all.count, "no answer repeats before the bank is used up")
        XCTAssertNotEqual((0..<10).map { EmojiBank.round(seed: 1, index: $0).answer }, (0..<10).map { EmojiBank.round(seed: 2, index: $0).answer })
        // Odd arguments stay safe.
        XCTAssertEqual(EmojiBank.round(seed: 5, index: -3).answer, EmojiBank.round(seed: 5, index: 0).answer)
        XCTAssertEqual(EmojiBank.round(seed: 5, index: 3, choices: 0).options.count, 1)
        let wide = EmojiBank.round(seed: 5, index: 100_000, choices: 1000)
        XCTAssertEqual(wide.options.count, EmojiBank.all.filter { $0.category == wide.answer.category }.count)
        XCTAssertEqual(Set(wide.options).count, wide.options.count)
    }

    func testDailyIsTheSameForEveryoneOnALocalDay() throws {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = try XCTUnwrap(TimeZone(identifier: "UTC"))
        let morning = try XCTUnwrap(utc.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 1)))
        let evening = try XCTUnwrap(utc.date(from: DateComponents(year: 2026, month: 12, day: 10, hour: 23)))
        let today = EmojiBank.daily(date: morning, calendar: utc)
        XCTAssertEqual(today.count, 5)
        XCTAssertEqual(Set(today.map(\.category)).count, 5)
        XCTAssertEqual(today, EmojiBank.daily(date: evening, calendar: utc))

        var buddhist = Calendar(identifier: .buddhist)
        buddhist.timeZone = utc.timeZone
        XCTAssertEqual(today, EmojiBank.daily(date: morning, calendar: buddhist), "the calendar system does not matter")

        // 23:00 UTC is already the next day in Tokyo.
        var tokyo = Calendar(identifier: .gregorian)
        tokyo.timeZone = try XCTUnwrap(TimeZone(identifier: "Asia/Tokyo"))
        let tomorrow = EmojiBank.daily(date: evening.addingTimeInterval(86_400), calendar: utc)
        XCTAssertEqual(EmojiBank.daily(date: evening, calendar: tokyo), tomorrow)
        XCTAssertNotEqual(today, tomorrow)

        let month = Set((0..<30).map { EmojiBank.daily(date: morning.addingTimeInterval(Double($0) * 86_400), calendar: utc) })
        XCTAssertEqual(month.count, 30)
        XCTAssertEqual(EmojiBank.daily(date: .distantFuture, calendar: utc).count, 5)
    }
}

final class PackTests: XCTestCase {
    func testPacksAreWellFormedAndEveryItemRenders() throws {
        XCTAssertGreaterThanOrEqual(BuiltInPacks.all.count, 8)
        XCTAssertEqual(Set(BuiltInPacks.all.map(\.id)).count, BuiltInPacks.all.count)
        XCTAssertEqual(Set(BuiltInPacks.all.map(\.title)).count, BuiltInPacks.all.count)
        for pack in BuiltInPacks.all {
            XCTAssertTrue((6...10).contains(pack.items.count), pack.id)
            XCTAssertEqual(Set(pack.items.map(\.id)).count, pack.items.count, "\(pack.id) repeats an item")
            XCTAssertFalse(pack.title.isEmpty || pack.subtitle.isEmpty, pack.id)
            #if canImport(AppKit)
            XCTAssertNotNil(NSImage(systemSymbolName: pack.symbolName, accessibilityDescription: nil), "\(pack.symbolName) is not an SF Symbol")
            #endif
            for item in pack.items {
                XCTAssertFalse(item.title.isEmpty, item.id)
                let image = try XCTUnwrap(BuiltInPacks.image(for: item, pixelSize: CGSize(width: 96, height: 64)), item.id)
                XCTAssertEqual([image.width, image.height], [96, 64])
                XCTAssertEqual(image.alphaInfo, .noneSkipLast, item.id)
                if case let .emoji(emoji) = item.kind {
                    XCTAssertTrue(EmojiRenderer.isSingleEmoji(emoji) && EmojiRenderer.isRenderable(emoji), item.id)
                    XCTAssertEqual(item.id, "emoji:\(emoji)")
                }
            }
        }
        // The same picture keeps one id across packs.
        let octopus = BuiltInPacks.all.flatMap(\.items).filter { $0.kind == .emoji("🐙") }
        XCTAssertEqual(octopus.count, 2)
        XCTAssertEqual(Set(octopus).count, 1)
        XCTAssertNil(BuiltInPacks.image(for: PackItem(id: "x", title: "x", kind: .sample("missing")), pixelSize: CGSize(width: 8, height: 8)))
    }

    /// Set CIRCLES_DUMP_DIR to write every built-in picture as a PNG for a visual check.
    func testDumpGallery() throws {
        guard let directory = ProcessInfo.processInfo.environment["CIRCLES_DUMP_DIR"] else { throw XCTSkip("no dump directory") }
        let root = URL(fileURLWithPath: directory)
        let size = CGSize(width: 512, height: 512)
        func save(_ image: CGImage?, _ name: String) throws {
            try pngData(try XCTUnwrap(image, name)).write(to: root.appendingPathComponent(name + ".png"))
        }
        for art in SampleArt.all { try save(art.render(pixelSize: size), "art-\(art.id)") }
        for (i, emoji) in ["🍎", "🦜", "🌕", "🐘", "🌈", "⚽", "🥦", "🪐"].enumerated() {
            try save(EmojiRenderer.render(emoji: emoji, pixelSize: size, backdrop: .auto), "emoji-\(i)")
        }
        let mix = ["🐶", "🍕", "🚀", "🌈", "⚽", "🎸", "🌵"]
        for layout in EmojiRenderer.Layout.allCases {
            try save(EmojiRenderer.compose(emojis: mix, pixelSize: CGSize(width: 512, height: 384), backdrop: .auto, layout: layout, seed: 3), "compose-\(layout.rawValue)")
        }
    }
}
