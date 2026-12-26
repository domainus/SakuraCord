import AppKitShim
import AVFoundation
import DiscordProtocol
import SakuraCordModels
import SwiftUI
import VisionKit

/// The code Discord shows on its login screen: `https://discord.com/ra/<fingerprint>`.
nonisolated enum PadSignInCode {
    static func fingerprint(in code: String) -> String? {
        guard let url = URLComponents(string: code.trimmingCharacters(in: .whitespacesAndNewlines)), url.scheme?.lowercased() == "https",
              let host = url.host?.lowercased(),
              ["discord.com", "ptb.discord.com", "canary.discord.com", "discordapp.com"].contains(host),
              url.user == nil, url.port == nil,
              let match = url.path.wholeMatch(of: /\/ra\/([A-Za-z0-9_\-]{20,128})/)
        else { return nil }
        return String(match.output.1)
    }
}

/// One attempt to sign another device in. It outlives the sheet, so an answer that
/// comes after the sheet closed still releases the other device.
@Observable
final class PadQRSignIn {
    enum Request: Equatable {
        case scan(fingerprint: String)
        case approve(handshake: String)
    }

    enum Step: Equatable {
        case scanning(notice: String?)
        case working(Request)
        case confirming(handshake: String)
        case verifying(Request, AccountVerificationChallenge)
        case done
        case failed(String)
    }

    private(set) var step = Step.scanning(notice: nil)
    @ObservationIgnored let provider: any ChatProvider
    @ObservationIgnored private var isClosed = false

    init(provider: any ChatProvider) { self.provider = provider }

    func scanned(_ code: String) {
        guard case .scanning = step else { return }
        guard let fingerprint = PadSignInCode.fingerprint(in: code) else {
            step = .scanning(notice: "This isn’t a Discord login code.")
            return
        }
        send(.scan(fingerprint: fingerprint))
    }

    func send(_ request: Request, verification: String? = nil) {
        step = .working(request)
        Task {
            do {
                switch request {
                case let .scan(fingerprint):
                    step = .confirming(handshake: try await provider.beginRemoteSignIn(fingerprint: fingerprint, verification: verification))
                case let .approve(handshake):
                    try await provider.finishRemoteSignIn(handshakeToken: handshake, verification: verification)
                    step = .done
                }
            } catch let challenge as AccountVerificationChallenge where !challenge.methods.isEmpty {
                step = .verifying(request, challenge)
            } catch {
                release()
                step = .failed(error.localizedDescription)
            }
            if isClosed { release() }
        }
    }

    func scanAgain() { step = .scanning(notice: nil) }

    func close() {
        isClosed = true
        // A request on its way answers for itself.
        if case .working = step { return }
        release()
    }

    /// Without an answer the other device would keep waiting.
    private func release() {
        let handshake: String
        switch step {
        case let .confirming(token), let .working(.approve(token)), let .verifying(.approve(token), _): handshake = token
        default: return
        }
        Task { [provider] in try? await provider.cancelRemoteSignIn(handshakeToken: handshake) }
    }
}

/// Signs another device in to this account by scanning the code on its login screen.
struct PadQRSignInSheet: View {
    let user: User

    @State private var signIn: PadQRSignIn
    @State private var cameraAllowed: Bool?
    @State private var typedCode = ""
    @Environment(\.dismiss) private var dismiss

    private init(user: User, provider: any ChatProvider) {
        self.user = user
        _signIn = State(initialValue: PadQRSignIn(provider: provider))
    }

    static func present(model: AppModel) {
        guard let user = model.currentUser else { return }
        let provider = model.accountSession().provider
        PadSheets.present { PadQRSignInSheet(user: user, provider: provider) }
    }

