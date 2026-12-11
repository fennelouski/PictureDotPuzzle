import AVFoundation
import XCTest
@testable import CirclesSound

final class CirclesSoundTests: XCTestCase {
    private let events: [SoundEvent] =
        (0...10).map { .pop(level: $0) }
        + [.pop(level: -5), .pop(level: 99), .burst(count: 0), .burst(count: 1), .burst(count: 5), .burst(count: 500)]
        + [.complete, .whoosh, .tick, .wrong, .right]

    private func peak(_ samples: [Float]) -> Float { samples.map(abs).max() ?? 0 }

    // MARK: - Synthesis

    func testEveryEventRendersCleanAudio() {
        for event in events {
            let samples = PopSynth.samples(for: event)
            XCTAssertFalse(samples.isEmpty, "\(event)")
            XCTAssertTrue(samples.allSatisfy(\.isFinite), "\(event)")
            XCTAssertLessThanOrEqual(peak(samples), 0.9, "\(event)")
            XCTAssertGreaterThan(peak(samples), 0.1, "\(event) is silent")
            XCTAssertEqual(samples.first ?? 1, 0, accuracy: 1e-3, "\(event) starts with a click")
            XCTAssertEqual(samples.last ?? 1, 0, accuracy: 1e-3, "\(event) ends with a click")
            XCTAssertEqual(samples, PopSynth.samples(for: event), "\(event) is not deterministic")
        }
    }

    func testDurations() {
        func seconds(_ event: SoundEvent) -> Double { Double(PopSynth.samples(for: event).count) / 44100 }
        for level in 0...10 {
            XCTAssertGreaterThanOrEqual(seconds(.pop(level: level)), 0.059)
            XCTAssertLessThanOrEqual(seconds(.pop(level: level)), 0.121)
        }
        XCTAssertEqual(seconds(.complete), 0.9, accuracy: 0.01)
        XCTAssertEqual(seconds(.whoosh), 0.5, accuracy: 0.01)
        XCTAssertLessThan(seconds(.tick), 0.05)
    }

    func testDeeperPopsAreHigherAndQuieter() {
        func frequency(_ samples: [Float]) -> Double {
            let crossings = zip(samples, samples.dropFirst()).filter { ($0 < 0) != ($1 < 0) }.count
            return Double(crossings) / 2 / (Double(samples.count) / 44100)
        }
        let pops = (0...10).map { PopSynth.samples(for: .pop(level: $0)) }
        for (level, (shallow, deep)) in zip(pops, pops.dropFirst()).enumerated() {
            XCTAssertLessThan(frequency(shallow), frequency(deep), "level \(level) to \(level + 1)")
            XCTAssertGreaterThan(peak(shallow), peak(deep), "level \(level) to \(level + 1)")
        }
        // Level 0 sits near C4 and level 10 near C6, two octaves up.
        XCTAssertEqual(frequency(pops[0]), 262, accuracy: 60)
        XCTAssertEqual(frequency(pops[10]) / frequency(pops[0]), 4, accuracy: 0.8)
    }

    func testOutOfRangeValuesClampAndBadSampleRatesRenderNothing() {
        XCTAssertEqual(PopSynth.samples(for: .pop(level: 99)), PopSynth.samples(for: .pop(level: 10)))
        XCTAssertEqual(PopSynth.samples(for: .pop(level: .min)), PopSynth.samples(for: .pop(level: 0)))
        XCTAssertEqual(PopSynth.samples(for: .burst(count: .max)), PopSynth.samples(for: .burst(count: 8)))
        for rate in [0, -44100, .nan, .infinity, 1e12] {
            XCTAssertTrue(PopSynth.samples(for: .complete, sampleRate: rate).isEmpty)
            XCTAssertTrue(SoundMixer.mix([TimedSound(time: 0, event: .tick)], duration: 1, sampleRate: rate).isEmpty)
            XCTAssertNil(SoundMixer.pcmBuffer([0, 0.5], sampleRate: rate))
        }
        for event in events {
            for rate in [8000.0, 48000, 192_000] {
                let samples = PopSynth.samples(for: event, sampleRate: rate)
                XCTAssertTrue(samples.allSatisfy(\.isFinite), "\(event) at \(rate)")
                XCTAssertLessThanOrEqual(peak(samples), 0.9, "\(event) at \(rate)")
            }
        }
    }

