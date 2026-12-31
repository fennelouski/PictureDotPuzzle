import CirclesCore
import CirclesExport
import CirclesModel
import Foundation

/// Edits last only for the lifetime of one Share sheet. A saved preference enables
/// drawing text, but never supplies text or selects an idea on the player's behalf.
struct ShareEditor {
    let draft: ShareDraft
    var captions: [String]

    init(draft: ShareDraft) {
        self.draft = draft
        captions = draft.segments.map { $0.caption ?? "" }
    }

    /// A still is the final picture. Keep its original index when switching formats.
    func indices(for preset: ExportPreset) -> Range<Int> {
        let indices = draft.segments.indices
        return preset.kind == .still ? indices.suffix(1) : indices
    }

    func caption(at index: Int, enabled: Bool) -> String? {
        guard enabled else { return nil }
        let text = captions[index].trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }

    /// Both the preview and the file use this exact conversion.
    @MainActor
    func request(preset: ExportPreset, settings: AppSettings, usesHEVC: Bool) -> ExportRequest {
        let segments = indices(for: preset).map { index in
            let source = draft.segments[index]
            return ExportSegment(image: source.image, focus: source.focus, grid: source.grid, events: source.events,
                                 caption: caption(at: index, enabled: settings.exportCaption))
        }
        var request = ExportRequest(segments: segments, style: draft.style, background: draft.background, preset: preset)
        request.revealDuration = settings.exportSeconds
        request.endsWithPhoto = settings.exportEndsWithPhoto
        request.watermark = settings.exportWatermark ? "Circles" : nil
        request.includeSound = settings.exportSound && preset.kind == .video
        request.codec = usesHEVC ? .hevc : .h264
        if segments.count > 1 { request.maxDuration = min(request.maxDuration, 59) }
        return request
    }
}
