@testable import DiscordProtocol
import Foundation
import SakuraCordModels
import Testing

@Test func `direct ETF decoder matches JSONValue decoding for READY payloads`() throws {
    let codec = ETFGatewayCodec()
    let readyObject: JSONValue = .object([
        "session_id": .string("direct-etf-session"),
        "resume_gateway_url": .string("wss://resume.discord.gg"),
        "auth_session_id_hash": .string("hash-123"),
        "user": .object([
            "id": .string("9223372036854775807"),
            "username": .string("sakura"),
            "global_name": .string("Sakura"),
            "email": .string("s@example.com"),
            "phone": .null,
            "mfa_enabled": .bool(true),
        ]),
        "guilds": .array([
            .object([
                "id": .string("100"),
                "version": .string("987654321012345678"),
                "data_mode": .string("full"),
                "properties": .object([
                    "name": .string("Speed Guild"),
                    "permissions": .number(1024),
                ]),
                "channels": .array([
                    .object([
                        "id": .string("200"),
                        "guild_id": .string("100"),
                        "type": .number(0),
                        "name": .string("general"),
                        "position": .number(0),
                    ])
                ]),
                "roles": .array([
                    .object([
                        "id": .string("100"),
                        "name": .string("@everyone"),
                        "position": .number(0),
                        "hoist": .bool(false),
                    ])
                ]),
                "emojis": .array([]),
                "stickers": .array([]),
                "threads": .array([]),
                "voice_states": .array([]),
            ])
        ]),
        "private_channels": .array([]),
        "users": .array([]),
        "relationships": .array([]),
        "read_state": .object(["entries": .array([]), "version": .number(3)]),
        "user_guild_settings": .object(["entries": .array([]), "partial": .bool(false)]),
        "unused_huge_blob": .array((0 ..< 500).map { .object(["noise": .string("item-\($0)")]) }),
    ])
    let envelope = GatewayEnvelope(op: 0, data: readyObject, sequence: 7, eventName: "READY")
    let encoded = try codec.encode(envelope)

    let scanned = try ETFDirectDecoder.scanEnvelope(encoded)
    #expect(scanned.op == 0)
    #expect(scanned.sequence == 7)
    #expect(scanned.eventName == "READY")
    #expect(scanned.readySessionID == "direct-etf-session")
    #expect(scanned.readyResumeGatewayURL == "wss://resume.discord.gg")

    let dataOffset = try #require(scanned.dataOffset)
    let slice = ETFDispatchSlice(data: encoded, termOffset: dataOffset)
    let directDTO = try ETFDirectDecoder.decode(GatewayReadyGuildsDTO.self, from: slice)
    let astDTO = try JSONValueDecoder().decode(GatewayReadyGuildsDTO.self, from: readyObject)

    #expect(directDTO.currentUser?.id == astDTO.currentUser?.id)
    #expect(directDTO.authSessionIDHash == "hash-123")
    #expect(directDTO.accountDetails?.mfaEnabled == true)
    #expect(directDTO.guilds.count == 1)
    #expect(directDTO.guilds[0].id == "100")
    #expect(directDTO.guilds[0].version == "987654321012345678")
    #expect(directDTO.guilds[0].dataMode == "full")
    #expect(directDTO.guilds[0].channels.count == 1)
    #expect(directDTO.guilds[0].channels[0].name == "general")
}

@Test func `READY partial guild updates merge onto cached guild versions`() async throws {
    let provider = DiscordRESTProvider(
        credentials: TestCredentialStore(token: "unused", handles: []),
        handle: CredentialHandle(accountID: "1"),
        session: URLSession(configuration: .ephemeral)
    )
    let fullReady: JSONValue = .object([
        "session_id": .string("s1"),
        "resume_gateway_url": .string("wss://gateway.discord.gg"),
        "user": .object(["id": .string("1"), "username": .string("tester")]),
        "guilds": .array([
            .object([
                "id": .string("100"),
                "version": .string("42"),
                "data_mode": .string("full"),
                "properties": .object(["name": .string("Alpha")]),
                "channels": .array([
                    .object(["id": .string("200"), "guild_id": .string("100"), "type": .number(0), "name": .string("general"), "position": .number(0)]),
                    .object(["id": .string("201"), "guild_id": .string("100"), "type": .number(0), "name": .string("old-room"), "position": .number(1)]),
                ]),
                "roles": .array([
                    .object(["id": .string("100"), "name": .string("@everyone"), "position": .number(0), "hoist": .bool(false)]),
                ]),
                "emojis": .array([]),
                "stickers": .array([]),
                "threads": .array([]),
                "voice_states": .array([]),
            ])
        ]),
        "private_channels": .array([]),
        "users": .array([]),
        "relationships": .array([]),
        "read_state": .object(["entries": .array([])]),
        "user_guild_settings": .object(["entries": .array([]), "partial": .bool(false)]),
    ])
    await provider.receiveGatewayDispatchForTesting(name: "READY", data: fullReady)
    #expect(await provider.cachedGuildVersionCatalog[GuildID(rawValue: 100)]?.version == "42")

    let partialReady: JSONValue = .object([
        "session_id": .string("s2"),
        "resume_gateway_url": .string("wss://gateway.discord.gg"),
        "user": .object(["id": .string("1"), "username": .string("tester")]),
        "guilds": .array([
            .object([
                "id": .string("100"),
                "version": .string("43"),
                "data_mode": .string("partial"),
                "properties": .object(["name": .string("Alpha")]),
                "partial_updates": .object([
                    "channels": .array([
                        .object(["id": .string("202"), "guild_id": .string("100"), "type": .number(0), "name": .string("new-room"), "position": .number(2)]),
                    ]),
                    "deleted_channel_ids": .array([.string("201")]),
                    "roles": .array([]),
                    "deleted_role_ids": .array([]),
                    "emojis": .array([]),
                    "deleted_emoji_ids": .array([]),
                    "stickers": .array([]),
                    "deleted_sticker_ids": .array([]),
                ]),
                "threads": .array([]),
                "voice_states": .array([]),
            ])
        ]),
        "private_channels": .array([]),
        "users": .array([]),
        "relationships": .array([]),
        "read_state": .object(["entries": .array([])]),
        "user_guild_settings": .object(["entries": .array([]), "partial": .bool(false)]),
    ])
    await provider.receiveGatewayDispatchForTesting(name: "READY", data: partialReady)

    let channels = await provider.cachedChannels[GuildID(rawValue: 100)] ?? []
    #expect(channels.map(\.name) == ["general", "new-room"])
    #expect(await provider.cachedGuildVersionCatalog[GuildID(rawValue: 100)]?.version == "43")
}

@Test func `READY diagnostics omit raw bootstrap AST while keeping summary metadata`() throws {
    let store = DiscordAPIDiagnosticStore(maximumEntries: 10, capturesPayloadDetails: true)
    store.recordGateway(
        direction: "response",
        envelope: GatewayEnvelope(
            op: 0,
            data: .object([
                "session_id": .string("secret-session"),
                "guilds": .array([.object(["id": .string("100")])]),
                "private_channels": .array([]),
                "users": .array([]),
            ]),
            sequence: 1,
            eventName: "READY"
        )
    )
    let text = try #require(String(data: store.exportData(), encoding: .utf8))
    #expect(text.contains("omitted_bootstrap_payload"))
    #expect(text.contains("\"guild_count\":1"))
    #expect(!text.contains("secret-session"))
}
