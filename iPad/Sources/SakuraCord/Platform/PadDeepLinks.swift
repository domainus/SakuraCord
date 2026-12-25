import AppIntents
import AppKitShim
import SakuraCordModels
import SwiftUI
import UIKit

/// Where a notification, widget, shortcut or share asks to go. It waits until a window is
/// on screen, signed in and unlocked, since all of them can start the app.
@Observable
final class PadDeepLinks {
    enum Destination: Equatable {
        case conversation(NotificationDeepLink)
        case mentions
        case share(fromClipboard: Bool)
    }

    static let shared = PadDeepLinks()
    private(set) var pending: Destination?

    func open(_ destination: Destination) { pending = destination }

    func open(_ url: URL) {
        guard url.scheme == PadLinkURL.scheme, let parts = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return }
        let query = Dictionary((parts.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { first, _ in first })
        switch parts.host {
        case "mentions": open(.mentions)
        case "share": open(.share(fromClipboard: query["from"] == "clipboard"))
        case "conversation": NotificationDeepLink(userInfo: query).map { open(.conversation($0)) }
        default: break
        }
    }

    static func url(for link: NotificationDeepLink) -> URL {
        var parts = URLComponents()
        parts.scheme = PadLinkURL.scheme
        parts.host = "conversation"
        parts.queryItems = link.userInfo.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
        return parts.url!
    }

    fileprivate func follow(in model: AppModel) {
        guard let destination = pending else { return }
        pending = nil
        switch destination {
        case let .conversation(link):
            Self.closeSheets()
            Task { await model.navigate(from: link) }
        case .mentions:
            Self.closeSheets()
            Self.openMentions(in: model)
        case let .share(fromClipboard): PadShareSheet.present(model: model, fromClipboard: fromClipboard)
        }
    }

    /// Settings and other sheets would cover what was asked for.
    private static func closeSheets() {
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes where scene.activationState == .foregroundActive {
            guard let root = scene.keyWindow?.rootViewController, root.presentedViewController != nil else { continue }
            root.dismiss(animated: true)
        }
    }

    /// The Inbox opens beside a conversation, so one is opened first when none is.
    private static func openMentions(in model: AppModel) {
        if !model.isInboxAvailable, let recent = model.snapshot?.channels.filter({ $0.kind.isDirectMessage })
            .max(by: { ($0.lastMessageID?.rawValue ?? 0) < ($1.lastMessageID?.rawValue ?? 0) }) {
            model.navigate(to: recent.id)
        }
        Task {
            for _ in 0 ..< 20 where !model.isInboxAvailable { try? await Task.sleep(for: .milliseconds(100)) }
            model.presentInbox()
        }
    }
}

struct PadLinkFollower: ViewModifier {
    let model: AppModel
    @Environment(\.scenePhase) private var scenePhase

    private var isReady: Bool {
        PadDeepLinks.shared.pending != nil && scenePhase == .active && model.sessionState == .workspace
            && !PadAppLock.shared.isLocked
    }

    func body(content: Content) -> some View {
        content
            .onOpenURL { PadDeepLinks.shared.open($0) }
            .onChange(of: isReady, initial: true) { _, isReady in
                if isReady { PadDeepLinks.shared.follow(in: model) }
            }
            .onChange(of: scenePhase, initial: true) { _, phase in
                // The share extension can't always open the app, so what it left is looked for.
                if phase == .active, PadDeepLinks.shared.pending == nil, PadSharedItem.takeNewest() != nil {
                    PadDeepLinks.shared.open(.share(fromClipboard: false))
                }
            }
    }
}
