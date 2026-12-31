import CoreGraphics
import Foundation

/// One built-in procedural picture. Rendering is deterministic.
public struct SampleArtwork: Identifiable, Sendable {
    public let id: String
    public let title: String
    /// Paints the unit square (y down). Must cover all of it.
    let draw: @Sendable (CGContext) -> Void

    /// Renders the piece at any size. Non-square sizes crop the square design from its center.
    public func render(pixelSize: CGSize) -> CGImage? {
        guard let ctx = makeContext(pixelSize, opaque: true) else { return nil }
        let w = CGFloat(ctx.width), h = CGFloat(ctx.height), side = max(w, h)
        ctx.translateBy(x: (w - side) / 2, y: (h + side) / 2)
        ctx.scaleBy(x: side, y: -side)
        draw(ctx)
        return ctx.makeImage()
    }
}

/// Rights-free artwork drawn in code, so the app ships no stock photos.
public enum SampleArt {
    /// Every built-in piece, in display order.
    public static let all: [SampleArtwork] = [
        SampleArtwork(id: "sunset", title: String(localized: "Sunset hills"), draw: sunset),
        SampleArtwork(id: "ridges", title: String(localized: "Dusk ridges"), draw: ridges),
        SampleArtwork(id: "aurora", title: String(localized: "Aurora"), draw: aurora),
        SampleArtwork(id: "rings", title: String(localized: "Color rings"), draw: rings),
        SampleArtwork(id: "terrazzo", title: String(localized: "Terrazzo"), draw: terrazzo),
        SampleArtwork(id: "bubbles", title: String(localized: "Bubbles"), draw: bubbles),
        SampleArtwork(id: "opart", title: String(localized: "Op art"), draw: opArt),
        SampleArtwork(id: "planet", title: String(localized: "Ringed planet"), draw: planet),
        SampleArtwork(id: "waves", title: String(localized: "Ocean waves"), draw: waves),
        SampleArtwork(id: "balloon", title: String(localized: "Hot-air balloon"), draw: balloon),
        SampleArtwork(id: "rainbow", title: String(localized: "Rainbow"), draw: rainbow),
        SampleArtwork(id: "flower", title: String(localized: "Flower"), draw: flower),
    ]

    /// Looks a piece up by id.
    public static func artwork(id: String) -> SampleArtwork? {
        all.first { $0.id == id }
    }

    // MARK: - Pieces

    @Sendable private static func sunset(_ c: CGContext) {
        c.wash([0x2B1055, 0x7A2A6B, 0xE8554E, 0xFFB347, 0xFFE08A], in: CGRect(x: 0, y: 0, width: 1, height: 0.74))
        c.glow(0xFFE9A8, alpha: 0.6, at: CGPoint(x: 0.5, y: 0.6), radius: 0.42)
        c.disc(0.5, 0.6, 0.13, color(0xFFF3C4))
        c.below(color(0x8A3B6B)) { 0.66 + 0.035 * sin($0 * 7 + 0.6) + 0.02 * sin($0 * 17) }
        c.below(color(0x5A2458)) { 0.76 + 0.045 * sin($0 * 5 + 2.2) + 0.015 * sin($0 * 13 + 1) }
        c.below(color(0x2C1238)) { 0.87 + 0.04 * sin($0 * 4 + 4.4) }
    }

    @Sendable private static func ridges(_ c: CGContext) {
        var rng = SplitMix64(seed: 11)
        c.wash([0x1B2A5B, 0x5B4B8A, 0xF29E8E, 0xFFD6A5], in: CGRect(x: 0, y: 0, width: 1, height: 0.7))
        c.glow(0xFFF6E0, alpha: 0.45, at: CGPoint(x: 0.74, y: 0.2), radius: 0.2)
        c.disc(0.74, 0.2, 0.055, color(0xFFF6E0))
        let shades: [UInt32] = [0xC98DA0, 0x9A6A95, 0x6B4A82, 0x40305F, 0x1A1436]
        for (i, shade) in shades.enumerated() {
            let base = 0.5 + 0.11 * CGFloat(i), height = 0.13 - 0.012 * CGFloat(i)
            let f1 = rng.range(2.2, 3.4), p1 = rng.unit(), f2 = rng.range(5, 8), p2 = rng.unit()
            // One minus the absolute sine gives sharp peaks and round valleys.
            c.below(color(shade), steps: 160) { x in
                base - height * CGFloat(0.7 * (1 - abs(sin(.pi * (f1 * Double(x) + p1)))) + 0.3 * (1 - abs(sin(.pi * (f2 * Double(x) + p2)))))
            }
        }
    }

