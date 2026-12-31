import CirclesContent
import CirclesCore
import CirclesInbox
import CirclesMedia
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Where a picture comes from. Small and Codable so a saved piece can always get its picture back.
public enum PictureSource: Codable, Sendable, Hashable {
    /// An emoji or built-in artwork from a journey pack.
    case pack(PackItem)
    /// Emoji text the player typed, drawn on an automatic backdrop.
    case emoji(String)
    /// An image in the app bundle (file name with extension).
    case bundled(String)
    /// An imported image, stored under `AppStorage.root` at this relative path.
    case file(String)

    /// Generated pictures can be drawn at any proportions; photos are cropped instead.
    public var isGenerated: Bool {
        switch self {
        case .pack, .emoji: true
        case .bundled, .file: false
        }
    }
}

extension Piece {
    /// Keep imported filenames and user text verbatim.
    public var displayTitle: String {
        switch source {
        case .pack(let item): return item.displayTitle
        case .emoji(let symbols):
            guard let first = symbols.first else { return title }
            return EmojiBank.all.first { $0.emoji == String(first) }?.localizedName ?? title
        case .bundled("SampleVase.jpg"): return String(localized: "Flowers")
        case .bundled, .file: return title
        }
    }
}

/// One picture in a play session.
public struct SessionItem: Identifiable, Sendable, Hashable, Codable {
    public var id: UUID
    public var title: String
    public var source: PictureSource
    /// The saved piece this item continues, if any.
    public var pieceID: UUID?

    public init(id: UUID = UUID(), title: String, source: PictureSource, pieceID: UUID? = nil) {
        self.id = id
        self.title = title
        self.source = source
        self.pieceID = pieceID
    }

    public init(_ item: PackItem) {
        self.init(title: item.displayTitle, source: .pack(item))
    }
}

/// A picture, decoded and analysed, ready for the canvas.
public struct PictureInfo: @unchecked Sendable {
    /// Normalized sRGB, at most 2048 pixels on its long side.
    public var image: CGImage
    public var title: String
    public var metadata: PhotoMetadata?
    public var palette: Palette
    /// Where the eye goes first (unit coordinates, origin top-left). Crops are centered here.
    public var focus: CGPoint
    /// Eye-catching regions, for the "subject first" reveal.
    public var saliency: WeightMap?
    /// Nearness, for the "near first" reveal. Only portrait-mode photos have it.
    public var depth: WeightMap?
    public var faceCount: Int
    public var suggestions: [FunSuggestion]
    /// The canvas proportions closest to the picture's own.
    public var naturalAspect: CanvasAspect

    /// A calm color for behind the dots, taken from the picture.
    public func background(for backdrop: Backdrop) -> SIMD3<Float> {
        let color: RGB
        switch backdrop {
        case .black, .blur: color = .black
        case .white: color = RGB(r: 0.97, g: 0.97, b: 0.96)
        case .auto: color = RGB(hue: palette.average.hue, saturation: min(palette.average.saturation, 0.45), brightness: 0.11)
        }
        return SIMD3(Float(color.r), Float(color.g), Float(color.b))
    }

    /// The weight map a reveal order needs, if the picture has one.
    public func weights(for order: RevealOrder) -> WeightMap? {
        switch order {
        case .smart: saliency
        case .depth: depth ?? saliency
        default: nil
        }
    }

    /// Reveal orders that make sense for this picture.
    public var availableOrders: [RevealOrder] {
        RevealOrder.allCases.filter { $0 != .depth || depth != nil }
    }
}

/// Files the app keeps: imported pictures and saved pieces.
public enum AppStorage {
    /// Application Support/Circles, created on first use.
    public static let root: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let url = base.appendingPathComponent("Circles", isDirectory: true)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }()

    public static func url(forRelativePath path: String) -> URL? {
        // Reject anything that could climb out of the storage folder.
        guard !path.isEmpty, !path.hasPrefix("/"), !path.split(separator: "/").contains("..") else { return nil }
        return root.appendingPathComponent(path)
    }
}

