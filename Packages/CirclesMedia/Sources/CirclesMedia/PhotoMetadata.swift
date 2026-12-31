import Foundation
import ImageIO

/// What an image file says about itself. Every string and number is validated on read.
public struct PhotoMetadata: Codable, Sendable, Equatable {
    /// Rough part of the day a photo was taken in.
    public enum TimeOfDay: String, Codable, Sendable {
        case night, dawn, day, dusk
    }

    /// Capture time. EXIF stores wall time without a zone, so this is read in the current time zone.
    public var captureDate: Date?
    /// Degrees, north positive.
    public var latitude: Double?
    /// Degrees, east positive.
    public var longitude: Double?
    /// Meters above sea level.
    public var altitude: Double?
    public var cameraMake: String?
    public var cameraModel: String?
    public var lensModel: String?
    public var focalLength35mm: Double?
    /// The f-number.
    public var aperture: Double?
    /// Seconds.
    public var exposureTime: Double?
    public var iso: Double?
    public var software: String?
    public var colorProfile: String?
    /// Uniform type identifier of the file, like "public.jpeg".
    public var typeIdentifier: String?
    /// Width of the original file in pixels, after applying EXIF orientation.
    public var pixelWidth: Int
    /// Height of the original file in pixels, after applying EXIF orientation.
    public var pixelHeight: Int
    /// True when the file carries a portrait depth or disparity map.
    public var hasDepth: Bool
    public var hasAlpha: Bool
    /// Number of images in the file. More than one for animations.
    public var frameCount: Int
    /// Heuristic: tagged as a screenshot, or a large opaque PNG with no camera info.
    public var isLikelyScreenshot: Bool

    public init(
        captureDate: Date? = nil, latitude: Double? = nil, longitude: Double? = nil, altitude: Double? = nil,
        cameraMake: String? = nil, cameraModel: String? = nil, lensModel: String? = nil,
        focalLength35mm: Double? = nil, aperture: Double? = nil, exposureTime: Double? = nil, iso: Double? = nil,
        software: String? = nil, colorProfile: String? = nil, typeIdentifier: String? = nil,
        pixelWidth: Int, pixelHeight: Int,
        hasDepth: Bool = false, hasAlpha: Bool = false, frameCount: Int = 1, isLikelyScreenshot: Bool = false
    ) {
        self.captureDate = captureDate
        self.latitude = latitude
        self.longitude = longitude
        self.altitude = altitude
        self.cameraMake = cameraMake
        self.cameraModel = cameraModel
        self.lensModel = lensModel
        self.focalLength35mm = focalLength35mm
        self.aperture = aperture
        self.exposureTime = exposureTime
        self.iso = iso
        self.software = software
        self.colorProfile = colorProfile
        self.typeIdentifier = typeIdentifier
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.hasDepth = hasDepth
        self.hasAlpha = hasAlpha
        self.frameCount = frameCount
        self.isLikelyScreenshot = isLikelyScreenshot
    }

    /// True when one side is at least twice the other.
    public var isPanorama: Bool {
        let short = min(pixelWidth, pixelHeight)
        return short > 0 && max(pixelWidth, pixelHeight) >= 2 * short
    }

    /// Like "iPhone 15 Pro, f/1.8, 1/120 s, ISO 64". Nil when the file has no camera info.
    public var cameraSummary: String? {
        func short(_ x: Double) -> String { x.formatted(.number.precision(.fractionLength(0...1)).grouping(.never)) }
        var parts: [String] = []
        if let name = cameraModel ?? cameraMake { parts.append(name) }
        if let aperture, aperture > 0 { parts.append("f/" + short(aperture)) }
        if let time = exposureTime, time > 0 {
            if time >= 1 {
                parts.append(short(time) + " s")
            } else if let fraction = Int(exactly: (1 / time).rounded()) {
                parts.append("1/\(fraction) s")
            }
        }
        if let iso, let value = Int(exactly: iso.rounded()), value > 0 { parts.append("ISO \(value)") }
        return parts.isEmpty ? nil : parts.joined(separator: ", ")
    }

    /// Like "38.72° N, 9.14° W". Nil without both coordinates.
    public var coordinateSummary: String? {
        guard let latitude, let longitude else { return nil }
        func coordinate(_ value: Double) -> String {
            abs(value).formatted(.number.precision(.fractionLength(2)).rounded(rule: .toNearestOrAwayFromZero))
        }
        let ns = latitude >= 0 ? String(localized: "N") : String(localized: "S")
        let ew = longitude >= 0 ? String(localized: "E") : String(localized: "W")
        let format = NSLocalizedString("%1$@° %2$@, %3$@° %4$@", comment: "Latitude, hemisphere, longitude, hemisphere")
        return String.localizedStringWithFormat(format, coordinate(latitude), ns, coordinate(longitude), ew)
    }

    /// The capture date as a medium date, like "Feb 14, 2024".
    public var dateSummary: String? { dateSummary(in: .current) }

