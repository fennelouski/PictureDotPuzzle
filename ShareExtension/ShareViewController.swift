import SwiftUI
import UIKit
import UniformTypeIdentifiers
#if canImport(CirclesInbox)
import CirclesInbox
#endif

/// Share sheet entry point. Copies shared images and web links into the inbox the app reads.
@objc(ShareViewController)
final class ShareViewController: UIViewController {
    private var state = ShareState.working { didSet { host.rootView = makeView() } }
    private lazy var host = UIHostingController(rootView: makeView())
    private var importTask: Task<Void, Never>?
    private var isOpening = false
    private var isFinished = false

    override func viewDidLoad() {
        super.viewDidLoad()
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        preferredContentSize = CGSize(width: 360, height: 320)

        let providers = Array((extensionContext?.inputItems ?? [])
            .compactMap { ($0 as? NSExtensionItem)?.attachments }
            .joined()
            .prefix(ShareImport.maxItems))
        importTask = Task { [weak self] in
            let summary = await ShareImport.run(providers)
            guard let self, !self.isFinished else { return }
            self.show(summary)
        }
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        finish() // swiped away: stop importing and end the request
    }

    private func makeView() -> ShareView {
        ShareView(
            state: state,
            open: { [weak self] in self?.openApp() },
            close: { [weak self] in self?.finish() }
        )
    }

    private func show(_ summary: ShareImport.Summary) {
        guard summary.added > 0 else {
            state = .failed(reason: (summary.failure ?? .unsupported).message)
            UIAccessibility.post(notification: .screenChanged, argument: nil)
            return
        }
        // "Unsupported" is not worth a note here: a link often arrives with a title that has no link in it.
        let partial = summary.failure.map { $0 > .unsupported } ?? false
        state = .done(detail: partial ? "Some items could not be added." : nil)
        UIAccessibility.post(notification: .screenChanged, argument: nil)
        // Leave the sheet up for people who need longer to reach the buttons.
        guard !UIAccessibility.isVoiceOverRunning, !UIAccessibility.isSwitchControlRunning else { return }
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(4))
            self?.finish()
        }
    }

    /// Opens the app on its inbox. Extensions have no `UIApplication.shared`, so find the
    /// application object on the responder chain and use the modern open call.
    private func openApp() {
        guard !isFinished, !isOpening else { return }
        isOpening = true
        var responder: UIResponder? = self
        while let current = responder, !(current is UIApplication) { responder = current.next }
        guard let application = responder as? UIApplication else { return finish() }
        application.open(CirclesLink.inbox, options: [:]) { [weak self] _ in self?.finish() }
    }

    /// Ends the request exactly once: completed after a successful add, cancelled otherwise.
    private func finish() {
        guard !isFinished else { return }
        isFinished = true
        importTask?.cancel()
        if case .done = state {
            extensionContext?.completeRequest(returningItems: nil)
        } else {
            extensionContext?.cancelRequest(withError: CocoaError(.userCancelled))
        }
    }
}

private enum ShareState: Equatable {
    case working
    case done(detail: String?)
    case failed(reason: String)
}

private struct ShareView: View {
    let state: ShareState
    let open: () -> Void
    let close: () -> Void

    var body: some View {
        VStack(spacing: 16) {
            switch state {
            case .working:
                ProgressView().controlSize(.large)
                Text("Adding to Circles").font(.headline)
                Button("Cancel", action: close)
            case .done(let detail):
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 52))
                    .foregroundStyle(.green)
                    .accessibilityHidden(true)
                Text("Added to Circles").font(.title3.weight(.semibold))
                if let detail {
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                }
                Button(action: open) {
                    Text("Open Circles").frame(maxWidth: 260)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                Button("Done", action: close)
            case .failed(let reason):
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: 52))
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                Text(reason).font(.headline)
                Button(action: close) {
                    Text("Close").frame(maxWidth: 260)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
            }
        }
        .multilineTextAlignment(.center)
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
        .animation(.default, value: state)
    }
}

