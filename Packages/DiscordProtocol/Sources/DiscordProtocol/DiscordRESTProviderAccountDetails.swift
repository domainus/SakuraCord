import Foundation
import SakuraCordModels

public extension DiscordRESTProvider {
    func accountDetails() async throws -> AccountDetails {
        guard let user = currentUser, !requestSafetyCircuitIsOpen else { throw ChatProviderError.unauthenticated }
        if let currentAccountDetails, currentAccountDetails.userID == user.id {
            return currentAccountDetails
        }
        let revision = accountInformationRevision
        let response: DiscordAccountDetailsDTO = try await request("/users/@me")
        try Task.checkCancellation()
        guard currentUser?.id == user.id, revision == accountInformationRevision, !requestSafetyCircuitIsOpen else { throw CancellationError() }
        // A Gateway update received during the read remains authoritative.
        if let currentAccountDetails, currentAccountDetails.userID == user.id { return currentAccountDetails }
        guard let details = response.domain(), details.userID == user.id else {
            throw ChatProviderError.invalidRequest("Discord did not return this account's details.")
        }
        currentAccountDetails = details
        return details
    }

    func accountDevices() async throws -> [AccountDevice] {
        guard let user = currentUser, !requestSafetyCircuitIsOpen else { throw ChatProviderError.unauthenticated }
        let revision = accountInformationRevision
        let response: DiscordAccountSessionsDTO = try await request("/auth/sessions")
        try Task.checkCancellation()
        guard currentUser?.id == user.id, revision == accountInformationRevision, !requestSafetyCircuitIsOpen else { throw CancellationError() }
        return response.userSessions.map { $0.domain(currentSessionIDHash: currentAuthSessionIDHash) }
            .sorted { ($0.lastUsedAt ?? .distantPast) > ($1.lastUsedAt ?? .distantPast) }
    }

    func beginRemoteSignIn(fingerprint: String, verification: String?) async throws -> String {
        guard currentUser != nil, !requestSafetyCircuitIsOpen else { throw ChatProviderError.unauthenticated }
        let response: RemoteSignInHandshakeDTO = try await request(
            "/users/@me/remote-auth", method: "POST", body: ["fingerprint": .string(fingerprint)],
            headers: Self.verificationHeaders(verification), mapFailure: Self.remoteSignInFailure
        )
        return response.handshakeToken
    }

    func finishRemoteSignIn(handshakeToken: String, verification: String?) async throws {
        try await requestEmpty("/users/@me/remote-auth/finish", method: "POST", body: [
            "handshake_token": .string(handshakeToken), "temporary_token": .bool(false),
        ], headers: Self.verificationHeaders(verification), mapFailure: Self.remoteSignInFailure)
    }

    func cancelRemoteSignIn(handshakeToken: String) async throws {
        try await requestEmpty("/users/@me/remote-auth/cancel", method: "POST", body: ["handshake_token": .string(handshakeToken)],
                               mapFailure: Self.remoteSignInFailure)
    }

    private static func verificationHeaders(_ token: String?) -> [String: String] {
        token.map { ["X-Discord-MFA-Authorization": $0] } ?? [:]
    }

    private static func remoteSignInFailure(status: Int, discordCode: Int?) -> (any Error)? {
        switch status {
        // An unanswered security check is a 400 without a code.
        case 404,
             400 where discordCode != nil:
            ChatProviderError.invalidRequest("This code has expired. Refresh it on your other device, then scan it again.")
        case 401:
            ChatProviderError.invalidRequest("Discord turned down this login. You’re still logged in here. Scan the code with Discord’s own app instead.")
        default: nil
        }
    }
}

private struct RemoteSignInHandshakeDTO: Decodable {
    let handshakeToken: String
    enum CodingKeys: String, CodingKey { case handshakeToken = "handshake_token" }
}
