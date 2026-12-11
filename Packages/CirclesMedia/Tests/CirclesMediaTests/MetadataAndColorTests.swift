import CoreGraphics
import Foundation
import ImageIO
import XCTest
@testable import CirclesMedia

final class MetadataAndColorTests: XCTestCase {
    func testMetadataRoundTripsThroughAFile() throws {
        let meta = try ImageLoader.load(data: ImageLoaderTests.taggedJPEG).metadata
        XCTAssertEqual(meta.cameraMake, "Apple")
        XCTAssertEqual(meta.cameraModel, "iPhone 15 Pro")
        XCTAssertEqual(meta.software, "17.3")
        XCTAssertEqual(meta.lensModel, "iPhone 15 Pro back camera 6.86mm f/1.78")
        XCTAssertEqual(meta.focalLength35mm, 24)
        XCTAssertEqual(try XCTUnwrap(meta.aperture), 1.78, accuracy: 0.001)
        XCTAssertEqual(try XCTUnwrap(meta.exposureTime), 1.0 / 120, accuracy: 0.0001)
        XCTAssertEqual(meta.iso, 64)
        XCTAssertEqual(try XCTUnwrap(meta.latitude), 38.72, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(meta.longitude), -9.14, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(meta.altitude), 12.5, accuracy: 0.01)
        XCTAssertEqual(meta.typeIdentifier, "public.jpeg")
        XCTAssertEqual(meta.frameCount, 1)
        XCTAssertFalse(meta.hasDepth)
        XCTAssertFalse(meta.hasAlpha)
        XCTAssertFalse(meta.isLikelyScreenshot)
        XCTAssertTrue(meta.isPanorama, "exactly 2:1 counts")

        // EXIF wall time is read as local time.
        let taken = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: try XCTUnwrap(meta.captureDate))
        XCTAssertEqual([taken.year, taken.month, taken.day, taken.hour, taken.minute], [2024, 2, 14, 21, 30])
        XCTAssertEqual(meta.timeOfDay, .night)
        XCTAssertNotNil(meta.dateSummary)

        XCTAssertEqual(meta.cameraSummary, "iPhone 15 Pro, f/1.8, 1/120 s, ISO 64")
        XCTAssertEqual(meta.coordinateSummary, "38.72° N, 9.14° W")

