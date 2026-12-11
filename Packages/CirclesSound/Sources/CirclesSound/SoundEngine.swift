import AVFoundation

/// Plays synthesized sound effects with low latency. Every call is cheap, never throws and is
/// safe from any thread. Audio work happens on a private serial queue.
public final class SoundEngine: @unchecked Sendable {
    /// The app-wide engine.
    public static let shared = SoundEngine()

    /// Turns all sounds on or off. Turning sounds off releases the audio hardware.
    public var isEnabled: Bool {
        get { lock.withLock { enabled } }
        set {
            lock.withLock { enabled = newValue }
            if !newValue { stop() }
        }
    }

    /// Master volume, 0 to 1.
    public var volume: Float {
        get { lock.withLock { level } }
        set {
            let clamped: Float = newValue >= 0 ? min(newValue, 1) : 0  // NaN becomes 0
            lock.withLock { level = clamped }
            queue.async { self.engine?.mainMixerNode.outputVolume = clamped }
        }
    }

    /// Renders the common sounds and starts the audio engine ahead of the first `play`.
    /// Does nothing while sounds are off.
    public func prepare() {
        guard isEnabled else { return }
        queue.async {
            let common: [SoundEvent] = (0...10).map { .pop(level: $0) } + [.tick, .complete, .whoosh, .wrong, .right]
            for event in common { _ = self.buffer(for: event) }
            _ = self.ensureRunning()
        }
    }

    /// Plays `event` as soon as possible. Pops and bursts beyond about 30 per second are dropped.
    public func play(_ event: SoundEvent) {
        let now = DispatchTime.now().uptimeNanoseconds
        guard admit(event, now: now) else { return }
        queue.async { self.playOnQueue(event, requested: now) }
    }

    /// Stops playback and releases the audio hardware. The next `play` or `prepare` starts it again.
    public func stop() {
        queue.async {
            self.resumeAfterInterruption = false  // an interruption ending must not undo a stop
            self.teardown()
        }
    }

    // MARK: - Gate (any thread)

    private static let sampleRate = 44100.0
    private static let voiceCount = 8
    private static let popGap: UInt64 = 1_000_000_000 / 30
    /// A sound that waited this long (engine start, backlog) is dropped. Late feedback is worse than none.
    private static let staleAfter: UInt64 = 150_000_000
    private static let retryDelay: UInt64 = 2_000_000_000

    private let lock = NSLock()
    private var enabled = true
    private var level: Float = 1
    private var nextPop: UInt64 = 0

    /// Whether `event` should play at `now` (uptime nanoseconds): sounds on, audible, and under the pop rate limit.
    func admit(_ event: SoundEvent, now: UInt64) -> Bool {
        lock.withLock {
            guard enabled, level > 0 else { return false }
            switch event {
            case .pop, .burst:
                guard now >= nextPop else { return false }
                nextPop = now + Self.popGap
                return true
            default:
                return true
            }
        }
    }

    // MARK: - Engine (private queue only)

    private let queue = DispatchQueue(label: "CirclesSound.engine", qos: .userInitiated)
    private var engine: AVAudioEngine?
    private var players: [AVAudioPlayerNode] = []
    private var busyUntil: [UInt64] = []
    private var nextVoice = 0
    private var retryAfter: UInt64 = 0
    private var resumeAfterInterruption = false
    private var buffers: [SoundEvent: AVAudioPCMBuffer] = [:]
    private var observers: [NSObjectProtocol] = []