public enum PictureError: Error, LocalizedError, Equatable {
    case missing, unreadable(String)

    public var errorDescription: String? {
        switch self {
        case .missing: String(localized: "This picture is no longer on the device.")
        case .unreadable(let reason): reason
        }
    }
}

/// Turns sources into pictures and outside data into sources.
public enum PictureLoader {
    /// Decodes and analyses a picture. Slow parts (decode, saliency) run off the main thread.
    /// - Parameter aspect: proportions to draw generated pictures at; photos ignore it.
    public static func load(_ item: SessionItem, aspect: CanvasAspect) async throws -> PictureInfo {
        try await Task.detached(priority: .userInitiated) { try loadNow(item, aspect: aspect) }.value
    }

    /// The synchronous body of `load`, for callers already off the main thread.
    public static func loadNow(_ item: SessionItem, aspect: CanvasAspect) throws -> PictureInfo {
        let (columns, rows) = aspect.cells
        let scale = CGFloat(1536) / CGFloat(max(columns, rows))
        let generatedSize = CGSize(width: (CGFloat(columns) * scale).rounded(), height: (CGFloat(rows) * scale).rounded())

        switch item.source {
        case .pack(let packItem):
            guard let image = BuiltInPacks.image(for: packItem, pixelSize: generatedSize) else { throw PictureError.missing }
            return analyse(image, title: item.title, metadata: nil, originalData: nil, generated: true)
        case .emoji(let text):
            let emojis = EmojiRenderer.emojis(in: text)
            guard !emojis.isEmpty else { throw PictureError.unreadable(String(localized: "Type at least one emoji.")) }
            let image = emojis.count == 1
                ? EmojiRenderer.render(emoji: emojis[0], pixelSize: generatedSize, backdrop: .auto)
                : EmojiRenderer.compose(emojis: Array(emojis.prefix(24)), pixelSize: generatedSize, backdrop: .auto,
                                        layout: emojis.count <= 4 ? .row : .grid, seed: UInt64(text.unicodeScalars.reduce(7) { $0 &* 31 &+ Int($1.value) } & 0xFFFF))
            guard let image else { throw PictureError.unreadable(String(localized: "That emoji could not be drawn.")) }
            return analyse(image, title: item.title, metadata: nil, originalData: nil, generated: true)
        case .bundled(let name):
            guard let url = Bundle.main.url(forResource: name, withExtension: nil) else { throw PictureError.missing }
            return try loadFile(url, title: item.title)
        case .file(let path):
            guard let url = AppStorage.url(forRelativePath: path), FileManager.default.fileExists(atPath: url.path) else {
                throw PictureError.missing
            }
            return try loadFile(url, title: item.title)
        }
    }

    private static func loadFile(_ url: URL, title: String) throws -> PictureInfo {
        do {
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            let loaded = try ImageLoader.load(data: data, maxPixel: 2048)
            return analyse(loaded.cgImage, title: title, metadata: loaded.metadata, originalData: data, generated: false)
        } catch let error as ImageLoadError {
            throw PictureError.unreadable(error.errorDescription ?? String(localized: "This picture could not be opened."))
        } catch {
            throw PictureError.unreadable(String(localized: "This picture could not be opened."))
        }
    }

    /// Builds a `PictureInfo` for an image already in memory (a camera frame, a sticker).
    public static func analyse(_ image: CGImage, title: String, metadata: PhotoMetadata?, originalData: Data?,
                               generated: Bool) -> PictureInfo {
        let palette = Palette.extract(from: image)
        let grid = 24
        var saliency: WeightMap?
        var focus = CGPoint(x: 0.5, y: 0.5)
        var faces = 0
        if !generated {
            saliency = WeightMap(columns: grid, rows: grid, values: Saliency.weightMap(for: image, columns: grid, rows: grid))
            focus = Saliency.focusPoint(for: image)
            faces = Saliency.faceRects(for: image).count
        }
        let depth = originalData.flatMap { DepthMap.weightMap(fromImageData: $0, columns: grid, rows: grid) }
            .flatMap { WeightMap(columns: grid, rows: grid, values: $0) }
        let suggestions = metadata.map { SuggestionEngine.suggestions(metadata: $0, palette: palette, faceCount: faces) } ?? []
        return PictureInfo(image: image, title: title, metadata: metadata, palette: palette, focus: focus,
                           saliency: saliency, depth: depth, faceCount: faces, suggestions: suggestions,
                           naturalAspect: .closest(toWidth: CGFloat(image.width), height: CGFloat(image.height)))
    }

