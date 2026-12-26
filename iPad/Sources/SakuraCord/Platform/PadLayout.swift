import AppKitShim
import Observation
import SakuraCordModels
import SwiftUI

/// What a window too small for the macOS layout gives up. macOS holds its windows
/// to a minimum size; an iPadOS window can be as narrow as a phone.
@Observable
final class PadLayout {
    private static let layouts = NSMapTable<AppModel, PadLayout>.weakToStrongObjects()

    /// Windows differ in width, and each window has its own model.
    static func forModel(_ model: AppModel) -> PadLayout {
        if let layout = layouts.object(forKey: model) { return layout }
        let layout = PadLayout()
        layouts.setObject(layout, forKey: model)
        return layout
    }

    /// Whether the search field waits as a button until it is used.
    var collapsesSearch = false
    /// Advances with every row chosen in the sidebar.
    var destinationsChosen = 0
    /// The field's width while in use in a collapsing window.
    var expandedSearchWidth = ChatChromeMetrics.toolbarSearchMaximumFieldWidth

    @ObservationIgnored private var wasNarrow: Bool?
    @ObservationIgnored private var closedMemberList = false

    /// The width of the window in use, for popovers that have to fit in it.
    static var windowWidth: CGFloat { NSApplication.shared.keyWindow?.bounds.width ?? UIScreen.main.bounds.width }

    /// The macOS app's panels have fixed sizes, some wider than a phone. sync_sources.py
    /// passes every such size through here.
    /// Sizes prepared off the main thread belong to rows, which fit their column anyway.
    nonisolated static func fitWidth(_ width: CGFloat, margin: CGFloat = 16) -> CGFloat {
        guard Thread.isMainThread else { return width }
        return MainActor.assumeIsolated { min(width, max(200, windowWidth - margin)) }
    }

    /// The margin leaves room for the toolbar a panel hangs from.
    nonisolated static func fitHeight(_ height: CGFloat, margin: CGFloat = 80) -> CGFloat {
        guard Thread.isMainThread else { return height }
        return MainActor.assumeIsolated {
            guard let window = NSApplication.shared.keyWindow else { return height }
            let insets = window.safeAreaInsets
            return min(height, max(200, window.bounds.height - insets.top - insets.bottom - margin))
        }
    }

    static let navigationBarHeight: CGFloat = 54
    /// Observed, so views change style when an iPadOS window is resized across it.
    static var isPhoneSized: Bool {
        _ = phoneSize.isReported
        return windowWidth < 600
    }

    @Observable final class PhoneSize { var isReported = false }
    private static let phoneSize = PhoneSize()

    static func windowWidthChanged(_ width: CGFloat) {
        if phoneSize.isReported != (width < 600) { phoneSize.isReported.toggle() }
    }

    static var homeIndicatorHeight: CGFloat { NSApplication.shared.keyWindow?.safeAreaInsets.bottom ?? 0 }
    /// The room iPadOS's own window buttons take from the front of the toolbar.
    static var windowControlsWidth: CGFloat {
        guard UIDevice.current.userInterfaceIdiom == .pad, let window = NSApplication.shared.keyWindow else { return 0 }
        return max(0, window.edgeInsets(for: .safeArea(cornerAdaptation: .horizontal)).left - window.safeAreaInsets.left)
    }

    static var windowTopInset: CGFloat { NSApplication.shared.keyWindow?.safeAreaInsets.top ?? 0 }

    /// A window where the sidebar and the conversation take turns.
    static func windowIsNarrow(_ width: CGFloat) -> Bool {
        width < ChatChromeMetrics.serverRailWidth + InterfaceScale.metric(590)
    }

    /// A workspace with too little room for the member list beside its conversation.
    static func isNarrow(_ width: CGFloat) -> Bool {
        width < ChatChromeMetrics.memberListWidth + InterfaceScale.metric(360)
    }

    /// Behind a column covering the conversation, in the theme's own surface.
    static func coverColor(isDark: Bool) -> UIColor {
        let base = UIColor.secondarySystemBackground
            .resolvedColor(with: UITraitCollection(userInterfaceStyle: isDark ? .dark : .light))
        return SakuraCordThemeStore.shared.committedTheme.discordTinted(base, isDark: isDark)
    }

