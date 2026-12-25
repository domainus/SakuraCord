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

/// Signs another device in to this account by scanning the code on its login screen.
struct PadQRSignInSheet: View {
    private enum Step: Equatable {
        case scanning(notice: String?)
        case connecting
        case confirming(handshake: String)
        case approving
        case done
        case failed(String)
    }

    let user: User
    let provider: any ChatProvider

    @State private var step = Step.scanning(notice: nil)
    @State private var cameraAllowed: Bool?
    @State private var typedCode = ""
    @Environment(\.dismiss) private var dismiss

    static func present(model: AppModel) {
        guard let user = model.currentUser else { return }
        let provider = model.accountSession().provider
        PadSheets.present { PadQRSignInSheet(user: user, provider: provider) }
    }

    var body: some View {
        Group {
            switch step {
            case let .scanning(notice): scanner(notice: notice)
            case .connecting: ProgressView("Checking code…")
            case let .confirming(handshake): confirmation(handshake: handshake)
            case .approving: ProgressView("Logging in…")
            case .done:
                message("You’re Logged In", systemImage: "checkmark.circle.fill", "Your other device is now using \(user.displayName).") {
                    Button("Done") { dismiss() }.buttonStyle(.glassProminent).controlSize(.large)
                }
            case let .failed(error):
                message("Couldn’t Log In", systemImage: "exclamationmark.triangle.fill", error) {
                    Button("Scan Again") { step = .scanning(notice: nil) }.buttonStyle(.glassProminent).controlSize(.large)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .navigationTitle("Scan QR Code")
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Close", systemImage: "xmark") { dismiss() } }
        }
        .sensoryFeedback(.success, trigger: step) { _, new in new == .done }
        .onDisappear {
            // Closed without an answer: the other device should not keep waiting.
            if case let .confirming(handshake) = step { cancel(handshake) }
        }
    }

    @ViewBuilder private func scanner(notice: String?) -> some View {
        VStack(spacing: 16) {
            if !DataScannerViewController.isSupported {
                ContentUnavailableView("No Camera", systemImage: "camera", description: Text("This device cannot scan codes."))
                #if DEBUG
                // Simulators have no camera.
                TextField("Code", text: $typedCode).textFieldStyle(.roundedBorder).textInputAutocapitalization(.never)
                    .onSubmit { scanned(typedCode) }
                #endif
            } else if cameraAllowed == false {
                message("Camera Access Is Off", systemImage: "camera", "Allow SakuraCord to use the camera in Settings to scan a code.") {
                    Button("Open Settings") { UIApplication.shared.open(URL(string: UIApplication.openSettingsURLString)!) }
                }
            } else if cameraAllowed == true {
                Scanner(found: scanned)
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
                Button { approve(handshake) } label: { Text("Log In").frame(maxWidth: .infinity) }.buttonStyle(.glassProminent)
                Button(role: .cancel) {
                    cancel(handshake)
                    step = .connecting
                    dismiss()
                } label: { Text("Cancel").frame(maxWidth: .infinity) }.buttonStyle(.glass)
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

    private func scanned(_ code: String) {
        guard case .scanning = step else { return }
        guard let fingerprint = PadSignInCode.fingerprint(in: code) else {
            step = .scanning(notice: "This isn’t a Discord login code.")
            return
        }
        step = .connecting
        Task {
            do { step = .confirming(handshake: try await provider.beginRemoteSignIn(fingerprint: fingerprint)) } catch { step = .failed(error.localizedDescription) }
        }
    }

    private func approve(_ handshake: String) {
        step = .approving
        Task {
            do {
                try await provider.finishRemoteSignIn(handshakeToken: handshake)
                step = .done
            } catch { step = .failed(error.localizedDescription) }
        }
    }

    private func cancel(_ handshake: String) {
        Task { [provider] in try? await provider.cancelRemoteSignIn(handshakeToken: handshake) }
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
