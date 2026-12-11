import AVFoundation
import CoreImage
import QuartzCore
import VideoToolbox
import XCTest
@testable import CirclesCamera

final class CirclesCameraTests: XCTestCase {

    // MARK: Camera (no capture session is ever started here)

    func testRotationAngleMath() {
        // Back camera: sensor is upright with the Home indicator on the right (270).
        XCTAssertEqual(CameraSession.videoRotationAngle(interfaceRotationDegrees: 0, lens: .back), 90)
        XCTAssertEqual(CameraSession.videoRotationAngle(interfaceRotationDegrees: 90, lens: .back), 180)
        XCTAssertEqual(CameraSession.videoRotationAngle(interfaceRotationDegrees: 180, lens: .back), 270)
        XCTAssertEqual(CameraSession.videoRotationAngle(interfaceRotationDegrees: 270, lens: .back), 0)
        // Front camera: same in portrait, opposite in landscape.
        XCTAssertEqual(CameraSession.videoRotationAngle(interfaceRotationDegrees: 0, lens: .front), 90)
        XCTAssertEqual(CameraSession.videoRotationAngle(interfaceRotationDegrees: 90, lens: .front), 0)
        XCTAssertEqual(CameraSession.videoRotationAngle(interfaceRotationDegrees: 180, lens: .front), 270)
        XCTAssertEqual(CameraSession.videoRotationAngle(interfaceRotationDegrees: 270, lens: .front), 180)
        // Any input lands on a quarter turn.
        XCTAssertEqual(CameraSession.quarterTurns(-90), 3)
        XCTAssertEqual(CameraSession.quarterTurns(450), 1)
        XCTAssertEqual(CameraSession.quarterTurns(100), 1)
        XCTAssertEqual(CameraSession.quarterTurns(-180), 2)
        XCTAssertEqual(CameraSession.quarterTurns(359), 0)
        XCTAssertEqual(CameraSession.quarterTurns(.nan), 0)
        XCTAssertEqual(CameraSession.quarterTurns(.infinity), 0)
        XCTAssertEqual(CameraSession.quarterTurns(1e300), CameraSession.quarterTurns(CGFloat(1e300).remainder(dividingBy: 360)))
    }

    func testIdleSessionIsSafeAndReleasable() {
        _ = CameraSession.isCameraLikelyAvailable // discovery must not throw on this platform
        var session: CameraSession? = CameraSession()
        weak let released = session
        XCTAssertEqual(session?.state, .idle)
        XCTAssertEqual(session?.lens, .back)
        XCTAssertEqual(session?.zoomRange, 1...1)
        session?.setZoom(.nan)
        session?.setInterfaceRotation(angleDegrees: 90)
        session = nil
        // The queued work above still holds it for a moment.
        let deadline = Date().addingTimeInterval(5)
        while released != nil, Date() < deadline { usleep(10_000) }
        XCTAssertNil(released, "outputs or observers must not keep the session alive")
    }

    // MARK: Recorder and stills

    func testRecorderWritesMovieAndStillsComeOutEvenlySpaced() async throws {
        let url = try await makeMovie(frames: 30)
        defer { try? FileManager.default.removeItem(at: url) }

        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let size = try await track.load(.naturalSize)
        let duration = try await asset.load(.duration).seconds
        XCTAssertEqual(size, CGSize(width: 320, height: 240))
        XCTAssertEqual(duration, 1, accuracy: 0.1)

        let frame = await VideoFrameSource.posterFrame(url: url)
        let poster = try XCTUnwrap(frame)
        XCTAssertEqual([poster.width, poster.height], [320, 240])

        let stills = await VideoFrameSource.frames(url: url, count: 4, maxPixel: 2048)
        XCTAssertEqual(stills.count, 4)
        XCTAssertTrue(stills.allSatisfy { $0.width == 320 && $0.height == 240 })
        // Frames get brighter over time, so stills in order must too, by about a quarter of the range each.
        let levels = stills.map { gray($0, x: 0.25, y: 0.5) }
        for (earlier, later) in zip(levels, levels.dropFirst()) {
            XCTAssertGreaterThan(later, earlier + 20, "stills are not distinct or not in order: \(levels)")
        }

        let small = await VideoFrameSource.frames(url: url, count: 3, maxPixel: 160)
        XCTAssertEqual(small.map { [$0.width, $0.height] }, [[160, 120], [160, 120], [160, 120]])
    }

