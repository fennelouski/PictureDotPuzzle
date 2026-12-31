#if canImport(UIKit)
import CirclesCore
import CirclesExport
import CirclesModel
import CirclesPlatform
import Foundation
import Observation
import os
import Photos
import SwiftUI
import UniformTypeIdentifiers

/// Runs one export at a time off the main thread and owns the finished file until it is no longer needed.
@MainActor @Observable
final class ShareModel {
    struct Output: Sendable {
        let url: URL
        let kind: ExportPreset.Kind
        let bytes: Int64
        /// Seconds, nil for a picture.
        let duration: Double?
    }

    enum Phase {
        case idle, exporting(Double), done(Output), failed(String)
    }

    enum PhotosState { case idle, saving, saved }

    private(set) var phase = Phase.idle
    private(set) var photos = PhotosState.idle
    /// False once Photos access is denied or restricted, which hides the button.
    private(set) var canSaveToPhotos = ShareModel.photosAllowed(PHPhotoLibrary.authorizationStatus(for: .addOnly))
    /// A short message under the result buttons.
    var note: String?

    @ObservationIgnored private var task: Task<Void, Never>?
    /// Bumped whenever a run is started, cancelled or abandoned, so a late result is thrown away.
    @ObservationIgnored private var run = 0
    @ObservationIgnored private var isClosed = false

    var isExporting: Bool {
        if case .exporting = phase { true } else { false }
    }

    var output: Output? {
        if case .done(let output) = phase { output } else { nil }
    }

    func export(_ request: ExportRequest, library: Library) {
        discard()
        run += 1
        let run = run
        phase = .exporting(0)
        let lastPercent = OSAllocatedUnfairLock(initialState: 0)
        task = Task.detached(priority: .userInitiated) { [self] in
            do {
                let url = try await Exporter.export(request) { fraction in
                    // One update per whole percent, not one per frame.
                    let percent = min(100, Int(fraction * 100))
                    let isNew = lastPercent.withLock { last in
                        guard percent > last else { return false }
                        last = percent
                        return true
                    }
                    if isNew { Task { @MainActor in self.report(Double(percent) / 100, run: run) } }
                }
                let bytes = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
                let duration = request.preset.kind == .still ? nil : Exporter.timeline(for: request).duration
                await finish(Output(url: url, kind: request.preset.kind, bytes: bytes, duration: duration), run: run, library: library)
            } catch {
                await fail(error, run: run)
            }
        }
    }

    func cancel() {
        run += 1
        task?.cancel()
        phase = .idle
    }

    /// Back to the options, dropping the finished file.
    func exportAnother() {
        discard()
        phase = .idle
    }

    /// The sheet is going away: stop work and remove the temp file.
    func close() {
        isClosed = true
        run += 1
        task?.cancel()
        if photos != .saving { discard() }
    }

    func saveToPhotos() {
        guard let output, photos == .idle else { return }
        photos = .saving
        note = nil
        Task {
            let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
            if status == .authorized || status == .limited {
                do {
                    // The file goes in as it is, so a GIF keeps its animation.
                    try await PHPhotoLibrary.shared().performChanges {
                        PHAssetCreationRequest.forAsset()
                            .addResource(with: output.kind == .video ? .video : .photo, fileURL: output.url, options: nil)
                    }
                    photos = .saved
                } catch {
                    photos = .idle
                    note = String(localized: "Could not save to Photos.")
                }
            } else {
                photos = .idle
                canSaveToPhotos = false
                note = String(localized: "Photos access is off. Save to Files instead.")
            }
            if isClosed { Self.remove(output.url) }
        }
    }

    private func report(_ fraction: Double, run: Int) {
        guard run == self.run, isExporting else { return }
        phase = .exporting(fraction)
    }

    private func finish(_ output: Output, run: Int, library: Library) {
        guard run == self.run, !isClosed else { return Self.remove(output.url) }
        phase = .done(output)
        photos = .idle
        note = nil
        library.recordExport()
        Haptics.shared.success()
    }

    private func fail(_ error: Error, run: Int) {
        guard run == self.run else { return }
        phase = error is CancellationError ? .idle : .failed(error.localizedDescription)
        if case .failed = phase { Haptics.shared.failure() }
    }

    private func discard() {
        if let output { Self.remove(output.url) }
        photos = .idle
        note = nil
    }

    private nonisolated static func remove(_ url: URL) {
        Task.detached(priority: .utility) { try? FileManager.default.removeItem(at: url) }
    }

    private nonisolated static func photosAllowed(_ status: PHAuthorizationStatus) -> Bool {
        status != .denied && status != .restricted
    }
}

/// Hands a finished export to the system file exporter without loading it into memory first.
struct ExportedFile: FileDocument {
    static let readableContentTypes: [UTType] = [.mpeg4Movie, .quickTimeMovie, .gif, .png, .jpeg, .data]
    let url: URL

    init(url: URL) { self.url = url }

    init(configuration: ReadConfiguration) throws { throw CocoaError(.featureUnsupported) }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { try FileWrapper(url: url) }
}
#endif