    // MARK: - Mixing

    func testMixPlacesSoundsAtTheirTime() {
        let pop = PopSynth.samples(for: .pop(level: 4))
        let mix = SoundMixer.mix([TimedSound(time: 0.5, event: .pop(level: 4), gain: 0.5)], duration: 1)
        XCTAssertEqual(mix.count, 44100)
        XCTAssertEqual(peak(Array(mix[..<22050])), 0)
        XCTAssertEqual(peak(Array(mix[(22050 + pop.count)...])), 0)
        for (offset, sample) in pop.enumerated() {
            XCTAssertEqual(mix[22050 + offset], tanh(sample * 0.5), accuracy: 1e-5)
        }
    }

    func testMixHandlesTwentyThousandEventsFast() {
        let sounds = (0..<20_000).map { TimedSound(time: Double($0) * 12 / 20_000, event: .pop(level: $0 % 11)) }
        let start = Date()
        let mix = SoundMixer.mix(sounds, duration: 12)
        let elapsed = Date().timeIntervalSince(start)
        XCTAssertLessThan(elapsed, 2)
        XCTAssertEqual(mix.count, 12 * 44100)
        XCTAssertTrue(mix.allSatisfy { $0 >= -1 && $0 <= 1 })
        XCTAssertGreaterThan(peak(mix), 0.5)
        XCTAssertEqual(mix.last, 0)
        // The dense mix rides just under the ceiling instead of being flattened against it. This is
        // 1,667 pops a second, far past the 40 a second the exporter lets through.
        let pinned = mix.filter { abs($0) > 0.85 }.count
        XCTAssertLessThan(Double(pinned) / Double(mix.count), 0.08)
    }

    func testOneDenseMomentDoesNotTurnTheRestDown() {
        // 256 dots split on the same video frame, half a second after the arpeggio has finished.
        let sounds = [TimedSound(time: 0, event: .complete)] + (0..<256).map { _ in TimedSound(time: 1.5, event: .pop(level: 4)) }
        let mix = SoundMixer.mix(sounds, duration: 2)
        XCTAssertTrue(mix.allSatisfy { $0 >= -1 && $0 <= 1 })
        XCTAssertEqual(peak(Array(mix[..<44100])), tanh(0.7), accuracy: 1e-3, "the arpeggio lost its level")
        XCTAssertEqual(peak(Array(mix[66150...])), tanh(1.5), accuracy: 0.01, "the spike is not at the ceiling")
        // The limited spike is still one decaying pop, not a block of flat-out tone.
        XCTAssertLessThan(peak(Array(mix[(66150 + 2205)...])), 0.5)
    }

    func testMixIgnoresBadInput() {
        let bad = [
            TimedSound(time: .nan, event: .tick), TimedSound(time: -1, event: .tick),
            TimedSound(time: 5, event: .tick), TimedSound(time: .infinity, event: .tick),
            TimedSound(time: 0.1, event: .tick, gain: .nan), TimedSound(time: 0.1, event: .tick, gain: .infinity),
        ]
        let mix = SoundMixer.mix(bad, duration: 1)
        XCTAssertEqual(mix.count, 44100)
        XCTAssertEqual(peak(mix), 0)
        // A sound that runs past the end is cut, not dropped, and the mix still ends at zero.
        let tail = SoundMixer.mix([TimedSound(time: 0.95, event: .complete)], duration: 1)
        XCTAssertEqual(tail.count, 44100)
        XCTAssertGreaterThan(peak(tail), 0.1)
        XCTAssertEqual(tail.last, 0)
        // Absurd gains still come out bounded.
        let huge = (0..<4).map { _ in TimedSound(time: 0.1, event: .wrong, gain: .greatestFiniteMagnitude) }
        XCTAssertTrue(SoundMixer.mix(huge, duration: 1).allSatisfy { $0 >= -1 && $0 <= 1 })
        for duration in [0, -3, .nan, 1e-9] {
            XCTAssertTrue(SoundMixer.mix(bad, duration: duration).isEmpty)
        }
        XCTAssertEqual(SoundMixer.mix([], duration: .infinity, sampleRate: 8000).count, Int(SoundMixer.maxDuration) * 8000)
    }

