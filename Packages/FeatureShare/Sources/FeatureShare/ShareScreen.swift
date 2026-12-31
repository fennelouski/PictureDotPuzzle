#if canImport(UIKit)
import CirclesCore
import CirclesExport
import CirclesModel
import CirclesPlatform
import SwiftUI
import UniformTypeIdentifiers

/// Exports a reveal as a video, GIF or picture sized for where it is going, then shares the file.
public struct ShareScreen: View {
    private var draft: ShareDraft { editor.draft }

    @Environment(AppRouter.self) private var router
    @Environment(AppSettings.self) private var settings
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var typeSize

    @State private var model = ShareModel()
    @State private var editor: ShareEditor
    @State private var showJourneyCaptions: Bool
    @State private var poster: Poster?
    @State private var fold = FoldGeometry.none
    @State private var showsFileExporter = false
    // CirclesModel has its own AppStorage type, so the SwiftUI one is spelled out.
    @SwiftUI.AppStorage("exportHEVC") private var usesHEVC = false

    public init(draft: ShareDraft) {
        _editor = State(initialValue: ShareEditor(draft: draft))
        _showJourneyCaptions = State(initialValue: draft.segments.contains { $0.caption != nil })
    }

    public var body: some View {
        NavigationStack {
            layout
                .readFold(into: $fold)
                .navigationTitle(String(localized: "Share"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(String(localized: "Done")) {
                            router.sheet = nil
                            dismiss()
                        }
                    }
                }
        }
        .task(id: posterKey) { await renderPoster() }
        .fileExporter(isPresented: $showsFileExporter,
                      document: model.output.map { ExportedFile(url: $0.url) },
                      contentType: model.output.flatMap { UTType(filenameExtension: $0.url.pathExtension) } ?? .data,
                      defaultFilename: draft.title.isEmpty ? "Circles" : draft.title) { result in
            if case .failure = result { model.note = String(localized: "Could not save the file.") }
        }
        .onDisappear { model.close() }
    }

    // MARK: Layout

    @ViewBuilder private var layout: some View {
        let split = FoldSplit(fold)
        if case .sideBySide(let leading, let trailing) = split {
            // The open Duo: preview on one pane, options on the other, nothing across the crease.
            HStack(spacing: 0) {
                preview.padding(CirclesMetrics.spacingL).frame(width: leading.width)
                Color.clear.frame(width: max(0, trailing.minX - leading.maxX))
                optionsPane
            }
        } else if fold.size.width >= 640 {
            HStack(spacing: 0) {
                preview.padding(CirclesMetrics.spacingL).frame(width: min(fold.size.width * 0.42, 440))
                optionsPane
            }
        } else {
            scrollingOptions { preview.frame(maxHeight: 300) }
        }
    }

    private var optionsPane: some View {
        scrollingOptions { EmptyView() }.frame(maxWidth: .infinity)
    }

    private func scrollingOptions(@ViewBuilder header: () -> some View) -> some View {
        ScrollView {
            VStack(spacing: CirclesMetrics.spacingXL) {
                header()
                if let output = model.output {
                    resultView(output)
                } else {
                    Group {
                        if draft.segments.count > 1 {
                            journeyNote
                            captionOptions.circlesCard()
                        }
                        formatPicker
                        options
                    }
                    .disabled(model.isExporting)
                }
            }
            .padding(CirclesMetrics.spacingL)
            .readableWidth()
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if model.output == nil {
                actionBar
                    .padding(CirclesMetrics.spacingL)
                    .readableWidth()
                    .background(.bar)
            }
        }
    }

    // MARK: Preview

