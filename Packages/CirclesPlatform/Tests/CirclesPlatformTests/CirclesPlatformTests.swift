import SwiftUI
import Testing
@testable import CirclesPlatform

private func size(_ width: CGFloat, _ height: CGFloat) -> CGSize { CGSize(width: width, height: height) }
private func rect(_ x: CGFloat, _ y: CGFloat, _ width: CGFloat, _ height: CGFloat) -> CGRect {
    CGRect(x: x, y: y, width: width, height: height)
}

/// A pretend fold down or across the middle, or no fold for a nil mode.
private func fold(_ mode: String?, _ size: CGSize) -> FoldGeometry {
    mode.flatMap { FoldSimulation.fold($0, in: size) } ?? FoldGeometry(size: size, crease: nil, isFolded: false)
}

/// True when `rect` lies wholly on one side of the crease.
private func isClear(_ rect: CGRect, of crease: CGRect) -> Bool {
    crease.height >= crease.width
        ? rect.maxX <= crease.minX || rect.minX >= crease.maxX
        : rect.maxY <= crease.minY || rect.minY >= crease.maxY
}

private func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat {
    let shared = a.intersection(b)
    return shared.isNull ? 0 : shared.width * shared.height
}

@Suite struct FoldSplitTests {
    @Test func noCreaseOrNoSizeIsNoSplit() {
        #expect(FoldSplit(.none) == .none)
        #expect(FoldSplit(FoldGeometry(size: size(393, 852), crease: nil, isFolded: false)) == .none)
        #expect(FoldSplit(FoldGeometry(size: .zero, crease: rect(0, 0, 0, 10), isFolded: true)) == .none)
    }

    @Test func bookFoldKeepsTheFoldedGutter() {
        let split = FoldSplit(fold("book", size(951, 669)))
        #expect(split == .sideBySide(leading: rect(0, 0, 457.5, 669), trailing: rect(493.5, 0, 457.5, 669)))
    }

    @Test func flatBookFoldKeepsASmallerGutter() {
        let split = FoldSplit(fold("bookFlat", size(951, 669)))
        #expect(split == .sideBySide(leading: rect(0, 0, 467.5, 669), trailing: rect(483.5, 0, 467.5, 669)))
    }

    @Test func laptopFoldStacksThePanes() {
        let split = FoldSplit(fold("laptop", size(669, 951)))
        #expect(split == .stacked(top: rect(0, 0, 669, 457.5), bottom: rect(0, 493.5, 669, 457.5)))
        let flat = FoldSplit(fold("laptopFlat", size(669, 951)))
        #expect(flat == .stacked(top: rect(0, 0, 669, 467.5), bottom: rect(0, 483.5, 669, 467.5)))
    }

    @Test func aCreaseWiderThanTheGutterWins() {
        let wide = FoldGeometry(size: size(900, 600), crease: rect(420, 0, 60, 600), isFolded: true)
        #expect(FoldSplit(wide) == .sideBySide(leading: rect(0, 0, 420, 600), trailing: rect(480, 0, 420, 600)))
    }

    @Test func aCreaseOffTheEdgeNeverMakesNegativePanes() {
        let off = FoldGeometry(size: size(400, 800), crease: rect(-50, 0, 10, 800), isFolded: true)
        guard case let .sideBySide(leading, trailing) = FoldSplit(off) else {
            Issue.record("expected a side by side split")
            return
        }
        #expect(leading.width == 0)
        #expect(trailing == rect(0, 0, 400, 800))
    }

