import CirclesCore
import CoreGraphics
import Foundation
import Metal
import Testing
@testable import CirclesRender

/// Left half red, right half blue, with a green top-left quadrant corner block.
private func testImage(width: Int = 512, height: Int = 512) -> CGImage {
    let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
    context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 1, alpha: 1))
    context.fill(CGRect(x: width / 2, y: 0, width: width / 2, height: height))
    return context.makeImage()!
}

private func pixel(_ image: CGImage, _ x: Int, _ y: Int) -> (r: Int, g: Int, b: Int) {
    let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    // Draw so that image pixel (x, y from the top) lands on the single context pixel.
    context.draw(image, in: CGRect(x: -x, y: -(image.height - 1 - y), width: image.width, height: image.height))
    let p = context.data!.assumingMemoryBound(to: UInt8.self)
    return (Int(p[0]), Int(p[1]), Int(p[2]))
}

private func near(_ a: (r: Int, g: Int, b: Int), _ r: Int, _ g: Int, _ b: Int, tolerance: Int = 6) -> Bool {
    abs(a.r - r) <= tolerance && abs(a.g - g) <= tolerance && abs(a.b - b) <= tolerance
}

@Suite struct RenderTests {
    let renderer = DotRenderer()!

    private func state(_ size: Int, style: RenderStyle = RenderStyle(shape: .circle, gap: 0)) -> FrameState {
        var state = FrameState()
        state.time = 100
        state.canvasRect = CGRect(x: 0, y: 0, width: size, height: size)
        state.style = style
        state.background = SIMD3(1, 1, 1)
        return state
    }

    @Test func uniformLayoutsMatchShader() {
        #expect(MemoryLayout<DotInstance>.stride == 16)
        #expect(MemoryLayout<DotInstance>.offset(of: \.birth) == 8)
    }

    @Test func splitDotsTakeThePictureColors() throws {
        let grid = CanvasGrid(aspect: .square, maxDepth: 4)
        var tree = QuadTree(grid: grid)
        #expect(renderer.setImage(testImage(), slot: .a, grid: grid))
        tree.split(atUnitPoint: CGPoint(x: 0.5, y: 0.5), time: 0)
        renderer.sync(&tree)
        let image = try #require(renderer.snapshot(pixelWidth: 256, pixelHeight: 256, state: state(256)))
        #expect(near(pixel(image, 64, 64), 255, 0, 0), "top-left dot is red: \(pixel(image, 64, 64))")
        #expect(near(pixel(image, 192, 64), 0, 0, 255), "top-right dot is blue: \(pixel(image, 192, 64))")
        #expect(near(pixel(image, 64, 192), 255, 0, 0))
        #expect(near(pixel(image, 192, 192), 0, 0, 255))
        // Circles leave the corners and the center gap showing the background.
        #expect(near(pixel(image, 2, 2), 255, 255, 255))
        #expect(near(pixel(image, 128, 128), 255, 255, 255))
    }

    @Test func unsplitDotIsTheAverageColor() throws {
        let grid = CanvasGrid(aspect: .square, maxDepth: 4)
        var tree = QuadTree(grid: grid)
        renderer.setImage(testImage(), slot: .a, grid: grid)
        renderer.sync(&tree)
        let image = try #require(renderer.snapshot(pixelWidth: 128, pixelHeight: 128, state: state(128)))
        let center = pixel(image, 64, 64)
        // Linear-light average of pure red and pure blue is (188, 0, 188) in sRGB.
        #expect(near(center, 188, 0, 188, tolerance: 8), "got \(center)")
    }

