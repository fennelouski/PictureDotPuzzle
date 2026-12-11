import CoreGraphics

/// Small deterministic generator. Game seeds and the daily set must give the same
/// result on every OS version, so nothing here goes through the standard library's
/// random API, whose algorithms are not guaranteed stable.
struct SplitMix64 {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    /// Uniform in 0..<1.
    mutating func unit() -> Double { Double(next() >> 11) * 0x1p-53 }

    /// Uniform in lo..<hi.
    mutating func range(_ lo: Double, _ hi: Double) -> Double { lo + (hi - lo) * unit() }

    /// Uniform in 0..<n. `n` must be positive.
    mutating func below(_ n: Int) -> Int { Int(next().multipliedFullWidth(by: UInt64(n)).high) }

    /// Fisher-Yates shuffle.
    mutating func shuffled<T>(_ items: [T]) -> [T] {
        var a = items
        for i in stride(from: a.count - 1, to: 0, by: -1) { a.swapAt(i, below(i + 1)) }
        return a
    }
}

let sRGB = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

/// Largest canvas side this package will allocate.
let maxCanvasSide: CGFloat = 8192

/// An 8-bit RGBA sRGB bitmap context with the origin at the bottom left.
/// Returns nil for sizes that are not finite, below one pixel or above `maxCanvasSide`.
func makeContext(_ pixelSize: CGSize, opaque: Bool) -> CGContext? {
    guard pixelSize.width >= 1, pixelSize.height >= 1,
          pixelSize.width <= maxCanvasSide, pixelSize.height <= maxCanvasSide else { return nil }
    let alpha: CGImageAlphaInfo = opaque ? .noneSkipLast : .premultipliedLast
    return CGContext(data: nil, width: Int(pixelSize.width.rounded()), height: Int(pixelSize.height.rounded()),
                     bitsPerComponent: 8, bytesPerRow: 0, space: sRGB, bitmapInfo: alpha.rawValue)
}

/// An sRGB color from a triple in 0...1. Missing or out-of-range components are clamped, so decoded data cannot crash it.
func cgColor(_ rgb: [Double], alpha: CGFloat = 1) -> CGColor {
    func part(_ i: Int) -> CGFloat { i < rgb.count && rgb[i].isFinite ? CGFloat(min(max(rgb[i], 0), 1)) : 0 }
    return CGColor(srgbRed: part(0), green: part(1), blue: part(2), alpha: alpha)
}
