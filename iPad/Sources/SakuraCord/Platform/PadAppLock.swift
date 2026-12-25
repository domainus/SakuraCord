import AppKitShim
import LocalAuthentication
import SwiftUI
import UIKit

/// Keeps the app behind Face ID, Touch ID or the device passcode, and out of the app switcher.
@Observable
final class PadAppLock {
    static let shared = PadAppLock()
    static let defaultsKey = "padAppLock"

    private(set) var isLocked = isEnabled
    private(set) var error: String?
    @ObservationIgnored private var isAuthenticating = false

    static var isEnabled: Bool { UserDefaults.standard.bool(forKey: defaultsKey) }

    /// What this device unlocks with, for the setting's name.
    static var methodName: String {
        let context = LAContext()
        _ = context.canEvaluatePolicy(.deviceOwnerAuthentication, error: nil)
        return switch context.biometryType {
        case .faceID: "Face ID"
        case .touchID: "Touch ID"
        case .opticID: "Optic ID"
        default: "Passcode"
        }
    }

    func lock() {
        guard Self.isEnabled else { return }
        isLocked = true
        error = nil
    }

    func unlock() async {
        guard isLocked, !isAuthenticating else { return }
        isAuthenticating = true
        defer { isAuthenticating = false }
        do {
            try await Self.authenticate("Unlock SakuraCord")
            isLocked = false
            error = nil
        } catch LAError.passcodeNotSet {
            // Nothing is left to unlock with, and the device itself is open.
            isLocked = false
        } catch LAError.userCancel, LAError.systemCancel, LAError.appCancel {
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Turning the lock on first proves that it can be opened again.
    func setEnabled(_ enabled: Bool) async -> String? {
        do {
            try await Self.authenticate(enabled ? "Turn on App Lock" : "Turn off App Lock")
            UserDefaults.standard.set(enabled, forKey: Self.defaultsKey)
            PadShortcuts.updateAppShortcutParameters()
            return nil
        } catch LAError.userCancel, LAError.systemCancel, LAError.appCancel {
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private static func authenticate(_ reason: String) async throws {
        _ = try await LAContext().evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)
    }
}

/// Covers one window, sheets included, which takes a window above it.
struct PadAppLockCover: ViewModifier {
    let window: UIWindow?
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(PadAppLock.defaultsKey) private var isEnabled = false
    @State private var cover: UIWindow?

    private var isCovered: Bool { isEnabled && (scenePhase != .active || PadAppLock.shared.isLocked) }

    func body(content: Content) -> some View {
        content
            // The window above takes a moment to appear at launch.
            .overlay { if isCovered { Color(uiColor: .systemBackground).ignoresSafeArea() } }
            .onChange(of: isCovered, initial: true) { update() }
            .onChange(of: window) { update() }
            .task(id: scenePhase) {
                if scenePhase == .active { await PadAppLock.shared.unlock() }
            }
    }

    private func update() {
        guard isCovered, let scene = window?.windowScene else {
            cover?.isHidden = true
            cover = nil
            return
        }
        guard cover == nil else { return }
        window?.endEditing(true)
        let cover = UIWindow(windowScene: scene)
        cover.windowLevel = .alert + 1
        cover.tintColor = NSColor.ak_accentColor
        cover.rootViewController = UIHostingController(rootView: PadAppLockScreen())
        cover.isHidden = false
        self.cover = cover
    }
}

private struct PadAppLockScreen: View {
    private let lock = PadAppLock.shared

    var body: some View {
        VStack(spacing: 16) {
            Image(systemName: "lock.fill")
                .font(.system(size: 44))
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            if lock.isLocked {
                Text("SakuraCord is locked").font(.title3.weight(.semibold))
                if let error = lock.error {
                    Text(error).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
                Button("Unlock") { Task { await lock.unlock() } }
                    .buttonStyle(.glassProminent)
                    .controlSize(.large)
            }
        }
        .padding(32)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemBackground))
    }
}

/// The settings only this app has, on the Privacy page.
struct PadPrivacySection: View {
    let preferences: NotificationPreferences
    @AppStorage(PadAppLock.defaultsKey) private var locksApp = false
    @AppStorage(PadLinkCleaner.defaultsKey) private var removesTracking = true
    @State private var lockError: String?

    var body: some View {
        Section {
            Toggle("Require \(PadAppLock.methodName)", isOn: Binding(
                get: { locksApp },
                set: { enabled in Task { lockError = await PadAppLock.shared.setEnabled(enabled) } }
            ))
            Toggle("Hide messages in notifications", isOn: Binding(
                get: { preferences.previewStyle == .hidden },
                set: { preferences.previewStyle = $0 ? .hidden : .full }
            ))
            if let lockError { Text(lockError).foregroundStyle(.red) }
        } header: {
            Text("App Lock")
        } footer: {
            Text("Locks SakuraCord whenever you leave it and hides it in the app switcher. Hidden notifications only say that a message arrived. The widget shows no names while either is on.")
        }
        Section {
            Toggle("Remove tracking from links I send", isOn: $removesTracking)
        } footer: {
            Text("Takes out parts such as utm_source, fbclid and YouTube’s si, which only tell sites who shared a link.")
        }
    }
}