    @Test func simulationUnderstandsOnlyItsFourModes() {
        #expect(FoldSimulation.fold("book", in: size(669, 951))
            == FoldGeometry(size: size(669, 951), crease: rect(322.5, 0, 24, 951), isFolded: true))
        #expect(FoldSimulation.fold("laptopFlat", in: size(669, 951))
            == FoldGeometry(size: size(669, 951), crease: rect(0, 475.5, 669, 0), isFolded: false))
        #expect(FoldSimulation.fold("tent", in: size(669, 951)) == nil)
        #expect(FoldSimulation.fold("book", in: .zero) == nil)
    }

    @Test func simulatedHingeRejectsNonsense() {
        #expect(FoldSimulation.hinge(degrees: "95") == HingeReading(isClosed: false, angleDegrees: 95))
        #expect(FoldSimulation.hinge(degrees: "2") == HingeReading(isClosed: true, angleDegrees: 2))
        #expect(FoldSimulation.hinge(degrees: "900")?.angleDegrees == 360)
        #expect(FoldSimulation.hinge(degrees: "wide") == nil)
        #expect(FoldSimulation.hinge(degrees: "nan") == nil)
    }
}

@Suite struct StageLayoutTests {
    struct Case: CustomTestStringConvertible, Sendable {
        var size: CGSize
        var fold: String?
        var arrangement: StageLayout.Arrangement
        var testDescription: String { "\(Int(size.width))x\(Int(size.height)) \(fold ?? "no fold")" }
    }

    static let cases: [Case] = [
        Case(size: size(320, 568), arrangement: .column),
        Case(size: size(375, 667), arrangement: .column),
        Case(size: size(393, 852), arrangement: .column),
        Case(size: size(440, 956), arrangement: .column),
        Case(size: size(852, 393), arrangement: .row),
        Case(size: size(669, 951), fold: "book", arrangement: .row),
        Case(size: size(669, 951), fold: "bookFlat", arrangement: .row),
        Case(size: size(951, 669), fold: "book", arrangement: .row),
        Case(size: size(951, 669), fold: "bookFlat", arrangement: .row),
        Case(size: size(669, 951), fold: "laptop", arrangement: .column),
        Case(size: size(669, 951), fold: "laptopFlat", arrangement: .column),
        Case(size: size(951, 669), fold: "laptop", arrangement: .column),
        Case(size: size(744, 1133), arrangement: .column),
        Case(size: size(1366, 1024), arrangement: .row),
        Case(size: size(1200, 800), arrangement: .row),
        Case(size: size(500, 400), arrangement: .row),
        Case(size: size(466, 678), arrangement: .column),   // Duo outside screen
        Case(size: size(678, 466), arrangement: .row),
    ]

    /// Every size: the right arrangement, both areas inside the window, no
    /// overlap, nothing on the crease, and a stage big enough to play on.
    @Test(arguments: cases)
    func areasNeverOverlapLeaveTheWindowOrTouchTheCrease(_ c: Case) {
        let geometry = fold(c.fold, c.size)
        let layout = StageLayout(size: c.size, fold: geometry)
        let window = CGRect(origin: .zero, size: c.size)

        #expect(layout.arrangement == c.arrangement)
        #expect(layout.followsFold == (c.fold != nil))
        #expect(window.contains(layout.stage))
        #expect(window.contains(layout.controls))
        #expect(overlap(layout.stage, layout.controls) == 0)
        #expect(min(layout.stage.width, layout.stage.height) >= 300)
        #expect(min(layout.controls.width, layout.controls.height) >= StageLayout.railWidth)
        if let crease = geometry.crease {
            #expect(isClear(layout.stage, of: crease))
            #expect(isClear(layout.controls, of: crease))
        } else {
            // Without a fold the two areas tile the window.
            #expect(layout.stage.union(layout.controls) == window)
        }
    }

    @Test func tallPhonesPutASquareStageOnTop() {
        let layout = StageLayout(size: size(393, 852), fold: .none)
        #expect(layout.stage == rect(0, 0, 393, 393))
        #expect(layout.controls == rect(0, 393, 393, 459))
        #expect(!layout.isRail)
    }

    @Test func nearlySquareWindowsStillLeaveRoomForControls() {
        let layout = StageLayout(size: size(600, 600), fold: .none)
        #expect(layout.arrangement == .column)
        #expect(layout.stage == rect(0, 0, 600, 452))
        #expect(layout.controls == rect(0, 452, 600, 148))
    }

