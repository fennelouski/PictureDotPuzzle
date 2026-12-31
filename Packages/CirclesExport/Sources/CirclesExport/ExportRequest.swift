import CirclesCore
import CoreGraphics
import Foundation

/// One picture of an export with the reveal that was played on it.
public struct ExportSegment: @unchecked Sendable {
    public var image: CGImage
    /// Crop focus in unit coordinates (origin top-left), nil to center.
    public var focus: CGPoint?
    public var grid: CanvasGrid
    /// Recorded splits. Empty, foreign or unfinished logs are completed automatically.
    public var events: [SplitEvent]
    public var caption: String?

    public init(image: CGImage, focus: CGPoint?, grid: CanvasGrid, events: [SplitEvent], caption: String? = nil) {
        self.image = image
        self.focus = focus
        self.grid = grid
        self.events = events
        self.caption = caption
    }
}

/// Everything an export needs.
public struct ExportRequest: @unchecked Sendable {
    public enum Codec: Sendable { case h264, hevc }

    public var segments: [ExportSegment]
    public var style: RenderStyle
    /// sRGB color behind the dots.
    public var background: SIMD3<Float>
    public var preset: ExportPreset
    /// Seconds each reveal takes. nil uses `preset.duration`.
    public var revealDuration: Double?
    /// Reveals are squeezed so the whole file is no longer than this.
    public var maxDuration: Double = 58
    /// Seconds each finished picture stays on screen.
    public var holdDuration: Double = 1.0
    /// Fade to the real picture after each reveal.
    public var endsWithPhoto = true
    /// Order used when a segment has no usable recorded reveal.
    public var autoOrder: RevealOrder = .centerOut
    public var watermark: String? = "Circles"
    public var includeSound = true
    public var codec: Codec = .h264

    public init(segments: [ExportSegment], style: RenderStyle, background: SIMD3<Float>, preset: ExportPreset) {
        self.segments = segments
        self.style = style
        self.background = background
        self.preset = preset
    }
}

public enum ExportError: Error, LocalizedError {
    case noSegments
    case rendererUnavailable
    case cannotWrite(String)

    public var errorDescription: String? {
        switch self {
        case .noSegments: String(localized: "There is no picture to export.")
        case .rendererUnavailable: String(localized: "This device cannot draw the export.")
        case .cannotWrite(let reason): String(localized: "Could not save the file.") + " " + reason
        }
    }
}

/// When each part of one segment happens, in seconds from the start of the file.
public struct SegmentTiming: Sendable, Equatable {
    /// The single starting dot appears.
    public var start: Double
    /// The first split.
    public var revealStart: Double
    public var revealEnd: Double
    /// The real picture is fully faded in (equals `revealEnd` without a photo ending).
    public var photoFadeEnd: Double
    public var holdEnd: Double
    /// The morph into the next picture is done (equals `holdEnd` for the last segment).
    public var transitionEnd: Double
}

public struct ExportTimeline: Sendable {
    public var duration: Double
    public var frameCount: Int
    public var segments: [SegmentTiming]

    static let intro = 0.4, photoFade = 0.5, morph = 1.2

    init(_ request: ExportRequest) {
        let count = request.segments.count
        let fps = Double(Exporter.framesPerSecond(for: request.preset))
        guard count > 0 else {
            duration = 0
            frameCount = 0
            segments = []
            return
        }
        let fade = request.endsWithPhoto ? Self.photoFade : 0
        let hold = max(0, request.holdDuration)
        let fixed = Double(count) * (Self.intro + fade + hold) + Double(count - 1) * Self.morph
        var reveal = max(0.2, request.revealDuration ?? request.preset.duration)
        if fixed + Double(count) * reveal > request.maxDuration {
            // ponytail: reveals never go below 0.2 s, so many pictures with a tiny limit can still run over it.
            reveal = max(0.2, (request.maxDuration - fixed) / Double(count))
        }
        var timings: [SegmentTiming] = []
        var time = 0.0
        for index in 0..<count {
            let revealStart = time + Self.intro
            let revealEnd = revealStart + reveal
            let holdEnd = revealEnd + fade + hold
            let end = holdEnd + (index + 1 < count ? Self.morph : 0)
            timings.append(SegmentTiming(start: time, revealStart: revealStart, revealEnd: revealEnd,
                                         photoFadeEnd: revealEnd + fade, holdEnd: holdEnd, transitionEnd: end))
            time = end
        }
        segments = timings
        if request.preset.kind == .still {
            duration = 0
            frameCount = 1
        } else {
            frameCount = max(1, Int((time * fps).rounded()))
            duration = Double(frameCount) / fps
        }
    }
}
