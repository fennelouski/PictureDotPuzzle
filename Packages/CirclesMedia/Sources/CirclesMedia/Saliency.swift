import Accelerate
import CoreGraphics
import CoreVideo
import Foundation
import Vision

/// Where the interesting parts of an image are. All calls run Vision synchronously, so keep them off the main thread.
public enum Saliency {
    /// Lowest value a weight map holds, so no cell is ever starved.
    public static let floor: Float = 0.05

    /// Attention weights on a grid: row-major, top-left origin, values `floor`...1, length `columns * rows`.
    /// Falls back to `centerWeightMap` when Vision fails or sees nothing.
    public static func weightMap(for image: CGImage, columns: Int, rows: Int) -> [Float] {
        guard columns > 0, rows > 0 else { return [] }
        guard let heat = heatMap(for: image),
              var map = resampled(heat.values, width: heat.width, height: heat.height, toWidth: columns, toHeight: rows),
              let peak = map.max(), peak > 0.001 else { return centerWeightMap(columns: columns, rows: rows) }
        for i in map.indices { map[i] = floor + (1 - floor) * unit(map[i] / peak) }
        return map
    }

    /// A gaussian bump centered on the grid, in the same layout and range as `weightMap`.
    public static func centerWeightMap(columns: Int, rows: Int) -> [Float] {
        guard columns > 0, rows > 0 else { return [] }
        var map = [Float](repeating: 0, count: columns * rows)
        for y in 0..<rows {
            for x in 0..<columns {
                let dx = (Float(x) + 0.5) / Float(columns) - 0.5
                let dy = (Float(y) + 0.5) / Float(rows) - 0.5
                map[y * columns + x] = floor + (1 - floor) * exp(-(dx * dx + dy * dy) / 0.125)  // sigma 0.25
            }
        }
        return map
    }

    /// The point to keep in frame, in unit coordinates with a top-left origin: the area-weighted center of the
    /// faces if there are any, else the centroid of the most salient region, else (0.5, 0.5).
    public static func focusPoint(for image: CGImage) -> CGPoint {
        let faces = faceRects(for: image)
        let faceArea = faces.reduce(0) { $0 + $1.width * $1.height }
        if faceArea > 0 {
            return CGPoint(x: faces.reduce(0) { $0 + $1.midX * $1.width * $1.height } / faceArea,
                           y: faces.reduce(0) { $0 + $1.midY * $1.width * $1.height } / faceArea)
        }
        guard let heat = heatMap(for: image), let peak = heat.values.max(), peak > 0.001 else {
            return CGPoint(x: 0.5, y: 0.5)
        }
        var sumX: Float = 0, sumY: Float = 0, sum: Float = 0
        for y in 0..<heat.height {
            for x in 0..<heat.width {
                let value = heat.values[y * heat.width + x]
                guard value >= peak / 2 else { continue }
                sum += value
                sumX += value * (Float(x) + 0.5)
                sumY += value * (Float(y) + 0.5)
            }
        }
        return CGPoint(x: CGFloat(sumX / sum / Float(heat.width)), y: CGFloat(sumY / sum / Float(heat.height)))
    }

    /// Detected faces in unit coordinates with a top-left origin, largest first. Empty on failure.
    public static func faceRects(for image: CGImage) -> [CGRect] {
        let request = VNDetectFaceRectanglesRequest()
        guard (try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])) != nil else { return [] }
        return (request.results ?? []).map { topLeftRect($0.boundingBox) }
            .filter { !$0.isEmpty }
            .sorted { $0.width * $0.height > $1.width * $1.height }
    }

    /// Converts a Vision normalized rect (bottom-left origin) to a top-left origin, clipped to the unit square.
    static func topLeftRect(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: 1 - rect.maxY, width: rect.width, height: rect.height)
            .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
    }

    /// Vision's attention heat map, row-major with the top row first. Nil when Vision is unavailable.
    static func heatMap(for image: CGImage) -> (values: [Float], width: Int, height: Int)? {
        let request = VNGenerateAttentionBasedSaliencyImageRequest()
        guard (try? VNImageRequestHandler(cgImage: image, options: [:]).perform([request])) != nil,
              let buffer = request.results?.first?.pixelBuffer,
              CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_OneComponent32Float else { return nil }
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        guard let base = CVPixelBufferGetBaseAddress(buffer), width > 0, height > 0, rowBytes >= width * 4 else {
            return nil
        }
        var values = [Float](repeating: 0, count: width * height)
        for y in 0..<height {
            let row = (base + y * rowBytes).assumingMemoryBound(to: Float.self)
            for x in 0..<width { values[y * width + x] = row[x] }
        }
        return (values, width, height)
    }
}

/// Clamps to 0...1. NaN becomes 0.
func unit(_ x: Float) -> Float { x > 0 ? min(x, 1) : 0 }

/// Resamples a row-major float grid to a new size with vImage. Nil on bad sizes.
func resampled(_ values: [Float], width: Int, height: Int, toWidth: Int, toHeight: Int) -> [Float]? {
    guard width > 0, height > 0, toWidth > 0, toHeight > 0, values.count == width * height else { return nil }
    var source = values
    var result = [Float](repeating: 0, count: toWidth * toHeight)
    let error = source.withUnsafeMutableBytes { src in
        result.withUnsafeMutableBytes { dst in
            var from = vImage_Buffer(data: src.baseAddress, height: vImagePixelCount(height),
                                     width: vImagePixelCount(width), rowBytes: width * 4)
            var to = vImage_Buffer(data: dst.baseAddress, height: vImagePixelCount(toHeight),
                                   width: vImagePixelCount(toWidth), rowBytes: toWidth * 4)
            return vImageScale_PlanarF(&from, &to, nil, vImage_Flags(kvImageNoFlags))
        }
    }
    return error == kvImageNoError ? result : nil
}
