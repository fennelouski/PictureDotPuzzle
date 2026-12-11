import CoreGraphics
import CoreText
import Foundation

/// Draws emoji and transparent stickers onto backdrops with CoreText and CoreGraphics.
public enum EmojiRenderer {

    /// What is painted behind an emoji or sticker. Colors are sRGB triples in 0...1.
    public enum Backdrop: Sendable, Equatable, Codable {
        /// Transparent. The output keeps its alpha channel.
        case clear
        /// Picked at render time from the average color of whatever is being drawn.
        case auto
        /// One flat color.
        case solid(r: Double, g: Double, b: Double)
        /// Linear gradient through `colors`. 0 degrees runs left to right, 90 runs top to bottom.
        case gradient(colors: [[Double]], angleDegrees: Double)
        /// Radial gradient from the center out to the corners.
        case radial(inner: [Double], outer: [Double])

        /// A soft two-color gradient in the hue opposite the emoji's own average color.
        public static func auto(for emoji: String) -> Backdrop {
            complement(of: averageColor { ctx, side in
                EmojiRenderer.draw(emoji, side: side * 0.9, center: CGPoint(x: side / 2, y: side / 2), in: ctx)
            })
        }

        /// A soft two-color gradient in the hue opposite the image's average opaque color.
        public static func auto(for image: CGImage) -> Backdrop {
            complement(of: averageColor { ctx, side in
                ctx.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            })
        }

        static func complement(of average: [Double]?) -> Backdrop {
            guard let c = average else {
                return .gradient(colors: [[0.86, 0.91, 0.98], [0.66, 0.76, 0.93]], angleDegrees: 110)
            }
            let (h, s) = hueAndSaturation(c)
            // Gray subjects have no hue to oppose, so they get a calm blue.
            let hue = s < 0.12 ? 0.6 : h + 165.0 / 360
            let luma = 0.2126 * c[0] + 0.7152 * c[1] + 0.0722 * c[2]
            // Bright subjects get a deeper backdrop and everything else a pale one, so the subject stands out.
            let bright = luma > 0.62
            return .gradient(colors: [rgb(hue: hue, saturation: bright ? 0.42 : 0.26, value: bright ? 0.66 : 0.98),
                                      rgb(hue: hue + 0.07, saturation: bright ? 0.58 : 0.46, value: bright ? 0.42 : 0.84)],
                             angleDegrees: 110)
        }
    }

    /// How `compose` arranges several emoji.
    public enum Layout: String, Sendable, Codable, CaseIterable {
        /// Rows and columns in the given order.
        case grid
        /// Tilted, varied sizes at seeded random positions, repeated to cover the canvas.
        case scatter
        /// One line in the given order.
        case row
    }

    /// Draws one emoji centered on a backdrop, scaled so its larger side covers `fill` of the shorter canvas side.
    /// Multi-scalar sequences (flags, skin tones, ZWJ families) work. Opaque unless the backdrop is clear.
    public static func render(emoji: String, pixelSize: CGSize, backdrop: Backdrop, fill: CGFloat = 0.72) -> CGImage? {
        let emoji = String(emoji.prefix(32))
        guard !emoji.isEmpty,
              let ctx = canvas(pixelSize, backdrop == .auto ? .auto(for: emoji) : backdrop) else { return nil }
        let w = CGFloat(ctx.width), h = CGFloat(ctx.height)
        guard draw(emoji, side: min(w, h) * min(max(fill, 0.05), 1), center: CGPoint(x: w / 2, y: h / 2), in: ctx) else { return nil }
        return ctx.makeImage()
    }

