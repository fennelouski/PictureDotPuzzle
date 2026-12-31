import CirclesCore
import CirclesRender
import CoreGraphics
import CoreText
import CoreVideo
import Foundation
import Metal

/// Text drawn once and pasted onto every frame. `rect` is in frame pixels, origin top-left.
struct Stamp {
    let image: CGImage
    let rect: CGRect
}

/// Draws the frames of one export in order. One instance, one thread.
final class FrameProducer {
    let request: ExportRequest
    let timeline: ExportTimeline
    let fps: Int
    let renderer: DotRenderer
    let target: MTLTexture
    /// Every segment's splits, timed on the export clock.
    private(set) lazy var plans: [[SplitEvent]] = request.segments.indices.map { index in
        let timing = timeline.segments[index]
        let events = Exporter.plan(for: request.segments[index], order: request.autoOrder, seed: UInt64(index + 1))
        return ReplayTimeline.retimed(events, duration: timing.revealEnd - timing.revealStart,
                                      start: timing.revealStart, exponent: 0.3)
    }

    private let width: Int, height: Int
    private let captionHeight: CGFloat
    private var watermark: Stamp?
    private var stamps: [Stamp] = []
    private var index = -1
    private var tree: QuadTree
    private var cursor = 0
    private var slotB = -1
    private var bitmap: CGContext?

