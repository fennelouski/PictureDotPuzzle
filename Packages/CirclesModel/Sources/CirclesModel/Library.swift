import CirclesCore
import CoreGraphics
import Foundation
import ImageIO
import Observation

/// A picture the player has worked on, saved so it can be continued, replayed and shared.
public struct Piece: Codable, Identifiable, Sendable, Equatable {
    public var id: UUID
    public var title: String
    public var source: PictureSource
    public var aspect: CanvasAspect
    public var style: RenderStyle
    public var progress: Double
    public var isComplete: Bool
    public var createdAt: Date
    public var updatedAt: Date

    public init(id: UUID = UUID(), title: String, source: PictureSource, aspect: CanvasAspect, style: RenderStyle,
                progress: Double = 0, isComplete: Bool = false, createdAt: Date = Date(), updatedAt: Date = Date()) {
        self.id = id
        self.title = title
        self.source = source
        self.aspect = aspect
        self.style = style
        self.progress = progress
        self.isComplete = isComplete
        self.createdAt = createdAt
        self.updatedAt = updatedAt
    }
}

/// Lifetime totals shown on the home screen.
public struct Stats: Codable, Sendable, Equatable {
    public var splits = 0
    public var picturesFinished = 0
    public var journeysFinished = 0
    public var exports = 0
    public var guessGames = 0
    public var guessBest = 0
    public var shapesUsed: Set<String> = []
    public var stylesUsed: Set<String> = []
    public var dayStreak = 0
    public var bestStreak = 0
    /// Calendar day of the last finished picture, "yyyy-MM-dd".
    public var lastDay: String?

    public init() {}
}

public struct Achievement: Identifiable, Sendable, Equatable {
    public let id: String
    public let title: String
    public let detail: String
    public let symbolName: String
    /// 0...1 toward earning it.
    public let progress: Double
    public var isEarned: Bool { progress >= 1 }
}

/// Saved pieces and lifetime stats.
@MainActor @Observable
public final class Library {
    public static let shared = Library()

    /// Newest first.
    public private(set) var pieces: [Piece] = []
    public private(set) var stats = Stats()

    @ObservationIgnored private let folder: URL
    @ObservationIgnored private let defaults: UserDefaults

    public init(folder: URL = AppStorage.root.appendingPathComponent("Pieces", isDirectory: true),
                defaults: UserDefaults = .standard) {
        self.folder = folder
        self.defaults = defaults
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let data = defaults.data(forKey: "stats"), let saved = try? JSONDecoder().decode(Stats.self, from: data) { stats = saved }
        let decoder = JSONDecoder()
        let folders = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
        pieces = folders.compactMap { try? decoder.decode(Piece.self, from: Data(contentsOf: $0.appendingPathComponent("piece.json"))) }
            .sorted { $0.updatedAt > $1.updatedAt }
    }

    // MARK: Pieces

    public func piece(_ id: UUID) -> Piece? { pieces.first { $0.id == id } }

