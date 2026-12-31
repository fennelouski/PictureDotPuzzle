#if canImport(UIKit)
import CirclesContent
import CirclesCore
import CirclesModel
import CirclesPlatform
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// The landing screen: start or continue a picture, pick a source, browse journeys and progress.
public struct HomeScreen: View {
    @Environment(AppRouter.self) private var router

    public init() {}

    public var body: some View {
        ScrollView {
            // Each section is its own view so a change to stats or pieces redraws only that section.
            VStack(alignment: .leading, spacing: CirclesMetrics.spacingXL) {
                HeroSection()
                SourcesSection()
                GuessCard()
                JourneysSection()
                PicturesSection()
                ProgressSection()
            }
            .padding(CirclesMetrics.spacingL)
            .readableWidth(1000)
        }
        .dropDestination(for: DroppedItem.self) { items, _ in
            let images = items.compactMap { if case .image(let data) = $0 { data } else { nil } }
            let link = items.lazy.compactMap { if case .link(let url) = $0 { url } else { nil } }.first
            Task { await Intake.open(images: images, link: link, router: router, emptyNotice: String(localized: "That could not be opened.")) }
            return !items.isEmpty
        }
    }
}

/// The widest grid column that still fits a 320 point phone, so scaled-up columns never run off screen.
private let maxColumn: CGFloat = 280

// MARK: - Paste and drop

/// A dropped picture or link. Picture bytes win when a drag offers both.
private enum DroppedItem: Transferable, Sendable {
    case image(Data)
    case link(URL)

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(importedContentType: .image) { DroppedItem.image($0) }
        ProxyRepresentation(importing: { (url: URL) in DroppedItem.link(url) })
    }
}

@MainActor
private enum Intake {
    /// Plays the pictures if there are any, otherwise follows the link, otherwise tells the player.
    static func open(images: [Data], link: URL?, router: AppRouter, emptyNotice: String) async {
        if !images.isEmpty {
            router.open(imageData: images)
        } else if let link, link.isFileURL {
            await router.handle(url: link)
        } else if let link, ["http", "https"].contains(link.scheme?.lowercased() ?? "") {
            await router.open(remote: link)
        } else {
            router.notice = emptyNotice
        }
    }
}

// MARK: - Hero

private struct HeroSection: View {
    @Environment(AppRouter.self) private var router
    @Environment(Library.self) private var library