    /// The capture date as a medium date in the given calendar's locale and time zone.
    public func dateSummary(in calendar: Calendar) -> String? {
        captureDate?.formatted(Date.FormatStyle(date: .abbreviated, time: .omitted, locale: calendar.locale ?? .current,
                                                calendar: calendar, timeZone: calendar.timeZone))
    }

    /// Part of the day the photo was taken in, from the capture date's local hour.
    public var timeOfDay: TimeOfDay? { timeOfDay(in: .current) }

    /// Part of the day the photo was taken in, from the capture date's hour in the given calendar.
    public func timeOfDay(in calendar: Calendar) -> TimeOfDay? {
        guard let captureDate else { return nil }
        // ponytail: fixed hour bands. Use solar elevation from date and GPS if dusk needs to follow the seasons.
        switch calendar.component(.hour, from: captureDate) {
        case 5..<8: return .dawn
        case 8..<17: return .day
        case 17..<21: return .dusk
        default: return .night
        }
    }

    /// Reads the metadata of the first image in `source`. Missing or invalid values come back nil or zero.
    public static func read(from source: CGImageSource) -> PhotoMetadata {
        let count = CGImageSourceGetCount(source)
        let props = count > 0 ? CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:] : [:]
        let exif = props[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
        let tiff = props[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
        let gps = props[kCGImagePropertyGPSDictionary] as? [CFString: Any] ?? [:]

        func number(_ value: Any?, in range: ClosedRange<Double> = 0...Double.greatestFiniteMagnitude) -> Double? {
            guard let x = (value as? NSNumber)?.doubleValue, range.contains(x) else { return nil }
            return x
        }
        func positive(_ value: Any?) -> Double? { number(value).flatMap { $0 > 0 ? $0 : nil } }
        func text(_ value: Any?) -> String? {
            guard let s = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines.union(.controlCharacters)),
                  !s.isEmpty else { return nil }
            return String(s.prefix(80))
        }

        var meta = PhotoMetadata(pixelWidth: 0, pixelHeight: 0, frameCount: count)
        let width = Int(number(props[kCGImagePropertyPixelWidth], in: 0...1e9) ?? 0)
        let height = Int(number(props[kCGImagePropertyPixelHeight], in: 0...1e9) ?? 0)
        let turned = (5...8).contains((props[kCGImagePropertyOrientation] as? NSNumber)?.intValue ?? 1)
        meta.pixelWidth = turned ? height : width
        meta.pixelHeight = turned ? width : height

        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy:MM:dd HH:mm:ss"
        let dates = [exif[kCGImagePropertyExifDateTimeOriginal], exif[kCGImagePropertyExifDateTimeDigitized],
                     tiff[kCGImagePropertyTIFFDateTime]]
        meta.captureDate = dates.lazy.compactMap { ($0 as? String).flatMap(formatter.date(from:)) }.first

        if let lat = number(gps[kCGImagePropertyGPSLatitude], in: 0...90),
           let lon = number(gps[kCGImagePropertyGPSLongitude], in: 0...180),
           lat != 0 || lon != 0 {  // cameras without a fix write 0, 0
            meta.latitude = text(gps[kCGImagePropertyGPSLatitudeRef])?.uppercased() == "S" ? -lat : lat
            meta.longitude = text(gps[kCGImagePropertyGPSLongitudeRef])?.uppercased() == "W" ? -lon : lon
        }
        if let alt = number(gps[kCGImagePropertyGPSAltitude], in: 0...100_000) {
            meta.altitude = (gps[kCGImagePropertyGPSAltitudeRef] as? NSNumber)?.intValue == 1 ? -alt : alt
        }

        meta.cameraMake = text(tiff[kCGImagePropertyTIFFMake])
        meta.cameraModel = text(tiff[kCGImagePropertyTIFFModel])
        meta.software = text(tiff[kCGImagePropertyTIFFSoftware])
        meta.lensModel = text(exif[kCGImagePropertyExifLensModel])
        meta.focalLength35mm = positive(exif[kCGImagePropertyExifFocalLenIn35mmFilm])
        meta.aperture = positive(exif[kCGImagePropertyExifFNumber])
        meta.exposureTime = positive(exif[kCGImagePropertyExifExposureTime])
        meta.iso = positive((exif[kCGImagePropertyExifISOSpeedRatings] as? [Any])?.first)
        meta.colorProfile = text(props[kCGImagePropertyProfileName])
        meta.typeIdentifier = CGImageSourceGetType(source) as String?
        meta.hasAlpha = props[kCGImagePropertyHasAlpha] as? Bool ?? false
        meta.hasDepth = !DepthMap.declaredTypes(in: source).isEmpty

        let hasCamera = meta.cameraMake != nil || meta.cameraModel != nil || meta.lensModel != nil
        let tagged = text(exif[kCGImagePropertyExifUserComment])?.lowercased() == "screenshot"
        let plainPNG = meta.typeIdentifier == "public.png" && !meta.hasAlpha && !hasCamera && min(width, height) >= 600
        meta.isLikelyScreenshot = tagged || plainPNG
        return meta
    }
}
