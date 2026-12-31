#if canImport(UIKit)
import CirclesCanvas
import CirclesContent
import CirclesCore
import CirclesModel
import CirclesPlatform
import CirclesSound
import SwiftUI
import UIKit

/// Guess the emoji: an emoji hides behind the dots. Fewer splits before naming it score more.
public struct GuessScreen: View {
    @Environment(AppSettings.self) private var settings
    @Environment(Library.self) private var library
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @State private var model: GuessModel?

    public init() {}

    public var body: some View {
        ZStack {
            if let model {
                switch model.phase {
                case .start:
                    StartCard(model: model)
                case .playing:
                    StageScaffold(minControls: 300) { _ in
                        CanvasView(controller: model.controller)
                            .padding(CirclesMetrics.spacingM)
                            .overlay { if model.isLoading { ProgressView().controlSize(.large) } }
                    } controls: { layout in
                        RoundControls(model: model, isNarrow: layout.controls.width < 300)
                    }
                case .results:
                    ResultsCard(model: model)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemBackground))
        .onAppear {
            if model == nil { model = GuessModel(settings: settings, library: library) }
            sync()
        }
        .onChange(of: colorScheme) { sync() }
        .onChange(of: systemReduceMotion) { sync() }
        .onChange(of: settings.animationsEnabled) { sync() }
        .onDisappear { model?.stop() }
    }

    private func sync() {
        guard let controller = model?.controller else { return }
        controller.reduceMotion = systemReduceMotion || !settings.animationsEnabled
        controller.background = colorScheme == .dark ? SIMD3(0.08, 0.08, 0.1) : SIMD3(0.95, 0.95, 0.96)
    }
}

// MARK: - Model

@MainActor @Observable
private final class GuessModel {
    enum Phase { case start, playing, results }

    let controller = CanvasController()
    private(set) var phase = Phase.start
    private(set) var game: GuessGame?
    private(set) var isLoading = false
    private(set) var loadFailed = false
    /// The best score before this game was recorded.
    private(set) var previousBest = 0
    @ObservationIgnored private var pending: Task<Void, Never>?
    @ObservationIgnored private let settings: AppSettings
    @ObservationIgnored private let library: Library

    init(settings: AppSettings, library: Library) {
        self.settings = settings
        self.library = library
        controller.onSplits = { [weak self] count, level in self?.didSplit(count, level) }
    }

    var isNewBest: Bool { (game?.total ?? 0) > previousBest }

    func start(_ mode: GuessGame.Mode) {
        game = mode == .daily ? .daily(date: Date(), calendar: .current) : .quick(seed: .random(in: 0 ... .max))
        phase = .playing
        loadRound()
    }

    func chooseMode() {
        stop()
        phase = .start
    }

    func stop() {
        pending?.cancel()
        controller.stopAutoReveal()
    }

    func guess(_ entry: EmojiEntry) {
        guard !isLoading, let round = game?.current, !round.isSolved, !round.wrong.contains(entry) else { return }
        guard game?.guess(entry) == true else {
            SoundEngine.shared.play(.wrong)
            Haptics.shared.failure()
            AccessibilityNotification.Announcement(String(localized: "Wrong")).post()
            return
        }
        SoundEngine.shared.play(.right)
        Haptics.shared.success()
        AccessibilityNotification.Announcement([String(localized: "Correct"), entry.localizedName,
                                                CirclesText.points(game?.current.earned ?? 0)].joined(separator: ". ")).post()
        controller.isInteractionEnabled = false
        controller.finish(duration: 0.8)
        pending = Task {
            try? await Task.sleep(for: .seconds(0.8))
            guard !Task.isCancelled else { return }
            controller.setPhotoOverlay(true)
            // VoiceOver users move on with the Next button, in their own time.
            guard !UIAccessibility.isVoiceOverRunning else { return }
            try? await Task.sleep(for: .seconds(1.6))
            guard !Task.isCancelled else { return }
            next()
        }
    }

    /// Splits a few dots for players who prefer a button. Costs the same as touching them.
    func revealMore() {
        for _ in 0..<6 {
            controller.tap(at: CGPoint(x: .random(in: 0.02...0.98), y: .random(in: 0.02...0.98)))
        }
    }

    func next() {
        pending?.cancel()
        game?.advance()
        guard let game, game.isOver else { return loadRound() }
        previousBest = library.stats.guessBest
        library.recordGuess(score: game.total)
        phase = .results
        if isNewBest {
            SoundEngine.shared.play(.complete)
            Haptics.shared.complete()
        }
    }

