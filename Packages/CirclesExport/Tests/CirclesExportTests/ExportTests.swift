import AVFoundation
import CirclesCore
import CoreGraphics
import ImageIO
import XCTest
@testable import CirclesExport

private func image(_ draw: (CGContext, Int, Int) -> Void, width: Int = 180, height: Int = 320) -> CGImage {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    draw(context, width, height)
    return context.makeImage()!
}

private func solid(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> CGImage {
    image { context, w, h in
        context.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: w, height: h))
    }
}

/// Left half red, right half blue.
private let twoColor = image { context, w, h in
    context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: w / 2, height: h))
    context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
    context.fill(CGRect(x: w / 2, y: 0, width: w / 2, height: h))
}

private func pixel(_ image: CGImage, x: Double, y: Double) -> (r: Int, g: Int, b: Int) {
    let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    let px = Int(x * Double(image.width)), py = Int(y * Double(image.height))
    context.draw(image, in: CGRect(x: -px, y: -(image.height - 1 - py), width: image.width, height: image.height))
    let p = context.data!.assumingMemoryBound(to: UInt8.self)
    return (Int(p[0]), Int(p[1]), Int(p[2]))
}

final class ExportTests: XCTestCase {
    private let small = ExportPreset(id: "test", title: "Test", destinations: "", pixelWidth: 270, pixelHeight: 480,
                                     kind: .video, framesPerSecond: 30, duration: 2)
    private let grid = CanvasGrid(aspect: .story916, maxDepth: 3)

    private func request(_ images: [CGImage], preset: ExportPreset? = nil) -> ExportRequest {
        var request = ExportRequest(segments: images.map { ExportSegment(image: $0, focus: nil, grid: grid, events: []) },
                                    style: RenderStyle(shape: .circle, gap: 0.04), background: SIMD3(0.05, 0.05, 0.06),
                                    preset: preset ?? small)
        request.holdDuration = 0.6
        return request
    }

    private func frame(_ asset: AVURLAsset, at seconds: Double) async throws -> CGImage {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return try await generator.image(at: CMTime(seconds: seconds, preferredTimescale: 600)).image
    }

    func testTimelineAddsUp() {
        let one = Exporter.timeline(for: request([twoColor]))
        XCTAssertEqual(one.segments.count, 1)
        XCTAssertEqual(one.frameCount, Int((one.duration * 30).rounded()), accuracy: 1)
        XCTAssertGreaterThan(one.duration, 2.5) // lead-in + 2 s reveal + photo fade + hold
        let three = Exporter.timeline(for: request([twoColor, twoColor, twoColor]))
        XCTAssertEqual(three.segments.count, 3)
        XCTAssertGreaterThan(three.duration, one.duration * 2)
        var long = request(Array(repeating: twoColor, count: 12))
        long.revealDuration = 20
        XCTAssertLessThanOrEqual(Exporter.timeline(for: long).duration, long.maxDuration + 0.05, "journeys are squeezed under the limit")
    }

    func testVideoHasTheRightShapeSoundAndPicture() async throws {
        let request = request([twoColor])
        let url = try await Exporter.export(request)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        XCTAssertEqual(url.pathExtension, "mp4")
        let asset = AVURLAsset(url: url)
        let video = try await asset.loadTracks(withMediaType: .video)
        XCTAssertEqual(video.count, 1)
        let size = try await video[0].load(.naturalSize)
        XCTAssertEqual(size, CGSize(width: 270, height: 480))
        let rate = try await video[0].load(.nominalFrameRate)
        XCTAssertEqual(rate, 30, accuracy: 0.1)
        let duration = try await asset.load(.duration).seconds
        XCTAssertEqual(duration, Exporter.timeline(for: request).duration, accuracy: 0.15)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertEqual(audio.count, 1, "the reveal carries its popping sounds")

        // Starts as one dot of the average color, ends on the real picture.
        let first = pixel(try await frame(asset, at: 0.1), x: 0.5, y: 0.5)
        XCTAssertTrue(first.r > 120 && first.b > 120 && first.g < 60, "opening dot is the red/blue average: \(first)")
        let last = try await frame(asset, at: duration - 0.1)
        let left = pixel(last, x: 0.2, y: 0.5), right = pixel(last, x: 0.8, y: 0.5)
        XCTAssertTrue(left.r > 200 && left.b < 60, "left is red: \(left)")
        XCTAssertTrue(right.b > 200 && right.r < 60, "right is blue: \(right)")
    }

    func testSilentAndHEVC() async throws {
        var request = request([twoColor])
        request.includeSound = false
        request.codec = .hevc
        let url = try await Exporter.export(request)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let asset = AVURLAsset(url: url)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        XCTAssertTrue(audio.isEmpty)
        let track = try await asset.loadTracks(withMediaType: .video)[0]
        let formats = try await track.load(.formatDescriptions)
        XCTAssertEqual(formats.first.map { CMFormatDescriptionGetMediaSubType($0) }, kCMVideoCodecType_HEVC)
    }

