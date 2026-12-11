//  The shared look of every Circles screen: Liquid Glass on iOS 26 and macOS 26,
//  thin material before that. Labels wrap instead of truncating, every control
//  is at least 44 points, and selection never relies on color alone.

import SwiftUI

/// Spacing, corner radii and sizes shared by every screen.
public enum CirclesMetrics {
    /// Between an icon and its label.
    public static let spacingXS: CGFloat = 4
    /// Between neighboring controls.
    public static let spacingS: CGFloat = 8
    /// Between rows of a group.
    public static let spacingM: CGFloat = 12
    /// Standard padding inside panels and cards.
    public static let spacingL: CGFloat = 16
    /// Between sections.
    public static let spacingXL: CGFloat = 24
    /// Corner radius of cards.
    public static let cornerCard: CGFloat = 18
    /// Corner radius of glass panels.
    public static let cornerPanel: CGFloat = 26
    /// Corner radius of pills and chips: a capsule at one line, a rounded box when the label wraps.
    public static let cornerPill: CGFloat = 22
    /// The smallest comfortable tap target.
    public static let minTapTarget: CGFloat = 44
}

extension View {
    /// Liquid Glass behind this view where the system has it, material or a flat tint before that.
    @ViewBuilder
    func circlesGlass(in shape: some Shape, tint: Color? = nil, interactive: Bool = false) -> some View {
        if #available(iOS 26, macOS 26, *) {
            glassEffect(.regular.tint(tint).interactive(interactive), in: shape)
        } else if let tint {
            background(tint, in: shape)
        } else {
            background(.ultraThinMaterial, in: shape)
        }
    }
}

public extension View {
    /// Padding and a quiet rounded background, for a block of content in a list or sheet.
    func circlesCard() -> some View {
        padding(CirclesMetrics.spacingL)
            .background(.fill.tertiary, in: RoundedRectangle(cornerRadius: CirclesMetrics.cornerCard, style: .continuous))
    }

    /// Caps the width for comfortable reading and centers the view in wider windows.
    func readableWidth(_ max: CGFloat = 620) -> some View {
        frame(maxWidth: max).frame(maxWidth: .infinity)
    }
}

/// A rounded glass container with comfortable padding, for controls that float over the canvas.
public struct GlassPanel<Content: View>: View {
    private let cornerRadius: CGFloat
    private let padding: CGFloat
    private let content: Content

    /// Creates a panel around `content`.
    public init(cornerRadius: CGFloat = CirclesMetrics.cornerPanel,
                padding: CGFloat = CirclesMetrics.spacingL,
                @ViewBuilder content: () -> Content) {
        self.cornerRadius = cornerRadius
        self.padding = padding
        self.content = content()
    }

    public var body: some View {
        content
            .padding(padding)
            .circlesGlass(in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }
}

/// Groups neighboring glass controls so they blend and render as one piece of glass.
/// Before iOS 26 it is just its content.
public struct GlassGroup<Content: View>: View {
    private let spacing: CGFloat
    private let content: Content

    /// Creates a group. Glass shapes closer than `spacing` blend together.
    public init(spacing: CGFloat = CirclesMetrics.spacingS, @ViewBuilder content: () -> Content) {
        self.spacing = spacing
        self.content = content()
    }

    public var body: some View {
        if #available(iOS 26, macOS 26, *) {
            GlassEffectContainer(spacing: spacing) { content }
        } else {
            content
        }
    }
}

/// The pointer response of the kit's controls: the system highlight on iPad, a slight lift on the Mac.
private struct HoverLift: ViewModifier {
    @State private var isHovering = false

    func body(content: Content) -> some View {
        #if os(iOS) && !targetEnvironment(macCatalyst)
        content.hoverEffect(.highlight)
        #else
        content
            .scaleEffect(isHovering ? 1.05 : 1)
            .animation(.easeOut(duration: 0.12), value: isHovering)
            .onHover { isHovering = $0 }
        #endif
    }
}

/// A round glass button showing one symbol.
public struct CirclesIconButton: View {
    private let systemImage: String
    private let label: String
    private let isActive: Bool
    private let action: () -> Void

    /// Creates an icon button. `label` is what VoiceOver reads and the Mac shows as a tooltip.
    /// `isActive` marks a mode that is on: tinted glass, a filled symbol and the selected trait.
    public init(systemImage: String, label: String, isActive: Bool = false, action: @escaping () -> Void) {
        self.systemImage = systemImage
        self.label = label
        self.isActive = isActive
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .symbolVariant(isActive ? .fill : .none)
                .font(.body.weight(.semibold))
                .foregroundStyle(isActive ? Color.white : Color.primary)
                .frame(minWidth: CirclesMetrics.minTapTarget, minHeight: CirclesMetrics.minTapTarget)
                .circlesGlass(in: Circle(), tint: isActive ? .accentColor : nil, interactive: true)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .modifier(HoverLift())
        .accessibilityLabel(label)
        .accessibilityAddTraits(isActive ? .isSelected : [])
        .help(label)
    }
}

/// The kit's button look: a glass pill whose label wraps instead of truncating.
public struct CirclesPillButtonStyle: ButtonStyle {
    private let prominent: Bool
    private let fullWidth: Bool

