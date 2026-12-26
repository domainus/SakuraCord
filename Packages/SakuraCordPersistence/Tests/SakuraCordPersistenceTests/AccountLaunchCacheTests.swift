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

    await cache.clearAll()
    #expect(await cache.loadWorkspaceSnapshot() == nil)
    #expect(await cache.loadMessages(for: channelID) == nil)
}
