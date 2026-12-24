import SwiftUI

/// The profile beside its widgets, or above them where there is no room for both.
struct ProfileExpandedColumns: Layout {
    let profileWidth: CGFloat

    private func isStacked(_ width: CGFloat) -> Bool { width < profileWidth + InterfaceScale.metric(260) }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width.flatMap { $0.isFinite ? $0 : nil } ?? 820
        if let height = proposal.height, height.isFinite { return CGSize(width: width, height: height) }
        let heights = naturalHeights(width: width, subviews: subviews)
        return CGSize(width: width, height: isStacked(width)
            ? heights.reduce(0, +)
            : min(InterfaceScale.metric(720), heights.max() ?? 0))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        guard subviews.count == 2 else { return }
        guard isStacked(bounds.width) else {
            subviews[0].place(at: bounds.origin, proposal: .init(width: profileWidth, height: bounds.height))
            subviews[1].place(at: CGPoint(x: bounds.minX + profileWidth, y: bounds.minY),
                              proposal: .init(width: bounds.width - profileWidth, height: bounds.height))
            return
        }
        // With a fixed height each part scrolls; otherwise the page around them does.
        let hasFixedHeight = proposal.height?.isFinite == true
        let profileHeight = hasFixedHeight
            ? (bounds.height * 0.6).rounded()
            : naturalHeights(width: bounds.width, subviews: subviews)[0]
        subviews[0].place(at: CGPoint(x: bounds.midX, y: bounds.minY), anchor: .top,
                          proposal: .init(width: profileWidth, height: hasFixedHeight ? profileHeight : nil))
        subviews[1].place(at: CGPoint(x: bounds.minX, y: bounds.minY + profileHeight),
                          proposal: .init(width: bounds.width, height: bounds.height - profileHeight))
    }

    private func naturalHeights(width: CGFloat, subviews: Subviews) -> [CGFloat] {
        let widgetsWidth = isStacked(width) ? width : width - profileWidth
        return subviews.enumerated().map { index, view in
            view.sizeThatFits(.init(width: index == 0 ? profileWidth : widgetsWidth, height: nil)).height
        }
    }
}