    // MARK: Importing

    /// Stores image bytes from outside the app (photo picker, share extension, paste, drop, download)
    /// and returns an item that plays them. Throws if the bytes are not a readable image.
    public static func importImage(data: Data, title: String = String(localized: "Photo")) throws -> SessionItem {
        do {
            _ = try ImageLoader.load(data: data, maxPixel: 64) // validates without a full decode
        } catch let error as ImageLoadError {
            throw PictureError.unreadable(error.errorDescription ?? String(localized: "That is not a picture Circles can open."))
        }
        let type = CGImageSourceCreateWithData(data as CFData, nil).flatMap { CGImageSourceGetType($0) as String? }
        let ext = type.flatMap { UTType($0)?.preferredFilenameExtension } ?? "img"
        let folder = AppStorage.root.appendingPathComponent("Imports", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let name = "\(UUID().uuidString).\(ext)"
        try data.write(to: folder.appendingPathComponent(name), options: .atomic)
        return SessionItem(title: title, source: .file("Imports/\(name)"))
    }

    /// Stores an in-memory image (camera frame, rendered sticker) as a JPEG and returns an item for it.
    public static func importImage(_ image: CGImage, title: String) throws -> SessionItem {
        guard let data = encode(image, type: .jpeg, quality: 0.92) else {
            throw PictureError.unreadable(String(localized: "That picture could not be saved."))
        }
        return try importImage(data: data, title: title)
    }

    /// Downloads the picture a web link points at (or the main picture of a web page) and imports it.
    public static func importRemote(_ url: URL) async throws -> SessionItem {
        let fetched = try await RemoteImageFetcher().fetch(url)
        let host = fetched.finalURL.host.map { $0.hasPrefix("www.") ? String($0.dropFirst(4)) : $0 }
        return try importImage(data: fetched.data, title: host ?? String(localized: "Web picture"))
    }

    /// Imports everything the share extension left in the shared inbox, removing each item as it is handled.
    /// Returns the playable items and how many could not be opened.
    public static func drainInbox(_ inbox: SharedInbox = .preferred()) async -> (items: [SessionItem], failed: Int) {
        await drainInbox(inbox, entries: inbox.pending(), loadLink: importRemote)
    }

    static func drainInbox(_ inbox: SharedInbox, entries: [InboxItem],
                           loadLink: (URL) async throws -> SessionItem) async -> (items: [SessionItem], failed: Int) {
        var items: [SessionItem] = []
        var failed = 0
        for entry in entries {
            defer { inbox.remove(entry) }
            do {
                switch entry.kind {
                case .image:
                    guard let data = inbox.data(for: entry) else { failed += 1; continue }
                    items.append(try importImage(data: data, title: String(localized: "Shared photo")))
                case .link(let url):
                    items.append(try await loadLink(url))
                }
            } catch {
                failed += 1
            }
        }
        return (items, failed)
    }

    /// Deletes imported files older than `days` that no saved piece still uses.
    public static func pruneImports(keeping used: Set<String>, olderThan days: Double = 3, now: Date = Date()) {
        let folder = AppStorage.root.appendingPathComponent("Imports", isDirectory: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        for file in files where !used.contains("Imports/\(file.lastPathComponent)") {
            let modified = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? now
            if now.timeIntervalSince(modified) > days * 86_400 { try? FileManager.default.removeItem(at: file) }
        }
    }

    /// Encodes an image as JPEG, PNG or HEIC data.
    public static func encode(_ image: CGImage, type: UTType, quality: Double = 0.9) -> Data? {
        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? data as Data : nil
    }
}