    /// Saves or updates a piece with its reveal so far and a small preview.
    public func save(_ piece: Piece, log: ReplayLog, thumbnail: CGImage?) {
        var piece = piece
        piece.updatedAt = Date()
        let directory = folder.appendingPathComponent(piece.id.uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? JSONEncoder().encode(piece) { try? data.write(to: directory.appendingPathComponent("piece.json"), options: .atomic) }
        try? log.encoded().write(to: directory.appendingPathComponent("log.bin"), options: .atomic)
        if let thumbnail, let data = PictureLoader.encode(thumbnail, type: .jpeg, quality: 0.8) {
            try? data.write(to: directory.appendingPathComponent("thumb.jpg"), options: .atomic)
        }
        pieces.removeAll { $0.id == piece.id }
        pieces.insert(piece, at: 0)
    }

    public func log(for id: UUID) -> ReplayLog? {
        (try? Data(contentsOf: folder.appendingPathComponent(id.uuidString).appendingPathComponent("log.bin"))).flatMap(ReplayLog.init(data:))
    }

    public func thumbnail(for id: UUID) -> CGImage? {
        let url = folder.appendingPathComponent(id.uuidString).appendingPathComponent("thumb.jpg")
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    public func delete(_ id: UUID) {
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(id.uuidString))
        pieces.removeAll { $0.id == id }
    }

    /// Relative paths of imported files that saved pieces still need.
    public var usedImportPaths: Set<String> {
        Set(pieces.compactMap { if case .file(let path) = $0.source { path } else { nil } })
    }

    // MARK: Stats

    /// Adds to the split count in memory. Call `flush()` when play pauses.
    public func record(splits: Int) { stats.splits += splits }

    public func recordFinishedPicture(style: RenderStyle, today: Date = Date(), calendar: Calendar = .current) {
        stats.picturesFinished += 1
        stats.shapesUsed.insert(style.shape.rawValue)
        stats.stylesUsed.insert(style.style.rawValue)
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.dateFormat = "yyyy-MM-dd"
        let day = formatter.string(from: today)
        if stats.lastDay != day {
            let yesterday = calendar.date(byAdding: .day, value: -1, to: today).map(formatter.string(from:))
            stats.dayStreak = stats.lastDay == yesterday ? stats.dayStreak + 1 : 1
            stats.bestStreak = max(stats.bestStreak, stats.dayStreak)
            stats.lastDay = day
        }
        flush()
    }

    public func recordFinishedJourney() { stats.journeysFinished += 1; flush() }
    public func recordExport() { stats.exports += 1; flush() }
    public func recordGuess(score: Int) {
        stats.guessGames += 1
        stats.guessBest = max(stats.guessBest, score)
        flush()
    }

    public func flush() {
        if let data = try? JSONEncoder().encode(stats) { defaults.set(data, forKey: "stats") }
    }

    public var achievements: [Achievement] {
        func goal(_ id: String, _ title: String, _ detail: String, _ symbol: String, _ value: Int, _ target: Int) -> Achievement {
            Achievement(id: id, title: title, detail: detail, symbolName: symbol, progress: min(1, Double(value) / Double(target)))
        }
        return [
            goal("first", String(localized: "First reveal"), String(localized: "Finish a picture"), "sparkle", stats.picturesFinished, 1),
            goal("ten", String(localized: "Getting the picture"), String(localized: "Finish 10 pictures"), "photo.stack", stats.picturesFinished, 10),
            goal("fifty", String(localized: "Gallery wall"), String(localized: "Finish 50 pictures"), "photo.on.rectangle.angled", stats.picturesFinished, 50),
            goal("k1", String(localized: "A thousand dots"), String(localized: "Split 1,000 dots"), "circle.grid.2x2", stats.splits, 1_000),
            goal("k100", String(localized: "Dot storm"), String(localized: "Split 100,000 dots"), "circle.grid.3x3", stats.splits, 100_000),
            goal("m1", String(localized: "To the max"), String(localized: "Split 1,000,000 dots"), "circle.hexagongrid", stats.splits, 1_000_000),
            goal("journey", String(localized: "Traveler"), String(localized: "Finish a journey"), "map", stats.journeysFinished, 1),
            goal("journeys", String(localized: "Globetrotter"), String(localized: "Finish 5 journeys"), "globe", stats.journeysFinished, 5),
            goal("shapes", String(localized: "Shape collector"), String(localized: "Finish a picture in every shape"), "star.square.on.square", stats.shapesUsed.count, ShapeKind.allCases.count),
            goal("styles", String(localized: "Stylist"), String(localized: "Finish a picture in every style"), "paintpalette", stats.stylesUsed.count, DotStyle.allCases.count),
            goal("streak3", String(localized: "Three in a row"), String(localized: "Play 3 days running"), "flame", stats.bestStreak, 3),
            goal("streak7", String(localized: "Full week"), String(localized: "Play 7 days running"), "calendar", stats.bestStreak, 7),
            goal("guess", String(localized: "Sharp eye"), String(localized: "Score 4,000 in Guess the emoji"), "eye", stats.guessBest, 4_000),
            goal("share", String(localized: "Show and tell"), String(localized: "Export a picture or video"), "square.and.arrow.up", stats.exports, 1),
        ]
    }
}