    func testRecorderRejectsBadInput() async throws {
        let recorder = MovieRecorder()
        XCTAssertThrowsError(try recorder.start(size: CGSize(width: CGFloat.nan, height: 240)))
        XCTAssertThrowsError(try recorder.start(size: CGSize(width: 320, height: 100_000)))
        XCTAssertThrowsError(try recorder.start(size: .zero))
        XCTAssertFalse(recorder.isRecording)
        XCTAssertFalse(recorder.append(makeBuffer(left: 0, right: 0), at: .zero), "not recording yet")
        do { _ = try await recorder.finish(); XCTFail("finish without start must throw") } catch {}

        // A clip with no frames fails cleanly and leaves the recorder reusable.
        try recorder.start(size: CGSize(width: 320, height: 240))
        XCTAssertTrue(recorder.isRecording)
        XCTAssertThrowsError(try recorder.start(size: CGSize(width: 320, height: 240)))
        do { _ = try await recorder.finish(); XCTFail("an empty clip must throw") } catch {}
        XCTAssertFalse(recorder.isRecording)
    }

    func testRecorderDropsBackwardsAndLateFramesAndScalesOddSizes() async throws {
        let recorder = MovieRecorder()
        try recorder.start(size: CGSize(width: 320, height: 240))
        let base = CMTime(value: 1000, timescale: 30)
        try await appendRetrying(recorder, makeBuffer(left: 10, right: 10), at: base)
        XCTAssertFalse(recorder.append(makeBuffer(left: 10, right: 10), at: base), "same time again")
        XCTAssertFalse(recorder.append(makeBuffer(left: 10, right: 10), at: base - CMTime(value: 1, timescale: 30)), "backwards")
        XCTAssertFalse(recorder.append(makeBuffer(left: 10, right: 10), at: .invalid))
        // A frame of another size (the camera turned) is scaled, not fatal.
        try await appendRetrying(recorder, makeBuffer(width: 240, height: 320, left: 90, right: 90), at: base + CMTime(value: 15, timescale: 30))
        XCTAssertEqual(recorder.recordedSeconds, 0.5, accuracy: 0.001)
        XCTAssertFalse(recorder.append(makeBuffer(left: 10, right: 10), at: base + CMTime(seconds: 31, preferredTimescale: 30)), "past the cap")

        let url = try await recorder.finish()
        defer { try? FileManager.default.removeItem(at: url) }
        let asset = AVURLAsset(url: url)
        let tracks = try await asset.loadTracks(withMediaType: .video)
        let track = try XCTUnwrap(tracks.first)
        let size = try await track.load(.naturalSize)
        let duration = try await asset.load(.duration).seconds
        XCTAssertEqual(size, CGSize(width: 320, height: 240))
        XCTAssertEqual(duration, 0.5 + 1.0 / 30, accuracy: 0.05)
    }

    func testStillsFromBadInputAreEmpty() async throws {
        let missing = URL(fileURLWithPath: "/nonexistent/clip.mp4")
        let junk = FileManager.default.temporaryDirectory.appendingPathComponent("junk-\(UUID().uuidString).mp4")
        try Data("not a movie".utf8).write(to: junk)
        defer { try? FileManager.default.removeItem(at: junk) }
        for url in [missing, junk] {
            let poster = await VideoFrameSource.posterFrame(url: url)
            let stills = await VideoFrameSource.frames(url: url, count: 3, maxPixel: 512)
            XCTAssertNil(poster)
            XCTAssertTrue(stills.isEmpty)
            let source = VideoFrameSource(url: url)
            XCTAssertEqual(source.naturalSize, .zero)
            XCTAssertEqual(source.duration, 0)
            source.start()
            XCTAssertNil(source.copyPixelBuffer(forHostTime: CACurrentMediaTime()))
        }
        let url = try await makeMovie(frames: 6)
        defer { try? FileManager.default.removeItem(at: url) }
        let none = await VideoFrameSource.frames(url: url, count: 0, maxPixel: 512)
        let negative = await VideoFrameSource.frames(url: url, count: -4, maxPixel: 512)
        let tiny = await VideoFrameSource.frames(url: url, count: 1, maxPixel: -5)
        XCTAssertTrue(none.isEmpty)
        XCTAssertTrue(negative.isEmpty)
        XCTAssertEqual(tiny.count, 1, "a silly maxPixel is clamped, not fatal")
    }

