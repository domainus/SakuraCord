import SwiftUI
import UIKit

/// Signs in through the Discord app on the same device, which can't scan its own screen.
/// iOS lets only Discord's app and web browsers use a discord.com passkey, so this is also
/// the way to sign in with one: the link in the QR code opens the Discord app to approve it.
struct PadDiscordAppSignIn: View {
    let url: URL
    @State private var isDiscordMissing = false

    var body: some View {
        VStack(spacing: InterfaceScale.metric(8)) {
            Button {
                PadSignInBackgroundTime.shared.begin()
                UIApplication.shared.open(url, options: [.universalLinksOnly: true]) { opened in
                    isDiscordMissing = !opened
                    if !opened { PadSignInBackgroundTime.shared.end() }
                }
            } label: {
                Label("Continue in Discord App", systemImage: "person.badge.key.fill")
                    .font(.interface(.callout).weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                    .frame(maxWidth: .infinity, minHeight: InterfaceScale.metric(28))
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)

            Text(isDiscordMissing
                ? "The Discord app isn’t installed on this device. Install it, or scan the code with another device."
                : "Works with passkeys. Approve the sign-in there, then come back.")
                .font(.interface(.caption))
                .foregroundStyle(isDiscordMissing ? AnyShapeStyle(.red) : AnyShapeStyle(.secondary))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// Keeps the sign-in connection open while the Discord app is in front, for as long as iOS
/// allows, about half a minute. After that a new code replaces the lost one.
@MainActor
final class PadSignInBackgroundTime {
    static let shared = PadSignInBackgroundTime()
    private var task = UIBackgroundTaskIdentifier.invalid

    func begin() {
        end()
        task = UIApplication.shared.beginBackgroundTask(withName: "Discord sign-in") {
            MainActor.assumeIsolated { PadSignInBackgroundTime.shared.end() }
        }
    }

    func end() {
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }
}
