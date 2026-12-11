import CirclesCore
import CirclesRender
import CoreGraphics
import CoreVideo
import Foundation
import Testing
@testable import CirclesCanvas

private func solid(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, size: Int = 64) -> CGImage {
    let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: size * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(srgbRed: r, green: g, blue: b, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: size, height: size))
    return context.makeImage()!
}

private func centerPixel(_ image: CGImage) -> (r: Int, g: Int, b: Int) {
    let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.draw(image, in: CGRect(x: -image.width / 2, y: -image.height / 2, width: image.width, height: image.height))
    let p = context.data!.assumingMemoryBound(to: UInt8.self)
    return (Int(p[0]), Int(p[1]), Int(p[2]))
}

final class ManualClock { var time = 100.0 }

@MainActor @Suite struct CanvasTests {
    let clock = ManualClock()
    let canvas: CanvasController

    init() {
        let clock = clock
        canvas = CanvasController(renderer: DotRenderer(), timeSource: { clock.time })
        canvas.load(image: solid(1, 0, 0), aspect: .square, maxDepth: 6)
    }

    /// Every dot of a square canvas split down to `depth`, with the clock moved past the 70 ms rule.
    private func restoreUniform(depth: Int) {
        var tree = QuadTree(grid: canvas.grid)
        tree.splitAll(toDepth: depth, time: 0)
        canvas.restore(ReplayLog(grid: canvas.grid, events: tree.log))
    }

    @Test func tapSplits() {
        var firsts = 0, reported = 0
        canvas.onFirstSplit = { firsts += 1 }
        canvas.onSplits = { count, _ in reported += count }
        #expect(canvas.isUntouched && canvas.dotCount == 1)
        canvas.tap(at: CGPoint(x: 0.5, y: 0.5))
        canvas.tap(at: CGPoint(x: 0.1, y: 0.1))
        canvas.endStroke()
        canvas.tick()
        #expect(canvas.splitCount == 2)
        #expect(canvas.dotCount == 7)
        #expect(!canvas.isUntouched)
        #expect(firsts == 1)
        #expect(reported == 2)
        #expect(canvas.progress > 0 && canvas.progress < 1)
    }

    @Test func strokeRevealsOneLevelPerPass() {
        func pass() {
            canvas.stroke(from: CGPoint(x: 0.02, y: 0.6), to: CGPoint(x: 0.98, y: 0.6), radius: 0.001)
            canvas.endStroke()
            clock.time += 0.1
        }
        pass()
        #expect(canvas.splitCount == 1) // the opening dot; its children are too young for the same pass
        pass()
        #expect(canvas.splitCount == 3) // the two level 1 dots on the path
        pass()
        #expect(canvas.splitCount == 7) // the four level 2 dots on the path
    }

    @Test func youngDotsWaitForStrokesButNotTaps() {
        let point = CGPoint(x: 0.3, y: 0.3)
        canvas.tap(at: point)
        canvas.stroke(from: point, to: point, radius: 0)
        clock.time += 0.05
        canvas.stroke(from: point, to: point, radius: 0)
        canvas.endStroke()
        #expect(canvas.splitCount == 1)
        clock.time += 0.03
        canvas.stroke(from: point, to: point, radius: 0)
        canvas.endStroke()
        #expect(canvas.splitCount == 2)
        canvas.tap(at: point)
        canvas.tap(at: point)
        canvas.endStroke()
        #expect(canvas.splitCount == 4)
    }

    @Test func brushPicksDotsWithCentersInside() {
        // 16 dots a quarter wide: centers 0.177 (inner four), 0.395 (eight edges) and 0.53 (corners) from the middle.
        let middle = CGPoint(x: 0.5, y: 0.5)
        restoreUniform(depth: 2)
        let base = canvas.splitCount
        canvas.stroke(from: middle, to: middle, radius: 0.3)
        canvas.endStroke()
        #expect(canvas.splitCount == base + 4)
        let inner = Set(canvas.replayLog.events.suffix(4).map(\.cell))
        #expect(inner == [Cell(level: 2, x: 1, y: 1), Cell(level: 2, x: 2, y: 1), Cell(level: 2, x: 1, y: 2), Cell(level: 2, x: 2, y: 2)])

        restoreUniform(depth: 2)
        canvas.stroke(from: middle, to: middle, radius: 0.4)
        canvas.endStroke()
        #expect(canvas.splitCount == base + 12)

        // No radius: only the dot under the point.
        restoreUniform(depth: 2)
        canvas.stroke(from: CGPoint(x: 0.1, y: 0.1), to: CGPoint(x: 0.1, y: 0.1), radius: 0)
        canvas.endStroke()
        #expect(canvas.splitCount == base + 1)
    }

    @Test func autoRevealCompletesAtItsDuration() {
        var completions = 0
        canvas.onComplete = { completions += 1 }
        canvas.load(image: solid(1, 0, 0), aspect: .portrait34, maxDepth: 3)
        canvas.startAutoReveal(order: .centerOut, duration: 2)
        #expect(canvas.isAutoRevealing)
        clock.time += 1
        canvas.tick()
        #expect(!canvas.isComplete && canvas.isAutoRevealing && completions == 0)
        clock.time += 1.01
        canvas.tick()
        #expect(canvas.isComplete && !canvas.isAutoRevealing)
        #expect(canvas.progress == 1)
        #expect(canvas.splitCount == canvas.grid.totalSplits)
        clock.time += 1
        canvas.tick()
        canvas.finish()
        canvas.tick()
        #expect(completions == 1)
    }

