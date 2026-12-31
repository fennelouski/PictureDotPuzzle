import Foundation
import XCTest
@testable import CirclesMedia
#if canImport(AppKit)
import AppKit
#endif

final class SuggestionTests: XCTestCase {
    let muted = Palette(average: RGB(r: 0.5, g: 0.45, b: 0.4), dominant: [RGB(r: 0.6, g: 0.5, b: 0.4)], vibrant: nil, isDark: false)
    let summer = date(2026, 7, 1)

    private func suggest(_ metadata: PhotoMetadata, palette: Palette? = nil, faces: Int = 0, now: Date? = nil) -> [FunSuggestion] {
        SuggestionEngine.suggestions(metadata: metadata, palette: palette ?? muted, faceCount: faces, calendar: utc, now: now ?? summer)
    }

    private func square(_ taken: Date? = nil, latitude: Double? = nil) -> PhotoMetadata {
        PhotoMetadata(captureDate: taken, latitude: latitude, pixelWidth: 1000, pixelHeight: 1000)
    }

    func testNothingKnownMeansNoSuggestions() {
        XCTAssertEqual(suggest(square()), [])
        XCTAssertEqual(suggest(PhotoMetadata(pixelWidth: 0, pixelHeight: 0)), [])
    }

    func testValentineNightPortraitWithEverything() {
        var meta = PhotoMetadata(captureDate: date(2024, 2, 14, hour: 22), latitude: 38.72, longitude: -9.14,
                                 cameraModel: "iPhone 15 Pro", aperture: 1.78, exposureTime: 1.0 / 120, iso: 64,
                                 pixelWidth: 3024, pixelHeight: 4032, hasDepth: true)
        let found = suggest(meta, faces: 2)
        XCTAssertEqual(found.map(\.id), ["shape.heart", "reveal.depth", "reveal.smart", "style.neon", "canvas.portrait34", "caption.date"])
        XCTAssertEqual(found[0].title, "Try hearts")
        XCTAssertEqual(found[0].detail, "Taken on Valentine's Day")
        XCTAssertEqual(found[0].action, .shape("heart"))
        XCTAssertEqual(found[1].action, .reveal("depth"))
        XCTAssertEqual(found[2].detail, "Found 2 faces")
        XCTAssertEqual(found[3].detail, "Taken at night")
        XCTAssertEqual(found[5].action, .caption("Feb 14, 2024"))

        meta.captureDate = date(2024, 2, 13)
        XCTAssertEqual(suggest(meta).first?.detail, "Taken around Valentine's Day")
        meta.captureDate = date(2024, 2, 16)
        XCTAssertFalse(suggest(meta).contains { $0.id == "shape.heart" })
    }

    func testCaptions() {
        let meta = PhotoMetadata(captureDate: date(2024, 8, 9), latitude: -33.87, longitude: 151.21, cameraMake: "Canon",
                                 aperture: 4, pixelWidth: 1000, pixelHeight: 1000)
        XCTAssertEqual(suggest(meta).map(\.action),
                       [.caption("Aug 9, 2024"), .caption("Canon, f/4"), .caption("33.87° S, 151.21° E")])
        XCTAssertEqual(suggest(meta).map(\.id), ["caption.date", "caption.camera", "caption.location"])
    }

    func testOnThisDay() {
        let meta = square(date(2024, 8, 9))
        let two = suggest(meta, now: date(2026, 8, 9, hour: 3))
        XCTAssertEqual(two.first?.id, "caption.onThisDay")
        XCTAssertEqual(two.first?.title, "Add the date")
        XCTAssertEqual(two.first?.detail, "Aug 9, 2024, 2 years ago today")
        XCTAssertEqual(two.first?.action, .caption("Aug 9, 2024, 2 years ago today"))
        XCTAssertFalse(two.contains { $0.id == "caption.date" }, "the anniversary caption replaces the plain date")
        XCTAssertEqual(suggest(meta, now: date(2025, 8, 9)).first?.detail, "Aug 9, 2024, 1 year ago today")
        // Same day it was taken, or a different day, is not an anniversary.
        XCTAssertEqual(suggest(meta, now: date(2024, 8, 9)).map(\.id), ["caption.date"])
        XCTAssertEqual(suggest(meta, now: date(2026, 8, 10)).map(\.id), ["caption.date"])
    }

    func testSeasonalShapes() {
        func shape(_ taken: Date, latitude: Double? = nil) -> FunSuggestion.Action? {
            suggest(square(taken, latitude: latitude)).first { $0.id.hasPrefix("shape.") }?.action
        }
        XCTAssertEqual(shape(date(2023, 12, 25)), .shape("star"))
        XCTAssertEqual(shape(date(2023, 4, 10)), .shape("flower"))
        XCTAssertEqual(shape(date(2023, 4, 10), latitude: 48), .shape("flower"))
        XCTAssertNil(shape(date(2023, 4, 10), latitude: -33), "April is autumn in Sydney")
        XCTAssertEqual(shape(date(2023, 10, 10), latitude: -33), .shape("flower"))
        XCTAssertNil(shape(date(2023, 7, 10)))
    }