    private func didSplit(_ count: Int, _ level: Int) {
        guard game?.current.isSolved == false else { return }
        game?.split(count)
        SoundEngine.shared.play(count > 1 ? .burst(count: count) : .pop(level: level))
        Haptics.shared.split(level: level, count: count)
    }

    private func loadRound() {
        guard let round = game?.current else { return }
        pending?.cancel()
        isLoading = true
        loadFailed = false
        controller.isInteractionEnabled = false
        controller.setPhotoOverlay(false, animated: false)
        controller.style = RenderStyle(shape: settings.style.shape)
        let item = SessionItem(title: "?", source: .emoji(round.answer.emoji))
        pending = Task {
            let info = try? await Task.detached { try PictureLoader.loadNow(item, aspect: .square) }.value
            guard !Task.isCancelled else { return }
            if let info {
                controller.load(image: info.image, aspect: .square, maxDepth: 5)
                controller.isInteractionEnabled = true
            }
            loadFailed = info == nil
            isLoading = false
        }
    }
}

// MARK: - Start

private struct StartCard: View {
    let model: GuessModel
    @Environment(AppRouter.self) private var router
    @Environment(Library.self) private var library

    var body: some View {
        CenteredScroll {
            Image(systemName: "questionmark.circle.fill")
                .font(.system(size: 56))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text(String(localized: "Guess the emoji"))
                .font(.largeTitle.weight(.bold))
                .accessibilityAddTraits(.isHeader)
            Text(String(localized: "An emoji hides behind the dots. Split fewer dots before you name it to score more."))
                .foregroundStyle(.secondary)
            if library.stats.guessBest > 0 {
                Label(String(localized: "Best") + " " + library.stats.guessBest.formatted(), systemImage: "trophy")
                    .font(.headline)
            }
            VStack(spacing: CirclesMetrics.spacingM) {
                CirclesPillButton(String(localized: "Daily five"), systemImage: "calendar", fullWidth: true) { model.start(.daily) }
                CirclesPillButton(String(localized: "Quick play"), systemImage: "shuffle", prominent: false, fullWidth: true) { model.start(.quick) }
                CirclesPillButton(String(localized: "Close"), prominent: false, fullWidth: true) { router.sheet = nil }
            }
            .padding(.top, CirclesMetrics.spacingS)
        }
    }
}

/// A centered column that scrolls when the text is too large for the window.
private struct CenteredScroll<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            VStack(spacing: CirclesMetrics.spacingL) { content }
                .multilineTextAlignment(.center)
                .padding(CirclesMetrics.spacingXL)
                .readableWidth(440)
        }
        .defaultScrollAnchor(.center, for: .alignment)
        .scrollBounceBehavior(.basedOnSize)
    }
}

// MARK: - Round

