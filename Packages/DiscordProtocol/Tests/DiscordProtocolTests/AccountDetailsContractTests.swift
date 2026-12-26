@testable import DiscordProtocol
import Foundation
import SakuraCordModels
import Testing

@Suite(.serialized)
struct AccountDetailsContractTests {
    @Test func `private account updates preserve omitted fields and clear explicit nulls`() throws {
        let decoder = JSONDecoder()
        let original = try #require(decoder.decode(DiscordAccountDetailsDTO.self, from: Data(
            #"{"id":"1","username":"nova","email":"nova@example.com","phone":"+12025550123","mfa_enabled":true}"#.utf8
        )).domain())
        let sparse = try decoder.decode(DiscordAccountDetailsDTO.self, from: Data(#"{"id":"1","username":"new-name"}"#.utf8))
        let updated = try #require(sparse.domain(merging: original))
        #expect(updated.username == "new-name")
        #expect(updated.email == original.email && updated.phoneNumber == original.phoneNumber)
        #expect(updated.isMFAEnabled)
        let cleared = try decoder.decode(DiscordAccountDetailsDTO.self, from: Data(#"{"id":"1","email":null,"phone":null,"mfa_enabled":false}"#.utf8))
        #expect(cleared.domain(merging: updated)?.email == nil)
        #expect(cleared.domain(merging: updated)?.phoneNumber == nil)
        #expect(cleared.domain(merging: updated)?.isMFAEnabled == false)
        let foreign = try decoder.decode(DiscordAccountDetailsDTO.self, from: Data(#"{"id":"2","username":"other"}"#.utf8))
        #expect(foreign.domain(merging: original) == nil)
        #expect(sparse.domain() == nil)
    }

    @Test(arguments: [true, false])
    func `account reads reuse READY and follow observed device contract without mutations`(completeReady: Bool) async throws {
        let capture = RequestRecorder(AccountReadURLProtocol.captured)
        let provider = stubbedProvider(AccountReadURLProtocol.self, token: capture.id)
        let privateFields = completeReady ? #","email":"nova@example.com","phone":null,"mfa_enabled":true"# : ""
        let ready = try JSONDecoder().decode(JSONValue.self, from: Data("""
        {"user":{"id":"1","username":"nova"\(privateFields)},
         "auth_session_id_hash":"current","guilds":[],"private_channels":[],"users":[]}
        """.utf8))
        await provider.receiveGatewayDispatchForTesting(name: "READY", data: ready)
        let details = try await provider.accountDetails()
        #expect(details.username == "nova" && details.isMFAEnabled)
        #expect(details.phoneNumber == nil)
        #expect(capture.requests.count == (completeReady ? 0 : 1))

        let devices = try await provider.accountDevices()
        #expect(devices.map(\.id) == ["current", "older"])
        #expect(devices.first?.isCurrentSession == true)
        #expect(devices.last?.isCurrentSession == false)
        #expect(devices.last?.location == "192.0.2.1")
        #expect(devices.first?.lastUsedAt != nil)
        let requests = capture.requests
        #expect(requests.map(\.path) == (completeReady
            ? ["/api/v9/auth/sessions"]
            : ["/api/v9/users/@me", "/api/v9/auth/sessions"]))
        #expect(requests.allSatisfy { $0.method == "GET" && $0.url?.query == nil && $0.httpBody == nil })

        await provider.receiveGatewayDispatchForTesting(name: "USER_UPDATE", data: .object([
            "id": .string("1"), "email": .null, "mfa_enabled": .bool(false),
        ]))
        let updated = try await provider.accountDetails()
        #expect(updated.email == nil && !updated.isMFAEnabled)
        #expect(updated.username == "nova")
        await provider.disconnect()
        await #expect(throws: ChatProviderError.self) { try await provider.accountDetails() }
    }

    @Test func `answering a scanned sign-in code posts the handshake it was given`() async throws {
        let capture = RequestRecorder(RemoteSignInURLProtocol.captured)
        let provider = stubbedProvider(RemoteSignInURLProtocol.self, token: capture.id)
        await #expect(throws: ChatProviderError.unauthenticated) { try await provider.beginRemoteSignIn(fingerprint: "code", verification: nil) }
        await provider.receiveGatewayDispatchForTesting(name: "READY", data: try JSONDecoder().decode(JSONValue.self, from: Data(
            #"{"user":{"id":"1","username":"nova"},"guilds":[],"private_channels":[],"users":[]}"#.utf8
        )))
        #expect(try await provider.beginRemoteSignIn(fingerprint: "code", verification: nil) == "handshake")
        try await provider.finishRemoteSignIn(handshakeToken: "handshake", verification: nil)
        try await provider.cancelRemoteSignIn(handshakeToken: "handshake")
        #expect(capture.requests.map(\.path) == ["", "/finish", "/cancel"].map { "/api/v9/users/@me/remote-auth" + $0 })
        #expect(capture.requests.allSatisfy { $0.method == "POST" })
        await provider.disconnect()
    }
}

/// Discord answers "prove it's you" and "not this login" with a 401 too. Taking those
/// for a dead session logged people out of the app for scanning a code.
struct RemoteSignInRefusalTests {
    @Test func `being asked to verify keeps the session and the answer goes with the retry`() async throws {
        let capture = RequestRecorder(RefusedSignInURLProtocol.captured)
        let provider = try await signedInProvider(capture.id)
        await #expect(throws: AccountVerificationChallenge(ticket: "mfa-ticket", methods: [.totp, .backup])) {
            try await provider.finishRemoteSignIn(handshakeToken: "verify", verification: nil)
        }
        #expect(await !provider.requestSafetyCircuitIsOpen)
        await #expect(throws: ChatProviderError.self) { try await provider.verifyAccount(ticket: "mfa-ticket", method: .totp, answer: "000000") }
        let token = try await provider.verifyAccount(ticket: "mfa-ticket", method: .totp, answer: "123456")
        try await provider.finishRemoteSignIn(handshakeToken: "verify", verification: token)
        #expect(capture.requests.last?.value(forHTTPHeaderField: "X-Discord-MFA-Authorization") == "verified")
        #expect(await !provider.requestSafetyCircuitIsOpen)
        await provider.disconnect()
    }

    @Test(arguments: [true, false])
    func `a bare 401 ends the session only when the session itself is refused`(isLive: Bool) async throws {
        let capture = RequestRecorder(RefusedSignInURLProtocol.captured)
        let provider = try await signedInProvider(capture.id + (isLive ? "" : "-dead"))
        let error = await #expect(throws: ChatProviderError.self) {
            try await provider.finishRemoteSignIn(handshakeToken: "refuse", verification: nil)
        }
        #expect((error == .unauthenticated) == !isLive)
        #expect(await provider.requestSafetyCircuitIsOpen == !isLive)
        await provider.disconnect()
    }

    private func signedInProvider(_ token: String) async throws -> DiscordRESTProvider {
        let provider = stubbedProvider(RefusedSignInURLProtocol.self, token: token)
        await provider.receiveGatewayDispatchForTesting(name: "READY", data: try JSONDecoder().decode(JSONValue.self, from: Data(
            #"{"user":{"id":"1","username":"nova"},"guilds":[],"private_channels":[],"users":[]}"#.utf8
        )))
        return provider
    }
}

