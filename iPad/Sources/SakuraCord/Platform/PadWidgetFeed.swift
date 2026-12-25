import SakuraCordModels
import WidgetKit

/// Tells the widget what is unread. It is only seen outside the app, so it is told on the way out.
enum PadWidgetFeed {
    private static var last: PadWidgetContent?

    static func update(from model: AppModel) {
        let content = content(from: model)
        guard content != (last ?? PadWidgetContent.load()) else { return }
        last = content
        do { try content.save() } catch { return }
        WidgetCenter.shared.reloadAllTimelines()
    }

    private static func content(from model: AppModel) -> PadWidgetContent {
        // Still loading: what was last written is closer to the truth than nothing.
        if model.sessionState == .restoring || model.sessionState == .connecting { return last ?? .load() ?? PadWidgetContent() }
        guard model.sessionState == .workspace, let accountID = model.readState.accountID else { return PadWidgetContent() }
        let state = model.readState
        let isPrivate = PadAppLock.isEnabled || model.notificationPreferences.previewStyle == .hidden
        var content = PadWidgetContent(isSignedIn: true, count: state.totalMentions, isPrivate: isPrivate)
        guard !isPrivate else { return content }
        let guilds = Dictionary((model.snapshot?.guilds ?? []).map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
        let names = Dictionary(
            (model.snapshot?.channels ?? []).map { ($0.id, $0.name) } + (model.snapshot?.threads ?? []).map { ($0.id, $0.name) },
            uniquingKeysWith: { first, _ in first }
        )
        content.conversations = state.entries.values
            .filter { state.mentions(channelID: $0.channelID) > 0 }
            .sorted { ($0.latestKnownMessageID?.rawValue ?? 0) > ($1.latestKnownMessageID?.rawValue ?? 0) }
            .compactMap { entry in
                guard let name = names[entry.channelID] else { return nil }
                let link = NotificationDeepLink(accountID: accountID, guildID: entry.guildID, channelID: entry.channelID, messageID: nil)
                return PadWidgetContent.Conversation(
                    title: entry.guildID == nil ? name : "#\(name)",
                    detail: entry.guildID.flatMap { guilds[$0] } ?? "Direct message",
                    count: state.mentions(channelID: entry.channelID),
                    url: PadDeepLinks.url(for: link)
                )
            }
            .prefix(6).map { $0 }
        return content
    }
}