    var body: some View {
        Group {
            switch signIn.step {
            case let .scanning(notice): scanner(notice: notice)
            case .working(.scan): ProgressView("Checking code…")
            case .working(.approve): ProgressView("Logging in…")
            case let .confirming(handshake): confirmation(handshake: handshake)
            case let .verifying(request, challenge):
                PadAccountVerification(challenge: challenge, provider: signIn.provider) { signIn.send(request, verification: $0) }
                    .id(challenge.ticket)
            case .done:
                message("You’re Logged In", systemImage: "checkmark.circle.fill", "Your other device is now using \(user.displayName).") {
                    Button("Done") { dismiss() }.buttonStyle(.glassProminent).controlSize(.large)
                }
            case let .failed(error):
                message("Couldn’t Log In", systemImage: "exclamationmark.triangle.fill", error) {
                    Button("Scan Again") { signIn.scanAgain() }.buttonStyle(.glassProminent).controlSize(.large)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("Scan QR Code")
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } }
        }
        .sensoryFeedback(.success, trigger: signIn.step) { _, new in new == .done }
        .onDisappear { signIn.close() }
    }

    @ViewBuilder private func scanner(notice: String?) -> some View {
        VStack(spacing: 16) {
            if !DataScannerViewController.isSupported {
                ContentUnavailableView("No Camera", systemImage: "camera", description: Text("This device cannot scan codes."))
                #if DEBUG
                // Simulators have no camera.
                TextField("Code", text: $typedCode).textFieldStyle(.roundedBorder).textInputAutocapitalization(.never)
                    .onSubmit { signIn.scanned(typedCode) }
                #endif
            } else if cameraAllowed == false {
                message("Camera Access Is Off", systemImage: "camera", "Allow SakuraCord to use the camera in Settings to scan a code.") {
                    Button("Open Settings") { UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!) }
                }
            } else if cameraAllowed == true {
                Scanner(found: signIn.scanned)
                    .clipShape(.rect(cornerRadius: 24))
            } else {
                Color.clear
            }
            if let notice { Label(notice, systemImage: "exclamationmark.circle").foregroundStyle(.red) }
            Text("Open Discord’s login page on your computer and point the camera at its QR code.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .padding(20)
        .task { cameraAllowed = await AVCaptureDevice.requestAccess(for: .video) }
    }

    private func confirmation(handshake: String) -> some View {
        VStack(spacing: 20) {
            AvatarView(name: user.displayName, url: user.avatarURL, size: 88)
            VStack(spacing: 8) {
                Text("Log in on another device?").font(.title2.weight(.bold))
                Text("It gets full access to \(user.displayName) (\(user.username)).").foregroundStyle(.secondary)
            }
            Label("Only continue if this code is on your own device. If someone sent you the code, they are trying to take your account.",
                  systemImage: "exclamationmark.shield.fill")
                .font(.callout)
                .padding(16)
                .background(.orange.opacity(0.18), in: .rect(cornerRadius: 16))
            VStack(spacing: 12) {
                Button { signIn.send(.approve(handshake: handshake)) } label: { Text("Log In").frame(maxWidth: .infinity) }.buttonStyle(.glassProminent)
                Button(role: .cancel) { dismiss() } label: { Text("Cancel").frame(maxWidth: .infinity) }.buttonStyle(.glass)
            }
            .controlSize(.large)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: 420)
        .padding(24)
    }

    private func message(_ title: String, systemImage: String, _ text: String, @ViewBuilder actions: () -> some View) -> some View {
        ContentUnavailableView { Label(title, systemImage: systemImage) } description: { Text(text) } actions: { actions() }
    }

    private struct Scanner: UIViewControllerRepresentable {
        let found: (String) -> Void

        func makeCoordinator() -> Coordinator { Coordinator() }

        func makeUIViewController(context: Context) -> DataScannerViewController {
            let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])], isHighlightingEnabled: true)
            scanner.delegate = context.coordinator
            return scanner
        }

        func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
            context.coordinator.found = found
            if !scanner.isScanning { try? scanner.startScanning() }
        }

        static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator _: Coordinator) { scanner.stopScanning() }

        final class Coordinator: NSObject, DataScannerViewControllerDelegate {
            var found: ((String) -> Void)?

            func dataScanner(_: DataScannerViewController, didAdd addedItems: [RecognizedItem], allItems _: [RecognizedItem]) {
                for case let .barcode(code) in addedItems {
                    if let text = code.payloadStringValue { found?(text) }
                }
            }
        }
    }
}

