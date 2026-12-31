import CirclesCore
import Foundation
import Observation

/// Every user preference. Each change is written to UserDefaults at once, so a setting survives
/// closing a screen and relaunching the app.
@MainActor @Observable
public final class AppSettings {
    public enum Appearance: String, CaseIterable, Sendable, Identifiable {
        case system, light, dark
        public var id: String { rawValue }
        public var title: String {
            switch self {
            case .system: String(localized: "System")
            case .light: String(localized: "Light")
            case .dark: String(localized: "Dark")
            }
        }
    }

    public static let shared = AppSettings()

    @ObservationIgnored private let defaults: UserDefaults

    public var appearance: Appearance { didSet { defaults.set(appearance.rawValue, forKey: "appearance") } }
    public var soundEnabled: Bool { didSet { defaults.set(soundEnabled, forKey: "soundEnabled") } }
    public var soundVolume: Double { didSet { defaults.set(soundVolume, forKey: "soundVolume") } }
    public var hapticsEnabled: Bool { didSet { defaults.set(hapticsEnabled, forKey: "hapticsEnabled") } }
    /// Interface animation (dot pops, transitions, confetti). The system Reduce Motion setting always wins.
    public var animationsEnabled: Bool { didSet { defaults.set(animationsEnabled, forKey: "animationsEnabled") } }
    /// Moving the pointer over the canvas reveals dots without clicking (Mac and iPad pointers).
    public var hoverReveals: Bool { didSet { defaults.set(hoverReveals, forKey: "hoverReveals") } }
    /// The look applied to new pictures; updated whenever the player changes the look.
    public var style: RenderStyle { didSet { save(style, "style") } }
    /// Canvas proportions for journeys and generated pictures.
    public var aspect: CanvasAspect { didSet { defaults.set(aspect.rawValue, forKey: "aspect") } }
    /// When true, a photo opens in the proportions closest to its own instead of `aspect`.
    public var matchPhotoAspect: Bool { didSet { defaults.set(matchPhotoAspect, forKey: "matchPhotoAspect") } }
    public var revealOrder: RevealOrder { didSet { defaults.set(revealOrder.rawValue, forKey: "revealOrder") } }
    /// Seconds an automatic reveal takes.
    public var autoRevealSeconds: Double { didSet { defaults.set(autoRevealSeconds, forKey: "autoRevealSeconds") } }
    /// Share of the picture that must be revealed by hand before it finishes itself, 0.3 to 1.
    public var finishThreshold: Double { didSet { defaults.set(finishThreshold, forKey: "finishThreshold") } }
    /// In a journey, move to the next picture a moment after one is finished.
    public var autoAdvance: Bool { didSet { defaults.set(autoAdvance, forKey: "autoAdvance") } }
    public var showSuggestions: Bool { didSet { defaults.set(showSuggestions, forKey: "showSuggestions") } }
    public var exportWatermark: Bool { didSet { defaults.set(exportWatermark, forKey: "exportWatermark") } }
    public var exportSound: Bool { didSet { defaults.set(exportSound, forKey: "exportSound") } }
    public var exportEndsWithPhoto: Bool { didSet { defaults.set(exportEndsWithPhoto, forKey: "exportEndsWithPhoto") } }
    public var exportCaption: Bool { didSet { defaults.set(exportCaption, forKey: "exportCaption") } }
    public var exportSeconds: Double { didSet { defaults.set(exportSeconds, forKey: "exportSeconds") } }
    public var lastPresetID: String { didSet { defaults.set(lastPresetID, forKey: "lastPresetID") } }
    public var hasPlayedBefore: Bool { didSet { defaults.set(hasPlayedBefore, forKey: "hasPlayedBefore") } }

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        // `bool(forKey:)` and `double(forKey:)` also parse launch arguments such as `-autoAdvance NO`.
        func bool(_ key: String, _ fallback: Bool) -> Bool { defaults.object(forKey: key) == nil ? fallback : defaults.bool(forKey: key) }
        func double(_ key: String, _ fallback: Double, _ range: ClosedRange<Double>) -> Double {
            min(max(defaults.object(forKey: key) == nil ? fallback : defaults.double(forKey: key), range.lowerBound), range.upperBound)
        }
        appearance = Appearance(rawValue: defaults.string(forKey: "appearance") ?? "") ?? .system
        soundEnabled = bool("soundEnabled", true)
        soundVolume = double("soundVolume", 0.7, 0...1)
        hapticsEnabled = bool("hapticsEnabled", true)
        animationsEnabled = bool("animationsEnabled", true)
        hoverReveals = bool("hoverReveals", true)
        style = Self.load(RenderStyle.self, "style", defaults) ?? RenderStyle()
        aspect = CanvasAspect(rawValue: defaults.string(forKey: "aspect") ?? "") ?? .square
        matchPhotoAspect = bool("matchPhotoAspect", true)
        revealOrder = RevealOrder(rawValue: defaults.string(forKey: "revealOrder") ?? "") ?? .smart
        autoRevealSeconds = double("autoRevealSeconds", 8, 2...30)
        finishThreshold = double("finishThreshold", 0.6, 0.3...1)
        autoAdvance = bool("autoAdvance", true)
        showSuggestions = bool("showSuggestions", true)
        exportWatermark = bool("exportWatermark", true)
        exportSound = bool("exportSound", true)
        exportEndsWithPhoto = bool("exportEndsWithPhoto", true)
        exportCaption = bool("exportCaption", true)
        exportSeconds = double("exportSeconds", 8, 3...20)
        lastPresetID = defaults.string(forKey: "lastPresetID") ?? ExportPreset.story.id
        hasPlayedBefore = bool("hasPlayedBefore", false)
    }

    private func save<T: Encodable>(_ value: T, _ key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }

    private static func load<T: Decodable>(_ type: T.Type, _ key: String, _ defaults: UserDefaults) -> T? {
        defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(type, from: $0) }
    }
}
