import DiscordProtocol
import Foundation
import SakuraCordModels
import SakuraCordPersistence

extension AppModel {
    /// Restores the last known workspace and visible channel messages from the
    /// account's disposable launch cache so the UI renders on frame 1 while the
    /// live Discord Gateway connects and reconciles in the background.
    @discardableResult
    func applyCachedLaunchSnapshotIfAvailable(
        for session: AppModelAccountSession,
        publishesSessionState: Bool
    ) async -> Bool {
        guard !isEphemeral,
              !runsChatPerformanceBenchmark,
              let launchCache = session.launchCache,
              let cached = await launchCache.loadWorkspaceSnapshot(),
              isCurrentAccountSession(session)
        else { return false }

        let bootstrapSnapshot = cached.makeBootstrapSnapshot()
        isPresentingCachedLaunchSnapshot = true

        snapshot = bootstrapSnapshot
        installBootstrapMembership(bootstrapSnapshot)
        guildRolesByGuildID = cached.guildRolesByGuildID
        updateServerRail(from: bootstrapSnapshot)
        for (guildID, member) in cached.currentMembersByGuildID {
            let roleIDs = Set(member.roles.map(\.id))
            currentUserRoleIDsByGuild[guildID] = roleIDs
            readState.updateCurrentUserRoles(roleIDs, guildID: guildID)
        }
        let accountID = credentialHandle?.accountID ?? ephemeralAccountID
        let initialReadState = AccountReadStateModel.makeInitialState(.init(
            accountID: accountID,
            guilds: bootstrapSnapshot.guilds,
            channels: bootstrapSnapshot.channels,
            threads: bootstrapSnapshot.threads,
            readStates: bootstrapSnapshot.readStates,
            notificationSettings: bootstrapSnapshot.notificationSettings,
            usesNewNotifications: bootstrapSnapshot.usesNewNotifications,
            currentUserID: bootstrapSnapshot.currentUser.id,
            activeJoinedThreads: bootstrapSnapshot.activeJoinedThreads
        ))
        readState.applyInitialState(initialReadState)

        let targetChannel = cached.selectedChannelID.flatMap { id in
            bootstrapSnapshot.channels.first { $0.id == id }
        }
        let targetGuildID = targetChannel?.guildID
            ?? cached.selectedGuildID.flatMap { id in
                bootstrapSnapshot.guilds.contains(where: { $0.id == id }) ? id : nil
            }
            ?? bootstrapSnapshot.guilds.first?.id

        // Pre-load the initial channel's cached messages before selecting it so
        // the timeline renders immediately with zero skeleton flash.
        let initialChannelID: ChannelID? = if let targetChannel {
            targetChannel.id
        } else {
            bootstrapSnapshot.channels.first(where: {
                targetGuildID == nil ? $0.guildID == nil : $0.guildID == targetGuildID
            })?.id
        }
        if let initialChannelID,
           let cachedMessages = await launchCache.loadMessages(for: initialChannelID),
           isCurrentAccountSession(session)
        {
            storeCachedMessages(cachedMessages.messages, for: initialChannelID)
            hasMoreCache[initialChannelID] = cachedMessages.hasMoreBefore
        }

        guard isCurrentAccountSession(session) else { return false }
        let guildChannels = bootstrapSnapshot.channels.filter {
            targetGuildID == nil ? $0.guildID == nil : $0.guildID == targetGuildID
        }
        applyUnreadAccessProjection(unreadAccessProjection(for: guildChannels))
        requestCoalescedUnreadPresentationRefresh()

        selectedGuildID = targetGuildID
        visibleChannels = guildChannels
        if let targetGuildID {
            guildRoles = cached.guildRolesByGuildID[targetGuildID] ?? []
        }
        if let initialChannelID {
            selectedChannelID = initialChannelID
        }

        publishBootstrapAuthenticationState()
        if publishesSessionState {
            sessionState = .workspace
        }
        return true
    }

    /// Saves a compact snapshot of the current workspace and active channel's
    /// confirmed messages to the disposable launch cache for instant relaunch.
    func saveLaunchCacheSnapshot() {
        guard !isEphemeral,
              !isPresentingCachedLaunchSnapshot,
              let snapshot,
              let launchCache = accountSession().launchCache
        else { return }

        let cached = CachedWorkspaceSnapshot(
            currentUser: snapshot.currentUser,
            guilds: snapshot.guilds,
            guildRailItems: serverRailItems.isEmpty ? snapshot.guildRailItems : serverRailItems,
            channels: snapshot.channels,
            threads: snapshot.threads,
            activeJoinedThreads: snapshot.activeJoinedThreads,
            currentMembersByGuildID: snapshot.currentMembersByGuildID,
            guildRolesByGuildID: guildRolesByGuildID,
            readStates: snapshot.readStates,
            notificationSettings: snapshot.notificationSettings,
            usesNewNotifications: snapshot.usesNewNotifications,
            selectedGuildID: selectedGuildID,
            selectedChannelID: selectedChannelID
        )
        let activeChannelID = selectedChannelID
        let activeMessages = messages
        let activeHasMore = hasMoreMessages
        let canSaveActiveMessages = activeChannelID != nil && !hasMoreLaterMessages && hasCompletedInitialMessageLoad

        Task.detached(priority: .utility) {
            await launchCache.saveWorkspaceSnapshot(cached)
            if canSaveActiveMessages, let activeChannelID {
                await launchCache.saveMessages(
                    activeMessages,
                    hasMoreBefore: activeHasMore,
                    for: activeChannelID
                )
            }
        }
    }

    func saveCachedChannelMessages(
        _ messages: [Message],
        hasMoreBefore: Bool,
        for channelID: ChannelID,
        in session: AppModelAccountSession
    ) {
        guard !isEphemeral, let launchCache = session.launchCache else { return }
        Task.detached(priority: .utility) {
            await launchCache.saveMessages(
                messages,
                hasMoreBefore: hasMoreBefore,
                for: channelID
            )
        }
    }

    /// Loads disk-cached messages for a cold channel switch so the conversation
    /// paints immediately while the live REST history request runs in parallel.
    @discardableResult
    func presentDiskCachedMessagesIfAvailable(
        channelID: ChannelID,
        generation: Int,
        account: AppModelAccountSession
    ) async -> Bool {
        guard !isEphemeral,
              let launchCache = account.launchCache,
              let cached = await launchCache.loadMessages(for: channelID),
              isCurrentAccountSession(account),
              isCurrentLoad(channelID, generation: generation),
              messages.isEmpty,
              !cached.messages.isEmpty
        else { return false }

        restoreSelectedMessages(cached.messages, preparedRows: nil)
        hasMoreMessages = cached.hasMoreBefore
        hasMoreLaterMessages = false
        isLoadingMessages = false
        hasCompletedInitialMessageLoad = true
        preserveUnreadDividerIfNeeded(channelID: channelID)
        return true
    }
}