private final class RefusedSignInURLProtocol: URLProtocol, @unchecked Sendable {
    static let captured = Notification.Name("RefusedSignInCapturedRequest")
    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        NotificationCenter.default.post(name: Self.captured, object: request)
        let body = request.httpBodyStream.map { stream in
            stream.open()
            defer { stream.close() }
            var bytes = [UInt8](repeating: 0, count: 4096)
            let count = stream.read(&bytes, maxLength: bytes.count)
            return String(decoding: bytes.prefix(max(0, count)), as: UTF8.self)
        } ?? ""
        let isDead = request.value(forHTTPHeaderField: "Authorization")?.hasSuffix("-dead") == true
        switch request.url?.lastPathComponent {
        case "@me" where !isDead: respond(status: 200, body: #"{"id":"1","username":"nova"}"#)
        case "finish" where request.url?.path.hasSuffix("/mfa/finish") == true:
            body.contains("123456") ? respond(status: 200, body: #"{"token":"verified"}"#)
                : respond(status: 400, body: #"{"message":"Invalid two-factor code","code":60008}"#)
        case "finish" where request.value(forHTTPHeaderField: "X-Discord-MFA-Authorization") == "verified": respond(status: 204, body: "")
        case "finish" where body.contains("verify"):
            respond(status: 401, body: """
            {"message":"Two factor is required for this operation","code":60003,"mfa":{"ticket":"mfa-ticket",
             "methods":[{"type":"webauthn","challenge":"{}"},{"type":"totp","backup_codes_allowed":true},{"type":"backup"}]}}
            """)
        default: respond(status: 401, body: #"{"message":"401: Unauthorized","code":0}"#)
        }
    }

    override func stopLoading() {}
}

private final class RemoteSignInURLProtocol: URLProtocol, @unchecked Sendable {
    static let captured = Notification.Name("RemoteSignInCapturedRequest")
    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        NotificationCenter.default.post(name: Self.captured, object: request)
        let begins = request.url?.lastPathComponent == "remote-auth"
        respond(status: begins ? 200 : 204, body: Data((begins ? #"{"handshake_token":"handshake"}"# : "").utf8))
    }

    override func stopLoading() {}
}

private final class AccountReadURLProtocol: URLProtocol, @unchecked Sendable {
    static let captured = Notification.Name("AccountReadContractCapturedRequest")
    override static func canInit(with request: URLRequest) -> Bool { true }
    override static func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        NotificationCenter.default.post(name: Self.captured, object: request)
        let body = request.url?.path == "/api/v9/users/@me"
            ? #"{"id":"1","username":"nova","email":"nova@example.com","phone":null,"mfa_enabled":true}"#
            : #"""
        {"user_sessions":[
          {"id_hash":"older","approx_last_used_time":"2026-09-17T10:00:00+00:00","client_info":{"os":"iOS","platform":"Discord iOS","ip":"192.0.2.1"}},
          {"id_hash":"current","approx_last_used_time":"2026-09-18T10:00:00.123456+00:00","client_info":{"os":"Mac OS X","platform":"Discord Client","location":"Example City"}}
        ]}
        """#
        respond(status: 200, body: Data(body.utf8))
    }

    override func stopLoading() {}
}
