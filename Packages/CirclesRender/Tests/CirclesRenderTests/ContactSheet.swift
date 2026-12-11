import CirclesCore
import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import CirclesRender

/// Not an assertion: set CIRCLES_SHEET=/some/dir to write PNGs of every shape and style for a visual check.
@Test func writeContactSheets() throws {
    guard let directory = ProcessInfo.processInfo.environment["CIRCLES_SHEET"] else { return }
    let samplePath = ProcessInfo.processInfo.environment["CIRCLES_SAMPLE"] ?? ""
    guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: samplePath) as CFURL, nil),
          let sample = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return }
    let renderer = try #require(DotRenderer())
    let grid = CanvasGrid(aspect: .square, maxDepth: 6)
    var tree = QuadTree(grid: grid)
    renderer.setImage(sample, slot: .a, grid: grid)
    for event in RevealPlanner.plan(from: tree, order: .smart, seed: 4).prefix(420) { tree.apply(event) }
    renderer.sync(&tree)

    func write(_ image: CGImage, _ name: String) {
        let url = URL(fileURLWithPath: directory).appendingPathComponent(name)
        let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)!
        CGImageDestinationAddImage(destination, image, nil)
        CGImageDestinationFinalize(destination)
    }

    let tile = 300
    func sheet(_ styles: [RenderStyle], columns: Int, background: SIMD3<Float>, name: String) {
        let rows = (styles.count + columns - 1) / columns
        let context = CGContext(data: nil, width: columns * tile, height: rows * tile, bitsPerComponent: 8, bytesPerRow: 0,
                                space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for (index, style) in styles.enumerated() {
            var state = FrameState()
            state.time = 100
            state.canvasRect = CGRect(x: 6, y: 6, width: tile - 12, height: tile - 12)
            state.style = style
            state.background = background
            guard let image = renderer.snapshot(pixelWidth: tile, pixelHeight: tile, state: state) else { continue }
            context.draw(image, in: CGRect(x: (index % columns) * tile, y: (rows - 1 - index / columns) * tile, width: tile, height: tile))
        }
        write(context.makeImage()!, name)
    }

    sheet(ShapeKind.allCases.map { RenderStyle(shape: $0, gap: 0.06) }, columns: 5, background: SIMD3(0.06, 0.06, 0.08), name: "shapes.png")
    sheet(DotStyle.allCases.map { RenderStyle(shape: .circle, style: $0, gap: 0.06, backdrop: $0 == .halftone || $0 == .paper ? .white : .black) }
          + DotStyle.allCases.map { RenderStyle(shape: .hexagon, style: $0, gap: 0.06) },
          columns: 6, background: SIMD3(0.06, 0.06, 0.08), name: "styles-dark.png")
    sheet(DotStyle.allCases.map { RenderStyle(shape: .heart, style: $0, gap: 0.06) }
          + ColorFilter.allCases.map { RenderStyle(shape: .squircle, gap: 0.04, filter: $0) },
          columns: 6, background: SIMD3(0.97, 0.96, 0.94), name: "styles-light.png")
    sheet([RenderStyle(shape: .circle, gap: 0.04, backdrop: .blur), RenderStyle(shape: .star, gap: 0.0, backdrop: .blur),
           RenderStyle(shape: .drop, style: .glossy, gap: 0.05, backdrop: .blur), RenderStyle(shape: .flower, style: .paper, gap: 0.05, backdrop: .blur)],
          columns: 4, background: SIMD3(0, 0, 0), name: "blur.png")

    // The collapse used for photo-to-photo transitions, at a few clamp values.
    var full = QuadTree(grid: grid)
    full.splitAll(toDepth: 6, time: 0)
    renderer.sync(&full)
    let context = CGContext(data: nil, width: 5 * tile, height: tile, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    for (index, clamp) in [Float(6), 4.5, 3, 1.4, 0].enumerated() {
        var state = FrameState()
        state.time = 100
        state.canvasRect = CGRect(x: 6, y: 6, width: tile - 12, height: tile - 12)
        state.style = RenderStyle(shape: .circle, gap: 0.04)
        state.depthClamp = clamp
        if let image = renderer.snapshot(pixelWidth: tile, pixelHeight: tile, state: state) {
            context.draw(image, in: CGRect(x: index * tile, y: 0, width: tile, height: tile))
        }
    }
    write(context.makeImage()!, "collapse.png")
}