    // MARK: Playback

    func testFrameSourcePlaysAndLoops() async throws {
        let url = try await makeMovie(frames: 30)
        defer { try? FileManager.default.removeItem(at: url) }

        let source = VideoFrameSource(url: url, loops: true)
        XCTAssertEqual(source.naturalSize, CGSize(width: 320, height: 240), "known as soon as init returns")
        XCTAssertEqual(source.duration, 1, accuracy: 0.1)
        XCTAssertTrue(source.isMuted)
        source.start()
        let times = await pull(source, forSecondsAfterFirstFrame: 2.6) { buffer in
            XCTAssertEqual(CVPixelBufferGetWidth(buffer), 320)
            XCTAssertEqual(CVPixelBufferGetHeight(buffer), 240)
            XCTAssertEqual(CVPixelBufferGetPixelFormatType(buffer), kCVPixelFormatType_32BGRA)
            XCTAssertEqual(Double(self.gray(buffer, x: 240, y: 120)), 250, accuracy: 12, "SDR levels pass through unchanged")
        }
        XCTAssertGreaterThan(times.count, 30, "a 30 frame clip must come around again")
        XCTAssertGreaterThan(times.filter { $0 > 1.6 }.count, 10, "frames must keep coming after the first pass")
        // Seamless: no hole longer than a few frames anywhere, including at the loop point.
        let gaps = zip(times, times.dropFirst()).map { $1 - $0 }
        XCTAssertLessThan(gaps.max() ?? 9, 0.5, "longest gap between frames")

        source.pause()
        try await Task.sleep(nanoseconds: 200_000_000)
        _ = source.copyPixelBuffer(forHostTime: CACurrentMediaTime())
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertNil(source.copyPixelBuffer(forHostTime: CACurrentMediaTime()), "paused means no new frames")
    }

    func testFrameSourceStopsAtTheEndWhenNotLooping() async throws {
        let url = try await makeMovie(frames: 30)
        defer { try? FileManager.default.removeItem(at: url) }
        let source = VideoFrameSource(url: url, loops: false)
        source.start()
        let times = await pull(source, forSecondsAfterFirstFrame: 2.2) { _ in }
        XCTAssertGreaterThan(times.count, 10)
        XCTAssertTrue(times.allSatisfy { $0 < 1.5 }, "no frames after the clip ended: \(times.last ?? 0)")

        source.stop()
        source.start()
        let again = await pull(source, forSecondsAfterFirstFrame: 0.5) { _ in }
        XCTAssertGreaterThan(again.count, 5, "rewound, it plays again")
    }

    func testHDRClipComesOutAsSDR() async throws {
        let url = try await makeHLGMovie()
        defer { try? FileManager.default.removeItem(at: url) }
        let source = VideoFrameSource(url: url)
        source.start()
        var primaries: String?
        var red = 0, green = 255
        _ = await pull(source, forSecondsAfterFirstFrame: 0.2) { buffer in
            primaries = CVBufferCopyAttachment(buffer, kCVImageBufferColorPrimariesKey, nil) as? String
            red = self.gray(buffer, x: 160, y: 120, channel: 2)
            green = self.gray(buffer, x: 160, y: 120)
        }
        XCTAssertEqual(primaries, kCVImageBufferColorPrimaries_ITU_R_709_2 as String)
        // Left as BT.2020 HLG the red reads washed out, with over a third as much green as red.
        XCTAssertGreaterThan(red, 100)
        XCTAssertLessThan(green * 6, red, "red must stay saturated")
    }

    func testSidewaysClipComesOutUpright() async throws {
        // Stored 320x240 with a quarter turn clockwise: shown as 240x320. The dark left half
        // of each stored frame ends up on top.
        let turn = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 240, ty: 0)
        let url = try await makeMovie(frames: 30, transform: turn)
        defer { try? FileManager.default.removeItem(at: url) }

