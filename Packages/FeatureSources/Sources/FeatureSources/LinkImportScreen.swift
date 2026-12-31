#if canImport(UIKit)
import CirclesContent
import CirclesModel
import CirclesPlatform
import SwiftUI
import UIKit

/// Get a picture from a web link.
public struct LinkImportScreen: View {
    @Environment(AppRouter.self) private var router
    @State private var text = ""
    @State private var failure: String?
    @FocusState private var isFocused: Bool

    public init() {}

    private var link: URL? { RemoteImageFetcher.links(in: text).first }
    private var isInvalid: Bool { link == nil && !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: CirclesMetrics.spacingL) {
                    TextField(String(localized: "Link to a picture"), text: $text, axis: .vertical)
                        .keyboardType(.URL)
                        .textContentType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .submitLabel(.go)
                        .focused($isFocused)
                        .onSubmit(fetch)
                        .frame(minHeight: CirclesMetrics.minTapTarget - 2 * CirclesMetrics.spacingS)
                        .circlesCard()
                    if isInvalid {
                        Label(String(localized: "That does not look like a web link."), systemImage: "exclamationmark.triangle").font(.footnote)
                    } else if let failure {
                        Label(failure, systemImage: "exclamationmark.triangle").font(.footnote)
                    }
                    FlowLayout {
                        CirclesPillButton(String(localized: "Paste"), systemImage: "doc.on.clipboard", prominent: false) {
                            if let pasted = UIPasteboard.general.url?.absoluteString ?? UIPasteboard.general.string {
                                text = pasted
                                failure = nil
                            }
                        }
                        CirclesPillButton(String(localized: "Get picture"), systemImage: "arrow.down.circle", action: fetch)
                            .disabled(link == nil || router.isImporting)
                    }
                    if router.isImporting {
                        ProgressView(String(localized: "Getting picture"))
                    }
                    Text(String(localized: "Circles gets the picture from the linked website, which receives the request. Your photos are not uploaded."))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(CirclesMetrics.spacingL)
                .readableWidth()
            }
            .navigationTitle(String(localized: "Link"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button(String(localized: "Cancel")) { router.sheet = nil } }
            }
            .onChange(of: text) { failure = nil }
        }
    }

    private func fetch() {
        guard let link, !router.isImporting else { return }
        isFocused = false
        failure = nil
        Task {
            router.notice = nil
            await router.open(remote: link)
            // Success closes this sheet. A failure is shown here, so take it from the router.
            if let notice = router.notice {
                failure = notice
                router.notice = nil
                Haptics.shared.failure()
            }
        }
    }
}
#endif
