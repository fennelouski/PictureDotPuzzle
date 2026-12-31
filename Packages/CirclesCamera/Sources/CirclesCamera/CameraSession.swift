import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation

/// Live camera frames plus still capture. No UI: frames go to the caller's renderer.
public final class CameraSession: NSObject, @unchecked Sendable {

    /// What the camera is doing right now.
    public enum State: Equatable, Sendable {
        /// Not started, or stopped.
        case idle
        /// The user has not allowed camera access.
        case unauthorized
        /// There is no camera, for example in the Simulator.
        case unavailable
        /// Frames are flowing.
        case running
        /// Stopped or paused. The text is short and can be shown to the user.
        case failed(String)
    }

    /// Which way the camera faces.
    public enum Lens: Sendable { case back, front }

    /// Why `capturePhoto()` failed.
    public enum CaptureError: Error, LocalizedError, Sendable {
        case notRunning, noData

        public var errorDescription: String? {
            switch self {
            case .notRunning: return String(localized: "Camera is not running")
            case .noData: return String(localized: "Could not take the photo")
            }
        }
    }

    private let session = AVCaptureSession()
    private let videoOutput = AVCaptureVideoDataOutput()
    private let photoOutput = AVCapturePhotoOutput()
    private let sessionQueue = DispatchQueue(label: "CirclesCamera.session")
    private let frameQueue = DispatchQueue(label: "CirclesCamera.frames", qos: .userInteractive)

    // Guarded by `lock`.
    private let lock = NSLock()
    private var _state: State = .idle
    private var _lens: Lens = .back
    private var _zoomRange: ClosedRange<CGFloat> = 1...1
    private var _onFrame: (@Sendable (CVPixelBuffer) -> Void)?
    private var _onStateChange: (@Sendable (State) -> Void)?

    // Touched only on `sessionQueue`.
    private var input: AVCaptureDeviceInput?
    private var coordinator: AVCaptureDevice.RotationCoordinator?
    private var angleObservation: NSKeyValueObservation?
    private var interfaceRotation: CGFloat?
    private var wantsRunning = false
    private var photoDelegates: [Int64: PhotoDelegate] = [:]

    /// The current state. Changes are also sent to `onStateChange`.
    public var state: State { lock.withLock { _state } }

    /// The lens asked for in the last successful `start(lens:)` or `switchLens()`.
    public var lens: Lens { lock.withLock { _lens } }

    /// Zoom factors `setZoom(_:)` accepts for the current camera. `1...1` when zoom is not supported.
    public var zoomRange: ClosedRange<CGFloat> { lock.withLock { _zoomRange } }

    /// Called on a private serial queue for every video frame: 32BGRA, Metal compatible,
    /// upright, mirrored for a front camera. Late frames are dropped. The size changes when
    /// the rotation changes, so read it from each buffer.
    public var onFrame: (@Sendable (CVPixelBuffer) -> Void)? {
        get { lock.withLock { _onFrame } }
        set { lock.withLock { _onFrame = newValue } }
    }

    /// Called on the main queue whenever `state` changes.
    public var onStateChange: (@Sendable (State) -> Void)? {
        get { lock.withLock { _onStateChange } }
        set { lock.withLock { _onStateChange = newValue } }
    }

    /// True when this device seems to have a camera. False in the Simulator.
    public static var isCameraLikelyAvailable: Bool { device(for: .back) != nil }

