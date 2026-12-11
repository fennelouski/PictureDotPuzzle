import SwiftUI

/// A short celebration made of colored dots that burst from the middle of the
/// view and fade. It plays once when it appears; give it a new `id` to play
/// again. With Reduce Motion on, the dots fade in and out in place.
public struct ConfettiBurst: View {
    /// How long the burst lasts, in seconds.
    public static let duration: TimeInterval = 1.6
    /// The palette used when the caller has none.
    public static let defaultColors: [Color] = [.red, .orange, .yellow, .green, .mint, .blue, .purple, .pink]

    private let colors: [Color]
    private let count: Int
    @State private var start: Date?
    @State private var isDone = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Creates a burst. Pass the colors of the finished picture so the dots match it.
    public init(colors: [Color] = ConfettiBurst.defaultColors, count: Int = 80) {
        self.colors = colors.isEmpty ? Self.defaultColors : colors
        self.count = min(max(count, 0), 400)
    }

    public var body: some View {
        TimelineView(.animation(paused: isDone)) { timeline in
            Canvas { context, size in
                guard let start, !isDone else { return }
                let progress = timeline.date.timeIntervalSince(start) / Self.duration
                guard progress < 1 else { return }
                for index in 0..<count {
                    let dot = Self.dot(index, progress: progress, in: size, reduceMotion: reduceMotion)
                    let rect = CGRect(x: dot.center.x - dot.radius, y: dot.center.y - dot.radius,
                                      width: dot.radius * 2, height: dot.radius * 2)
                    context.fill(Path(ellipseIn: rect),
                                 with: .color(colors[index % colors.count].opacity(dot.opacity)))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task {
            start = Date()
            try? await Task.sleep(for: .seconds(Self.duration))
            isDone = true
        }
    }

    /// One dot at a moment of the burst.
    struct Dot: Equatable {
        var center: CGPoint
        var radius: CGFloat
        var opacity: Double
    }

    /// Where dot `index` is at `progress` (0 to 1). Each dot's direction, reach
    /// and size come from its index, so the burst needs no stored state.
    static func dot(_ index: Int, progress: Double, in size: CGSize, reduceMotion: Bool) -> Dot {
        func spread(_ step: Double) -> Double { (Double(index) * step).truncatingRemainder(dividingBy: 1) }
        let t = min(max(progress, 0), 1)
        let angle = spread(0.6180339887) * 2 * .pi
        let reach = (0.3 + 0.7 * spread(0.7548776662)) * 0.5 * Double(hypot(size.width, size.height))
        let radius = 4 + 8 * spread(0.5698402910)
        // Moving dots ease out and sink a little. Calm dots hold still and only fade.
        let travel = reduceMotion ? 0.7 : 1 - pow(1 - t, 3)
        let sink = reduceMotion ? 0 : 0.15 * Double(size.height) * t * t
        return Dot(
            center: CGPoint(x: Double(size.width) / 2 + cos(angle) * reach * travel,
                            y: Double(size.height) / 2 + sin(angle) * reach * travel + sink),
            radius: radius * (reduceMotion ? 1 : 1 - 0.3 * t),
            opacity: reduceMotion ? sin(.pi * t) : min(1, (1 - t) / 0.4))
    }
}
