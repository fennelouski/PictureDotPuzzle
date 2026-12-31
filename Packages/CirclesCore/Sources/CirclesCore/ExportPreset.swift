import CoreGraphics
import Foundation

/// A size and container that a share target expects.
public struct ExportPreset: Identifiable, Sendable, Hashable, Codable {
    public enum Kind: String, Sendable, Codable { case video, gif, still }

    public let id: String
    public let title: String
    /// Where this size is used, for the picker subtitle.
    public let destinations: String
    public let pixelWidth: Int
    public let pixelHeight: Int
    public let kind: Kind
    public let framesPerSecond: Int
    /// Suggested length in seconds for animated kinds.
    public let duration: Double

    public var pixelSize: CGSize { CGSize(width: pixelWidth, height: pixelHeight) }
    public var aspectRatio: CGFloat { CGFloat(pixelWidth) / CGFloat(pixelHeight) }
    public var sizeLabel: String { "\(pixelWidth) × \(pixelHeight)" }
    /// The canvas proportions that fill this frame edge to edge, or the closest one.
    public var matchingAspect: CanvasAspect { .closest(toWidth: CGFloat(pixelWidth), height: CGFloat(pixelHeight)) }

    public init(id: String, title: String, destinations: String, pixelWidth: Int, pixelHeight: Int,
                kind: Kind, framesPerSecond: Int = 30, duration: Double = 8) {
        self.id = id
        self.title = title
        self.destinations = destinations
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
        self.kind = kind
        self.framesPerSecond = framesPerSecond
        self.duration = duration
    }

    // Vertical 9:16 at 1080 × 1920 is the full-screen size for Reels, Stories, TikTok, Shorts and
    // Snapchat. Feed posts crop to 4:5 (1080 × 1350) or 3:4 (1080 × 1440). H.264 at 30 fps with
    // square pixels is accepted everywhere; GIFs stay small so Messages and chat apps autoplay them.
    public static let story = ExportPreset(id: "story", title: String(localized: "Vertical video"),
        destinations: "Reels, Stories, TikTok, Shorts", pixelWidth: 1080, pixelHeight: 1920, kind: .video)
    public static let feedPortrait = ExportPreset(id: "feed45", title: String(localized: "Portrait post"),
        destinations: String(localized: "Instagram and Facebook feed"), pixelWidth: 1080, pixelHeight: 1350, kind: .video)
    public static let feedTall = ExportPreset(id: "feed34", title: String(localized: "Tall post"),
        destinations: String(localized: "Instagram grid, Threads"), pixelWidth: 1080, pixelHeight: 1440, kind: .video)
    public static let squareVideo = ExportPreset(id: "square", title: String(localized: "Square video"),
        destinations: String(localized: "Feeds, WhatsApp, anywhere"), pixelWidth: 1080, pixelHeight: 1080, kind: .video)
    public static let landscape = ExportPreset(id: "wide", title: String(localized: "Wide video"),
        destinations: "YouTube, X, Bluesky", pixelWidth: 1920, pixelHeight: 1080, kind: .video)
    public static let gif = ExportPreset(id: "gif", title: "GIF",
        destinations: String(localized: "Messages, Slack, Discord"), pixelWidth: 480, pixelHeight: 480, kind: .gif,
        framesPerSecond: 15, duration: 5)
    public static let gifTall = ExportPreset(id: "gif-tall", title: String(localized: "Tall GIF"),
        destinations: String(localized: "Messages, group chats"), pixelWidth: 405, pixelHeight: 720, kind: .gif,
        framesPerSecond: 15, duration: 5)
    public static let stillSquare = ExportPreset(id: "still-square", title: String(localized: "Square picture"),
        destinations: String(localized: "Posts, profile pictures"), pixelWidth: 2160, pixelHeight: 2160, kind: .still)
    public static let stillStory = ExportPreset(id: "still-story", title: String(localized: "Vertical picture"),
        destinations: String(localized: "Stories, wallpapers"), pixelWidth: 1080, pixelHeight: 1920, kind: .still)
    public static let stillPortrait = ExportPreset(id: "still-feed45", title: String(localized: "Portrait picture"),
        destinations: String(localized: "Instagram and Facebook feed"), pixelWidth: 1080, pixelHeight: 1350, kind: .still)

    public static let all: [ExportPreset] = [
        .story, .feedPortrait, .feedTall, .squareVideo, .landscape, .gif, .gifTall,
        .stillSquare, .stillStory, .stillPortrait,
    ]

    /// Where to draw a canvas of `canvasAspect` (width / height) inside this frame: as large as fits,
    /// centered, leaving `captionHeight` pixels free at the bottom when the canvas does not fill the frame.
    public func canvasRect(canvasAspect: CGFloat, captionHeight: CGFloat = 0) -> CGRect {
        let frame = pixelSize
        guard canvasAspect > 0 else { return CGRect(origin: .zero, size: frame) }
        if abs(canvasAspect - aspectRatio) < 0.01 { return CGRect(origin: .zero, size: frame) }
        let available = CGSize(width: frame.width, height: max(1, frame.height - captionHeight))
        let scale = min(available.width / canvasAspect, available.height)
        let size = CGSize(width: (scale * canvasAspect).rounded(.down), height: scale.rounded(.down))
        return CGRect(x: ((frame.width - size.width) / 2).rounded(.down),
                      y: ((available.height - size.height) / 2).rounded(.down),
                      width: size.width, height: size.height)
    }
}
