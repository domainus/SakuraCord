import AppIntents
import Foundation
import SakuraCordModels

/// A channel or direct message, for Siri and Shortcuts.
struct PadConversationEntity: AppEntity, Codable {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Conversation"
    static let defaultQuery = PadConversationQuery()

    let link: NotificationDeepLink
    let name: String
    let place: String

    var id: String { "\(link.accountID).\(link.channelID)" }
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)", subtitle: "\(place)") }
}

/// The conversations shortcuts can offer, kept on disk because they are asked for when the app isn't running.
enum PadConversationDirectory {
    private struct Contents: Codable, Equatable {
        var all: [PadConversationEntity] = []
        var recent: [String] = []
    }

    private static let file = URL.applicationSupportDirectory.appending(path: "Shortcuts/conversations.json")
    private static var cached: Contents?

    private static var contents: Contents {
        if let cached { return cached }
        let loaded = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Contents.self, from: $0) } ?? Contents()
        cached = loaded
        return loaded
    }

    static var all: [PadConversationEntity] { contents.all }

    static var recent: [PadConversationEntity] {
        let byID = Dictionary(all.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        return contents.recent.compactMap { byID[$0] }
    }

    static func update(from model: AppModel) {
        guard model.sessionState != .restoring, model.sessionState != .connecting else { return }
        var new = Contents()
        if model.sessionState == .workspace, let accountID = model.readState.accountID, let snapshot = model.snapshot {
            let guilds = Dictionary(snapshot.guilds.map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
            let hidden = model.hiddenChannelIDs
            let channels = snapshot.channels.filter {
                ConversationDestinationPermissionPolicy.supportsDestination($0.kind) && !hidden.contains($0.id)
            }
            new.all = channels.map { channel in
                PadConversationEntity(
                    link: NotificationDeepLink(accountID: accountID, guildID: channel.guildID, channelID: channel.id, messageID: nil),
                    name: channel.name, place: channel.guildID.flatMap { guilds[$0] } ?? "Direct Messages"
                )
            }
            let privateChannels = channels.filter { $0.guildID == nil }
                .sorted { ($0.lastMessageID?.rawValue ?? 0) > ($1.lastMessageID?.rawValue ?? 0) }.map(\.id)
            var seen = Set<ChannelID>()
            new.recent = (model.conversationDestinationHistory + privateChannels).filter { seen.insert($0).inserted }
                .prefix(20).map { "\(accountID).\($0)" }
        }
        guard new != contents else { return }
        cached = new
        try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try? JSONEncoder().encode(new).write(to: file, options: .atomic)
        PadShortcuts.updateAppShortcutParameters()
    }
}

extension PadConversationEntity: Equatable {}

struct PadConversationQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [PadConversationEntity] {
        await PadConversationDirectory.all.filter { identifiers.contains($0.id) }
    }

    func entities(matching string: String) async throws -> [PadConversationEntity] {
        let query = string.trimmingCharacters(in: CharacterSet(charactersIn: "# "))
        let matches = await PadConversationDirectory.all.filter {
            $0.name.localizedStandardContains(query) || $0.place.localizedStandardContains(query)
        }
        // The channel called exactly that comes before those that only contain it.
        return matches.sorted { ($0.name.localizedCaseInsensitiveCompare(query) == .orderedSame ? 0 : 1) < ($1.name.localizedCaseInsensitiveCompare(query) == .orderedSame ? 0 : 1) }
    }

    /// Names stay out of Spotlight and Siri while the app is locked.
    func suggestedEntities() async throws -> [PadConversationEntity] {
        await PadAppLock.isEnabled ? [] : PadConversationDirectory.recent
    }
}

struct PadOpenConversationIntent: OpenIntent {
    static let title: LocalizedStringResource = "Open Conversation"
    static let description = IntentDescription("Opens a channel or direct message.")

    @Parameter(title: "Conversation") var target: PadConversationEntity

    @MainActor func perform() async throws -> some IntentResult {
        PadDeepLinks.shared.open(.conversation(target.link))
        return .result()
    }
}

struct PadOpenInboxIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Inbox"
    static let description = IntentDescription("Opens your unread messages and mentions.")
    static let supportedModes: IntentModes = .foreground

    @MainActor func perform() async throws -> some IntentResult {
        PadDeepLinks.shared.open(.mentions)
        return .result()
    }
}

struct PadShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: PadOpenConversationIntent(),
            phrases: ["Open \(\.$target) in \(.applicationName)", "Open a conversation in \(.applicationName)"],
            shortTitle: "Open Conversation", systemImageName: "bubble.left.and.bubble.right"
        )
        AppShortcut(
            intent: PadOpenInboxIntent(),
            phrases: ["Open my inbox in \(.applicationName)", "Show my mentions in \(.applicationName)"],
            shortTitle: "Open Inbox", systemImageName: "tray"
        )
    }
}
