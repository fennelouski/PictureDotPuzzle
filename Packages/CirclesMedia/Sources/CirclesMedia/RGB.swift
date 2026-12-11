import CoreGraphics
import Foundation

/// An sRGB color with components in 0...1.
public struct RGB: Codable, Sendable, Hashable {
    public var r, g, b: Double

    /// Creates a color from sRGB components in 0...1.
    public init(r: Double, g: Double, b: Double) {
        self.r = r
        self.g = g
        self.b = b
    }

    /// Creates a color from hue, saturation and brightness, each 0...1. Hue wraps.
    public init(hue: Double, saturation: Double, brightness: Double) {
        let h = hue.isFinite ? (hue - hue.rounded(.down)) * 6 : 0
        let sector = h.rounded(.down)
        let f = h - sector
        let v = brightness
        let p = v * (1 - saturation)
        let q = v * (1 - saturation * f)
        let t = v * (1 - saturation * (1 - f))
        switch Int(sector) % 6 {
        case 0: self.init(r: v, g: t, b: p)
        case 1: self.init(r: q, g: v, b: p)
        case 2: self.init(r: p, g: v, b: t)
        case 3: self.init(r: p, g: q, b: v)
        case 4: self.init(r: t, g: p, b: v)
        default: self.init(r: v, g: p, b: q)
        }
    }

    public static let black = RGB(r: 0, g: 0, b: 0)
    public static let white = RGB(r: 1, g: 1, b: 1)

    /// Perceived lightness in 0...1 (Rec. 709 luma of the gamma-encoded components).
    public var luminance: Double { 0.2126 * r + 0.7152 * g + 0.0722 * b }

    /// HSB hue in 0..<1. Zero for grays.
    public var hue: Double {
        let high = max(r, g, b)
        let delta = high - min(r, g, b)
        guard delta > 0 else { return 0 }
        let sixth: Double
        if high == r {
            sixth = (g - b) / delta
        } else if high == g {
            sixth = 2 + (b - r) / delta
        } else {
            sixth = 4 + (r - g) / delta
        }
        return (sixth < 0 ? sixth + 6 : sixth) / 6
    }

    /// HSB saturation in 0...1.
    public var saturation: Double {
        let high = max(r, g, b)
        return high > 0 ? (high - min(r, g, b)) / high : 0
    }

    /// HSB brightness in 0...1.
    public var brightness: Double { max(r, g, b) }

    /// The color as an opaque sRGB `CGColor`.
    public var cgColor: CGColor { CGColor(srgbRed: r, green: g, blue: b, alpha: 1) }

    /// Blends toward `other`. `amount` 0 returns self, 1 returns `other`.
    public func mixed(with other: RGB, amount: Double) -> RGB {
        let t = amount > 0 ? min(amount, 1) : 0
        return RGB(r: r + (other.r - r) * t, g: g + (other.g - g) * t, b: b + (other.b - b) * t)
    }

    /// The color as "#RRGGBB".
    public var hex: String {
        func byte(_ x: Double) -> Int { x > 0 ? Int((min(x, 1) * 255).rounded()) : 0 }
        return String(format: "#%02X%02X%02X", byte(r), byte(g), byte(b))
    }
}
