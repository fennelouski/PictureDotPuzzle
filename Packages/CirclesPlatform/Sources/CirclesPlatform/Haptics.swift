import Foundation
#if canImport(UIKit) && canImport(CoreHaptics)
import CoreHaptics
import UIKit
#endif

/// One transient tap: when it lands, how strong and how sharp it feels.
struct HapticTap: Equatable {
    var time: TimeInterval = 0
    var intensity: Float
    var sharpness: Float
}

/// Lets one event through per `interval`.
struct RateLimiter {
    var interval: TimeInterval
    private var last = -TimeInterval.infinity

    init(interval: TimeInterval) {
        self.interval = interval
    }

    mutating func allow(at now: TimeInterval) -> Bool {
        guard now - last >= interval else { return false }
        last = now
        return true
    }
}

/// The app's haptics. Safe to call from any thread. Every method returns at
/// once and does nothing on macOS, Mac Catalyst, the Simulator and when
/// `isEnabled` is false.
public final class Haptics: @unchecked Sendable {
    /// The one instance the app uses.
    public static let shared = Haptics()

    private let lock = NSLock()
    private var enabled = true

    /// Set from the app's haptics setting. On by default.
    public var isEnabled: Bool {
        get { lock.withLock { enabled } }
        set { lock.withLock { enabled = newValue } }
    }

    /// Warms up the engine so the first tap is not late. Call when a canvas appears.
    public func prepare() {
        #if canImport(UIKit) && canImport(CoreHaptics)
        guard Self.isLive, supportsCoreHaptics, isEnabled else { return }
        queue.async { _ = self.startedEngine() }
        #endif
    }

    /// A dot split at quadtree `level` (0 is the first big dot). Pass the
    /// number of dots split in the same moment as `count`: a burst is one
    /// slightly stronger tap. Limited to about 25 taps a second.
    public func split(level: Int, count: Int = 1) {
        play(limited: true) { [Self.splitTap(level: level, count: count)] }
    }

    /// A picture is fully revealed: three rising taps.
    public func complete() { play { Self.completeTaps } }

    /// A choice changed.
    public func select() { play { [HapticTap(intensity: 0.45, sharpness: 0.6)] } }

    /// Something worked, such as a right guess or a finished export.
    public func success() { play { Self.successTaps } }

    /// Something did not work, such as a wrong guess.
    public func failure() { play { Self.failureTaps } }

    /// One picture gives way to the next.
    public func transition() { play { Self.transitionTaps } }

    // MARK: Feel

    /// Deeper levels are sharper and lighter; a burst is a little stronger.
    static func splitTap(level: Int, count: Int) -> HapticTap {
        let depth = Float(min(max(level, 0), 8)) / 8
        let burst = min(Float(min(max(count, 1), 100) - 1) * 0.04, 0.2)
        return HapticTap(intensity: min(1, 0.8 - 0.5 * depth + burst), sharpness: 0.25 + 0.65 * depth)
    }

    static let completeTaps = [
        HapticTap(time: 0, intensity: 0.55, sharpness: 0.35),
        HapticTap(time: 0.11, intensity: 0.75, sharpness: 0.55),
        HapticTap(time: 0.22, intensity: 1, sharpness: 0.75),
    ]
    static let successTaps = [
        HapticTap(time: 0, intensity: 0.6, sharpness: 0.5),
        HapticTap(time: 0.12, intensity: 0.9, sharpness: 0.7),
    ]
    static let failureTaps = [
        HapticTap(time: 0, intensity: 0.8, sharpness: 0.2),
        HapticTap(time: 0.14, intensity: 0.55, sharpness: 0.1),
    ]
    static let transitionTaps = [
        HapticTap(time: 0, intensity: 0.45, sharpness: 0.15),
        HapticTap(time: 0.09, intensity: 0.7, sharpness: 0.3),
    ]

    // MARK: Engine

    #if canImport(UIKit) && canImport(CoreHaptics)
    /// False where there is nothing to feel, so calls cost one branch.
    private static let isLive: Bool = {
        #if targetEnvironment(simulator) || targetEnvironment(macCatalyst)
        return false
        #else
        return true
        #endif
    }()

    private var limiter = RateLimiter(interval: 0.04)   // guarded by `lock`
    private let queue = DispatchQueue(label: "com.nathanfennel.circlestothemax.haptics", qos: .userInteractive)
    private let supportsCoreHaptics = CHHapticEngine.capabilitiesForHardware().supportsHaptics
    private var engine: CHHapticEngine?                 // used on `queue` only
    private var isRunning = false                       // used on `queue` only

    init() {
        guard Self.isLive else { return }
        // The system stops the engine in the background. Start again on the next tap.
        NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification, object: nil, queue: nil
        ) { [weak self] _ in
            self?.queue.async { self?.isRunning = false }
        }
    }

    private func play(limited: Bool = false, _ taps: () -> [HapticTap]) {
        guard Self.isLive else { return }
        let allowed = lock.withLock {
            enabled && (!limited || limiter.allow(at: ProcessInfo.processInfo.systemUptime))
        }
        guard allowed else { return }
        let taps = taps()
        guard supportsCoreHaptics else {
            let intensity = CGFloat(taps.map(\.intensity).max() ?? 0.5)
            Task { @MainActor in
                UIImpactFeedbackGenerator(style: .medium).impactOccurred(intensity: intensity)
            }
            return
        }
        queue.async { [self] in
            guard let engine = startedEngine() else { return }
            do {
                let events = taps.map {
                    CHHapticEvent(eventType: .hapticTransient, parameters: [
                        CHHapticEventParameter(parameterID: .hapticIntensity, value: $0.intensity),
                        CHHapticEventParameter(parameterID: .hapticSharpness, value: $0.sharpness),
                    ], relativeTime: $0.time)
                }
                let player = try engine.makePlayer(with: CHHapticPattern(events: events, parameters: []))
                try player.start(atTime: CHHapticTimeImmediate)
            } catch {
                isRunning = false   // start again on the next tap
            }
        }
    }

    /// The engine, started. Call on `queue`.
    private func startedEngine() -> CHHapticEngine? {
        if engine == nil, let made = try? CHHapticEngine() {
            made.playsHapticsOnly = true
            made.isAutoShutdownEnabled = true
            made.stoppedHandler = { [weak self] _ in self?.queue.async { self?.isRunning = false } }
            made.resetHandler = { [weak self] in self?.queue.async { self?.isRunning = false } }
            engine = made
        }
        guard let engine else { return nil }
        if !isRunning {
            guard (try? engine.start()) != nil else { return nil }
            isRunning = true
        }
        return engine
    }
    #else
    init() {}

    private func play(limited: Bool = false, _ taps: () -> [HapticTap]) {}
    #endif
}