/// Loads shared attachments into the inbox. File work happens on the item providers'
/// background queues and in `run`, never on the main thread.
private nonisolated enum ShareImport {
    static let maxItems = 10

    /// Ordered so the most useful reason wins when several items fail.
    enum Failure: Int, Comparable {
        case unsupported, failed, tooLarge, unavailable

        static func < (a: Failure, b: Failure) -> Bool { a.rawValue < b.rawValue }

        var message: String {
            switch self {
            case .unsupported: return "Circles can add images and web links."
            case .failed: return "Could not add that item."
            case .tooLarge: return "That image is too large."
            case .unavailable: return "Sharing to Circles is not available."
            }
        }
    }

    struct Summary {
        var added = 0
        var failure: Failure?
    }

    private enum Loaded {
        case stored(InboxItem)
        case link(URL)
        case failure(Failure)
    }

    /// Handles the providers one at a time, which keeps memory flat in the extension's small budget.
    @concurrent
    static func run(_ providers: [NSItemProvider]) async -> Summary {
        // Not `preferred()`: its fallback is this extension's own container, which the app can never read,
        // so storing there would report success for a share that is lost.
        guard let inbox = SharedInbox.appGroup() else { return Summary(failure: .unavailable) }
        var added: [InboxItem] = []
        var links = Set<URL>()
        var failure: Failure?
        for provider in providers where !Task.isCancelled {
            var loaded = await load(provider, into: inbox)
            // The same link often arrives twice, as a URL and again inside the text.
            if case .link(let url) = loaded {
                guard links.insert(url).inserted else { continue }
                loaded = (try? inbox.add(link: url)).map(Loaded.stored) ?? .failure(.failed)
            }
            switch loaded {
            case .stored(let item): added.append(item)
            case .failure(let reason): failure = max(failure ?? reason, reason)
            case .link: break
            }
        }
        // Cancelled part way: take back what was added so the app does not show a share the user abandoned.
        if Task.isCancelled { added.forEach(inbox.remove) }
        return Summary(added: added.count, failure: failure)
    }

    private static func load(_ provider: NSItemProvider, into inbox: SharedInbox) async -> Loaded {
        let types = provider.registeredTypeIdentifiers
        if let image = types.first(where: { UTType($0)?.conforms(to: .image) == true }) {
            return await loadImage(provider, type: image, into: inbox)
        }
        // File URLs conform to public.url too, so ask for the narrower type first.
        if let url = [UTType.fileURL, .url].first(where: { provider.hasItemConformingToTypeIdentifier($0.identifier) }) {
            return await loadURL(provider, type: url, into: inbox)
        }
        if provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            return await loadText(provider)
        }
        return .failure(.unsupported)
    }

    /// Keeps the original bytes. Tries the file representation first, then the data one.
    private static func loadImage(_ provider: NSItemProvider, type: String, into inbox: SharedInbox) async -> Loaded {
        let typeExtension = UTType(type)?.preferredFilenameExtension
        let fromFile: Loaded = await withCheckedContinuation { continuation in
            _ = provider.loadFileRepresentation(forTypeIdentifier: type) { url, _ in
                // The temporary file is deleted when this handler returns, so copy it here.
                guard let url else { return continuation.resume(returning: .failure(.failed)) }
                continuation.resume(returning: storeFile(at: url, fileExtension: typeExtension ?? url.pathExtension, into: inbox))
            }
        }
        guard case .failure(.failed) = fromFile else { return fromFile }
        return await withCheckedContinuation { continuation in
            _ = provider.loadDataRepresentation(forTypeIdentifier: type) { data, _ in
                guard let data else { return continuation.resume(returning: .failure(.failed)) }
                continuation.resume(returning: store(data, fileExtension: typeExtension ?? "", into: inbox))
            }
        }
    }

    /// A file URL is copied if it names an image. A web URL is passed on as a link.
    private static func loadURL(_ provider: NSItemProvider, type: UTType, into inbox: SharedInbox) async -> Loaded {
        await withCheckedContinuation { continuation in
            provider.loadItem(forTypeIdentifier: type.identifier, options: nil) { item, _ in
                let url = (item as? URL)
                    ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                    ?? (item as? String).flatMap { URL(string: $0) }
                guard let url else { return continuation.resume(returning: .failure(.failed)) }
                guard url.isFileURL else {
                    return continuation.resume(returning: CirclesLink.isWebLink(url) ? .link(url) : .failure(.unsupported))
                }
                guard UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true else {
                    return continuation.resume(returning: .failure(.unsupported))
                }
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                continuation.resume(returning: storeFile(at: url, fileExtension: url.pathExtension, into: inbox))
            }
        }
    }

    private static func loadText(_ provider: NSItemProvider) async -> Loaded {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: String.self) { text, _ in
                continuation.resume(returning: text.flatMap(firstLink).map(Loaded.link) ?? .failure(.unsupported))
            }
        }
    }

    /// The first web link in a piece of shared text.
    private static func firstLink(in text: String) -> URL? {
        let text = String(text.prefix(10_000))
        let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
        return detector?.matches(in: text, range: NSRange(text.startIndex..., in: text))
            .lazy.compactMap(\.url).first(where: CirclesLink.isWebLink)
    }

    /// Copies an image file into the inbox. The size is checked first and the file is mapped,
    /// so a large photo never has to fit in memory.
    private static func storeFile(at url: URL, fileExtension: String, into inbox: SharedInbox) -> Loaded {
        guard let size = (try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize else { return .failure(.failed) }
        guard size <= SharedInbox.maxImageBytes else { return .failure(.tooLarge) }
        guard let data = try? Data(contentsOf: url, options: .mappedIfSafe) else { return .failure(.failed) }
        return store(data, fileExtension: fileExtension, into: inbox)
    }

    private static func store(_ data: Data, fileExtension: String, into inbox: SharedInbox) -> Loaded {
        do {
            return .stored(try inbox.add(imageData: data, fileExtension: fileExtension))
        } catch InboxError.imageTooLarge {
            return .failure(.tooLarge)
        } catch {
            return .failure(.failed)
        }
    }
}
