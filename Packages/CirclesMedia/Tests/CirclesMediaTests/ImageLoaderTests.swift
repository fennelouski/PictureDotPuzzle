import CoreGraphics
import Foundation
import ImageIO
import XCTest
@testable import CirclesMedia

final class ImageLoaderTests: XCTestCase {
    /// A 400 x 200 JPEG stored sideways (orientation 6) with camera, date and GPS tags.
    static let taggedJPEG: Data = {
        let properties: [CFString: Any] = [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: "2024:02:14 21:30:00",
                kCGImagePropertyExifFNumber: 1.78,
                kCGImagePropertyExifExposureTime: 1.0 / 120,
                kCGImagePropertyExifISOSpeedRatings: [64],
                kCGImagePropertyExifLensModel: "iPhone 15 Pro back camera 6.86mm f/1.78",
                kCGImagePropertyExifFocalLenIn35mmFilm: 24,
            ] as [CFString: Any],
            kCGImagePropertyTIFFDictionary: [
                kCGImagePropertyTIFFMake: "Apple",
                kCGImagePropertyTIFFModel: "iPhone 15 Pro",
                kCGImagePropertyTIFFSoftware: "17.3",
            ] as [CFString: Any],
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 38.72, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 9.14, kCGImagePropertyGPSLongitudeRef: "W",
                kCGImagePropertyGPSAltitude: 12.5, kCGImagePropertyGPSAltitudeRef: 0,
            ] as [CFString: Any],
        ]
        return encode([splitImage(width: 400, height: 200, split: 200)], properties: properties)
    }()

    func testOrientationIsAppliedAndDimensionsSwap() throws {
        let loaded = try ImageLoader.load(data: Self.taggedJPEG)
        XCTAssertEqual(loaded.cgImage.width, 200)
        XCTAssertEqual(loaded.cgImage.height, 400)
        XCTAssertEqual(loaded.metadata.pixelWidth, 200)
        XCTAssertEqual(loaded.metadata.pixelHeight, 400)
        // Orientation 6 turns the stored image a quarter clockwise: its left half ends up on top.
        assertColor(pixel(loaded.cgImage, 100, 50), orange)
        assertColor(pixel(loaded.cgImage, 100, 350), blue)
    }

    func testOutputIsNormalizedRGBA() throws {
        let image = try ImageLoader.load(data: Self.taggedJPEG).cgImage
        XCTAssertEqual(image.bitsPerComponent, 8)
        XCTAssertEqual(image.bitsPerPixel, 32)
        XCTAssertEqual(image.bytesPerRow, image.width * 4)
        XCTAssertEqual(image.alphaInfo, .premultipliedLast)
        XCTAssertEqual(image.colorSpace?.name, CGColorSpace.sRGB)
        XCTAssertTrue(ImageLoader.normalized(image, maxPixel: 4096) === image, "already normalized images pass through")
    }

    func testNormalizedConvertsGrayAndCapsSize() throws {
        let context = CGContext(data: nil, width: 300, height: 100, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        context.setFillColor(gray: 1, alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 300, height: 100))
        let image = try XCTUnwrap(ImageLoader.normalized(context.makeImage()!, maxPixel: 150))
        XCTAssertEqual([image.width, image.height, image.bitsPerPixel, image.bytesPerRow], [150, 50, 32, 600])
        XCTAssertEqual(image.alphaInfo, .premultipliedLast)
        assertColor(pixel(image, 75, 25), .white)
    }

    func testMaxPixelCapHoldsAndNeverUpscales() throws {
        let png = encode([splitImage(width: 1000, height: 500, split: 500)], type: "public.png")
        let small = try ImageLoader.load(data: png, maxPixel: 256).cgImage
        XCTAssertEqual([small.width, small.height], [256, 128])
        let full = try ImageLoader.load(data: png, maxPixel: 4096).cgImage
        XCTAssertEqual([full.width, full.height], [1000, 500])
        let tiny = try ImageLoader.load(data: png, maxPixel: -5).cgImage
        XCTAssertEqual(max(tiny.width, tiny.height), 1)
        // The metadata keeps the size of the file, not of the decoded copy.
        XCTAssertEqual(try ImageLoader.load(data: png, maxPixel: 256).metadata.pixelWidth, 1000)
    }

    func testBadDataThrowsTypedErrors() throws {
        let junk = Data((0..<4096).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
        for data in [junk, Data(), Data("not an image".utf8), Self.taggedJPEG.prefix(20)] {
            XCTAssertThrowsError(try ImageLoader.load(data: data)) { error in
                XCTAssertTrue(error is ImageLoadError, "\(error)")
                XCTAssertFalse(error.localizedDescription.isEmpty)
            }
        }
        XCTAssertThrowsError(try ImageLoader.load(data: junk)) { XCTAssertEqual($0 as? ImageLoadError, .notAnImage) }
        // A valid header with the pixel data cut off must fail cleanly, not crash.
        let cut = encode([splitImage(width: 64, height: 64, split: 32)], type: "public.png").prefix(60)
        XCTAssertThrowsError(try ImageLoader.load(data: cut))
    }

    func testAbsurdDeclaredSizeIsRejectedBeforeDecoding() {
        // 48 KB on disk, 400 megapixels once decoded.
        XCTAssertThrowsError(try ImageLoader.load(data: blankPNG(width: 20000, height: 20000))) {
            XCTAssertEqual($0 as? ImageLoadError, .tooLarge)
        }
        XCTAssertTrue(ImageLoader.firstFrames(data: blankPNG(width: 40000, height: 10000), maxFrames: 3, maxPixel: 64).isEmpty)
        // The same builder at a sane size loads, so the rejection above is about size and nothing else.
        XCTAssertEqual(try ImageLoader.load(data: blankPNG(width: 300, height: 200)).cgImage.width, 300)
    }

    func testRecognizedButBrokenFilesFailToDecode() throws {
        // A JPEG whose frame header was overwritten to claim 30000 x 30000.
        var bytes = [UInt8](encode([splitImage(width: 64, height: 64, split: 32)]))
        let frame = try XCTUnwrap(bytes.indices.dropLast(8).first {
            bytes[$0] == 0xFF && (bytes[$0 + 1] == 0xC0 || bytes[$0 + 1] == 0xC2)
        })
        bytes.replaceSubrange(frame + 5..<frame + 9, with: [0x75, 0x30, 0x75, 0x30])
        XCTAssertThrowsError(try ImageLoader.load(data: Data(bytes))) { XCTAssertTrue($0 is ImageLoadError, "\($0)") }
        // A bitmap header with no pixels behind it.
        let header: [UInt8] = [0x42, 0x4D, 54, 0, 0, 0, 0, 0, 0, 0, 54, 0, 0, 0, 40, 0, 0, 0, 16, 0, 0, 0, 16, 0, 0, 0,
                               1, 0, 24, 0] + [UInt8](repeating: 0, count: 24)
        XCTAssertThrowsError(try ImageLoader.load(data: Data(header))) {
            XCTAssertEqual($0 as? ImageLoadError, .decodeFailed)
        }
    }

    func testLoadFromFileURL() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let photo = folder.appendingPathComponent("photo.jpg")
        try Self.taggedJPEG.write(to: photo)
        let loaded = try ImageLoader.load(fileURL: photo, maxPixel: 100)
        XCTAssertEqual([loaded.cgImage.width, loaded.cgImage.height], [50, 100])
        XCTAssertEqual(loaded.metadata.cameraModel, "iPhone 15 Pro")

        let text = folder.appendingPathComponent("notes.txt")
        try Data("hello".utf8).write(to: text)
        XCTAssertThrowsError(try ImageLoader.load(fileURL: text)) { XCTAssertEqual($0 as? ImageLoadError, .notAnImage) }
        XCTAssertThrowsError(try ImageLoader.load(fileURL: folder.appendingPathComponent("missing.jpg"))) {
            XCTAssertEqual($0 as? ImageLoadError, .unreadable)
        }
        XCTAssertThrowsError(try ImageLoader.load(fileURL: URL(string: "https://example.com/a.jpg")!)) {
            XCTAssertEqual($0 as? ImageLoadError, .unreadable)
        }
    }

    func testCropRectMath() {
        // Wide image to a square: full height, centered.
        XCTAssertEqual(ImageLoader.cropRect(width: 400, height: 200, aspect: 1), CGRect(x: 100, y: 0, width: 200, height: 200))
        // Tall image to a square: full width, centered.
        XCTAssertEqual(ImageLoader.cropRect(width: 200, height: 400, aspect: 1), CGRect(x: 0, y: 100, width: 200, height: 200))
        // Square to 16:9 keeps the width.
        XCTAssertEqual(ImageLoader.cropRect(width: 1600, height: 1600, aspect: 16.0 / 9), CGRect(x: 0, y: 350, width: 1600, height: 900))
        // Focus pulls the window, but never past the edge.
        XCTAssertEqual(ImageLoader.cropRect(width: 400, height: 200, aspect: 1, focus: CGPoint(x: 0.6, y: 0.5))?.minX, 140)
        XCTAssertEqual(ImageLoader.cropRect(width: 400, height: 200, aspect: 1, focus: CGPoint(x: 0, y: 0.5))?.minX, 0)
        XCTAssertEqual(ImageLoader.cropRect(width: 400, height: 200, aspect: 1, focus: CGPoint(x: 5, y: -3))?.minX, 200)
        XCTAssertEqual(ImageLoader.cropRect(width: 200, height: 400, aspect: 1, focus: CGPoint(x: 0.5, y: 1))?.minY, 200)
        XCTAssertEqual(ImageLoader.cropRect(width: 400, height: 200, aspect: 1, focus: CGPoint(x: CGFloat.nan, y: 0.5))?.minX, 100)
        // Same aspect keeps everything. Extreme aspects still give at least one pixel.
        XCTAssertEqual(ImageLoader.cropRect(width: 400, height: 200, aspect: 2), CGRect(x: 0, y: 0, width: 400, height: 200))
        XCTAssertEqual(ImageLoader.cropRect(width: 400, height: 200, aspect: 0.0001)?.width, 1)
        for bad in [0, -1, CGFloat.nan, CGFloat.infinity] {
            XCTAssertNil(ImageLoader.cropRect(width: 400, height: 200, aspect: bad))
        }
        XCTAssertNil(ImageLoader.cropRect(width: 0, height: 200, aspect: 1))
    }

    func testCroppedUsesTopLeftFocus() throws {
        // Top half orange, bottom half blue.
        let image = makeImage(width: 200, height: 400) { fill in
            fill(CGRect(x: 0, y: 0, width: 200, height: 200), orange)
            fill(CGRect(x: 0, y: 200, width: 200, height: 200), blue)
        }
        let top = try XCTUnwrap(ImageLoader.cropped(image, toAspect: 1, focus: CGPoint(x: 0.5, y: 0)))
        XCTAssertEqual([top.width, top.height], [200, 200])
        assertColor(pixel(top, 100, 190), orange)
        let bottom = try XCTUnwrap(ImageLoader.cropped(image, toAspect: 1, focus: CGPoint(x: 0.5, y: 1)))
        assertColor(pixel(bottom, 100, 10), blue)
        let middle = try XCTUnwrap(ImageLoader.cropped(image, toAspect: 1))
        assertColor(pixel(middle, 100, 90), orange)
        assertColor(pixel(middle, 100, 110), blue)
        XCTAssertNil(ImageLoader.cropped(image, toAspect: 0))
    }

    func testFirstFramesOfAnimatedGIF() {
        let colors = [orange, blue, RGB.white]
        let frames = colors.map { color in makeImage(width: 40, height: 30) { $0(CGRect(x: 0, y: 0, width: 40, height: 30), color) } }
        let gif = encode(frames, type: "com.compuserve.gif",
                         properties: [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.25]])

        let all = ImageLoader.firstFrames(data: gif, maxFrames: 10, maxPixel: 64)
        XCTAssertEqual(all.count, 3)
        for (frame, color) in zip(all, colors) {
            XCTAssertEqual([frame.image.width, frame.image.height], [40, 30])
            XCTAssertEqual(frame.delay, 0.25, accuracy: 0.011)
            assertColor(pixel(frame.image, 20, 15), color)
        }
        let two = ImageLoader.firstFrames(data: gif, maxFrames: 2, maxPixel: 20)
        XCTAssertEqual(two.count, 2)
        XCTAssertEqual(two.first.map { [$0.image.width, $0.image.height] }, [20, 15])

        // A still image is one frame with the default delay. Junk is no frames.
        let still = ImageLoader.firstFrames(data: Self.taggedJPEG, maxFrames: 5, maxPixel: 64)
        XCTAssertEqual(still.count, 1)
        XCTAssertEqual(still.first?.delay, 0.1)
        XCTAssertEqual(still.first?.image.height, 64, "orientation is applied to frames too")
        XCTAssertTrue(ImageLoader.firstFrames(data: Data("nope".utf8), maxFrames: 5, maxPixel: 64).isEmpty)
        XCTAssertTrue(ImageLoader.firstFrames(data: gif, maxFrames: 0, maxPixel: 64).isEmpty)
    }
}