    @Test func wideWindowsPutControlsBesideASquareStage() {
        let iPad = StageLayout(size: size(1366, 1024), fold: .none)
        #expect(iPad.controls == rect(0, 0, 342, 1024))
        #expect(iPad.stage == rect(342, 0, 1024, 1024))

        let mac = StageLayout(size: size(1200, 800), fold: .none)
        #expect(mac.controls == rect(0, 0, 400, 800))
        #expect(mac.stage == rect(400, 0, 800, 800))
        #expect(!mac.isRail)
    }

    @Test func veryWideWindowsCapTheControls() {
        let layout = StageLayout(size: size(2000, 800), fold: .none)
        #expect(layout.controls.width == StageLayout.maxControlsWidth)
        #expect(layout.stage == rect(420, 0, 1580, 800))
    }

    @Test func landscapePhonesKeepTheStageSquareAndUseTheRest() {
        let layout = StageLayout(size: size(852, 393), fold: .none)
        #expect(layout.controls == rect(0, 0, 420, 393))
        #expect(layout.stage == rect(420, 0, 432, 393))
        #expect(!layout.isRail)
    }

    @Test func shortWindowsShrinkControlsToARail() {
        let tiny = StageLayout(size: size(500, 400), fold: .none)
        #expect(tiny.isRail)
        #expect(tiny.controls == rect(0, 0, 100, 400))
        #expect(tiny.stage == rect(100, 0, 400, 400))

        // No room even for a square stage: the rail holds its minimum width.
        let tighter = StageLayout(size: size(470, 400), fold: .none)
        #expect(tighter.isRail)
        #expect(tighter.controls.width == StageLayout.railWidth)

        // A taller window is not compact, so the controls keep their full minimum.
        let roomy = StageLayout(size: size(720, 600), fold: .none)
        #expect(!roomy.isRail)
        #expect(roomy.controls.width == 148)
    }

    @Test func minControlsIsRespected() {
        let column = StageLayout(size: size(600, 600), fold: .none, minControls: 220)
        #expect(column.controls.height == 220)
        let row = StageLayout(size: size(900, 760), fold: .none, minControls: 220)
        #expect(row.controls.width == 220)
    }

    @Test func bookPostureHasControlsLeadingAndStageTrailing() throws {
        let geometry = fold("book", size(951, 669))
        let crease = try #require(geometry.crease)
        let layout = StageLayout(size: geometry.size, fold: geometry)
        #expect(layout.controls == rect(0, 0, 457.5, 669))
        #expect(layout.stage == rect(493.5, 0, 457.5, 669))
        #expect(layout.controls.maxX <= crease.minX)
        #expect(layout.stage.minX >= crease.maxX)
        #expect(!layout.isRail)
    }

    @Test func laptopPostureHasTheStageOnTheBottomPane() throws {
        let geometry = fold("laptop", size(669, 951))
        let crease = try #require(geometry.crease)
        let layout = StageLayout(size: geometry.size, fold: geometry)
        #expect(layout.controls == rect(0, 0, 669, 457.5))
        #expect(layout.stage == rect(0, 493.5, 669, 457.5))
        #expect(layout.controls.maxY <= crease.minY)
        #expect(layout.stage.minY >= crease.maxY)
    }

    @Test func safeAreaIsKeptClear() {
        let insets = EdgeInsets(top: 59, leading: 0, bottom: 34, trailing: 0)
        let portrait = StageLayout(size: size(393, 852), safeArea: insets, fold: .none)
        #expect(portrait.stage == rect(0, 59, 393, 393))
        #expect(portrait.controls == rect(0, 452, 393, 366))

        let sides = EdgeInsets(top: 0, leading: 59, bottom: 21, trailing: 59)
        let landscape = StageLayout(size: size(852, 393), safeArea: sides, fold: .none)
        #expect(landscape.controls == rect(59, 0, 362, 372))
        #expect(landscape.stage == rect(421, 0, 372, 372))

        let geometry = fold("book", size(951, 669))
        let folded = StageLayout(size: geometry.size, safeArea: EdgeInsets(top: 24, leading: 10, bottom: 20, trailing: 10),
                                 fold: geometry)
        #expect(folded.controls == rect(10, 24, 447.5, 625))
        #expect(folded.stage == rect(493.5, 24, 447.5, 625))
    }