    func testJourneyShowsEachPictureInOrder() async throws {
        let request = request([solid(1, 0, 0), solid(0, 1, 0), solid(0, 0, 1)])
        let url = try await Exporter.export(request)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let asset = AVURLAsset(url: url)
        let timeline = Exporter.timeline(for: request)
        var seen: [String] = []
        for segment in timeline.segments {
            let p = pixel(try await frame(asset, at: segment.holdEnd - 0.2), x: 0.5, y: 0.5)
            seen.append(p.r > 180 ? "red" : p.g > 180 ? "green" : p.b > 180 ? "blue" : "other \(p)")
        }
        XCTAssertEqual(seen, ["red", "green", "blue"])
    }

    func testGIFLoopsForever() async throws {
        let gif = ExportPreset(id: "g", title: "GIF", destinations: "", pixelWidth: 120, pixelHeight: 120, kind: .gif,
                               framesPerSecond: 15, duration: 1)
        var request = request([twoColor], preset: gif)
        request.segments[0].grid = CanvasGrid(aspect: .square, maxDepth: 3)
        let url = try await Exporter.export(request)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        XCTAssertEqual(url.pathExtension, "gif")
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        XCTAssertGreaterThan(CGImageSourceGetCount(source), 10)
        let properties = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
        let loop = (properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any])?[kCGImagePropertyGIFLoopCount] as? Int
        XCTAssertEqual(loop, 0)
        let frame = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(frame.width, 120)
        XCTAssertEqual(frame.height, 120)
    }

    func testStillHasExactPresetSize() async throws {
        let still = ExportPreset(id: "s", title: "Still", destinations: "", pixelWidth: 540, pixelHeight: 960, kind: .still)
        let url = try await Exporter.export(request([twoColor], preset: still))
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        XCTAssertEqual(url.pathExtension, "png")
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        let frame = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
        XCTAssertEqual(frame.width, 540)
        XCTAssertEqual(frame.height, 960)
        let poster = try Exporter.poster(request([twoColor]))
        XCTAssertEqual(poster.width, 270)
    }

    func testCancellationLeavesNoFile() async throws {
        var request = request([twoColor], preset: .story)
        request.revealDuration = 10
        let task = Task { try await Exporter.export(request) }
        try await Task.sleep(for: .milliseconds(150))
        task.cancel()
        do {
            let url = try await task.value
            // Finished before the cancel landed on a fast machine: still clean up.
            try? FileManager.default.removeItem(at: url.deletingLastPathComponent())
        } catch {
            let leftovers = (try? FileManager.default.contentsOfDirectory(at: FileManager.default.temporaryDirectory, includingPropertiesForKeys: nil))?
                .filter { $0.lastPathComponent.hasPrefix("Circles-") }
                .flatMap { (try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] } ?? []
            XCTAssertTrue(leftovers.filter { $0.pathExtension == "mp4" }.isEmpty, "a cancelled export must delete its partial file")
        }
    }

    func testFullSizeStoryIsFasterThanRealTime() async throws {
        var request = request([twoColor], preset: .story)
        request.segments[0].grid = CanvasGrid(aspect: .story916, maxDepth: 5)
        request.revealDuration = 3
        let start = Date()
        let url = try await Exporter.export(request)
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let elapsed = Date().timeIntervalSince(start)
        let frames = Exporter.timeline(for: request).frameCount
        print("1080 x 1920 export: \(frames) frames in \(elapsed) s = \(Double(frames) / elapsed) fps")
        XCTAssertGreaterThan(Double(frames) / elapsed, 30)
    }

    /// Set CIRCLES_EXPORT_DIR and CIRCLES_SAMPLE to write real exports of a picture for inspection with ffprobe.
    func testWriteSampleExports() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard let directory = environment["CIRCLES_EXPORT_DIR"], let path = environment["CIRCLES_SAMPLE"],
              let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
              let sample = CGImageSourceCreateImageAtIndex(source, 0, nil) else { throw XCTSkip("no sample requested") }
        for preset in [ExportPreset.story, .squareVideo, .feedPortrait, .gif, .stillSquare] {
            let aspect = preset.matchingAspect
            var request = ExportRequest(
                segments: [ExportSegment(image: sample, focus: nil, grid: .fitting(aspect: aspect, longSidePixels: CGFloat(max(preset.pixelWidth, preset.pixelHeight)), minDotPixels: 5), events: [], caption: "Still life, December 2026")],
                style: RenderStyle(shape: .circle, gap: 0.04), background: SIMD3(0.05, 0.06, 0.08), preset: preset)
            request.revealDuration = 6
            let url = try await Exporter.export(request)
            let target = URL(fileURLWithPath: directory).appendingPathComponent(url.lastPathComponent)
            try? FileManager.default.removeItem(at: target)
            try FileManager.default.moveItem(at: url, to: target)
        }
    }
}
