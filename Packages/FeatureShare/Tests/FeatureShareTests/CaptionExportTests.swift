import AVFoundation
import CirclesCore
import CirclesExport
import CirclesMedia
import CirclesModel
import ImageIO
import UniformTypeIdentifiers
import XCTest
@testable import FeatureShare

/// Two dark synthetic photographs. Only the caption can produce bright neutral pixels.
/// Decode real files and compare every frame, including the crossfade between pictures.
final class CaptionExportTests: XCTestCase {
    private let replay = ReplayLog(grid: CanvasGrid(aspect: .square, maxDepth: 2), events: [])

    private func picture(second: Bool) throws -> PictureInfo {
        let context = try XCTUnwrap(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(srgbRed: second ? 0 : 0.4, green: 0, blue: second ? 0.4 : 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        let bytes = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(bytes, UTType.jpeg.identifier as CFString, 1, nil))
        let tags: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: second ? "2020:08:08 12:00:00" : "2019:07:07 12:00:00",
            ],
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: second ? 23.456 : 12.345, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: second ? 45.678 : 34.567, kCGImagePropertyGPSLongitudeRef: "W",
            ] as [CFString: Any],
        ]
        CGImageDestinationAddImage(destination, try XCTUnwrap(context.makeImage()), tags as CFDictionary)
        XCTAssertTrue(CGImageDestinationFinalize(destination))
        let loaded = try ImageLoader.load(data: bytes as Data)
        XCTAssertNotNil(loaded.metadata.captureDate)
        XCTAssertNotNil(loaded.metadata.coordinateSummary)
        return PictureLoader.analyse(loaded.cgImage, title: "Test", metadata: loaded.metadata,
                                     originalData: bytes as Data, generated: false)
    }

    private func editor(_ segments: [ShareSegment]) -> ShareEditor {
        ShareEditor(draft: ShareDraft(title: "Test", segments: segments, style: RenderStyle(), background: .zero))
    }

    @MainActor
    func testOnlyTheChosenIdeaCanSeedItsOwnField() async throws {
        let first = try picture(second: false), last = try picture(second: true)
        XCTAssertNotEqual(first.metadata?.captureDate, last.metadata?.captureDate)
        XCTAssertNotEqual(first.metadata?.coordinateSummary, last.metadata?.coordinateSummary)
        let location = try XCTUnwrap(last.suggestions.first { $0.id == "caption.location" })
        let date = try XCTUnwrap(first.suggestions.first { $0.id == "caption.date" || $0.id == "caption.onThisDay" })
        let style = try XCTUnwrap(first.suggestions.first { $0.id.hasPrefix("style.") })
        XCTAssertNil(ShareSegment(picture: first, replay: replay, selectedCaption: location).caption)
        XCTAssertNil(ShareSegment(picture: first, replay: replay, selectedCaption: style).caption)
        let a = ShareSegment(picture: first, replay: replay, selectedCaption: date)
        let b = ShareSegment(picture: last, replay: replay, selectedCaption: location)
        guard case .caption(let dateText) = date.action else { return XCTFail("Expected a date") }
        XCTAssertEqual(a.caption, dateText)
        XCTAssertEqual(b.caption, last.metadata?.coordinateSummary)
        var edit = editor([a, b])
        let domain = "CaptionTests-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let settings = AppSettings(defaults: defaults)
        XCTAssertTrue(settings.exportCaption)
        edit.captions[0] = " \n My words  "
        func result(_ preset: ExportPreset) -> [String?] {
            edit.request(preset: preset, settings: settings, usesHEVC: false).segments.map(\.caption)
        }
        XCTAssertEqual(result(.story), ["My words", b.caption])
        XCTAssertEqual(result(.stillSquare), [b.caption])
        edit.captions[1] = " \n "
        XCTAssertEqual(result(.stillSquare), [nil])
        XCTAssertEqual(result(.gif), ["My words", nil])
        settings.exportCaption = false
        XCTAssertEqual(result(.story), [nil, nil])
        XCTAssertEqual(result(.stillSquare), [nil])
        XCTAssertEqual(editor([a, b]).captions, [dateText, try XCTUnwrap(b.caption)])
    }

    @MainActor
    func testPNGCaptionPixels() async throws { try await checkExports(.still) }

    @MainActor
    func testGIFCaptionPixels() async throws { try await checkExports(.gif) }

    @MainActor
    func testVideoCaptionPixels() async throws { try await checkExports(.video) }

    @MainActor
    private func checkExports(_ kind: ExportPreset.Kind) async throws {
        let preset = ExportPreset(id: "test", title: "Test", destinations: "", pixelWidth: 192, pixelHeight: 192,
                                  kind: kind, framesPerSecond: 5)
        let domain = "CaptionTests-\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        // An existing enabled preference must never take the place of an explicit choice.
        defaults.set(true, forKey: "exportCaption")
        let settings = AppSettings(defaults: defaults)
        XCTAssertTrue(settings.exportCaption)
        settings.exportSound = false
        settings.exportWatermark = false
        let a = try picture(second: false), b = try picture(second: true)
        let first = ShareSegment(picture: a, replay: replay, selectedCaption: nil)
        let last = ShareSegment(picture: b, replay: replay, selectedCaption: nil)
        let firstLocation = try XCTUnwrap(a.suggestions.first { $0.id == "caption.location" })
        let locatedFirst = ShareSegment(picture: a, replay: replay, selectedCaption: firstLocation)
        let location = try XCTUnwrap(b.suggestions.first { $0.id == "caption.location" })
        let chosen = ShareSegment(picture: b, replay: replay, selectedCaption: location)

        func verify(_ edit: ShareEditor, _ expected: [String?], _ scenario: String) async throws {
            var request = edit.request(preset: preset, settings: settings, usesHEVC: false)
            request.revealDuration = 0.3
            request.holdDuration = 0.4
            let visible = kind == .still ? Array(expected.suffix(1)) : expected
            XCTAssertEqual(request.segments.map(\.caption), visible, scenario)
            let poster = try Exporter.poster(request)
            XCTAssertEqual(try hasText(poster), visible[visible.count - 1] != nil, scenario)
            let file = try await Exporter.export(request)
            defer { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
            try await checkFrames(file, request, visible, scenario)
        }
        try await verify(editor([first]), [nil], "single")
        try await verify(editor([first, last]), [nil, nil], "journey")
        try await verify(editor([locatedFirst, last]), [a.metadata?.coordinateSummary, nil], "location on first")
        var edit = editor([first, chosen])
        try await verify(edit, [nil, b.metadata?.coordinateSummary], "location on second")
        edit.captions[0] = "My words"
        try await verify(edit, ["My words", b.metadata?.coordinateSummary], "edited first")
        settings.exportCaption = false
        try await verify(edit, [nil, nil], "disabled")
    }

    private func checkFrames(_ url: URL, _ request: ExportRequest, _ captions: [String?], _ scenario: String) async throws {
        let timeline = Exporter.timeline(for: request)
        let fps = request.preset.framesPerSecond
        var observed = [Int](), expected = [Int]()
        func check(_ image: CGImage, index: Int) throws {
            let t = Double(index) / Double(fps)
            if let i = timeline.segments.firstIndex(where: { $0.start <= t && t < $0.holdEnd }), captions[i] != nil {
                expected.append(index)
            }
            if try hasText(image) { observed.append(index) }
        }
        if request.preset.kind == .video {
            let asset = AVURLAsset(url: url)
            let metadata = try await asset.load(.commonMetadata)
            XCTAssertFalse(metadata.contains { $0.commonKey == .commonKeyLocation })
            let generator = AVAssetImageGenerator(asset: asset)
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            for index in 0..<timeline.frameCount {
                let time = CMTime(value: Int64(index), timescale: Int32(fps))
                let frame = try await generator.image(at: time)
                try check(frame.image, index: index)
            }
        } else {
            let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
            XCTAssertEqual(CGImageSourceGetCount(source), timeline.frameCount)
            let metadata = PhotoMetadata.read(from: source)
            XCTAssertNil(metadata.captureDate)
            XCTAssertNil(metadata.latitude)
            XCTAssertNil(metadata.longitude)
            for index in 0..<CGImageSourceGetCount(source) {
                try check(XCTUnwrap(CGImageSourceCreateImageAtIndex(source, index, nil)), index: index)
            }
        }
        XCTAssertEqual(observed, expected, "\(scenario) • frames with visible text")
    }

    private func hasText(_ image: CGImage) throws -> Bool {
        let w = image.width, h = image.height
        let context = try XCTUnwrap(CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 4 * w,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
        var bright = 0
        for i in stride(from: 0, to: w * h * 4, by: 4) {
            if min(pixels[i], pixels[i + 1], pixels[i + 2]) > 170 { bright += 1 }
        }
        return bright > 10
    }
}