    /// `prominent` tints the pill for the main action. `fullWidth` stretches it across its container.
    public init(prominent: Bool = true, fullWidth: Bool = false) {
        self.prominent = prominent
        self.fullWidth = fullWidth
    }

    public func makeBody(configuration: Configuration) -> some View {
        PillBody(configuration: configuration, prominent: prominent, fullWidth: fullWidth)
    }

    /// A view, so it can read whether the button is enabled.
    private struct PillBody: View {
        let configuration: Configuration
        let prominent: Bool
        let fullWidth: Bool
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: CirclesMetrics.cornerPill, style: .continuous)
            configuration.label
                .font(.headline)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .foregroundStyle(prominent ? Color.white : Color.primary)
                .padding(.horizontal, 20)
                .padding(.vertical, 10)
                .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: CirclesMetrics.minTapTarget)
                .circlesGlass(in: shape, tint: prominent ? .accentColor : nil, interactive: true)
                .contentShape(shape)
                .opacity(isEnabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
                .modifier(HoverLift())
        }
    }
}

public extension ButtonStyle where Self == CirclesPillButtonStyle {
    /// The main action of a screen.
    static var circlesPrimary: CirclesPillButtonStyle { CirclesPillButtonStyle(prominent: true) }
    /// Any other action.
    static var circlesSecondary: CirclesPillButtonStyle { CirclesPillButtonStyle(prominent: false) }
}

/// A pill button with a title and an optional symbol.
public struct CirclesPillButton: View {
    private let title: String
    private let systemImage: String?
    private let style: CirclesPillButtonStyle
    private let action: () -> Void

    /// Creates a pill button. See `CirclesPillButtonStyle` for `prominent` and `fullWidth`.
    public init(_ title: String, systemImage: String? = nil, prominent: Bool = true, fullWidth: Bool = false,
                action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.style = CirclesPillButtonStyle(prominent: prominent, fullWidth: fullWidth)
        self.action = action
    }

    public var body: some View {
        Button(action: action) {
            HStack(spacing: CirclesMetrics.spacingS) {
                if let systemImage {
                    Image(systemName: systemImage).accessibilityHidden(true)
                }
                Text(title)
            }
        }
        .buttonStyle(style)
    }
}

/// A selectable capsule. Selection shows as a checkmark and an outline as well as the tint.
public struct Chip: View {
    private let title: String
    private let systemImage: String?
    private let isSelected: Bool
    private let action: () -> Void

    /// Creates a chip that runs `action` when tapped.
    public init(_ title: String, systemImage: String? = nil, isSelected: Bool, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.isSelected = isSelected
        self.action = action
    }

    public var body: some View {
        let shape = RoundedRectangle(cornerRadius: CirclesMetrics.cornerPill, style: .continuous)
        Button(action: action) {
            HStack(spacing: 6) {
                if isSelected {
                    Image(systemName: "checkmark").font(.footnote.weight(.bold))
                }
                if let systemImage {
                    Image(systemName: systemImage)
                }
                Text(title)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(Color.primary)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .frame(minWidth: CirclesMetrics.minTapTarget, minHeight: CirclesMetrics.minTapTarget)
            .background(isSelected ? AnyShapeStyle(Color.accentColor.opacity(0.22)) : AnyShapeStyle(.fill.tertiary),
                        in: shape)
            .overlay {
                if isSelected {
                    shape.strokeBorder(Color.accentColor, lineWidth: 1.5)
                }
            }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .modifier(HoverLift())
        .accessibilityLabel(title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The title above a group of controls.
public struct SectionHeader: View {
    private let title: String
    private let systemImage: String?

    /// Creates a header with an optional symbol before the title.
    public init(_ title: String, systemImage: String? = nil) {
        self.title = title
        self.systemImage = systemImage
    }

    public var body: some View {
        HStack(spacing: CirclesMetrics.spacingS) {
            if let systemImage {
                Image(systemName: systemImage)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
            }
            Text(title).fixedSize(horizontal: false, vertical: true)
        }
        .font(.headline)
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityAddTraits(.isHeader)
    }
}

/// A ring that fills as `value` goes from 0 to 1, with a short label in the middle.
public struct ProgressRing: View {
    private let value: Double
    private let label: String
    private let diameter: CGFloat
    @ScaledMetric(relativeTo: .body) private var textScale: CGFloat = 1

    /// Creates a ring. `label` is shown in the middle and read by VoiceOver before the percentage,
    /// so keep it short, like "42%" or "Revealed". The ring grows with the text size setting.
    public init(value: Double, label: String, diameter: CGFloat = 56) {
        self.value = value.isFinite ? min(max(value, 0), 1) : 0
        self.label = label
        self.diameter = diameter
    }

    public var body: some View {
        let size = diameter * textScale
        let lineWidth = size * 0.11
        ZStack {
            Circle().stroke(.fill.tertiary, lineWidth: lineWidth)
            Circle()
                .trim(from: 0, to: value)
                .stroke(.tint, style: StrokeStyle(lineWidth: lineWidth, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text(label)
                .font(.system(size: size * 0.24, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .padding(lineWidth * 1.6)
        }
        .padding(lineWidth / 2)
        .frame(width: size, height: size)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(Text(value, format: .percent.precision(.fractionLength(0))))
    }
}
