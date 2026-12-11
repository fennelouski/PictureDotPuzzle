import Accelerate
import CoreVideo
import Foundation
import ImageIO

/// Reads the depth map that portrait photos carry.
public enum DepthMap {
    /// Maps with a longer side than this are ignored. Real ones are under 1024.
    static let maxSide = 2048

    /// Nearness on a grid: row-major, top-left origin, upright (EXIF orientation applied), 1 = nearest and
    /// 0 = farthest, length `columns * rows`. Nil when the file has no usable depth or disparity data.
    public static func weightMap(fromImageData data: Data, columns: Int, rows: Int) -> [Float]? {
        guard columns > 0, rows > 0, let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0 else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        for type in declaredTypes(in: source) {
            guard let info = CGImageSourceCopyAuxiliaryDataInfoAtIndex(source, 0, type) as? [CFString: Any],
                  let near = nearness(info) else { continue }
            // The map is stored unrotated like the photo, so resample to the stored layout, then turn it upright.
            let description = info[kCGImageAuxiliaryDataInfoDataDescription] as? [CFString: Any]
            let orientation = ((description?[kCGImagePropertyOrientation] ?? props?[kCGImagePropertyOrientation])
                as? NSNumber)?.intValue ?? 1
            let turned = (5...8).contains(orientation)
            let width = turned ? rows : columns, height = turned ? columns : rows
            guard let grid = resampled(near.values, width: near.width, height: near.height,
                                       toWidth: width, toHeight: height) else { continue }
            return oriented(grid.map(unit), width: width, height: height, orientation: orientation)
        }
        return nil
    }

    /// The disparity and depth maps the file header declares for its first image, disparity first.
    /// Reading the header decodes nothing, so maps declaring an absurd size are dropped before ImageIO allocates them.
    static func declaredTypes(in source: CGImageSource) -> [CFString] {
        let file = CGImageSourceCopyProperties(source, nil) as? [CFString: Any]
        let contents = file?[kCGImagePropertyFileContentsDictionary] as? [CFString: Any]
        let first = (contents?[kCGImagePropertyImages] as? [[CFString: Any]])?.first
        let declared = first?[kCGImagePropertyAuxiliaryData] as? [[CFString: Any]] ?? []
        func side(_ value: Any?) -> Bool { (1...maxSide).contains((value as? NSNumber)?.intValue ?? 0) }
        return [kCGImageAuxiliaryDataTypeDisparity, kCGImageAuxiliaryDataTypeDepth].filter { type in
            declared.contains {
                $0[kCGImagePropertyAuxiliaryDataType] as? String == type as String
                    && side($0[kCGImagePropertyWidth]) && side($0[kCGImagePropertyHeight])
            }
        }
    }

    /// Decodes an auxiliary data dictionary into values where 1 is nearest and 0 is farthest.
    static func nearness(_ info: [CFString: Any]) -> (values: [Float], width: Int, height: Int)? {
        guard let data = info[kCGImageAuxiliaryDataInfoData] as? Data,
              let description = info[kCGImageAuxiliaryDataInfoDataDescription] as? [CFString: Any],
              let width = (description[kCGImagePropertyWidth] as? NSNumber)?.intValue,
              let height = (description[kCGImagePropertyHeight] as? NSNumber)?.intValue,
              let rowBytes = (description[kCGImagePropertyBytesPerRow] as? NSNumber)?.intValue,
              let format = (description[kCGImagePropertyPixelFormat] as? NSNumber)?.uint32Value,
              (1...maxSide).contains(width), (1...maxSide).contains(height) else { return nil }
        let isHalf = format == kCVPixelFormatType_DisparityFloat16 || format == kCVPixelFormatType_DepthFloat16
        let isDepth = format == kCVPixelFormatType_DepthFloat16 || format == kCVPixelFormatType_DepthFloat32
        guard isHalf || isDepth || format == kCVPixelFormatType_DisparityFloat32 else { return nil }
        let pixelBytes = isHalf ? 2 : 4
        guard (width * pixelBytes...65536).contains(rowBytes),
              data.count >= rowBytes * (height - 1) + width * pixelBytes else { return nil }

        var values = [Float](repeating: 0, count: width * height)
        let error = data.withUnsafeBytes { raw in
            values.withUnsafeMutableBytes { out in
                var from = vImage_Buffer(data: UnsafeMutableRawPointer(mutating: raw.baseAddress),
                                         height: vImagePixelCount(height), width: vImagePixelCount(width),
                                         rowBytes: rowBytes)
                var to = vImage_Buffer(data: out.baseAddress, height: vImagePixelCount(height),
                                       width: vImagePixelCount(width), rowBytes: width * 4)
                return isHalf ? vImageConvert_Planar16FtoPlanarF(&from, &to, 0) : vImageCopyBuffer(&from, &to, 4, 0)
            }
        }
        guard error == kvImageNoError else { return nil }

        // Depth is meters, disparity is 1/meters. Work in disparity so bigger means nearer.
        if isDepth { for i in values.indices { values[i] = 1 / values[i] } }
        // ponytail: plain min/max stretch. Clip to percentiles if one stray near pixel flattens real maps.
        var low = Float.infinity, high = -Float.infinity
        for value in values where value.isFinite && value >= 0 {
            low = min(low, value)
            high = max(high, value)
        }
        guard high > low else { return nil }
        for i in values.indices {
            // Holes (NaN, infinite or negative values) count as far away.
            values[i] = values[i].isFinite && values[i] >= 0 ? (values[i] - low) / (high - low) : 0
        }
        return (values, width, height)
    }

    /// Turns a row-major grid stored as `width` x `height` upright for an EXIF orientation (1...8).
    /// Orientations 5...8 swap the sides, so the result is `height` wide.
    static func oriented(_ grid: [Float], width w: Int, height h: Int, orientation: Int) -> [Float] {
        guard (2...8).contains(orientation), grid.count == w * h else { return grid }
        let outWidth = orientation >= 5 ? h : w, outHeight = orientation >= 5 ? w : h
        var out = [Float](repeating: 0, count: grid.count)
        for y in 0..<outHeight {
            for x in 0..<outWidth {
                let column: Int, row: Int
                switch orientation {
                case 2: (column, row) = (w - 1 - x, y)
                case 3: (column, row) = (w - 1 - x, h - 1 - y)
                case 4: (column, row) = (x, h - 1 - y)
                case 5: (column, row) = (y, x)
                case 6: (column, row) = (y, h - 1 - x)
                case 7: (column, row) = (w - 1 - y, h - 1 - x)
                default: (column, row) = (w - 1 - y, x)
                }
                out[y * outWidth + x] = grid[row * w + column]
            }
        }
        return out
    }
}