    /// Draws up to 64 emoji on one backdrop. The same inputs and seed always give the same image.
    /// Only `scatter` uses the seed. An auto backdrop follows the first emoji.
    public static func compose(emojis: [String], pixelSize: CGSize, backdrop: Backdrop, layout: Layout, seed: UInt64) -> CGImage? {
        let emojis = emojis.filter { !$0.isEmpty }.prefix(64).map { String($0.prefix(32)) }
        guard let first = emojis.first,
              let ctx = canvas(pixelSize, backdrop == .auto ? .auto(for: first) : backdrop) else { return nil }
        let w = CGFloat(ctx.width), h = CGFloat(ctx.height), n = emojis.count

        /// Column and row counts that hold `count` roughly square cells.
        func cells(_ count: Int) -> (cols: Int, rows: Int) {
            let cols = min(count, max(1, Int((CGFloat(count) * w / h).squareRoot().rounded(.up))))
            return (cols, (count + cols - 1) / cols)
        }

        switch layout {
        case .row:
            let cell = w / CGFloat(n)
            for (i, emoji) in emojis.enumerated() {
                draw(emoji, side: min(cell * 0.86, h * 0.72), center: CGPoint(x: (CGFloat(i) + 0.5) * cell, y: h / 2), in: ctx)
            }
        case .grid:
            let (cols, rows) = cells(n)
            let cw = w / CGFloat(cols), ch = h / CGFloat(rows)
            for (i, emoji) in emojis.enumerated() {
                let row = i / cols
                // A short last row is centered.
                let inRow = row == rows - 1 ? n - row * cols : cols
                let x = (w - CGFloat(inRow) * cw) / 2 + (CGFloat(i % cols) + 0.5) * cw
                draw(emoji, side: min(cw, ch) * 0.8, center: CGPoint(x: x, y: h - (CGFloat(row) + 0.5) * ch), in: ctx)
            }
        case .scatter:
            var rng = SplitMix64(seed: seed)
            let (cols, rows) = cells(max(n, 12))
            let cw = w / CGFloat(cols), ch = h / CGFloat(rows)
            // One glyph per cell of a jittered grid, so the canvas is covered and every emoji appears.
            for (k, cell) in rng.shuffled(Array(0..<cols * rows)).enumerated() {
                let center = CGPoint(x: (CGFloat(cell % cols) + 0.5 + rng.range(-0.25, 0.25)) * cw,
                                     y: (CGFloat(cell / cols) + 0.5 + rng.range(-0.25, 0.25)) * ch)
                draw(emojis[k % n], side: min(cw, ch) * rng.range(0.7, 1.2), center: center, in: ctx, rotation: rng.range(-0.45, 0.45))
            }
        }
        return ctx.makeImage()
    }

