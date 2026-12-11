import Foundation

/// A one-tap idea for a photo, with the reason it was suggested.
public struct FunSuggestion: Identifiable, Sendable, Equatable {
    /// What tapping the suggestion does. Strings are raw identifiers:
    /// shapes circle, squircle, square, diamond, hexagon, triangle, star, heart, flower, drop;
    /// styles flat, glossy, neon, outline, halftone, paper;
    /// reveal orders random, centerOut, topDown, spiral, smart, depth;
    /// canvases square, portrait45, portrait34, story916, landscape43, landscape169.
    /// A caption carries the text to show.
    public enum Action: Sendable, Equatable {
        case shape(String), style(String), reveal(String), canvas(String), caption(String)
    }

    /// Stable per rule, like "shape.heart".
    public let id: String
    public let title: String
    /// The reason, or the caption text for caption suggestions.
    public let detail: String
    /// An SF Symbol name.
    public let symbolName: String
    public let action: Action

    public init(id: String, title: String, detail: String, symbolName: String, action: Action) {
        self.id = id
        self.title = title
        self.detail = detail
        self.symbolName = symbolName
        self.action = action
    }
}

/// Turns what is known about a photo into suggestions.
public enum SuggestionEngine {
    /// Up to six suggestions, most interesting first. `now` is only compared with the capture date.
    public static func suggestions(metadata: PhotoMetadata, palette: Palette, faceCount: Int,
                                   calendar: Calendar = .current, now: Date = Date()) -> [FunSuggestion] {
        var found: [FunSuggestion] = []
        func add(_ id: String, _ title: String, _ detail: String, _ symbol: String, _ action: FunSuggestion.Action) {
            found.append(FunSuggestion(id: id, title: title, detail: detail, symbolName: symbol, action: action))
        }
        let taken = metadata.captureDate.map { calendar.dateComponents([.year, .month, .day], from: $0) }
        let today = calendar.dateComponents([.year, .month, .day], from: now)
        let dateText = metadata.dateSummary(in: calendar)

        var isAnniversary = false
        if let taken, let dateText, taken.month == today.month, taken.day == today.day,
           let thisYear = today.year, let thatYear = taken.year, thisYear > thatYear {
            isAnniversary = true
            let years = thisYear - thatYear
            let ago = years == 1 ? "1 year ago today" : "\(years) years ago today"
            add("caption.onThisDay", "On this day", ago, "clock.arrow.circlepath", .caption("\(dateText), \(ago)"))
        }

        if let month = taken?.month, let day = taken?.day {
            // Seasons flip south of the equator.
            let spring = (metadata.latitude ?? 0) < 0 ? 9...11 : 3...5
            if month == 2, (13...15).contains(day) {
                add("shape.heart", "Try hearts", day == 14 ? "Taken on Valentine's Day" : "Taken around Valentine's Day",
                    "heart.fill", .shape("heart"))
            } else if month == 12 {
                add("shape.star", "Try stars", "Taken in December", "star.fill", .shape("star"))
            } else if spring.contains(month) {
                add("shape.flower", "Try flowers", "Taken in spring", "camera.macro", .shape("flower"))
            }
        }

        if metadata.hasDepth {
            add("reveal.depth", "Reveal near to far", "This photo has depth data", "square.3.layers.3d", .reveal("depth"))
        }
        if faceCount > 0 {
            add("reveal.smart", "Reveal faces first", faceCount == 1 ? "Found 1 face" : "Found \(faceCount) faces",
                "face.smiling", .reveal("smart"))
        }

        let time = metadata.timeOfDay(in: calendar)
        if time == .night || time == .dusk || palette.isDark {
            add("style.neon", "Try neon",
                time == .night ? "Taken at night" : time == .dusk ? "Taken at dusk" : "This photo is dark",
                "moon.stars.fill", .style("neon"))
        }
        let chroma = palette.dominant.map { $0.saturation * $0.brightness }
        if let strongest = chroma.max() {
            if strongest <= 0.06, palette.vibrant == nil {
                add("style.halftone", "Try halftone", "Looks black and white", "circle.grid.3x3.fill", .style("halftone"))
            } else if chroma.reduce(0, +) / Double(chroma.count) >= 0.45 {
                add("style.glossy", "Try glossy", "Full of bold color", "sparkles", .style("glossy"))
            }
        }

        // Suggest the canvas closest to the photo's own shape, unless that is the plain square.
        if metadata.pixelWidth > 0, metadata.pixelHeight > 0 {
            let aspect = Double(metadata.pixelWidth) / Double(metadata.pixelHeight)
            let canvases: [(id: String, aspect: Double, title: String, detail: String, symbol: String)] = [
                ("square", 1, "", "", ""),
                ("portrait45", 4.0 / 5, "Use a portrait canvas", "Fits this photo's 4:5 shape", "rectangle.portrait"),
                ("portrait34", 3.0 / 4, "Use a portrait canvas", "Fits this photo's 3:4 shape", "rectangle.portrait"),
                ("story916", 9.0 / 16, "Go tall", "Fits this tall photo", "rectangle.portrait"),
                ("landscape43", 4.0 / 3, "Use a landscape canvas", "Fits this photo's 4:3 shape", "rectangle"),
                ("landscape169", 16.0 / 9, "Go wide",
                 metadata.isPanorama ? "This photo is a panorama" : "Fits this wide photo", "pano"),
            ]
            if let best = canvases.min(by: { abs(log($0.aspect / aspect)) < abs(log($1.aspect / aspect)) }),
               best.id != "square" {
                add("canvas." + best.id, best.title, best.detail, best.symbol, .canvas(best.id))
            }
        }

        if metadata.isLikelyScreenshot {
            add("shape.square", "Try squares", "Looks like a screenshot", "square.fill", .shape("square"))
        }
        if !isAnniversary, let dateText {
            add("caption.date", "Add the date", dateText, "calendar", .caption(dateText))
        }
        if let camera = metadata.cameraSummary {
            add("caption.camera", "Add camera details", camera, "camera", .caption(camera))
        }
        if let place = metadata.coordinateSummary {
            add("caption.location", "Add the location", place, "mappin.and.ellipse", .caption(place))
        }
        return Array(found.prefix(6))
    }
}