    init() {
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: nil) { [weak self] note in
            guard let self, let sender = note.object as? AVAudioEngine else { return }
            // Hop off the notifying thread: tearing an engine down inside its own notification can deadlock.
            // The block keeps `sender` alive, so a replacement engine cannot reuse its address and match.
            self.queue.async {
                if self.engine === sender { self.restart() }
            }
        })
        #if os(iOS)
        observers.append(center.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: nil) { [weak self] note in
            guard let self, let raw = note.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: raw)
            else { return }
            self.queue.async {
                switch type {
                case .began:
                    // Drop the interrupted engine now. An end notice is not guaranteed, and this way
                    // the next play rebuilds no matter what the old engine reports about itself.
                    self.resumeAfterInterruption = self.engine != nil
                    self.teardown()
                case .ended:
                    if self.resumeAfterInterruption { _ = self.ensureRunning() }
                    self.resumeAfterInterruption = false
                @unknown default:
                    break
                }
            }
        })
        #endif
    }

    deinit {
        observers.forEach(NotificationCenter.default.removeObserver)
    }

    private func playOnQueue(_ event: SoundEvent, requested: UInt64) {
        var now = DispatchTime.now().uptimeNanoseconds
        guard now < requested + Self.staleAfter, let buffer = buffer(for: event), ensureRunning() else { return }
        now = DispatchTime.now().uptimeNanoseconds  // starting the engine can take a while
        // Round-robin, but prefer a voice that has finished so pops do not cut off longer sounds.
        var voice = nextVoice
        for offset in 0..<players.count {
            let candidate = (nextVoice + offset) % players.count
            if busyUntil[candidate] <= now {
                voice = candidate
                break
            }
        }
        nextVoice = (voice + 1) % players.count
        busyUntil[voice] = now + UInt64(Double(buffer.frameLength) / Self.sampleRate * 1e9)
        players[voice].scheduleBuffer(buffer, at: nil, options: .interrupts)
    }

    private func buffer(for event: SoundEvent) -> AVAudioPCMBuffer? {
        let key = event.canonical
        if let cached = buffers[key] { return cached }
        let made = SoundMixer.pcmBuffer(PopSynth.samples(for: key, sampleRate: Self.sampleRate), sampleRate: Self.sampleRate)
        buffers[key] = made
        return made
    }

    /// Builds and starts a fresh engine unless one is already running. A stopped engine is never
    /// reused, so route changes, interruptions and media service resets all recover the same way.
    /// Never starts while sounds are off, whatever asked for it.
    func ensureRunning() -> Bool {
        guard isEnabled else { return false }
        if let engine, engine.isRunning { return true }
        let now = DispatchTime.now().uptimeNanoseconds
        guard now >= retryAfter else { return false }
        teardown()

        #if os(iOS)
        // Ambient mixes with the user's music and obeys the silent switch. Only replace the
        // system default, so a category another part of the app chose (recording) is left alone.
        let session = AVAudioSession.sharedInstance()
        if session.category == .soloAmbient { try? session.setCategory(.ambient) }
        try? session.setActive(true)
        #endif

        let engine = AVAudioEngine()
        // With no output device the mixer raises an Objective-C exception, so check first.
        let hardware = engine.outputNode.outputFormat(forBus: 0)
        guard hardware.sampleRate > 0, hardware.channelCount > 0,
              let format = AVAudioFormat(standardFormatWithSampleRate: Self.sampleRate, channels: 1)
        else {
            retryAfter = now + Self.retryDelay
            return false
        }
        let players = (0..<Self.voiceCount).map { _ in AVAudioPlayerNode() }
        for player in players {
            engine.attach(player)
            engine.connect(player, to: engine.mainMixerNode, format: format)
        }
        engine.mainMixerNode.outputVolume = volume
        do {
            try engine.start()
        } catch {
            retryAfter = now + Self.retryDelay
            return false
        }
        // Started once here and left playing: play() raises if the engine is not running.
        players.forEach { $0.play() }
        self.engine = engine
        self.players = players
        busyUntil = [UInt64](repeating: 0, count: players.count)
        nextVoice = 0
        return true
    }

    private func restart() {
        teardown()
        _ = ensureRunning()
    }

    private func teardown() {
        engine?.stop()
        engine = nil
        players = []
    }
}
