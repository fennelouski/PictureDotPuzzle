#if canImport(UIKit)
import CirclesCamera
import CirclesCanvas
import CirclesModel
import CirclesPlatform
import CoreTransferable
import PhotosUI
import QuartzCore
import SwiftUI

/// Choose a video, then play it as moving dots or turn eight of its frames into a journey.
public struct VideoImportScreen: View {
    @Environment(AppRouter.self) private var router
    @Environment(AppSettings.self) private var settings
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var selection: PhotosPickerItem?
    @State private var model = VideoModel()

    public init() {}

    public var body: some View {
        NavigationStack {
            content
                .navigationTitle(String(localized: "Video"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(String(localized: "Cancel")) { router.sheet = nil } }
                }
        }
        .onChange(of: selection) { _, item in
            guard let item else { return }
            selection = nil // so the same video can be chosen again
            Task { await model.load(item) }
        }
        .onChange(of: scenePhase) { _, phase in model.setPlaying(phase == .active) }
        .onDisappear { model.close() }
    }

    @ViewBuilder private var content: some View {
        if model.phase == .live {
            StageScaffold(minControls: 190) { _ in
                CanvasView(controller: model.live.controller).padding(CirclesMetrics.spacingS)
            } controls: { layout in
                liveControls(isRail: layout.isRail)
            }
        } else {
            ScrollView {
                VStack(spacing: CirclesMetrics.spacingL) {
                    poster
                    if let message = model.message {
                        Label(message, systemImage: "exclamationmark.triangle").font(.footnote)
                    }
                    switch model.phase {
                    case .choose:
                        picker(String(localized: "Choose a video"), prominent: true)
                    case .loading:
                        ProgressView(String(localized: "Opening video"))
                    case .extracting:
                        ProgressView(String(localized: "Getting 8 frames"))
                    case .ready, .live:
                        CirclesPillButton(String(localized: "Play as moving dots"), systemImage: "play.circle", fullWidth: true) {
                            Task { await model.playLive(settings: settings, reduceMotion: reduceMotion) }
                        }
                        CirclesPillButton(String(localized: "Make a journey from 8 frames"), systemImage: "square.stack.3d.down.right",
                                          prominent: false, fullWidth: true) {
                            Task { await model.makeJourney(router: router) }
                        }
                        picker(String(localized: "Choose another video"), prominent: false)
                    }
                }
                .padding(CirclesMetrics.spacingL)
                .readableWidth(480)
            }
        }
    }

    private var poster: some View {
        let card = RoundedRectangle(cornerRadius: CirclesMetrics.cornerCard, style: .continuous)
        return Group {
            if let image = model.poster {
                Image(decorative: image, scale: 1).resizable().scaledToFit().clipShape(card)
                    .accessibilityElement()
                    .accessibilityLabel(String(localized: "First frame of the video"))
            } else {
                Image(systemName: "film")
                    .font(.system(size: 56))
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity)
                    .frame(height: 160)
                    .background(.fill.tertiary, in: card)
                    .accessibilityHidden(true)
            }
        }
        .frame(maxHeight: 280)
    }

    private func picker(_ title: String, prominent: Bool) -> some View {
        PhotosPicker(selection: $selection, matching: .videos, preferredItemEncoding: .current) {
            Label(title, systemImage: "video")
        }
        .buttonStyle(CirclesPillButtonStyle(prominent: prominent, fullWidth: true))
    }

    private func liveControls(isRail: Bool) -> some View {
        ScrollView {
            if isRail {
                VStack(spacing: CirclesMetrics.spacingM) {
                    CirclesIconButton(systemImage: "camera.viewfinder", label: String(localized: "Use this frame"), isActive: true, action: useFrame)
                    DetailStepper(live: model.live, isCompact: true)
                    CirclesIconButton(systemImage: "chevron.backward", label: String(localized: "Back")) { model.stopLive() }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, CirclesMetrics.spacingM)
            } else {
                VStack(alignment: .leading, spacing: CirclesMetrics.spacingL) {
                    CirclesPillButton(String(localized: "Use this frame"), systemImage: "camera.viewfinder", fullWidth: true, action: useFrame)
                    LiveTuning(live: model.live)
                    CirclesPillButton(String(localized: "Back"), systemImage: "chevron.backward", prominent: false) { model.stopLive() }
                }
                .padding(CirclesMetrics.spacingL)
                .readableWidth(460)
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .disabled(model.isBusy)
    }

    private func useFrame() {
        Task { await model.useFrame(router: router) }
    }
}

/// The chosen movie, copied into the temporary directory so it outlives the picker.
private struct PickedMovie: Transferable {
    let url: URL

    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(importedContentType: .movie) { received in
            let name = "circles-video-\(UUID().uuidString).\(received.file.pathExtension)"
            let copy = FileManager.default.temporaryDirectory.appendingPathComponent(name)
            try FileManager.default.copyItem(at: received.file, to: copy)
            return PickedMovie(url: copy)
        }
    }
}

