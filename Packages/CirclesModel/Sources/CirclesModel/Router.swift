import CirclesContent
import CirclesCore
import CirclesInbox
import CirclesMedia
import CoreGraphics
import Foundation
import Observation

/// What the player is playing right now: one picture, or a chain of them (a journey).
@MainActor @Observable
public final class PlaySession: Identifiable {
    public nonisolated let id = UUID()
    public var title: String
    public var items: [SessionItem]
    public var index = 0
    /// Canvas proportions shared by every picture in the session, so transitions line up.
    public var aspect: CanvasAspect
    /// The built-in pack this session plays, if any.
    public let packID: String?
    /// Items finished during this session.
    public var finished: Set<UUID> = []

    public init(title: String, items: [SessionItem], aspect: CanvasAspect, packID: String? = nil) {
        precondition(!items.isEmpty, "A session needs at least one picture")
        self.title = title
        self.items = items
        self.aspect = aspect
        self.packID = packID
    }

    public var current: SessionItem { items[min(index, items.count - 1)] }
    public var isJourney: Bool { items.count > 1 }
    public var hasNext: Bool { index + 1 < items.count }
    public var hasPrevious: Bool { index > 0 }
    public var isFinished: Bool { finished.count >= items.count }
}

/// One picture's reveal, handed to the share screen.
public struct ShareSegment: @unchecked Sendable {
    public var image: CGImage
    public var focus: CGPoint?
    public var grid: CanvasGrid
    /// Splits in the order the player made them. Empty means "make an automatic reveal".
    public var events: [SplitEvent]
    public let caption: String?

    /// Metadata may suggest a caption. Only an idea chosen for this picture can seed the editor.
    public init(picture: PictureInfo, replay: ReplayLog, selectedCaption: FunSuggestion?) {
        image = picture.image
        focus = picture.focus
        grid = replay.grid
        events = replay.events
        if let selectedCaption, case .caption(let text) = selectedCaption.action,
           picture.suggestions.contains(selectedCaption) {
            caption = text
        } else {
            caption = nil
        }
    }
}

/// Everything the share screen needs to export.
public struct ShareDraft: Identifiable, @unchecked Sendable {
    public let id = UUID()
    public var title: String
    public var segments: [ShareSegment]
    public var style: RenderStyle
    /// sRGB color behind the dots.
    public var background: SIMD3<Float>

    public init(title: String, segments: [ShareSegment], style: RenderStyle, background: SIMD3<Float>) {
        self.title = title
        self.segments = segments
        self.style = style
        self.background = background
    }
}

/// Navigation state shared by every screen. Screens ask the router to show things; the app shell
/// owns the actual presentation, so feature packages never import each other.
@MainActor @Observable
public final class AppRouter {
    public enum Sheet: Identifiable {
        case settings, emoji, link, camera, video, guess, share(ShareDraft)

        public var id: String {
            switch self {
            case .settings: "settings"
            case .emoji: "emoji"
            case .link: "link"
            case .camera: "camera"
            case .video: "video"
            case .guess: "guess"
            case .share(let draft): "share-\(draft.id)"
            }
        }
    }

    /// The play screen is shown while this is set.
    public var session: PlaySession?
    public var sheet: Sheet?
    /// A short message for the player ("2 photos could not be opened"). The shell shows and clears it.
    public var notice: String?
    /// True while pictures are being imported or downloaded.
    public var isImporting = false

    @ObservationIgnored private var isDrainingInbox = false
    @ObservationIgnored private var inboxNeedsCheck = false
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let library: Library

    public init(settings: AppSettings? = nil, library: Library? = nil) {
        self.settings = settings ?? .shared
        self.library = library ?? .shared
    }

    /// Starts playing pictures. One item is free play; several make a journey.
    public func play(_ items: [SessionItem], title: String, aspect: CanvasAspect? = nil, packID: String? = nil) {
        guard !items.isEmpty else { return }
        sheet = nil
        session = PlaySession(title: title, items: items, aspect: aspect ?? settings.aspect, packID: packID)
    }

    public func play(pack: JourneyPack) {
        play(pack.items.map(SessionItem.init), title: pack.title, packID: pack.id)
    }

    /// Continues a saved piece where it was left.
    public func play(piece: Piece) {
        play([SessionItem(title: piece.displayTitle, source: piece.source, pieceID: piece.id)], title: piece.displayTitle, aspect: piece.aspect)
    }

    /// Plays newly imported pictures, reporting any that failed.
    public func playImported(_ items: [SessionItem], failed: Int = 0) {
        if failed > 0 {
            notice = CirclesText.unopened(failed)
        }
        guard !items.isEmpty else { return }
        play(items, title: items.count == 1 ? items[0].title : CirclesText.pictures(items.count), aspect: nil)
    }

    /// Imports image bytes (photo picker, paste, drop) and plays them.
    public func open(imageData: [Data], title: String = String(localized: "Photo")) {
        var items: [SessionItem] = []
        var failed = 0
        for data in imageData {
            if let item = try? PictureLoader.importImage(data: data, title: title) { items.append(item) } else { failed += 1 }
        }
        playImported(items, failed: failed)
    }

    /// Downloads the picture behind a web link and plays it.
    public func open(remote url: URL) async {
        isImporting = true
        defer { isImporting = false }
        do {
            playImported([try await PictureLoader.importRemote(url)])
        } catch {
            notice = (error as? LocalizedError)?.errorDescription ?? String(localized: "That link did not lead to a picture.")
        }
    }

    /// Plays whatever the share extension left in the shared inbox.
    public func openInbox() async {
        await openInbox(.preferred(), loadLink: PictureLoader.importRemote)
    }

    func openInbox(_ inbox: SharedInbox, loadLink: (URL) async throws -> SessionItem) async {
        // Called every time the app becomes active, so do nothing visible when the inbox is empty.
        // A cold-start phase callback, an explicit inbox URL and a foreground transition can overlap.
        guard !isDrainingInbox else {
            inboxNeedsCheck = true
            return
        }
        var pending = inbox.pending()
        guard !pending.isEmpty else { return }
        isDrainingInbox = true
        isImporting = true
        defer {
            isDrainingInbox = false
            isImporting = false
        }
        // A foreground notification can arrive after a slow batch took its snapshot.
        // Fold any new arrivals into the same journey, even if several callbacks fired.
        var seen = Set<UUID>()
        var items: [SessionItem] = []
        var failed = 0
        while !pending.isEmpty {
            inboxNeedsCheck = false
            seen.formUnion(pending.map(\.id))
            let batch = await PictureLoader.drainInbox(inbox, entries: pending, loadLink: loadLink)
            items += batch.items
            failed += batch.failed
            guard inboxNeedsCheck else { break }
            pending = inbox.pending().filter { !seen.contains($0.id) }
        }
        playImported(items, failed: failed)
    }

    /// Handles `circles://` links and image files opened from other apps.
    public func handle(url: URL) async {
        if url.isFileURL {
            let scoped = url.startAccessingSecurityScopedResource()
            defer { if scoped { url.stopAccessingSecurityScopedResource() } }
            guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else {
                notice = String(localized: "That file could not be opened.")
                return
            }
            open(imageData: [data], title: url.deletingPathExtension().lastPathComponent)
            return
        }
        switch CirclesLink.parse(url) {
        case .openInbox: await openInbox()
        case .importRemote(let remote): await open(remote: remote)
        case .play(let packID):
            if let pack = BuiltInPacks.all.first(where: { $0.id == packID }) { play(pack: pack) }
        case nil: break
        }
    }
}