    @Sendable private static func aurora(_ c: CGContext) {
        var rng = SplitMix64(seed: 23)
        c.wash([0x050B26, 0x0B1E44, 0x14365A])
        for _ in 0..<80 {
            c.disc(CGFloat(rng.unit()), CGFloat(rng.range(0, 0.8)), CGFloat(rng.range(0.0015, 0.004)), color(0xFFFFFF, CGFloat(rng.range(0.4, 1))))
        }
        // Each curtain is a run of thin vertical streaks, bright at the foot and fading upward.
        let curtains: [(hex: UInt32, y: Double, tall: Double, f: Double, p: Double)] = [
            (0x7B5CFF, 0.42, 0.34, 1.3, 0.2), (0x2EE6A6, 0.55, 0.4, 1.9, 1.7), (0x9BFF7A, 0.68, 0.3, 2.6, 3.1),
        ]
        let streaks = 256
        for curtain in curtains {
            guard let fade = CGGradient(colorsSpace: sRGB, colors: [color(curtain.hex, 0), color(curtain.hex, 0.75)] as CFArray, locations: nil) else { continue }
            for i in 0..<streaks {
                let x = Double(i) / Double(streaks)
                let foot = curtain.y + 0.07 * sin(2 * .pi * curtain.f * x + curtain.p) + 0.03 * sin(2 * .pi * 4.3 * x + curtain.p)
                let tall = curtain.tall * (0.75 + 0.25 * sin(2 * .pi * 3.1 * x + curtain.p * 2))
                c.saveGState()
                c.clip(to: CGRect(x: x, y: foot - tall, width: 1.0 / Double(streaks) + 0.001, height: tall))
                c.drawLinearGradient(fade, start: CGPoint(x: 0, y: foot - tall), end: CGPoint(x: 0, y: foot), options: [])
                c.restoreGState()
            }
        }
        // Snowy ground and a line of firs.
        c.below(color(0x0A1630)) { 0.9 + 0.02 * sin($0 * 5) }
        c.setFillColor(color(0x030712))
        var x = -0.02
        while x < 1.02 {
            let wide = rng.range(0.03, 0.06), tall = wide * rng.range(2.2, 3.4)
            c.move(to: CGPoint(x: x, y: 0.93))
            c.addLine(to: CGPoint(x: x + wide / 2, y: 0.93 - tall))
            c.addLine(to: CGPoint(x: x + wide, y: 0.93))
            c.fillPath()
            x += wide * 0.7
        }
        c.fill(CGRect(x: 0, y: 0.925, width: 1, height: 0.075))
    }

    @Sendable private static func rings(_ c: CGContext) {
        c.setFillColor(color(0x14213D))
        c.fill(unit)
        let palette: [UInt32] = [0xE63946, 0xF1FAEE, 0xA8DADC, 0x457B9D, 0x1D3557, 0xFFB703, 0xFB8500, 0x8ECAE6, 0x219EBC]
        for (i, hex) in palette.enumerated() {
            c.disc(0.42, 0.45, 0.72 - 0.078 * CGFloat(i), color(hex))
        }
        for (i, hex) in [0x14213D, 0xFFB703, 0xE63946, 0xF1FAEE, 0x1D3557].enumerated() {
            c.disc(0.82, 0.8, 0.17 - 0.034 * CGFloat(i), color(UInt32(hex)))
        }
    }

