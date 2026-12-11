import CirclesCore
import CoreGraphics
import CoreVideo
import Foundation
import Metal
import simd

/// Everything that can change from one frame to the next.
public struct FrameState: Sendable {
    /// Scene clock in seconds; compared with each dot's `birth`.
    public var time: Float = 0
    /// Where the canvas is drawn, in target pixels with the origin at the top-left. Its proportions
    /// should match the grid's so dots stay round.
    public var canvasRect: CGRect = .zero
    public var style = RenderStyle()
    /// sRGB color behind the dots (ignored where `style.backdrop == .blur` paints the blurred picture).
    public var background = SIMD3<Float>(0.07, 0.07, 0.08)
    /// Seconds a new dot takes to spring into place. 0 disables the animation (Reduce Motion).
    public var popDuration: Float = 0.38
    /// Dots deeper than this level draw as their ancestor. Fractions blend between levels, which is
    /// how a finished picture folds back into big dots for a transition. Use `.infinity` for no clamp.
    public var depthClamp: Float = .infinity
    /// Cross-fade between picture slots: 0 shows A, 1 shows B.
    public var mix: Float = 0
    /// Opacity of the real picture drawn over the dots (the finished reveal, or a peek).
    public var photoAlpha: Float = 0

    public init() {}
}

/// Draws a `QuadTree` with instanced quads. One renderer serves one tree and one thread at a time.
public final class DotRenderer {
    public enum Slot: Sendable { case a, b }

    /// The pixel format of every render target (views and export frames).
    public static let targetPixelFormat: MTLPixelFormat = .bgra8Unorm_srgb
    /// Longest side of a picture texture.
    public static let maxTextureSide = 2048

    public let device: MTLDevice
    public let commandQueue: MTLCommandQueue

    private let library: MTLLibrary
    private var dotPipelines: [MTLPixelFormat.RawValue: MTLRenderPipelineState] = [:]
    private var photoPipelines: [MTLPixelFormat.RawValue: MTLRenderPipelineState] = [:]
    private let nearestSampler: MTLSamplerState
    private let smoothSampler: MTLSamplerState
    private let placeholder: MTLTexture

    private var instanceBuffer: MTLBuffer?
    private var instanceCapacity = 0
    private var instanceCount = 0

    private var textureA: MTLTexture?
    private var textureB: MTLTexture?
    private var staging: MTLTexture?
    private var grid = CanvasGrid(columns: 1, rows: 1, maxDepth: 0)

