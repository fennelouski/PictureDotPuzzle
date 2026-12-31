#if canImport(UIKit)
import CirclesCanvas
import CirclesCore
import CirclesMedia
import CirclesModel
import CirclesPlatform
import CirclesRender
import CirclesSound
import SwiftUI

/// The full-screen play experience for one picture or a journey.
public struct PlayScreen: View {
    private let session: PlaySession

    @Environment(AppRouter.self) private var router
    @Environment(AppSettings.self) private var settings
    @Environment(Library.self) private var library
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion
    @Environment(\.scenePhase) private var scenePhase

    @State private var controller = CanvasController()
    @State private var fold = FoldGeometry.none
    @State private var info: PictureInfo?
    @State private var loadError: String?
    @State private var isBusy = false
    @State private var hasLoaded = false
    @State private var isRestoring = false
    @State private var finishRequested = false
    @State private var selectedCaption: FunSuggestion?
    @State private var loadedItemID: UUID?
    @State private var segments: [UUID: ShareSegment] = [:]
    @State private var finish: Finish?
    @State private var confetti = 0
    @State private var showMore = false
    @State private var confirmStartOver = false
    @State private var pendingAspect: CanvasAspect?
    @State private var hideSuggestions = false
    @State private var applied: Set<String> = []
    @State private var advance: Task<Void, Never>?
    @State private var didLeave = false

    private enum Finish { case picture, journey }

    public init(session: PlaySession) {
        self.session = session
    }

    private var reduceMotion: Bool { systemReduceMotion || !settings.animationsEnabled }

    public var body: some View {
        // The same decision the scaffold makes, so the top bar never straddles a crease.
        let outer = StageLayout(size: fold.size, fold: fold)
        let barOnTop = outer.isRail || (outer.arrangement == .column && !outer.followsFold)
        ZStack {
            Color(uiColor: .systemBackground).ignoresSafeArea()
            if let loadError {
                errorState(loadError)
            } else {
                VStack(spacing: 0) {
                    if barOnTop {
                        topBar
                            .padding(.horizontal, CirclesMetrics.spacingM)
                            .padding(.top, CirclesMetrics.spacingS)
                    }
                    StageScaffold { layout in
                        stage(layout)
                    } controls: { layout in
                        controlsPane(layout, includesBar: !barOnTop)
                    }
                }
            }
        }
        .readFold(into: $fold)
        .task {
            setUp()
            await loadCurrent()
            // `-CirclesDemoAuto 1` starts the automatic reveal at once, for UI tests and screenshots.
            if UserDefaults.standard.bool(forKey: "CirclesDemoAuto") { toggleAuto() }
        }
        .onAppear { didLeave = false }
        .onDisappear { leave() }
        .onChange(of: session.index) { Task { await loadCurrent() } }
        .onChange(of: systemReduceMotion) { applyLook() }
        .onChange(of: settings.animationsEnabled) { applyLook() }
        .onChange(of: settings.style) { applyLook() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { save() }
        }
        .confirmationDialog(String(localized: "Start over?"), isPresented: $confirmStartOver, titleVisibility: .visible) {
            Button(String(localized: "Start over"), role: .destructive) { startOver() }
        } message: {
            Text(String(localized: "This picture goes back to one dot."))
        }
        .confirmationDialog(String(localized: "Change the canvas?"), isPresented: aspectDialog, titleVisibility: .visible) {
            Button(String(localized: "Change and start over"), role: .destructive) {
                if let pendingAspect { applyAspect(pendingAspect) }
            }
        } message: {
            Text(String(localized: "This picture goes back to one dot."))
        }
    }

    private var aspectDialog: Binding<Bool> {
        Binding(get: { pendingAspect != nil }, set: { if !$0 { pendingAspect = nil } })
    }

    // MARK: Stage

