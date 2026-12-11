import CirclesCore
import CirclesRender
import CoreGraphics
import CoreVideo
import Foundation
import Metal
import Observation
import QuartzCore
import simd

/// The live canvas: owns the tree of dots, the scene clock and every animation, and draws through
/// one `DotRenderer`. Platform-neutral; `CanvasView` puts it on screen.
@MainActor @Observable public final class CanvasController {
    // MARK: Observable state

    public private(set) var sourceImage: CGImage?
    public private(set) var focus: CGPoint?
    public private(set) var grid: CanvasGrid
    public private(set) var aspect: CanvasAspect = .square
    public var style = RenderStyle() { didSet { requestRedraw() } }
    /// sRGB color behind the dots.
    public var background = SIMD3<Float>(0.07, 0.07, 0.08) { didSet { requestRedraw() } }
    public var reduceMotion = false { didSet { requestRedraw() } }
    /// 0...1. Updated about ten times a second, and at once on completion.
    public private(set) var progress: Double = 0
    public private(set) var dotCount = 1
    public private(set) var splitCount = 0
    public private(set) var isComplete = false
    public private(set) var isUntouched = true
    public private(set) var isAutoRevealing = false
    public private(set) var isTransitioning = false
    public var isInteractionEnabled = true
    public private(set) var isPhotoOverlayVisible = false
    /// Where the canvas sits in the view, in points.
    public private(set) var canvasFrame: CGRect = .zero

    // MARK: Callbacks

    /// Pulled once per frame on the main thread while a live source is active.
    @ObservationIgnored public var frameSource: (() -> CVPixelBuffer?)?
    /// Splits since the last frame and the deepest level they created. At most once per frame.
    @ObservationIgnored public var onSplits: ((_ count: Int, _ deepestLevel: Int) -> Void)?
    /// Fires once each time a reveal is finished (again after `resetAnimated()` or a new picture).
    @ObservationIgnored public var onComplete: (() -> Void)?
    @ObservationIgnored public var onFirstSplit: (() -> Void)?

    public var isRenderingAvailable: Bool { renderer != nil }
    public var replayLog: ReplayLog { ReplayLog(grid: grid, events: tree.log) }

    // MARK: Internals

    struct Insets { var top: CGFloat = 0, left: CGFloat = 0, bottom: CGFloat = 0, right: CGFloat = 0 }

    @ObservationIgnored private let renderer: DotRenderer?
    @ObservationIgnored private var tree: QuadTree
    @ObservationIgnored private let timeSource: () -> Double
    @ObservationIgnored private var epoch: Double
    /// Set by the view: something changed that needs a new frame.
    @ObservationIgnored var onNeedsDisplay: (() -> Void)?
    /// The system Reduce Motion setting, OR-ed with `reduceMotion`.
    @ObservationIgnored var systemReduceMotion = false { didSet { requestRedraw() } }

    @ObservationIgnored private var viewportPixels: CGSize = .zero
    @ObservationIgnored private var viewportScale: CGFloat = 1
    @ObservationIgnored private var viewportInsets = Insets()
    @ObservationIgnored private var canvasPixelRect: CGRect = .zero

    @ObservationIgnored private var depthClamp: Float = .infinity
    @ObservationIgnored private var mix: Float = 0
    @ObservationIgnored private var photoAlpha: Float = 0
    @ObservationIgnored private var overlayFade: (from: Float, to: Float, start: Float, duration: Float)?

    private struct Fold {
        var start: Float
        var duration: Float
        var fromClamp: Float
        var toClamp: Float
        var image: CGImage?
        var focus: CGPoint?
        var foldsDots: Bool
    }
    @ObservationIgnored private var fold: Fold?
    @ObservationIgnored private var foldContinuation: CheckedContinuation<Void, Never>?
    @ObservationIgnored private var foldID = 0

    @ObservationIgnored private var autoEvents: [SplitEvent] = []
    @ObservationIgnored private var autoIndex = 0

    /// Dots made by a touch, with their birth time, so a stroke reveals one level per pass.
    @ObservationIgnored private var recent: [Cell: Float] = [:]
    @ObservationIgnored private var recentLimit = 4096
    @ObservationIgnored private var deepest = 0
    @ObservationIgnored private var lastSplitTime: Float = -1000
    @ObservationIgnored private var lastPublish: Float = -1000
    @ObservationIgnored private var statsDirty = false
    @ObservationIgnored private var pendingSplits = 0
    @ObservationIgnored private var pendingDeepest = 0
    @ObservationIgnored private var didComplete = false

