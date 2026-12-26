import Foundation
import SakuraCordModels
@testable import SakuraCordPersistence
import Testing

@Test func `launch cache round trips workspace snapshot and channel messages`() async throws {
    let cache = try AccountLaunchCache(inMemory: true)
    let user = User(id: UserID(rawValue: 1), username: "tester", displayName: "Tester")
    let guildID = GuildID(rawValue: 100)
    let channelID = ChannelID(rawValue: 200)
    let guild = Guild(id: guildID, name: "Fast Guild")
    let channel = Channel(id: channelID, guildID: guildID, name: "general", kind: .text)
    let snapshot = CachedWorkspaceSnapshot(
        currentUser: user,
        guilds: [guild],
        guildRailItems: [.guild(guildID)],
        channels: [channel],
        threads: [],
        activeJoinedThreads: [],
        currentMembersByGuildID: [:],
        guildRolesByGuildID: [:],
        readStates: [],
        notificationSettings: [],
        usesNewNotifications: false,
        selectedGuildID: guildID,
        selectedChannelID: channelID
    )

    await cache.saveWorkspaceSnapshot(snapshot)
    let loadedSnapshot = try #require(await cache.loadWorkspaceSnapshot())
    #expect(loadedSnapshot.currentUser == user)
    #expect(loadedSnapshot.guilds == [guild])
    #expect(loadedSnapshot.selectedChannelID == channelID)

    let confirmed = Message(
        id: MessageID(rawValue: 500),
        channelID: channelID,
        author: user,
        content: "cached hello",
        timestamp: Date(timeIntervalSince1970: 1_700_000_000),
        guildID: guildID
    )
    let pending = Message(
        id: MessageID(rawValue: 501),
        channelID: channelID,
        author: user,
        content: "unsent",
        timestamp: Date(timeIntervalSince1970: 1_700_000_001),
        outboxState: .failed,
        guildID: guildID
    )

    await cache.saveMessages([confirmed, pending], hasMoreBefore: true, for: channelID)
    let loadedMessages = try #require(await cache.loadMessages(for: channelID))
    #expect(loadedMessages.messages == [confirmed])
    #expect(loadedMessages.hasMoreBefore)
    #expect(await cache.cachedChannelIDs() == [channelID])
    let batch = await cache.loadMessagesBatch(for: [channelID, ChannelID(rawValue: 999)])
    #expect(batch.count == 1)
    #expect(batch[channelID]?.messages == [confirmed])

    let forumID = ChannelID(rawValue: 300)
    let thread = MessageThreadSummary(
        id: ChannelID(rawValue: 301),
        guildID: guildID,
        parentID: forumID,
        name: "Fast forum post",
        messageCount: 3,
        memberCount: 2,
        lastMessageID: MessageID(rawValue: 600),
        isArchived: false,
        isLocked: false
    )
    let post = ForumPost(thread: thread, firstMessage: confirmed)
    await cache.saveForumPosts([post], nextOffset: 25, hasMore: true, for: forumID)
    let loadedForum = try #require(await cache.loadForumPosts(for: forumID))
    #expect(loadedForum.posts == [post])
    #expect(loadedForum.nextOffset == 25)
    #expect(loadedForum.hasMore)

    await cache.clearAll()
    #expect(await cache.loadWorkspaceSnapshot() == nil)
    #expect(await cache.loadMessages(for: channelID) == nil)
    #expect(await cache.loadForumPosts(for: forumID) == nil)
    #expect(await cache.cachedChannelIDs().isEmpty)
}
