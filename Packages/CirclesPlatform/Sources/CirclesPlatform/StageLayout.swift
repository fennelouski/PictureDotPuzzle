import SwiftUI

/// The one layout decision every screen shares: where the square-ish canvas
/// (the stage) goes and where the controls go. Pure geometry, in the
/// coordinate space of the view whose size and fold were measured.
///
/// - On a fold, the stage takes one pane and the controls the other. Book
///   posture: controls leading, stage trailing. Laptop posture: controls on
///   the standing top pane, stage on the bottom pane lying on the table,
///   because the stage is touched constantly.
/// - Tall windows: stage on top, controls below.
/// - Windows wider than 1.15 times their height: controls beside the stage.
///   The stage gets a square; the controls get what is left, up to 420 points.
///   A short window that cannot spare `minControls` shrinks them to a rail.
public struct StageLayout: Equatable, Sendable {
    /// How the stage and the controls sit together.
    public enum Arrangement: Equatable, Sendable {
        /// Stacked. Controls below the stage, or above it on a laptop-posture fold.
        case column
        /// Controls beside the stage, on the leading side.
        case row
    }

    /// Whether the two areas are stacked or side by side.
    public var arrangement: Arrangement
    /// Where the canvas goes. Center a square canvas inside it.
    public var stage: CGRect
    /// Where the controls go.
    public var controls: CGRect
    /// True when the areas are the two panes of a fold.
    public var followsFold: Bool
    /// True when the controls are a narrow side rail with room for icons only.
    public var isRail: Bool

    /// Row controls never grow wider than this; the stage takes the rest.
    static let maxControlsWidth: CGFloat = 420
    /// The narrowest side rail: one 44-point button with comfortable padding.
    static let railWidth: CGFloat = 96
    /// Below this height a row layout may shrink its controls to a rail.
    static let compactHeight: CGFloat = 480
    /// A fold pane narrower than this is not used; both areas share the other pane.
    static let minPane: CGFloat = 120

    /// Lays out `size` minus `safeArea`, following `fold` when there is one.
    /// `minControls` is the least height (column) or width (row) the controls need.
    public init(size: CGSize, safeArea: EdgeInsets = EdgeInsets(), fold: FoldGeometry, minControls: CGFloat = 148) {
        // Checked before making a rect: CGRect reports a negative size as positive.
        let safeWidth = size.width - safeArea.leading - safeArea.trailing
        let safeHeight = size.height - safeArea.top - safeArea.bottom
        guard safeWidth > 0, safeHeight > 0 else {
            self.init(arrangement: .column, stage: .zero, controls: .zero, followsFold: false, isRail: false)
            return
        }
        let safe = CGRect(x: safeArea.leading, y: safeArea.top, width: safeWidth, height: safeHeight)
        func clip(_ pane: CGRect) -> CGRect {
            let clipped = pane.intersection(safe)
            return clipped.isNull ? .zero : clipped
        }
        switch FoldSplit(FoldGeometry(size: size, crease: fold.crease, isFolded: fold.isFolded)) {
        case .none:
            self = Self.plain(in: safe, minControls: minControls)
        case let .sideBySide(leading, trailing):
            let controls = clip(leading), stage = clip(trailing)
            if min(controls.width, stage.width) >= Self.minPane {
                self.init(arrangement: .row, stage: stage, controls: controls, followsFold: true,
                          isRail: controls.width < minControls)
            } else {
                self = Self.plain(in: controls.width > stage.width ? controls : stage, minControls: minControls)
            }
        case let .stacked(top, bottom):
            let controls = clip(top), stage = clip(bottom)
            if min(controls.height, stage.height) >= Self.minPane {
                self.init(arrangement: .column, stage: stage, controls: controls, followsFold: true, isRail: false)
            } else {
                self = Self.plain(in: controls.height > stage.height ? controls : stage, minControls: minControls)
            }
        }
    }

    init(arrangement: Arrangement, stage: CGRect, controls: CGRect, followsFold: Bool, isRail: Bool) {
        self.arrangement = arrangement
        self.stage = stage
        self.controls = controls
        self.followsFold = followsFold
        self.isRail = isRail
    }

    /// The rules for an area with no fold in it.
    private static func plain(in bounds: CGRect, minControls: CGFloat) -> StageLayout {
        let width = bounds.width, height = bounds.height
        if width > height * 1.15 {
            let floor = min(height < compactHeight ? railWidth : minControls, width / 2)
            let controlsWidth = min(max(width - height, floor), max(maxControlsWidth, floor))
            let (controls, stage) = bounds.divided(atDistance: controlsWidth, from: .minXEdge)
            return StageLayout(arrangement: .row, stage: stage, controls: controls,
                               followsFold: false, isRail: controlsWidth < minControls)
        }
        let controlsHeight = max(height - width, min(minControls, height / 2))
        let (stage, controls) = bounds.divided(atDistance: height - controlsHeight, from: .minYEdge)
        return StageLayout(arrangement: .column, stage: stage, controls: controls, followsFold: false, isRail: false)
    }
}

/// Places a stage and its controls with `StageLayout` and follows the fold.
/// It fills the space it is given and stays inside the safe area; draw
/// backgrounds behind it. Both builders get the layout so they can adapt.
public struct StageScaffold<Stage: View, Controls: View>: View {
    private let minControls: CGFloat
    private let stage: (StageLayout) -> Stage
    private let controls: (StageLayout) -> Controls
    @State private var fold = FoldGeometry.none
    @Environment(\.layoutDirection) private var layoutDirection

    /// Creates a scaffold. `minControls` is passed on to `StageLayout`.
    public init(minControls: CGFloat = 148,
                @ViewBuilder stage: @escaping (StageLayout) -> Stage,
                @ViewBuilder controls: @escaping (StageLayout) -> Controls) {
        self.minControls = minControls
        self.stage = stage
        self.controls = controls
    }

    public var body: some View {
        let layout = StageLayout(size: fold.size, fold: fold, minControls: minControls)
        ZStack {
            Color.clear
            if layout.stage.width > 0, layout.stage.height > 0 {
                place(stage(layout), in: layout.stage)
                place(controls(layout), in: layout.controls)
            }
        }
        .readFold(into: $fold)
        // The fold is a physical place, so measure and place in fixed
        // left-to-right coordinates; the content keeps its own direction.
        .environment(\.layoutDirection, .leftToRight)
    }

    private func place(_ content: some View, in rect: CGRect) -> some View {
        content
            .environment(\.layoutDirection, layoutDirection)
            .frame(width: rect.width, height: rect.height)
            .position(x: rect.midX, y: rect.midY)
    }
}