    public override init() {
        super.init()
        videoOutput.videoSettings = [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true,
        ]
        videoOutput.alwaysDiscardsLateVideoFrames = true
        videoOutput.setSampleBufferDelegate(self, queue: frameQueue)
        photoOutput.maxPhotoQualityPrioritization = .quality
        #if !os(macOS)
        // The renderer reads frames as sRGB. Left on, the photo output could switch the camera to P3.
        session.automaticallyConfiguresCaptureDeviceForWideColor = false
        #endif

        AVCaptureDevice.self.addObserver(self, forKeyPath: Self.preferredCameraKey, options: [], context: nil)
        let center = NotificationCenter.default
        center.addObserver(self, selector: #selector(runtimeError(_:)), name: AVCaptureSession.runtimeErrorNotification, object: session)
        center.addObserver(self, selector: #selector(wasInterrupted(_:)), name: AVCaptureSession.wasInterruptedNotification, object: session)
        center.addObserver(self, selector: #selector(interruptionEnded(_:)), name: AVCaptureSession.interruptionEndedNotification, object: session)
    }

    deinit {
        AVCaptureDevice.self.removeObserver(self, forKeyPath: Self.preferredCameraKey)
        NotificationCenter.default.removeObserver(self)
        angleObservation?.invalidate()
        let session = session
        sessionQueue.async { if session.isRunning { session.stopRunning() } }
    }

    // MARK: Running

    /// Asks for camera access if needed (video only) and starts the camera. Call again with
    /// another lens to switch. The result is reported through `state`.
    public func start(lens: Lens = .back) async {
        guard Self.device(for: lens) != nil else { return setState(.unavailable) }
        guard await Self.requestAccess() else { return setState(.unauthorized) }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            sessionQueue.async { [self] in
                wantsRunning = true
                configure(lens: lens)
                done.resume()
            }
        }
    }

    /// Stops the camera. `state` becomes `.idle`.
    public func stop() {
        sessionQueue.async { [self] in
            wantsRunning = false
            if session.isRunning { session.stopRunning() }
            setState(.idle)
        }
    }

    /// Switches between the back and front camera.
    public func switchLens() async {
        await start(lens: lens == .back ? .front : .back)
    }

    /// Sets the zoom factor, clamped to `zoomRange`. Does nothing on macOS.
    public func setZoom(_ factor: CGFloat) {
        #if !os(macOS)
        sessionQueue.async { [self] in
            guard factor.isFinite, let device = input?.device, (try? device.lockForConfiguration()) != nil else { return }
            let range = zoomRange
            device.videoZoomFactor = min(max(factor, range.lowerBound), range.upperBound)
            device.unlockForConfiguration()
        }
        #endif
    }

    // MARK: Rotation

    /// Tells the camera how the interface is rotated so frames stay upright when the device
    /// and the interface disagree (rotation lock, for example). Without this call frames are
    /// level with gravity. `angleDegrees` is 0 for `UIInterfaceOrientation.portrait`, 90 for
    /// `.landscapeLeft`, 180 for `.portraitUpsideDown` and 270 for `.landscapeRight`.
    /// Ignored on the Mac, where cameras do not rotate.
    public func setInterfaceRotation(angleDegrees: CGFloat) {
        sessionQueue.async { [self] in
            interfaceRotation = angleDegrees
            applyRotation()
        }
    }

    /// The `AVCaptureConnection.videoRotationAngle` that makes frames upright for an interface
    /// rotation, assuming the usual iPhone sensor mounting. `degrees` uses the same scale as
    /// `setInterfaceRotation(angleDegrees:)` and snaps to the nearest quarter turn.
    public static func videoRotationAngle(interfaceRotationDegrees degrees: CGFloat, lens: Lens) -> CGFloat {
        let rotation = CGFloat(quarterTurns(degrees) * 90)
        // A sensor's own "up" is landscape, and a front camera sees the turn mirrored.
        let angle = lens == .back ? 90 + rotation : 90 - rotation
        return (angle + 360).truncatingRemainder(dividingBy: 360)
    }

    /// Quarter turns clockwise from portrait, 0 through 3, for any angle in degrees.
    static func quarterTurns(_ degrees: CGFloat) -> Int {
        guard degrees.isFinite else { return 0 }
        return (Int((degrees.remainder(dividingBy: 360) / 90).rounded()) + 4) % 4
    }

    /// The angle for upright frames and photos. Call on `sessionQueue`.
    private func frameAngle() -> CGFloat? {
        guard let coordinator else { return nil }
        #if os(iOS) && !targetEnvironment(macCatalyst)
        if let interfaceRotation {
            if #available(iOS 27.0, *) {
                // Knows how each camera is mounted, which differs across a foldable's cameras.
                let orientations: [AVCaptureVideoOrientation] = [.portrait, .landscapeLeft, .portraitUpsideDown, .landscapeRight]
                return coordinator.videoRotationAngleRelative(toDeviceOrientation: orientations[Self.quarterTurns(interfaceRotation)])
            }
            let facing: Lens = input?.device.position == .front ? .front : .back
            return Self.videoRotationAngle(interfaceRotationDegrees: interfaceRotation, lens: facing)
        }
        #endif
        return coordinator.videoRotationAngleForHorizonLevelCapture
    }

    private func applyRotation() {
        guard let angle = frameAngle(), let connection = videoOutput.connection(with: .video),
              connection.videoRotationAngle != angle, connection.isVideoRotationAngleSupported(angle) else { return }
        connection.videoRotationAngle = angle
    }

    // MARK: Photos

    /// Takes a full-quality still and returns HEIC or JPEG data with metadata. Orientation and
    /// front-camera mirroring match the live frames and are stored in the metadata, so decode
    /// with an orientation-aware API.
    public func capturePhoto() async throws -> Data {
        try await withCheckedThrowingContinuation { continuation in
            sessionQueue.async { [self] in
                guard session.isRunning, let connection = photoOutput.connection(with: .video), connection.isActive else {
                    return continuation.resume(throwing: CaptureError.notRunning)
                }
                if let angle = frameAngle(), connection.isVideoRotationAngleSupported(angle) {
                    connection.videoRotationAngle = angle
                }
                let settings = photoOutput.availablePhotoCodecTypes.contains(.hevc)
                    ? AVCapturePhotoSettings(format: [AVVideoCodecKey: AVVideoCodecType.hevc])
                    : AVCapturePhotoSettings()
                settings.maxPhotoDimensions = photoOutput.maxPhotoDimensions
                settings.photoQualityPrioritization = photoOutput.maxPhotoQualityPrioritization
                let id = settings.uniqueID
                let delegate = PhotoDelegate { [weak self] result in
                    self?.sessionQueue.async { self?.photoDelegates[id] = nil }
                    continuation.resume(with: result)
                }
                photoDelegates[id] = delegate // the output does not retain its delegate
                photoOutput.capturePhoto(with: settings, delegate: delegate)
            }
        }
    }

    // MARK: Setup

    private static func requestAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .video)
        default: return false
        }
    }

    /// Picks a camera facing the asked way: the system's choice if it faces that way, then a
    /// wide angle camera, then anything. Falls back to any camera at all (a Mac webcam, say).
    private static func device(for lens: Lens) -> AVCaptureDevice? {
        var types: [AVCaptureDevice.DeviceType] = [.builtInWideAngleCamera]
        #if os(iOS) && !targetEnvironment(macCatalyst)
        // A foldable has a camera on the inner and on the outer screen. Prefer the inner one:
        // it is the one facing the user when it is not suspended by the fold.
        if #available(iOS 27.1, *) { types += [.builtInInnerUltraWideCamera, .builtInOuterUltraWideCamera] }
        #endif
        #if !os(macOS)
        types += [.builtInTrueDepthCamera, .builtInDualWideCamera, .builtInDualCamera, .builtInTripleCamera,
                  .builtInUltraWideCamera, .builtInTelephotoCamera]
        #endif
        types += [.continuityCamera, .external]

        let all = AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .unspecified).devices
        let position: AVCaptureDevice.Position = lens == .back ? .back : .front
        let facing = all.filter { $0.position == position }
        let candidates = facing.isEmpty ? all : facing
        if let preferred = AVCaptureDevice.systemPreferredCamera, candidates.contains(preferred) { return preferred }
        return candidates.first { !$0.isSuspended } ?? candidates.first
    }

    /// Swaps in the camera for `lens` and starts the session. Call on `sessionQueue`.
    private func configure(lens: Lens) {
        guard let device = Self.device(for: lens) else { return setState(.unavailable) }
        let newInput: AVCaptureDeviceInput
        do { newInput = try AVCaptureDeviceInput(device: device) } catch {
            return setState(.failed(error.localizedDescription))
        }

        session.beginConfiguration()
        if let input { session.removeInput(input) }
        input = nil
        // Pick the preset before adding the input: an input cannot join a preset it does not support.
        session.sessionPreset = [.hd1920x1080, .hd1280x720]
            .first { device.supportsSessionPreset($0) && session.canSetSessionPreset($0) } ?? .high
        guard session.canAddInput(newInput) else {
            session.commitConfiguration()
            return setState(.failed(String(localized: "Camera could not start")))
        }
        session.addInput(newInput)
        input = newInput
        for output in [videoOutput, photoOutput] where !session.outputs.contains(output) && session.canAddOutput(output) {
            session.addOutput(output)
        }
        #if os(iOS) && !targetEnvironment(macCatalyst)
        // Keeps the camera on when the app shares the screen with another app.
        if session.isMultitaskingCameraAccessSupported { session.isMultitaskingCameraAccessEnabled = true }
        #endif
        session.commitConfiguration()

        // A webcam with no known position is mirrored only when the front lens was asked for.
        let mirrored = device.position == .front || (device.position == .unspecified && lens == .front)
        for output in [videoOutput, photoOutput] {
            guard let connection = output.connection(with: .video), connection.isVideoMirroringSupported else { continue }
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = mirrored
        }

        // The largest still this video format allows. Must be one of the format's own values.
        let photoSizes = device.activeFormat.supportedMaxPhotoDimensions
        if let largest = photoSizes.max(by: { Int($0.width) * Int($0.height) < Int($1.width) * Int($1.height) }) {
            photoOutput.maxPhotoDimensions = largest
        }

        var zoom: ClosedRange<CGFloat> = 1...1
        #if !os(macOS)
        let low = device.minAvailableVideoZoomFactor, high = device.maxAvailableVideoZoomFactor
        let recommended = device.activeFormat.systemRecommendedVideoZoomRange
        // Without a system recommendation stop at 10x: the format's own limit is far past useful.
        let top = min(high, recommended?.upperBound ?? 10)
        zoom = low...max(low, top)
        #endif
        lock.withLock {
            _lens = lens
            _zoomRange = zoom
        }

        let coordinator = AVCaptureDevice.RotationCoordinator(device: device, previewLayer: nil)
        self.coordinator = coordinator
        angleObservation = coordinator.observe(\.videoRotationAngleForHorizonLevelCapture, options: .new) { [weak self] _, _ in
            self?.sessionQueue.async { self?.applyRotation() }
        }
        applyRotation()

        if !session.isRunning { session.startRunning() }
        setState(session.isRunning ? .running : .failed(String(localized: "Camera could not start")))
    }

    private func setState(_ new: State) {
        let handler: (@Sendable (State) -> Void)? = lock.withLock {
            guard _state != new else { return nil }
            _state = new
            return _onStateChange
        }
        if let handler { DispatchQueue.main.async { handler(new) } }
    }

    // MARK: Camera changes

    private static let preferredCameraKey = "systemPreferredCamera"

    /// Key-value observing callback for the system's preferred camera, which changes when a
    /// foldable folds, a lid closes or a camera is plugged in. Not for callers.
    public override func observeValue(forKeyPath keyPath: String?, of object: Any?,
                                      change: [NSKeyValueChangeKey: Any]?, context: UnsafeMutableRawPointer?) {
        sessionQueue.async { [weak self] in
            guard let self, self.wantsRunning, let best = Self.device(for: self.lens), best != self.input?.device else { return }
            self.configure(lens: self.lens)
        }
    }

    // MARK: Interruptions

    @objc private func wasInterrupted(_ note: Notification) {
        var message = String(localized: "Camera paused")
        #if !os(macOS)
        if let raw = note.userInfo?[AVCaptureSessionInterruptionReasonKey] as? Int,
           let reason = AVCaptureSession.InterruptionReason(rawValue: raw) {
            switch reason {
            case .videoDeviceInUseByAnotherClient: message = String(localized: "Camera is in use by another app")
            case .videoDeviceNotAvailableWithMultipleForegroundApps: message = String(localized: "Camera is not available while several apps are on screen")
            case .videoDeviceNotAvailableDueToSystemPressure: message = String(localized: "Camera paused. Try again shortly")
            default: break
            }
        }
        #endif
        sessionQueue.async { [weak self] in
            guard let self, self.wantsRunning else { return }
            self.setState(.failed(message))
        }
    }

    /// The system restarts the session after an interruption. Report it, and start it if it did not.
    @objc private func interruptionEnded(_ note: Notification) {
        resume(orFailWith: String(localized: "Camera could not start"), restart: true)
    }

    @objc private func runtimeError(_ note: Notification) {
        let error = note.userInfo?[AVCaptureSessionErrorKey] as? AVError
        // A media services reset (iOS only) is the one runtime error a plain restart fixes.
        var restart = false
        #if !os(macOS)
        restart = error?.code == .mediaServicesWereReset
        #endif
        resume(orFailWith: error?.localizedDescription ?? String(localized: "Camera stopped"), restart: restart)
    }

    private func resume(orFailWith message: String, restart: Bool) {
        sessionQueue.async { [weak self] in
            guard let self, self.wantsRunning else { return }
            if restart, !self.session.isRunning { self.session.startRunning() }
            self.setState(self.session.isRunning ? .running : .failed(message))
        }
    }
}