    @Test func aCreaseNearTheEdgePutsBothAreasOnTheBigPane() throws {
        let geometry = FoldGeometry(size: size(400, 800), crease: rect(30, 0, 0, 800), isFolded: false)
        let crease = try #require(geometry.crease)
        let layout = StageLayout(size: geometry.size, fold: geometry)
        #expect(!layout.followsFold)
        #expect(layout.arrangement == .column)
        #expect(layout.stage == rect(38, 0, 362, 362))
        #expect(layout.controls == rect(38, 362, 362, 438))
        #expect(isClear(layout.stage, of: crease))
        #expect(isClear(layout.controls, of: crease))
    }

    /// The rules hold for any window, insets and crease, not only the listed
    /// sizes: areas with room in them stay inside the safe area, off the
    /// crease and off each other.
    @Test func randomWindowsInsetsAndCreasesKeepTheRules() {
        struct Generator: RandomNumberGenerator {
            var state: UInt64 = 42
            mutating func next() -> UInt64 {
                state = state &* 6364136223846793005 &+ 1442695040888963407
                return state
            }
        }
        func area(_ a: CGRect, _ b: CGRect) -> CGFloat {
            let shared = a.intersection(b)
            return shared.isNull || shared.width < 0.001 || shared.height < 0.001 ? 0 : shared.width * shared.height
        }
        var random = Generator()
        var broken: [String] = []
        for _ in 0..<20_000 {
            let w = CGFloat.random(in: 1...1500, using: &random), h = CGFloat.random(in: 1...1500, using: &random)
            let insets = EdgeInsets(top: .random(in: 0...80, using: &random), leading: .random(in: 0...80, using: &random),
                                    bottom: .random(in: 0...80, using: &random), trailing: .random(in: 0...80, using: &random))
            let crease: CGRect? = switch Int.random(in: 0..<3, using: &random) {
            case 0: nil
            case 1: rect(.random(in: -100...w + 100, using: &random), 0, .random(in: 0...80, using: &random), h)
            default: rect(0, .random(in: -100...h + 100, using: &random), w, .random(in: 0...80, using: &random))
            }
            let geometry = FoldGeometry(size: size(w, h), crease: crease, isFolded: .random(using: &random))
            let layout = StageLayout(size: geometry.size, safeArea: insets, fold: geometry,
                                     minControls: .random(in: 0...400, using: &random))
            let safe = rect(insets.leading, insets.top, w - insets.leading - insets.trailing, h - insets.top - insets.bottom)
            var ok = area(layout.stage, layout.controls) == 0
            for pane in [layout.stage, layout.controls] where pane.width > 0 && pane.height > 0 {
                ok = ok && safe.insetBy(dx: -0.001, dy: -0.001).contains(pane)
                ok = ok && (crease.map { isClear(pane, of: $0.insetBy(dx: 0.001, dy: 0.001)) } ?? true)
            }
            if !ok { broken.append("\(geometry) \(insets) -> \(layout)") }
        }
        #expect(broken.isEmpty, "\(broken.prefix(3))")
    }

    @Test func emptyAndOversizedInsetsDoNotCrash() {
        #expect(StageLayout(size: .zero, fold: .none).stage == .zero)
        let swallowed = StageLayout(size: size(100, 100), safeArea: EdgeInsets(top: 80, leading: 0, bottom: 80, trailing: 0),
                                    fold: .none)
        #expect(swallowed.stage == .zero)
        #expect(swallowed.controls == .zero)
    }
}

