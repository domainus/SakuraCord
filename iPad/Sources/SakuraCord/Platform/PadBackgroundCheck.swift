import AppKitShim
import BackgroundTasks
import DiscordProtocol
import OSLog
import SakuraCordModels
import Security
import SwiftUI
import UIKit
import UserNotifications

/// Looks for new messages now and then while the app is closed. Discord sends push
/// notifications to its own app only, so iOS is asked to wake this one, and picks the time.
/// The usual session is used, so mutes, Do Not Disturb and what was read elsewhere count.
enum PadBackgroundCheck {
    nonisolated static let taskID = "io.github.domainus.SakuraCord.check"
    nonisolated static let defaultsKey = "padBackgroundCheck"
    private static let seenKey = "padBackgroundCheckSeen"
    private static let notifiedKey = "padBackgroundCheckNotified"
    private static let logger = Logger(subsystem: "dev.sakuracord.SakuraCord", category: "BackgroundCheck")

    static var isEnabled: Bool { UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true }

    // MARK: What was already seen

    /// Messages up to now were on screen or notified as they came.
    static func markSeen() { UserDefaults.standard.set(Date.now, forKey: seenKey) }

    /// Delivers a notification and remembers it, so that a check never repeats it.
    static func submit(_ request: UNNotificationRequest) async throws {
        try await UNUserNotificationCenter.current().add(request)
        let known = UserDefaults.standard.stringArray(forKey: notifiedKey) ?? []
        UserDefaults.standard.set(Array((known + [request.identifier]).suffix(200)), forKey: notifiedKey)
        if let model = AppDelegate.current?.model { PadWidgetFeed.update(from: model) }
    }

    private static func wasNotified(_ identifier: String) -> Bool {
        UserDefaults.standard.stringArray(forKey: notifiedKey)?.contains(identifier) == true
    }

    // MARK: Scheduling

    static func schedule() {
        guard isEnabled, UserDefaultsSavedAccountStore.shared.hasSavedAccounts else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: taskID)
            return
        }
        allowSessionWhileLocked(true)
        let request = BGAppRefreshTaskRequest(identifier: taskID)
        request.earliestBeginDate = .now.addingTimeInterval(15 * 60)
        do { try BGTaskScheduler.shared.submit(request) } catch {
            logger.error("Background check could not be scheduled: \(error.localizedDescription, privacy: .public)")
        }
    }

    static func setEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: defaultsKey)
        if enabled { schedule() } else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: taskID)
            allowSessionWhileLocked(false)
        }
    }

    /// Checks mostly run while the phone is locked, when the saved session can't otherwise be read.
    private static func allowSessionWhileLocked(_ allowed: Bool) {
        let query = [kSecClass: kSecClassGenericPassword, kSecAttrService: CredentialServiceName.primary] as CFDictionary
        let access = allowed ? kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly : kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemUpdate(query, [kSecAttrAccessible: access] as CFDictionary)
        if status != errSecSuccess, status != errSecItemNotFound { logger.error("Session access could not change: \(status)") }
    }

    // MARK: Checking

    /// Simulators never run background tasks, so a launch argument checks at once.
    static var isForced: Bool {
        #if DEBUG
        ProcessInfo.processInfo.arguments.contains("--background-check")
        #else
        false
        #endif
    }

    static func run(model: AppModel, start: () async -> Void) async {
        schedule()
        guard isEnabled, UIApplication.shared.applicationState == .background || isForced else { return }
        let seen = UserDefaults.standard.object(forKey: seenKey) as? Date ?? .now
        model.reportApplicationActive(false)
        if model.sessionState == .workspace {
            // A connection that slept looks open until it is tried. Resuming it also delivers what it missed.
            await model.accountSession().provider.checkConnection(networkChanged: true)
            try? await Task.sleep(for: .seconds(1))
        } else {
            await start()
        }
        guard await wait(for: .seconds(15), until: { model.sessionState == .workspace && model.connectionState == .ready }) else {
            logger.notice("Background check found no connection")
            return
        }
        try? await Task.sleep(for: .seconds(1))
        await notify(in: model, after: MessageID(timestamp: seen))
        guard !Task.isCancelled else { return }
        markSeen()
        PadWidgetFeed.update(from: model)
    }

    /// A new session says which conversations have unread messages, but not what they are.
    private static func notify(in model: AppModel, after seen: MessageID) async {
        guard let accountID = model.readState.accountID, let userID = model.currentUser?.id,
              model.currentStatus != .dnd, model.notificationPreferences.isEnabled
        else { return }
        let state = model.readState
        let unread = state.entries.values.filter { entry in
            guard state.mentions(channelID: entry.channelID) > 0, (entry.latestKnownMessageID ?? seen) > seen else { return false }
            let policy = state.effectivePolicy(for: entry, now: .now)
            return !policy.channelMuted && !policy.guildMuted && policy.level != .nothing
        }
        let provider = model.accountSession().provider
        var found: [Message] = []
        for entry in unread.filter(\.kind.isDirectMessage).sorted(by: { ($0.latestKnownMessageID ?? seen) > ($1.latestKnownMessageID ?? seen) }).prefix(5) {
            let page = try? await provider.messages(in: entry.channelID, before: nil, limit: 50)
            let new = (page?.messages ?? []).filter { $0.id > (entry.lastAcknowledgedMessageID ?? seen) }
            found += new.sorted { $0.id < $1.id }.suffix(5)
        }
        let channels = Set(unread.filter { !$0.kind.isDirectMessage }.map(\.channelID))
        if !channels.isEmpty {
            let query = InboxMentionQuery(guildID: nil, includesRoles: true, includesEveryone: true)
            let page = try? await provider.inboxMentions(query, before: nil)
            found += (page?.messages ?? []).filter {
                channels.contains($0.channelID) && $0.id > (state.entries[$0.channelID]?.lastAcknowledgedMessageID ?? seen)
            }
        }
        let identifier = { (message: Message) in
            NativeNotificationIdentity.message(accountID: accountID, channelID: message.channelID, messageID: message.id)
        }
        let new = found.filter { $0.id > seen && $0.author.id != userID && !wasNotified(identifier($0)) }.sorted { $0.id < $1.id }
        logger.notice("Background check found \(new.count) new of \(unread.count) unread conversations")
        for message in new { model.deliverNativeNotification(for: message, isMention: message.guildID != nil) }
        _ = await wait(for: .seconds(6)) { new.allSatisfy { wasNotified(identifier($0)) } }
    }

    private static func wait(for limit: Duration, until condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now + limit
        while !condition() {
            guard !Task.isCancelled, ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return true
    }
}

/// On the Notifications page.
struct PadBackgroundCheckSection: View {
    @AppStorage(PadBackgroundCheck.defaultsKey) private var isEnabled = true
    @State private var isRefused = UIApplication.shared.backgroundRefreshStatus != .available

    var body: some View {
        Section {
            Toggle("Check for messages in the background", isOn: Binding(
                get: { isEnabled }, set: { PadBackgroundCheck.setEnabled($0) }
            ))
        } footer: {
            if isEnabled, isRefused {
                Text("Background App Refresh is off for SakuraCord. Turn it on in the Settings app.")
            } else {
                Text("Alerts you to direct messages and mentions while SakuraCord is closed. \(PadSettings.systemName) decides when to check, so alerts can be minutes or hours late. You may appear online during a check. Closing SakuraCord in the app switcher stops checks until you open it again.")
            }
        }
    }
}
