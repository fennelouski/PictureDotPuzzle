#if canImport(UIKit)
import CirclesContent
import CirclesModel
import CirclesPlatform
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Make a picture from emoji, a Memoji sticker or a pasted image.
public struct EmojiComposerScreen: View {
    @Environment(AppRouter.self) private var router
    @State private var text = ""
    /// A sticker already placed on its backdrop. Set means the sticker is the picture.
    @State private var sticker: CGImage?
    @State private var preview: CGImage?
    @State private var message: String?
    @State private var isSaving = false

    public init() {}

    private var emojis: [String] { Array(EmojiRenderer.emojis(in: text).prefix(24)) }
    private var card: RoundedRectangle { RoundedRectangle(cornerRadius: CirclesMetrics.cornerCard, style: .continuous) }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: CirclesMetrics.spacingL) {
                    previewCard
                    field
                    Text(String(localized: "Open the emoji keyboard and choose a Memoji sticker."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    if let message {
                        Label(message, systemImage: "exclamationmark.triangle").font(.footnote)
                    }
                    CirclesPillButton(String(localized: "Play"), systemImage: "play.fill", fullWidth: true, action: play)
                        .disabled(isSaving || (sticker == nil && emojis.isEmpty))
                    ForEach(EmojiBank.categories, id: \.self) { category in
                        SectionHeader(NSLocalizedString("category." + category, value: category, comment: "Emoji group"))
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 48), spacing: CirclesMetrics.spacingXS)],
                                  spacing: CirclesMetrics.spacingXS) {
                            ForEach(EmojiBank.all.filter { $0.category == category }, id: \.self) { entry in
                                Button {
                                    guard emojis.count < 24 else { return }
                                    text += entry.emoji
                                    Haptics.shared.select()
                                } label: {
                                    Text(entry.emoji)
                                        .font(.title)
                                        .frame(minWidth: CirclesMetrics.minTapTarget, minHeight: CirclesMetrics.minTapTarget)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel(entry.localizedName)
                            }
                        }
                    }
                }
                .padding(CirclesMetrics.spacingL)
                .readableWidth()
            }
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle(String(localized: "Emoji"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(String(localized: "Cancel")) { router.sheet = nil } }
            }
            .task(id: text) { await renderPreview() }
        }
    }

    private var previewCard: some View {
        ZStack {
            card.fill(.fill.tertiary)
            if let preview {
                Image(decorative: preview, scale: 1).resizable().scaledToFit().clipShape(card)
            } else {
                Image(systemName: "face.smiling").font(.system(size: 56)).foregroundStyle(.tertiary)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .frame(maxWidth: 220)
        .frame(maxWidth: .infinity)
        .accessibilityElement()
        .accessibilityLabel(preview == nil ? String(localized: "No picture yet") : sticker != nil ? String(localized: "Sticker picture") : String(localized: "Picture") + " · " + emojis.joined(separator: " "))
    }

    private var field: some View {
        HStack(spacing: CirclesMetrics.spacingS) {
            StickerField(text: $text, onImage: use(sticker:))
                .overlay(alignment: .leading) {
                    if text.isEmpty {
                        Text(sticker == nil ? String(localized: "Type emoji") : String(localized: "Sticker chosen"))
                            .font(.title3)
                            .foregroundStyle(.tertiary)
                            .allowsHitTesting(false)
                            .accessibilityHidden(true)
                    }
                }
            if !text.isEmpty || sticker != nil {
                Button {
                    text = ""
                    sticker = nil
                    preview = nil
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)
                        .frame(minWidth: CirclesMetrics.minTapTarget, minHeight: CirclesMetrics.minTapTarget)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "Clear"))
            }
        }
        .padding(.horizontal, CirclesMetrics.spacingM)
        .padding(.vertical, CirclesMetrics.spacingXS)
        .background(.fill.tertiary, in: card)
    }

    private func renderPreview() async {
        let emojis = emojis
        guard !emojis.isEmpty else {
            if sticker == nil { preview = nil }
            return
        }
        sticker = nil
        let image = await Task.detached(priority: .userInitiated) { Self.render(emojis) }.value
        if !Task.isCancelled { preview = image }
    }

    /// Same look as `PictureLoader` gives `.emoji` sources, so the preview matches the game.
    private nonisolated static func render(_ emojis: [String]) -> CGImage? {
        let size = CGSize(width: 768, height: 768)
        if emojis.count == 1 { return EmojiRenderer.render(emoji: emojis[0], pixelSize: size, backdrop: .auto) }
        let seed = UInt64(emojis.joined().unicodeScalars.reduce(7) { $0 &* 31 &+ Int($1.value) } & 0xFFFF)
        return EmojiRenderer.compose(emojis: emojis, pixelSize: size, backdrop: .auto,
                                     layout: emojis.count <= 4 ? .row : .grid, seed: seed)
    }

    private func use(sticker image: UIImage) {
        message = nil
        Task {
            let rendered = await Task.detached(priority: .userInitiated) { () -> CGImage? in
                guard let source = Self.upright(image) else { return nil }
                return EmojiRenderer.render(sticker: source, pixelSize: CGSize(width: 1024, height: 1024),
                                            backdrop: .auto(for: source))
            }.value
            guard let rendered else {
                message = String(localized: "That sticker could not be used.")
                return
            }
            sticker = rendered
            preview = rendered
            text = ""
            Haptics.shared.select()
        }
    }

    /// The image's pixels with its orientation applied, at most 2048 on the longer side.
    private nonisolated static func upright(_ image: UIImage) -> CGImage? {
        let width = image.size.width * image.scale, height = image.size.height * image.scale
        guard width > 0, height > 0 else { return nil }
        let shrink = min(1, 2048 / max(width, height))
        if shrink == 1, image.imageOrientation == .up, let cgImage = image.cgImage { return cgImage }
        let size = CGSize(width: (width * shrink).rounded(), height: (height * shrink).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        return UIGraphicsImageRenderer(size: size, format: format)
            .image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }.cgImage
    }

    private func play() {
        if let sticker {
            isSaving = true
            Task {
                defer { isSaving = false }
                do {
                    let item = try await Task.detached { try PictureLoader.importImage(sticker, title: "Memoji") }.value
                    router.play([item], title: "Memoji")
                } catch {
                    message = String(localized: "That sticker could not be saved.")
                }
            }
        } else if let first = emojis.first {
            let title = EmojiBank.all.first { $0.emoji == first }?.localizedName ?? String(localized: "Emoji")
            router.play([SessionItem(title: title, source: .emoji(emojis.joined()))], title: title)
        }
    }
}

