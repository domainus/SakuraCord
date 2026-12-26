import Foundation
import libzstd
import SakuraCordModels

/// Compact, account-scoped disposable Gateway cache stored under
/// `Caches/dev.sakuracord.SakuraCord/GatewayFastCache/<accountID>.zst`.
///
/// Stores two fast-startup accelerators:
/// 1. Short-lived Gateway `RESUME` state (`session_id`, `resume_gateway_url`,
///    `sequence`, plus minimal provider catalog) so relaunches shortly after iOS
///    background suspension/termination resume without a full `READY`.
/// 2. Per-guild `version` + catalog snapshots so `IDENTIFY.client_state.guild_versions`
///    lets Discord send compact `data_mode: "partial"` diffs instead of every
///    guild's complete channel/role/emoji/sticker arrays.
struct DiscordGatewayFastCache: Codable, Sendable {
    static let currentSchemaVersion = 2
    /// Discord reliably retains resumable sessions for a couple of minutes.
    static let maximumResumeAgeSeconds: TimeInterval = 120

    struct ResumeState: Codable, Sendable {
        var sessionID: String
        var resumeGatewayURL: String
        var sequence: Int
        var savedAt: Date
        var currentUser: User
        var guilds: [Guild]
        var guildRailItems: [GuildRailItem]
        var gatewayGuildIDs: [GuildID]
        var privateChannels: [Channel]
        var channelsByGuildID: [GuildID: [Channel]]
        /// Only populated for guilds absent from `guildVersions` so the cache
        /// does not serialize duplicate channel/role/emoji/sticker arrays.
        var fallbackChannelDTOsByGuildID: [GuildID: [CachedChannelDTORecord]]
        var fallbackRolesByGuildID: [GuildID: [CachedGuildRoleDTORecord]]
        var fallbackEmojisByGuildID: [GuildID: [DiscordEmoji]]
        var fallbackStickersByGuildID: [GuildID: [MessageSticker]]
        var currentMembersByGuildID: [GuildID: Member]
        var relationships: [Relationship]
        var readStates: [ChannelReadState]
        var notificationSettings: [GuildNotificationSettings]
        var usesNewNotifications: Bool
    }

    struct GuildVersionSnapshot: Codable, Sendable {
        var version: String
        var guild: Guild
        var channels: [CachedChannelDTORecord]
        var roles: [CachedGuildRoleDTORecord]
        var emojis: [DiscordEmoji]
        var stickers: [MessageSticker]
    }

    var schemaVersion: Int
    var resumeState: ResumeState?
    var guildVersions: [GuildID: GuildVersionSnapshot]

    init(
        resumeState: ResumeState? = nil,
        guildVersions: [GuildID: GuildVersionSnapshot] = [:]
    ) {
        schemaVersion = Self.currentSchemaVersion
        self.resumeState = resumeState
        self.guildVersions = guildVersions
    }

    static func fileURL(for accountID: String, cacheRoot: URL? = nil) -> URL? {
        let safeID = accountID.replacingOccurrences(
            of: #"[^A-Za-z0-9_.-]"#, with: "-", options: .regularExpression
        )
        guard !safeID.isEmpty, safeID != ".", safeID != ".." else { return nil }
        let base = cacheRoot
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        return base?
            .appending(path: "dev.sakuracord.SakuraCord/GatewayFastCache", directoryHint: .isDirectory)
            .appending(path: "\(safeID).zst")
    }

    static func load(for accountID: String, cacheRoot: URL? = nil) -> Self? {
        guard let url = fileURL(for: accountID, cacheRoot: cacheRoot),
              let compressed = try? Data(contentsOf: url),
              let raw = try? ZstdCacheCodec.decompress(compressed),
              let decoded = try? JSONDecoder().decode(Self.self, from: raw),
              decoded.schemaVersion == currentSchemaVersion
        else { return nil }
        return decoded
    }

    func save(for accountID: String, cacheRoot: URL? = nil) {
        guard let url = Self.fileURL(for: accountID, cacheRoot: cacheRoot) else { return }
        do {
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let raw = try JSONEncoder().encode(self)
            let compressed = try ZstdCacheCodec.compress(raw)
            try compressed.write(to: url, options: .atomic)
        } catch {
            // Disposable cache write failures never disrupt live Gateway state.
        }
    }

    static func remove(for accountID: String, cacheRoot: URL? = nil) {
        guard let url = fileURL(for: accountID, cacheRoot: cacheRoot),
              FileManager.default.fileExists(atPath: url.path)
        else { return }
        try? FileManager.default.removeItem(at: url)
    }
}

/// Lossless `Codable` persistence record for guild `ChannelDTO`s (including
/// categories, overwrites, and forum metadata).
struct CachedChannelDTORecord: Codable, Sendable {
    struct Overwrite: Codable, Sendable {
        var id: String
        var type: Int
        var allow: String
        var deny: String
    }

    struct ForumTagRecord: Codable, Sendable {
        var id: String
        var name: String
        var moderated: Bool?
        var emojiID: String?
        var emojiName: String?
    }

