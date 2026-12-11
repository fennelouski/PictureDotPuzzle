import CoreGraphics

/// Colors that summarize an image.
public struct Palette: Codable, Sendable, Equatable {
    /// Mean color of the visible pixels.
    public var average: RGB
    /// One to five visually distinct colors, most common first.
    public var dominant: [RGB]
    /// The most saturated color that covers at least 1% of the image. Nil for muted images.
    public var vibrant: RGB?
    /// True when the average color is clearly dark.
    public var isDark: Bool

    public init(average: RGB, dominant: [RGB], vibrant: RGB?, isDark: Bool) {
        self.average = average
        self.dominant = dominant
        self.vibrant = vibrant
        self.isDark = isDark
    }

    /// Extracts a palette from a 48 x 48 downsample of `image`. Deterministic. Transparent pixels are ignored.
    public static func extract(from image: CGImage) -> Palette {
        let gray = RGB(r: 0.5, g: 0.5, b: 0.5)
        let empty = Palette(average: gray, dominant: [gray], vibrant: nil, isDark: false)
        guard let pixels = ImageLoader.rgbaBytes(image, width: 48, height: 48) else { return empty }

        // Histogram with 4 bits per channel.
        var counts = [Int](repeating: 0, count: 4096)
        var sums = [SIMD3<Double>](repeating: .zero, count: 4096)
        var total = SIMD3<Double>.zero
        var visible = 0
        for i in stride(from: 0, to: pixels.count, by: 4) where pixels[i + 3] >= 32 {
            let premultiplied = SIMD3(Double(pixels[i]), Double(pixels[i + 1]), Double(pixels[i + 2]))
            let color = (premultiplied / Double(pixels[i + 3])).clamped(lowerBound: .zero, upperBound: .one)
            let bin = Int(color.x * 15.99) << 8 | Int(color.y * 15.99) << 4 | Int(color.z * 15.99)
            counts[bin] += 1
            sums[bin] += color
            total += color
            visible += 1
        }
        guard visible > 0 else { return empty }

        // Bins, largest first, either join the nearest cluster or seed a new one.
        func distance(_ a: SIMD3<Double>, _ b: SIMD3<Double>) -> Double { ((a - b) * (a - b)).sum().squareRoot() }
        var clusters: [(seed: SIMD3<Double>, sum: SIMD3<Double>, count: Int)] = []
        let bins = counts.indices.filter { counts[$0] > 0 }.sorted { (counts[$0], $1) > (counts[$1], $0) }
        for bin in bins {
            let mean = sums[bin] / Double(counts[bin])
            let nearest = clusters.indices.min { distance(clusters[$0].seed, mean) < distance(clusters[$1].seed, mean) }
            if let nearest, distance(clusters[nearest].seed, mean) < 0.25 {
                clusters[nearest].sum += sums[bin]
                clusters[nearest].count += counts[bin]
            } else {
                clusters.append((mean, sums[bin], counts[bin]))
            }
        }

        func rgb(_ v: SIMD3<Double>) -> RGB { RGB(r: v.x, g: v.y, b: v.z) }
        func chroma(_ c: RGB) -> Double { c.saturation * c.brightness }
        let ranked = clusters.enumerated()
            .sorted { ($0.element.count, $1.offset) > ($1.element.count, $0.offset) }
            .map { (color: rgb($0.element.sum / Double($0.element.count)), share: Double($0.element.count) / Double(visible)) }
        let dominant = ranked.enumerated().filter { $0.offset == 0 || $0.element.share >= 0.03 }.prefix(5).map(\.element.color)
        let vibrant = ranked.filter { $0.share >= 0.01 && chroma($0.color) >= 0.25 }
            .min { chroma($0.color) > chroma($1.color) }?.color
        let average = rgb(total / Double(visible))
        return Palette(average: average, dominant: dominant, vibrant: vibrant, isDark: average.luminance < 0.35)
    }
}
