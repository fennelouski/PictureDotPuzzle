import AVFoundation
import CoreVideo
import Foundation

/// Records frames as a short silent H.264 clip (.mp4) in the temporary directory.
public final class MovieRecorder: @unchecked Sendable {

    /// Why recording could not start or finish.
    public enum RecorderError: Error, LocalizedError, Sendable {
        case alreadyRecording, notRecording, invalidSize, noFrames

        public var errorDescription: String? {
            switch self {
            case .alreadyRecording: return String(localized: "A recording is already running")
            case .notRecording: return String(localized: "There is no recording to finish")
            case .invalidSize: return String(localized: "This video size is not supported")
            case .noFrames: return String(localized: "Nothing was recorded")
            }
        }
    }

    /// Longest clip in seconds. Frames after this are ignored.
    public static let maxDuration: Double = 30

    // All guarded by `lock`: frames arrive on the camera queue, start and finish from the UI.
    private let lock = NSLock()
    private var writer: AVAssetWriter?
    private var input: AVAssetWriterInput?
    private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
    private var firstTime: CMTime?
    private var lastTime = CMTime.invalid
    private var frameDuration = CMTime.invalid

    /// Rotation stored in the file. Tests use it to make sideways clips.
    var transform = CGAffineTransform.identity

    public init() {}

    deinit {
        guard let writer else { return }
        writer.cancelWriting()
        try? FileManager.default.removeItem(at: writer.outputURL)
    }

    /// True from `start` until `finish`, also once the 30 s cap is reached.
    public var isRecording: Bool { lock.withLock { writer != nil } }

    /// Seconds recorded so far. Stops growing at `maxDuration`.
    public var recordedSeconds: Double {
        lock.withLock {
            guard let firstTime, lastTime.isNumeric else { return 0 }
            return (lastTime - firstTime).seconds
        }
    }

    /// Starts a clip. `size` is in pixels (16 to 4096 per side, rounded down to even numbers)
    /// and frames of another size are scaled to it. `fps` is the expected frame rate.
    public func start(size: CGSize, fps: Int = 30) throws {
        try lock.withLock {
            guard writer == nil else { throw RecorderError.alreadyRecording }
            guard size.width.isFinite, size.height.isFinite,
                  (16...4096).contains(size.width), (16...4096).contains(size.height) else { throw RecorderError.invalidSize }
            let fps = min(max(fps, 1), 120)
            let settings: [String: Any] = [
                AVVideoCodecKey: AVVideoCodecType.h264,
                AVVideoWidthKey: Int(size.width) & ~1,
                AVVideoHeightKey: Int(size.height) & ~1,
                AVVideoCompressionPropertiesKey: [
                    AVVideoExpectedSourceFrameRateKey: fps,
                    AVVideoMaxKeyFrameIntervalKey: fps,
                ],
            ]
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("circles-\(UUID().uuidString).mp4")
            let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
            writer.shouldOptimizeForNetworkUse = true
            // Checked first because a bad setting raises an exception in the input's init.
            guard writer.canApply(outputSettings: settings, forMediaType: .video) else { throw RecorderError.invalidSize }
            let input = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
            input.expectsMediaDataInRealTime = true
            input.transform = transform
            let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
            guard writer.canAdd(input) else { throw RecorderError.invalidSize }
            writer.add(input)
            guard writer.startWriting() else { throw writer.error ?? RecorderError.invalidSize }

            self.writer = writer
            self.input = input
            self.adaptor = adaptor
            firstTime = nil
            lastTime = .invalid
            frameDuration = CMTime(value: 1, timescale: CMTimeScale(fps))
        }
    }

    /// Adds a frame. `time` comes from any clock that only moves forward, such as
    /// `CMClockGetTime(CMClockGetHostTimeClock())`. Returns false when the frame was dropped:
    /// not recording, the encoder is busy, time went backwards, or the cap was reached.
    @discardableResult
    public func append(_ pixelBuffer: CVPixelBuffer, at time: CMTime) -> Bool {
        lock.withLock {
            guard let writer, let input, let adaptor, writer.status == .writing,
                  time.isNumeric, input.isReadyForMoreMediaData else { return false }
            if let firstTime {
                guard time > lastTime, (time - firstTime).seconds <= Self.maxDuration else { return false }
            } else {
                writer.startSession(atSourceTime: time)
                firstTime = time
            }
            guard adaptor.append(pixelBuffer, withPresentationTime: time) else { return false }
            lastTime = time
            return true
        }
    }

    /// Ends the clip and returns its file. The caller deletes the file when done with it.
    public func finish() async throws -> URL {
        let (writer, input, end): (AVAssetWriter, AVAssetWriterInput, CMTime?) = try lock.withLock {
            guard let writer, let input else { throw RecorderError.notRecording }
            // The last frame stays on screen for one frame's time.
            let end = lastTime.isNumeric ? lastTime + frameDuration : nil
            self.writer = nil
            self.input = nil
            adaptor = nil
            firstTime = nil
            lastTime = .invalid
            return (writer, input, end)
        }
        if let end, writer.status == .writing {
            input.markAsFinished()
            writer.endSession(atSourceTime: end)
            await writer.finishWriting()
        } else {
            writer.cancelWriting()
        }
        guard writer.status == .completed else {
            try? FileManager.default.removeItem(at: writer.outputURL)
            throw writer.error ?? RecorderError.noFrames
        }
        return writer.outputURL
    }
}