    var body: some View {
        let unfinished = library.pieces.first { !$0.isComplete }
        let heading = VStack(alignment: .leading, spacing: CirclesMetrics.spacingXS) {
            Text("Circles")
                .font(.largeTitle.bold())
                .fontDesign(.rounded)
                .accessibilityAddTraits(.isHeader)
            Text(String(localized: "Reveal a picture, one dot at a time."))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        let primary = CirclesPillButton(unfinished == nil ? String(localized: "Play") : String(localized: "Continue"), systemImage: "play.fill", fullWidth: true) {
            if let unfinished {
                router.play(piece: unfinished)
            } else {
                // ponytail: finished journeys are only counted, not recorded per pack, so rotate by that count.
                let packs = BuiltInPacks.all
                router.play(pack: packs[library.stats.journeysFinished % packs.count])
            }
        }
        let gear = CirclesIconButton(systemImage: "gearshape", label: String(localized: "Settings")) { router.sheet = .settings }

        ViewThatFits(in: .horizontal) {
            HStack(alignment: .top, spacing: CirclesMetrics.spacingL) {
                VStack(alignment: .leading, spacing: CirclesMetrics.spacingL) {
                    heading
                    primary.frame(maxWidth: 320)
                }
                Spacer(minLength: 0)
                DotCluster().frame(width: 240, height: 120)
                gear
            }
            VStack(spacing: CirclesMetrics.spacingL) {
                HStack(alignment: .top, spacing: CirclesMetrics.spacingS) {
                    heading
                    Spacer(minLength: 0)
                    gear
                }
                DotCluster().frame(maxWidth: 320).frame(height: 110)
                primary.frame(maxWidth: 420)
            }
        }
    }
}

/// One big dot beside a quadtree of smaller ones.
private struct DotCluster: View {
    var body: some View {
        Canvas { context, size in
            let side = min(size.height, size.width / 2)
            let origin = CGPoint(x: (size.width - side * 2) / 2, y: (size.height - side) / 2)
            let canvas = context

            func dot(_ cell: CGRect) {
                let hue = (0.56 + (cell.midX - origin.x) / (side * 2) * 0.45 + (cell.midY - origin.y) / side * 0.12)
                    .truncatingRemainder(dividingBy: 1)
                let inset = cell.width * 0.05
                canvas.fill(Path(ellipseIn: cell.insetBy(dx: inset, dy: inset)),
                            with: .color(Color(hue: hue, saturation: 0.68, brightness: 0.92)))
            }
            func split(_ cell: CGRect, depth: Int) {
                let half = cell.width / 2
                for quadrant in 0..<4 {
                    let child = CGRect(x: cell.minX + CGFloat(quadrant % 2) * half, y: cell.minY + CGFloat(quadrant / 2) * half,
                                       width: half, height: half)
                    if depth > 1, quadrant == (depth % 2 == 0 ? 1 : 2) || quadrant == 3 && depth == 3 {
                        split(child, depth: depth - 1)
                    } else {
                        dot(child)
                    }
                }
            }

            dot(CGRect(x: origin.x, y: origin.y, width: side, height: side))
            split(CGRect(x: origin.x + side, y: origin.y, width: side, height: side), depth: 3)
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Sources

private struct SourcesSection: View {
    @Environment(AppRouter.self) private var router
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showsFiles = false
    @ScaledMetric(relativeTo: .subheadline) private var tileWidth: CGFloat = 80

    var body: some View {
        VStack(alignment: .leading, spacing: CirclesMetrics.spacingM) {
            HStack(spacing: CirclesMetrics.spacingS) {
                SectionHeader(String(localized: "Start from"), systemImage: "plus.circle")
                if router.isImporting {
                    ProgressView().accessibilityLabel(String(localized: "Opening pictures"))
                }
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: min(tileWidth, maxColumn)), spacing: CirclesMetrics.spacingS)],
                      spacing: CirclesMetrics.spacingS) {
                PhotosPicker(selection: $photoItems, maxSelectionCount: 20, matching: .images) {
                    SourceLabel(title: String(localized: "Photos"), systemImage: "photo.on.rectangle")
                }
                .buttonStyle(.plain)
                tile(String(localized: "Camera"), "camera") { router.sheet = .camera }
                tile(String(localized: "Emoji"), "face.smiling") { router.sheet = .emoji }
                tile(String(localized: "Link"), "link") { router.sheet = .link }
                tile(String(localized: "Video"), "video") { router.sheet = .video }
                tile(String(localized: "Files"), "folder") { showsFiles = true }
                tile(String(localized: "Paste"), "doc.on.clipboard", action: paste)
            }
        }
        .onChange(of: photoItems) { _, items in
            guard !items.isEmpty else { return }
            photoItems = []
            Task {
                router.isImporting = true
                var loaded: [Data] = []
                for item in items {
                    if let data = try? await item.loadTransferable(type: Data.self) { loaded.append(data) }
                }
                router.isImporting = false
                router.open(imageData: loaded)
                let failed = items.count - loaded.count
                if failed > 0 {
                    router.notice = CirclesText.unopened(failed)
                }
            }
        }
        .fileImporter(isPresented: $showsFiles, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
            guard let urls = try? result.get(), !urls.isEmpty else { return }
            Task {
                router.isImporting = true
                let loaded = await Task.detached {
                    urls.compactMap { url -> Data? in
                        let scoped = url.startAccessingSecurityScopedResource()
                        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                        return try? Data(contentsOf: url)
                    }
                }.value
                router.isImporting = false
                if loaded.isEmpty {
                    router.notice = urls.count == 1 ? String(localized: "That file could not be opened.") : String(localized: "Those files could not be opened.")
                } else {
                    router.open(imageData: loaded, title: urls.count == 1 ? urls[0].deletingPathExtension().lastPathComponent : String(localized: "Photo"))
                }
            }
        }
    }

    private func tile(_ title: String, _ systemImage: String, action: @escaping () -> Void) -> some View {
        Button(action: action) { SourceLabel(title: title, systemImage: systemImage) }
            .buttonStyle(.plain)
    }

    private func paste() {
        let board = UIPasteboard.general
        let types: [UTType] = [.heic, .jpeg, .png, .gif, .tiff, .webP, .bmp]
        let raw = board.hasImages ? types.lazy.compactMap { board.data(forPasteboardType: $0.identifier) }.first : nil
        let image = raw == nil && board.hasImages ? board.image : nil
        let link = board.hasURLs ? board.url : board.string.flatMap(firstWebLink(in:))
        Task {
            var data = raw
            if let image { data = await Task.detached { image.pngData() }.value }
            await Intake.open(images: data.map { [$0] } ?? [], link: link, router: router,
                              emptyNotice: String(localized: "The clipboard has no picture or link."))
        }
    }
}

private struct SourceLabel: View {
    let title: String
    let systemImage: String

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: CirclesMetrics.cornerCard, style: .continuous)
        VStack(spacing: CirclesMetrics.spacingXS) {
            Image(systemName: systemImage)
                .font(.title2)
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(Color.primary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(CirclesMetrics.spacingS)
        .frame(maxWidth: .infinity, minHeight: 72)
        .background(.fill.tertiary, in: shape)
        .contentShape(shape)
    }
}

// MARK: - Guess

private struct GuessCard: View {
    @Environment(AppRouter.self) private var router