    /// Closes the member list as the window becomes too narrow and brings it back as
    /// the window widens. Opening it while narrow stays the reader's choice.
    func detailWidthChanged(_ width: CGFloat, model: AppModel) {
        guard width > 0 else { return }
        let collapses = width < ChatChromeMetrics.memberListWidth + InterfaceScale.metric(340)
        if collapsesSearch != collapses { collapsesSearch = collapses }
        let expanded = min(ChatChromeMetrics.toolbarSearchMaximumFieldWidth, max(160, width - (Self.isPhoneSized ? 96 : 212)))
        if expandedSearchWidth != expanded { expandedSearchWidth = expanded }

        let narrow = Self.isNarrow(width)
        guard narrow != wasNarrow else { return }
        wasNarrow = narrow
        let pane = model.workspacePresentation.supplementaryPane
        if narrow {
            if pane == .memberInspector {
                closedMemberList = true
                model.toggleMemberInspector()
            }
        } else {
            if closedMemberList, pane == nil { model.toggleMemberInspector() }
            closedMemberList = false
        }
    }
}

/// In a narrow window, choosing a destination in the sidebar or opening a conversation
/// closes the sidebar; changing servers leaves it open to choose a channel.
struct PadConversationFollower: ViewModifier {
    let model: AppModel
    let opened: () -> Void
    @State private var guildID: GuildID?

    func body(content: Content) -> some View {
        content
            .onAppear { guildID = model.selectedGuildID }
            .onChange(of: PadLayout.forModel(model).destinationsChosen) { opened() }
            .onChange(of: model.selectedChannelID) { _, channelID in
                let sameGuild = guildID == model.selectedGuildID
                guildID = model.selectedGuildID
                if sameGuild, channelID != nil { opened() }
                // On a phone the member list covers the conversation just opened.
                if PadLayout.isPhoneSized, model.workspacePresentation.supplementaryPane == .memberInspector {
                    model.toggleMemberInspector()
                }
            }
    }
}

/// Reports how far the view behind it can reach beneath the home indicator: not at all over a keyboard.
struct PadHomeIndicatorReader: View {
    @Binding var overlap: CGFloat
    @State private var height: CGFloat = 0
    @State private var extendedHeight: CGFloat = 0

    var body: some View {
        Color.clear
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0; report() }
            .background {
                Color.clear
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { extendedHeight = $0; report() }
                    .ignoresSafeArea(.container, edges: .bottom)
            }
    }

    private func report() {
        guard height > 0, extendedHeight > 0 else { return }
        let value = max(0, extendedHeight - height)
        if abs(value - overlap) > 0.5 { overlap = value }
    }
}

/// `toolbar(removing: .sidebarToggle)` sometimes loses to the split view adding its own
/// button after launch, beside the app's.
struct PadSidebarButtonRemoval: UIViewRepresentable {
    final class Probe: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            var responder: UIResponder? = self
            while let current = responder {
                (current as? UISplitViewController)?.displayModeButtonVisibility = .never
                responder = current.next
            }
        }
    }

    func makeUIView(context _: Context) -> Probe { Probe() }
    func updateUIView(_: Probe, context _: Context) {}
}

/// Runs the server list up beside the sidebar's title, to just below the status bar and,
/// where iPadOS shows them, the window's own buttons.
struct PadFullHeightRail: ViewModifier {
    @State private var topInset = Self.windowTopInset

    private static var windowTopInset: CGFloat {
        NSApplication.shared.keyWindow?.edgeInsets(for: .safeArea(cornerAdaptation: .vertical)).top ?? 0
    }

    func body(content: Content) -> some View {
        content
            .safeAreaPadding(.top, topInset)
            .ignoresSafeArea(.container, edges: .top)
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { _ in topInset = Self.windowTopInset }
    }
}

/// A row of a settings grid. A phone is too narrow for two columns of checkboxes, and a
/// grid gives every view outside a GridRow a row of its own.
struct PadGridRow<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        if PadLayout.isPhoneSized { content } else { GridRow { content } }
    }
}

/// Keeps the detail column at the window's width on narrow screens while
/// UISplitViewController animates the sidebar open or closed (which otherwise
/// briefly proposes 0 or 2x width and makes messages jump/rewrap), while still
/// accepting UISplitViewController's own proposed size so rotation never shifts.
struct PadDetailColumnLayout: Layout {
    let narrowWidth: CGFloat?

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache _: inout ()) -> CGSize {
        let width: CGFloat = if let w = proposal.width, w.isFinite {
            w
        } else {
            narrowWidth ?? subviews.first?.sizeThatFits(proposal).width ?? 0
        }
        let height: CGFloat = if let h = proposal.height, h.isFinite {
            h
        } else {
            subviews.first?.sizeThatFits(ProposedViewSize(width: narrowWidth ?? width, height: nil)).height ?? 0
        }
        return CGSize(width: width, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal _: ProposedViewSize, subviews: Subviews, cache _: inout ()) {
        let width = narrowWidth ?? bounds.width
        let childProposal = ProposedViewSize(width: width, height: bounds.height)
        for subview in subviews {
            subview.place(at: bounds.origin, anchor: .topLeading, proposal: childProposal)
        }
    }
}