    @ObservationIgnored private var isLive = false
    @ObservationIgnored private nonisolated let inbox = FrameInbox()

    static let youngAge: Float = 0.07

    public convenience init(renderer: DotRenderer? = DotRenderer()) {
        self.init(renderer: renderer, timeSource: CACurrentMediaTime)
    }

    init(renderer: DotRenderer?, timeSource: @escaping () -> Double) {
        self.renderer = renderer
        self.timeSource = timeSource
        epoch = timeSource()
        let grid = CanvasGrid(aspect: .square, maxDepth: 6)
        self.grid = grid
        tree = QuadTree(grid: grid)
    }

    /// Scene clock in seconds.
    var now: Float { Float(timeSource() - epoch) }
    var popDuration: Float { reduceMotion || systemReduceMotion ? 0 : 0.38 }
    var commandQueue: MTLCommandQueue? { renderer?.commandQueue }
    var device: MTLDevice? { renderer?.device }

    private func rebaseClock(to time: Float) {
        epoch = timeSource() - Double(time)
        lastSplitTime = -1000
        lastPublish = -1000
        recent.removeAll(keepingCapacity: true)
        if let fade = overlayFade { photoAlpha = fade.to; overlayFade = nil }
    }

    private func requestRedraw() { onNeedsDisplay?() }

    // MARK: Pictures

    /// Shows a new picture as one dot.
    public func load(image: CGImage, aspect: CanvasAspect, focus: CGPoint? = nil, maxDepth: Int? = nil) {
        prepare(aspect: aspect, maxDepth: maxDepth)
        isLive = false
        sourceImage = image
        self.focus = focus
        // ponytail: scales the picture into the texture on the caller's thread (a few ms for a decoded
        // image); move to a background queue if profiling shows a hitch on load.
        renderer?.setImage(image, slot: .a, grid: grid, focus: focus)
        requestRedraw()
    }

    /// Shows live video or camera frames instead of a still.
    public func beginLive(aspect: CanvasAspect, maxDepth: Int? = nil) {
        prepare(aspect: aspect, maxDepth: maxDepth)
        isLive = true
        sourceImage = nil
        focus = nil
        requestRedraw()
    }

    private func prepare(aspect: CanvasAspect, maxDepth: Int?) {
        finishFold()
        stopAutoReveal()
        self.aspect = aspect
        let newGrid: CanvasGrid
        if let maxDepth {
            newGrid = CanvasGrid(aspect: aspect, maxDepth: maxDepth)
        } else {
            let fitted = fit(ratio: aspect.ratio, columns: aspect.cells.columns, rows: aspect.cells.rows)
            let longSide = max(fitted.width, fitted.height)
            newGrid = .fitting(aspect: aspect, longSidePixels: longSide > 0 ? longSide : 1200, minDotPixels: 3,
                               maxLeaves: 350_000)
        }
        if newGrid != grid { grid = newGrid }
        tree = QuadTree(grid: newGrid)
        inbox.take()
        photoAlpha = 0
        overlayFade = nil
        if isPhotoOverlayVisible { isPhotoOverlayVisible = false }
        resetTree()
        layoutCanvas()
    }

    /// Back to one dot at time zero of a fresh scene clock.
    private func resetTree() {
        rebaseClock(to: 0)
        tree.reset(time: 0)
        deepest = 0
        didComplete = false
        pendingSplits = 0
        pendingDeepest = 0
        depthClamp = .infinity
        mix = 0
        publishStats(force: true)
    }

    /// Instantly rebuilds a saved reveal. The picture must already be loaded with the same grid.
    public func restore(_ log: ReplayLog) {
        guard log.grid == grid else { return }
        finishFold()
        stopAutoReveal()
        tree = log.tree()
        // Continue the clock just after the saved reveal, so its dots are settled and new splits sort after it.
        rebaseClock(to: (tree.log.last?.time ?? 0) + 1)
        deepest = tree.log.reduce(0) { max($0, Int($1.level) + 1) }
        didComplete = tree.isComplete
        publishStats(force: true)
        requestRedraw()
    }

    // MARK: Touch