// MARK: - Text view that also takes stickers and pasted images

/// Emoji text plus Memoji stickers, Genmoji and pasted images, which SwiftUI's TextField cannot receive.
private struct StickerField: UIViewRepresentable {
    @Binding var text: String
    let onImage: (UIImage) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> StickerTextView {
        let view = StickerTextView()
        view.delegate = context.coordinator
        view.onImage = onImage
        view.supportsAdaptiveImageGlyph = true
        view.pasteConfiguration = UIPasteConfiguration(acceptableTypeIdentifiers: [UTType.image.identifier, UTType.text.identifier])
        view.font = Coordinator.font
        view.adjustsFontForContentSizeCategory = true
        view.backgroundColor = .clear
        view.isScrollEnabled = false
        view.textContainer.lineFragmentPadding = 0
        view.accessibilityLabel = String(localized: "Emoji")
        return view
    }

    func updateUIView(_ view: StickerTextView, context: Context) {
        context.coordinator.parent = self
        view.onImage = onImage
        if view.text != text, view.markedTextRange == nil { view.text = text }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: StickerTextView, context: Context) -> CGSize? {
        guard let width = proposal.width, width.isFinite, width > 0 else { return nil }
        let fitted = uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        return CGSize(width: width, height: max(CirclesMetrics.minTapTarget, fitted.height))
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        static var font: UIFont { .preferredFont(forTextStyle: .title1) }
        var parent: StickerField

        init(_ parent: StickerField) { self.parent = parent }

        func textViewDidChange(_ textView: UITextView) {
            guard textView.markedTextRange == nil else { return }
            if let image = Self.insertedImage(in: textView.attributedText) {
                // The sticker becomes the picture; it does not stay in the text.
                textView.text = parent.text
                textView.font = Self.font
                parent.onImage(image)
                return
            }
            let kept = EmojiRenderer.emojis(in: textView.text).prefix(24).joined()
            if kept != textView.text { textView.text = kept }
            parent.text = kept
        }

        /// A Memoji sticker or Genmoji arrives as an adaptive image glyph or as a text attachment.
        static func insertedImage(in attributed: NSAttributedString) -> UIImage? {
            var found: UIImage?
            attributed.enumerateAttributes(in: NSRange(location: 0, length: attributed.length)) { attributes, _, stop in
                if let glyph = attributes[.adaptiveImageGlyph] as? NSAdaptiveImageGlyph {
                    found = UIImage(data: glyph.imageContent)
                } else if let attachment = attributes[.attachment] as? NSTextAttachment {
                    found = attachment.image
                        ?? (attachment.contents ?? attachment.fileWrapper?.regularFileContents).flatMap { UIImage(data: $0) }
                }
                if found != nil { stop.pointee = true }
            }
            return found
        }
    }
}

private final class StickerTextView: UITextView {
    var onImage: ((UIImage) -> Void)?

    /// Opens on the emoji keyboard when the player has it.
    override var textInputMode: UITextInputMode? {
        UITextInputMode.activeInputModes.first { $0.primaryLanguage == "emoji" } ?? super.textInputMode
    }

    override func canPerformAction(_ action: Selector, withSender sender: Any?) -> Bool {
        if action == #selector(paste(_:)), UIPasteboard.general.hasImages { return true }
        return super.canPerformAction(action, withSender: sender)
    }

    override func paste(_ sender: Any?) {
        if UIPasteboard.general.hasImages, let image = UIPasteboard.general.image {
            onImage?(image)
        } else {
            super.paste(sender)
        }
    }

    override func paste(itemProviders: [NSItemProvider]) {
        guard let provider = itemProviders.first(where: { $0.canLoadObject(ofClass: UIImage.self) }) else {
            return super.paste(itemProviders: itemProviders)
        }
        _ = provider.loadObject(ofClass: UIImage.self) { [weak self] object, _ in
            guard let image = object as? UIImage else { return }
            DispatchQueue.main.async { self?.onImage?(image) }
        }
    }
}
#endif
