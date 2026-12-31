import CoreGraphics
import Foundation
import ImageIO

/// Why an image could not be loaded.
public enum ImageLoadError: Error, LocalizedError, Equatable {
    case unreadable, notAnImage, emptyImage, tooLarge, decodeFailed

    public var errorDescription: String? {
        switch self {
        case .unreadable: return String(localized: "Could not read this file.")
        case .notAnImage: return String(localized: "This is not an image.")
        case .emptyImage: return String(localized: "This image is empty.")
        case .tooLarge: return String(localized: "This image is too large.")
        case .decodeFailed: return String(localized: "Could not open this image.")
        }
    }
}

/// A decoded image with the metadata of the file it came from.
public struct LoadedImage: @unchecked Sendable {
    /// Upright, 8-bit sRGB RGBA, premultiplied alpha last, `bytesPerRow == width * 4`.
    public let cgImage: CGImage
    public let metadata: PhotoMetadata

    public init(cgImage: CGImage, metadata: PhotoMetadata) {
        self.cgImage = cgImage
        self.metadata = metadata
    }
}

/// Decodes untrusted image data into a bounded, normalized `CGImage`. All calls block, so keep them off the main thread.
public enum ImageLoader {
    /// Files declaring more pixels than this are rejected.
    public static let maxSourcePixels = 300_000_000
    /// `maxPixel` arguments are clamped to 1...maxOutputSide.
    public static let maxOutputSide = 8192