/// Proves to Discord that the person holding this device owns the account.
private struct PadAccountVerification: View {
    let challenge: AccountVerificationChallenge
    let provider: any ChatProvider
    let verified: (String) -> Void

    @State private var method: AccountVerificationMethod
    @State private var answer = ""
    @State private var notice: String?
    @State private var isWorking = false
    @State private var sentText = false
    @FocusState private var isFocused: Bool

    init(challenge: AccountVerificationChallenge, provider: any ChatProvider, verified: @escaping (String) -> Void) {
        self.challenge = challenge
        self.provider = provider
        self.verified = verified
        _method = State(initialValue: challenge.methods.first ?? .totp)
    }

    var body: some View {
        Form {
            Section {
                if challenge.methods.count > 1 {
                    Picker("Verify With", selection: $method) {
                        ForEach(challenge.methods, id: \.self) { Text($0.title).tag($0) }
                    }
                }
                if method == .sms {
                    Button(sentText ? "Send Another Code" : "Send Code") {
                        perform {
                            try await provider.sendVerificationText(ticket: challenge.ticket)
                            sentText = true
                        }
                    }
                }
                field
                    .focused($isFocused)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .onSubmit(submit)
            } header: {
                Text("Discord wants to check it’s you").textCase(nil)
            } footer: {
                if let notice { Text(notice).foregroundStyle(.red) } else { Text(method.instructions) }
            }
            Button(action: submit) {
                Text("Verify").frame(maxWidth: .infinity).opacity(isWorking ? 0 : 1).overlay { if isWorking { ProgressView() } }
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .disabled(trimmedAnswer.isEmpty || isWorking)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Color.clear)
        }
        .onAppear { isFocused = true }
        .onChange(of: method) {
            answer = ""
            notice = nil
        }
    }

    @ViewBuilder private var field: some View {
        switch method {
        case .password: SecureField("Password", text: $answer).textContentType(.password)
        case .backup: TextField("Backup Code", text: $answer)
        case .totp, .sms: TextField("6-Digit Code", text: $answer).keyboardType(.numberPad).textContentType(.oneTimeCode)
        }
    }

    /// A password is sent as typed; codes are often copied with spaces or a dash.
    private var trimmedAnswer: String {
        method == .password ? answer : answer.filter { $0.isLetter || $0.isNumber }.lowercased()
    }

    private func submit() {
        guard !trimmedAnswer.isEmpty else { return }
        perform {
            do { verified(try await provider.verifyAccount(ticket: challenge.ticket, method: method, answer: trimmedAnswer)) } catch {
                // An authenticator has a new code by now, so the old one is only in the way.
                if method != .password { answer = "" }
                throw error
            }
        }
    }

    private func perform(_ action: @escaping () async throws -> Void) {
        guard !isWorking else { return }
        isWorking = true
        notice = nil
        Task {
            do { try await action() } catch { notice = error.localizedDescription }
            isWorking = false
        }
    }
}

private extension AccountVerificationMethod {
    var title: String {
        switch self {
        case .totp: "Authenticator App"
        case .sms: "Text Message"
        case .backup: "Backup Code"
        case .password: "Password"
        }
    }

    var instructions: String {
        switch self {
        case .totp: "Enter the code from your authenticator app."
        case .sms: "Enter the code sent to your phone."
        case .backup: "Enter one of your backup codes. Each works once."
        case .password: "Enter your Discord password."
        }
    }
}
