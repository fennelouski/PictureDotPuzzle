#if canImport(UIKit)
import CirclesRender
import MetalKit
import SwiftUI
import UIKit

/// The touchable canvas. Fills the space it is given and fits the canvas inside.
public struct CanvasView: View {
    private let controller: CanvasController
    private var hover = false

    public init(controller: CanvasController) {
        self.controller = controller
    }

    /// Lets a pointer reveal dots by moving over them, without a click.
    public func hoverReveals(_ enabled: Bool) -> CanvasView {
        var copy = self
        copy.hover = enabled
        return copy
    }

    public var body: some View {
        if controller.isRenderingAvailable {
            MetalCanvas(controller: controller, hover: hover)
                .id(ObjectIdentifier(controller))
        } else {
            Label(String(localized: "Graphics are not available on this device"), systemImage: "exclamationmark.triangle")
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct MetalCanvas: UIViewRepresentable {
    let controller: CanvasController
    let hover: Bool

    func makeUIView(context: Context) -> CanvasMetalView {
        CanvasMetalView(controller: controller)
    }

    func updateUIView(_ view: CanvasMetalView, context: Context) {
        view.hoverRecognizer.isEnabled = hover
    }

    static func dismantleUIView(_ view: CanvasMetalView, coordinator: ()) {
        view.controller.onNeedsDisplay = nil
        view.isPaused = true
    }
}

final class CanvasMetalView: MTKView, MTKViewDelegate {
    let controller: CanvasController
    let hoverRecognizer = UIHoverGestureRecognizer()
    private var lastPoints: [UITouch: CGPoint] = [:]
    private var lastHover: CGPoint?
    private var inBackground = false
    private var overlayWasVisible = false

    init(controller: CanvasController) {
        self.controller = controller
        super.init(frame: .zero, device: controller.device)
        colorPixelFormat = DotRenderer.targetPixelFormat
        preferredFramesPerSecond = 120
        framebufferOnly = true
        autoResizeDrawable = false
        isOpaque = true
        isMultipleTouchEnabled = true
        isPaused = true
        enableSetNeedsDisplay = true
        delegate = self

        hoverRecognizer.addTarget(self, action: #selector(hovered))
        hoverRecognizer.isEnabled = false
        addGestureRecognizer(hoverRecognizer)
        let peek = UILongPressGestureRecognizer(target: self, action: #selector(peeked))
        peek.numberOfTouchesRequired = 2
        peek.minimumPressDuration = 0.25
        addGestureRecognizer(peek)

        isAccessibilityElement = true
        accessibilityLabel = String(localized: "Picture canvas")
        accessibilityTraits = .adjustable
        accessibilityCustomActions = [
            UIAccessibilityCustomAction(name: String(localized: "Reveal everything")) { [weak self] _ in
                self?.controller.finish()
                return true
            },
        ]

        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(sceneChanged), name: UIScene.didEnterBackgroundNotification, object: nil)
        center.addObserver(self, selector: #selector(sceneChanged), name: UIScene.willEnterForegroundNotification, object: nil)
        center.addObserver(self, selector: #selector(motionChanged),
                           name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
        controller.systemReduceMotion = UIAccessibility.isReduceMotionEnabled
        controller.onNeedsDisplay = { [weak self] in self?.wake() }
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    // MARK: Drawing

    /// Draws every frame while something moves, and on demand otherwise.
    private func wake() {
        let continuous = window != nil && !inBackground && controller.needsContinuousRedraw
        if continuous == isPaused {
            enableSetNeedsDisplay = !continuous
            isPaused = !continuous
        }
        if !continuous, window != nil, !inBackground { setNeedsDisplay() }
    }

    func draw(in view: MTKView) {
        guard let queue = controller.commandQueue, let drawable = currentDrawable,
              let commands = queue.makeCommandBuffer() else { return }
        controller.draw(into: commands, target: drawable.texture)
        commands.present(drawable)
        commands.commit()
        if !isPaused, !controller.needsContinuousRedraw { wake() }
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) {}

    override func layoutSubviews() {
        super.layoutSubviews()
        let scale = window?.traitCollection.displayScale ?? traitCollection.displayScale
        let size = CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
        guard size.width > 0, size.height > 0 else { return }
        if contentScaleFactor != scale { contentScaleFactor = scale }
        if drawableSize != size { drawableSize = size }
        controller.setViewport(pixelSize: size, scale: scale)
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        inBackground = window?.windowScene?.activationState == .background
        setNeedsLayout()
        wake()
        if window != nil { becomeFirstResponder() }
    }

    @objc private func sceneChanged(_ note: Notification) {
        guard let scene = note.object as? UIScene, scene === window?.windowScene else { return }
        inBackground = note.name == UIScene.didEnterBackgroundNotification
        wake()
    }

    @objc private func motionChanged() {
        controller.systemReduceMotion = UIAccessibility.isReduceMotionEnabled
    }

    // MARK: Touch

    private func brushRadius(_ touch: UITouch?) -> CGFloat {
        min(max(touch?.majorRadius ?? 0, 14), 28) / max(controller.canvasFrame.width, 1)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            guard let point = controller.unitPoint(forViewPoint: touch.location(in: self)) else { continue }
            lastPoints[touch] = point
            controller.tap(at: point)
        }
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent?) {
        for touch in touches {
            for sample in event?.coalescedTouches(for: touch) ?? [touch] {
                guard let point = controller.unitPoint(forViewPoint: sample.location(in: self)) else {
                    lastPoints[touch] = nil
                    continue
                }
                controller.stroke(from: lastPoints[touch] ?? point, to: point, radius: brushRadius(sample))
                lastPoints[touch] = point
            }
        }
    }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent?) { release(touches) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent?) { release(touches) }

    private func release(_ touches: Set<UITouch>) {
        for touch in touches { lastPoints[touch] = nil }
        if lastPoints.isEmpty { controller.endStroke() }
    }

    @objc private func hovered(_ recognizer: UIHoverGestureRecognizer) {
        guard recognizer.state == .began || recognizer.state == .changed,
              let point = controller.unitPoint(forViewPoint: recognizer.location(in: self), slop: 0) else {
            if lastHover != nil { controller.endStroke() }
            lastHover = nil
            return
        }
        controller.stroke(from: lastHover ?? point, to: point, radius: brushRadius(nil))
        lastHover = point
    }

    /// Two fingers held down peek at the real picture.
    @objc private func peeked(_ recognizer: UILongPressGestureRecognizer) {
        switch recognizer.state {
        case .began:
            overlayWasVisible = controller.isPhotoOverlayVisible
            controller.setPhotoOverlay(true)
        case .ended, .cancelled, .failed:
            if !overlayWasVisible { controller.setPhotoOverlay(false) }
        default:
            break
        }
    }

    // MARK: Keyboard

    override var canBecomeFirstResponder: Bool { true }

    override var keyCommands: [UIKeyCommand]? {
        let more = UIKeyCommand(input: " ", modifierFlags: [], action: #selector(revealMore))
        more.discoverabilityTitle = String(localized: "Reveal a little more")
        let all = UIKeyCommand(input: "\r", modifierFlags: [], action: #selector(revealAll))
        all.discoverabilityTitle = String(localized: "Reveal everything")
        return [more, all]
    }

    @objc private func revealMore() { controller.revealStep() }
    @objc private func revealAll() { controller.finish() }

    // MARK: Accessibility

    override var accessibilityValue: String? {
        get { controller.progress.formatted(.percent.precision(.fractionLength(0))) }
        set {}
    }

    override func accessibilityIncrement() { controller.revealStep() }
}
#endif