    private func stage(_ layout: StageLayout) -> some View {
        ZStack {
            CanvasView(controller: controller).hoverReveals(settings.hoverReveals)
            if info == nil {
                ProgressView().controlSize(.large).accessibilityLabel(String(localized: "Loading picture"))
            }
            if confetti > 0 {
                ConfettiBurst().id(confetti).allowsHitTesting(false)
            }
        }
        .overlay(alignment: .bottom) {
            if layout.isRail, finish != nil {
                finishCard
                    .padding(CirclesMetrics.spacingL)
                    .frame(maxWidth: 360)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: CirclesMetrics.cornerCard, style: .continuous))
                    .padding(CirclesMetrics.spacingM)
            } else if info != nil, finish == nil, controller.isUntouched {
                hint
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.25), value: controller.isUntouched)
        .padding(CirclesMetrics.spacingS)
    }

    private var hint: some View {
        HStack(spacing: CirclesMetrics.spacingS) {
            Image(systemName: "hand.tap").accessibilityHidden(true)
            #if targetEnvironment(macCatalyst)
            Text(String(localized: "Click the dot"))
            #else
            Text(String(localized: "Touch the dot"))
            #endif
        }
        .font(.subheadline.weight(.semibold))
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: CirclesMetrics.cornerPill, style: .continuous))
        .padding(CirclesMetrics.spacingM)
        .allowsHitTesting(false)
        .transition(.opacity)
    }

    private func errorState(_ message: String) -> some View {
        let content = VStack(spacing: CirclesMetrics.spacingL) {
            Image(systemName: "exclamationmark.triangle")
                .font(.largeTitle)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(message)
                .font(.headline)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if session.hasNext {
                CirclesPillButton(String(localized: "Next picture"), systemImage: "chevron.forward") {
                    loadError = nil
                    session.index += 1
                }
            }
            CirclesPillButton(String(localized: "Close"), prominent: !session.hasNext) { close() }
        }
        .padding(CirclesMetrics.spacingXL)
        .readableWidth(420)
        return ViewThatFits(in: .vertical) {
            content
            ScrollView { content }
        }
    }

    // MARK: Top bar

    private var topBar: some View {
        VStack(spacing: CirclesMetrics.spacingS) {
            GlassGroup {
                HStack(spacing: CirclesMetrics.spacingS) {
                    CirclesIconButton(systemImage: "xmark", label: String(localized: "Close")) { close() }
                        .keyboardShortcut(.cancelAction)
                    VStack(alignment: .leading, spacing: 2) {
                        // The journey title, not the picture's: that would give the picture away.
                        Text(session.title).font(.headline)
                        if session.isJourney {
                            Text(CirclesText.position(session.index + 1, session.items.count))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    ProgressBadge(controller: controller) { autoFinishIfNeeded() }
                    CirclesIconButton(systemImage: "square.and.arrow.up", label: String(localized: "Share")) { share(journey: false) }
                        .disabled(!pictureReady)
                }
            }
            if session.isJourney { journeyRow }
        }
    }

    private var journeyRow: some View {
        HStack(spacing: CirclesMetrics.spacingS) {
            CirclesIconButton(systemImage: "chevron.backward", label: String(localized: "Previous picture")) { go(-1) }
                .disabled(!session.hasPrevious || isBusy)
            FlowLayout(spacing: 6, lineSpacing: 6) {
                ForEach(session.items.indices, id: \.self) { index in
                    let done = session.finished.contains(session.items[index].id)
                    // Finished is filled, the current picture is wider: shape, not only color.
                    Capsule()
                        .fill(done ? AnyShapeStyle(.tint) : AnyShapeStyle(.clear))
                        .overlay { Capsule().strokeBorder(done ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary), lineWidth: 1.5) }
                        .frame(width: index == session.index ? 20 : 8, height: 8)
                }
            }
            .frame(maxWidth: .infinity)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(String(localized: "Picture") + " " + CirclesText.position(session.index + 1, session.items.count)
                + ", " + String(localized: "Finished") + " " + session.finished.count.formatted())
            CirclesIconButton(systemImage: "chevron.forward", label: String(localized: "Next picture")) { go(1) }
                .disabled(!session.hasNext || isBusy)
        }
    }

    // MARK: Controls

    private func controlsPane(_ layout: StageLayout, includesBar: Bool) -> some View {
        ScrollView {
            if layout.isRail {
                rail
                    .padding(.vertical, CirclesMetrics.spacingS)
                    .frame(maxWidth: .infinity)
            } else {
                VStack(alignment: .leading, spacing: CirclesMetrics.spacingM) {
                    if includesBar { topBar }
                    if finish != nil {
                        finishCard
                    } else if info != nil {
                        suggestions
                        primaryRow
                        SectionHeader(String(localized: "Shape"))
                        chips(ShapeKind.allCases, title: \.title, symbol: \.symbolName, selected: settings.style.shape, wraps: false) { shape in
                            updateStyle { $0.shape = shape }
                        }
                        SectionHeader(String(localized: "Style"))
                        chips(DotStyle.allCases, title: \.title, symbol: \.symbolName, selected: settings.style.style, wraps: false) { style in
                            updateStyle { $0.style = style }
                        }
                        DisclosureGroup(isExpanded: $showMore) {
                            more.padding(.top, CirclesMetrics.spacingS)
                        } label: {
                            Text(String(localized: "More"))
                                .font(.headline)
                                .frame(minHeight: CirclesMetrics.minTapTarget)
                        }
                    }
                }
                .padding(CirclesMetrics.spacingM)
                .readableWidth(560)
                .animation(reduceMotion ? nil : .snappy, value: finish)
            }
        }
        .scrollBounceBehavior(.basedOnSize)
    }

    private var primaryRow: some View {
        let auto = controller.isAutoRevealing
        return FlowLayout {
            CirclesPillButton(auto ? String(localized: "Pause") : String(localized: "Auto reveal"), systemImage: auto ? "pause.fill" : "play.fill") { toggleAuto() }
            CirclesPillButton(String(localized: "Finish"), systemImage: "checkmark.circle", prominent: false) { finishNow() }
            CirclesPillButton(String(localized: "Start over"), systemImage: "arrow.counterclockwise", prominent: false) { requestStartOver() }
            Button {} label: {
                HStack(spacing: CirclesMetrics.spacingS) {
                    Image(systemName: "eye").accessibilityHidden(true)
                    Text(String(localized: "Peek"))
                }
            }
            .buttonStyle(HoldStyle { peek($0) })
            .accessibilityHint(String(localized: "Hold to see the picture"))
        }
    }

    /// Icon-only controls for a narrow side rail.
    private var rail: some View {
        let auto = controller.isAutoRevealing
        return VStack(spacing: CirclesMetrics.spacingS) {
            CirclesIconButton(systemImage: auto ? "pause" : "play", label: auto ? String(localized: "Pause") : String(localized: "Auto reveal"), isActive: auto) { toggleAuto() }
            CirclesIconButton(systemImage: "checkmark.circle", label: String(localized: "Finish")) { finishNow() }
            CirclesIconButton(systemImage: "arrow.counterclockwise", label: String(localized: "Start over")) { requestStartOver() }
            Button {} label: { Image(systemName: "eye") }
                .buttonStyle(HoldStyle { peek($0) })
                .accessibilityLabel(String(localized: "Peek"))
                .accessibilityHint(String(localized: "Hold to see the picture"))
            Menu {
                Picker(String(localized: "Shape"), selection: Binding(get: { settings.style.shape }, set: { shape in updateStyle { $0.shape = shape } })) {
                    ForEach(ShapeKind.allCases) { Label($0.title, systemImage: $0.symbolName).tag($0) }
                }
                Picker(String(localized: "Style"), selection: Binding(get: { settings.style.style }, set: { style in updateStyle { $0.style = style } })) {
                    ForEach(DotStyle.allCases) { Label($0.title, systemImage: $0.symbolName).tag($0) }
                }
            } label: {
                Image(systemName: "paintpalette")
                    .font(.body.weight(.semibold))
                    .frame(width: CirclesMetrics.minTapTarget, height: CirclesMetrics.minTapTarget)
                    .background(.fill.tertiary, in: Circle())
            }
            .accessibilityLabel(String(localized: "Shape and style"))
        }
    }

    private var more: some View {
        VStack(alignment: .leading, spacing: CirclesMetrics.spacingM) {
            SectionHeader(String(localized: "Color"))
            chips(ColorFilter.allCases, title: \.title, selected: settings.style.filter) { filter in
                updateStyle { $0.filter = filter }
            }
            SectionHeader(String(localized: "Backdrop"))
            chips(Backdrop.allCases, title: \.title, selected: settings.style.backdrop) { backdrop in
                updateStyle { $0.backdrop = backdrop }
            }
            slider(String(localized: "Gap"), value: Binding(get: { settings.style.gap }, set: { gap in updateStyle { $0.gap = gap } }),
                   range: 0...0.4, text: settings.style.gap.formatted(.percent.precision(.fractionLength(0))))
            slider(String(localized: "Roundness"), value: Binding(get: { settings.style.roundness }, set: { value in updateStyle { $0.roundness = value } }),
                   range: 0...1, text: settings.style.roundness.formatted(.percent.precision(.fractionLength(0))))
            Toggle(String(localized: "Motion"), isOn: Binding(get: { settings.style.motion }, set: { motion in updateStyle { $0.motion = motion } }))
                .frame(minHeight: CirclesMetrics.minTapTarget)
            SectionHeader(String(localized: "Canvas"))
            chips(CanvasAspect.allCases, title: \.title, symbol: \.symbolName, selected: session.aspect) { requestAspect($0) }
            SectionHeader(String(localized: "Reveal order"))
            chips(info?.availableOrders ?? RevealOrder.allCases, title: \.title, symbol: \.symbolName, selected: settings.revealOrder) {
                settings.revealOrder = $0
            }
            slider(String(localized: "Auto reveal"), value: Binding(get: { settings.autoRevealSeconds }, set: { settings.autoRevealSeconds = $0.rounded() }),
                   range: 2...30, text: CirclesText.seconds(settings.autoRevealSeconds))
        }
    }

    @ViewBuilder
    private func chips<T: Hashable>(_ items: [T], title: KeyPath<T, String>, symbol: KeyPath<T, String>? = nil,
                                    selected: T, wraps: Bool = true, pick: @escaping (T) -> Void) -> some View {
        let content = ForEach(items, id: \.self) { item in
            Chip(item[keyPath: title], systemImage: symbol.map { item[keyPath: $0] }, isSelected: item == selected) {
                Haptics.shared.select()
                pick(item)
            }
        }
        if wraps {
            FlowLayout { content }
        } else {
            ScrollView(.horizontal) {
                HStack(spacing: CirclesMetrics.spacingS) { content }
            }
            .scrollIndicators(.hidden)
        }
    }

    private func slider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, text: String) -> some View {
        VStack(alignment: .leading, spacing: CirclesMetrics.spacingXS) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                Spacer(minLength: CirclesMetrics.spacingS)
                Text(text).monospacedDigit().foregroundStyle(.secondary)
            }
            .font(.subheadline.weight(.semibold))
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityHidden(true)
            Slider(value: value, in: range)
                .frame(minHeight: CirclesMetrics.minTapTarget)
                .accessibilityLabel(title)
                .accessibilityValue(text)
        }
    }

    // MARK: Suggestions

    @ViewBuilder
    private var suggestions: some View {
        if settings.showSuggestions, !hideSuggestions, let list = info?.suggestions, !list.isEmpty {
            VStack(alignment: .leading, spacing: CirclesMetrics.spacingS) {
                HStack(spacing: CirclesMetrics.spacingS) {
                    SectionHeader(String(localized: "Ideas"), systemImage: "lightbulb")
                    CirclesIconButton(systemImage: "xmark", label: String(localized: "Hide ideas")) { hideSuggestions = true }
                }
                ScrollView(.horizontal) {
                    HStack(alignment: .top, spacing: CirclesMetrics.spacingS) {
                        ForEach(list) { suggestionChip($0) }
                    }
                }
                .scrollIndicators(.hidden)
            }
        }
    }

    private func suggestionChip(_ suggestion: FunSuggestion) -> some View {
        let isApplied = applied.contains(suggestion.id) || selectedCaption == suggestion
        let shape = RoundedRectangle(cornerRadius: CirclesMetrics.cornerPill, style: .continuous)
        return Button { apply(suggestion) } label: {
            HStack(spacing: CirclesMetrics.spacingS) {
                Image(systemName: isApplied ? "checkmark" : suggestion.symbolName)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text(suggestion.title).font(.subheadline.weight(.semibold))
                    Text(suggestion.detail).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(minHeight: CirclesMetrics.minTapTarget)
            .background(.fill.tertiary, in: shape)
            .overlay {
                if isApplied { shape.strokeBorder(Color.accentColor, lineWidth: 1.5) }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isApplied ? .isSelected : [])
        .disabled(!pictureReady)
    }

    private func apply(_ suggestion: FunSuggestion) {
        guard pictureReady else { return }
        Haptics.shared.select()
        switch suggestion.action {
        case .shape(let raw):
            if let shape = ShapeKind(rawValue: raw) { updateStyle { $0.shape = shape } }
        case .style(let raw):
            if let style = DotStyle(rawValue: raw) { updateStyle { $0.style = style } }
        case .reveal(let raw):
            if let order = RevealOrder(rawValue: raw) { settings.revealOrder = order }
        case .canvas(let raw):
            if let aspect = CanvasAspect(rawValue: raw) { requestAspect(aspect) }
        case .caption:
            selectedCaption = selectedCaption == suggestion ? nil : suggestion
            return
        }
        applied.insert(suggestion.id)
    }

    // MARK: Finish card

    private var finishCard: some View {
        VStack(spacing: CirclesMetrics.spacingM) {
            Image(systemName: "checkmark.circle.fill")
                .font(.title)
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text(finish == .journey ? String(localized: "Journey complete") : session.current.title)
                .font(.title3.weight(.semibold))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if finish == .journey {
                CirclesPillButton(String(localized: "Share journey"), systemImage: "square.and.arrow.up", fullWidth: true) { share(journey: true) }
                CirclesPillButton(String(localized: "Play again"), systemImage: "arrow.counterclockwise", prominent: false, fullWidth: true) { playAgain() }
                CirclesPillButton(String(localized: "Done"), prominent: false, fullWidth: true) { close() }
            } else if session.hasNext {
                CirclesPillButton(String(localized: "Next picture"), systemImage: "chevron.forward", fullWidth: true) { go(1) }
                    .accessibilityIdentifier("finished-next-picture")
                    .disabled(isBusy)
                CirclesPillButton(String(localized: "Share"), systemImage: "square.and.arrow.up", prominent: false, fullWidth: true) { share(journey: false) }
                    .accessibilityIdentifier("finished-share")
            } else {
                CirclesPillButton(String(localized: "Share"), systemImage: "square.and.arrow.up", fullWidth: true) { share(journey: false) }
                CirclesPillButton(String(localized: "Play again"), systemImage: "arrow.counterclockwise", prominent: false, fullWidth: true) { playAgain() }
            }
        }
        .frame(maxWidth: 360)
        .frame(maxWidth: .infinity)
    }

    // MARK: Loading

    private func setUp() {
        let library = library
        controller.onSplits = { count, level in
            SoundEngine.shared.play(count > 2 ? .burst(count: count) : .pop(level: level))
            Haptics.shared.split(level: level, count: count)
            library.record(splits: count)
        }
        controller.onComplete = { completed() }
    }

    /// Loads `session.current`. The first picture (or a restart) appears as one dot; later ones morph in.
    private func loadCurrent(restart: Bool = false) async {
        advance?.cancel()
        isBusy = true
        defer { isBusy = false }
        let item = session.current
        let isFirst = !hasLoaded
        finish = nil
        finishRequested = false
        selectedCaption = nil
        loadedItemID = nil
        hideSuggestions = false
        applied = []
        controller.stopAutoReveal()
        do {
            let loaded = try await PictureLoader.load(item, aspect: session.aspect)
            // A saved piece keeps the proportions it was saved with.
            if isFirst, !session.isJourney, settings.matchPhotoAspect, !item.source.isGenerated, item.pieceID == nil {
                session.aspect = loaded.naturalAspect
            }
            info = loaded
            applyLook()
            if isFirst || restart {
                controller.setPhotoOverlay(false, animated: false)
                controller.load(image: loaded.image, aspect: session.aspect, focus: loaded.focus)
            } else {
                controller.setPhotoOverlay(false)
                SoundEngine.shared.play(.whoosh)
                Haptics.shared.transition()
                await controller.transition(to: loaded.image, focus: loaded.focus)
            }
            loadedItemID = item.id
            hasLoaded = true
            // Only the picture the session opened with continues a saved reveal; journey steps start fresh.
            let cells = session.aspect.cells
            if isFirst, !restart, let id = item.pieceID, let log = library.log(for: id), !log.events.isEmpty,
               log.grid.columns == cells.columns, log.grid.rows == cells.rows {
                isRestoring = true
                controller.restore(log)
                isRestoring = false
                if controller.isComplete {
                    finishRequested = true
                    controller.setPhotoOverlay(true, animated: false)
                    session.finished.insert(item.id)
                    finish = .picture
                }
            }
        } catch {
            loadError = (error as? LocalizedError)?.errorDescription ?? String(localized: "This picture could not be opened.")
        }
    }

    private func applyLook() {
        if controller.style != settings.style { controller.style = settings.style }
        if let info { controller.background = info.background(for: settings.style.backdrop) }
        if controller.reduceMotion != reduceMotion { controller.reduceMotion = reduceMotion }
    }

    private func updateStyle(_ change: (inout RenderStyle) -> Void) {
        var style = settings.style
        change(&style)
        settings.style = style
        applyLook()
    }

    // MARK: Actions

    private func toggleAuto() {
        if controller.isAutoRevealing {
            controller.stopAutoReveal()
        } else if let info {
            let order = info.availableOrders.contains(settings.revealOrder) ? settings.revealOrder : .smart
            controller.startAutoReveal(order: order, duration: settings.autoRevealSeconds, weights: info.weights(for: order))
        }
    }

    private func finishNow() {
        guard info != nil, !controller.isComplete else { return }
        finishRequested = true
        controller.stopAutoReveal()
        controller.finish()
    }

    /// Completes the picture by itself once enough of it was revealed by hand.
    private func autoFinishIfNeeded() {
        guard !finishRequested, !isRestoring, finish == nil, controller.progress >= settings.finishThreshold,
              !controller.isComplete, !controller.isAutoRevealing, !controller.isTransitioning else { return }
        finishRequested = true
        controller.finish()
    }

    private func peek(_ pressed: Bool) {
        guard finish == nil else { return }
        controller.setPhotoOverlay(pressed)
    }

    private func requestStartOver() {
        if controller.progress > 0.05 { confirmStartOver = true } else { startOver() }
    }

    private func startOver() {
        advance?.cancel()
        finish = nil
        finishRequested = false
        controller.stopAutoReveal()
        controller.setPhotoOverlay(false)
        Task {
            isBusy = true
            await controller.resetAnimated()
            isBusy = false
        }
    }

    private func playAgain() {
        if session.isJourney {
            session.finished = []
            segments = [:]
            if session.index != 0 {
                session.index = 0
                return
            }
        }
        startOver()
    }

    private func requestAspect(_ aspect: CanvasAspect) {
        guard aspect != session.aspect, !isBusy else { return }
        if controller.progress > 0.05 { pendingAspect = aspect } else { applyAspect(aspect) }
    }

    private func applyAspect(_ aspect: CanvasAspect) {
        pendingAspect = nil
        session.aspect = aspect
        settings.aspect = aspect
        Task { await loadCurrent(restart: true) }
    }

    private func go(_ delta: Int) {
        let target = session.index + delta
        guard !isBusy, session.items.indices.contains(target) else { return }
        advance?.cancel()
        save()
        session.index = target
    }

    private func completed() {
        guard !isRestoring, pictureReady else { return }
        let item = session.current
        finishRequested = true
        SoundEngine.shared.play(.complete)
        Haptics.shared.complete()
        confetti += 1
        controller.setPhotoOverlay(true)
        library.recordFinishedPicture(style: controller.style)
        save()
        if let segment = currentSegment() { segments[item.id] = segment }
        session.finished.insert(item.id)
        if session.isJourney, !session.hasNext {
            if session.isFinished { library.recordFinishedJourney() }
            finish = .journey
        } else {
            finish = .picture
            if session.hasNext, settings.autoAdvance {
                advance = Task {
                    try? await Task.sleep(for: .seconds(2.5))
                    // Not while the player is busy sharing.
                    if !Task.isCancelled, router.sheet == nil { go(1) }
                }
            }
        }
    }

    // MARK: Share and save

    // During a morph, the next picture's ideas can arrive before the canvas changes.
    private var pictureReady: Bool {
        !isBusy && loadedItemID == session.current.id
    }

    private func currentSegment() -> ShareSegment? {
        guard pictureReady, let info else { return nil }
        return ShareSegment(picture: info, replay: controller.replayLog, selectedCaption: selectedCaption)
    }

    private func share(journey: Bool) {
        guard pictureReady else { return }
        advance?.cancel()
        var list = journey ? session.items.compactMap { segments[$0.id] } : []
        if list.isEmpty, let segment = currentSegment() { list = [segment] }
        guard !list.isEmpty else { return }
        let title = journey ? session.title : session.current.title
        router.sheet = .share(ShareDraft(title: title, segments: list, style: controller.style, background: controller.background))
    }

    private func save() {
        guard loadedItemID == session.current.id, controller.splitCount > 0 else { return }
        let item = session.current
        let id = item.pieceID ?? UUID()
        if item.pieceID == nil { session.items[session.index].pieceID = id }
        let piece = Piece(id: id, title: item.title, source: item.source, aspect: session.aspect, style: controller.style,
                          progress: controller.progress, isComplete: controller.isComplete,
                          createdAt: library.piece(id)?.createdAt ?? Date())
        let cells = session.aspect.cells
        let scale = 320 / Double(max(cells.columns, cells.rows))
        let thumbnail = controller.snapshot(pixelWidth: Int((Double(cells.columns) * scale).rounded()),
                                            pixelHeight: Int((Double(cells.rows) * scale).rounded()))
        library.save(piece, log: controller.replayLog, thumbnail: thumbnail)
        library.flush()
        settings.hasPlayedBefore = true
    }

    private func leave() {
        guard !didLeave else { return }
        didLeave = true
        advance?.cancel()
        controller.stopAutoReveal()
        save()
    }

    private func close() {
        leave()
        router.session = nil
    }
}

/// The progress ring on its own, so progress updates redraw only this view.
private struct ProgressBadge: View {
    let controller: CanvasController
    let onChange: () -> Void

    var body: some View {
        let progress = controller.progress
        ProgressRing(value: progress, label: (floor(progress * 100) / 100).formatted(.percent.precision(.fractionLength(0))), diameter: 40)
            .onChange(of: progress) { onChange() }
    }
}

/// A secondary pill that reports press and release, for press-and-hold actions.
private struct HoldStyle: ButtonStyle {
    let onPress: (Bool) -> Void

    func makeBody(configuration: Configuration) -> some View {
        CirclesPillButtonStyle(prominent: false).makeBody(configuration: configuration)
            .onChange(of: configuration.isPressed) { _, pressed in onPress(pressed) }
    }
}
#endif