        let decoded = try JSONDecoder().decode(PhotoMetadata.self, from: JSONEncoder().encode(meta))
        XCTAssertEqual(decoded, meta)
    }

    func testPlainImagesHaveNoCameraInfo() throws {
        let meta = try ImageLoader.load(data: encode([splitImage(width: 64, height: 64, split: 32)])).metadata
        XCTAssertNil(meta.captureDate)
        XCTAssertNil(meta.latitude)
        XCTAssertNil(meta.cameraSummary)
        XCTAssertNil(meta.coordinateSummary)
        XCTAssertNil(meta.dateSummary)
        XCTAssertNil(meta.timeOfDay)
    }

    func testScreenshotAlphaAndPanoramaHeuristics() throws {
        let screen = splitImage(width: 1170, height: 2532, split: 600)
        let screenshot = try ImageLoader.load(data: encode([screen], type: "public.png"), maxPixel: 64).metadata
        XCTAssertTrue(screenshot.isLikelyScreenshot)
        XCTAssertTrue(screenshot.isPanorama, "2532 is more than twice 1170")
        XCTAssertEqual(screenshot.typeIdentifier, "public.png")
        // The same pixels as a JPEG, a small PNG, or a PNG with alpha are not screenshots.
        XCTAssertFalse(try ImageLoader.load(data: encode([screen]), maxPixel: 64).metadata.isLikelyScreenshot)
        let icon = encode([splitImage(width: 128, height: 128, split: 64)], type: "public.png")
        XCTAssertFalse(try ImageLoader.load(data: icon).metadata.isLikelyScreenshot)
        let sticker = makeImage(width: 800, height: 800, opaque: false) { $0(CGRect(x: 200, y: 200, width: 400, height: 400), orange) }
        let stickerMeta = try ImageLoader.load(data: encode([sticker], type: "public.png")).metadata
        XCTAssertTrue(stickerMeta.hasAlpha)
        XCTAssertFalse(stickerMeta.isLikelyScreenshot)

        XCTAssertTrue(PhotoMetadata(pixelWidth: 4000, pixelHeight: 2000).isPanorama)
        XCTAssertFalse(PhotoMetadata(pixelWidth: 4000, pixelHeight: 2001).isPanorama)
        XCTAssertFalse(PhotoMetadata(pixelWidth: 0, pixelHeight: 0).isPanorama)
    }

    func testInvalidTagsAreDropped() throws {
        let properties: [CFString: Any] = [
            kCGImagePropertyExifDictionary: [
                kCGImagePropertyExifDateTimeOriginal: "0000:00:00 00:00:00",
                kCGImagePropertyExifFNumber: 0,
            ] as [CFString: Any],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFModel: "   "] as [CFString: Any],
            // What a camera without a GPS fix writes.
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 0, kCGImagePropertyGPSLatitudeRef: "N",
                kCGImagePropertyGPSLongitude: 0, kCGImagePropertyGPSLongitudeRef: "E",
            ] as [CFString: Any],
        ]
        let meta = try ImageLoader.load(data: encode([splitImage(width: 64, height: 64, split: 32)], properties: properties)).metadata
        XCTAssertNil(meta.captureDate)
        XCTAssertNil(meta.aperture)
        XCTAssertNil(meta.cameraModel)
        XCTAssertNil(meta.coordinateSummary)
    }

    func testSummariesFormatAndSurviveAbsurdValues() {
        var meta = PhotoMetadata(pixelWidth: 10, pixelHeight: 10)
        XCTAssertNil(meta.cameraSummary)
        meta.cameraMake = "Canon"
        meta.aperture = 4
        meta.exposureTime = 2.5
        XCTAssertEqual(meta.cameraSummary, "Canon, f/4, 2.5 s")
        meta.exposureTime = 1e-300
        meta.iso = .infinity
        meta.aperture = .nan
        XCTAssertNotNil(meta.cameraSummary)
        meta.latitude = -33.865
        XCTAssertNil(meta.coordinateSummary)
        meta.longitude = 151.21
        XCTAssertEqual(meta.coordinateSummary, "33.87° S, 151.21° E")
    }

    func testTimeOfDayBandsAndDateSummary() {
        var meta = PhotoMetadata(pixelWidth: 10, pixelHeight: 10)
        let expected: [(Int, PhotoMetadata.TimeOfDay)] = [(0, .night), (4, .night), (5, .dawn), (7, .dawn), (8, .day),
                                                         (16, .day), (17, .dusk), (20, .dusk), (21, .night), (23, .night)]
        for (hour, band) in expected {
            meta.captureDate = date(2024, 6, 1, hour: hour)
            XCTAssertEqual(meta.timeOfDay(in: utc), band, "hour \(hour)")
        }
        XCTAssertEqual(meta.dateSummary(in: utc), "Jun 1, 2024")
    }

    func testRGB() {
        XCTAssertEqual(RGB(r: 1, g: 0.5, b: 0).hex, "#FF8000")
        XCTAssertEqual(RGB(r: 2, g: -1, b: .nan).hex, "#FF0000")
        XCTAssertEqual(RGB.white.luminance, 1, accuracy: 1e-9)
        XCTAssertEqual(RGB.black.mixed(with: .white, amount: 0.25), RGB(r: 0.25, g: 0.25, b: 0.25))
        XCTAssertEqual(orange.mixed(with: blue, amount: 7), blue)
        XCTAssertEqual(RGB(r: 0.3, g: 0.3, b: 0.3).saturation, 0)
        XCTAssertEqual(RGB(hue: 0, saturation: 1, brightness: 1), RGB(r: 1, g: 0, b: 0))
        XCTAssertEqual(RGB(hue: 1.0 / 3, saturation: 1, brightness: 1).hex, "#00FF00")
        XCTAssertEqual(RGB(hue: 1, saturation: 1, brightness: 1).hex, "#FF0000", "hue wraps")
        XCTAssertEqual(RGB(hue: .nan, saturation: 1, brightness: 1).hex, "#FF0000")
        for color in [orange, blue, RGB(r: 0.2, g: 0.9, b: 0.4), RGB(r: 0.7, g: 0.1, b: 0.6), RGB(r: 0.1, g: 0.5, b: 0.5)] {
            let back = RGB(hue: color.hue, saturation: color.saturation, brightness: color.brightness)
            assertColor(back, color, tolerance: 1e-9)
        }
        XCTAssertEqual(orange.cgColor.components?.map { ($0 * 100).rounded() }, [100, 60, 0, 100])
        XCTAssertEqual(orange.cgColor.colorSpace?.name, CGColorSpace.sRGB)
    }

    func testPaletteOfATwoColorImage() {
        // 300 of 480 columns orange, the rest blue. The split lands on a downsample cell edge.
        let palette = Palette.extract(from: splitImage(width: 480, height: 480, split: 300))
        XCTAssertEqual(palette.dominant.count, 2)
        assertColor(palette.dominant[0], orange)
        assertColor(palette.dominant[1], blue)
        assertColor(palette.average, orange.mixed(with: blue, amount: 0.375), tolerance: 0.03)
        // Both colors are fully saturated, so either may be the vibrant one.
        XCTAssertTrue(palette.dominant.contains { $0 == palette.vibrant })
        XCTAssertFalse(palette.isDark)
        XCTAssertEqual(palette, Palette.extract(from: splitImage(width: 480, height: 480, split: 300)), "deterministic")
    }

    func testPaletteEdgeCases() throws {
        let black = Palette.extract(from: makeImage(width: 64, height: 64) { $0(CGRect(x: 0, y: 0, width: 64, height: 64), .black) })
        XCTAssertTrue(black.isDark)
        XCTAssertNil(black.vibrant)
        XCTAssertEqual(black.dominant.count, 1)
        assertColor(black.dominant[0], .black, tolerance: 0.01)

        // Transparent pixels are ignored: a small opaque patch decides the whole palette.
        let sticker = makeImage(width: 100, height: 100, opaque: false) { $0(CGRect(x: 40, y: 40, width: 30, height: 30), blue) }
        let stickerPalette = Palette.extract(from: sticker)
        assertColor(stickerPalette.average, blue)
        assertColor(stickerPalette.dominant[0], blue)
        let clear = Palette.extract(from: makeImage(width: 10, height: 10, opaque: false) { _ in })
        XCTAssertEqual(clear.dominant.count, 1)

        // A rainbow of many hues still gives 1 to 5 distinct colors, and a small accent can be the vibrant one.
        let busy = makeImage(width: 240, height: 240) { fill in
            for i in 0..<24 {
                fill(CGRect(x: i * 10, y: 0, width: 10, height: 240), RGB(hue: Double(i) / 24, saturation: 0.9, brightness: 0.9))
            }
        }
        let busyPalette = Palette.extract(from: busy)
        XCTAssertTrue((1...5).contains(busyPalette.dominant.count))
        for (i, a) in busyPalette.dominant.enumerated() {
            for b in busyPalette.dominant.dropFirst(i + 1) {
                XCTAssertGreaterThan(abs(a.r - b.r) + abs(a.g - b.g) + abs(a.b - b.b), 0.2, "dominant colors are distinct")
            }
        }
        let accent = makeImage(width: 200, height: 200) { fill in
            fill(CGRect(x: 0, y: 0, width: 200, height: 200), RGB(r: 0.5, g: 0.5, b: 0.5))
            fill(CGRect(x: 0, y: 0, width: 200, height: 4), RGB(r: 1, g: 0, b: 0))  // 2% of the image
        }
        let accentPalette = Palette.extract(from: accent)
        XCTAssertEqual(accentPalette.dominant.count, 1)
        assertColor(try XCTUnwrap(accentPalette.vibrant), RGB(r: 1, g: 0, b: 0), tolerance: 0.15)
    }
}
