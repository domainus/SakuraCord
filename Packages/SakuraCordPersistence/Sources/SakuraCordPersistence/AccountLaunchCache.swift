import Compression
import Foundation
import GRDB
import SakuraCordModels

/// Compact workspace snapshot persisted in `Caches/` for instant frame-1
/// rendering on relaunch while the live Discord Gateway connects and syncs.
public struct CachedWorkspaceSnapshot: Codable, Sendable {
    public static let currentSchemaVersion = 1

    public var schemaVersion: Int
    public var currentUser: User
    public var guilds: [Guild]
    public var guildRailItems: [GuildRailItem]
    public var channels: [Channel]
    public var threads: [MessageThreadSummary]
    public var activeJoinedThreads: [MessageThreadSummary]
    public var currentMembersByGuildID: [GuildID: Member]
    public var guildRolesByGuildID: [GuildID: [GuildRole]]
    public var readStates: [ChannelReadState]
    public var notificationSettings: [GuildNotificationSettings]
    public var usesNewNotifications: Bool
    public var selectedGuildID: GuildID?
    public var selectedChannelID: ChannelID?
    public var updatedAt: Date

    public init(
        currentUser: User,
        guilds: [Guild],
        guildRailItems: [GuildRailItem],
        channels: [Channel],
        threads: [MessageThreadSummary],
        activeJoinedThreads: [MessageThreadSummary],
        currentMembersByGuildID: [GuildID: Member],
        guildRolesByGuildID: [GuildID: [GuildRole]],
        readStates: [ChannelReadState],
        notificationSettings: [GuildNotificationSettings],
        usesNewNotifications: Bool,
        selectedGuildID: GuildID?,
        selectedChannelID: ChannelID?,
        updatedAt: Date = .now
    ) {
        schemaVersion = Self.currentSchemaVersion
        self.currentUser = currentUser
        self.guilds = guilds
        self.guildRailItems = guildRailItems
        self.channels = channels
        self.threads = threads
        self.activeJoinedThreads = activeJoinedThreads
        self.currentMembersByGuildID = currentMembersByGuildID
        self.guildRolesByGuildID = guildRolesByGuildID
        self.readStates = readStates
        self.notificationSettings = notificationSettings
        self.usesNewNotifications = usesNewNotifications
        self.selectedGuildID = selectedGuildID
        self.selectedChannelID = selectedChannelID
        self.updatedAt = updatedAt
    }

    public func makeBootstrapSnapshot() -> BootstrapSnapshot {
        BootstrapSnapshot(
            currentUser: currentUser,
            guilds: guilds,
            guildRailItems: guildRailItems,
            channels: channels,
            threads: threads,
            activeJoinedThreads: activeJoinedThreads,
            members: [],
            currentMembersByGuildID: currentMembersByGuildID,
            readStates: readStates,
            notificationSettings: notificationSettings,
            usesNewNotifications: usesNewNotifications
        )
    }
}

/// Cached newest page of confirmed messages for a single conversation.
public struct CachedChannelMessages: Codable, Sendable {
    public var channelID: ChannelID
    public var messages: [Message]
    public var hasMoreBefore: Bool
    public var updatedAt: Date

    public init(
        channelID: ChannelID,
        messages: [Message],
        hasMoreBefore: Bool,
        updatedAt: Date = .now
    ) {
        self.channelID = channelID
        self.messages = messages
        self.hasMoreBefore = hasMoreBefore
        self.updatedAt = updatedAt
    }
}

/// Cached active-post first page for a single forum channel.
public struct CachedForumPosts: Codable, Sendable {
    public var channelID: ChannelID
    public var posts: [ForumPost]
    public var nextOffset: Int?
    public var hasMore: Bool
    public var updatedAt: Date

    public init(
        channelID: ChannelID,
        posts: [ForumPost],
        nextOffset: Int?,
        hasMore: Bool,
        updatedAt: Date = .now
    ) {
        self.channelID = channelID
        self.posts = posts
        self.nextOffset = nextOffset
        self.hasMore = hasMore
        self.updatedAt = updatedAt
    }
}