    @Sendable private static func terrazzo(_ c: CGContext) {
        var rng = SplitMix64(seed: 5)
        c.setFillColor(color(0xF3EAD9))
        c.fill(unit)
        let palette: [UInt32] = [0xE07A5F, 0x3D405B, 0x81B29A, 0xF2CC8F, 0xB56576, 0x6D597A, 0x264653]
        // A few big chips for broad color fields, then many small ones for detail.
        for i in 0..<96 {
            let radius = i < 9 ? rng.range(0.09, 0.15) : rng.range(0.018, 0.055)
            let cx = rng.unit(), cy = rng.unit(), turn = rng.unit() * 2 * .pi
            let corners = 5 + rng.below(3)
            for k in 0..<corners {
                let angle = turn + 2 * .pi * Double(k) / Double(corners), reach = radius * rng.range(0.6, 1)
                let point = CGPoint(x: cx + reach * cos(angle), y: cy + reach * sin(angle))
                if k == 0 { c.move(to: point) } else { c.addLine(to: point) }
            }
            c.setFillColor(color(palette[rng.below(palette.count)]))
            c.fillPath()
        }
    }

    @Sendable private static func bubbles(_ c: CGContext) {
        var rng = SplitMix64(seed: 42)
        c.wash([0x1A1040, 0x3A1C71, 0xD76D77, 0xFFAF7B])
        let palette: [UInt32] = [0x5EEAD4, 0xFDE68A, 0xF9A8D4, 0x93C5FD, 0xFFFFFF, 0xC4B5FD]
        for i in 0..<30 {
            let r = CGFloat(i < 6 ? rng.range(0.14, 0.22) : rng.range(0.04, 0.11))
            let x = CGFloat(rng.unit()), y = CGFloat(rng.unit())
            let hex = palette[rng.below(palette.count)]
            c.disc(x, y, r, color(hex, 0.5))
            c.setStrokeColor(color(hex, 0.9))
            c.setLineWidth(r * 0.08)
            c.strokeEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
            c.disc(x - r * 0.38, y - r * 0.4, r * 0.2, color(0xFFFFFF, 0.7))
        }
    }

    @Sendable private static func opArt(_ c: CGContext) {
        let n = 8, lens = CGRect(x: 0.2, y: 0.2, width: 0.6, height: 0.6)
        // Two passes of the same checkerboard: the second is color-swapped and clipped to a circle.
        for swapped in [false, true] {
            c.saveGState()
            if swapped {
                c.addEllipse(in: lens)
                c.clip()
            }
            for row in 0..<n {
                for col in 0..<n {
                    let t = CGFloat(row + col) / CGFloat(2 * n - 2)
                    let warm = mix(0xFFD166, 0xEF476F, t), cool = mix(0x073B4C, 0x118AB2, t)
                    c.setFillColor(((row + col) % 2 == 0) != swapped ? warm : cool)
                    c.fill(CGRect(x: CGFloat(col) / CGFloat(n), y: CGFloat(row) / CGFloat(n), width: 1 / CGFloat(n) + 0.001, height: 1 / CGFloat(n) + 0.001))
                }
            }
            c.restoreGState()
        }
        c.setStrokeColor(color(0xFFFFFF))
        c.setLineWidth(0.012)
        c.strokeEllipse(in: lens)
    }