    /// Splits the dot under a point (unit coordinates, origin top-left).
    public func tap(at point: CGPoint) {
        guard canInteract, let cell = tree.dot(atUnitPoint: point) else { return }
        let time = now
        if split(cell, time: time, byTouch: true) { afterSplits(time) }
    }

    /// Splits every dot a brush of `radius` (in canvas widths) passes over between two unit points.
    public func stroke(from: CGPoint, to: CGPoint, radius: CGFloat) {
        guard canInteract, from.x.isFinite, from.y.isFinite, to.x.isFinite, to.y.isFinite, radius.isFinite else { return }
        let time = now
        pruneRecent(time)
        let radius = max(radius, 0)
        let ratio = grid.aspectRatio // unit y is `ratio` times shorter than unit x on screen
        let smallest = 1 / CGFloat(grid.columns(at: grid.maxDepth))
        let step = max(smallest / 2, radius / 2)
        let length = hypot(to.x - from.x, (to.y - from.y) / ratio)
        let samples = Int(min(4096, (length / step).rounded(.up)))
        let before = tree.splitCount
        var victims: [Cell] = []
        for index in 0...samples {
            let t = samples == 0 ? 0 : CGFloat(index) / CGFloat(samples)
            let point = CGPoint(x: from.x + (to.x - from.x) * t, y: from.y + (to.y - from.y) * t)
            victims.removeAll(keepingCapacity: true)
            if let cell = tree.dot(atUnitPoint: point) { victims.append(cell) }
            if radius > 0 { collectDots(around: point, radius: radius, ratio: ratio, into: &victims) }
            for cell in victims where !isYoung(cell, time) { split(cell, time: time, byTouch: true) }
        }
        if tree.splitCount > before { afterSplits(time) }
    }

    public func endStroke() {
        publishStats(force: true)
    }

    private var canInteract: Bool { isInteractionEnabled && fold == nil }

    private func isYoung(_ cell: Cell, _ time: Float) -> Bool {
        guard let birth = recent[cell] else { return false }
        return time - birth < Self.youngAge
    }

    private func pruneRecent(_ time: Float) {
        guard recent.count > recentLimit else { return }
        recent = recent.filter { time - $0.value < Self.youngAge }
        recentLimit = max(4096, recent.count * 2)
    }

    /// Dots whose centers lie within `radius` of `point`, found by walking down from the root cells
    /// the brush box touches.
    private func collectDots(around point: CGPoint, radius: CGFloat, ratio: CGFloat, into cells: inout [Cell]) {
        let radiusY = radius * ratio
        let box = CGRect(x: point.x - radius, y: point.y - radiusY, width: radius * 2, height: radiusY * 2)

        func isInside(_ cell: Cell) -> Bool {
            let frame = tree.unitFrame(of: cell)
            return hypot(frame.midX - point.x, (frame.midY - point.y) / ratio) <= radius
        }
        func visit(_ cell: Cell) {
            if tree.isDot(cell) {
                if isInside(cell), cells.first != cell { cells.append(cell) }
                return
            }
            guard cell.level < grid.maxDepth else { return }
            let level = cell.level + 1
            let columns = CGFloat(grid.columns(at: level)), rows = CGFloat(grid.rows(at: level))
            for dy in 0...1 {
                for dx in 0...1 {
                    let x = cell.x << 1 + dx, y = cell.y << 1 + dy
                    let frame = CGRect(x: CGFloat(x) / columns, y: CGFloat(y) / rows, width: 1 / columns, height: 1 / rows)
                    if frame.intersects(box) { visit(Cell(level: level, x: x, y: y)) }
                }
            }
        }

        if tree.isDot(.whole) {
            if isInside(.whole), cells.first != .whole { cells.append(.whole) }
            return
        }
        let x0 = max(0, Int((box.minX * CGFloat(grid.columns)).rounded(.down)))
        let x1 = min(grid.columns - 1, Int((box.maxX * CGFloat(grid.columns)).rounded(.down)))
        let y0 = max(0, Int((box.minY * CGFloat(grid.rows)).rounded(.down)))
        let y1 = min(grid.rows - 1, Int((box.maxY * CGFloat(grid.rows)).rounded(.down)))
        guard x0 <= x1, y0 <= y1 else { return }
        for y in y0...y1 { for x in x0...x1 { visit(Cell(level: 0, x: x, y: y)) } }
    }

