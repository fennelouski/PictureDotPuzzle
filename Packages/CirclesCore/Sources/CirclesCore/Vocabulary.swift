import CoreGraphics
import Foundation

/// The outline every dot is drawn with. Raw values are stable identifiers (persisted, and shared
/// with `CirclesMedia.FunSuggestion`); `shaderIndex` selects the signed-distance function.
public enum ShapeKind: String, CaseIterable, Codable, Sendable, Identifiable {
    case circle, squircle, square, diamond, hexagon, triangle, star, heart, flower, drop

    public var id: String { rawValue }
    public var shaderIndex: Int32 { Int32(Self.allCases.firstIndex(of: self)!) }

    public var title: String {
        switch self {
        case .circle: String(localized: "Circle")
        case .squircle: String(localized: "Squircle")
        case .square: String(localized: "Square")
        case .diamond: String(localized: "Diamond")
        case .hexagon: String(localized: "Hexagon")
        case .triangle: String(localized: "Triangle")
        case .star: String(localized: "Star")
        case .heart: String(localized: "Heart")
        case .flower: String(localized: "Flower")
        case .drop: String(localized: "Drop")
        }
    }

    public var symbolName: String {
        switch self {
        case .circle: "circle.fill"
        case .squircle: "app.fill"
        case .square: "square.fill"
        case .diamond: "diamond.fill"
        case .hexagon: "hexagon.fill"
        case .triangle: "triangle.fill"
        case .star: "star.fill"
        case .heart: "heart.fill"
        case .flower: "camera.macro"
        case .drop: "drop.fill"
        }
    }
}

/// How a dot is shaded.
public enum DotStyle: String, CaseIterable, Codable, Sendable, Identifiable {
    case flat, glossy, neon, outline, halftone, paper

    public var id: String { rawValue }
    public var shaderIndex: Int32 { Int32(Self.allCases.firstIndex(of: self)!) }

    public var title: String {
        switch self {
        case .flat: String(localized: "Flat")
        case .glossy: String(localized: "Glossy")
        case .neon: String(localized: "Neon")
        case .outline: String(localized: "Outline")
        case .halftone: String(localized: "Halftone")
        case .paper: String(localized: "Paper")
        }
    }

    public var symbolName: String {
        switch self {
        case .flat: "circle.fill"
        case .glossy: "circle.lefthalf.filled"
        case .neon: "sun.max.fill"
        case .outline: "circle"
        case .halftone: "circle.grid.3x3.fill"
        case .paper: "square.on.square"
        }
    }
}

/// A color treatment applied to every dot.
public enum ColorFilter: String, CaseIterable, Codable, Sendable, Identifiable {
    case none, mono, vivid, pastel, warm, cool

    public var id: String { rawValue }
    public var shaderIndex: Int32 { Int32(Self.allCases.firstIndex(of: self)!) }

    public var title: String {
        switch self {
        case .none: String(localized: "Original")
        case .mono: String(localized: "Mono")
        case .vivid: String(localized: "Vivid")
        case .pastel: String(localized: "Pastel")
        case .warm: String(localized: "Warm")
        case .cool: String(localized: "Cool")
        }
    }
}

/// What shows between and around the dots.
public enum Backdrop: String, CaseIterable, Codable, Sendable, Identifiable {
    /// A dark or light tone taken from the picture.
    case auto
    case black, white
    /// The picture itself, heavily blurred.
    case blur

    public var id: String { rawValue }
    public var shaderIndex: Int32 { Int32(Self.allCases.firstIndex(of: self)!) }

    public var title: String {
        switch self {
        case .auto: String(localized: "Match")
        case .black: String(localized: "Black")
        case .white: String(localized: "White")
        case .blur: String(localized: "Blur")
        }
    }
}

/// The order an automatic reveal splits dots in.
public enum RevealOrder: String, CaseIterable, Codable, Sendable, Identifiable {
    case random, centerOut, topDown, spiral
    /// Most eye-catching regions first (needs a saliency weight map).
    case smart
    /// Nearest regions first (needs a depth weight map).
    case depth

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .random: String(localized: "Random")
        case .centerOut: String(localized: "Center out")
        case .topDown: String(localized: "Top down")
        case .spiral: String(localized: "Spiral")
        case .smart: String(localized: "Subject first")
        case .depth: String(localized: "Near first")
        }
    }

    public var symbolName: String {
        switch self {
        case .random: "dice"
        case .centerOut: "circle.circle"
        case .topDown: "arrow.down.to.line"
        case .spiral: "hurricane"
        case .smart: "sparkles"
        case .depth: "square.3.layers.3d"
        }
    }
}

/// Canvas proportions. Each is a small grid of square root cells so dots stay round at any ratio.
public enum CanvasAspect: String, CaseIterable, Codable, Sendable, Identifiable {
    case square, portrait45, portrait34, story916, landscape43, landscape169

    public var id: String { rawValue }

    /// Root cells across and down.
    public var cells: (columns: Int, rows: Int) {
        switch self {
        case .square: (1, 1)
        case .portrait45: (4, 5)
        case .portrait34: (3, 4)
        case .story916: (9, 16)
        case .landscape43: (4, 3)
        case .landscape169: (16, 9)
        }
    }

    public var ratio: CGFloat { CGFloat(cells.columns) / CGFloat(cells.rows) }

    public var title: String {
        switch self {
        case .square: String(localized: "Square")
        case .portrait45: String(localized: "Portrait 4:5")
        case .portrait34: String(localized: "Portrait 3:4")
        case .story916: String(localized: "Story 9:16")
        case .landscape43: String(localized: "Landscape 4:3")
        case .landscape169: String(localized: "Wide 16:9")
        }
    }

    public var symbolName: String {
        switch self {
        case .square: "square"
        case .portrait45, .portrait34: "rectangle.portrait"
        case .story916: "iphone"
        case .landscape43: "rectangle"
        case .landscape169: "tv"
        }
    }

    /// The aspect closest to a picture or window of the given size.
    public static func closest(toWidth width: CGFloat, height: CGFloat) -> CanvasAspect {
        guard width > 0, height > 0 else { return .square }
        let target = log(width / height)
        return allCases.min { abs(log($0.ratio) - target) < abs(log($1.ratio) - target) } ?? .square
    }
}

/// Everything about how a canvas looks. Persisted with each piece.
public struct RenderStyle: Codable, Sendable, Equatable {
    public var shape: ShapeKind = .circle
    public var style: DotStyle = .flat
    /// Space between dots as a fraction of the cell, 0 (touching) to 0.4.
    public var gap: Double = 0.04
    /// Corner softness for the angular shapes, 0 (sharp) to 1 (very round).
    public var roundness: Double = 0.25
    public var filter: ColorFilter = .none
    public var backdrop: Backdrop = .auto
    /// Dots breathe gently while idle.
    public var motion: Bool = false

    public init() {}

    public init(shape: ShapeKind, style: DotStyle = .flat, gap: Double = 0.04, roundness: Double = 0.25,
                filter: ColorFilter = .none, backdrop: Backdrop = .auto, motion: Bool = false) {
        self.shape = shape
        self.style = style
        self.gap = gap
        self.roundness = roundness
        self.filter = filter
        self.backdrop = backdrop
        self.motion = motion
    }
}