    static let sRGB = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    /// Decodes image data with EXIF orientation applied and the long side capped at `maxPixel`.
    public static func load(data: Data, maxPixel: Int = 2048) throws -> LoadedImage {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw ImageLoadError.notAnImage }
        return try load(source, maxPixel: maxPixel)
    }

    /// Decodes an image file without reading the whole file into memory. Security scope is the caller's job.
    public static func load(fileURL: URL, maxPixel: Int = 2048) throws -> LoadedImage {
        guard fileURL.isFileURL, FileManager.default.isReadableFile(atPath: fileURL.path) else {
            throw ImageLoadError.unreadable
        }
        guard let source = CGImageSourceCreateWithURL(fileURL as CFURL, nil) else { throw ImageLoadError.notAnImage }
        return try load(source, maxPixel: maxPixel)
    }

    /// Scales a `CGImage` down so its long side is at most `maxPixel` (never up) and converts it to
    /// 8-bit sRGB RGBA, premultiplied alpha last, tightly packed. Returns the input when it already matches.
    public static func normalized(_ image: CGImage, maxPixel: Int) -> CGImage? {
        let longSide = max(image.width, image.height)
        guard longSide > 0 else { return nil }
        let scale = min(1, Double(min(max(maxPixel, 1), maxOutputSide)) / Double(longSide))
        let width = max(1, Int((Double(image.width) * scale).rounded()))
        let height = max(1, Int((Double(image.height) * scale).rounded()))
        let order = image.bitmapInfo.intersection(.byteOrderMask)
        if scale == 1, image.bitsPerComponent == 8, image.bitsPerPixel == 32, image.bytesPerRow == width * 4,
           image.alphaInfo == .premultipliedLast, order == [] || order == .byteOrder32Big,
           image.colorSpace?.name == CGColorSpace.sRGB {
            return image
        }
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: sRGB,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // A same-size redraw only converts the pixel format, so skip the resampling filter.
        context.interpolationQuality = scale == 1 ? .none : .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }

    /// The aspect-fill crop window, in pixels with a top-left origin, for a `width` x `height` image cropped to
    /// `aspect` (width / height). The window is centered on `focus` (unit coordinates, top-left origin) as far as
    /// the image bounds allow. Nil focus centers it.
    public static func cropRect(width: Int, height: Int, aspect: CGFloat, focus: CGPoint? = nil) -> CGRect? {
        guard width > 0, height > 0, aspect.isFinite, aspect > 0 else { return nil }
        let w = CGFloat(width), h = CGFloat(height)
        var cropW = w, cropH = h
        if w / h > aspect {
            cropW = min(w, max(1, (h * aspect).rounded()))
        } else {
            cropH = min(h, max(1, (w / aspect).rounded()))
        }
        func unit(_ v: CGFloat?) -> CGFloat {
            guard let v, v.isFinite else { return 0.5 }
            return min(max(v, 0), 1)
        }
        let x = min(max((unit(focus?.x) * w - cropW / 2).rounded(), 0), w - cropW)
        let y = min(max((unit(focus?.y) * h - cropH / 2).rounded(), 0), h - cropH)
        return CGRect(x: x, y: y, width: cropW, height: cropH)
    }

    /// Aspect-fill crop to width / height = `aspect`. See `cropRect` for how `focus` positions the window.
    /// The result shares the source's pixels, so call `normalized` if you need tightly packed rows.
    public static func cropped(_ image: CGImage, toAspect aspect: CGFloat, focus: CGPoint? = nil) -> CGImage? {
        cropRect(width: image.width, height: image.height, aspect: aspect, focus: focus).flatMap(image.cropping(to:))
    }

    /// The first frames of an animated GIF, APNG, HEICS or WebP, each normalized like `load`, with its delay in
    /// seconds. A still image gives one frame. Bad data gives an empty array.
    public static func firstFrames(data: Data, maxFrames: Int, maxPixel: Int) -> [(image: CGImage, delay: Double)] {
        guard maxFrames > 0, let source = CGImageSourceCreateWithData(data as CFData, nil) else { return [] }
        var frames: [(image: CGImage, delay: Double)] = []
        for index in 0..<min(CGImageSourceGetCount(source), maxFrames) {
            guard (try? validate(source, index: index)) != nil,
                  let image = decode(source, index: index, maxPixel: maxPixel) else { break }
            frames.append((image, delay(source, index: index)))
        }
        return frames
    }

    /// Draws `image` scaled to `width` x `height` and returns its sRGB RGBA bytes: premultiplied alpha,
    /// row-major, top row first.
    public static func rgbaBytes(_ image: CGImage, width: Int, height: Int) -> [UInt8]? {
        guard (1...maxOutputSide).contains(width), (1...maxOutputSide).contains(height) else { return nil }
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: sRGB,
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        return drawn ? bytes : nil
    }

    // MARK: - Private

    private static func load(_ source: CGImageSource, maxPixel: Int) throws -> LoadedImage {
        try validate(source, index: 0)
        guard let image = decode(source, index: 0, maxPixel: maxPixel) else { throw ImageLoadError.decodeFailed }
        return LoadedImage(cgImage: image, metadata: PhotoMetadata.read(from: source))
    }

    /// Throws unless the image at `index` exists and declares a sane size.
    private static func validate(_ source: CGImageSource, index: Int) throws {
        guard index < CGImageSourceGetCount(source),
              let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] else {
            throw ImageLoadError.notAnImage
        }
        // ImageIO reports no size at all for files it recognizes but cannot parse.
        guard let width = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue,
              let height = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue else {
            throw ImageLoadError.decodeFailed
        }
        guard width > 0, height > 0 else { throw ImageLoadError.emptyImage }
        guard width <= maxSourcePixels / height else { throw ImageLoadError.tooLarge }
    }

    /// Decodes through the thumbnail path so the full-size image is never held in memory.
    private static func decode(_ source: CGImageSource, index: Int, maxPixel: Int) -> CGImage? {
        let side = min(max(maxPixel, 1), maxOutputSide)
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary)
            .flatMap { normalized($0, maxPixel: side) }
    }

    private static func delay(_ source: CGImageSource, index: Int) -> Double {
        let props = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any] ?? [:]
        let keys = [
            (kCGImagePropertyGIFDictionary, kCGImagePropertyGIFUnclampedDelayTime),
            (kCGImagePropertyPNGDictionary, kCGImagePropertyAPNGUnclampedDelayTime),
            (kCGImagePropertyHEICSDictionary, kCGImagePropertyHEICSUnclampedDelayTime),
            (kCGImagePropertyWebPDictionary, kCGImagePropertyWebPUnclampedDelayTime),
        ]
        for (dictionary, key) in keys {
            // Like browsers, treat missing or near-zero delays as 100 ms.
            if let seconds = ((props[dictionary] as? [CFString: Any])?[key] as? NSNumber)?.doubleValue,
               seconds >= 0.011, seconds <= 60 {
                return seconds
            }
        }
        return 0.1
    }
}
