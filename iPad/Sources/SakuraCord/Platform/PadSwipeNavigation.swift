import AppKitShim
import SakuraCordModels
import SwiftUI
import UIKit

/// Swipes between the columns a narrow window shows one at a time: right goes back, to the
/// conversation and then the sidebar; left goes forward, to the conversation and, from the
/// screen's edge, to the member list. Elsewhere a left swipe replies (PadTimelineSwipe).
struct PadSwipeNavigation: UIViewRepresentable {
    let model: AppModel
    /// Off where the columns fit side by side.
    let isEnabled: Bool
    let isSidebarOpen: Bool
    let setSidebarOpen: (Bool) -> Void

    static let edgeWidth: CGFloat = 28

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> PadWindowGestureAnchor {
        PadWindowGestureAnchor(recognizer: context.coordinator.pan)
    }

    func updateUIView(_ view: PadWindowGestureAnchor, context: Context) {
        context.coordinator.parent = self
        context.coordinator.anchor = view
    }

    static func dismantleUIView(_ view: PadWindowGestureAnchor, coordinator _: Coordinator) { view.detach() }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        private static let distance: CGFloat = 48

        var parent: PadSwipeNavigation
        weak var anchor: UIView?
        private(set) lazy var pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        private weak var touchedView: UIView?
        private var start = CGPoint.zero
        private var action: (() -> Void)?

        init(_ parent: PadSwipeNavigation) {
            self.parent = parent
            super.init()
            pan.delegate = self
            pan.maximumNumberOfTouches = 1
            pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        }

        private func action(goingRight: Bool) -> (() -> Void)? {
            let parent = parent, model = parent.model
            if parent.isSidebarOpen {
                return goingRight ? nil : { parent.setSidebarOpen(false) }
            }
            let presentation = model.workspacePresentation
            if goingRight {
                switch presentation.supplementaryPane {
                case .memberInspector: return { model.toggleMemberInspector() }
                case .messageSearch: return { model.dismissMessageSearch() }
                case .sideConversation: return { model.closeSideConversation() }
                case nil: break
                }
                if presentation.primary == .fullWidthThread { return { model.closeSideConversation() } }
                return { parent.setSidebarOpen(true) }
            }
            guard start.x > (pan.view?.bounds.width ?? 0) - PadSwipeNavigation.edgeWidth,
                  presentation.supplementaryPane == nil
            else { return nil }
            switch presentation.primary {
            case .channel(.chat), .channel(.forum), .fullWidthThread: return { model.toggleMemberInspector() }
            default: return nil
            }
        }

        func gestureRecognizer(_: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            touchedView = touch.view
            start = touch.location(in: nil)
            // Dialogs, panels and the media viewer lie outside the view the columns are in.
            guard parent.isEnabled, let anchor, let columns = anchor.padEnclosingSplitView, let view = touch.view
            else { return false }
            return view.isDescendant(of: columns)
        }

        func gestureRecognizerShouldBegin(_: UIGestureRecognizer) -> Bool {
            let velocity = pan.velocity(in: nil)
            guard abs(velocity.x) > abs(velocity.y) * 1.4, touchedView?.padKeepsSwipe(goingRight: velocity.x > 0, from: start) != true
            else { return false }
            action = action(goingRight: velocity.x > 0)
            return action != nil
        }

        /// A vertical drag fails this at once; only a sideways one holds a scroll view back.
        func gestureRecognizer(_: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer
        }

        @objc private func panned(_ pan: UIPanGestureRecognizer) {
            switch pan.state {
            case .changed:
                if abs(pan.translation(in: nil).x) > Self.distance { perform() }
            case .ended:
                if abs(pan.velocity(in: nil).x) > 300 { perform() }
                action = nil
            case .cancelled, .failed:
                action = nil
            default:
                break
            }
        }

        private func perform() {
            guard let action else { return }
            self.action = nil
            anchor?.window?.endEditing(true)
            action()
        }
    }
}

/// Swipes in the media viewer: sideways for the next or previous item, down to close.
/// While an image is zoomed, a drag moves it instead (PadMediaZoomGestures).
struct PadMediaSwipe: ViewModifier {
    let interaction: MediaViewerInteractionModel
    let isImage: Bool
    let move: (Int) -> Void
    let finishDismissal: (CGFloat) -> Bool
    @State private var offset = CGSize.zero

    func body(content: Content) -> some View {
        content
            .offset(offset)
            .background {
                PadMediaSwipeGesture(
                    canBegin: { MediaViewerInteractionModel.isAtMinimumScale(interaction.scale) },
                    // Players and documents have controls of their own along the bottom.
                    usableHeight: isImage ? 1 : 0.6,
                    changed: { translation, isVertical in
                        if isVertical {
                            offset = CGSize(width: 0, height: max(0, translation.y))
                            _ = interaction.updatePinchDismissal(magnification: Self.magnification(translation.y))
                        } else {
                            offset = CGSize(width: interaction.itemCount > 1 ? translation.x : translation.x / 4, height: 0)
                        }
                    },
                    ended: ended
                )
            }
    }

    /// The pinch that would close the viewer as far as a drag this long.
    private static func magnification(_ distance: CGFloat) -> CGFloat { 1 - max(0, distance) / 400 }

