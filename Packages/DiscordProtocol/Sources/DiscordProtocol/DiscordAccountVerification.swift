import Foundation

/// How the person can prove it is them. Passkeys belong to Discord's own apps, so they aren't here.
public enum AccountVerificationMethod: String, CaseIterable, Sendable {
    case totp, sms, backup, password
}

/// Discord wants proof that it is the account's owner before a sensitive action.
/// It arrives as a 401, but the session is still good.
public struct AccountVerificationChallenge: LocalizedError, Equatable, Sendable {
    static let discordCode = 60003

    public let ticket: String
    public let methods: [AccountVerificationMethod]

    public init(ticket: String, methods: [AccountVerificationMethod]) {
        self.ticket = ticket
        self.methods = methods
    }

    init(data: Data) {
        let mfa = (try? JSONDecoder().decode(Body.self, from: data))?.mfa
        ticket = mfa?.ticket ?? ""
        methods = (mfa?.methods ?? []).compactMap { AccountVerificationMethod(rawValue: $0.type) }
    }

    public var errorDescription: String? { "Discord needs extra verification for this. Do it in Discord’s own app." }

    private struct Body: Decodable {
        struct MFA: Decodable {
            struct Method: Decodable { let type: String }
            let ticket: String
            let methods: [Method]
        }

        let mfa: MFA
    }
}

public extension DiscordRESTProvider {
    /// Answers a challenge. The returned token goes with the action's next attempt.
    func verifyAccount(ticket: String, method: AccountVerificationMethod, answer: String) async throws -> String {
        let response: VerificationDTO = try await request(
            "/mfa/finish", method: "POST",
            body: ["ticket": .string(ticket), "mfa_type": .string(method.rawValue), "data": .string(answer)],
            mapFailure: { status, code in
                switch status {
                case 400 where code != nil: ChatProviderError.invalidRequest("That wasn’t accepted. Check it and try again.")
                case 401: ChatProviderError.invalidRequest("Discord stopped waiting for this. Start again.")
                default: nil
                }
            }
        )
        return response.token
    }

    func sendVerificationText(ticket: String) async throws {
        try await requestEmpty("/auth/mfa/sms/send", method: "POST", body: ["ticket": .string(ticket)])
    }
}

private struct VerificationDTO: Decodable { let token: String }