    @Sendable private static func planet(_ c: CGContext) {
        var rng = SplitMix64(seed: 7)
        c.wash([0x070720, 0x1B1040, 0x2A1458])
        c.glow(0x7B2CBF, alpha: 0.5, at: CGPoint(x: 0.22, y: 0.25), radius: 0.4)
        c.glow(0x1D7EA8, alpha: 0.35, at: CGPoint(x: 0.85, y: 0.85), radius: 0.35)
        for _ in 0..<130 {
            c.disc(CGFloat(rng.unit()), CGFloat(rng.unit()), CGFloat(rng.range(0.0015, 0.0045)), color(0xFFFFFF, CGFloat(rng.range(0.35, 1))))
        }
        c.translateBy(x: 0.5, y: 0.52)
        c.rotate(by: -0.38)
        let ring = CGRect(x: -0.4, y: -0.1, width: 0.8, height: 0.2), body = CGRect(x: -0.22, y: -0.22, width: 0.44, height: 0.44)
        func strokeRing() {
            c.setLineWidth(0.05)
            c.setStrokeColor(color(0xF2D9A0, 0.95))
            c.strokeEllipse(in: ring)
            c.setLineWidth(0.012)
            c.setStrokeColor(color(0xB98B4E))
            c.strokeEllipse(in: ring)
        }
        strokeRing()
        // The globe: bands, then a shadow on the far side.
        c.saveGState()
        c.addEllipse(in: body)
        c.clip()
        let bands: [UInt32] = [0xE76F51, 0xF4A261, 0xE9C46A, 0xF4A261, 0xD9825B, 0xE9C46A, 0xC8553D]
        for (i, hex) in bands.enumerated() {
            c.setFillColor(color(hex))
            c.fill(CGRect(x: -0.22, y: -0.22 + 0.44 * CGFloat(i) / CGFloat(bands.count), width: 0.44, height: 0.44 / CGFloat(bands.count) + 0.002))
        }
        if let shade = CGGradient(colorsSpace: sRGB, colors: [color(0x000000, 0), color(0x1B1040, 0.75)] as CFArray, locations: [0.55, 1]) {
            c.drawRadialGradient(shade, startCenter: CGPoint(x: -0.09, y: -0.09), startRadius: 0, endCenter: CGPoint(x: -0.09, y: -0.09), endRadius: 0.36, options: .drawsAfterEndLocation)
        }
        c.restoreGState()
        // Redraw the near half of the ring over the globe.
        c.clip(to: CGRect(x: -0.5, y: 0, width: 1, height: 0.5))
        strokeRing()
    }

    @Sendable private static func waves(_ c: CGContext) {
        c.wash([0x7CC6F2, 0xFFE9B8], in: CGRect(x: 0, y: 0, width: 1, height: 0.5))
        c.glow(0xFFF7D6, alpha: 0.7, at: CGPoint(x: 0.74, y: 0.22), radius: 0.3)
        c.disc(0.74, 0.22, 0.085, color(0xFFF9E3))
        let layers = 6
        for i in 0..<layers {
            let t = CGFloat(i) / CGFloat(layers - 1)
            let base = 0.42 + 0.105 * CGFloat(i), swell = 0.016 + 0.014 * t
            let crest: (CGFloat) -> CGFloat = { base + swell * sin($0 * (15 - 6 * t) + CGFloat(i) * 1.9) }
            c.below(mix(0x6FD3F2, 0x0B3C5D, t), crest)
            // A pale foam line along each crest.
            c.setStrokeColor(color(0xFFFFFF, 0.55))
            c.setLineWidth(0.006 + 0.004 * t)
            c.curve(crest)
            c.strokePath()
        }
    }