extension CameraSession: AVCaptureVideoDataOutputSampleBufferDelegate {
    /// Capture callback. Forwards the frame to `onFrame`. Not for callers.
    public func captureOutput(_ output: AVCaptureOutput, didOutput sampleBuffer: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let buffer = sampleBuffer.imageBuffer, let handler = onFrame else { return }
        handler(buffer)
    }
}

/// Collects one photo and reports once the capture is over.
private final class PhotoDelegate: NSObject, AVCapturePhotoCaptureDelegate {
    private let completion: (Result<Data, Error>) -> Void
    private var data: Data?
    private var failure: Error?

    init(completion: @escaping (Result<Data, Error>) -> Void) {
        self.completion = completion
    }

    func photoOutput(_ output: AVCapturePhotoOutput, didFinishProcessingPhoto photo: AVCapturePhoto, error: Error?) {
        failure = error
        if error == nil { data = photo.fileDataRepresentation() }
    }

    // Always the last callback of a capture, also after an error.
    func photoOutput(_ output: AVCapturePhotoOutput, didFinishCaptureFor resolvedSettings: AVCaptureResolvedPhotoSettings, error: Error?) {
        if let data {
            completion(.success(data))
        } else {
            completion(.failure(error ?? failure ?? CameraSession.CaptureError.noData))
        }
    }
}
