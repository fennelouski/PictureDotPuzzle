import CirclesContent
import CirclesModel
import CirclesPlatform
import CirclesSound
import FeatureGuess
import FeatureHome
import FeaturePlay
import FeatureShare
import FeatureSources
import SwiftUI

@main
struct CirclesApp: App {
    @State private var settings = AppSettings.shared
    @State private var library = Library.shared
    @State private var router = AppRouter()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(settings)
                .environment(library)
                .environment(router)
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button(String(localized: "New Emoji Picture")) { router.sheet = .emoji }
                    .keyboardShortcut("n")
                Button(String(localized: "Open Picture Link")) { router.sheet = .link }
                    .keyboardShortcut("l")
                Button(String(localized: "Guess the emoji")) { router.sheet = .guess }
                    .keyboardShortcut("g")
            }
        }
    }
}

/// Owns presentation for the whole app: home underneath, the play screen over it, one sheet at a time.
/// Feature packages only talk to `AppRouter`, so they never import each other.
struct RootView: View {
    @Environment(AppRouter.self) private var router
    @Environment(AppSettings.self) private var settings
    @Environment(Library.self) private var library
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        @Bindable var router = router
        ZStack {
            HomeScreen()
                .accessibilityHidden(router.session != nil)
            if let session = router.session {
                PlayScreen(session: session)
                    .id(session.id)
                    .transition(.opacity)
                    .zIndex(1)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: router.session?.id)
        .sheet(item: $router.sheet) { sheet in
            sheetContent(sheet)
                .environment(settings)
                .environment(library)
                .environment(router)
                .preferredColorScheme(colorScheme)
        }
        .overlay(alignment: .top) { NoticeBanner(text: $router.notice) }
        .preferredColorScheme(colorScheme)
        .debugCanvasSize()
        .onOpenURL { url in Task { await router.handle(url: url) } }
        .onChange(of: scenePhase, initial: true) { _, phase in
            switch phase {
            case .active: Task { await router.openInbox() }
            case .background: library.flush()
            default: break
            }
        }
        .onChange(of: settings.soundEnabled, initial: true) { _, on in SoundEngine.shared.isEnabled = on }
        .onChange(of: settings.soundVolume, initial: true) { _, volume in SoundEngine.shared.volume = Float(volume) }
        .onChange(of: settings.hapticsEnabled, initial: true) { _, on in Haptics.shared.isEnabled = on }
        .task {
            PictureLoader.pruneImports(keeping: library.usedImportPaths)
            runLaunchDemo()
        }
    }

    private var colorScheme: ColorScheme? {
        switch settings.appearance {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }

    @ViewBuilder
    private func sheetContent(_ sheet: AppRouter.Sheet) -> some View {
        switch sheet {
        case .settings: SettingsScreen()
        case .emoji: EmojiComposerScreen()
        case .link: LinkImportScreen()
        case .camera: CameraScreen()
        case .video: VideoImportScreen()
        case .guess: GuessScreen()
        case .share(let draft): ShareScreen(draft: draft)
        }
    }

    /// `-CirclesDemo <name>` opens a screen at launch, for UI tests and screenshots:
    /// play, photo, emoji, settings, link, camera, video, guess.
    private func runLaunchDemo() {
        switch UserDefaults.standard.string(forKey: "CirclesDemo") {
        case "play": if let pack = BuiltInPacks.all.first { router.play(pack: pack) }
        case "photo": router.play([SessionItem(title: String(localized: "Flowers"), source: .bundled("SampleVase.jpg"))], title: String(localized: "Flowers"))
        case "emoji": router.sheet = .emoji
        case "settings": router.sheet = .settings
        case "link": router.sheet = .link
        case "camera": router.sheet = .camera
        case "video": router.sheet = .video
        case "guess": router.sheet = .guess
        default: break
        }
    }
}

/// A short message that slides in at the top and leaves by itself.
private struct NoticeBanner: View {
    @Binding var text: String?

    var body: some View {
        if let text {
            Label(text, systemImage: "info.circle.fill")
                .font(.callout.weight(.medium))
                .multilineTextAlignment(.leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .frame(maxWidth: 520)
                .transition(.move(edge: .top).combined(with: .opacity))
                .accessibilityAddTraits(.isStaticText)
                .onTapGesture { self.text = nil }
                .task(id: text) {
                    AccessibilityNotification.Announcement(text).post()
                    try? await Task.sleep(for: .seconds(5))
                    if self.text == text { self.text = nil }
                }
        }
    }
}

private extension View {
    /// `-CirclesCanvasSize 669x951` runs the app inside a frame of that size, so the open iPhone Duo
    /// layouts (whose inside screen the Simulator cannot unfold from the command line) can be checked
    /// on a larger device. Combine with `-CirclesSimulatedFold book`.
    @ViewBuilder
    func debugCanvasSize() -> some View {
        if let parts = UserDefaults.standard.string(forKey: "CirclesCanvasSize")?.split(separator: "x"), parts.count == 2,
           let width = Double(parts[0]), let height = Double(parts[1]) {
            frame(width: width, height: height)
                .clipped()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.black)
                .ignoresSafeArea()
        } else {
            self
        }
    }
}