/// Account-scoped disposable launch and channel-history cache stored under
/// `Caches/dev.sakuracord.SakuraCord/LaunchCache/`. Uses SQLite WAL mode with
/// LZ4-compressed payloads so cold launches and channel switches render in
/// milliseconds before network reconciliation finishes.
public actor AccountLaunchCache {
    public static let maximumCachedChannels = 250
    public static let maximumMessagesPerChannel = 50
    public static let maximumCachedForums = 64

    private let pool: DatabaseQueue

    public init(accountID: AccountID, directory: URL? = nil) throws {
        let root = try directory ?? Self.defaultDirectory()
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        var configuration = Configuration()
        configuration.prepareDatabase { db in
            try db.execute(sql: "PRAGMA journal_mode = WAL")
            try db.execute(sql: "PRAGMA synchronous = NORMAL")
        }
        let path = root.appending(path: "account-\(accountID).sqlite").path
        pool = try DatabaseQueue(path: path, configuration: configuration)
        try Self.migrator.migrate(pool)
    }

    public init(inMemory: Bool) throws {
        pool = try DatabaseQueue()
        try Self.migrator.migrate(pool)
    }

    public func loadWorkspaceSnapshot() -> CachedWorkspaceSnapshot? {
        try? pool.read { db -> CachedWorkspaceSnapshot? in
            guard let row = try WorkspaceSnapshotRecord.fetchOne(db, key: 1) else {
                return nil
            }
            let raw = try LaunchCacheCompression.decompress(
                row.payload,
                uncompressedSize: row.uncompressedSize
            )
            let snapshot = try JSONDecoder().decode(CachedWorkspaceSnapshot.self, from: raw)
            guard snapshot.schemaVersion == CachedWorkspaceSnapshot.currentSchemaVersion else {
                return nil
            }
            return snapshot
        }
    }

    public func saveWorkspaceSnapshot(_ snapshot: CachedWorkspaceSnapshot) {
        do {
            let encoded = try JSONEncoder().encode(snapshot)
            let compressed = try LaunchCacheCompression.compress(encoded)
            let record = WorkspaceSnapshotRecord(
                id: 1,
                payload: compressed,
                uncompressedSize: encoded.count,
                updatedAt: snapshot.updatedAt
            )
            try pool.write { db in
                try record.save(db)
            }
        } catch {
            // Disposable cache write failures must never disrupt live state.
        }
    }

    public func cachedChannelIDs() -> Set<ChannelID> {
        let rawIDs = (try? pool.read { db in
            try String.fetchAll(db, sql: "SELECT channelID FROM cachedChannelMessages")
        }) ?? []
        return Set(rawIDs.compactMap(ChannelID.init))
    }

    public func loadMessages(for channelID: ChannelID) -> CachedChannelMessages? {
        try? pool.read { db -> CachedChannelMessages? in
            guard let row = try ChannelMessagesRecord.fetchOne(db, key: channelID.description) else {
                return nil
            }
            let raw = try LaunchCacheCompression.decompress(
                row.payload,
                uncompressedSize: row.uncompressedSize
            )
            return try JSONDecoder().decode(CachedChannelMessages.self, from: raw)
        }
    }

    public func loadMessagesBatch(for channelIDs: [ChannelID]) -> [ChannelID: CachedChannelMessages] {
        guard !channelIDs.isEmpty else { return [:] }
        let keys = channelIDs.map(\.description)
        let rows = (try? pool.read { db in
            try ChannelMessagesRecord.fetchAll(db, keys: keys)
        }) ?? []
        guard !rows.isEmpty else { return [:] }
        let decoder = JSONDecoder()
        var result: [ChannelID: CachedChannelMessages] = [:]
        result.reserveCapacity(rows.count)
        for row in rows {
            guard let channelID = ChannelID(row.channelID),
                  let raw = try? LaunchCacheCompression.decompress(
                      row.payload,
                      uncompressedSize: row.uncompressedSize
                  ),
                  let decoded = try? decoder.decode(CachedChannelMessages.self, from: raw)
            else { continue }
            result[channelID] = decoded
        }
        return result
    }

    public func loadForumPosts(for channelID: ChannelID) -> CachedForumPosts? {
        try? pool.read { db -> CachedForumPosts? in
            guard let row = try ForumPostsRecord.fetchOne(db, key: channelID.description) else {
                return nil
            }
            let raw = try LaunchCacheCompression.decompress(
                row.payload,
                uncompressedSize: row.uncompressedSize
            )
            return try JSONDecoder().decode(CachedForumPosts.self, from: raw)
        }
    }

    public func saveForumPosts(
        _ posts: [ForumPost],
        nextOffset: Int?,
        hasMore: Bool,
        for channelID: ChannelID
    ) {
        let entry = CachedForumPosts(
            channelID: channelID,
            posts: Array(posts.prefix(40)),
            nextOffset: nextOffset,
            hasMore: hasMore,
            updatedAt: .now
        )
        do {
            let encoded = try JSONEncoder().encode(entry)
            let compressed = try LaunchCacheCompression.compress(encoded)
            let record = ForumPostsRecord(
                channelID: channelID.description,
                payload: compressed,
                uncompressedSize: encoded.count,
                updatedAt: entry.updatedAt
            )
            try pool.write { db in
                try record.save(db)
                try db.execute(
                    sql: """
                    DELETE FROM cachedForumPosts
                    WHERE channelID NOT IN (
                        SELECT channelID FROM cachedForumPosts
                        ORDER BY updatedAt DESC
                        LIMIT ?
                    )
                    """,
                    arguments: [Self.maximumCachedForums]
                )
            }
        } catch {
            // Disposable cache write failures must never disrupt live state.
        }
    }

    public func saveMessages(
        _ messages: [Message],
        hasMoreBefore: Bool,
        for channelID: ChannelID
    ) {
        let confirmed = Array(
            messages
                .filter { $0.outboxState == .confirmed }
                .suffix(Self.maximumMessagesPerChannel)
        )
        let entry = CachedChannelMessages(
            channelID: channelID,
            messages: confirmed,
            hasMoreBefore: hasMoreBefore,
            updatedAt: .now
        )
        do {
            let encoded = try JSONEncoder().encode(entry)
            let compressed = try LaunchCacheCompression.compress(encoded)
            let record = ChannelMessagesRecord(
                channelID: channelID.description,
                payload: compressed,
                uncompressedSize: encoded.count,
                updatedAt: entry.updatedAt
            )
            try pool.write { db in
                try record.save(db)
                try db.execute(
                    sql: """
                    DELETE FROM cachedChannelMessages
                    WHERE channelID NOT IN (
                        SELECT channelID FROM cachedChannelMessages
                        ORDER BY updatedAt DESC
                        LIMIT ?
                    )
                    """,
                    arguments: [Self.maximumCachedChannels]
                )
            }
        } catch {
            // Disposable cache write failures must never disrupt live state.
        }
    }

    public func clearAll() {
        try? pool.write { db in
            try db.execute(sql: "DELETE FROM cachedWorkspaceSnapshot")
            try db.execute(sql: "DELETE FROM cachedChannelMessages")
            try db.execute(sql: "DELETE FROM cachedForumPosts")
        }
    }

    public static func defaultDirectory() throws -> URL {
        let base = try FileManager.default.url(
            for: .cachesDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        return base
            .appending(path: "dev.sakuracord.SakuraCord", directoryHint: .isDirectory)
            .appending(path: "LaunchCache", directoryHint: .isDirectory)
    }

    private static var migrator: DatabaseMigrator {
        var migrator = DatabaseMigrator()
        migrator.registerMigration("v1-launch-cache") { db in
            try db.create(table: "cachedWorkspaceSnapshot") { table in
                table.primaryKey("id", .integer)
                table.column("payload", .blob).notNull()
                table.column("uncompressedSize", .integer).notNull()
                table.column("updatedAt", .datetime).notNull()
            }
            try db.create(table: "cachedChannelMessages") { table in
                table.primaryKey("channelID", .text)
                table.column("payload", .blob).notNull()
                table.column("uncompressedSize", .integer).notNull()
                table.column("updatedAt", .datetime).notNull().indexed()
            }
        }
        migrator.registerMigration("v2-forum-cache") { db in
            try db.create(table: "cachedForumPosts") { table in
                table.primaryKey("channelID", .text)
                table.column("payload", .blob).notNull()
                table.column("uncompressedSize", .integer).notNull()
                table.column("updatedAt", .datetime).notNull().indexed()
            }
        }
        return migrator
    }
}

private struct WorkspaceSnapshotRecord: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "cachedWorkspaceSnapshot"
    var id: Int
    var payload: Data
    var uncompressedSize: Int
    var updatedAt: Date
}