        let source = VideoFrameSource(url: url)
        XCTAssertEqual(source.naturalSize, CGSize(width: 240, height: 320))
        source.start()
        var top = -1, bottom = -1
        _ = await pull(source, forSecondsAfterFirstFrame: 0.3) { buffer in
            XCTAssertEqual(CVPixelBufferGetWidth(buffer), 240)
            XCTAssertEqual(CVPixelBufferGetHeight(buffer), 320)
            XCTAssertEqual(CVPixelBufferGetPixelFormatType(buffer), kCVPixelFormatType_32BGRA)
            top = self.gray(buffer, x: 120, y: 60)
            bottom = self.gray(buffer, x: 120, y: 260)
        }
        // The dark half brightens as the clip plays but never gets near the bright half.
        XCTAssertLessThan(top + 60, bottom, "dark half must be on top")
        XCTAssertGreaterThan(bottom, 200, "bright half must be at the bottom")

        // AVFoundation's own idea of upright agrees.
        let frame = await VideoFrameSource.posterFrame(url: url)
        let poster = try XCTUnwrap(frame)
        XCTAssertEqual([poster.width, poster.height], [240, 320])
        XCTAssertLessThan(gray(poster, x: 0.5, y: 0.2), 60)
        XCTAssertGreaterThan(gray(poster, x: 0.5, y: 0.8), 200)
    }

    func testUprightTransformTurnsTheRightWay() {
        // 4x2 image, top-left pixel white. A quarter turn clockwise puts it top-right in 2x4.
        var source: CVPixelBuffer?
        CVPixelBufferCreate(nil, 4, 2, kCVPixelFormatType_32BGRA, nil, &source)
        CVPixelBufferLockBaseAddress(source!, [])
        memset(CVPixelBufferGetBaseAddress(source!)!, 0, CVPixelBufferGetBytesPerRow(source!) * 2)
        memset(CVPixelBufferGetBaseAddress(source!)!, 255, 4)
        CVPixelBufferUnlockBaseAddress(source!, [])

        let turn = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: 2, ty: 0)
        XCTAssertEqual(VideoFrameSource.orientedSize(CGSize(width: 4, height: 2), turn), CGSize(width: 2, height: 4))
        let image = VideoFrameSource.upright(CIImage(cvPixelBuffer: source!), by: turn)
        XCTAssertEqual(image.extent, CGRect(x: 0, y: 0, width: 2, height: 4))

        var result: CVPixelBuffer?
        CVPixelBufferCreate(nil, 2, 4, kCVPixelFormatType_32BGRA, nil, &result)
        CIContext(options: [.workingColorSpace: NSNull()]).render(image, to: result!, bounds: image.extent, colorSpace: nil)
        XCTAssertGreaterThan(gray(result!, x: 1, y: 0), 200, "white pixel must be top-right")
        XCTAssertLessThan(gray(result!, x: 0, y: 0), 50)
        XCTAssertLessThan(gray(result!, x: 1, y: 3), 50)
        XCTAssertLessThan(gray(result!, x: 0, y: 3), 50)
        // A transform with no translation at all still lands at the origin.
        XCTAssertEqual(VideoFrameSource.upright(CIImage(cvPixelBuffer: source!), by: CGAffineTransform(rotationAngle: .pi)).extent.integral,
                       CGRect(x: 0, y: 0, width: 4, height: 2))
    }

    // MARK: Helpers

    /// A 320x240 clip at 30 fps. Each frame's left half is dark and its right half bright,
    /// and the left half gets a little brighter with every frame.
    private func makeMovie(frames: Int, transform: CGAffineTransform = .identity) async throws -> URL {
        let recorder = MovieRecorder()
        recorder.transform = transform
        try recorder.start(size: CGSize(width: 320, height: 240), fps: 30)
        for index in 0..<frames {
            let buffer = makeBuffer(left: UInt8(10 + index * 160 / max(frames - 1, 1)), right: 250)
            try await appendRetrying(recorder, buffer, at: CMTime(value: CMTimeValue(900 + index), timescale: 30))
        }
        XCTAssertEqual(recorder.recordedSeconds, Double(frames - 1) / 30, accuracy: 0.001)
        return try await recorder.finish()
    }

    /// The recorder drops frames while the encoder is busy, which a test loop always outruns.
    private func appendRetrying(_ recorder: MovieRecorder, _ buffer: CVPixelBuffer, at time: CMTime) async throws {
        for _ in 0..<2000 {
            if recorder.append(buffer, at: time) { return }
            try await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTFail("frame at \(time.seconds) was never accepted")
    }

    /// A half second 320x240 HEVC clip of plain red, stored as BT.2020 HLG the way iPhones record HDR.
    private func makeHLGMovie() async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hlg-\(UUID().uuidString).mov")
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc,
            AVVideoWidthKey: 320,
            AVVideoHeightKey: 240,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_2100_HLG,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020,
            ],
            AVVideoCompressionPropertiesKey: [AVVideoProfileLevelKey: kVTProfileLevel_HEVC_Main10_AutoLevel as String],
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        let red = makeBuffer(left: 0, right: 0)
        CVPixelBufferLockBaseAddress(red, [])
        var bgra: [UInt8] = [20, 40, 230, 255]
        memset_pattern4(CVPixelBufferGetBaseAddress(red)!, &bgra, CVPixelBufferGetBytesPerRow(red) * 240)
        CVPixelBufferUnlockBaseAddress(red, [])
        // Tagged as sRGB so the encoder converts it to HLG instead of only relabeling it.
        CVBufferSetAttachment(red, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(red, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_sRGB, .shouldPropagate)
        CVBufferSetAttachment(red, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        for index in 0..<15 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
            XCTAssertTrue(adaptor.append(red, withPresentationTime: CMTime(value: CMTimeValue(index), timescale: 30)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
        return url
    }

    private func makeBuffer(width: Int = 320, height: Int = 240, left: UInt8, right: UInt8) -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attributes, &buffer)
        CVPixelBufferLockBaseAddress(buffer!, [])
        let base = CVPixelBufferGetBaseAddress(buffer!)!
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer!)
        for y in 0..<height {
            memset(base + y * rowBytes, Int32(left), width * 2)
            memset(base + y * rowBytes + width * 2, Int32(right), width * 2)
        }
        CVPixelBufferUnlockBaseAddress(buffer!, [])
        return buffer!
    }

    /// One channel (green unless told otherwise) of one pixel of a BGRA buffer.
    private func gray(_ buffer: CVPixelBuffer, x: Int, y: Int, channel: Int = 1) -> Int {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let row = CVPixelBufferGetBaseAddress(buffer)! + y * CVPixelBufferGetBytesPerRow(buffer)
        return Int(row.load(fromByteOffset: x * 4 + channel, as: UInt8.self))
    }

    /// Gray level at a point given as fractions of the width and height, from the top-left.
    private func gray(_ image: CGImage, x: CGFloat, y: CGFloat) -> Int {
        var pixel: UInt8 = 0
        let context = CGContext(data: &pixel, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 1,
                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)!
        let width = CGFloat(image.width), height = CGFloat(image.height)
        // Core Graphics counts rows from the bottom.
        context.draw(image, in: CGRect(x: -x * width, y: -(1 - y) * height, width: width, height: height))
        return Int(pixel)
    }

    /// Pulls frames the way a display link would. Starts the clock at the first frame and
    /// returns each frame's arrival time on it.
    private func pull(_ source: VideoFrameSource, forSecondsAfterFirstFrame seconds: Double,
                      check: (CVPixelBuffer) -> Void) async -> [Double] {
        var times: [Double] = []
        var first: Double?
        let giveUp = CACurrentMediaTime() + 15
        while CACurrentMediaTime() < min(giveUp, (first ?? .infinity) + seconds) {
            let now = CACurrentMediaTime()
            if let buffer = source.copyPixelBuffer(forHostTime: now) {
                if first == nil { first = now }
                times.append(now - first!)
                check(buffer)
            }
            try? await Task.sleep(nanoseconds: 4_000_000)
        }
        XCTAssertNotNil(first, "no frame ever arrived")
        return times
    }
}