@Suite struct FlowLayoutTests {
    private func frames(_ sizes: [CGSize], width: CGFloat) -> [CGRect] {
        FlowLayout.frames(for: sizes, in: width, spacing: 10, lineSpacing: 6)
    }

    private let chips = Array(repeating: CGSize(width: 50, height: 20), count: 5)

    @Test func fillsALineThenWraps() {
        // Three chips and two gaps are exactly 170 wide.
        #expect(frames(chips, width: 170) == [
            rect(0, 0, 50, 20), rect(60, 0, 50, 20), rect(120, 0, 50, 20),
            rect(0, 26, 50, 20), rect(60, 26, 50, 20),
        ])
        #expect(frames(chips, width: 169).map(\.minY) == [0, 0, 26, 26, 52])
    }

    @Test func narrowWidthsGiveOneChipPerLine() {
        let placed = frames(chips, width: 100)
        #expect(placed.map(\.minX) == [0, 0, 0, 0, 0])
        #expect(placed.map(\.minY) == [0, 26, 52, 78, 104])
    }

    @Test func aWideWidthKeepsOneLine() {
        #expect(frames(chips, width: .infinity).map(\.minY) == [0, 0, 0, 0, 0])
        #expect(frames(chips, width: .infinity).last == rect(240, 0, 50, 20))
    }

    @Test func anItemWiderThanTheLineGetsItsOwnLineWithoutAGap() {
        let placed = frames([size(200, 20), size(50, 20), size(200, 20)], width: 100)
        #expect(placed == [rect(0, 0, 200, 20), rect(0, 26, 50, 20), rect(0, 52, 200, 20)])
    }

    @Test func mixedHeightsAreCenteredOnTheirLine() {
        let placed = frames([size(50, 20), size(50, 40), size(50, 20)], width: 110)
        #expect(placed == [rect(0, 10, 50, 20), rect(60, 0, 50, 40), rect(0, 46, 50, 20)])
    }

    @Test func nothingToPlace() {
        #expect(frames([], width: 100).isEmpty)
    }
}

@Suite struct HapticsTests {
    @Test func deeperSplitsAreLighterAndSharper() {
        let taps = (0...8).map { Haptics.splitTap(level: $0, count: 1) }
        for (shallow, deep) in zip(taps, taps.dropFirst()) {
            #expect(deep.intensity < shallow.intensity)
            #expect(deep.sharpness > shallow.sharpness)
        }
        // Levels outside the tree clamp instead of leaving the 0...1 range.
        #expect(Haptics.splitTap(level: 99, count: 1) == taps[8])
        #expect(Haptics.splitTap(level: -3, count: 1) == taps[0])
    }

    @Test func aBurstIsOneSlightlyStrongerTap() {
        let one = Haptics.splitTap(level: 4, count: 1)
        let few = Haptics.splitTap(level: 4, count: 4)
        let many = Haptics.splitTap(level: 4, count: 100_000)
        #expect(few.intensity > one.intensity)
        #expect(many.intensity > few.intensity)
        #expect(many.intensity - one.intensity <= 0.2001)
        #expect(Haptics.splitTap(level: 0, count: .max).intensity <= 1)
        #expect(Haptics.splitTap(level: 4, count: 0) == one)
    }

    @Test func completeIsThreeRisingTaps() {
        let taps = Haptics.completeTaps
        #expect(taps.count == 3)
        #expect(taps.map(\.time) == taps.map(\.time).sorted())
        #expect(taps[0].intensity < taps[1].intensity && taps[1].intensity < taps[2].intensity)
        #expect(taps[0].sharpness < taps[1].sharpness && taps[1].sharpness < taps[2].sharpness)
    }

    @Test func everyPatternStaysInRange() {
        let all = Haptics.completeTaps + Haptics.successTaps + Haptics.failureTaps + Haptics.transitionTaps
        for tap in all {
            #expect((0...1).contains(tap.intensity))
            #expect((0...1).contains(tap.sharpness))
            #expect(tap.time >= 0)
        }
    }