    /// Places a transparent image, such as a Memoji sticker or Genmoji, aspect-fit on a backdrop.
    /// `fill` is the share of the canvas it may cover. An auto backdrop follows the sticker's average color.
    public static func render(sticker image: CGImage, pixelSize: CGSize, backdrop: Backdrop, fill: CGFloat = 0.8) -> CGImage? {
        guard image.width > 0, image.height > 0,
              let ctx = canvas(pixelSize, backdrop == .auto ? .auto(for: image) : backdrop) else { return nil }
        let w = CGFloat(ctx.width), h = CGFloat(ctx.height)
        let scale = min(w / CGFloat(image.width), h / CGFloat(image.height)) * min(max(fill, 0.05), 1)
        let size = CGSize(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: (w - size.width) / 2, y: (h - size.height) / 2, width: size.width, height: size.height))
        return ctx.makeImage()
    }

    /// True when the string is exactly one emoji grapheme cluster.
    public static func isSingleEmoji(_ s: String) -> Bool {
        s.count == 1 && isEmoji(s[s.startIndex])
    }

    /// The emoji in user-typed text, in order, with everything else dropped.
    public static func emojis(in text: String) -> [String] {
        text.filter(isEmoji).map { String($0) }
    }

    /// True when the system emoji font draws the string as a single glyph.
    /// False for emoji newer than the running OS and for ZWJ sequences the font does not join.
    public static func isRenderable(_ emoji: String) -> Bool {
        let runs = CTLineGetGlyphRuns(line(emoji, size: 32)) as? [CTRun] ?? []
        guard runs.count == 1, CTRunGetGlyphCount(runs[0]) == 1,
              let font = (CTRunGetAttributes(runs[0]) as NSDictionary)[kCTFontAttributeName as String] else { return false }
        // iOS may report a private UI variant of the same font.
        return (CTFontCopyPostScriptName(font as! CTFont) as String).contains("AppleColorEmoji")
    }

    // MARK: - Internals

    private static func isEmoji(_ character: Character) -> Bool {
        let scalars = character.unicodeScalars
        guard let first = scalars.first else { return false }
        if first.properties.isEmojiPresentation { return true }
        // Text-default symbols count when they are pictographs or carry an emoji selector or keycap.
        // Digits, # and * alone do not.
        return first.properties.isEmoji
            && (first.value > 0x238C || scalars.contains { $0.value == 0xFE0F || $0.value == 0x20E3 })
    }

    private static func line(_ text: String, size: CGFloat) -> CTLine {
        let font = CTFontCreateWithName("AppleColorEmoji" as CFString, size, nil)
        let key = NSAttributedString.Key(kCTFontAttributeName as String)
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: [key: font]))
    }

    /// Draws `text` centered at `center` so the larger side of its glyph bounds is `side` pixels.
    /// Returns false when there is nothing to draw.
    @discardableResult
    static func draw(_ text: String, side: CGFloat, center: CGPoint, in ctx: CGContext, rotation: CGFloat = 0) -> Bool {
        guard side > 0 else { return false }
        // Bounds grow linearly with font size, so one probe gives the exact size.
        let probe = CTLineGetImageBounds(line(text, size: side), nil)
        let extent = max(probe.width, probe.height)
        guard extent > 0, extent.isFinite else { return false }
        let shaped = line(text, size: side * side / extent)
        let bounds = CTLineGetImageBounds(shaped, nil)
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: rotation)
        ctx.textMatrix = .identity
        ctx.textPosition = CGPoint(x: -bounds.midX, y: -bounds.midY)
        CTLineDraw(shaped, ctx)
        ctx.restoreGState()
        return true
    }

    /// A context of the requested size with the backdrop already painted. `.auto` must be resolved by the caller.
    private static func canvas(_ pixelSize: CGSize, _ backdrop: Backdrop) -> CGContext? {
        guard let ctx = makeContext(pixelSize, opaque: backdrop != .clear) else { return nil }
        let w = CGFloat(ctx.width), h = CGFloat(ctx.height)
        let all = CGRect(x: 0, y: 0, width: w, height: h), mid = CGPoint(x: w / 2, y: h / 2)
        let extend: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]

        func gradient(_ colors: [[Double]]) -> CGGradient? {
            CGGradient(colorsSpace: sRGB, colors: colors.map { cgColor($0) } as CFArray, locations: nil)
        }

        switch backdrop {
        case .clear, .auto:
            break
        case let .solid(r, g, b):
            ctx.setFillColor(cgColor([r, g, b]))
            ctx.fill(all)
        case let .gradient(colors, angleDegrees):
            guard colors.count > 1, let gradient = gradient(colors) else {
                ctx.setFillColor(cgColor(colors.first ?? []))
                ctx.fill(all)
                break
            }
            let angle = (angleDegrees.isFinite ? angleDegrees : 0) * .pi / 180
            // The context is y-up, so "down" in the image is negative y here.
            let dx = CGFloat(cos(angle)), dy = CGFloat(-sin(angle))
            let reach = (abs(dx) * w + abs(dy) * h) / 2
            ctx.drawLinearGradient(gradient,
                                   start: CGPoint(x: mid.x - dx * reach, y: mid.y - dy * reach),
                                   end: CGPoint(x: mid.x + dx * reach, y: mid.y + dy * reach), options: extend)
        case let .radial(inner, outer):
            guard let gradient = gradient([inner, outer]) else { break }
            ctx.drawRadialGradient(gradient, startCenter: mid, startRadius: 0, endCenter: mid,
                                   endRadius: (w * w + h * h).squareRoot() / 2, options: extend)
        }
        return ctx
    }

    /// Alpha-weighted mean color of what `draw` paints into a small transparent square. Nil when nothing opaque was drawn.
    private static func averageColor(_ draw: (CGContext, CGFloat) -> Void) -> [Double]? {
        let side = 32
        guard let ctx = makeContext(CGSize(width: side, height: side), opaque: false) else { return nil }
        draw(ctx, CGFloat(side))
        guard let data = ctx.data else { return nil }
        let pixels = data.bindMemory(to: UInt8.self, capacity: ctx.bytesPerRow * side)
        var r = 0, g = 0, b = 0, a = 0
        for y in 0..<side {
            for x in 0..<side {
                let i = y * ctx.bytesPerRow + x * 4
                r += Int(pixels[i]); g += Int(pixels[i + 1]); b += Int(pixels[i + 2]); a += Int(pixels[i + 3])
            }
        }
        // Channels are premultiplied, so dividing by the alpha sum gives the straight average in 0...1.
        guard a > 0 else { return nil }
        return [Double(r) / Double(a), Double(g) / Double(a), Double(b) / Double(a)]
    }

    private static func hueAndSaturation(_ c: [Double]) -> (hue: Double, saturation: Double) {
        let (r, g, b) = (c[0], c[1], c[2])
        let top = max(r, g, b), spread = top - min(r, g, b)
        guard spread > 0 else { return (0, 0) }
        let sector = top == r ? ((g - b) / spread).truncatingRemainder(dividingBy: 6)
            : top == g ? (b - r) / spread + 2
            : (r - g) / spread + 4
        return ((sector / 6 + 1).truncatingRemainder(dividingBy: 1), spread / top)
    }

    private static func rgb(hue: Double, saturation s: Double, value v: Double) -> [Double] {
        let h = (hue - hue.rounded(.down)) * 6
        let i = Int(h), f = h - Double(i)
        let p = v * (1 - s), q = v * (1 - s * f), t = v * (1 - s * (1 - f))
        switch i {
        case 0: return [v, t, p]
        case 1: return [q, v, p]
        case 2: return [p, v, t]
        case 3: return [p, q, v]
        case 4: return [t, p, v]
        default: return [v, p, q]
        }
    }
}