    @Sendable private static func balloon(_ c: CGContext) {
        c.wash([0x4FACFE, 0xBDEBFF, 0xFFF6E5])
        c.cloud(0.2, 0.26, 0.11)
        c.cloud(0.83, 0.5, 0.09)
        c.cloud(0.12, 0.66, 0.07)
        c.below(color(0x8FD28F)) { 0.86 + 0.03 * sin($0 * 6 + 1) }
        c.below(color(0x4E9F5B)) { 0.93 + 0.025 * sin($0 * 4 + 3) }
        // Ropes, then the basket.
        c.setStrokeColor(color(0x6B4423))
        c.setLineWidth(0.006)
        for dx in [-0.045, 0.045] as [CGFloat] {
            c.move(to: CGPoint(x: 0.5 + dx * 1.2, y: 0.62))
            c.addLine(to: CGPoint(x: 0.5 + dx * 0.8, y: 0.73))
        }
        c.strokePath()
        c.setFillColor(color(0x8D5524))
        c.addPath(CGPath(roundedRect: CGRect(x: 0.455, y: 0.725, width: 0.09, height: 0.065), cornerWidth: 0.012, cornerHeight: 0.012, transform: nil))
        c.fillPath()
        // The envelope: a teardrop clipped around nested ellipses, which read as curved gores.
        let envelope = CGMutablePath()
        envelope.move(to: CGPoint(x: 0.445, y: 0.64))
        envelope.addCurve(to: CGPoint(x: 0.5, y: 0.1), control1: CGPoint(x: 0.16, y: 0.46), control2: CGPoint(x: 0.2, y: 0.1))
        envelope.addCurve(to: CGPoint(x: 0.555, y: 0.64), control1: CGPoint(x: 0.8, y: 0.1), control2: CGPoint(x: 0.84, y: 0.46))
        envelope.closeSubpath()
        c.saveGState()
        c.addPath(envelope)
        c.clip()
        for (i, hex) in [0xE63946, 0xFFD166, 0xF77F00, 0xFFD166, 0xE63946].enumerated() {
            let half = 0.3 * (1 - CGFloat(i) / 5)
            c.setFillColor(color(UInt32(hex)))
            c.fillEllipse(in: CGRect(x: 0.5 - half, y: 0.02, width: 2 * half, height: 0.72))
        }
        c.glow(0xFFFFFF, alpha: 0.35, at: CGPoint(x: 0.4, y: 0.25), radius: 0.2)
        c.restoreGState()
    }

    @Sendable private static func rainbow(_ c: CGContext) {
        c.wash([0x5AB9FF, 0xD6F0FF])
        let center = CGPoint(x: 0.5, y: 0.8), band: CGFloat = 0.04
        c.setLineWidth(band + 0.002)
        for (i, hex) in [0xE63946, 0xF77F00, 0xFFD166, 0x52B788, 0x4895EF, 0x5E60CE, 0x9D4EDD].enumerated() {
            c.setStrokeColor(color(UInt32(hex)))
            // Angles from pi to 2 pi sweep over the top because y points down.
            c.addArc(center: center, radius: 0.44 - band * CGFloat(i), startAngle: .pi, endAngle: 2 * .pi, clockwise: false)
            c.strokePath()
        }
        c.below(color(0x74C69D)) { 0.86 + 0.03 * sin($0 * 5 + 0.5) }
        c.cloud(0.12, 0.82, 0.13)
        c.cloud(0.88, 0.82, 0.13)
        c.cloud(0.62, 0.16, 0.07)
    }

    @Sendable private static func flower(_ c: CGContext) {
        var rng = SplitMix64(seed: 3)
        c.wash([0x9BE7D8, 0xE9F7CA])
        let heart = CGPoint(x: 0.5, y: 0.4)
        c.setStrokeColor(color(0x3A7D44))
        c.setLineWidth(0.035)
        c.setLineCap(.round)
        c.move(to: heart)
        c.addQuadCurve(to: CGPoint(x: 0.47, y: 1.02), control: CGPoint(x: 0.56, y: 0.75))
        c.strokePath()
        /// A petal or leaf: an ellipse pushed `offset` out from `origin` along `angle`.
        func petal(at origin: CGPoint, angle: CGFloat, offset: CGFloat, length: CGFloat, width: CGFloat, _ fill: CGColor) {
            c.saveGState()
            c.translateBy(x: origin.x, y: origin.y)
            c.rotate(by: angle)
            c.setFillColor(fill)
            c.fillEllipse(in: CGRect(x: offset - length / 2, y: -width / 2, width: length, height: width))
            c.restoreGState()
        }
        petal(at: CGPoint(x: 0.53, y: 0.74), angle: -0.5, offset: 0.1, length: 0.2, width: 0.08, color(0x4CAF50))
        petal(at: CGPoint(x: 0.52, y: 0.84), angle: .pi + 0.45, offset: 0.09, length: 0.18, width: 0.075, color(0x66BB6A))
        for i in 0..<10 {
            petal(at: heart, angle: CGFloat(i) * .pi / 5, offset: 0.19, length: 0.26, width: 0.13, color(i % 2 == 0 ? 0xFF5C8A : 0xFF85A1))
        }
        for i in 0..<10 {
            petal(at: heart, angle: (CGFloat(i) + 0.5) * .pi / 5, offset: 0.12, length: 0.16, width: 0.08, color(0xFFC2D1))
        }
        c.disc(heart.x, heart.y, 0.085, color(0xFFC75F))
        for _ in 0..<26 {
            let angle = rng.unit() * 2 * .pi, reach = 0.07 * rng.unit().squareRoot()
            c.disc(heart.x + CGFloat(reach * cos(angle)), heart.y + CGFloat(reach * sin(angle)), 0.007, color(0xE8871E))
        }
    }
}

