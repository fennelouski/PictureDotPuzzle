#if canImport(UIKit)
import CirclesCanvas
import CirclesCore
import CirclesModel
import CirclesPlatform
import CoreVideo
import SwiftUI

/// A canvas showing moving pictures as dots, shared by the camera and the video screen:
/// live mode, a readable pre-split mosaic, the detail level and freezing a frame.
@MainActor @Observable
final class LiveDots {
    static let depths = 2...6

    let controller = CanvasController()
    private(set) var depth = 4
    /// Pulled once per frame. Set before `begin` for sources that are polled (video).
    @ObservationIgnored var frameSource: (() -> CVPixelBuffer?)?
    @ObservationIgnored private var aspect = CanvasAspect.square

    func begin(settings: AppSettings, reduceMotion: Bool) {
        controller.style = settings.style
        controller.reduceMotion = reduceMotion || !settings.animationsEnabled
        aspect = settings.aspect
        restart(duration: 0.8)
    }

    func setDepth(_ newValue: Int) {
        let newValue = min(max(newValue, Self.depths.lowerBound), Self.depths.upperBound)
        guard newValue != depth else { return }
        let isCoarser = newValue < depth
        depth = newValue
        // Dots cannot merge, so a coarser mosaic starts again from one dot.
        if isCoarser { restart(duration: 0.4) } else { presplit(duration: 0.4) }
        Haptics.shared.select()
    }

    /// Freezes the frame on screen and stores it as a picture. Nil if there is no frame or it cannot be saved.
    func capture(title: String) async -> SessionItem? {
        guard let image = controller.freezeFrame() else { return nil }
        return try? await Task.detached { try PictureLoader.importImage(image, title: title) }.value
    }

    private func restart(duration: Double) {
        controller.beginLive(aspect: aspect, maxDepth: Self.depths.upperBound)
        controller.frameSource = frameSource
        presplit(duration: duration)
    }

    private func presplit(duration: Double) {
        controller.startAutoReveal(order: .centerOut, duration: controller.reduceMotion ? 0.05 : duration, toDepth: depth)
    }
}

/// Coarser and finer buttons for the pre-split mosaic.
struct DetailStepper: View {
    let live: LiveDots
    var isCompact = false

    var body: some View {
        let layout = isCompact ? AnyLayout(VStackLayout(spacing: CirclesMetrics.spacingS))
                               : AnyLayout(HStackLayout(spacing: CirclesMetrics.spacingS))
        layout {
            if !isCompact {
                Text(String(localized: "Detail") + " " + CirclesText.position(live.depth - LiveDots.depths.lowerBound + 1, LiveDots.depths.count))
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            CirclesIconButton(systemImage: "minus", label: String(localized: "Coarser dots")) { live.setDepth(live.depth - 1) }
                .disabled(live.depth <= LiveDots.depths.lowerBound)
            CirclesIconButton(systemImage: "plus", label: String(localized: "Finer dots")) { live.setDepth(live.depth + 1) }
                .disabled(live.depth >= LiveDots.depths.upperBound)
        }
        .accessibilityElement(children: .contain)
        .accessibilityValue(String(localized: "Detail") + " " + CirclesText.position(live.depth - LiveDots.depths.lowerBound + 1, LiveDots.depths.count))
    }
}

/// Detail stepper and shape chips. The shape is the player's setting, so the picture plays in it too.
struct LiveTuning: View {
    @Environment(AppSettings.self) private var settings
    let live: LiveDots

    var body: some View {
        VStack(alignment: .leading, spacing: CirclesMetrics.spacingM) {
            DetailStepper(live: live)
            FlowLayout {
                ForEach(ShapeKind.allCases) { shape in
                    Chip(shape.title, systemImage: shape.symbolName, isSelected: settings.style.shape == shape) {
                        settings.style.shape = shape
                        live.controller.style = settings.style
                    }
                }
            }
        }
    }
}

/// A full-screen explanation with one optional action. Scrolls when the text is larger than the window.
struct SourceMessage: View {
    let systemImage: String
    let title: String
    let detail: String
    var buttonTitle: String?
    var action: () -> Void = {}

    var body: some View {
        ViewThatFits(in: .vertical) {
            content
            ScrollView { content }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private var content: some View {
        VStack(spacing: CirclesMetrics.spacingL) {
            Image(systemName: systemImage)
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(title).font(.title3.weight(.semibold))
            Text(detail).foregroundStyle(.secondary)
            if let buttonTitle {
                CirclesPillButton(buttonTitle, action: action)
            }
        }
        .multilineTextAlignment(.center)
        .padding(CirclesMetrics.spacingXL)
        .readableWidth(440)
    }
}
#endif
