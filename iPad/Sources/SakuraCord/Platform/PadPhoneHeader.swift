import SakuraCordModels
import SwiftUI

/// Opens the sidebar from a phone's header, with the app's badge on it.
struct PadHomeTile: View {
    let model: AppModel

    var body: some View {
        let count = model.dockBadgeCount ?? 0
        Image("discord", bundle: .module)
            .font(.system(size: 21))
            .foregroundStyle(.white)
            .frame(width: 42, height: 42)
            .background(Color(white: 0.31).gradient, in: .rect(cornerRadius: 11, style: .continuous))
            // Cut out of the tile, so the outline is whatever lies behind it.
            .overlay(alignment: .bottomTrailing) {
                if count > 0 { badge(count).padding(2.5).background(.black, in: .capsule).offset(x: 6, y: 5).blendMode(.destinationOut) }
            }
            .compositingGroup()
            .overlay(alignment: .bottomTrailing) {
                if count > 0 { badge(count).offset(x: 3.5, y: 2.5) }
            }
            .contentShape(.rect)
            .accessibilityElement()
            .accessibilityLabel("Toggle Sidebar")
            .accessibilityValue(count > 0 ? "\(count) unread" : "")
    }

    private func badge(_ count: Int) -> some View {
        Text(count > 99 ? "99+" : "\(count)")
            .font(.system(size: 12, weight: .bold))
            .monospacedDigit()
            .foregroundStyle(.white)
            .padding(.horizontal, 5)
            .frame(minWidth: 18, minHeight: 18)
            .background(Color(red: 0.85, green: 0.25, blue: 0.27), in: .capsule)
            .fixedSize()
    }
}
