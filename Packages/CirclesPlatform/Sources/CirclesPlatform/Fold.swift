//  iPhone Duo support. The inside screen of an open Duo has a fold down the
//  middle: nothing tappable may sit in it and the canvas must never straddle
//  it. Ported from Kuku's Fold.swift and Torch Touch's DuoSupport.swift.
//
//  Apple's split: reserved regions (where the fold is) drive layout, the hinge
//  drives effects only. The geometry types are pure so layouts are unit tested;
//  the iOS 27.1 APIs are touched only in `FoldGeometry.init(_:)` and
//  `observeHinge(_:)`.

import SwiftUI

/// Where the fold of the current display is, in the coordinate space of the
/// view that measured it. `crease == nil` means this display does not fold:
/// a closed iPhone Duo, any other iPhone, an iPad or a Mac.
public struct FoldGeometry: Equatable, Sendable {
    /// The size of the view that measured the fold.
    public var size: CGSize
    /// The fold, including the margin the system asks content to keep.
    public var crease: CGRect?
    /// True while the phone is partly folded and the crease is a real bend.
    public var isFolded: Bool

    /// No fold, and no size measured yet.
    public static let none = FoldGeometry(size: .zero, crease: nil, isFolded: false)

    /// True on a display with a fold, flat or bent.
    public var isFoldingDisplay: Bool { crease != nil }

    /// Creates a fold description from plain values.
    public init(size: CGSize, crease: CGRect?, isFolded: Bool) {
        self.size = size
        self.crease = crease
        self.isFolded = isFolded
    }
}

/// The two panes either side of a fold.
public enum FoldSplit: Equatable, Sendable {
    /// No fold.
    case none
    /// A vertical crease: the phone held like a book.
    case sideBySide(leading: CGRect, trailing: CGRect)
    /// A horizontal crease: the phone propped open like a laptop.
    case stacked(top: CGRect, bottom: CGRect)

    /// The smallest gap kept around a real bend.
    static let foldedGutter: CGFloat = 36
    /// The gap kept when flat, so panes do not jump as the phone starts to fold.
    static let flatGutter: CGFloat = 16

    /// Splits `fold.size` into two panes with a gutter around the crease.
    public init(_ fold: FoldGeometry) {
        let size = fold.size
        guard let crease = fold.crease, size.width > 0, size.height > 0 else {
            self = .none
            return
        }
        let minimum = fold.isFolded ? Self.foldedGutter : Self.flatGutter
        if crease.height >= crease.width {
            let gap = max(crease.width, minimum)
            let leadingWidth = max(0, min(size.width, crease.midX - gap / 2))
            let trailingX = max(0, min(size.width, crease.midX + gap / 2))
            self = .sideBySide(
                leading: CGRect(x: 0, y: 0, width: leadingWidth, height: size.height),
                trailing: CGRect(x: trailingX, y: 0, width: size.width - trailingX, height: size.height))
        } else {
            let gap = max(crease.height, minimum)
            let topHeight = max(0, min(size.height, crease.midY - gap / 2))
            let bottomY = max(0, min(size.height, crease.midY + gap / 2))
            self = .stacked(
                top: CGRect(x: 0, y: 0, width: size.width, height: topHeight),
                bottom: CGRect(x: 0, y: bottomY, width: size.width, height: size.height - bottomY))
        }
    }
}

/// The state of the device hinge. Use it for effects, never for layout.
public struct HingeReading: Equatable, Sendable {
    /// True when the phone is shut.
    public var isClosed: Bool
    /// How far the hinge is open. 180 is flat.
    public var angleDegrees: Double

    /// Creates a reading from plain values.
    public init(isClosed: Bool, angleDegrees: Double) {
        self.isClosed = isClosed
        self.angleDegrees = angleDegrees
    }
}

/// Pretend Duo hardware, because the Simulator cannot fold. Works in every
/// build configuration so UI tests and screenshots can use it. Launch with
/// `-CirclesSimulatedFold book|bookFlat|laptop|laptopFlat` for a crease down
/// (book) or across (laptop) the middle, and `-CirclesSimulatedHinge 95` for
/// a hinge open to that many degrees.
enum FoldSimulation {
    static let mode = UserDefaults.standard.string(forKey: "CirclesSimulatedFold")
    static let hinge = UserDefaults.standard.string(forKey: "CirclesSimulatedHinge").flatMap(hinge(degrees:))

    static func fold(_ mode: String, in size: CGSize) -> FoldGeometry? {
        guard ["book", "bookFlat", "laptop", "laptopFlat"].contains(mode),
              size.width > 0, size.height > 0 else { return nil }
        let folded = !mode.hasSuffix("Flat")
        let thickness: CGFloat = folded ? 24 : 0
        let crease = mode.hasPrefix("book")
            ? CGRect(x: size.width / 2 - thickness / 2, y: 0, width: thickness, height: size.height)
            : CGRect(x: 0, y: size.height / 2 - thickness / 2, width: size.width, height: thickness)
        return FoldGeometry(size: size, crease: crease, isFolded: folded)
    }

    static func hinge(degrees text: String) -> HingeReading? {
        guard let degrees = Double(text), degrees.isFinite else { return nil }
        let clamped = min(max(degrees, 0), 360)
        return HingeReading(isClosed: clamped < 5, angleDegrees: clamped)
    }
}

public extension FoldGeometry {
    /// Measures the fold under `proxy`. The flat (inactive) fold is included
    /// so a two-pane layout holds the same line whether the phone is flat or
    /// bent.
    init(_ proxy: GeometryProxy) {
        let size = proxy.size
        if let mode = FoldSimulation.mode, let simulated = FoldSimulation.fold(mode, in: size) {
            self = simulated
            return
        }
        // The region's frame already includes the margins the system asks for.
        // A fold that misses this view entirely is no fold.
        if #available(iOS 27.1, macOS 27.1, *),
           let region = proxy.reservedRegions(kind: .division, options: .includeInactive).first,
           region.frame.minX < size.width, region.frame.maxX > 0,
           region.frame.minY < size.height, region.frame.maxY > 0 {
            self.init(size: size, crease: region.frame, isFolded: region.isActive)
            return
        }
        self.init(size: size, crease: nil, isFolded: false)
    }
}

private struct HingeObserver: ViewModifier {
    @Binding var reading: HingeReading?

    func body(content: Content) -> some View {
        if let simulated = FoldSimulation.hinge {
            content.onAppear { reading = simulated }
        } else if #available(iOS 27.1, macOS 27.1, *) {
            content.onHingeChange { _, context in
                reading = context.hinge.map {
                    HingeReading(isClosed: $0.status == .closed, angleDegrees: $0.angle.degrees)
                }
            }
        } else {
            content
        }
    }
}

public extension View {
    /// Keeps `fold` up to date with the size of this view and the fold under it.
    func readFold(into fold: Binding<FoldGeometry>) -> some View {
        onGeometryChange(for: FoldGeometry.self, of: { FoldGeometry($0) }) { fold.wrappedValue = $0 }
    }

    /// Keeps `reading` up to date with the device hinge. It stays nil on
    /// hardware without one.
    func observeHinge(_ reading: Binding<HingeReading?>) -> some View {
        modifier(HingeObserver(reading: reading))
    }
}
