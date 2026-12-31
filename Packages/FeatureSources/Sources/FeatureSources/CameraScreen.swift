#if canImport(UIKit)
import CirclesCamera
import CirclesCanvas
import CirclesModel
import CirclesPlatform
import SwiftUI
import UIKit

/// The live dot camera: the viewfinder is made of dots, the shutter plays the frame.
public struct CameraScreen: View {
    @Environment(AppRouter.self) private var router
    @Environment(AppSettings.self) private var settings
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var model = CameraModel()

    public init() {}

    public var body: some View {
        NavigationStack {
            content
                .navigationTitle(String(localized: "Camera"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(String(localized: "Close")) { router.sheet = nil } }
                }
        }
        .task { await start() }
        .onDisappear { model.stop() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { model.stop() } else if phase == .active { Task { await start() } }
        }
    }

    private func start() async {
        await model.start(settings: settings, reduceMotion: reduceMotion)
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .requesting, .running:
            StageScaffold(minControls: 190) { _ in
                CanvasView(controller: model.live.controller)
                    .overlay {
                        if model.phase == .requesting {
                            ProgressView(String(localized: "Starting the camera"))
                                .padding(CirclesMetrics.spacingL)
                                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: CirclesMetrics.cornerCard, style: .continuous))
                        }
                    }
                    .padding(CirclesMetrics.spacingS)
            } controls: { layout in
                controls(isRail: layout.isRail)
            }
        case .unauthorized:
            SourceMessage(systemImage: "camera.badge.ellipsis", title: String(localized: "Camera access is off"),
                          detail: String(localized: "Circles uses the camera to show what it sees as dots. Allow the camera in Settings."),
                          buttonTitle: String(localized: "Open Settings")) {
                if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
            }
        case .unavailable:
            SourceMessage(systemImage: "video.slash", title: String(localized: "No camera here"),
                          detail: String(localized: "This device has no camera that Circles can use."),
                          buttonTitle: String(localized: "Choose a photo instead")) { router.sheet = nil }
        case .failed(let message):
            SourceMessage(systemImage: "exclamationmark.triangle", title: String(localized: "The camera stopped"),
                          detail: message, buttonTitle: String(localized: "Try again")) { Task { await start() } }
        }
    }

    private func controls(isRail: Bool) -> some View {
        ScrollView {
            if isRail {
                VStack(spacing: CirclesMetrics.spacingM) {
                    shutter
                    flipButton
                    DetailStepper(live: model.live, isCompact: true)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, CirclesMetrics.spacingM)
            } else {
                VStack(spacing: CirclesMetrics.spacingL) {
                    HStack {
                        flipButton
                        Spacer(minLength: 0)
                        shutter
                        Spacer(minLength: 0)
                        // Balances the flip button so the shutter stays centered.
                        Color.clear.frame(width: CirclesMetrics.minTapTarget, height: CirclesMetrics.minTapTarget)
                    }
                    LiveTuning(live: model.live)
                }
                .padding(CirclesMetrics.spacingL)
                .readableWidth(460)
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .disabled(model.phase != .running || model.isBusy)
    }

    private var shutter: some View {
        Button {
            Task { await model.capture(router: router) }
        } label: {
            ZStack {
                Circle().strokeBorder(.primary, lineWidth: 4)
                Circle().fill(.primary).padding(8)
            }
            .frame(width: 68, height: 68)
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "Take picture"))
    }

    private var flipButton: some View {
        CirclesIconButton(systemImage: "arrow.triangle.2.circlepath.camera", label: String(localized: "Flip camera")) {
            Task { await model.flip() }
        }
    }
}

@MainActor @Observable
private final class CameraModel {
    enum Phase: Equatable { case requesting, running, unauthorized, unavailable, failed(String) }

    private(set) var phase = Phase.requesting
    /// True while switching lenses or saving the picture.
    private(set) var isBusy = false
    // Lazy so making the model costs nothing; SwiftUI builds it more often than it keeps it.
    @ObservationIgnored private(set) lazy var live = LiveDots()
    @ObservationIgnored private lazy var camera = CameraSession()
    @ObservationIgnored private var isStarting = false
    @ObservationIgnored private var hasBegun = false

    func start(settings: AppSettings, reduceMotion: Bool) async {
        guard !isStarting, !isBusy else { return }
        guard CameraSession.isCameraLikelyAvailable, live.controller.isRenderingAvailable else {
            phase = .unavailable
            return
        }
        isStarting = true
        defer { isStarting = false }
        if case .failed = phase { phase = .requesting }
        if !hasBegun {
            hasBegun = true
            live.begin(settings: settings, reduceMotion: reduceMotion)
            let controller = live.controller
            camera.onFrame = { controller.submit(pixelBuffer: $0) }
            camera.onStateChange = { [weak self] _ in Task { @MainActor in self?.syncPhase() } }
        }
        await camera.start(lens: camera.lens)
        syncPhase()
    }

    func stop() {
        if hasBegun { camera.stop() }
    }

    func flip() async {
        guard !isBusy else { return }
        isBusy = true
        let previous = camera.lens
        await camera.switchLens()
        // A device with one camera has nothing to flip to; keep the one that works.
        if camera.state == .unavailable { await camera.start(lens: previous) }
        isBusy = false
        syncPhase()
    }

    func capture(router: AppRouter) async {
        guard !isBusy else { return }
        isBusy = true
        defer { isBusy = false }
        Haptics.shared.select()
        if let item = await live.capture(title: String(localized: "Camera")) {
            camera.stop()
            router.play([item], title: String(localized: "Camera"))
        } else {
            camera.stop()
            hasBegun = false // freezing ended live mode; String(localized: "Try again") begins it again
            phase = .failed(String(localized: "The picture could not be saved."))
        }
    }

    /// Reads the camera's current state, so a late callback can never apply a stale one.
    private func syncPhase() {
        guard !isBusy else { return }
        switch camera.state {
        case .idle: break // stopped on purpose (background, closing); keep what is shown
        case .running: phase = .running
        case .unauthorized: phase = .unauthorized
        case .unavailable: phase = .unavailable
        case .failed(let message): if hasBegun { phase = .failed(message) }
        }
    }
}
#endif