    @Test func rateLimiterAllowsAboutTwentyFiveASecond() {
        var limiter = RateLimiter(interval: 0.04)
        // One call per millisecond for a second.
        let allowed = (0..<1000).filter { limiter.allow(at: 100 + Double($0) / 1000) }.count
        #expect((24...26).contains(allowed))
    }

    @Test func callsAreSafeWhereThereIsNoEngine() {
        let haptics = Haptics()
        haptics.isEnabled = false
        #expect(!haptics.isEnabled)
        haptics.isEnabled = true
        haptics.prepare()
        haptics.split(level: 3, count: 12)
        haptics.complete()
        haptics.select()
        haptics.success()
        haptics.failure()
        haptics.transition()
    }
}

@Suite struct ConfettiBurstTests {
    private let stage = size(400, 300)

    @Test func dotsBurstFromTheMiddleAndFadeOut() {
        for index in 0..<80 {
            let start = ConfettiBurst.dot(index, progress: 0, in: stage, reduceMotion: false)
            let end = ConfettiBurst.dot(index, progress: 1, in: stage, reduceMotion: false)
            #expect(start.center == CGPoint(x: 200, y: 150))
            #expect(start.opacity == 1)
            #expect(end.center != start.center)
            #expect(end.opacity == 0)
            #expect(start.radius >= 4 && start.radius <= 12)
        }
    }

    @Test func reduceMotionFadesInPlace() {
        for index in 0..<80 {
            let early = ConfettiBurst.dot(index, progress: 0.1, in: stage, reduceMotion: true)
            let middle = ConfettiBurst.dot(index, progress: 0.5, in: stage, reduceMotion: true)
            let late = ConfettiBurst.dot(index, progress: 0.9, in: stage, reduceMotion: true)
            #expect(early.center == middle.center && middle.center == late.center)
            #expect(early.radius == late.radius)
            #expect(middle.opacity > early.opacity && middle.opacity > late.opacity)
        }
        #expect(ConfettiBurst.dot(3, progress: 0, in: stage, reduceMotion: true).opacity == 0)
    }

    @Test func dotsSpreadInEveryDirection() {
        let ends = (0..<80).map { ConfettiBurst.dot($0, progress: 1, in: stage, reduceMotion: true).center }
        #expect(ends.contains { $0.x < 200 && $0.y < 150 })
        #expect(ends.contains { $0.x > 200 && $0.y < 150 })
        #expect(ends.contains { $0.x < 200 && $0.y > 150 })
        #expect(ends.contains { $0.x > 200 && $0.y > 150 })
        #expect(Set(ends.map { "\($0.x.rounded()),\($0.y.rounded())" }).count > 70)
    }

    @Test func progressOutsideTheBurstIsClamped() {
        #expect(ConfettiBurst.dot(5, progress: -2, in: stage, reduceMotion: false)
            == ConfettiBurst.dot(5, progress: 0, in: stage, reduceMotion: false))
        #expect(ConfettiBurst.dot(5, progress: 9, in: stage, reduceMotion: false)
            == ConfettiBurst.dot(5, progress: 1, in: stage, reduceMotion: false))
    }
}

#if canImport(AppKit)
import AppKit

/// Real SwiftUI layout and drawing, off screen.
@MainActor @Suite struct RenderingTests {
    private func fitted(_ view: some View, width: CGFloat) -> CGSize {
        NSHostingController(rootView: view).sizeThatFits(in: CGSize(width: width, height: 10_000))
    }

    @Test func flowLayoutWrapsRealChips() {
        let chips = FlowLayout {
            ForEach(0..<8) { index in
                Chip("Shape \(index)", systemImage: "circle", isSelected: index == 2) {}
            }
        }
        let wide = fitted(chips, width: 2000)
        let narrow = fitted(chips, width: 260)
        let tiny = fitted(chips, width: 60)
        #expect(wide.height >= CirclesMetrics.minTapTarget)
        #expect(narrow.width <= 260)
        #expect(narrow.height > wide.height * 2)
        #expect(tiny.height > narrow.height)
    }

