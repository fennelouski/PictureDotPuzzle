import AVFoundation
import Accelerate

/// One sound placed on a timeline.
public struct TimedSound: Sendable, Equatable, Codable {
    /// Start time in seconds from the beginning of the mix.
    public var time: Double
    /// What to play.
    public var event: SoundEvent
    /// Linear gain. 1 plays the event at its natural level.
    public var gain: Float

    /// Creates a timed sound.
    public init(time: Double, event: SoundEvent, gain: Float = 1) {
        self.time = time
        self.event = event
        self.gain = gain
    }
}

/// Offline mixdown of timed sounds, plus helpers to move samples into files and buffers.
public enum SoundMixer {
    /// Longest mix in seconds. Longer durations are cut to this.
    public static let maxDuration: Double = 600

    /// Summed peak the mix may reach before the soft limiter. Louder stretches are turned down.
    private static let headroom: Float = 1.5

    /// Mixes `sounds` into one mono buffer of `duration * sampleRate` samples, all within -1 to 1.
    /// Sounds that start before 0 or at or after `duration` are skipped. The last 10 ms fade out.
    /// Loud stretches are turned down where they happen and a soft limiter rounds off the peaks, so
    /// thousands of overlapping sounds do not clip. Quiet stretches keep each sound close to `gain` times its level.
    /// Returns an empty array for a duration or sample rate that is not usable.
    public static func mix(_ sounds: [TimedSound], duration: Double, sampleRate: Double = 44100) -> [Float] {
        guard PopSynth.isValid(sampleRate), duration > 0 else { return [] }
        let length = min(duration, maxDuration)
        let count = Int((length * sampleRate).rounded())
        guard count > 0 else { return [] }
        var out = [Float](repeating: 0, count: count)
        var rendered: [SoundEvent: [Float]] = [:]

        out.withUnsafeMutableBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return }
            for sound in sounds where sound.time >= 0 && sound.time < length && sound.gain.isFinite {
                let event = sound.event.canonical
                if rendered[event] == nil { rendered[event] = PopSynth.samples(for: event, sampleRate: sampleRate) }
                guard let source = rendered[event] else { continue }
                let start = Int(sound.time * sampleRate)
                let overlap = min(source.count, count - start)
                guard overlap > 0 else { continue }
                var gain = sound.gain
                vDSP_vsma(source, 1, &gain, base + start, 1, base + start, 1, vDSP_Length(overlap))
            }
            rideGain(base, count: count, sampleRate: sampleRate)
            var total = Int32(count)
            vvtanhf(base, base, &total)
        }

        let fade = min(count, Int(0.01 * sampleRate))
        for i in 0..<fade { out[count - 1 - i] *= Float(i) / Float(fade) }
        return out
    }

    /// Turns loud stretches down so no 10 ms block peaks above `headroom`. The gain follows the loudest
    /// block from 120 ms back (the longest pop) to 20 ms ahead and ramps between blocks, so a pop keeps
    /// its shape, nothing clicks, and one dense moment does not turn the rest of the mix down.
    private static func rideGain(_ base: UnsafeMutablePointer<Float>, count: Int, sampleRate: Double) {
        // Absurd gains can sum to infinity. Make that finite so a small gain cannot turn it into NaN.
        var low = -Float.greatestFiniteMagnitude, high = Float.greatestFiniteMagnitude
        vDSP_vclip(base, 1, &low, &high, base, 1, vDSP_Length(count))
        let block = Int(0.01 * sampleRate)
        let blocks = (count + block - 1) / block
        func size(_ index: Int) -> vDSP_Length { vDSP_Length(min(block, count - index * block)) }
        var peaks = [Float](repeating: 0, count: blocks)
        for index in 0..<blocks { vDSP_maxmgv(base + index * block, 1, &peaks[index], size(index)) }
        guard peaks.contains(where: { $0 > headroom }) else { return }
        // Gain wanted at each block edge, then averaged with the edges either side. Every edge that
        // touches a block's ramp has that block in its window, so the block ends up at or under headroom.
        let wanted = (0...blocks).map { edge in
            min(1, headroom / (peaks[max(0, edge - 12)..<min(blocks, edge + 2)].max() ?? 0))
        }
        let gains = (0...blocks).map { edge in
            (wanted[max(0, edge - 1)] + wanted[edge] + wanted[min(blocks, edge + 1)]) / 3
        }
        for index in 0..<blocks {
            var gain = gains[index], step = (gains[index + 1] - gains[index]) / Float(block)
            vDSP_vrampmul(base + index * block, 1, &gain, &step, base + index * block, 1, size(index))
        }
    }

    /// Writes mono samples as a 16-bit PCM WAV file. Samples outside -1 to 1 are clipped.
    public static func writeWAV(_ samples: [Float], sampleRate: Double, to url: URL) throws {
        guard PopSynth.isValid(sampleRate), let bytes = UInt32(exactly: samples.count * 2), bytes <= UInt32.max - 36 else {
            throw CocoaError(.fileWriteUnknown)
        }
        let pcm = vDSP.floatingPointToInteger(
            vDSP.multiply(32767, vDSP.clip(samples, to: -1...1)), integerType: Int16.self, rounding: .towardNearestInteger)
        var data = Data(capacity: 44 + Int(bytes))
        func put<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        let rate = UInt32(sampleRate)
        data.append(contentsOf: "RIFF".utf8)
        put(36 + bytes)
        data.append(contentsOf: "WAVEfmt ".utf8)
        put(UInt32(16))  // fmt chunk size
        put(UInt16(1))  // PCM
        put(UInt16(1))  // channels
        put(rate)
        put(rate * 2)  // bytes per second
        put(UInt16(2))  // bytes per frame
        put(UInt16(16))  // bits per sample
        data.append(contentsOf: "data".utf8)
        put(bytes)
        pcm.withUnsafeBytes { data.append(contentsOf: $0) }  // Apple platforms are little-endian
        try data.write(to: url, options: .atomic)
    }

    /// Copies mono samples into a float PCM buffer ready for `AVAudioPlayerNode` or an asset writer.
    /// Returns nil for empty input or a sample rate that is not usable.
    public static func pcmBuffer(_ samples: [Float], sampleRate: Double) -> AVAudioPCMBuffer? {
        guard !samples.isEmpty, PopSynth.isValid(sampleRate),
              let frames = AVAudioFrameCount(exactly: samples.count),
              let format = AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: 1),
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames),
              let channel = buffer.floatChannelData?[0]
        else { return nil }
        _ = UnsafeMutableBufferPointer(start: channel, count: samples.count).update(fromContentsOf: samples)
        buffer.frameLength = frames
        return buffer
    }
}