    // MARK: - Files and buffers

    func testWAVReadsBackWithAVAudioFile() throws {
        let samples = PopSynth.samples(for: .complete) + [2, -2]  // out of range values clip
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("CirclesSound-\(UUID().uuidString).wav")
        defer { try? FileManager.default.removeItem(at: url) }
        try SoundMixer.writeWAV(samples, sampleRate: 44100, to: url)

        let file = try AVAudioFile(forReading: url)
        XCTAssertEqual(file.length, AVAudioFramePosition(samples.count))
        XCTAssertEqual(file.fileFormat.sampleRate, 44100)
        XCTAssertEqual(file.fileFormat.channelCount, 1)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length)))
        try file.read(into: buffer)
        let channel = try XCTUnwrap(buffer.floatChannelData?[0])
        XCTAssertEqual(Int(buffer.frameLength), samples.count)
        for (index, sample) in samples.enumerated() {
            XCTAssertEqual(channel[index], min(max(sample, -1), 1), accuracy: 1.0 / 16384)
        }

        try SoundMixer.writeWAV([], sampleRate: 44100, to: url)
        XCTAssertEqual(try Data(contentsOf: url).count, 44)
        XCTAssertThrowsError(try SoundMixer.writeWAV(samples, sampleRate: .nan, to: url))
    }

    func testPCMBufferCarriesTheSamples() throws {
        let samples = PopSynth.samples(for: .tick)
        let buffer = try XCTUnwrap(SoundMixer.pcmBuffer(samples, sampleRate: 44100))
        XCTAssertEqual(Int(buffer.frameLength), samples.count)
        XCTAssertEqual(buffer.format.sampleRate, 44100)
        XCTAssertEqual(buffer.format.channelCount, 1)
        let channel = try XCTUnwrap(buffer.floatChannelData?[0])
        XCTAssertEqual(Array(UnsafeBufferPointer(start: channel, count: samples.count)), samples)
        XCTAssertNil(SoundMixer.pcmBuffer([], sampleRate: 44100))
    }

    // MARK: - Engine gate (never starts audio hardware)

    func testEngineRateLimitsPopsOnly() {
        let engine = SoundEngine()
        let second: UInt64 = 1_000_000_000
        XCTAssertTrue(engine.admit(.pop(level: 3), now: second))
        XCTAssertFalse(engine.admit(.pop(level: 4), now: second + 10_000_000))
        XCTAssertFalse(engine.admit(.burst(count: 9), now: second + 20_000_000))
        XCTAssertTrue(engine.admit(.tick, now: second + 20_000_000))
        XCTAssertTrue(engine.admit(.complete, now: second + 20_000_000))
        XCTAssertTrue(engine.admit(.pop(level: 4), now: second + 40_000_000))

        // A fast drag: 1,000 pops in one second lets about 30 through.
        let played = (0..<1000).filter { engine.admit(.pop(level: 5), now: 10 * second + UInt64($0) * 1_000_000) }.count
        XCTAssertTrue((28...31).contains(played), "\(played) pops per second")
    }

    func testEngineStaysSilentWhenOffOrMuted() {
        let engine = SoundEngine()
        engine.volume = 0
        XCTAssertFalse(engine.admit(.tick, now: 1))
        engine.volume = 7
        XCTAssertEqual(engine.volume, 1)
        engine.volume = .nan
        XCTAssertEqual(engine.volume, 0)
        engine.volume = 0.5
        XCTAssertTrue(engine.admit(.tick, now: 2))
        engine.isEnabled = false
        XCTAssertFalse(engine.admit(.tick, now: 3))
        XCTAssertFalse(engine.admit(.pop(level: 1), now: 4))
    }

    func testEngineDoesNotStartWhileOff() {
        // An interruption ending, or a play that raced the switch, must not bring the hardware back.
        let engine = SoundEngine()
        engine.isEnabled = false
        XCTAssertFalse(engine.ensureRunning())
    }
}
