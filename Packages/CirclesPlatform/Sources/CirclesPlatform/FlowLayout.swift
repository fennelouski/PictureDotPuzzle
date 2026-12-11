import SwiftUI

/// Lays views out in lines, like words in a paragraph, and wraps to a new line
/// when one is full. Use it for chips so nothing truncates at large text sizes.
public struct FlowLayout: Layout, Sendable {
    /// The gap between neighbors on a line.
    public var spacing: CGFloat
    /// The gap between lines.
    public var lineSpacing: CGFloat

    /// Creates a flow layout with the kit's standard gaps.
    public init(spacing: CGFloat = CirclesMetrics.spacingS, lineSpacing: CGFloat = CirclesMetrics.spacingS) {
        self.spacing = spacing
        self.lineSpacing = lineSpacing
    }

    public func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let frames = frames(of: subviews, in: proposal.width)
        return CGSize(width: frames.map(\.maxX).max() ?? 0, height: frames.map(\.maxY).max() ?? 0)
    }

    public func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        for (subview, frame) in zip(subviews, frames(of: subviews, in: bounds.width)) {
            subview.place(at: CGPoint(x: bounds.minX + frame.minX, y: bounds.minY + frame.minY),
                          proposal: ProposedViewSize(frame.size))
        }
    }

    /// Each view is offered the whole line, so one that is too wide wraps its own text.
    /// A nil `width` asks for the ideal size: every view at its ideal width on one line.
    private func frames(of subviews: Subviews, in width: CGFloat?) -> [CGRect] {
        let sizes = subviews.map { $0.sizeThatFits(ProposedViewSize(width: width, height: nil)) }
        return Self.frames(for: sizes, in: width ?? .infinity, spacing: spacing, lineSpacing: lineSpacing)
    }

    /// Where views of `sizes` go in a column `width` wide. Views on a line are
    /// centered vertically on it.
    static func frames(for sizes: [CGSize], in width: CGFloat, spacing: CGFloat, lineSpacing: CGFloat) -> [CGRect] {
        var frames: [CGRect] = []
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0, lineStart = 0
        func centerLine() {
            for index in lineStart..<frames.count {
                frames[index].origin.y += (lineHeight - frames[index].height) / 2
            }
        }
        for size in sizes {
            if x > 0, x + size.width > width + 0.001 {
                centerLine()
                x = 0
                y += lineHeight + lineSpacing
                lineHeight = 0
                lineStart = frames.count
            }
            frames.append(CGRect(origin: CGPoint(x: x, y: y), size: size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
        centerLine()
        return frames
    }
}
