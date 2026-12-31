import AVFoundation
import CirclesCore
import CirclesRender
import CirclesSound
import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum Exporter {
    /// Writes an mp4, gif or png into a fresh folder in the temporary directory and returns its URL.
    /// Cancelling the task stops the export, removes the partial file and throws `CancellationError`.
    public static func export(_ request: ExportRequest, progress: (@Sendable (Double) -> Void)? = nil) async throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("Circles-Export-\(UUID().uuidString)", isDirectory: true)
        return try await export(request, folder: folder, progress: progress)
    }

    /// The finished look as one frame at the preset size.
    public static func poster(_ request: ExportRequest) throws -> CGImage {
        guard let image = try FrameProducer(request).poster() else { throw ExportError.rendererUnavailable }
        return image
    }

    public static func timeline(for request: ExportRequest) -> ExportTimeline { ExportTimeline(request) }

    // MARK: Planning

    static func framesPerSecond(for preset: ExportPreset) -> Int {
        // A GIF delay below 0.02 s is treated as slow motion by most viewers.
        min(max(preset.framesPerSecond, 1), preset.kind == .gif ? 50 : 60)
    }

    /// The splits a segment plays, in order and untimed: its recorded ones where they fit the grid,
    /// then an automatic plan for whatever is left so the picture always finishes.
    static func plan(for segment: ExportSegment, order: RevealOrder, seed: UInt64 = 1) -> [SplitEvent] {
        var tree = QuadTree(grid: segment.grid)
        var events: [SplitEvent] = []
        for event in segment.events {
            if tree.apply(event, time: 0) { events.append(event) }
        }
        if events.count * 10 < segment.events.count {
            // Recorded on some other grid. A handful of stray hits is not the player's reveal.
            tree = QuadTree(grid: segment.grid)
            events = []
        }
        if !tree.isComplete { events += RevealPlanner.plan(from: tree, order: order, seed: seed) }
        return events
    }

    /// Pops for the splits (thinned to about 40 a second, quieter where they crowd), a chime when
    /// each picture finishes and a whoosh at each morph.
    static func sounds(plans: [[SplitEvent]], timeline: ExportTimeline) -> [TimedSound] {
        var sounds: [TimedSound] = []
        for (index, events) in plans.enumerated() {
            var start = 0
            while start < events.count {
                let slot = (events[start].time / 0.025).rounded(.down)
                var end = start + 1
                while end < events.count, (events[end].time / 0.025).rounded(.down) == slot { end += 1 }
                let gain = max(0.3, 1 - 0.1 * log2(Float(end - start)))
                sounds.append(TimedSound(time: Double(events[start].time),
                                         event: .pop(level: max(0, Int(events[start].level))), gain: gain))
                start = end
            }
            let timing = timeline.segments[index]
            sounds.append(TimedSound(time: timing.revealEnd, event: .complete))
            if index + 1 < plans.count { sounds.append(TimedSound(time: timing.holdEnd, event: .whoosh)) }
        }
        return sounds
    }

    static func fileName(for preset: ExportPreset, date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        // A translated title may change between launches. Keep export paths predictable.
        let slug = preset.id.filter { $0.isLetter || $0.isNumber || $0 == "-" }
        let ext = switch preset.kind { case .video: "mp4"; case .gif: "gif"; case .still: "png" }
        return "Circles-\(formatter.string(from: date))-\(slug.isEmpty ? "export" : slug).\(ext)"
    }

    // MARK: Writing

    static func export(_ request: ExportRequest, folder: URL, progress: (@Sendable (Double) -> Void)?) async throws -> URL {
        guard !request.segments.isEmpty else { throw ExportError.noSegments }
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent(fileName(for: request.preset))
        do {
            switch request.preset.kind {
            case .video: try await writeVideo(request, to: url, progress: progress)
            case .gif: try writeGIF(request, to: url, progress: progress)
            case .still: try writeImages(to: url, type: .png, count: 1, properties: nil) { _ in (try poster(request), nil) }
            }
            try Task.checkCancellation()
            progress?(1)
            return url
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    /// Feeds frames to an image destination one at a time. `next` returns nil when cancelled.
    private static func writeImages(to url: URL, type: UTType, count: Int, properties: CFDictionary?,
                                    next: (Int) throws -> (CGImage, CFDictionary?)) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, count, nil) else {
            throw ExportError.cannotWrite(String(localized: "The image file could not be created."))
        }
        if let properties { CGImageDestinationSetProperties(destination, properties) }
        for index in 0..<count {
            let (image, frameProperties) = try next(index)
            CGImageDestinationAddImage(destination, image, frameProperties)
        }
        guard CGImageDestinationFinalize(destination) else { throw ExportError.cannotWrite(String(localized: "The image could not be saved.")) }
    }

    private static func writeGIF(_ request: ExportRequest, to url: URL, progress: (@Sendable (Double) -> Void)?) throws {
        let producer = try FrameProducer(request)
        let count = producer.timeline.frameCount
        let delay = max(0.02, 1 / Double(producer.fps))
        let gif = kCGImagePropertyGIFDictionary as String
        let file = [gif: [kCGImagePropertyGIFLoopCount as String: 0]] as CFDictionary
        let frame = [gif: [kCGImagePropertyGIFDelayTime as String: delay,
                           kCGImagePropertyGIFUnclampedDelayTime as String: delay]] as CFDictionary
        var reported = -1
        // ponytail: ImageIO keeps added frames until it finalizes, so memory grows with length
        // (about 1 MB per 480 x 480 frame). Stream through a hand-written encoder if long GIFs matter.
        try writeImages(to: url, type: .gif, count: count, properties: file) { index in
            try Task.checkCancellation()
            guard let image = producer.image(frame: index) else { throw ExportError.rendererUnavailable }
            report(progress, index + 1, of: count, last: &reported)
            return (image, frame)
        }
    }

    private static func report(_ progress: (@Sendable (Double) -> Void)?, _ done: Int, of count: Int, last: inout Int) {
        let percent = done * 100 / max(1, count)
        guard let progress, percent != last else { return }
        last = percent
        progress(Double(done) / Double(max(1, count)))
    }

    private static func writeVideo(_ request: ExportRequest, to url: URL, progress: (@Sendable (Double) -> Void)?) async throws {
        let producer = try FrameProducer(request)
        let width = request.preset.pixelWidth, height = request.preset.pixelHeight
        let fps = producer.fps, count = producer.timeline.frameCount

        let writer = try AVAssetWriter(outputURL: url, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true

        // About 10 Mbps for 1080 x 1920, which survives a second encode by the social apps.
        let bitRate = Int(min(16e6, max(4e6, 10e6 * Double(width * height) / (1080 * 1920))))
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: bitRate,
            AVVideoMaxKeyFrameIntervalKey: fps * 2,
            AVVideoMaxKeyFrameIntervalDurationKey: 2.0,
            AVVideoExpectedSourceFrameRateKey: fps,
        ]
        if request.codec == .h264 { compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel }
        let settings: [String: Any] = [
            AVVideoCodecKey: request.codec == .hevc ? AVVideoCodecType.hevc : AVVideoCodecType.h264,
            AVVideoWidthKey: width,
            AVVideoHeightKey: height,
            AVVideoPixelAspectRatioKey: [AVVideoPixelAspectRatioHorizontalSpacingKey: 1,
                                         AVVideoPixelAspectRatioVerticalSpacingKey: 1],
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                                        AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                                        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
            AVVideoCompressionPropertiesKey: compression,
        ]
        guard writer.canApply(outputSettings: settings, forMediaType: .video) else {
            throw ExportError.cannotWrite(String(localized: "This size or format is not supported here."))
        }
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: settings)
        video.expectsMediaDataInRealTime = false
        video.mediaTimeScale = CMTimeScale(fps * 100)
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: width,
            kCVPixelBufferHeightKey as String: height,
        ])
        writer.add(video)

        // Sound: mixed up front, then appended a little ahead of the picture so the file interleaves.
        var samples: [Float] = []
        var audio: AVAssetWriterInput?
        var audioFormat: CMAudioFormatDescription?
        var audioCursor = 0
        if request.includeSound {
            samples = SoundMixer.mix(sounds(plans: producer.plans, timeline: producer.timeline),
                                     duration: producer.timeline.duration, sampleRate: 44100)
            var description = AudioStreamBasicDescription(
                mSampleRate: 44100, mFormatID: kAudioFormatLinearPCM,
                mFormatFlags: kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
                mBytesPerPacket: 4, mFramesPerPacket: 1, mBytesPerFrame: 4, mChannelsPerFrame: 2, mBitsPerChannel: 16, mReserved: 0)
            CMAudioFormatDescriptionCreate(allocator: kCFAllocatorDefault, asbd: &description, layoutSize: 0, layout: nil,
                                           magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &audioFormat)
            let audioSettings: [String: Any] = [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 44100,
                                                AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 128_000]
            if !samples.isEmpty, audioFormat != nil, writer.canApply(outputSettings: audioSettings, forMediaType: .audio) {
                let input = AVAssetWriterInput(mediaType: .audio, outputSettings: audioSettings)
                input.expectsMediaDataInRealTime = false
                writer.add(input)
                audio = input
            }
        }
        var audioFinished = false
        func feedAudio(upTo seconds: Double) throws {
            guard let audio, let audioFormat, !audioFinished else { return }
            let limit = seconds.isFinite ? min(samples.count, Int(seconds * 44100)) : samples.count
            while audioCursor < limit, audio.isReadyForMoreMediaData {
                let end = min(samples.count, audioCursor + 4096)
                guard let buffer = audioBuffer(samples[audioCursor..<end], startFrame: audioCursor, format: audioFormat),
                      audio.append(buffer) else {
                    throw ExportError.cannotWrite(writer.error?.localizedDescription ?? String(localized: "The sound could not be added."))
                }
                audioCursor = end
            }
            // The writer interleaves tracks: once the sound is all in, say so, or it holds back the
            // last video frames forever waiting for sound that will never come.
            if audioCursor >= samples.count {
                audio.markAsFinished()
                audioFinished = true
            }
        }

        guard writer.startWriting() else {
            throw ExportError.cannotWrite(writer.error?.localizedDescription ?? String(localized: "The video could not be started."))
        }
        writer.startSession(atSourceTime: .zero)
        do {
            guard let pool = adaptor.pixelBufferPool else { throw ExportError.cannotWrite(String(localized: "No frame memory.")) }
            var reported = -1
            for frame in 0..<count {
                let seconds = Double(frame) / Double(fps)
                while !video.isReadyForMoreMediaData {
                    try Task.checkCancellation()
                    guard writer.status == .writing else {
                        throw ExportError.cannotWrite(writer.error?.localizedDescription ?? String(localized: "The video stopped."))
                    }
                    // Video is waiting on the other track: give the writer all the sound it will take.
                    try feedAudio(upTo: .infinity)
                    try await Task.sleep(nanoseconds: 2_000_000)
                }
                try Task.checkCancellation()
                var buffer: CVPixelBuffer?
                CVPixelBufferPoolCreatePixelBuffer(nil, pool, &buffer)
                guard let buffer, producer.render(frame: frame, into: buffer),
                      adaptor.append(buffer, withPresentationTime: CMTime(value: CMTimeValue(frame), timescale: CMTimeScale(fps))) else {
                    throw ExportError.cannotWrite(writer.error?.localizedDescription ?? String(localized: "A frame could not be added."))
                }
                try feedAudio(upTo: seconds + 0.5)
                report(progress, frame + 1, of: count, last: &reported)
            }
            video.markAsFinished()
            while audio != nil, !audioFinished {
                try Task.checkCancellation()
                guard writer.status == .writing else {
                    throw ExportError.cannotWrite(writer.error?.localizedDescription ?? String(localized: "The video stopped."))
                }
                try feedAudio(upTo: .infinity)
                if !audioFinished { try await Task.sleep(nanoseconds: 2_000_000) }
            }
            // The last frame lasts exactly one frame.
            writer.endSession(atSourceTime: CMTime(value: CMTimeValue(count), timescale: CMTimeScale(fps)))
        } catch {
            writer.cancelWriting()
            throw error
        }
        await writer.finishWriting()
        guard writer.status == .completed else {
            throw ExportError.cannotWrite(writer.error?.localizedDescription ?? String(localized: "The video could not be finished."))
        }
    }

    /// Mono float samples as a 16-bit stereo sample buffer starting at `startFrame`.
    private static func audioBuffer(_ mono: ArraySlice<Float>, startFrame: Int, format: CMAudioFormatDescription) -> CMSampleBuffer? {
        var pcm: [Int16] = []
        pcm.reserveCapacity(mono.count * 2)
        for sample in mono {
            let value = Int16(max(-1, min(1, sample)) * 32767)
            pcm.append(value)
            pcm.append(value)
        }
        let byteCount = pcm.count * MemoryLayout<Int16>.size
        var block: CMBlockBuffer?
        guard CMBlockBufferCreateWithMemoryBlock(allocator: kCFAllocatorDefault, memoryBlock: nil, blockLength: byteCount,
                                                 blockAllocator: kCFAllocatorDefault, customBlockSource: nil, offsetToData: 0,
                                                 dataLength: byteCount, flags: kCMBlockBufferAssureMemoryNowFlag,
                                                 blockBufferOut: &block) == noErr, let block,
              pcm.withUnsafeBytes({ CMBlockBufferReplaceDataBytes(with: $0.baseAddress!, blockBuffer: block,
                                                                  offsetIntoDestination: 0, dataLength: byteCount) }) == noErr
        else { return nil }
        var buffer: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: kCFAllocatorDefault, dataBuffer: block, formatDescription: format, sampleCount: mono.count,
            presentationTimeStamp: CMTime(value: CMTimeValue(startFrame), timescale: 44100), packetDescriptions: nil,
            sampleBufferOut: &buffer)
        return buffer
    }
}