    init(_ request: ExportRequest) throws {
        guard let first = request.segments.first else { throw ExportError.noSegments }
        width = request.preset.pixelWidth
        height = request.preset.pixelHeight
        guard let renderer = DotRenderer(), let target = renderer.makeTarget(pixelWidth: width, pixelHeight: height) else {
            throw ExportError.rendererUnavailable
        }
        self.request = request
        self.renderer = renderer
        self.target = target
        timeline = ExportTimeline(request)
        fps = Exporter.framesPerSecond(for: request.preset)
        // Reserve the same room for every picture so the canvas does not jump between segments.
        let hasCaption = request.segments.contains { !($0.caption ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        captionHeight = hasCaption ? (CGFloat(height) * 0.12).rounded() : 0
        tree = QuadTree(grid: first.grid)
    }

    // MARK: Frames

    /// Renders the frame and copies it into a 32BGRA pixel buffer of the frame size.
    func render(frame: Int, into buffer: CVPixelBuffer) -> Bool {
        draw(time: Double(frame) / Double(fps))
        guard renderer.copy(target, to: buffer) else { return false }
        guard !stamps.isEmpty else { return true }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        if let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height,
                                   bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                   space: Self.sRGB, bitmapInfo: Self.bgra) {
            paste(stamps, into: context)
        }
        return true
    }

    func image(frame: Int) -> CGImage? {
        draw(time: Double(frame) / Double(fps))
        return readBack()
    }

    /// The last picture with every dot split, without the photo on top.
    func poster() -> CGImage? {
        index = request.segments.count - 2 // skip loading the earlier pictures
        enter(request.segments.count - 1)
        tree.splitAll(toDepth: tree.grid.maxDepth, time: -1000)
        renderer.sync(&tree)
        renderer.render(to: target, state: state(time: 0))
        return readBack()
    }

    private func draw(time: Double) {
        let current = timeline.segments.firstIndex { time < $0.transitionEnd } ?? timeline.segments.count - 1
        enter(current)
        let timing = timeline.segments[current]
        let events = plans[current]
        let due = ReplayTimeline.count(of: events, dueBy: Float(time), from: cursor)
        for event in events[cursor..<due] { tree.apply(event) }
        cursor = due

        var state = state(time: time)
        if request.endsWithPhoto, time > timing.revealEnd {
            state.photoAlpha = Float(min(1, (time - timing.revealEnd) / ExportTimeline.photoFade))
        }
        if time >= timing.holdEnd, current + 1 < request.segments.count {
            let next = request.segments[current + 1]
            if slotB != current + 1 {
                // This is the first blended frame. Never carry a date or location
                // over a different picture. enter(_:) installs the next caption.
                stamps = watermark.map { [$0] } ?? []
                renderer.setImage(next.image, slot: .b, grid: next.grid, focus: next.focus)
                slotB = current + 1
            }
            let elapsed = time - timing.holdEnd
            let p = min(1, elapsed / ExportTimeline.morph)
            let eased = p * p * (3 - 2 * p)
            // Fold back to the opening dot while the colors cross over to the next picture.
            let folded: Double = tree.grid.hasWhole ? -1 : 0
            state.photoAlpha *= Float(max(0, 1 - elapsed / 0.25))
            state.depthClamp = Float(Double(tree.grid.maxDepth) * (1 - eased) + folded * eased)
            state.mix = Float(eased)
        }
        renderer.sync(&tree)
        renderer.render(to: target, state: state)
    }

    /// Moves to a segment: its picture becomes slot A and the tree starts over as one dot.
    private func enter(_ segment: Int) {
        while index < segment {
            index += 1
            let next = request.segments[index]
            if index == 0 {
                renderer.setImage(next.image, slot: .a, grid: next.grid, focus: next.focus)
            } else {
                if slotB != index { renderer.setImage(next.image, slot: .b, grid: next.grid, focus: next.focus) }
                slotB = index
                renderer.promoteB()
            }
            tree = QuadTree(grid: next.grid)
            cursor = 0
            stamps = makeStamps(for: next)
        }
    }

    private func state(time: Double) -> FrameState {
        var state = FrameState()
        state.time = Float(time)
        state.canvasRect = canvasRect(for: tree.grid)
        state.style = request.style
        state.background = request.background
        return state
    }

    private func canvasRect(for grid: CanvasGrid) -> CGRect {
        request.preset.canvasRect(canvasAspect: grid.aspectRatio, captionHeight: captionHeight)
    }

    private func readBack() -> CGImage? {
        if bitmap == nil {
            bitmap = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                               space: Self.sRGB, bitmapInfo: Self.bgra)
        }
        guard let bitmap, let data = bitmap.data else { return nil }
        target.getBytes(data, bytesPerRow: bitmap.bytesPerRow, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        paste(stamps, into: bitmap)
        return bitmap.makeImage()
    }

    // MARK: Watermark and caption

    private static let sRGB = CGColorSpace(name: CGColorSpace.sRGB)!
    private static let bgra = CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue

    private func paste(_ stamps: [Stamp], into context: CGContext) {
        for stamp in stamps {
            context.draw(stamp.image, in: CGRect(x: stamp.rect.minX, y: CGFloat(height) - stamp.rect.maxY,
                                                 width: stamp.rect.width, height: stamp.rect.height))
        }
    }

    private func makeStamps(for segment: ExportSegment) -> [Stamp] {
        let w = CGFloat(width), h = CGFloat(height), short = min(w, h)
        let margin = (short * 0.03).rounded()
        // Vertical video is covered by app buttons and captions at the bottom and a header at the top.
        let vertical = w / h < 0.6
        let safeTop = vertical ? h * 0.10 : margin
        let safeBottom = vertical ? h * 0.86 : h - margin
        var result: [Stamp] = []
        var floor = safeBottom

        if watermark == nil, let text = request.watermark?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty,
           let drawn = Self.textImage(text, fontSize: max(10, short * 0.032), minFontSize: 8, maxWidth: w - 2 * margin,
                                      maxHeight: h * 0.1, color: CGColor(gray: 1, alpha: 0.72), shadow: true, centered: false) {
            let size = CGSize(width: drawn.image.width, height: drawn.image.height)
            watermark = Stamp(image: drawn.image, rect: CGRect(x: w - margin - size.width + drawn.pad,
                                                               y: safeBottom - size.height + drawn.pad,
                                                               width: size.width, height: size.height))
        }
        if let watermark {
            result.append(watermark)
            floor = watermark.rect.minY
        }

        if let caption = segment.caption?.trimmingCharacters(in: .whitespacesAndNewlines), !caption.isEmpty {
            let canvas = canvasRect(for: segment.grid)
            let room = floor - canvas.maxY
            let under = room >= short * 0.08
            // Under the canvas the text sits on the plain background, so pick the readable color.
            let b = request.background
            let lightBackground = under && request.style.backdrop != .blur
                && 0.2126 * b.x + 0.7152 * b.y + 0.0722 * b.z > 0.6
            if let drawn = Self.textImage(caption, fontSize: max(12, short * 0.05), minFontSize: max(9, short * 0.022),
                                          maxWidth: w - 4 * margin, maxHeight: under ? room : h * 0.25,
                                          color: CGColor(gray: lightBackground ? 0.1 : 1, alpha: 0.96),
                                          shadow: !lightBackground, centered: true) {
                let size = CGSize(width: drawn.image.width, height: drawn.image.height)
                let y = under ? canvas.maxY + (room - size.height) / 2 : floor - size.height + drawn.pad
                result.append(Stamp(image: drawn.image,
                                    rect: CGRect(x: ((w - size.width) / 2).rounded(), y: max(safeTop, y).rounded(),
                                                 width: size.width, height: size.height)))
            }
        }
        return result
    }

    /// Lays text out with Core Text, wrapping at `maxWidth` and shrinking until it fits `maxHeight`.
    /// The image has `pad` transparent pixels around the text for the shadow.
    static func textImage(_ text: String, fontSize: CGFloat, minFontSize: CGFloat, maxWidth: CGFloat, maxHeight: CGFloat,
                          color: CGColor, shadow: Bool, centered: Bool) -> (image: CGImage, pad: CGFloat)? {
        var size = fontSize
        while true {
            let font = CTFontCreateUIFontForLanguage(.emphasizedSystem, size, nil)
                ?? CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
            var alignment: CTTextAlignment = centered ? .center : .natural
            let paragraph = withUnsafePointer(to: &alignment) { pointer -> CTParagraphStyle in
                var setting = CTParagraphStyleSetting(spec: .alignment, valueSize: MemoryLayout<CTTextAlignment>.size, value: pointer)
                return CTParagraphStyleCreate(&setting, 1)
            }
            let string = NSAttributedString(string: text, attributes: [
                NSAttributedString.Key(kCTFontAttributeName as String): font,
                NSAttributedString.Key(kCTForegroundColorAttributeName as String): color,
                NSAttributedString.Key(kCTParagraphStyleAttributeName as String): paragraph,
            ])
            let setter = CTFramesetterCreateWithAttributedString(string)
            let fit = CTFramesetterSuggestFrameSizeWithConstraints(
                setter, CFRange(), nil, CGSize(width: maxWidth, height: .greatestFiniteMagnitude), nil)
            if fit.height > maxHeight, size > minFontSize {
                size = max(minFontSize, size * 0.9)
                continue
            }
            let pad = (size * 0.45).rounded(.up)
            let textSize = CGSize(width: fit.width.rounded(.up) + 1, height: fit.height.rounded(.up) + 1)
            let pixelWidth = Int(textSize.width + 2 * pad), pixelHeight = Int(textSize.height + 2 * pad)
            guard pixelWidth > 0, pixelHeight > 0,
                  let context = CGContext(data: nil, width: pixelWidth, height: pixelHeight, bitsPerComponent: 8, bytesPerRow: 0,
                                          space: sRGB, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            if shadow {
                context.setShadow(offset: CGSize(width: 0, height: -size * 0.04), blur: size * 0.22,
                                  color: CGColor(gray: 0, alpha: 0.6))
            }
            let frame = CTFramesetterCreateFrame(setter, CFRange(), CGPath(rect: CGRect(origin: CGPoint(x: pad, y: pad), size: textSize), transform: nil), nil)
            CTFrameDraw(frame, context)
            return context.makeImage().map { ($0, pad) }
        }
    }
}