    @discardableResult
    private func split(_ cell: Cell, time: Float, byTouch: Bool) -> Bool {
        guard tree.split(cell, time: time) else { return false }
        let childLevel = cell.level + 1
        if byTouch {
            if cell.isWhole {
                for y in 0..<grid.rows { for x in 0..<grid.columns { recent[Cell(level: 0, x: x, y: y)] = time } }
            } else {
                let x = cell.x << 1, y = cell.y << 1
                recent[Cell(level: childLevel, x: x, y: y)] = time
                recent[Cell(level: childLevel, x: x + 1, y: y)] = time
                recent[Cell(level: childLevel, x: x, y: y + 1)] = time
                recent[Cell(level: childLevel, x: x + 1, y: y + 1)] = time
            }
        }
        pendingSplits += 1
        pendingDeepest = max(pendingDeepest, childLevel)
        deepest = max(deepest, childLevel)
        return true
    }

    private func afterSplits(_ time: Float) {
        lastSplitTime = time
        statsDirty = true
        if isUntouched {
            isUntouched = false
            onFirstSplit?()
        }
        if tree.isComplete, !didComplete {
            didComplete = true
            publishStats(force: true)
            onComplete?()
        } else {
            publishStats(force: false)
        }
        requestRedraw()
    }

    private func publishStats(force: Bool) {
        let time = now
        guard force || time - lastPublish >= 0.1 else { statsDirty = true; return }
        lastPublish = time
        statsDirty = false
        // Compare first: assigning an equal value would still invalidate SwiftUI.
        if progress != tree.progress { progress = tree.progress }
        if dotCount != tree.dotCount { dotCount = tree.dotCount }
        if splitCount != tree.splitCount { splitCount = tree.splitCount }
        if isComplete != tree.isComplete { isComplete = tree.isComplete }
        if isUntouched != tree.isUntouched { isUntouched = tree.isUntouched }
    }

    // MARK: Automatic reveal

    public func startAutoReveal(order: RevealOrder, duration: Double, weights: WeightMap? = nil, toDepth: Int? = nil,
                                seed: UInt64 = 1) {
        guard fold == nil else { return }
        let plan = RevealPlanner.plan(from: tree, order: order, seed: seed, weights: weights, toDepth: toDepth)
        guard !plan.isEmpty else { stopAutoReveal(); return }
        autoEvents = ReplayTimeline.retimed(plan, duration: max(0, duration), start: Double(now))
        autoIndex = 0
        if !isAutoRevealing { isAutoRevealing = true }
        requestRedraw()
    }

    public func stopAutoReveal() {
        autoEvents = []
        autoIndex = 0
        if isAutoRevealing { isAutoRevealing = false }
    }

    /// Reveals whatever is left.
    public func finish(duration: Double = 1.2) {
        startAutoReveal(order: .random, duration: duration)
    }

    /// One step for keyboard and assistive controls: every dot of the biggest size splits once.
    func revealStep() {
        guard canInteract, !tree.isComplete else { return }
        let shallowest = tree.instances.reduce(Int(Int16.max)) { min($0, Int($1.level)) }
        startAutoReveal(order: .centerOut, duration: 0.6, toDepth: shallowest + 1)
    }

    // MARK: Transitions

    /// Folds the dots back into one while the picture changes, ending with a fresh dot of the new picture.
    public func transition(to image: CGImage, focus: CGPoint? = nil, duration: Double = 1.4) async {
        finishFold()
        stopAutoReveal()
        guard let renderer, renderer.setImage(image, slot: .b, grid: grid, focus: focus) else {
            load(image: image, aspect: aspect, focus: focus, maxDepth: grid.maxDepth)
            return
        }
        let plain = popDuration == 0
        let length = plain ? 0.3 : max(0.05, duration)
        fadeOverlay(to: false, duration: plain ? 0.3 : Float(min(0.5, length * 0.35)))
        await run(Fold(start: now, duration: Float(length), fromClamp: Float(deepest), toClamp: foldTarget,
                       image: image, focus: focus, foldsDots: !plain))
    }

    /// Folds the reveal back to one dot of the same picture.
    public func resetAnimated() async {
        finishFold()
        stopAutoReveal()
        fadeOverlay(to: false, duration: 0.3)
        guard popDuration > 0, !tree.isUntouched else {
            resetTree()
            requestRedraw()
            return
        }
        let length = min(1.0, 0.35 + 0.1 * Float(deepest))
        await run(Fold(start: now, duration: length, fromClamp: Float(deepest), toClamp: foldTarget, image: nil,
                       focus: nil, foldsDots: true))
    }

