import DiscordProtocol
import Foundation
import SakuraCordModels
import SakuraCordPersistence

struct DiskSavedChannelSignature: Equatable {
    var lastMessageID: MessageID?
    var messageCount: Int
    var hasMoreBefore: Bool
    var hydrated: Bool
    var latestEditedAt: Date?
}

extension AppModel {
    private static let maximumDiskWarmChannels = 64
    private static let maximumForumCacheChannels = 16
    /// Maximum age for skipping a REST refetch when Discord's live
    /// `channel.lastMessageID` still matches the disk-cached tail.
    private static let maximumSkipRefetchAgeSeconds: TimeInterval = 300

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

        // Pre-load the initial channel's cached messages (or forum posts) before
        // selecting it so the timeline renders immediately with zero skeleton flash.
        let initialChannel: Channel? = if let targetChannel {
            targetChannel
        } else {
            bootstrapSnapshot.channels.first(where: {
                targetGuildID == nil ? $0.guildID == nil : $0.guildID == targetGuildID
            })
        }
        let initialChannelID = initialChannel?.id
        async let cachedIDsTask = launchCache.cachedChannelIDs()
        if let initialChannel {
            if initialChannel.kind == .forum {
                if let cachedForum = await launchCache.loadForumPosts(for: initialChannel.id),
                   isCurrentAccountSession(session)
                {
                    storeForumPageCache(cachedForum, for: initialChannel.id)
                }
            } else if let cachedMessages = await launchCache.loadMessages(for: initialChannel.id),
                      isCurrentAccountSession(session)
            {
                storeCachedMessages(cachedMessages.messages, for: initialChannel.id)
                hasMoreCache[initialChannel.id] = cachedMessages.hasMoreBefore
                prewarmDiskRestoredRows(for: cachedMessages.messages)
            }
        }
        let cachedIDs = await cachedIDsTask
        guard isCurrentAccountSession(session) else { return false }
        diskCachedChannelIDs = cachedIDs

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
        prewarmDiskChannelCache(for: targetGuildID, account: session)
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
        let canSaveActiveMessages = activeChannelID != nil
            && selectedChannel?.kind != .forum
            && !hasMoreLaterMessages
            && hasCompletedInitialMessageLoad
        if canSaveActiveMessages, let activeChannelID {
            diskCachedChannelIDs.insert(activeChannelID)
        }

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
        hydrated: Bool = false,
        for channelID: ChannelID,
        in session: AppModelAccountSession
    ) {
        guard !isEphemeral, let launchCache = session.launchCache else { return }
        let confirmed = messages.filter { $0.outboxState == .confirmed }
        let signature = DiskSavedChannelSignature(
            lastMessageID: confirmed.last?.id,
            messageCount: min(confirmed.count, AccountLaunchCache.maximumMessagesPerChannel),
            hasMoreBefore: hasMoreBefore,
            hydrated: hydrated,
            latestEditedAt: confirmed.lazy.compactMap(\.editedTimestamp).max()
        )
        if let previous = lastDiskSavedSignatureByChannelID[channelID],
           previous.lastMessageID == signature.lastMessageID,
           previous.messageCount == signature.messageCount,
           previous.hasMoreBefore == signature.hasMoreBefore,
           previous.latestEditedAt == signature.latestEditedAt,
           !hydrated || previous.hydrated
        {
            return
        }
        lastDiskSavedSignatureByChannelID[channelID] = signature
        diskCachedChannelIDs.insert(channelID)
        Task.detached(priority: .utility) {
            await launchCache.saveMessages(
                confirmed,
                hasMoreBefore: hasMoreBefore,
                for: channelID
            )
        }
    }

    /// Whether disk-cached messages for `channelID` match Discord's live
    /// `lastMessageID` and are recent enough to skip an immediate REST refetch.
    func canSkipRestRefetch(
        for channelID: ChannelID,
        cached: CachedChannelMessages
    ) -> Bool {
        guard !isPresentingCachedLaunchSnapshot,
              connectionState == .ready,
              let channel = selectedChannel,
              channel.id == channelID,
              Date.now.timeIntervalSince(cached.updatedAt) <= Self.maximumSkipRefetchAgeSeconds
        else { return false }
        let cachedNewestID = cached.messages.last?.id
        if let liveLastID = channel.lastMessageID {
            return cachedNewestID == liveLastID
        }
        return cached.messages.isEmpty
    }

    /// Preloads disk-cached messages for the active server's channels into a
    /// lightweight in-memory map in one SQLite batch so tapping them renders
    /// synchronously with zero disk wait or skeleton flash.
    func prewarmDiskChannelCache(
        for guildID: GuildID?,
        account session: AppModelAccountSession
    ) {
        guard !isEphemeral,
              !runsChatPerformanceBenchmark,
              let launchCache = session.launchCache
        else { return }
        let guildChannels = (snapshot?.channels ?? visibleChannels).filter { channel in
            let matchesGuild = guildID == nil ? channel.guildID == nil : channel.guildID == guildID
            return matchesGuild && channel.kind != .forum && channel.kind != .voice
        }
        startAccountChildTask(account: session) { model, account in
            if model.diskCachedChannelIDs.isEmpty {
                let ids = await launchCache.cachedChannelIDs()
                guard model.isCurrentAccountSession(account) else { return }
                model.diskCachedChannelIDs = ids
            }
            let candidates = guildChannels.compactMap { channel -> ChannelID? in
                let id = channel.id
                guard model.diskCachedChannelIDs.contains(id),
                      model.messageCache[id] == nil,
                      model.diskWarmMessageCache[id] == nil,
                      id != model.selectedChannelID
                else { return nil }
                return id
            }.prefix(16)
            guard !candidates.isEmpty else { return }
            let loaded = await launchCache.loadMessagesBatch(for: Array(candidates))
            guard model.isCurrentAccountSession(account) else { return }
            for (channelID, cached) in loaded {
                model.storeDiskWarmMessages(cached, for: channelID)
            }
        }
    }

    func storeDiskWarmMessages(
        _ cached: CachedChannelMessages,
        for channelID: ChannelID
    ) {
        diskWarmMessageCache[channelID] = cached
        diskWarmMessageCacheOrder.removeAll { $0 == channelID }
        diskWarmMessageCacheOrder.append(channelID)
        while diskWarmMessageCacheOrder.count > Self.maximumDiskWarmChannels {
            let evicted = diskWarmMessageCacheOrder.removeFirst()
            diskWarmMessageCache[evicted] = nil
        }
    }

    func takeDiskWarmMessages(for channelID: ChannelID) -> CachedChannelMessages? {
        diskWarmMessageCacheOrder.removeAll { $0 == channelID }
        return diskWarmMessageCache.removeValue(forKey: channelID)
    }

    func storeForumPageCache(
        _ cached: CachedForumPosts,
        for channelID: ChannelID
    ) {
        forumPageCache[channelID] = cached
        forumPageCacheOrder.removeAll { $0 == channelID }
        forumPageCacheOrder.append(channelID)
        while forumPageCacheOrder.count > Self.maximumForumCacheChannels {
            let evicted = forumPageCacheOrder.removeFirst()
            forumPageCache[evicted] = nil
        }
    }

    func saveCachedForumPosts(
        _ posts: [ForumPost],
        nextOffset: Int?,
        hasMore: Bool,
        for channelID: ChannelID,
        in session: AppModelAccountSession
    ) {
        let entry = CachedForumPosts(
            channelID: channelID,
            posts: posts,
            nextOffset: nextOffset,
            hasMore: hasMore,
            updatedAt: .now
        )
        storeForumPageCache(entry, for: channelID)
        guard !isEphemeral, let launchCache = session.launchCache else { return }
        Task.detached(priority: .utility) {
            await launchCache.saveForumPosts(
                posts,
                nextOffset: nextOffset,
                hasMore: hasMore,
                for: channelID
            )
        }
    }

    /// Restores disk-cached messages for a cold channel switch so the
    /// conversation paints immediately while any needed REST refresh runs.
    @discardableResult
    func presentDiskCachedMessagesIfAvailable(
        channelID: ChannelID,
        generation: Int,
        account: AppModelAccountSession
    ) async -> CachedChannelMessages? {
        guard !isEphemeral,
              let launchCache = account.launchCache,
              let cached = await launchCache.loadMessages(for: channelID),
              isCurrentAccountSession(account),
              isCurrentLoad(channelID, generation: generation),
              messages.isEmpty,
              !cached.messages.isEmpty
        else { return nil }

        restoreSelectedMessages(cached.messages, preparedRows: nil)
        hasMoreMessages = cached.hasMoreBefore
        hasMoreLaterMessages = false
        isLoadingMessages = false
        hasCompletedInitialMessageLoad = true
        preserveUnreadDividerIfNeeded(channelID: channelID)
        prewarmDiskRestoredRows(for: cached.messages)
        return cached
    }

    /// Background CoreText prewarming for the newest visible tail of a
    /// disk-restored channel so first scroll/layout stays smooth.
    func prewarmDiskRestoredRows(for restoredMessages: [Message]) {
        guard !restoredMessages.isEmpty else { return }
        let tail = Array(restoredMessages.suffix(12))
        let rows = MessageGrouping.updating(existing: [], oldMessages: [], newMessages: tail)
        var preparations: [NativeTimelineTextPresentation.Preparation] = []
        preparations.reserveCapacity(rows.count)
        let baseFontSize = InterfaceScale.fontSize(InterfaceTypographyMetrics.messageTextSize)
        for row in rows {
            if let preparation = NativeTimelineTextPresentation.preparation(
                message: row.message,
                plan: row.textPlan,
                source: self,
                baseFontSize: row.message.type.hasGeneratedContent
                    ? row.textPlan.baseFontSize
                    : baseFontSize
            ) {
                preparations.append(preparation)
            }
        }
        guard !preparations.isEmpty else { return }
        Task.detached(priority: .userInitiated) {
            for preparation in preparations {
                _ = autoreleasepool {
                    NativeTimelineTextPresentation.prewarm(preparation)
                }
            }
        }
    }
}
