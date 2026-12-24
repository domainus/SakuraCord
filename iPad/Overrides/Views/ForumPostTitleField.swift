import SwiftUI

/// A forum post's title. macOS shares a field editor so files paste into it; UIKit's
/// text fields have none, so files are pasted or picked in the body instead.
struct ForumPostTitleField: View {
    @Binding var text: String
    @Binding var isFocused: Bool
    let canReceiveAttachments: () -> Bool
    let receiveAttachments: (ComposerIncomingAttachments) -> Void
    let submit: () -> Void
    @FocusState private var fieldIsFocused: Bool

    var body: some View {
        TextField("Post title", text: $text, axis: .vertical)
            .textFieldStyle(.plain)
            .font(.interfaceSystem(size: 19, weight: .semibold))
            .lineLimit(1 ... 3)
            .submitLabel(.next)
            .focused($fieldIsFocused)
            .accessibilityLabel("Title")
            .onChange(of: text) { _, value in
                // A title stays on one line: Return arrives here as a line break.
                guard value.contains(where: \.isNewline) else { return }
                text = value.split(whereSeparator: \.isNewline).joined(separator: " ")
                submit()
            }
            .onChange(of: isFocused, initial: true) { _, wanted in
                if fieldIsFocused != wanted { fieldIsFocused = wanted }
            }
            .onChange(of: fieldIsFocused) { _, focused in
                if isFocused != focused { isFocused = focused }
            }
    }
}