private struct RoundControls: View {
    let model: GuessModel
    let isNarrow: Bool
    @Environment(AppRouter.self) private var router
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let game = model.game {
            let round = game.current
            ScrollView {
                VStack(alignment: .leading, spacing: CirclesMetrics.spacingL) {
                    header(game, round)
                    if model.loadFailed {
                        Label(String(localized: "This emoji could not be drawn."), systemImage: "exclamationmark.triangle")
                        CirclesPillButton(String(localized: "Next"), systemImage: "arrow.forward", fullWidth: true) { model.next() }
                    } else {
                        answers(round)
                        footer(round)
                    }
                }
                .padding(CirclesMetrics.spacingL)
                .readableWidth(520)
            }
            .defaultScrollAnchor(.center, for: .alignment)
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    private func header(_ game: GuessGame, _ round: GuessRound) -> some View {
        let points = round.earned ?? round.potential
        return HStack(alignment: .top, spacing: CirclesMetrics.spacingM) {
            FlowLayout(spacing: CirclesMetrics.spacingXL) {
                Stat(title: String(localized: "Round"), value: Text(CirclesText.position(min(game.index + 1, game.rounds.count), game.rounds.count)))
                Stat(title: String(localized: "Total"), value: Text("\(game.total)"))
                Stat(title: String(localized: "This round"), value: Text("\(points)"))
                    .contentTransition(.numericText(value: Double(points)))
                    .animation(reduceMotion ? nil : .snappy, value: points)
            }
            Spacer(minLength: 0)
            CirclesIconButton(systemImage: "xmark", label: String(localized: "Close")) { router.sheet = nil }
        }
    }

    private func answers(_ round: GuessRound) -> some View {
        let columns = isNarrow || typeSize.isAccessibilitySize ? 1 : 2
        return Grid(horizontalSpacing: CirclesMetrics.spacingM, verticalSpacing: CirclesMetrics.spacingM) {
            ForEach(Array(stride(from: 0, to: round.options.count, by: columns)), id: \.self) { start in
                GridRow {
                    ForEach(round.options[start..<min(start + columns, round.options.count)], id: \.self) { entry in
                        AnswerButton(entry: entry,
                                     mark: round.wrong.contains(entry) ? .wrong : round.isSolved && entry == round.answer ? .right : .none,
                                     isLocked: round.isSolved || model.isLoading) { model.guess(entry) }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private func footer(_ round: GuessRound) -> some View {
        if let earned = round.earned {
            VStack(alignment: .leading, spacing: CirclesMetrics.spacingXS) {
                Text(round.answer.localizedName).font(.title2.weight(.bold))
                Text("＋ " + CirclesText.points(earned)).font(.headline).foregroundStyle(.secondary)
            }
            .accessibilityElement(children: .combine)
            CirclesPillButton(String(localized: "Next"), systemImage: "arrow.forward", fullWidth: true) { model.next() }
        } else {
            CirclesPillButton(String(localized: "Reveal more"), systemImage: "circle.grid.2x2", prominent: false, fullWidth: true) { model.revealMore() }
                .disabled(model.isLoading || model.controller.isComplete)
        }
    }
}

private struct Stat: View {
    let title: String
    let value: Text

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            value.font(.title3.weight(.semibold)).monospacedDigit()
        }
        .accessibilityElement(children: .combine)
    }
}

private struct AnswerButton: View {
    enum Mark { case none, wrong, right }

    let entry: EmojiEntry
    let mark: Mark
    let isLocked: Bool
    let action: () -> Void

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: CirclesMetrics.cornerCard, style: .continuous)
        Button(action: action) {
            HStack(spacing: CirclesMetrics.spacingS) {
                if mark != .none {
                    Image(systemName: mark == .right ? "checkmark.circle.fill" : "xmark.circle.fill")
                }
                Text(entry.localizedName)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.title3.weight(.semibold))
            .padding(CirclesMetrics.spacingM)
            .frame(maxWidth: .infinity, minHeight: 64, maxHeight: .infinity)
            .background(mark == .right ? AnyShapeStyle(Color.green.opacity(0.3)) : AnyShapeStyle(.fill.tertiary), in: shape)
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(mark == .wrong)
        .opacity(mark == .wrong ? 0.45 : 1)
        .allowsHitTesting(!isLocked)
        .accessibilityLabel(entry.localizedName)
        .accessibilityValue(mark == .wrong ? String(localized: "Wrong") : mark == .right ? String(localized: "Correct") : "")
    }
}

// MARK: - Results

private struct ResultsCard: View {
    let model: GuessModel
    @Environment(AppRouter.self) private var router

    var body: some View {
        let total = model.game?.total ?? 0
        CenteredScroll {
            Text(String(localized: "Score"))
                .font(.headline)
                .foregroundStyle(.secondary)
            Text("\(total)")
                .font(.system(size: 64, weight: .bold, design: .rounded))
                .monospacedDigit()
            if model.isNewBest {
                Label(String(localized: "New best"), systemImage: "trophy.fill").font(.headline)
            }
            Text(String(localized: "Previous best") + " " + model.previousBest.formatted())
                .foregroundStyle(.secondary)
            FlowLayout(spacing: CirclesMetrics.spacingM) {
                ForEach(model.game?.rounds ?? [], id: \.answer) { round in
                    VStack(spacing: CirclesMetrics.spacingXS) {
                        Text(round.answer.emoji).font(.largeTitle)
                        Label("\(round.earned ?? 0)", systemImage: round.isSolved ? "checkmark.circle.fill" : "xmark.circle.fill")
                            .font(.subheadline.weight(.semibold))
                            .monospacedDigit()
                    }
                    .frame(minWidth: 64)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel([round.answer.localizedName,
                                          round.isSolved ? String(localized: "Correct") : String(localized: "Wrong"),
                                          CirclesText.points(round.earned ?? 0)].joined(separator: ", "))
                }
            }
            .circlesCard()
            VStack(spacing: CirclesMetrics.spacingM) {
                CirclesPillButton(String(localized: "Play again"), systemImage: "arrow.counterclockwise", fullWidth: true) { model.chooseMode() }
                ShareLink(item: ["Circles", String(localized: "Guess the emoji"), CirclesText.points(total)].joined(separator: " · ")) {
                    Label(String(localized: "Share"), systemImage: "square.and.arrow.up")
                }
                .buttonStyle(CirclesPillButtonStyle(prominent: false, fullWidth: true))
                CirclesPillButton(String(localized: "Done"), prominent: false, fullWidth: true) { router.sheet = nil }
            }
        }
        .overlay {
            if model.isNewBest { ConfettiBurst().allowsHitTesting(false) }
        }
    }
}
#endif