    private var preview: some View {
        VStack(spacing: CirclesMetrics.spacingS) {
            let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
            Color(red: Double(draft.background.x), green: Double(draft.background.y), blue: Double(draft.background.z))
                .aspectRatio(preset.aspectRatio, contentMode: .fit)
                .overlay {
                    if let image = currentPoster?.image {
                        Image(decorative: image, scale: 1).resizable()
                    } else if currentPoster != nil {
                        Image(systemName: "photo").font(.largeTitle).foregroundStyle(.secondary)
                    } else {
                        ProgressView()
                    }
                }
                .clipShape(shape)
                .overlay { shape.strokeBorder(.separator) }
                .accessibilityElement()
                .accessibilityLabel(String(localized: "Preview"))
                .accessibilityIdentifier(currentPoster?.image != nil ? "share-preview-ready" : "share-preview-pending")
                .accessibilityAddTraits(.isImage)
            VStack(spacing: 2) {
                Text(preset.sizeLabel).font(.subheadline.weight(.semibold)).monospacedDigit()
                Text(kindTitle(preset.kind)).font(.footnote).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
        }
        .frame(maxWidth: .infinity)
    }

    private func renderPoster() async {
        // Debounce typing and quick taps; the first render starts at once.
        if poster != nil { try? await Task.sleep(for: .milliseconds(250)) }
        guard !Task.isCancelled else { return }
        let key = posterKey
        let request = makeRequest()
        let image = await Task.detached(priority: .userInitiated) { try? Exporter.poster(request) }.value
        guard !Task.isCancelled, key == posterKey else { return }
        poster = Poster(key: key, image: image)
    }

    // MARK: Options

    private var journeyNote: some View {
        VStack(alignment: .leading, spacing: CirclesMetrics.spacingXS) {
            Label(String(localized: "Journeys") + " · " + CirclesText.pictures(draft.segments.count), systemImage: "square.stack").font(.headline)
            Text(preset.kind == .still ? String(localized: "Only the last picture will be saved.") : String(localized: "The preview shows the last picture."))
                .font(.subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var formatPicker: some View {
        let columns = typeSize.isAccessibilitySize
            ? [GridItem(.flexible())]
            : [GridItem(.adaptive(minimum: 220), spacing: CirclesMetrics.spacingM, alignment: .top)]
        return VStack(spacing: CirclesMetrics.spacingL) {
            ForEach([ExportPreset.Kind.video, .gif, .still], id: \.self) { kind in
                VStack(spacing: CirclesMetrics.spacingM) {
                    SectionHeader(kindTitle(kind), systemImage: kindSymbol(kind))
                    LazyVGrid(columns: columns, spacing: CirclesMetrics.spacingM) {
                        ForEach(ExportPreset.all.filter { $0.kind == kind }) { presetCard($0) }
                    }
                }
            }
        }
    }

    private func presetCard(_ item: ExportPreset) -> some View {
        let isSelected = item.id == preset.id
        let shape = RoundedRectangle(cornerRadius: CirclesMetrics.cornerCard, style: .continuous)
        return Button {
            guard !isSelected else { return }
            settings.lastPresetID = item.id
            Haptics.shared.select()
        } label: {
            HStack(spacing: CirclesMetrics.spacingM) {
                RoundedRectangle(cornerRadius: 3, style: .continuous)
                    .strokeBorder(lineWidth: 2)
                    .aspectRatio(item.aspectRatio, contentMode: .fit)
                    .frame(width: 32, height: 32)
                    .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).font(.body.weight(.semibold))
                    Text(item.destinations).font(.footnote).foregroundStyle(.secondary)
                    Text(item.sizeLabel).font(.footnote).monospacedDigit().foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
            }
            .padding(CirclesMetrics.spacingM)
            .frame(maxWidth: .infinity, minHeight: CirclesMetrics.minTapTarget, maxHeight: .infinity, alignment: .leading)
            .background(isSelected ? AnyShapeStyle(.tint.opacity(0.14)) : AnyShapeStyle(.fill.tertiary), in: shape)
            .overlay { if isSelected { shape.strokeBorder(.tint, lineWidth: 2) } }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var options: some View {
        @Bindable var settings = settings
        return VStack(spacing: CirclesMetrics.spacingM) {
            SectionHeader(String(localized: "Options"), systemImage: "slider.horizontal.3")
            VStack(alignment: .leading, spacing: CirclesMetrics.spacingM) {
                if preset.kind != .still {
                    VStack(alignment: .leading, spacing: CirclesMetrics.spacingXS) {
                        ViewThatFits(in: .horizontal) {
                            HStack {
                                Text(String(localized: "Length"))
                                Spacer()
                                Text(seconds(settings.exportSeconds)).foregroundStyle(.secondary).monospacedDigit()
                            }
                            VStack(alignment: .leading) {
                                Text(String(localized: "Length"))
                                Text(seconds(settings.exportSeconds)).foregroundStyle(.secondary).monospacedDigit()
                            }
                        }
                        .accessibilityHidden(true)
                        Slider(value: $settings.exportSeconds, in: 3...20, step: 1)
                            .frame(minHeight: CirclesMetrics.minTapTarget)
                            .accessibilityLabel(String(localized: "Length"))
                            .accessibilityValue(seconds(settings.exportSeconds))
                    }
                    Divider()
                }
                if preset.kind == .video {
                    toggle(String(localized: "Sound"), isOn: $settings.exportSound)
                }
                toggle(String(localized: "End on the photo"), isOn: $settings.exportEndsWithPhoto)
                toggle(String(localized: "Circles mark"), isOn: $settings.exportWatermark)
                if draft.segments.count == 1 { captionOptions }
                if preset.kind == .video {
                    Divider()
                    Text(String(localized: "File")).frame(maxWidth: .infinity, alignment: .leading)
                    FlowLayout {
                        Chip(String(localized: "Most compatible"), isSelected: !usesHEVC) { usesHEVC = false }
                        Chip(String(localized: "Smaller file"), isSelected: usesHEVC) { usesHEVC = true }
                    }
                    Text(usesHEVC ? String(localized: "HEVC. Some older apps cannot play it.") : String(localized: "H.264. Plays everywhere."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .circlesCard()
        }
    }

    private var captionOptions: some View {
        @Bindable var settings = settings
        return VStack(alignment: .leading, spacing: CirclesMetrics.spacingS) {
            toggle(String(localized: "Caption"), isOn: $settings.exportCaption)
            if settings.exportCaption {
                if draft.segments.count > 1 && preset.kind != .still {
                    let count = editor.indices(for: preset).filter { editor.caption(at: $0, enabled: true) != nil }.count
                    DisclosureGroup(isExpanded: $showJourneyCaptions) {
                        Text(String(localized: "Turn off Caption to leave all captions out of this export."))
                            .font(.footnote).foregroundStyle(.secondary)
                        captionFields
                    } label: {
                        Text(count == 0 ? String(localized: "Add captions") : String(localized: "Edit captions") + " (\(count.formatted()))")
                            .frame(minHeight: CirclesMetrics.minTapTarget)
                    }
                } else {
                    captionFields
                }
            }
        }
    }

    private var captionFields: some View {
        ForEach(editor.indices(for: preset), id: \.self) { index in
            VStack(alignment: .leading, spacing: CirclesMetrics.spacingXS) {
                if draft.segments.count > 1 {
                    Text(String(localized: "Picture") + " " + (index + 1).formatted()).font(.subheadline.weight(.semibold))
                }
                TextField(String(localized: "Caption"), text: $editor.captions[index], axis: .vertical)
                    .textFieldStyle(.roundedBorder)
                    .frame(minHeight: CirclesMetrics.minTapTarget)
                    .accessibilityLabel(draft.segments.count > 1 ? String(localized: "Caption") + " · " + String(localized: "Picture") + " " + (index + 1).formatted() : String(localized: "Caption"))
            }
        }
    }

    private func toggle(_ title: String, isOn: Binding<Bool>) -> some View {
        Toggle(title, isOn: isOn).frame(minHeight: CirclesMetrics.minTapTarget)
    }

    // MARK: Export

    @ViewBuilder private var actionBar: some View {
        switch model.phase {
        case .idle, .done:
            CirclesPillButton(String(localized: "Export"), fullWidth: true, action: startExport)
        case .exporting(let fraction):
            VStack(spacing: CirclesMetrics.spacingM) {
                ProgressView(value: fraction) {
                    Text(String(localized: "Exporting"))
                } currentValueLabel: {
                    Text(fraction, format: .percent.precision(.fractionLength(0))).monospacedDigit()
                }
                CirclesPillButton(String(localized: "Cancel"), prominent: false, fullWidth: true) { model.cancel() }
            }
        case .failed(let message):
            VStack(spacing: CirclesMetrics.spacingM) {
                Label(message, systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline)
                    .frame(maxWidth: .infinity, alignment: .leading)
                CirclesPillButton(String(localized: "Retry"), systemImage: "arrow.clockwise", fullWidth: true, action: startExport)
            }
        }
    }

    private func resultView(_ output: ShareModel.Output) -> some View {
        VStack(spacing: CirclesMetrics.spacingL) {
            VStack(spacing: CirclesMetrics.spacingXS) {
                Label(kindTitle(output.kind) + " · " + String(localized: "Ready"), systemImage: "checkmark.circle.fill").font(.title3.weight(.semibold))
                Text(detail(output)).font(.subheadline).foregroundStyle(.secondary).monospacedDigit()
            }
            .multilineTextAlignment(.center)
            ShareLink(item: output.url) {
                HStack(spacing: CirclesMetrics.spacingS) {
                    Image(systemName: "square.and.arrow.up").accessibilityHidden(true)
                    Text(String(localized: "Share"))
                }
            }
            .buttonStyle(CirclesPillButtonStyle(prominent: true, fullWidth: true))
            if model.canSaveToPhotos {
                switch model.photos {
                case .idle:
                    CirclesPillButton(String(localized: "Save to Photos"), systemImage: "square.and.arrow.down", prominent: false, fullWidth: true) {
                        model.saveToPhotos()
                    }
                case .saving:
                    CirclesPillButton(String(localized: "Saving"), systemImage: "square.and.arrow.down", prominent: false, fullWidth: true) {}
                        .disabled(true)
                case .saved:
                    CirclesPillButton(String(localized: "Saved to Photos"), systemImage: "checkmark", prominent: false, fullWidth: true) {}
                        .disabled(true)
                }
            }
            CirclesPillButton(String(localized: "Save to Files"), systemImage: "folder", prominent: false, fullWidth: true) {
                showsFileExporter = true
            }
            if let note = model.note {
                Label(note, systemImage: "exclamationmark.triangle.fill").font(.subheadline)
            }
            CirclesPillButton(String(localized: "Export another"), systemImage: "arrow.counterclockwise", prominent: false, fullWidth: true) {
                model.exportAnother()
            }
        }
    }

    private func startExport() {
        model.export(makeRequest(), library: library)
    }

    private func makeRequest() -> ExportRequest {
        editor.request(preset: preset, settings: settings, usesHEVC: usesHEVC)
    }

    // MARK: Values

    private var preset: ExportPreset {
        ExportPreset.all.first { $0.id == settings.lastPresetID } ?? .story
    }

    /// Invalidate the displayed image immediately, including when captions are turned off.
    private var currentPoster: Poster? {
        poster?.key == posterKey ? poster : nil
    }

    private var posterKey: [String] {
        [draft.id.uuidString, preset.id, "\(settings.exportWatermark)"] +
            editor.indices(for: preset).map { editor.caption(at: $0, enabled: settings.exportCaption) ?? "" }
    }

    private func kindTitle(_ kind: ExportPreset.Kind) -> String {
        switch kind {
        case .video: String(localized: "Video")
        case .gif: "GIF"
        case .still: String(localized: "Picture")
        }
    }

    private func kindSymbol(_ kind: ExportPreset.Kind) -> String {
        switch kind {
        case .video: "film"
        case .gif: "square.stack.3d.forward.dottedline"
        case .still: "photo"
        }
    }

    private func seconds(_ value: Double) -> String {
        Duration.seconds(Int(value.rounded())).formatted(.units(allowed: [.minutes, .seconds], width: .wide))
    }

    private func detail(_ output: ShareModel.Output) -> String {
        let size = ByteCountFormatter.string(fromByteCount: output.bytes, countStyle: .file)
        guard let duration = output.duration else { return size }
        return "\(size), \(seconds(max(1, duration)))"
    }
}

private struct Poster {
    let key: [String]
    let image: CGImage?
}
#endif
