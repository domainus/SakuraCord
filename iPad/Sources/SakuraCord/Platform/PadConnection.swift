import Network
import SakuraCordModels
import SwiftUI
import UIKit

/// Reconnects as soon as the network comes back or changes, and says so while the
/// connection is down: a phone hides the account control that shows it on a Mac.
struct PadConnection: ViewModifier {
    let model: AppModel
    @State private var isOffline = false
    @State private var isShown = false

    private var isLost: Bool { model.sessionState == .workspace && model.connectionState != .ready }

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if isShown {
                    Label(
                        isOffline ? "No internet connection" : "Reconnecting…",
                        systemImage: isOffline ? "wifi.slash" : "arrow.triangle.2.circlepath"
                    )
                    .font(.interface(.footnote).weight(.medium))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .glassEffect(.regular, in: .capsule)
                    .padding(.top, 60)
                    .allowsHitTesting(false)
                    .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.snappy, value: isShown)
            .task(id: isLost) {
                // Most losses last a moment and need no mention.
                if isLost { try? await Task.sleep(for: .seconds(2)) }
                if !Task.isCancelled { isShown = isLost }
            }
            .task {
                var previous: String?
                for await path in NWPathMonitor() {
                    isOffline = path.status != .satisfied
                    let network = isOffline ? "" : path.availableInterfaces.first?.name ?? ""
                    if let previous, previous != network, !isOffline {
                        await model.accountSession().provider.checkConnection(networkChanged: true)
                    }
                    previous = network
                }
            }
    }
}

/// Keeps the app running after it leaves the screen for as long as iOS allows, about half a
/// minute: messages and uploads finish sending, a sign-in in the Discord app can complete,
/// and coming back soon finds the connection still open.
@MainActor
enum PadBackgroundTime {
    private static var task = UIBackgroundTaskIdentifier.invalid
    private static var ending: Task<Void, Never>?

    /// Stops by itself a little before the time is up, with `finish` as its last act: iOS
    /// closes an app that is still busy at the limit.
    static func begin(finish: @escaping @MainActor () -> Void) {
        end()
        task = UIApplication.shared.beginBackgroundTask(withName: "Keep connection") {
            MainActor.assumeIsolated { end() }
        }
        ending = Task {
            try? await Task.sleep(for: .seconds(24))
            guard !Task.isCancelled else { return }
            finish()
            end()
        }
    }

    static func end() {
        ending?.cancel()
        ending = nil
        guard task != .invalid else { return }
        UIApplication.shared.endBackgroundTask(task)
        task = .invalid
    }
}