// MARK: - Drawing helpers

private let unit = CGRect(x: 0, y: 0, width: 1, height: 1)

private func color(_ hex: UInt32, _ alpha: CGFloat = 1) -> CGColor {
    CGColor(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: alpha)
}

/// Linear blend of two hex colors.
private func mix(_ a: UInt32, _ b: UInt32, _ t: CGFloat) -> CGColor {
    func channel(_ shift: UInt32) -> CGFloat {
        (CGFloat((a >> shift) & 0xFF) * (1 - t) + CGFloat((b >> shift) & 0xFF) * t) / 255
    }
    return CGColor(srgbRed: channel(16), green: channel(8), blue: channel(0), alpha: 1)
}

private extension CGContext {
    /// Fills `rect` with a top-to-bottom gradient.
    func wash(_ hexes: [UInt32], in rect: CGRect = unit) {
        guard let gradient = CGGradient(colorsSpace: sRGB, colors: hexes.map { color($0) } as CFArray, locations: nil) else { return }
        saveGState()
        clip(to: rect)
        drawLinearGradient(gradient, start: CGPoint(x: 0, y: rect.minY), end: CGPoint(x: 0, y: rect.maxY), options: [])
        restoreGState()
    }

    /// A radial glow that fades to transparent at `radius`.
    func glow(_ hex: UInt32, alpha: CGFloat, at center: CGPoint, radius: CGFloat) {
        guard let gradient = CGGradient(colorsSpace: sRGB, colors: [color(hex, alpha), color(hex, 0)] as CFArray, locations: nil) else { return }
        drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: radius, options: [])
    }

    func disc(_ x: CGFloat, _ y: CGFloat, _ r: CGFloat, _ fill: CGColor) {
        setFillColor(fill)
        fillEllipse(in: CGRect(x: x - r, y: y - r, width: 2 * r, height: 2 * r))
    }

    /// Adds the curve y = f(x) across the unit square to the current path.
    func curve(steps: Int = 96, _ f: (CGFloat) -> CGFloat) {
        move(to: CGPoint(x: 0, y: f(0)))
        for i in 1...steps {
            let x = CGFloat(i) / CGFloat(steps)
            addLine(to: CGPoint(x: x, y: f(x)))
        }
    }

    /// Fills everything under the curve y = f(x), down to the bottom edge.
    func below(_ fill: CGColor, steps: Int = 96, _ f: (CGFloat) -> CGFloat) {
        curve(steps: steps, f)
        addLine(to: CGPoint(x: 1, y: 1))
        addLine(to: CGPoint(x: 0, y: 1))
        setFillColor(fill)
        fillPath()
    }

    /// A puffy white cloud about `size` wide, centered near (x, y).
    func cloud(_ x: CGFloat, _ y: CGFloat, _ size: CGFloat) {
        let white = color(0xFFFFFF)
        disc(x - size * 0.5, y + size * 0.1, size * 0.32, white)
        disc(x - size * 0.1, y - size * 0.15, size * 0.42, white)
        disc(x + size * 0.4, y + size * 0.05, size * 0.36, white)
        fill(CGRect(x: x - size * 0.5, y: y + size * 0.1, width: size * 0.9, height: size * 0.32))
    }
}
