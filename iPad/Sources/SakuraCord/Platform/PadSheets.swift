import AppKitShim
import SakuraCordModels
import SwiftUI
import UIKit

/// Shows a sheet from code with no view of its own to present from, such as a menu's action.
@MainActor
enum PadSheets {
    static func present(detents: [UISheetPresentationController.Detent] = [.large()], @ViewBuilder _ content: () -> some View) {
        guard var top = NSApplication.shared.keyWindow?.rootViewController else { return }
        while let presented = top.presentedViewController, !presented.isBeingDismissed { top = presented }
        let host = UIHostingController(rootView: NavigationStack { content() }.tint(NSColor.ak_accentColor.map(Color.init(uiColor:))))
        host.sheetPresentationController?.detents = detents
        host.sheetPresentationController?.prefersGrabberVisible = true
        top.present(host, animated: true)
    }
}

/// The text of a message in a view that selects like any other text: copying a whole
/// message is often too much on a touch screen.
struct PadSelectTextSheet: View {
    let text: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SelectableText(text: text)
            .navigationTitle("Select Text")
            .toolbarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } }
            }
    }

    private struct SelectableText: UIViewRepresentable {
        let text: String

        func makeUIView(context _: Context) -> UITextView {
            let view = UITextView()
            view.isEditable = false
            view.font = .preferredFont(forTextStyle: .body)
            view.adjustsFontForContentSizeCategory = true
            view.backgroundColor = .clear
            view.textContainerInset = UIEdgeInsets(top: 12, left: 16, bottom: 24, right: 16)
            view.text = text
            return view
        }

        func updateUIView(_: UITextView, context _: Context) {}
    }
}

extension Message {
    /// The content with words in place of Discord's codes for people, emoji and times.
    var padReadableText: String {
        var text = content
        for user in mentionedUsers {
            text = text.replacing("<@\(user.id)>", with: "@\(user.displayName)").replacing("<@!\(user.id)>", with: "@\(user.displayName)")
        }
        return text.replacing(/<a?(:\w+:)\d+>/) { $0.output.1 }
            .replacing(/<@&\d+>/, with: "@role")
            .replacing(/<#\d+>/, with: "#channel")
            .replacing(/<t:(-?\d+)(?::\w)?>/) { match in
                Date(timeIntervalSince1970: Double(match.output.1) ?? 0).formatted(date: .abbreviated, time: .shortened)
            }
    }
}