@MainActor @Observable
private final class VideoModel {
    enum Phase: Equatable { case choose, loading, ready, live, extracting }

    private(set) var phase = Phase.choose
    private(set) var message: String?
    private(set) var poster: CGImage?
    private(set) var isBusy = false
    // Lazy so making the model costs nothing; SwiftUI builds it more often than it keeps it.
    @ObservationIgnored private(set) lazy var live = LiveDots()
    @ObservationIgnored private var url: URL?
    @ObservationIgnored private var source: VideoFrameSource?

    func load(_ item: PhotosPickerItem) async {
        close()
        phase = .loading
        url = (try? await item.loadTransferable(type: PickedMovie.self))?.url
        if let url { poster = await VideoFrameSource.posterFrame(url: url, maxPixel: 1024) }
        guard poster != nil else {
            close()
            message = String(localized: "That video could not be read.")
            return
        }
        phase = .ready
    }

    func playLive(settings: AppSettings, reduceMotion: Bool) async {
        guard let url, phase == .ready else { return }
        guard live.controller.isRenderingAvailable else {
            message = String(localized: "Moving dots are not available on this device.")
            return
        }
        message = nil
        // Opening the file waits for its header, so not on the main thread.
        let source = await Task.detached { VideoFrameSource(url: url, loops: true) }.value
        guard url == self.url, phase == .ready else { return }
        guard source.naturalSize != .zero else {
            message = String(localized: "That video could not be read.")
            return
        }
        self.source = source
        live.frameSource = { source.copyPixelBuffer(forHostTime: CACurrentMediaTime()) }
        live.begin(settings: settings, reduceMotion: reduceMotion)
        source.start()
        phase = .live
    }

    func stopLive() {
        source?.stop()
        source = nil
        if phase == .live {
            live.frameSource = nil
            live.controller.frameSource = nil
            phase = .ready
        }
    }

    func setPlaying(_ isPlaying: Bool) {
        if isPlaying { source?.start() } else { source?.pause() }
    }

    func useFrame(router: AppRouter) async {
        guard !isBusy, phase == .live else { return }
        isBusy = true
        defer { isBusy = false }
        if let item = await live.capture(title: String(localized: "Video frame")) {
            router.play([item], title: String(localized: "Video frame"))
        } else {
            stopLive()
            message = String(localized: "That frame could not be saved.")
        }
    }

    func makeJourney(router: AppRouter) async {
        guard let url, phase == .ready else { return }
        phase = .extracting
        message = nil
        let items = await Task.detached(priority: .userInitiated) { () -> [SessionItem] in
            let frames = await VideoFrameSource.frames(url: url, count: 8, maxPixel: 1600)
            return frames.enumerated().compactMap { index, frame in
                try? PictureLoader.importImage(frame, title: String(localized: "Frame") + " " + (index + 1).formatted())
            }
        }.value
        guard url == self.url, phase == .extracting else { return } // closed or replaced meanwhile
        if items.isEmpty {
            phase = .ready
            message = String(localized: "That video could not be read.")
        } else {
            router.play(items, title: String(localized: "Video journey"))
        }
    }

    /// Stops playback, forgets the video and deletes the temporary copy.
    func close() {
        stopLive()
        if let url { try? FileManager.default.removeItem(at: url) }
        url = nil
        poster = nil
        message = nil
        phase = .choose
    }
}
#endif
