import Accelerate
import Foundation

/// A sound effect the app can play live or lay under an exported video.
public enum SoundEvent: Sendable, Hashable, Codable {
    /// One dot split. `level` is the quadtree depth, 0 to 10. Deeper is higher and quieter.
    case pop(level: Int)
    /// Many dots split at once. More dots give a longer flurry, up to 8 voices.
    case burst(count: Int)
    /// A photo is fully revealed. A short rising arpeggio.
    case complete
    /// Photo to photo transition.
    case whoosh
    /// UI selection.
    case tick
    /// Wrong guess.
    case wrong
    /// Right guess.
    case right

    /// The event with its values clamped to the range the synth uses, so caches stay small.
    var canonical: SoundEvent {
        switch self {
        case .pop(let level): return .pop(level: min(max(level, 0), 10))
        case .burst(let count): return .burst(count: min(max(count, 1), 8))
        default: return self
        }
    }
}

/// Renders sound events to mono samples. Pure and deterministic, no audio hardware.
public enum PopSynth {
    /// Mono samples for `event`, peak at most 0.9, starting and ending at zero.
    /// Returns an empty array when `sampleRate` is outside 8,000 to 192,000 Hz.
    public static func samples(for event: SoundEvent, sampleRate: Double = 44100) -> [Float] {
        guard isValid(sampleRate) else { return [] }
        let sr = sampleRate
        func silence(_ seconds: Double) -> [Float] { [Float](repeating: 0, count: Int(seconds * sr)) }
        var out: [Float]
        let peak: Float

        switch event.canonical {
        case .pop(let level):
            let length = 0.12 - 0.006 * Double(level)  // 120 ms at level 0, 60 ms at level 10
            out = silence(length)
            addNote(&out, freq: pitch(level), length: length, glide: 0.5, noise: 0.15, sampleRate: sr)
            peak = 0.8 * pow(0.89, Float(level))
        case .burst(let count):
            out = silence(0.09 + 0.014 * Double(count - 1))
            for voice in 0..<count {
                addNote(&out, at: 0.014 * Double(voice), freq: pitch(3 + voice), length: 0.09, glide: 0.5, noise: 0.15, sampleRate: sr)
            }
            peak = 0.5 + 0.04 * Float(count)
        case .complete:
            out = silence(0.9)
            for (index, step) in [5, 7, 8, 10, 12].enumerated() {  // C5 E5 G5 C6 E6
                addNote(&out, at: 0.11 * Double(index), freq: pitch(step), length: 0.46, sampleRate: sr)
            }
            peak = 0.7
        case .whoosh:
            out = silence(0.5)
            var seed: UInt32 = 0x9E37_79B9
            var low: Float = 0, band: Float = 0
            for i in out.indices {
                let x = Double(i) / Double(out.count - 1)
                // Noise through a resonant low-pass that sweeps 300 Hz to 2.4 kHz (capped so the filter stays stable).
                let f = Float(2 * sin(.pi * min(300 * pow(8, x), sr / 8) / sr))
                low += f * band
                band += f * (white(&seed) - low - 0.4 * band)
                out[i] = low * Float(pow(sin(.pi * x), 2))
            }
            peak = 0.5
        case .tick:
            out = silence(0.03)
            addNote(&out, freq: pitch(9), length: 0.03, glide: 0.3, sampleRate: sr)
            peak = 0.35
        case .wrong:
            out = silence(0.32)
            let buzz: [Float] = [1, 0, 0.3, 0, 0.1]
            addNote(&out, freq: 311.13, length: 0.16, harmonics: buzz, sampleRate: sr)  // E flat 4
            addNote(&out, at: 0.14, freq: 220, length: 0.18, harmonics: buzz, sampleRate: sr)  // down a tritone
            peak = 0.6
        case .right:
            out = silence(0.36)
            addNote(&out, freq: pitch(7), length: 0.2, sampleRate: sr)  // E5
            addNote(&out, at: 0.1, freq: pitch(10), length: 0.26, sampleRate: sr)  // C6
            peak = 0.7
        }

        let loudest = vDSP.maximumMagnitude(out)
        return loudest > 0 ? vDSP.multiply(peak / loudest, out) : out
    }

    /// Whether the synth, mixer and writers accept this sample rate.
    static func isValid(_ sampleRate: Double) -> Bool {
        sampleRate >= 8000 && sampleRate <= 192_000
    }

    /// Frequency of step `step` on a C major pentatonic scale that starts at C4.
    static func pitch(_ step: Int) -> Double {
        261.63 * pow(2, Double(step / 5) + [0, 2, 4, 7, 9][step % 5] / 12)
    }

    /// Next value of a seeded noise source, in -1 to 1.
    private static func white(_ seed: inout UInt32) -> Float {
        seed = seed &* 1_664_525 &+ 1_013_904_223
        return Float(Int32(bitPattern: seed)) / 2_147_483_648
    }

    /// Adds one decaying note to `out`, starting `start` seconds in.
    /// - Parameters:
    ///   - harmonics: gain of the fundamental, then the 2nd, 3rd... partial.
    ///   - glide: extra pitch at the onset (0.5 starts 50% sharp) that settles within about 30 ms.
    ///   - noise: gain of a soft noise transient at the onset.
    private static func addNote(
        _ out: inout [Float], at start: Double = 0, freq: Double, length: Double,
        harmonics: [Float] = [1, 0.25], glide: Double = 0, noise: Float = 0, sampleRate sr: Double
    ) {
        let first = Int(start * sr)
        let count = min(Int(length * sr), out.count - first)
        guard count > 1 else { return }
        var phase = 0.0
        var seed = UInt32(truncatingIfNeeded: first &* 31 &+ Int(freq))
        var smoothed: Float = 0
        for i in 0..<count {
            let t = Double(i) / sr
            let x = Double(i) / Double(count - 1)
            // 1 ms attack, exponential decay, and a linear taper so the last sample is exactly zero.
            let envelope = Float(min(1, t / 0.001) * exp(-5 * x) * (1 - x))
            var sample: Float = 0
            for (index, gain) in harmonics.enumerated() where gain != 0 {
                sample += gain * Float(sin(phase * Double(index + 1)))
            }
            if noise > 0 {
                smoothed += 0.35 * (white(&seed) - smoothed)
                sample += noise * smoothed * Float(exp(-t / 0.004))
            }
            out[first + i] += envelope * sample
            phase += 2 * .pi * freq * (1 + glide * exp(-t / 0.012)) / sr
        }
    }
}