    var body: some View {
        VStack(alignment: .leading, spacing: CirclesMetrics.spacingM) {
            SectionHeader(String(localized: "Guess the emoji"), systemImage: "questionmark.circle")
            Text(String(localized: "An emoji hides behind the dots. Name it in as few splits as you can."))
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            CirclesPillButton(String(localized: "Play"), systemImage: "play.fill", prominent: false) { router.sheet = .guess }
                .accessibilityLabel(String(localized: "Play Guess the emoji"))
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .circlesCard()
    }
}

// MARK: - Journeys

private struct JourneysSection: View {
    @Environment(AppRouter.self) private var router
    @ScaledMetric(relativeTo: .headline) private var cardWidth: CGFloat = 170

    var body: some View {
        VStack(alignment: .leading, spacing: CirclesMetrics.spacingM) {
            SectionHeader(String(localized: "Journeys"), systemImage: "map")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: min(cardWidth, maxColumn)), spacing: CirclesMetrics.spacingM, alignment: .top)],
                      spacing: CirclesMetrics.spacingM) {
                ForEach(BuiltInPacks.all) { pack in
                    Button { router.play(pack: pack) } label: { PackCard(pack: pack) }
                        .buttonStyle(.plain)
                        .accessibilityElement(children: .combine)
                        .accessibilityHint(String(localized: "Plays this journey"))
                }
            }
        }
    }
}

private struct PackCard: View {
    let pack: JourneyPack

    var body: some View {
        VStack(alignment: .leading, spacing: CirclesMetrics.spacingM) {
            HStack(alignment: .top, spacing: CirclesMetrics.spacingS) {
                Image(systemName: pack.symbolName)
                    .font(.title3)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(pack.title).font(.headline)
                    Text(pack.subtitle).font(.subheadline).foregroundStyle(.secondary)
                }
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                ForEach(pack.items.prefix(4)) { PackThumb(item: $0) }
            }
            .accessibilityHidden(true)
            Text(CirclesText.pictures(pack.items.count))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .circlesCard()
        .contentShape(RoundedRectangle(cornerRadius: CirclesMetrics.cornerCard, style: .continuous))
    }
}

/// Small pack previews, rendered once off the main thread and kept in memory.
private enum PreviewCache {
    static let images = NSCache<NSString, CGImage>()

    static func image(for item: PackItem) async -> CGImage? {
        if let hit = images.object(forKey: item.id as NSString) { return hit }
        let image = await Task.detached(priority: .utility) {
            BuiltInPacks.image(for: item, pixelSize: CGSize(width: 96, height: 96))
        }.value
        if let image { images.setObject(image, forKey: item.id as NSString) }
        return image
    }
}

private struct PackThumb: View {
    let item: PackItem
    @State private var image: CGImage?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        shape.fill(.fill.secondary)
            .aspectRatio(1, contentMode: .fit)
            .overlay {
                if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() }
            }
            .clipShape(shape)
            .frame(maxWidth: 56)
            .task { image = await PreviewCache.image(for: item) }
    }
}

// MARK: - Your pictures

private struct PicturesSection: View {
    @Environment(AppRouter.self) private var router
    @Environment(Library.self) private var library
    @State private var pendingDelete: Piece?
    @ScaledMetric(relativeTo: .subheadline) private var cardWidth: CGFloat = 130

    var body: some View {
        if !library.pieces.isEmpty {
            VStack(alignment: .leading, spacing: CirclesMetrics.spacingM) {
                SectionHeader(String(localized: "Your pictures"), systemImage: "square.grid.2x2")
                LazyVGrid(columns: [GridItem(.adaptive(minimum: min(cardWidth, maxColumn)), spacing: CirclesMetrics.spacingM, alignment: .top)],
                          spacing: CirclesMetrics.spacingM) {
                    ForEach(library.pieces) { piece in
                        Button { router.play(piece: piece) } label: { PieceCard(piece: piece) }
                            .buttonStyle(.plain)
                            .contextMenu {
                                Button(String(localized: "Delete"), systemImage: "trash", role: .destructive) { pendingDelete = piece }
                            }
                            .accessibilityElement(children: .combine)
                            .accessibilityHint(String(localized: "Continues this picture"))
                            .accessibilityAction(named: String(localized: "Delete")) { pendingDelete = piece }
                    }
                }
            }
            .confirmationDialog(String(localized: "Delete this picture?"),
                                isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                                titleVisibility: .visible, presenting: pendingDelete) { piece in
                Button(String(localized: "Delete"), role: .destructive) { library.delete(piece.id) }
                Button(String(localized: "Cancel"), role: .cancel) {}
            } message: { piece in
                Text(String.localizedStringWithFormat(
                    NSLocalizedString("%@ and its saved reveal will be removed from Circles.", comment: "Picture title"),
                    piece.displayTitle))
            }
        }
    }
}