    private func ended(_ translation: CGPoint, _ velocity: CGPoint, _ isVertical: Bool, _ width: CGFloat) {
        if isVertical {
            let isFlick = velocity.y > 800 && translation.y > 24
            let magnification = isFlick ? 0.6 : Self.magnification(translation.y)
            _ = interaction.updatePinchDismissal(magnification: magnification)
            _ = finishDismissal(magnification)
            withAnimation(.snappy(duration: MediaViewerTransitionTiming.interactiveDismissalDuration)) { offset = .zero }
            return
        }
        let commits = abs(translation.x) > width * 0.3 || (abs(velocity.x) > 500 && velocity.x * translation.x > 0)
        guard commits, interaction.itemCount > 1 else {
            withAnimation(.snappy(duration: 0.25)) { offset = .zero }
            return
        }
        let direction: CGFloat = translation.x < 0 ? -1 : 1
        withAnimation(.easeOut(duration: 0.14)) {
            offset = CGSize(width: direction * width, height: 0)
        } completion: {
            move(direction < 0 ? 1 : -1)
            offset = CGSize(width: -direction * width, height: 0)
            Task {
                withAnimation(.snappy(duration: 0.24)) { offset = .zero }
            }
        }
    }
}

private struct PadMediaSwipeGesture: UIViewRepresentable {
    let canBegin: () -> Bool
    let usableHeight: CGFloat
    let changed: (_ translation: CGPoint, _ isVertical: Bool) -> Void
    let ended: (_ translation: CGPoint, _ velocity: CGPoint, _ isVertical: Bool, _ width: CGFloat) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIView(context: Context) -> PadWindowGestureAnchor {
        PadWindowGestureAnchor(recognizer: context.coordinator.pan)
    }

    func updateUIView(_ view: PadWindowGestureAnchor, context: Context) {
        context.coordinator.parent = self
        context.coordinator.anchor = view
    }

    static func dismantleUIView(_ view: PadWindowGestureAnchor, coordinator _: Coordinator) { view.detach() }

    @MainActor
    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var parent: PadMediaSwipeGesture
        weak var anchor: UIView?
        private(set) lazy var pan = UIPanGestureRecognizer(target: self, action: #selector(panned(_:)))
        private weak var touchedView: UIView?
        private var isVertical = false

        init(_ parent: PadMediaSwipeGesture) {
            self.parent = parent
            super.init()
            pan.delegate = self
            pan.maximumNumberOfTouches = 1
            pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.direct.rawValue)]
        }

        func gestureRecognizer(_: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            touchedView = touch.view
            guard let window = anchor?.window, let viewer = anchor?.padRootInWindow, let view = touch.view,
                  view.isDescendant(of: viewer)
            else { return false }
            return touch.location(in: window).y < window.bounds.height * parent.usableHeight
        }

        func gestureRecognizerShouldBegin(_: UIGestureRecognizer) -> Bool {
            guard parent.canBegin() else { return false }
            let velocity = pan.velocity(in: nil)
            isVertical = abs(velocity.y) > abs(velocity.x)
            if isVertical { return velocity.y > 0 && touchedView?.padScrollsUp != true }
            return touchedView?.padKeepsSwipe(goingRight: velocity.x > 0, from: .zero) != true
        }

        func gestureRecognizer(_: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            other is UIPanGestureRecognizer && other.view is UIScrollView
        }

        @objc private func panned(_ pan: UIPanGestureRecognizer) {
            let translation = pan.translation(in: nil)
            let width = pan.view?.bounds.width ?? 0
            switch pan.state {
            case .began, .changed: parent.changed(translation, isVertical)
            case .ended: parent.ended(translation, pan.velocity(in: nil), isVertical, width)
            case .cancelled, .failed: parent.ended(.zero, .zero, isVertical, width)
            default: break
            }
        }
    }
}

/// Puts a recognizer on its window, where it also sees touches on the UIKit views SwiftUI hosts.
final class PadWindowGestureAnchor: UIView {
    private let recognizer: UIGestureRecognizer

    init(recognizer: UIGestureRecognizer) {
        self.recognizer = recognizer
        super.init(frame: .zero)
        isUserInteractionEnabled = false
    }

    @available(*, unavailable)
    required init?(coder _: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        guard recognizer.view !== window else { return }
        detach()
        window?.addGestureRecognizer(recognizer)
    }

    func detach() { recognizer.view?.removeGestureRecognizer(recognizer) }
}

private extension UIView {
    var padRootInWindow: UIView {
        var view = self
        while let parent = view.superview, !(parent is UIWindow) { view = parent }
        return view
    }

    /// The split view in the same window; the anchor sits behind it rather than in it.
    var padEnclosingSplitView: UIView? {
        func splitView(in controller: UIViewController) -> UIView? {
            if let split = controller as? UISplitViewController { return split.view }
            return controller.children.lazy.compactMap(splitView).first
        }
        return window?.rootViewController.flatMap(splitView)
    }

    /// Whether something at this view uses a sideways drag itself.
    func padKeepsSwipe(goingRight: Bool, from start: CGPoint) -> Bool {
        sequence(first: self, next: \.superview).contains { view in
            if view is UISlider || view is AVPlayerView { return true }
            if let canvas = view as? NativeTimelineCanvasView { return canvas.padScrubsAudio(at: canvas.convert(start, from: nil)) }
            if let text = view as? UITextView { return text.isFirstResponder }
            guard let scroll = view as? UIScrollView, scroll.isScrollEnabled else { return false }
            let inset = scroll.adjustedContentInset
            return goingRight
                ? scroll.contentOffset.x > 1 - inset.left
                : scroll.contentOffset.x + scroll.bounds.width < scroll.contentSize.width + inset.right - 1
        }
    }

    /// Whether a downward drag here has content to scroll back to.
    var padScrollsUp: Bool {
        sequence(first: self, next: \.superview).contains { view in
            guard let scroll = view as? UIScrollView, scroll.isScrollEnabled else { return view is UISlider }
            return scroll.contentOffset.y > 1 - scroll.adjustedContentInset.top
        }
    }
}
