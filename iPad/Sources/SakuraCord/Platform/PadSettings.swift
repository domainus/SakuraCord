import SakuraCordModels
import SwiftUI
import UIKit

/// Settings that only mean something on a Mac, left out of the list and of its search.
nonisolated enum PadSettings {
    static let hiddenPages: Set<SettingsPageID> = [.extensions]
    static let hiddenControls: Set<SettingsControlID> = [
        .launchAtLogin, .confirmQuitActiveWork, .windowOpacity, .revealCompletedDownloads,
        .checkForUpdates, .pullRequestBuilds, .updateReleaseTrack, .updateAutomaticChecks, .updateAutomaticDownloads,
    ]

    static func offers(_ control: SettingsControlMetadata) -> Bool {
        !hiddenControls.contains(control.id) && !hiddenPages.contains(control.destination.page)
    }

    @MainActor static var systemName: String { UIDevice.current.systemName }
}

/// The sections a Mac shows in the window toolbar, which has no room for them on a phone.
struct PadFriendsSections: View {
    let model: AppModel

    var body: some View {
        Group {
            if model.isMessageRequestsPresented {
                let spam = model.messageRequestChannels.count { $0.messageRequest == .spam }
                Picker("Message Requests", selection: Binding(
                    get: { model.friends.messageRequestsTab ?? .pending },
                    set: { model.friends.messageRequestsTab = $0 }
                )) {
                    Text("Requests").tag(MessageRequestStatus.pending)
                    Text(spam > 0 ? "Spam (\(spam))" : "Spam").tag(MessageRequestStatus.spam)
                }
            } else {
                let pending = model.incomingFriendRequestCount
                Picker("Friends", selection: Binding(
                    get: { model.friendsSection },
                    set: { model.selectFriendsSection($0) }
                )) {
                    Text("Online").tag(FriendsSection.online)
                    Text("All").tag(FriendsSection.all)
                    Text(pending > 0 ? "Pending (\(pending))" : "Pending").tag(FriendsSection.pending)
                    Text("Add Friend").tag(FriendsSection.addFriend)
                }
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .frame(maxWidth: 520)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
    }
}
