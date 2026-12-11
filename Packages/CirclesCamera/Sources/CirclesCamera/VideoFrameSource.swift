import AVFoundation
import CoreGraphics
import CoreImage
import CoreVideo
import Foundation

/// Plays a video file as a stream of frames that a render loop pulls.
public final class VideoFrameSource: @unchecked Sendable {

    private struct Info {
        var size: CGSize
        var duration: Double
        var transform: CGAffineTransform
    }

    private let player = AVQueuePlayer()
    private let looper: AVPlayerLooper?
    private let lock = NSLock()
    private var info: Info? // guarded by `lock`

    // Touched only by the thread that pulls frames.
    private var pool: CVPixelBufferPool?
    private var poolSize = CGSize.zero
    private lazy var context = CIContext(options: [.workingColorSpace: NSNull(), .cacheIntermediates: false])

    /// Opens the video at `url`. Nothing plays until `start()`.
    public init(url: URL, loops: Bool = true) {
        let asset = AVURLAsset(url: url)
        let item = AVPlayerItem(asset: asset)
        player.isMuted = true
        if loops {
            looper = AVPlayerLooper(player: player, templateItem: item)
        } else {
            looper = nil
            player.insert(item, after: nil)
            player.actionAtItemEnd = .pause // keeps the item, so `stop()` then `start()` plays it again
        }
        attachOutputs()

        let loaded = DispatchSemaphore(value: 0)
        Task.detached { [weak self] in
            let info = await Self.loadInfo(asset)
            if let self { self.lock.withLock { self.info = info } }
            loaded.signal()
        }
        // ponytail: blocks the caller while the file header is read so `naturalSize` and
        // `duration` are right as soon as init returns. Milliseconds for a local file, capped
        // at 1 s for slow media, which then fills in later. Make init async if that ever hurts.
        _ = loaded.wait(timeout: .now() + 1)
    }

    deinit {
        looper?.disableLooping()
        player.pause()
    }

    /// Display size of the video, with its rotation applied. Zero if the file has no readable video.
    public var naturalSize: CGSize { lock.withLock { info?.size ?? .zero } }

    /// Length in seconds. Zero if the file has no readable video.
    public var duration: Double { lock.withLock { info?.duration ?? 0 } }

    /// Whether sound is off. Defaults to true.
    public var isMuted: Bool {
        get { player.isMuted }
        set { player.isMuted = newValue }
    }

    /// Starts or resumes playback. A clip that does not loop stays at its end: call `stop()`
    /// first to play it again.
    public func start() {
        attachOutputs()
        player.play()
    }

    /// Pauses and keeps the position.
    public func pause() { player.pause() }

    /// Pauses and rewinds to the beginning.
    public func stop() {
        player.pause()
        player.seek(to: .zero)
    }