    @Test func everyShapeAndStyleDrawsSomething() throws {
        let grid = CanvasGrid(aspect: .square, maxDepth: 3)
        var tree = QuadTree(grid: grid)
        renderer.setImage(testImage(), slot: .a, grid: grid)
        tree.splitAll(toDepth: 1, time: 0)
        renderer.sync(&tree)
        for shape in ShapeKind.allCases {
            for style in DotStyle.allCases {
                let image = try #require(renderer.snapshot(pixelWidth: 128, pixelHeight: 128,
                                                           state: state(128, style: RenderStyle(shape: shape, style: style, gap: 0.05))))
                // Somewhere in the top-left cell there is non-background ink.
                var inked = false
                for y in stride(from: 8, to: 60, by: 4) where !inked {
                    for x in stride(from: 8, to: 60, by: 4) where !near(pixel(image, x, y), 255, 255, 255, tolerance: 12) {
                        inked = true
                        break
                    }
                }
                #expect(inked, "\(shape) \(style) drew nothing")
            }
        }
    }

    @Test func depthClampCollapsesToAncestors() throws {
        let grid = CanvasGrid(aspect: .square, maxDepth: 5)
        var tree = QuadTree(grid: grid)
        renderer.setImage(testImage(), slot: .a, grid: grid)
        tree.splitAll(toDepth: 5, time: 0)
        renderer.sync(&tree)
        var collapsed = state(256, style: RenderStyle(shape: .square, gap: 0, roundness: 0))
        collapsed.depthClamp = 0
        let image = try #require(renderer.snapshot(pixelWidth: 256, pixelHeight: 256, state: collapsed))
        // Clamped to level 0 the whole canvas is one square of the average color.
        #expect(near(pixel(image, 30, 30), 188, 0, 188, tolerance: 8), "got \(pixel(image, 30, 30))")
        #expect(near(pixel(image, 220, 200), 188, 0, 188, tolerance: 8))
        collapsed.depthClamp = 1
        let quarters = try #require(renderer.snapshot(pixelWidth: 256, pixelHeight: 256, state: collapsed))
        #expect(near(pixel(quarters, 30, 30), 255, 0, 0))
        #expect(near(pixel(quarters, 220, 200), 0, 0, 255))
    }

    @Test func crossFadeBlendsTwoPictures() throws {
        let grid = CanvasGrid(aspect: .square, maxDepth: 2)
        var tree = QuadTree(grid: grid)
        let white = CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 256,
                              space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        white.setFillColor(CGColor(gray: 1, alpha: 1))
        white.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
        renderer.setImage(testImage(), slot: .a, grid: grid)
        renderer.setImage(white.makeImage()!, slot: .b, grid: grid)
        tree.splitAll(toDepth: 1, time: 0)
        renderer.sync(&tree)
        var s = state(128, style: RenderStyle(shape: .square, gap: 0, roundness: 0))
        s.background = SIMD3(0, 0, 0)
        s.mix = 1
        let image = try #require(renderer.snapshot(pixelWidth: 128, pixelHeight: 128, state: s))
        #expect(near(pixel(image, 32, 32), 255, 255, 255))
        renderer.promoteB()
        s.mix = 0
        let promoted = try #require(renderer.snapshot(pixelWidth: 128, pixelHeight: 128, state: s))
        #expect(near(pixel(promoted, 32, 32), 255, 255, 255))
    }

    @Test func photoOverlayShowsTheRealPicture() throws {
        let grid = CanvasGrid(aspect: .square, maxDepth: 2)
        var tree = QuadTree(grid: grid)
        renderer.setImage(testImage(), slot: .a, grid: grid)
        renderer.sync(&tree)
        var s = state(128)
        s.photoAlpha = 1
        let image = try #require(renderer.snapshot(pixelWidth: 128, pixelHeight: 128, state: s))
        #expect(near(pixel(image, 2, 2), 255, 0, 0))
        #expect(near(pixel(image, 126, 126), 0, 0, 255))
    }

    @Test func storyCanvasKeepsOrientation() throws {
        // Top half green, bottom half black, on a 9:16 grid: checks rows are not flipped.
        let context = CGContext(data: nil, width: 90, height: 160, bitsPerComponent: 8, bytesPerRow: 360,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        context.setFillColor(CGColor(srgbRed: 0, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 90, height: 160))
        context.setFillColor(CGColor(srgbRed: 0, green: 1, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 80, width: 90, height: 80)) // Core Graphics y-up: this is the top half
        let grid = CanvasGrid(aspect: .story916, maxDepth: 2)
        var tree = QuadTree(grid: grid)
        renderer.setImage(context.makeImage()!, slot: .a, grid: grid)
        tree.split(.whole, time: 0)
        renderer.sync(&tree)
        var s = state(0, style: RenderStyle(shape: .square, gap: 0, roundness: 0))
        s.canvasRect = CGRect(x: 0, y: 0, width: 180, height: 320)
        let image = try #require(renderer.snapshot(pixelWidth: 180, pixelHeight: 320, state: s))
        #expect(near(pixel(image, 90, 30), 0, 255, 0), "top should be green: \(pixel(image, 90, 30))")
        #expect(near(pixel(image, 90, 290), 0, 0, 0), "bottom should be black: \(pixel(image, 90, 290))")
    }

    @Test func aspectFillFollowsFocus() {
        let centered = DotRenderer.aspectFillRect(source: CGSize(width: 200, height: 100), into: CGSize(width: 100, height: 100), focus: nil)
        #expect(centered == CGRect(x: -50, y: 0, width: 200, height: 100))
        let left = DotRenderer.aspectFillRect(source: CGSize(width: 200, height: 100), into: CGSize(width: 100, height: 100), focus: CGPoint(x: 0, y: 0.5))
        #expect(left.minX == 0)
        let right = DotRenderer.aspectFillRect(source: CGSize(width: 200, height: 100), into: CGSize(width: 100, height: 100), focus: CGPoint(x: 1, y: 0.5))
        #expect(right.minX == -100)
    }

    @Test func fullDepthFrameIsFast() throws {
        // 262,144 dots at 1080 x 1080: the heaviest still frame the app draws.
        let grid = CanvasGrid(aspect: .square, maxDepth: 9)
        var tree = QuadTree(grid: grid)
        renderer.setImage(testImage(), slot: .a, grid: grid)
        tree.splitAll(toDepth: 9, time: 0)
        renderer.sync(&tree)
        let target = try #require(renderer.makeTarget(pixelWidth: 1080, pixelHeight: 1080))
        renderer.render(to: target, state: state(1080)) // warm up pipelines
        let start = Date()
        for _ in 0..<10 { renderer.render(to: target, state: state(1080)) }
        let perFrame = Date().timeIntervalSince(start) / 10
        print("262k-dot frame: \(perFrame * 1000) ms")
        #expect(perFrame < 0.05)
    }
}