    func testStyles() {
        func style(_ palette: Palette, taken: Date? = nil) -> FunSuggestion? {
            suggest(square(taken), palette: palette).first { $0.id.hasPrefix("style.") }
        }
        XCTAssertNil(style(muted))
        XCTAssertEqual(style(muted, taken: date(2024, 7, 1, hour: 18))?.detail, "Taken at dusk")
        XCTAssertNil(style(muted, taken: date(2024, 7, 1, hour: 12)))

        let dark = Palette(average: RGB(r: 0.1, g: 0.1, b: 0.2), dominant: [RGB(r: 0.1, g: 0.1, b: 0.3)], vibrant: nil, isDark: true)
        XCTAssertEqual(style(dark)?.action, .style("neon"))
        XCTAssertEqual(style(dark)?.detail, "This photo is dark")

        let grays = [RGB(r: 0.8, g: 0.8, b: 0.8), RGB(r: 0.2, g: 0.2, b: 0.2), RGB(r: 0.5, g: 0.5, b: 0.52)]
        let mono = Palette(average: grays[2], dominant: grays, vibrant: nil, isDark: false)
        XCTAssertEqual(style(mono)?.action, .style("halftone"))
        // One real accent color means it is not black and white.
        XCTAssertNil(style(Palette(average: grays[2], dominant: grays, vibrant: orange, isDark: false)))

        let bold = Palette(average: orange, dominant: [orange, blue], vibrant: orange, isDark: false)
        XCTAssertEqual(style(bold)?.action, .style("glossy"))
    }

    func testCanvasFollowsThePhotoShape() {
        func canvas(_ width: Int, _ height: Int) -> FunSuggestion? {
            suggest(PhotoMetadata(pixelWidth: width, pixelHeight: height)).first { $0.id.hasPrefix("canvas.") }
        }
        XCTAssertEqual(canvas(8000, 2000)?.action, .canvas("landscape169"))
        XCTAssertEqual(canvas(8000, 2000)?.detail, "This photo is a panorama")
        XCTAssertEqual(canvas(1920, 1080)?.action, .canvas("landscape169"))
        XCTAssertEqual(canvas(1920, 1080)?.detail, "Fits this wide photo")
        XCTAssertEqual(canvas(4032, 3024)?.action, .canvas("landscape43"))
        XCTAssertEqual(canvas(1080, 1920)?.action, .canvas("story916"))
        XCTAssertEqual(canvas(1170, 2532)?.action, .canvas("story916"))
        XCTAssertEqual(canvas(3024, 4032)?.action, .canvas("portrait34"))
        XCTAssertEqual(canvas(1080, 1350)?.action, .canvas("portrait45"))
        XCTAssertNil(canvas(1000, 1000))
        XCTAssertNil(canvas(1050, 1000))
    }

    func testScreenshotAndFaces() {
        let shot = PhotoMetadata(pixelWidth: 1000, pixelHeight: 1000, isLikelyScreenshot: true)
        XCTAssertEqual(suggest(shot).map(\.action), [.shape("square")])
        XCTAssertEqual(suggest(square(), faces: 1).map(\.detail), ["Found 1 face"])
    }

    /// Every rule at least once, to check the things all suggestions must have in common.
    func testEverySuggestionIsWellFormed() {
        let dark = Palette(average: .black, dominant: [.black], vibrant: nil, isDark: true)
        let bold = Palette(average: orange, dominant: [orange, blue], vibrant: orange, isDark: false)
        let rich = PhotoMetadata(captureDate: date(2024, 2, 14), latitude: 1, longitude: 2, cameraModel: "Pixel 9",
                                 pixelWidth: 3000, pixelHeight: 3000, hasDepth: true, isLikelyScreenshot: true)
        var all: [FunSuggestion] = []
        let runs: [[FunSuggestion]] = [
            suggest(rich, palette: dark, faces: 3),
            suggest(rich, palette: bold, now: date(2030, 2, 14)),
            suggest(PhotoMetadata(captureDate: date(2020, 12, 1), latitude: 1, longitude: 2, cameraModel: "X", pixelWidth: 10, pixelHeight: 10)),
            suggest(square(date(2020, 4, 1)), palette: bold),
            suggest(PhotoMetadata(pixelWidth: 10, pixelHeight: 10, isLikelyScreenshot: true)),
        ] + [(900, 1600), (1600, 900), (800, 1000), (750, 1000), (1000, 750)].map { suggest(PhotoMetadata(pixelWidth: $0.0, pixelHeight: $0.1)) }
        for run in runs {
            XCTAssertLessThanOrEqual(run.count, 6)
            XCTAssertEqual(Set(run.map(\.id)).count, run.count, "ids are unique")
            all += run
        }
        let rules = Set(all.map(\.id))
        XCTAssertEqual(rules.count, 18, "\(rules.sorted())")

        let shapes = ["circle", "squircle", "square", "diamond", "hexagon", "triangle", "star", "heart", "flower", "drop"]
        let styles = ["flat", "glossy", "neon", "outline", "halftone", "paper"]
        let reveals = ["random", "centerOut", "topDown", "spiral", "smart", "depth"]
        let canvases = ["square", "portrait45", "portrait34", "story916", "landscape43", "landscape169"]
        for suggestion in all {
            XCTAssertFalse(suggestion.title.isEmpty)
            XCTAssertLessThanOrEqual(suggestion.title.count, 28, suggestion.title)
            XCTAssertFalse(suggestion.detail.isEmpty)
            XCTAssertFalse(suggestion.detail.contains("—"))
            switch suggestion.action {
            case .shape(let id): XCTAssertTrue(shapes.contains(id), id)
            case .style(let id): XCTAssertTrue(styles.contains(id), id)
            case .reveal(let id): XCTAssertTrue(reveals.contains(id), id)
            case .canvas(let id): XCTAssertTrue(canvases.contains(id), id)
            case .caption(let text): XCTAssertFalse(text.isEmpty)
            }
            #if canImport(AppKit)
            XCTAssertNotNil(NSImage(systemSymbolName: suggestion.symbolName, accessibilityDescription: nil),
                            "\(suggestion.symbolName) is not an SF Symbol")
            #endif
        }
    }
}