    var id: String
    var guildID: String?
    var name: String?
    var icon: String?
    var topic: String?
    var nsfw: Bool?
    var type: Int
    var parentID: String?
    var position: Int?
    var permissionOverwrites: [Overwrite]?
    var lastMessageID: String?
    var flags: UInt64?
    var availableTags: [ForumTagRecord]?
    var defaultReactionEmojiID: String?
    var defaultReactionEmojiName: String?
    var defaultSortOrder: Int?
    var defaultForumLayout: Int?
    var defaultTagSetting: String?
    var defaultAutoArchiveDuration: Int?
    var defaultThreadRateLimitPerUser: Int?
    var rateLimitPerUser: Int?
    var status: String?

    init(_ dto: ChannelDTO) {
        id = dto.id
        guildID = dto.guildID
        name = dto.name
        icon = dto.icon
        topic = dto.topic
        nsfw = dto.nsfw
        type = dto.type
        parentID = dto.parentID
        position = dto.position
        permissionOverwrites = dto.permissionOverwrites?.map {
            Overwrite(id: $0.id, type: $0.type, allow: $0.allow, deny: $0.deny)
        }
        lastMessageID = dto.lastMessageID
        flags = dto.flags
        availableTags = dto.availableTags?.value?.elements.map {
            ForumTagRecord(
                id: $0.id,
                name: $0.name,
                moderated: $0.moderated,
                emojiID: $0.emojiID,
                emojiName: $0.emojiName
            )
        }
        defaultReactionEmojiID = dto.defaultReactionEmoji?.value?.emojiID
        defaultReactionEmojiName = dto.defaultReactionEmoji?.value?.emojiName
        defaultSortOrder = dto.defaultSortOrder?.value
        defaultForumLayout = dto.defaultForumLayout?.value
        defaultTagSetting = dto.defaultTagSetting?.value
        defaultAutoArchiveDuration = dto.defaultAutoArchiveDuration
        defaultThreadRateLimitPerUser = dto.defaultThreadRateLimitPerUser
        rateLimitPerUser = dto.rateLimitPerUser
        status = dto.status
    }

    func dto() -> ChannelDTO {
        ChannelDTO(cachedRecord: self)
    }
}

/// Lossless `Codable` persistence record for `GuildRoleDTO`.
struct CachedGuildRoleDTORecord: Codable, Sendable {
    var id: String
    var name: String
    var position: Int
    var hoist: Bool
    var color: UInt32?
    var primaryColor: UInt32?
    var secondaryColor: UInt32?
    var tertiaryColor: UInt32?
    var icon: String?
    var unicodeEmoji: String?
    var mentionable: Bool?
    var permissions: String?
    var isPurchasableSubscription: Bool
    var guildFeatures: Set<String>?

    init(_ dto: GuildRoleDTO) {
        let snapshot = dto.cacheSnapshot()
        id = snapshot.id
        name = snapshot.name
        position = snapshot.position
        hoist = snapshot.hoist
        color = snapshot.color
        primaryColor = snapshot.primaryColor
        secondaryColor = snapshot.secondaryColor
        tertiaryColor = snapshot.tertiaryColor
        icon = snapshot.icon
        unicodeEmoji = snapshot.unicodeEmoji
        mentionable = snapshot.mentionable
        permissions = snapshot.permissions
        isPurchasableSubscription = snapshot.isPurchasableSubscription
        guildFeatures = snapshot.guildFeatures
    }

    func dto() -> GuildRoleDTO {
        GuildRoleDTO(cachedRecord: self)
    }
}

private enum ZstdCacheCodec {
    private static let maximumDecodedBytes = 64 * 1024 * 1024

    static func compress(_ input: Data) throws -> Data {
        let bound = ZSTD_compressBound(input.count)
        guard bound > 0 else { throw CocoaError(.fileWriteUnknown) }
        var output = Data(count: bound)
        let written = input.withUnsafeBytes { src in
            output.withUnsafeMutableBytes { dst in
                ZSTD_compress(dst.baseAddress, bound, src.baseAddress, input.count, 1)
            }
        }
        guard ZSTD_isError(written) == 0 else {
            throw CocoaError(.fileWriteUnknown)
        }
        output.count = written
        return output
    }

    static func decompress(_ input: Data) throws -> Data {
        let frameSize = input.withUnsafeBytes { src in
            ZSTD_getFrameContentSize(src.baseAddress, input.count)
        }
        guard frameSize != UInt64(bitPattern: -1), // ZSTD_CONTENTSIZE_ERROR
              frameSize != UInt64(bitPattern: -2), // ZSTD_CONTENTSIZE_UNKNOWN
              frameSize <= UInt64(maximumDecodedBytes)
        else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let targetSize = Int(frameSize)
        var output = Data(count: targetSize)
        let decoded = input.withUnsafeBytes { src in
            output.withUnsafeMutableBytes { dst in
                ZSTD_decompress(dst.baseAddress, targetSize, src.baseAddress, input.count)
            }
        }
        guard ZSTD_isError(decoded) == 0, decoded == targetSize else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return output
    }
}