    /// The scaffold measures itself, hands both builders the layout for that
    /// size, and puts each one exactly on its rect, whatever the text direction.
    @Test(arguments: [LayoutDirection.leftToRight, .rightToLeft])
    func scaffoldMeasuresItselfAndPlacesBothAreas(_ direction: LayoutDirection) async throws {
        final class Seen { var layout: StageLayout?; var stage: CGRect?; var controls: CGRect? }
        let seen = Seen()
        let scaffold = StageScaffold { layout in
            GeometryReader { proxy -> Color in
                seen.layout = layout
                seen.stage = proxy.frame(in: .global)
                return Color.red
            }
        } controls: { _ in
            GeometryReader { proxy -> Color in
                seen.controls = proxy.frame(in: .global)
                return Color.blue
            }
        }
        let host = NSHostingView(rootView: scaffold.environment(\.layoutDirection, direction))
        host.frame = CGRect(x: 0, y: 0, width: 900, height: 500)
        for _ in 0..<200 where seen.controls == nil {
            host.layoutSubtreeIfNeeded()
            try await Task.sleep(for: .milliseconds(20))
        }
        let expected = StageLayout(size: size(900, 500), fold: .none)
        #expect(expected.controls == rect(0, 0, 400, 500))
        #expect(seen.layout == expected)
        #expect(seen.stage == expected.stage)
        #expect(seen.controls == expected.controls)
    }

    @Test func shortChipsAreStillFullTapTargets() {
        for title in ["1", "I", ""] {
            let chip = fitted(Chip(title, isSelected: false) {}, width: 500)
            #expect(chip.width >= CirclesMetrics.minTapTarget)
            #expect(chip.height >= CirclesMetrics.minTapTarget)
        }
    }

    /// Asked for its ideal size, the flow offers each view its ideal width,
    /// so a view that stretches does not make the whole flow infinitely wide.
    @Test func flowLayoutHasAFiniteIdealSizeAroundAStretchyView() {
        let flow = FlowLayout {
            CirclesPillButton("Go", fullWidth: true) {}
            Chip("One", isSelected: true) {}
        }
        let ideal = fitted(flow.fixedSize(), width: 500)
        #expect(ideal.width.isFinite)
        #expect(ideal.width >= 2 * CirclesMetrics.minTapTarget)
        #expect(ideal.height >= CirclesMetrics.minTapTarget && ideal.height < 2 * CirclesMetrics.minTapTarget)
    }

    @Test func pillLabelsWrapInsteadOfTruncating() {
        let button = CirclesPillButton("Share this picture with everyone you know", systemImage: "square.and.arrow.up") {}
        let wide = fitted(button, width: 2000)
        let narrow = fitted(button, width: 160)
        #expect(wide.height >= CirclesMetrics.minTapTarget)
        #expect(narrow.width <= 160)
        #expect(narrow.height > wide.height)
    }

    @Test func everyComponentDraws() {
        let kit = VStack {
            SectionHeader("Shapes", systemImage: "circle.grid.2x2")
            GlassGroup {
                HStack {
                    CirclesIconButton(systemImage: "camera", label: "Camera") {}
                    CirclesIconButton(systemImage: "heart", label: "Favorite", isActive: true) {}
                }
            }
            GlassPanel { Text("Panel") }
            Button("Next picture") {}.buttonStyle(.circlesPrimary)
            Button("Not now") {}.buttonStyle(.circlesSecondary).disabled(true)
            ProgressRing(value: 0.42, label: "42%")
            Text("Card").circlesCard().readableWidth()
            ConfettiBurst().frame(width: 120, height: 120)
        }
        .frame(width: 320)
        let image = ImageRenderer(content: kit).cgImage
        #expect((image?.width ?? 0) >= 320)
        #expect((image?.height ?? 0) > 300)
    }
}
#endif