    /// Returns the frame due at `hostTime` (a `CACurrentMediaTime()` value, or a display link's
    /// target timestamp), or nil when there is no new frame. 32BGRA, Metal compatible, upright,
    /// SDR (BT.709) also for HDR video. Call from one thread.
    public func copyPixelBuffer(forHostTime hostTime: CFTimeInterval) -> CVPixelBuffer? {
        attachOutputs()
        guard let transform = lock.withLock({ info?.transform }),
              let output = player.currentItem?.outputs.first as? AVPlayerItemVideoOutput else { return nil }
        let time = output.itemTime(forHostTime: hostTime)
        guard output.hasNewPixelBuffer(forItemTime: time),
              let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) else { return nil }
        return transform.isIdentity ? buffer : upright(buffer, transform)
    }

    /// One still from the video, upright, at most `maxPixel` on its longer side. Nil if the
    /// file cannot be read. Snaps to the nearest key frame.
    public static func posterFrame(url: URL, at seconds: Double = 0, maxPixel: Int = 2048) async -> CGImage? {
        let generator = imageGenerator(AVURLAsset(url: url), maxPixel: maxPixel)
        let time = CMTime(seconds: seconds.isFinite ? max(0, seconds) : 0, preferredTimescale: 600)
        return try? await generator.image(at: time).image
    }

    /// Up to `count` evenly spaced stills in playback order, upright, at most `maxPixel` on the
    /// longer side. `count` is capped at 60. Empty if the file cannot be read.
    public static func frames(url: URL, count: Int, maxPixel: Int) async -> [CGImage] {
        let asset = AVURLAsset(url: url)
        let count = min(count, 60)
        guard count > 0, let duration = try? await asset.load(.duration), duration.isNumeric, duration.seconds > 0 else { return [] }
        let generator = imageGenerator(asset, maxPixel: maxPixel)
        // Each still may land anywhere in its own slot, so a nearby key frame is used when
        // there is one and no two stills are the same frame.
        let step = duration.seconds / Double(count)
        let tolerance = CMTime(seconds: step / 2, preferredTimescale: 600)
        generator.requestedTimeToleranceBefore = tolerance
        generator.requestedTimeToleranceAfter = tolerance
        var images: [CGImage] = []
        for index in 0..<count {
            let time = CMTime(seconds: (Double(index) + 0.5) * step, preferredTimescale: 600)
            if let image = try? await generator.image(at: time).image { images.append(image) }
        }
        return images
    }

    // MARK: Internals

    private static func imageGenerator(_ asset: AVAsset, maxPixel: Int) -> AVAssetImageGenerator {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        let side = min(max(maxPixel, 16), 4096)
        generator.maximumSize = CGSize(width: side, height: side)
        return generator
    }

    private static func loadInfo(_ asset: AVAsset) async -> Info? {
        guard let track = try? await asset.loadTracks(withMediaType: .video).first,
              let (size, transform) = try? await track.load(.naturalSize, .preferredTransform),
              let duration = try? await asset.load(.duration) else { return nil }
        return Info(size: orientedSize(size, transform), duration: duration.isNumeric ? duration.seconds : 0, transform: transform)
    }

    /// The size a frame of `size` has on screen once the track transform is applied.
    static func orientedSize(_ size: CGSize, _ transform: CGAffineTransform) -> CGSize {
        let box = CGRect(origin: .zero, size: size).applying(transform)
        return CGSize(width: box.width.rounded(), height: box.height.rounded())
    }

    /// Applies a track transform to an image, leaving it at the origin. Track transforms use a
    /// top-left origin and Core Image a bottom-left one, hence the flips around it.
    static func upright(_ image: CIImage, by transform: CGAffineTransform) -> CIImage {
        let flip = CGAffineTransform(scaleX: 1, y: -1)
        let turned = image.transformed(by: flip.concatenating(transform).concatenating(flip))
        return turned.transformed(by: CGAffineTransform(translationX: -turned.extent.minX, y: -turned.extent.minY))
    }

    /// Looping plays several copies of the item, and each copy needs its own output before
    /// its turn comes. Cheap enough to call for every frame.
    private func attachOutputs() {
        lock.withLock {
            for item in player.items() where item.outputs.isEmpty {
                item.add(AVPlayerItemVideoOutput(outputSettings: [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                    kCVPixelBufferMetalCompatibilityKey as String: true,
                    // HDR and wide color video comes out as plain SDR instead of washed out.
                    AVVideoColorPropertiesKey: [
                        AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                        AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                        AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
                    ],
                ]))
            }
        }
    }

    /// Renders `buffer` through the track transform into a pooled buffer.
    private func upright(_ buffer: CVPixelBuffer, _ transform: CGAffineTransform) -> CVPixelBuffer? {
        let image = Self.upright(CIImage(cvPixelBuffer: buffer), by: transform)
        let size = CGSize(width: image.extent.width.rounded(), height: image.extent.height.rounded())
        // A broken or hostile transform must not ask for a giant buffer. Pass the frame through as stored.
        guard (1...8192).contains(size.width), (1...8192).contains(size.height) else { return buffer }
        if pool == nil || poolSize != size {
            let attributes: [CFString: Any] = [
                kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey: Int(size.width),
                kCVPixelBufferHeightKey: Int(size.height),
                kCVPixelBufferMetalCompatibilityKey: true,
                kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary,
            ]
            pool = nil
            CVPixelBufferPoolCreate(nil, nil, attributes as CFDictionary, &pool)
            poolSize = size
        }
        var upright: CVPixelBuffer?
        guard let pool, CVPixelBufferPoolCreatePixelBuffer(nil, pool, &upright) == kCVReturnSuccess, let upright else { return nil }
        context.render(image, to: upright, bounds: CGRect(origin: .zero, size: size), colorSpace: nil)
        CVBufferPropagateAttachments(buffer, upright) // keeps the color tags
        return upright
    }
}