    private var foldTarget: Float { grid.hasWhole ? -1 : 0 }

    private func run(_ newFold: Fold) async {
        fold = newFold
        foldID += 1
        let id = foldID
        isTransitioning = true
        requestRedraw()
        await withCheckedContinuation { continuation in
            foldContinuation = continuation
            // Nothing advances the animation while the view is off screen, so never wait on frames alone.
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(Double(newFold.duration) + 0.3))
                if let self, self.foldID == id { self.finishFold() }
            }
        }
    }

    /// Completes a running fold at once. Safe to call when none is running.
    private func finishFold() {
        guard let done = fold else { return }
        fold = nil
        foldID += 1
        if let image = done.image {
            renderer?.promoteB()
            sourceImage = image
            focus = done.focus
        }
        resetTree()
        isTransitioning = false
        foldContinuation?.resume()
        foldContinuation = nil
        requestRedraw()
    }

    // MARK: Photo overlay

    /// Shows the real picture over the dots.
    public func setPhotoOverlay(_ visible: Bool, animated: Bool = true) {
        fadeOverlay(to: visible, duration: animated ? 0.5 : 0)
    }

    private func fadeOverlay(to visible: Bool, duration: Float) {
        if isPhotoOverlayVisible != visible { isPhotoOverlayVisible = visible }
        let target: Float = visible ? 1 : 0
        if duration > 0, photoAlpha != target {
            overlayFade = (photoAlpha, target, now, duration)
        } else {
            overlayFade = nil
            photoAlpha = target
        }
        requestRedraw()
    }

    // MARK: Live sources

    /// Hands over a camera or video frame (32BGRA) from any thread. Only the newest one is kept.
    public nonisolated func submit(pixelBuffer: CVPixelBuffer) {
        inbox.put(pixelBuffer)
    }

    private func uploadLiveFrame() {
        guard isLive, let renderer else { return }
        let queued = inbox.take()
        if let buffer = frameSource?() ?? queued { renderer.setPixelBuffer(buffer, slot: .a, grid: grid) }
    }

    /// Turns the current live frame into a still picture (one dot) and stops the live source.
    public func freezeFrame() -> CGImage? {
        guard isLive, let renderer else { return nil }
        uploadLiveFrame()
        let size = DotRenderer.textureSize(for: grid)
        var state = FrameState()
        state.canvasRect = CGRect(x: 0, y: 0, width: size.width, height: size.height)
        state.photoAlpha = 1
        guard renderer.hasPicture,
              let image = renderer.snapshot(pixelWidth: size.width, pixelHeight: size.height, state: state) else { return nil }
        frameSource = nil
        load(image: image, aspect: aspect, maxDepth: grid.maxDepth)
        return image
    }

    // MARK: Frames

    /// Tells the controller where it is drawn. `insets` are in points; the canvas is fitted inside them.
    func setViewport(pixelSize: CGSize, scale: CGFloat, insets: Insets = Insets()) {
        viewportPixels = pixelSize
        viewportScale = max(scale, 0.5)
        viewportInsets = insets
        layoutCanvas()
        requestRedraw()
    }

    /// The largest pixel rect with whole-pixel root cells that fits the viewport.
    private func fit(ratio: CGFloat, columns: Int, rows: Int) -> CGRect {
        let s = viewportScale
        let area = CGRect(x: viewportInsets.left * s, y: viewportInsets.top * s,
                          width: viewportPixels.width - (viewportInsets.left + viewportInsets.right) * s,
                          height: viewportPixels.height - (viewportInsets.top + viewportInsets.bottom) * s)
        guard area.width >= CGFloat(columns), area.height >= CGFloat(rows) else { return .zero }
        let cell = min(area.width / CGFloat(columns), area.height / CGFloat(rows)).rounded(.down)
        let size = CGSize(width: cell * CGFloat(columns), height: cell * CGFloat(rows))
        return CGRect(x: (area.midX - size.width / 2).rounded(.down), y: (area.midY - size.height / 2).rounded(.down),
                      width: size.width, height: size.height)
    }

    private func layoutCanvas() {
        canvasPixelRect = fit(ratio: grid.aspectRatio, columns: grid.columns, rows: grid.rows)
        let s = viewportScale
        let frame = CGRect(x: canvasPixelRect.minX / s, y: canvasPixelRect.minY / s,
                           width: canvasPixelRect.width / s, height: canvasPixelRect.height / s)
        if frame != canvasFrame { canvasFrame = frame }
    }

    /// The unit point under a view point, or nil when it is outside the canvas by more than `slop` points.
    func unitPoint(forViewPoint point: CGPoint, slop: CGFloat = 6) -> CGPoint? {
        let frame = canvasFrame
        guard frame.width > 0, frame.height > 0, frame.insetBy(dx: -slop, dy: -slop).contains(point) else { return nil }
        return CGPoint(x: min(max((point.x - frame.minX) / frame.width, 0), 1),
                       y: min(max((point.y - frame.minY) / frame.height, 0), 1))
    }

    /// True while something is moving, so the view should draw every frame.
    var needsContinuousRedraw: Bool {
        isLive || isAutoRevealing || fold != nil || overlayFade != nil || style.motion || statsDirty
            || now - lastSplitTime < popDuration + 0.1
    }

    /// Advances every animation to the current scene time. Called once per frame.
    func tick() {
        let time = now
        uploadLiveFrame()

        if isAutoRevealing {
            let due = ReplayTimeline.count(of: autoEvents, dueBy: time, from: autoIndex)
            var applied = 0
            for index in autoIndex..<due where split(autoEvents[index].cell, time: time, byTouch: false) { applied += 1 }
            autoIndex = due
            if due >= autoEvents.count { stopAutoReveal() }
            if applied > 0 { afterSplits(time) }
        }

        if let fade = overlayFade {
            let t = min(1, max(0, (time - fade.start) / fade.duration))
            photoAlpha = fade.from + (fade.to - fade.from) * t
            if t >= 1 { overlayFade = nil }
        }

        if let current = fold {
            let t = min(1, max(0, (time - current.start) / current.duration))
            let eased = t * t * (3 - 2 * t)
            if current.foldsDots { depthClamp = current.fromClamp + (current.toClamp - current.fromClamp) * eased }
            if current.image != nil { mix = eased }
            if t >= 1 { finishFold() }
        }

        if pendingSplits > 0 {
            let count = pendingSplits, level = pendingDeepest
            pendingSplits = 0
            pendingDeepest = 0
            onSplits?(count, level)
        }
        if statsDirty { publishStats(force: false) }
    }

    private func frameState(canvasRect: CGRect) -> FrameState {
        var state = FrameState()
        state.time = now
        state.canvasRect = canvasRect
        state.style = style
        state.background = background
        state.popDuration = popDuration
        state.depthClamp = depthClamp
        state.mix = mix
        state.photoAlpha = photoAlpha
        return state
    }

    /// Advances the scene and encodes one frame.
    func draw(into commands: MTLCommandBuffer, target: MTLTexture) {
        tick()
        guard let renderer else { return }
        renderer.sync(&tree)
        renderer.encode(into: commands, target: target, state: frameState(canvasRect: canvasPixelRect))
    }

    /// The canvas as it looks now, fitted into an image of the given size.
    public func snapshot(pixelWidth: Int, pixelHeight: Int) -> CGImage? {
        guard let renderer, pixelWidth > 0, pixelHeight > 0 else { return nil }
        tick()
        renderer.sync(&tree)
        let scale = min(CGFloat(pixelWidth) / CGFloat(grid.columns), CGFloat(pixelHeight) / CGFloat(grid.rows))
        let size = CGSize(width: scale * CGFloat(grid.columns), height: scale * CGFloat(grid.rows))
        let rect = CGRect(x: (CGFloat(pixelWidth) - size.width) / 2, y: (CGFloat(pixelHeight) - size.height) / 2,
                          width: size.width, height: size.height)
        return renderer.snapshot(pixelWidth: pixelWidth, pixelHeight: pixelHeight, state: frameState(canvasRect: rect))
    }
}

/// The newest frame pushed from a capture queue, waiting for the next draw.
private final class FrameInbox: @unchecked Sendable {
    private let lock = NSLock()
    private var buffer: CVPixelBuffer?

    func put(_ new: CVPixelBuffer) {
        lock.lock()
        buffer = new
        lock.unlock()
    }

    @discardableResult
    func take() -> CVPixelBuffer? {
        lock.lock()
        defer { lock.unlock() }
        let taken = buffer
        buffer = nil
        return taken
    }
}
