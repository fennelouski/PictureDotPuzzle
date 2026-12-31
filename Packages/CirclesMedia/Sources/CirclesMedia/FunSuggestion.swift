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
            let ago = String.localizedStringWithFormat(
                NSLocalizedString("%lld years ago today", value: years == 1 ? "%lld year ago today" : "%lld years ago today",
                                  comment: "Anniversary of a photo"), Int64(years))
            let caption = "\(dateText), \(ago)"
            add("caption.onThisDay", String(localized: "Add the date"), caption, "clock.arrow.circlepath", .caption(caption))
        }

        if let month = taken?.month, let day = taken?.day {
            // Seasons flip south of the equator.
            let spring = (metadata.latitude ?? 0) < 0 ? 9...11 : 3...5
            if month == 2, (13...15).contains(day) {
                add("shape.heart", String(localized: "Try hearts"), day == 14 ? String(localized: "Taken on Valentine's Day") : String(localized: "Taken around Valentine's Day"),
                    "heart.fill", .shape("heart"))
            } else if month == 12 {
                add("shape.star", String(localized: "Try stars"), String(localized: "Taken in December"), "star.fill", .shape("star"))
            } else if spring.contains(month) {
                add("shape.flower", String(localized: "Try flowers"), String(localized: "Taken in spring"), "camera.macro", .shape("flower"))
            }
        }

        if metadata.hasDepth {
            add("reveal.depth", String(localized: "Reveal near to far"), String(localized: "This photo has depth data"), "square.3.layers.3d", .reveal("depth"))
        }
        if faceCount > 0 {
            add("reveal.smart", String(localized: "Reveal faces first"), String.localizedStringWithFormat(
                NSLocalizedString("Found %lld faces", value: faceCount == 1 ? "Found %lld face" : "Found %lld faces",
                                  comment: "Faces detected in a photo"), Int64(faceCount)),
                "face.smiling", .reveal("smart"))
        }

        let time = metadata.timeOfDay(in: calendar)
        if time == .night || time == .dusk || palette.isDark {
            add("style.neon", String(localized: "Try neon"),
                time == .night ? String(localized: "Taken at night") : time == .dusk ? String(localized: "Taken at dusk") : String(localized: "This photo is dark"),
                "moon.stars.fill", .style("neon"))
        }
        let chroma = palette.dominant.map { $0.saturation * $0.brightness }
        if let strongest = chroma.max() {
            if strongest <= 0.06, palette.vibrant == nil {
                add("style.halftone", String(localized: "Try halftone"), String(localized: "Looks black and white"), "circle.grid.3x3.fill", .style("halftone"))
            } else if chroma.reduce(0, +) / Double(chroma.count) >= 0.45 {
                add("style.glossy", String(localized: "Try glossy"), String(localized: "Full of bold color"), "sparkles", .style("glossy"))
            }
        }

        // Suggest the canvas closest to the photo's own shape, unless that is the plain square.
        if metadata.pixelWidth > 0, metadata.pixelHeight > 0 {
            let aspect = Double(metadata.pixelWidth) / Double(metadata.pixelHeight)
            let canvases: [(id: String, aspect: Double, title: String, detail: String, symbol: String)] = [
                ("square", 1, "", "", ""),
                ("portrait45", 4.0 / 5, String(localized: "Use a portrait canvas"), String(localized: "Fits this photo's 4:5 shape"), "rectangle.portrait"),
                ("portrait34", 3.0 / 4, String(localized: "Use a portrait canvas"), String(localized: "Fits this photo's 3:4 shape"), "rectangle.portrait"),
                ("story916", 9.0 / 16, String(localized: "Go tall"), String(localized: "Fits this tall photo"), "rectangle.portrait"),
                ("landscape43", 4.0 / 3, String(localized: "Use a landscape canvas"), String(localized: "Fits this photo's 4:3 shape"), "rectangle"),
                ("landscape169", 16.0 / 9, String(localized: "Go wide"),
                 metadata.isPanorama ? String(localized: "This photo is a panorama") : String(localized: "Fits this wide photo"), "pano"),
            ]
            if let best = canvases.min(by: { abs(log($0.aspect / aspect)) < abs(log($1.aspect / aspect)) }),
               best.id != "square" {
                add("canvas." + best.id, best.title, best.detail, best.symbol, .canvas(best.id))
            }
        }

        if metadata.isLikelyScreenshot {
            add("shape.square", String(localized: "Try squares"), String(localized: "Looks like a screenshot"), "square.fill", .shape("square"))
        }
        if !isAnniversary, let dateText {
            add("caption.date", String(localized: "Add the date"), dateText, "calendar", .caption(dateText))
        }
        if let camera = metadata.cameraSummary {
            add("caption.camera", String(localized: "Add camera details"), camera, "camera", .caption(camera))
        }
        if let place = metadata.coordinateSummary {
            add("caption.location", String(localized: "Add the location"), place, "mappin.and.ellipse", .caption(place))
        }
        return Array(found.prefix(6))
    }
}