    /// Fails only when the device has no Metal support or the shaders do not compile.
    public init?(device: MTLDevice? = MTLCreateSystemDefaultDevice()) {
        guard let device, let queue = device.makeCommandQueue() else { return nil }
        let library: MTLLibrary
        do {
            library = try device.makeLibrary(source: shaderSource, options: nil)
        } catch {
            assertionFailure("Circles shaders failed to compile: \(error)")
            return nil
        }
        self.device = device
        self.commandQueue = queue
        self.library = library

        let nearest = MTLSamplerDescriptor()
        nearest.minFilter = .nearest
        nearest.magFilter = .nearest
        nearest.mipFilter = .nearest
        nearest.sAddressMode = .clampToEdge
        nearest.tAddressMode = .clampToEdge
        let smooth = MTLSamplerDescriptor()
        smooth.minFilter = .linear
        smooth.magFilter = .linear
        smooth.mipFilter = .linear
        smooth.sAddressMode = .clampToEdge
        smooth.tAddressMode = .clampToEdge
        let pixel = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm_srgb, width: 1, height: 1, mipmapped: false)
        guard let nearestSampler = device.makeSamplerState(descriptor: nearest),
              let smoothSampler = device.makeSamplerState(descriptor: smooth),
              let placeholder = device.makeTexture(descriptor: pixel) else { return nil }
        self.nearestSampler = nearestSampler
        self.smoothSampler = smoothSampler
        var gray: [UInt8] = [96, 96, 104, 255]
        placeholder.replace(region: MTLRegionMake2D(0, 0, 1, 1), mipmapLevel: 0, withBytes: &gray, bytesPerRow: 4)
        self.placeholder = placeholder
    }

    // MARK: Pictures

    /// Texture size for a grid: every root cell is a power-of-two block of texels, so each mip level
    /// holds the exact average color of the cells at one tree level.
    public static func textureSize(for grid: CanvasGrid) -> (width: Int, height: Int, rootLod: Int) {
        var lod = 0
        while (max(grid.columns, grid.rows) << (lod + 1)) <= maxTextureSide { lod += 1 }
        return (grid.columns << lod, grid.rows << lod, lod)
    }

    /// Loads a picture into a slot, cropped to fill the grid's proportions around `focus`
    /// (unit coordinates, origin top-left; nil centers the crop).
    @discardableResult
    public func setImage(_ image: CGImage, slot: Slot, grid: CanvasGrid, focus: CGPoint? = nil) -> Bool {
        self.grid = grid
        let size = Self.textureSize(for: grid)
        guard let texture = pictureTexture(slot: slot, width: size.width, height: size.height),
              let context = CGContext(data: nil, width: size.width, height: size.height, bitsPerComponent: 8,
                                      bytesPerRow: size.width * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
        context.setFillColor(CGColor(gray: 0.08, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: size.width, height: size.height))
        context.interpolationQuality = .high
        context.draw(image, in: Self.aspectFillRect(source: CGSize(width: image.width, height: image.height),
                                                     into: CGSize(width: size.width, height: size.height), focus: focus))
        guard let data = context.data else { return false }
        texture.replace(region: MTLRegionMake2D(0, 0, size.width, size.height), mipmapLevel: 0,
                        withBytes: data, bytesPerRow: context.bytesPerRow)
        generateMipmaps(texture)
        return true
    }

    /// Loads a video or camera frame (32BGRA) into a slot, cropped to fill the grid.
    @discardableResult
    public func setPixelBuffer(_ buffer: CVPixelBuffer, slot: Slot, grid: CanvasGrid) -> Bool {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA else { return false }
        self.grid = grid
        let width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer)
        guard width > 0, height > 0 else { return false }
        if staging?.width != width || staging?.height != height {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm_srgb, width: width,
                                                                      height: height, mipmapped: false)
            descriptor.usage = .shaderRead
            staging = device.makeTexture(descriptor: descriptor)
        }
        let size = Self.textureSize(for: grid)
        guard let staging, let texture = pictureTexture(slot: slot, width: size.width, height: size.height) else { return false }
        // ponytail: one CPU copy per frame (about 4 MB at 720p); switch to CVMetalTextureCache if profiling says so.
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return false }
        staging.replace(region: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0, withBytes: base,
                        bytesPerRow: CVPixelBufferGetBytesPerRow(buffer))

        // Resample on the GPU into mip 0, cropping to fill.
        let fill = Self.aspectFillRect(source: CGSize(width: width, height: height),
                                       into: CGSize(width: size.width, height: size.height), focus: nil)
        let u0 = Float(-fill.minX / fill.width), v0 = Float(-fill.minY / fill.height)
        let u1 = Float((CGFloat(size.width) - fill.minX) / fill.width), v1 = Float((CGFloat(size.height) - fill.minY) / fill.height)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = texture
        pass.colorAttachments[0].loadAction = .dontCare
        pass.colorAttachments[0].storeAction = .store
        guard let pipeline = photoPipeline(for: texture.pixelFormat),
              let commands = commandQueue.makeCommandBuffer(),
              let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return false }
        var uniforms = PhotoUniforms(rect: SIMD4(0, 0, Float(size.width), Float(size.height)),
                                     uvRect: SIMD4(u0, v0, u1, v1),
                                     viewport: SIMD2(Float(size.width), Float(size.height)),
                                     lod: 0, alpha: 1, dim: 1, mixAB: 0)
        encoder.setRenderPipelineState(pipeline)
        encoder.setVertexBytes(&uniforms, length: MemoryLayout<PhotoUniforms>.stride, index: 0)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<PhotoUniforms>.stride, index: 0)
        encoder.setFragmentTexture(staging, index: 0)
        encoder.setFragmentTexture(staging, index: 1)
        encoder.setFragmentSamplerState(smoothSampler, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        if let blit = commands.makeBlitCommandEncoder() {
            blit.generateMipmaps(for: texture)
            blit.endEncoding()
        }
        commands.commit()
        return true
    }

    /// Makes B the current picture (A) after a transition. B keeps showing the same picture until replaced.
    public func promoteB() {
        guard textureB != nil else { return }
        swap(&textureA, &textureB)
    }

    public var hasPicture: Bool { textureA != nil }

    /// The rect that scales `source` to cover `into`, shifted toward `focus` as far as the edges allow.
    /// Coordinates have the origin at the bottom-left, as Core Graphics draws.
    static func aspectFillRect(source: CGSize, into target: CGSize, focus: CGPoint?) -> CGRect {
        guard source.width > 0, source.height > 0 else { return CGRect(origin: .zero, size: target) }
        let scale = max(target.width / source.width, target.height / source.height)
        let size = CGSize(width: source.width * scale, height: source.height * scale)
        let fx = focus?.x ?? 0.5, fy = 1 - (focus?.y ?? 0.5) // flip to bottom-left origin
        let x = min(0, max(target.width - size.width, target.width / 2 - fx * size.width))
        let y = min(0, max(target.height - size.height, target.height / 2 - fy * size.height))
        return CGRect(x: x, y: y, width: size.width, height: size.height)
    }

    private func pictureTexture(slot: Slot, width: Int, height: Int) -> MTLTexture? {
        let existing = slot == .a ? textureA : textureB
        if let existing, existing.width == width, existing.height == height { return existing }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .rgba8Unorm_srgb, width: width,
                                                                  height: height, mipmapped: true)
        descriptor.usage = [.shaderRead, .renderTarget]
        let texture = device.makeTexture(descriptor: descriptor)
        if slot == .a { textureA = texture } else { textureB = texture }
        return texture
    }

    private func generateMipmaps(_ texture: MTLTexture) {
        guard texture.mipmapLevelCount > 1, let commands = commandQueue.makeCommandBuffer(),
              let blit = commands.makeBlitCommandEncoder() else { return }
        blit.generateMipmaps(for: texture)
        blit.endEncoding()
        commands.commit()
    }

    // MARK: Dots

    /// Mirrors the tree's dots into the GPU buffer, copying only what changed since the last call.
    public func sync(_ tree: inout QuadTree) {
        grid = tree.grid
        var changes = tree.takeChanges()
        let count = tree.instances.count
        let stride = MemoryLayout<DotInstance>.stride
        if count > instanceCapacity || instanceBuffer == nil {
            instanceCapacity = max(1024, count * 2)
            instanceBuffer = device.makeBuffer(length: instanceCapacity * stride, options: .storageModeShared)
            changes.full = true
        }
        guard let pointer = instanceBuffer?.contents() else { return }
        tree.instances.withUnsafeBytes { source in
            guard let base = source.baseAddress else { return }
            if changes.full {
                pointer.copyMemory(from: base, byteCount: count * stride)
            } else {
                for index in changes.replaced where index < count {
                    (pointer + index * stride).copyMemory(from: base + index * stride, byteCount: stride)
                }
                if changes.appendedFrom >= 0, changes.appendedFrom < count {
                    let offset = changes.appendedFrom * stride
                    (pointer + offset).copyMemory(from: base + offset, byteCount: (count - changes.appendedFrom) * stride)
                }
            }
        }
        instanceCount = count
    }

    // MARK: Drawing

    /// Encodes one frame into `target` (a drawable's texture or an offscreen target).
    public func encode(into commands: MTLCommandBuffer, target: MTLTexture, state: FrameState) {
        let viewport = SIMD2(Float(target.width), Float(target.height))
        let background = Self.linear(state.background)
        let pass = MTLRenderPassDescriptor()
        pass.colorAttachments[0].texture = target
        pass.colorAttachments[0].loadAction = .clear
        pass.colorAttachments[0].storeAction = .store
        pass.colorAttachments[0].clearColor = MTLClearColor(red: Double(background.x), green: Double(background.y),
                                                            blue: Double(background.z), alpha: 1)
        guard let encoder = commands.makeRenderCommandEncoder(descriptor: pass) else { return }
        defer { encoder.endEncoding() }

        let a = textureA ?? placeholder, b = textureB ?? a
        let rootLod = Float(Self.textureSize(for: grid).rootLod)
        let rect = SIMD4(Float(state.canvasRect.minX), Float(state.canvasRect.minY),
                         Float(state.canvasRect.width), Float(state.canvasRect.height))
        guard rect.z > 0, rect.w > 0 else { return }

        func drawPhoto(rect: SIMD4<Float>, uv: SIMD4<Float>, lod: Float, alpha: Float, dim: Float) {
            guard let pipeline = photoPipeline(for: target.pixelFormat) else { return }
            var uniforms = PhotoUniforms(rect: rect, uvRect: uv, viewport: viewport, lod: lod, alpha: alpha,
                                         dim: dim, mixAB: state.mix)
            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<PhotoUniforms>.stride, index: 0)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<PhotoUniforms>.stride, index: 0)
            encoder.setFragmentTexture(a, index: 0)
            encoder.setFragmentTexture(b, index: 1)
            encoder.setFragmentSamplerState(smoothSampler, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        }

        if state.style.backdrop == .blur, textureA != nil {
            // The whole target shows the picture a few mips down, which is a free heavy blur. Outside
            // the canvas the edge texels stretch, which reads as more blur.
            let u0 = -rect.x / rect.z, v0 = -rect.y / rect.w
            let u1 = (viewport.x - rect.x) / rect.z, v1 = (viewport.y - rect.y) / rect.w
            drawPhoto(rect: SIMD4(0, 0, viewport.x, viewport.y), uv: SIMD4(u0, v0, u1, v1),
                      lod: max(0, rootLod - 1.5), alpha: 1, dim: 0.55)
        }

        if instanceCount > 0, let instanceBuffer, let pipeline = dotPipeline(for: target.pixelFormat) {
            var uniforms = Uniforms(
                canvasRect: rect, background: SIMD4(background, 1), viewport: viewport,
                grid: SIMD2(Float(grid.columns), Float(grid.rows)), time: state.time,
                popDuration: state.popDuration, depthClamp: max(-1, min(state.depthClamp, 64)), texLod: rootLod,
                mixAB: min(max(state.mix, 0), 1), gap: Float(min(max(state.style.gap, 0), 0.6)),
                roundness: Float(min(max(state.style.roundness, 0), 1)), maxLod: Float(a.mipmapLevelCount - 1),
                shape: state.style.shape.shaderIndex, style: state.style.style.shaderIndex,
                filter: state.style.filter.shaderIndex, reserved: 0, motion: state.style.motion ? 1 : 0)
            encoder.setRenderPipelineState(pipeline)
            encoder.setVertexBuffer(instanceBuffer, offset: 0, index: 0)
            encoder.setVertexBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
            encoder.setFragmentBytes(&uniforms, length: MemoryLayout<Uniforms>.stride, index: 1)
            encoder.setVertexTexture(a, index: 0)
            encoder.setVertexTexture(b, index: 1)
            encoder.setVertexSamplerState(nearestSampler, index: 0)
            encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4, instanceCount: instanceCount)
        }

        if state.photoAlpha > 0, textureA != nil {
            drawPhoto(rect: rect, uv: SIMD4(0, 0, 1, 1), lod: 0, alpha: min(state.photoAlpha, 1), dim: 1)
        }
    }

    // MARK: Offscreen

    /// A texture that `render(to:state:)` can draw into and `image(from:)` / `copy(_:to:)` can read.
    public func makeTarget(pixelWidth: Int, pixelHeight: Int) -> MTLTexture? {
        guard pixelWidth > 0, pixelHeight > 0, pixelWidth <= 8192, pixelHeight <= 8192 else { return nil }
        let descriptor = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: Self.targetPixelFormat, width: pixelWidth,
                                                                  height: pixelHeight, mipmapped: false)
        descriptor.usage = [.renderTarget, .shaderRead]
        descriptor.storageMode = readableStorageMode
        return device.makeTexture(descriptor: descriptor)
    }

    /// Draws one frame into an offscreen target and waits for the GPU to finish.
    public func render(to target: MTLTexture, state: FrameState) {
        guard let commands = commandQueue.makeCommandBuffer() else { return }
        encode(into: commands, target: target, state: state)
        #if os(macOS) || targetEnvironment(macCatalyst)
        if target.storageMode == .managed, let blit = commands.makeBlitCommandEncoder() {
            blit.synchronize(resource: target)
            blit.endEncoding()
        }
        #endif
        commands.commit()
        commands.waitUntilCompleted()
    }

    /// Reads an offscreen target back as an sRGB image.
    public func image(from target: MTLTexture) -> CGImage? {
        let width = target.width, height = target.height, bytesPerRow = width * 4
        var bytes = [UInt8](repeating: 0, count: bytesPerRow * height)
        target.getBytes(&bytes, bytesPerRow: bytesPerRow, from: MTLRegionMake2D(0, 0, width, height), mipmapLevel: 0)
        guard let provider = CGDataProvider(data: Data(bytes) as CFData) else { return nil }
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bytesPerRow,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGBitmapInfo.byteOrder32Little.rawValue | CGImageAlphaInfo.noneSkipFirst.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// Copies an offscreen target into a 32BGRA pixel buffer of the same size (for video encoding).
    @discardableResult
    public func copy(_ target: MTLTexture, to buffer: CVPixelBuffer) -> Bool {
        guard CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_32BGRA,
              CVPixelBufferGetWidth(buffer) == target.width, CVPixelBufferGetHeight(buffer) == target.height else { return false }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer) else { return false }
        target.getBytes(base, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                        from: MTLRegionMake2D(0, 0, target.width, target.height), mipmapLevel: 0)
        return true
    }

    /// Renders one frame and returns it as an image.
    public func snapshot(pixelWidth: Int, pixelHeight: Int, state: FrameState) -> CGImage? {
        guard let target = makeTarget(pixelWidth: pixelWidth, pixelHeight: pixelHeight) else { return nil }
        render(to: target, state: state)
        return image(from: target)
    }

    private var readableStorageMode: MTLStorageMode {
        #if os(macOS) || targetEnvironment(macCatalyst)
        return device.hasUnifiedMemory ? .shared : .managed
        #else
        return .shared
        #endif
    }

    // MARK: Pipelines

    private func dotPipeline(for format: MTLPixelFormat) -> MTLRenderPipelineState? {
        if let cached = dotPipelines[format.rawValue] { return cached }
        let pipeline = makePipeline(vertex: "dotVertex", fragment: "dotFragment", format: format, blending: true)
        dotPipelines[format.rawValue] = pipeline
        return pipeline
    }

    private func photoPipeline(for format: MTLPixelFormat) -> MTLRenderPipelineState? {
        if let cached = photoPipelines[format.rawValue] { return cached }
        let pipeline = makePipeline(vertex: "photoVertex", fragment: "photoFragment", format: format, blending: true)
        photoPipelines[format.rawValue] = pipeline
        return pipeline
    }

    private func makePipeline(vertex: String, fragment: String, format: MTLPixelFormat, blending: Bool) -> MTLRenderPipelineState? {
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: vertex)
        descriptor.fragmentFunction = library.makeFunction(name: fragment)
        let attachment = descriptor.colorAttachments[0]!
        attachment.pixelFormat = format
        attachment.isBlendingEnabled = blending
        // Premultiplied alpha.
        attachment.sourceRGBBlendFactor = .one
        attachment.sourceAlphaBlendFactor = .one
        attachment.destinationRGBBlendFactor = .oneMinusSourceAlpha
        attachment.destinationAlphaBlendFactor = .oneMinusSourceAlpha
        return try? device.makeRenderPipelineState(descriptor: descriptor)
    }

    private static func linear(_ srgb: SIMD3<Float>) -> SIMD3<Float> {
        func channel(_ c: Float) -> Float {
            let c = min(max(c, 0), 1)
            return c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return SIMD3(channel(srgb.x), channel(srgb.y), channel(srgb.z))
    }
}

// Layouts must match the structs in `shaderSource`.

private struct Uniforms {
    var canvasRect: SIMD4<Float>
    var background: SIMD4<Float>
    var viewport: SIMD2<Float>
    var grid: SIMD2<Float>
    var time: Float
    var popDuration: Float
    var depthClamp: Float
    var texLod: Float
    var mixAB: Float
    var gap: Float
    var roundness: Float
    var maxLod: Float
    var shape: Int32
    var style: Int32
    var filter: Int32
    var reserved: Int32
    var motion: Float
    var pad0: Float = 0
    var pad1: Float = 0
    var pad2: Float = 0
}

private struct PhotoUniforms {
    var rect: SIMD4<Float>
    var uvRect: SIMD4<Float>
    var viewport: SIMD2<Float>
    var lod: Float
    var alpha: Float
    var dim: Float
    var mixAB: Float
    var pad0: Float = 0
    var pad1: Float = 0
}