    @Test func transitionEndsWithAFreshDotOfTheNewPicture() async throws {
        let blue = solid(0, 0, 1)
        canvas.tap(at: CGPoint(x: 0.5, y: 0.5))
        canvas.tap(at: CGPoint(x: 0.2, y: 0.2))
        canvas.setPhotoOverlay(true, animated: false)
        let canvas = canvas
        let running = Task { await canvas.transition(to: blue, duration: 1) }
        while !canvas.isTransitioning { await Task.yield() }
        clock.time += 0.5
        canvas.tick()
        #expect(canvas.isTransitioning)
        canvas.tap(at: CGPoint(x: 0.8, y: 0.8)) // ignored while folding
        clock.time += 0.6
        canvas.tick()
        await running.value
        #expect(!canvas.isTransitioning && canvas.isUntouched && !canvas.isPhotoOverlayVisible)
        #expect(canvas.dotCount == 1 && canvas.splitCount == 0)
        #expect(canvas.sourceImage === blue)
        #expect(canvas.replayLog.events.isEmpty)
        clock.time += 1
        let p = centerPixel(try #require(canvas.snapshot(pixelWidth: 64, pixelHeight: 64)))
        #expect(p.b > 240 && p.r < 15, "the dot shows the new picture: \(p)")
    }

    @Test func aSecondTransitionFinishesTheFirst() async {
        let blue = solid(0, 0, 1), green = solid(0, 1, 0)
        let canvas = canvas
        let first = Task { await canvas.transition(to: blue, duration: 1) }
        while !canvas.isTransitioning { await Task.yield() }
        let second = Task { await canvas.transition(to: green, duration: 1) }
        await first.value
        #expect(canvas.isTransitioning)
        clock.time += 1.1
        canvas.tick()
        await second.value
        #expect(canvas.sourceImage === green && !canvas.isTransitioning)
    }

    @Test func submittedFramesShowUp() async throws {
        canvas.beginLive(aspect: .square, maxDepth: 3)
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, 32, 32, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &made)
        let buffer = try #require(made)
        CVPixelBufferLockBaseAddress(buffer, [])
        let base = CVPixelBufferGetBaseAddress(buffer)!.assumingMemoryBound(to: UInt8.self)
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<32 { for x in 0..<32 {
            let p = base + y * rowBytes + x * 4
            p[0] = 0; p[1] = 255; p[2] = 0; p[3] = 255 // BGRA green
        } }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        nonisolated(unsafe) let sent = buffer
        let canvas = canvas
        await Task.detached { canvas.submit(pixelBuffer: sent) }.value
        clock.time += 1
        let p = centerPixel(try #require(canvas.snapshot(pixelWidth: 64, pixelHeight: 64)))
        #expect(p.g > 240 && p.r < 15 && p.b < 15, "the live frame colors the dot: \(p)")

        let still = try #require(canvas.freezeFrame())
        #expect(canvas.sourceImage === still && canvas.isUntouched)
        let q = centerPixel(still)
        #expect(q.g > 240 && q.r < 15)
    }

    @Test func replayLogRoundTrips() {
        for point in [CGPoint(x: 0.5, y: 0.5), CGPoint(x: 0.2, y: 0.2), CGPoint(x: 0.2, y: 0.2), CGPoint(x: 0.9, y: 0.4)] {
            clock.time += 0.25
            canvas.tap(at: point)
        }
        canvas.endStroke()
        let log = canvas.replayLog
        let dots = canvas.dotCount
        #expect(log.events.count == 4)

        canvas.load(image: solid(1, 0, 0), aspect: .square, maxDepth: 6)
        #expect(canvas.isUntouched)
        canvas.restore(try! #require(ReplayLog(data: log.encoded())))
        #expect(canvas.replayLog == log)
        #expect(canvas.dotCount == dots && canvas.splitCount == 4 && !canvas.isUntouched)
        // New splits carry on after the saved ones.
        canvas.tap(at: CGPoint(x: 0.7, y: 0.9))
        #expect(canvas.replayLog.events.last!.time > log.events.last!.time)
    }

    @Test func viewportFitsAndMapsPoints() {
        canvas.load(image: solid(1, 0, 0), aspect: .portrait34)
        canvas.setViewport(pixelSize: CGSize(width: 900, height: 900), scale: 3)
        // 675 x 900 pixels centered in 900 x 900, snapped down to a whole pixel (112 px = 37.33 pt).
        #expect(canvas.canvasFrame == CGRect(x: 112.0 / 3, y: 0, width: 225, height: 300))
        let middle = canvas.unitPoint(forViewPoint: CGPoint(x: 150, y: 150))
        #expect(abs((middle?.x ?? 0) - 0.5) < 0.002 && middle?.y == 0.5)
        #expect(canvas.unitPoint(forViewPoint: CGPoint(x: 34, y: 150))?.x == 0)
        #expect(canvas.unitPoint(forViewPoint: CGPoint(x: 20, y: 150)) == nil)
        let dots = canvas.dotCount
        canvas.setViewport(pixelSize: CGSize(width: 600, height: 1200), scale: 2)
        #expect(canvas.dotCount == dots && canvas.canvasFrame.width == 300)
    }
}