private struct ChannelMessagesRecord: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "cachedChannelMessages"
    var channelID: String
    var payload: Data
    var uncompressedSize: Int
    var updatedAt: Date
}

private struct ForumPostsRecord: Codable, FetchableRecord, PersistableRecord {
    static let databaseTableName = "cachedForumPosts"
    var channelID: String
    var payload: Data
    var uncompressedSize: Int
    var updatedAt: Date
}

private enum LaunchCacheCompression {
    private static let maximumUncompressedBytes = 32 * 1024 * 1024

    static func compress(_ input: Data) throws -> Data {
        guard !input.isEmpty else { return Data() }
        let destinationCapacity = max(64, input.count + (input.count / 16) + 64)
        let destination = UnsafeMutablePointer<UInt8>.allocate(capacity: destinationCapacity)
        defer { destination.deallocate() }
        let compressedSize = input.withUnsafeBytes { source -> Int in
            guard let baseAddress = source.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return compression_encode_buffer(
                destination,
                destinationCapacity,
                baseAddress,
                input.count,
                nil,
                COMPRESSION_LZ4
            )
        }
        guard compressedSize > 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
        return Data(bytes: destination, count: compressedSize)
    }

    static func decompress(_ input: Data, uncompressedSize: Int) throws -> Data {
        guard uncompressedSize > 0, uncompressedSize <= maximumUncompressedBytes else {
            throw CocoaError(.fileReadCorruptFile)
        }
        guard !input.isEmpty else { return Data() }
        let destination = UnsafeMutablePointer<UInt8>.allocate(capacity: uncompressedSize)
        defer { destination.deallocate() }
        let decodedSize = input.withUnsafeBytes { source -> Int in
            guard let baseAddress = source.bindMemory(to: UInt8.self).baseAddress else { return 0 }
            return compression_decode_buffer(
                destination,
                uncompressedSize,
                baseAddress,
                input.count,
                nil,
                COMPRESSION_LZ4
            )
        }
        guard decodedSize == uncompressedSize else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return Data(bytes: destination, count: decodedSize)
    }
}
