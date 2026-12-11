import CoreGraphics
import Foundation
import ImageIO
import XCTest
import zlib
@testable import CirclesMedia

let orange = RGB(r: 1, g: 0.6, b: 0)
let blue = RGB(r: 0, g: 0.2, b: 1)

/// Draws a test image. Rects passed to `fill` use a top-left origin, like the package's public API.
func makeImage(width: Int, height: Int, opaque: Bool = true, draw: (_ fill: (CGRect, RGB) -> Void) -> Void) -> CGImage {
    let alpha: CGImageAlphaInfo = opaque ? .noneSkipLast : .premultipliedLast
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: alpha.rawValue)!
    draw { rect, color in
        context.setFillColor(color.cgColor)
        context.fill(CGRect(x: rect.minX, y: CGFloat(height) - rect.maxY, width: rect.width, height: rect.height))
    }
    return context.makeImage()!
}

/// A `width` x `height` image split by a vertical line: `left` up to `split`, `right` after it.
func splitImage(width: Int, height: Int, split: Int, left: RGB = orange, right: RGB = blue) -> CGImage {
    makeImage(width: width, height: height) { fill in
        fill(CGRect(x: 0, y: 0, width: split, height: height), left)
        fill(CGRect(x: split, y: 0, width: width - split, height: height), right)
    }
}

/// Encodes frames with ImageIO. Each frame gets `properties`.
func encode(_ images: [CGImage], type: String = "public.jpeg", properties: [CFString: Any] = [:],
            file: StaticString = #filePath, line: UInt = #line) -> Data {
    let data = NSMutableData()
    let destination = CGImageDestinationCreateWithData(data, type as CFString, images.count, nil)!
    var all = properties
    all[kCGImageDestinationLossyCompressionQuality] = 1
    for image in images { CGImageDestinationAddImage(destination, image, all as CFDictionary) }
    XCTAssertTrue(CGImageDestinationFinalize(destination), "could not encode \(type)", file: file, line: line)
    return data as Data
}

/// The straight (not premultiplied) color of one pixel, top-left origin.
func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> RGB {
    let bytes = ImageLoader.rgbaBytes(image, width: image.width, height: image.height)!
    let i = (y * image.width + x) * 4
    return RGB(r: Double(bytes[i]) / 255, g: Double(bytes[i + 1]) / 255, b: Double(bytes[i + 2]) / 255)
}

func assertColor(_ actual: RGB, _ expected: RGB, tolerance: Double = 0.08,
                 file: StaticString = #filePath, line: UInt = #line) {
    let off = max(abs(actual.r - expected.r), abs(actual.g - expected.g), abs(actual.b - expected.b))
    XCTAssertLessThanOrEqual(off, tolerance, "\(actual.hex) is not \(expected.hex)", file: file, line: line)
}

/// A fixed calendar so date rules do not depend on the machine running the tests.
let utc: Calendar = {
    var calendar = Calendar(identifier: .gregorian)
    calendar.timeZone = TimeZone(identifier: "UTC")!
    calendar.locale = Locale(identifier: "en_US")
    return calendar
}()

func date(_ year: Int, _ month: Int, _ day: Int, hour: Int = 12, in calendar: Calendar = utc) -> Date {
    calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
}

/// A valid 1-bit grayscale PNG of zeros, built by hand so huge sizes cost almost nothing to make.
func blankPNG(width: Int, height: Int) -> Data {
    func big(_ value: Int) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: value >> (24 - 8 * $0)) } }
    func chunk(_ type: String, _ body: [UInt8]) -> [UInt8] {
        let typed = Array(type.utf8) + body
        return big(body.count) + typed + big(Int(crc32(0, typed, uInt(typed.count))))
    }
    let raw = [UInt8](repeating: 0, count: height * ((width + 7) / 8 + 1))
    var size = compressBound(uLong(raw.count))
    var packed = [UInt8](repeating: 0, count: Int(size))
    compress2(&packed, &size, raw, uLong(raw.count), 9)
    return Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        + chunk("IHDR", big(width) + big(height) + [1, 0, 0, 0, 0])
        + chunk("IDAT", Array(packed.prefix(Int(size))))
        + chunk("IEND", []))
}
