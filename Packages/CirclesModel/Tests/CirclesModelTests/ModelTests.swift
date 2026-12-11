import CirclesCore
import CoreGraphics
import Foundation
import Testing
@testable import CirclesModel

private func solidPNG() -> Data {
    let context = CGContext(data: nil, width: 40, height: 30, bitsPerComponent: 8, bytesPerRow: 160,
                            space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    context.setFillColor(CGColor(srgbRed: 0.9, green: 0.2, blue: 0.1, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: 40, height: 30))
    return PictureLoader.encode(context.makeImage()!, type: .png)!
}

@MainActor @Suite struct ModelTests {
    @Test func settingsPersist() {
        let name = "circles-test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let settings = AppSettings(defaults: defaults)
        settings.style = RenderStyle(shape: .heart, style: .neon, gap: 0.1)
        settings.aspect = .story916
        settings.soundEnabled = false
        settings.autoRevealSeconds = 99 // clamped on the next load
        let reloaded = AppSettings(defaults: defaults)
        #expect(reloaded.style.shape == .heart && reloaded.style.style == .neon)
        #expect(reloaded.aspect == .story916)
        #expect(!reloaded.soundEnabled)
        #expect(reloaded.autoRevealSeconds == 30)
    }

    @Test func importedPhotoLoadsAndAnalyses() async throws {
        let item = try PictureLoader.importImage(data: solidPNG(), title: "Red")
        guard case .file(let path) = item.source else { Issue.record("expected a file source"); return }
        defer { AppStorage.url(forRelativePath: path).map { try? FileManager.default.removeItem(at: $0) } }
        let info = try await PictureLoader.load(item, aspect: .square)
        #expect(info.image.width == 40 && info.image.height == 30)
        #expect(info.naturalAspect == .landscape43)
        #expect(info.palette.average.r > 0.7)
        #expect(info.saliency != nil)
        #expect(throws: PictureError.self) { try PictureLoader.importImage(data: Data("not an image".utf8)) }
    }

    @Test func generatedPicturesFollowTheAspect() throws {
        let info = try PictureLoader.loadNow(SessionItem(title: "Parrot", source: .emoji("🦜")), aspect: .story916)
        #expect(abs(CGFloat(info.image.width) / CGFloat(info.image.height) - 9.0 / 16.0) < 0.01)
        #expect(throws: PictureError.self) { try PictureLoader.loadNow(SessionItem(title: "x", source: .emoji("abc")), aspect: .square) }
    }

    @Test func storagePathsCannotEscape() {
        #expect(AppStorage.url(forRelativePath: "../secrets") == nil)
        #expect(AppStorage.url(forRelativePath: "/etc/passwd") == nil)
        #expect(AppStorage.url(forRelativePath: "Imports/a.jpg") != nil)
    }

    @Test func libraryRoundTripsPiecesAndStats() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("circles-lib-\(UUID().uuidString)")
        let name = "circles-test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { try? FileManager.default.removeItem(at: folder); defaults.removePersistentDomain(forName: name) }
        let library = Library(folder: folder, defaults: defaults)
        var tree = QuadTree(grid: CanvasGrid(aspect: .square, maxDepth: 3))
        tree.split(atUnitPoint: CGPoint(x: 0.5, y: 0.5), time: 0)
        let piece = Piece(title: "Parrot", source: .emoji("🦜"), aspect: .square, style: RenderStyle(), progress: tree.progress)
        library.save(piece, log: ReplayLog(grid: tree.grid, events: tree.log), thumbnail: nil)
        library.recordFinishedPicture(style: RenderStyle(shape: .star))
        library.record(splits: 1200)
        library.flush()

        let reloaded = Library(folder: folder, defaults: defaults)
        #expect(reloaded.pieces.map(\.id) == [piece.id])
        #expect(reloaded.log(for: piece.id)?.events.count == 1)
        #expect(reloaded.stats.picturesFinished == 1 && reloaded.stats.dayStreak == 1 && reloaded.stats.splits == 1200)
        #expect(reloaded.achievements.first { $0.id == "first" }?.isEarned == true)
        #expect(reloaded.achievements.first { $0.id == "k1" }?.isEarned == true)
        reloaded.delete(piece.id)
        #expect(Library(folder: folder, defaults: defaults).pieces.isEmpty)
    }

    @Test func routerStartsSessions() async {
        let name = "circles-test-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        let router = AppRouter(settings: AppSettings(defaults: defaults), library: Library(folder: FileManager.default.temporaryDirectory.appendingPathComponent("circles-lib-\(UUID().uuidString)"), defaults: defaults))
        router.sheet = .settings
        await router.handle(url: URL(string: "circles://play?pack=animal-parade")!)
        #expect(router.session?.items.count == 10)
        #expect(router.session?.isJourney == true)
        #expect(router.sheet == nil)
        router.session = nil
        await router.handle(url: URL(string: "circles://open?url=javascript:alert(1)")!)
        #expect(router.session == nil)
        router.open(imageData: [Data("junk".utf8)])
        #expect(router.notice == "1 picture could not be opened.")
    }
}