private struct PieceCard: View {
    @Environment(Library.self) private var library
    let piece: Piece
    @State private var image: CGImage?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(alignment: .leading, spacing: CirclesMetrics.spacingS) {
            shape.fill(.fill.secondary)
                .aspectRatio(1, contentMode: .fit)
                .overlay {
                    if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() }
                }
                .clipShape(shape)
            VStack(alignment: .leading, spacing: 2) {
                Text(piece.displayTitle).font(.subheadline.weight(.semibold))
                Group {
                    if piece.isComplete {
                        Label(String(localized: "Finished"), systemImage: "checkmark.circle.fill")
                    } else {
                        Text(piece.progress, format: .percent.precision(.fractionLength(0)))
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
        }
        .contentShape(Rectangle())
        .task(id: piece.updatedAt) {
            // Opening the file is cheap; the JPEG decode is the slow part, so that runs off the main thread.
            guard let lazy = library.thumbnail(for: piece.id) else { return }
            image = await Task.detached(priority: .utility) { decoded(lazy) }.value
        }
    }
}

private func decoded(_ image: CGImage) -> CGImage {
    let context = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    context?.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
    return context?.makeImage() ?? image
}

// MARK: - Progress

private struct ProgressSection: View {
    @Environment(Library.self) private var library
    @ScaledMetric(relativeTo: .footnote) private var statWidth: CGFloat = 88
    @ScaledMetric(relativeTo: .subheadline) private var cardWidth: CGFloat = 200

    var body: some View {
        let stats = library.stats
        VStack(alignment: .leading, spacing: CirclesMetrics.spacingM) {
            SectionHeader(String(localized: "Progress"), systemImage: "chart.bar")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: min(statWidth, maxColumn)), spacing: CirclesMetrics.spacingS, alignment: .top)],
                      spacing: CirclesMetrics.spacingS) {
                stat(stats.picturesFinished, String(localized: "Pictures finished"))
                stat(stats.splits, String(localized: "Dots split"))
                stat(stats.dayStreak, String(localized: "Day streak"))
            }
            LazyVGrid(columns: [GridItem(.adaptive(minimum: min(cardWidth, maxColumn)), spacing: CirclesMetrics.spacingS, alignment: .top)],
                      spacing: CirclesMetrics.spacingS) {
                ForEach(library.achievements) { AchievementCard(achievement: $0) }
            }
        }
    }

    private func stat(_ value: Int, _ label: String) -> some View {
        VStack(spacing: 2) {
            Text(value.formatted())
                .font(.title2.weight(.bold))
                .fontDesign(.rounded)
                .monospacedDigit()
            Text(label)
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .padding(CirclesMetrics.spacingM)
        .frame(maxWidth: .infinity)
        .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: CirclesMetrics.cornerCard, style: .continuous))
        .accessibilityElement(children: .combine)
    }
}

private struct AchievementCard: View {
    let achievement: Achievement

    var body: some View {
        VStack(alignment: .leading, spacing: CirclesMetrics.spacingS) {
            HStack(alignment: .top, spacing: CirclesMetrics.spacingS) {
                Image(systemName: achievement.symbolName)
                    .font(.title3)
                    .foregroundStyle(achievement.isEarned ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: 2) {
                    Text(achievement.title).font(.subheadline.weight(.semibold))
                    Text(achievement.detail).font(.footnote).foregroundStyle(.secondary)
                }
                .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if achievement.isEarned {
                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.tint)
                }
            }
            ProgressView(value: achievement.progress)
        }
        .padding(CirclesMetrics.spacingM)
        .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: CirclesMetrics.cornerCard, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(achievement.title), \(achievement.detail)")
        .accessibilityValue(achievement.isEarned
                            ? Text(String(localized: "Earned"))
                            : Text(achievement.progress, format: .percent.precision(.fractionLength(0))))
    }
}
#endif
