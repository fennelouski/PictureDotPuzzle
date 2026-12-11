import CoreGraphics
import CoreVideo
import Foundation
import ImageIO
import XCTest
@testable import CirclesMedia

final class SaliencyAndDepthTests: XCTestCase {
    /// A dark 256 x 256 image with one bright blob centered at (64, 64) from the top-left.
    static let blob: CGImage = {
        let context = CGContext(data: nil, width: 256, height: 256, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.setFillColor(RGB(r: 0.08, g: 0.08, b: 0.1).cgColor)
        context.fill(CGRect(x: 0, y: 0, width: 256, height: 256))
        context.setFillColor(RGB(r: 1, g: 0.85, b: 0.1).cgColor)
        context.fillEllipse(in: CGRect(x: 64 - 28, y: (256 - 64) - 28, width: 56, height: 56))  // CG origin is bottom-left
        return context.makeImage()!
    }()

    func testWeightMapShapeAndBounds() {
        for (columns, rows) in [(8, 8), (5, 13), (100, 3), (1, 1)] {
            for map in [Saliency.weightMap(for: Self.blob, columns: columns, rows: rows),
                        Saliency.centerWeightMap(columns: columns, rows: rows)] {
                XCTAssertEqual(map.count, columns * rows)
                XCTAssertGreaterThanOrEqual(map.min()!, Saliency.floor)
                XCTAssertLessThanOrEqual(map.max()!, 1)
            }
        }
        XCTAssertTrue(Saliency.weightMap(for: Self.blob, columns: 0, rows: 4).isEmpty)
        XCTAssertTrue(Saliency.centerWeightMap(columns: 4, rows: -1).isEmpty)
    }

    func testCenterFallbackPeaksInTheMiddle() {
        let map = Saliency.centerWeightMap(columns: 9, rows: 7)
        XCTAssertEqual(map.max(), map[3 * 9 + 4])
        XCTAssertGreaterThan(map[3 * 9 + 4], 0.95)
        XCTAssertLessThan(map[0], 0.2)
        XCTAssertEqual(map[0], map[map.count - 1], accuracy: 1e-6)
        XCTAssertEqual(map[2], map[6], accuracy: 1e-6, "symmetric left to right")
    }

    func testVisionRectConversion() {
        // A box hugging Vision's bottom-left corner sits at the bottom of a top-left space.
        let low = Saliency.topLeftRect(CGRect(x: 0.1, y: 0, width: 0.2, height: 0.25))
        XCTAssertEqual(low.minX, 0.1, accuracy: 1e-9)
        XCTAssertEqual(low.minY, 0.75, accuracy: 1e-9)
        XCTAssertEqual(low.maxY, 1, accuracy: 1e-9)
        let high = Saliency.topLeftRect(CGRect(x: 0.5, y: 0.9, width: 0.3, height: 0.1))
        XCTAssertEqual(high.minY, 0, accuracy: 1e-9)
        // Boxes that poke outside the image are clipped.
        XCTAssertEqual(Saliency.topLeftRect(CGRect(x: -0.2, y: 0.5, width: 0.4, height: 0.9)).minX, 0)
        XCTAssertLessThanOrEqual(Saliency.topLeftRect(CGRect(x: -0.2, y: 0.5, width: 0.4, height: 0.9)).height, 1)
    }

    func testNoFacesInABlob() {
        XCTAssertTrue(Saliency.faceRects(for: Self.blob).isEmpty)
    }

    func testVisionSaliencyFindsTheTopLeftBlob() throws {
        guard Saliency.heatMap(for: Self.blob) != nil else {
            throw XCTSkip("Vision saliency is not available here. The fallback path is covered separately.")
        }
        let map = Saliency.weightMap(for: Self.blob, columns: 8, rows: 8)
        func quadrant(_ x: Int, _ y: Int) -> Float {
            var sum: Float = 0
            for row in 0..<4 { for column in 0..<4 { sum += map[(y * 4 + row) * 8 + x * 4 + column] } }
            return sum
        }
        let topLeft = quadrant(0, 0)
        XCTAssertGreaterThan(topLeft, quadrant(0, 1) * 1.5, "a vertical flip would put the heat bottom-left")
        XCTAssertGreaterThan(topLeft, quadrant(1, 0) * 1.5)
        XCTAssertGreaterThan(topLeft, quadrant(1, 1) * 1.5)
        XCTAssertEqual(map.max()!, 1, accuracy: 1e-5, "maps are stretched to peak at 1")

        let focus = Saliency.focusPoint(for: Self.blob)
        XCTAssertEqual(focus.x, 0.25, accuracy: 0.12)
        XCTAssertEqual(focus.y, 0.25, accuracy: 0.12)
    }

    func testResampledKeepsLayout() throws {
        // 2 x 2 grid, bright only top-left, blown up to 4 x 4 and shrunk back.
        let big = try XCTUnwrap(resampled([1, 0, 0, 0], width: 2, height: 2, toWidth: 4, toHeight: 4))
        XCTAssertEqual(big.count, 16)
        XCTAssertGreaterThan(big[0], 0.8)
        XCTAssertLessThan(big[15], 0.1)
        XCTAssertLessThan(big[3], 0.2)
        let small = try XCTUnwrap(resampled(big, width: 4, height: 4, toWidth: 2, toHeight: 2))
        XCTAssertGreaterThan(small[0], small[1] + 0.5)
        XCTAssertNil(resampled([1, 2, 3], width: 2, height: 2, toWidth: 4, toHeight: 4))
        XCTAssertNil(resampled([1], width: 1, height: 1, toWidth: 0, toHeight: 4))
    }

    // MARK: - Depth

    func testOrientedMatchesImageIOForEveryOrientation() throws {
        // A 4 x 3 board of distinct grays, stored with each EXIF orientation. ImageIO turns the pixels upright,
        // and `oriented` must move the grid cells to the same places.
        let stored: [Float] = (0..<12).map { Float($0 + 1) / 13 }
        let board = makeImage(width: 64, height: 48) { fill in
            for row in 0..<3 {
                for column in 0..<4 {
                    let gray = Double(stored[row * 4 + column])
                    fill(CGRect(x: column * 16, y: row * 16, width: 16, height: 16), RGB(r: gray, g: gray, b: gray))
                }
            }
        }
        for orientation in 1...8 {
            let tiff = encode([board], type: "public.tiff", properties: [kCGImagePropertyOrientation: orientation])
            let upright = try ImageLoader.load(data: tiff).cgImage
            let columns = upright.width / 16, rows = upright.height / 16
            XCTAssertEqual(columns, orientation >= 5 ? 3 : 4, "orientation \(orientation)")
            var seen: [Float] = []
            for row in 0..<rows { for column in 0..<columns { seen.append(Float(pixel(upright, column * 16 + 8, row * 16 + 8).r)) } }
            let turned = DepthMap.oriented(stored, width: 4, height: 3, orientation: orientation)
            XCTAssertEqual(turned.count, 12)
            for (a, b) in zip(turned, seen) { XCTAssertEqual(a, b, accuracy: 0.02, "orientation \(orientation)") }
        }
        XCTAssertEqual(DepthMap.oriented(stored, width: 4, height: 3, orientation: 99), stored)
    }

    /// A 64 x 48 JPEG whose disparity map says the stored left half is near, saved with the given orientation.
    private func depthPhoto(orientation: Int, type: String = "public.jpeg", mapWidth w: Int = 64, mapHeight h: Int = 48) throws -> Data {
        var disparity = [Float](repeating: 0.5, count: w * h)
        for y in 0..<h { for x in 0..<w / 2 { disparity[y * w + x] = 2 } }
        let info: [CFString: Any] = [
            kCGImageAuxiliaryDataInfoData: disparity.withUnsafeBytes { Data($0) },
            kCGImageAuxiliaryDataInfoDataDescription: [
                kCGImagePropertyWidth: w, kCGImagePropertyHeight: h, kCGImagePropertyBytesPerRow: w * 4,
                kCGImagePropertyPixelFormat: kCVPixelFormatType_DisparityFloat32,
            ] as [CFString: Any],
        ]
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, type as CFString, 1, nil))
        CGImageDestinationAddImage(destination, splitImage(width: 64, height: 48, split: 32),
                                   [kCGImagePropertyOrientation: orientation] as CFDictionary)
        CGImageDestinationAddAuxiliaryDataInfo(destination, kCGImageAuxiliaryDataTypeDisparity, info as CFDictionary)
        guard CGImageDestinationFinalize(destination),
              let source = CGImageSourceCreateWithData(data, nil),
              CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, kCGImageAuxiliaryDataTypeDisparity) != nil else {
            throw XCTSkip("This system cannot write \(type) files with depth data.")
        }
        return data as Data
    }

    func testDepthWeightMapFromAFile() throws {
        let flat = try depthPhoto(orientation: 1)
        let map = try XCTUnwrap(DepthMap.weightMap(fromImageData: flat, columns: 4, rows: 3))
        XCTAssertEqual(map.count, 12)
        for row in 0..<3 {
            XCTAssertEqual(map[row * 4], 1, accuracy: 0.05, "left is near")
            XCTAssertEqual(map[row * 4 + 3], 0, accuracy: 0.05, "right is far")
        }
        XCTAssertTrue(map.allSatisfy { (0...1).contains($0) })
        XCTAssertTrue(try ImageLoader.load(data: flat).metadata.hasDepth)

        // Stored sideways: the stored left half becomes the top of the upright photo.
        let sideways = try depthPhoto(orientation: 6)
        let upright = try XCTUnwrap(DepthMap.weightMap(fromImageData: sideways, columns: 3, rows: 4))
        XCTAssertEqual(upright.count, 12)
        for column in 0..<3 {
            XCTAssertEqual(upright[column], 1, accuracy: 0.05, "top is near")
            XCTAssertEqual(upright[9 + column], 0, accuracy: 0.05, "bottom is far")
        }
    }

    func testDepthWeightMapFromHEIC() throws {
        let heic = try depthPhoto(orientation: 3, type: "public.heic")
        let map = try XCTUnwrap(DepthMap.weightMap(fromImageData: heic, columns: 2, rows: 1))
        // HEIC stores the map lossily, so allow more slack.
        XCTAssertEqual(map[0], 0, accuracy: 0.15, "upside down: the near half is now on the right")
        XCTAssertEqual(map[1], 1, accuracy: 0.15)
    }

    func testFilesWithoutDepthGiveNil() {
        XCTAssertNil(DepthMap.weightMap(fromImageData: ImageLoaderTests.taggedJPEG, columns: 4, rows: 4))
        XCTAssertNil(DepthMap.weightMap(fromImageData: Data("junk".utf8), columns: 4, rows: 4))
        XCTAssertNil(DepthMap.weightMap(fromImageData: Data(), columns: 4, rows: 4))
    }

    func testOversizedDepthMapsAreIgnoredWithoutDecoding() throws {
        let widest = try depthPhoto(orientation: 1, mapWidth: DepthMap.maxSide, mapHeight: 8)
        XCTAssertNotNil(DepthMap.weightMap(fromImageData: widest, columns: 4, rows: 3))
        let tooWide = try depthPhoto(orientation: 1, mapWidth: DepthMap.maxSide + 2, mapHeight: 8)
        XCTAssertNil(DepthMap.weightMap(fromImageData: tooWide, columns: 4, rows: 3))
        XCTAssertFalse(try ImageLoader.load(data: tooWide).metadata.hasDepth)
    }

    func testNearnessDecodesHalfFloatDepthAndRejectsBadDescriptions() throws {
        // Half floats: 1 m, 2 m, a NaN hole, 0.5 m. Depth is meters, so 0.5 m is nearest.
        let halves: [UInt16] = [0x3C00, 0x4000, 0x7E00, 0x3800]
        func info(width: Int, height: Int, rowBytes: Int, format: OSType, data: Data) -> [CFString: Any] {
            [kCGImageAuxiliaryDataInfoData: data,
             kCGImageAuxiliaryDataInfoDataDescription: [
                kCGImagePropertyWidth: width, kCGImagePropertyHeight: height,
                kCGImagePropertyBytesPerRow: rowBytes, kCGImagePropertyPixelFormat: format,
             ] as [CFString: Any]]
        }
        let data = halves.withUnsafeBytes { Data($0) }
        let near = try XCTUnwrap(DepthMap.nearness(info(width: 2, height: 2, rowBytes: 4, format: kCVPixelFormatType_DepthFloat16, data: data)))
        XCTAssertEqual([near.width, near.height], [2, 2])
        XCTAssertEqual(near.values[0], 1.0 / 3, accuracy: 1e-4)
        XCTAssertEqual(near.values[1], 0, accuracy: 1e-6)
        XCTAssertEqual(near.values[2], 0, accuracy: 1e-6, "holes count as far")
        XCTAssertEqual(near.values[3], 1, accuracy: 1e-6)

        // Lies about size, unknown formats and flat maps are refused.
        XCTAssertNil(DepthMap.nearness(info(width: 200, height: 200, rowBytes: 400, format: kCVPixelFormatType_DepthFloat16, data: data)))
        XCTAssertNil(DepthMap.nearness(info(width: 2, height: 2, rowBytes: 1, format: kCVPixelFormatType_DepthFloat16, data: data)))
        XCTAssertNil(DepthMap.nearness(info(width: 2, height: 2, rowBytes: Int.max, format: kCVPixelFormatType_DepthFloat16, data: data)))
        XCTAssertNil(DepthMap.nearness(info(width: -2, height: 2, rowBytes: 4, format: kCVPixelFormatType_DepthFloat16, data: data)))
        XCTAssertNil(DepthMap.nearness(info(width: 2, height: 2, rowBytes: 4, format: kCVPixelFormatType_32BGRA, data: data)))
        let flat = [Float](repeating: 1.5, count: 4).withUnsafeBytes { Data($0) }
        XCTAssertNil(DepthMap.nearness(info(width: 2, height: 2, rowBytes: 8, format: kCVPixelFormatType_DisparityFloat32, data: flat)))
        XCTAssertNil(DepthMap.nearness([:]))
    }
}
