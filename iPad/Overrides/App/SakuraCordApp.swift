import AppKit
import SakuraCordModels
import SwiftUI
import UserNotifications

/// iOS and iPadOS entry point. The workspace is the macOS RootView; the Settings scene,
/// which they do not have, is presented as a sheet of the same SettingsView.
@main
struct SakuraCordApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: AppModel
    private let appDelegate: AppDelegate

    init() {
        #if DEBUG
        // Device launchers pass arguments more readily than environment variables.
        let arguments = ProcessInfo.processInfo.arguments
        if let flag = arguments.firstIndex(of: "--simulator-token"), arguments.indices.contains(flag + 1) {
            setenv("SAKURACORD_SIMULATOR_TOKEN", arguments[flag + 1], 1)
        }
        #endif
        _ = NSApplication.shared
        ComposerPromisedFileStorage.removeAbandonedFilesAtStartup()
        SharedMediaDataLoader.removeAbandonedDownloadsAtStartup()
        MediaViewerPreviewFile.removeAbandonedFilesAtStartup()
        DiagnosticsPreferences.restore()
        SakuraCordOnboardingStore.registerInstallation()
        appDelegate = AppDelegate()
        let notificationPreferences = NotificationPreferences()
        let appModel = AppModel(
            hasSavedAccountsAtLaunch: UserDefaultsSavedAccountStore.shared.hasSavedAccounts,
            notificationService: MacNativeNotificationService(submitRequest: { try await PadBackgroundCheck.submit($0) }),
            soundPlayer: MacAppSoundPlayer(notificationPreferences: notificationPreferences),
            notificationPreferences: notificationPreferences
        )
        appModel.inspectorVisibility = GeneralWindowRestorationStore.shared.loadInspectorVisibility()
        AppAppearanceController.shared.apply(appModel.appearanceSettings.colorScheme)
        InterfaceScale.shared.update(appModel.appearanceSettings.interfaceSize)
        FileTypeIconCache.prewarm()
        _model = State(initialValue: appModel)
        if PadBackgroundCheck.isForced {
            let appDelegate = appDelegate
            Task { await PadBackgroundCheck.run(model: appModel) { await appDelegate.startSession(for: appModel) } }
        }
        UNUserNotificationCenter.current().delegate = appDelegate.notificationCenterDelegate
        NSApp.textKeyEquivalentHandler = { [weak appModel] event in
            guard let appModel, let chord = KeyboardShortcutChord(event: event),
                  let action = KeyboardShortcutAction.allCases.first(where: {
                      KeyboardShortcutSettingsStore.shared.shortcut(for: $0) == chord
                  }),
                  appModel.keyboardShortcutActionIsEnabled(action)
            else { return false }
            appModel.performKeyboardShortcutAction(action)
            return true
        }
    }

    var body: some Scene {
        WindowGroup("SakuraCord", id: "main") {
            PadWindowRoot(primary: model, appDelegate: appDelegate)
        }
        .onChange(of: scenePhase) { _, phase in
            switch phase {
            case .background:
                PadBackgroundTime.begin { leave() }
                leave()
                PadBackgroundCheck.schedule()
                PadAppLock.shared.lock()
            case .active: PadBackgroundTime.end()
            default: break
            }
        }
        .backgroundTask(.appRefresh(PadBackgroundCheck.taskID)) {
            await PadBackgroundCheck.run(model: model) { await appDelegate.startSession(for: model) }
        }
        .commands {
            SakuraCordCommands(updateController: appDelegate.updateController, model: model)
        }
    }

    /// Runs on leaving the screen and again when the connection is about to stop.
    private func leave() {
        model.saveLaunchCacheSnapshot()
        PadWidgetFeed.update(from: model)
        PadConversationDirectory.update(from: model)
        if model.connectionState == .ready { PadBackgroundCheck.markSeen() }
    }
}

final class AppDelegate: NSObject {
    private(set) static weak var current: AppDelegate?
    let updateController = AppUpdateController()
    let notificationCenterDelegate = SakuraCordNotificationCenterDelegate()
    weak var model: AppModel?
    private var sessionStartTask: Task<Void, Never>?

    override init() {
        super.init()
        Self.current = self
    }

    func startSession(for model: AppModel) async {
        self.model = model
        if sessionStartTask == nil {
            sessionStartTask = Task { await model.start() }
        }
        await sessionStartTask?.value
    }
}

final class SakuraCordNotificationCenterDelegate: NSObject {}

extension SakuraCordNotificationCenterDelegate: UNUserNotificationCenterDelegate {
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    // The async form finishes off the main thread, where UIKit then aborts the app.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let link = NotificationDeepLink(userInfo: response.notification.request.content.userInfo)
        nonisolated(unsafe) let completionHandler = completionHandler
        Task { @MainActor in
            if let link { PadDeepLinks.shared.open(.conversation(link)) }
            completionHandler()
        }
    }
}

/// A window of its own: each has a model, so windows can show different conversations.
private struct PadWindowRoot: View {
    let primary: AppModel
    let appDelegate: AppDelegate
    @Environment(\.scenePhase) private var scenePhase
    @State private var model: AppModel?
    @State private var window: UIWindow?
    @State private var isShowingSettings = false

    var body: some View {
        Group {
            if let model { content(model) }
        }
        .background { PadWindowProbe { window = $0 } }
        .modifier(PadAppLockCover(window: window))
        .onAppear {
            if model == nil { model = PadWindowModels.claim(primary: primary) }
        }
    }

    private func content(_ model: AppModel) -> some View {
            RootView(model: model)
                .modifier(TranslationTaskHost(coordinator: model.translation.coordinator))
                .onReceive(NotificationCenter.default.publisher(for: NSLocale.currentLocaleDidChangeNotification)) { _ in
                    model.resetAllTranslations()
                }
                .focusedSceneValue(\.shortcutCommandContext, .workspace(model))
                .windowModalInputScope()
                .sheet(isPresented: $isShowingSettings) {
                    SettingsView(model: model, updateController: appDelegate.updateController)
                        .windowModalInputScope()
                        .presentationSizing(.page)
                }
                .onReceive(NotificationCenter.default.publisher(for: NSOpenSettingsAction.notification)) { _ in
                    if window == nil || window === NSApp.keyWindow { isShowingSettings = true }
                }
                .task {
                    AppAccentColorController.shared.start()
                    if model === primary {
                        appDelegate.model = model
                        await appDelegate.startSession(for: model)
                    } else {
                        await model.start()
                    }
                    await model.applyConfiguredLocalStorageLimit()
                }
                // Asked once there is something to notify about; signing in and loading don't wait for the answer.
                .task(id: model.sessionState) {
                    guard model.sessionState == .workspace else { return }
                    _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound])
                }
                .modifier(PadConnection(model: model))
                .modifier(PadLinkFollower(model: model))
                .onDisappear { PadWindowModels.release(model, primary: primary) }
                .onChange(of: scenePhase, initial: true) { _, phase in
                    model.reportApplicationActive(phase == .active)
                }
    }
}

/// The first window uses the app's model. Later ones sign in to a session of their own
/// and stay silent, so a message doesn't notify or ring once per window.
@MainActor
private enum PadWindowModels {
    private static var isPrimaryInUse = false

    static func claim(primary: AppModel) -> AppModel {
        guard isPrimaryInUse else {
            isPrimaryInUse = true
            return primary
        }
        let model = AppModel(
            hasSavedAccountsAtLaunch: UserDefaultsSavedAccountStore.shared.hasSavedAccounts,
            notificationService: NoopNativeNotificationService(),
            soundPlayer: NoopAppSoundPlayer(),
            notificationPreferences: NotificationPreferences()
        )
        model.inspectorVisibility = GeneralWindowRestorationStore.shared.loadInspectorVisibility()
        return model
    }

    static func release(_ model: AppModel, primary: AppModel) {
        if model === primary {
            isPrimaryInUse = false
        } else {
            let provider = model.accountSession().provider
            Task { await provider.disconnect() }
        }
    }
}

/// Reports the window, and keeps its size class regular: a compact split view shows one
/// column and takes the sidebar's state out of the app's hands.
private struct PadWindowProbe: UIViewRepresentable {
    let changed: (UIWindow?) -> Void

    func makeUIView(context _: Context) -> Probe { Probe() }
    func updateUIView(_ view: Probe, context _: Context) { view.changed = changed }

    final class Probe: UIView {
        var changed: ((UIWindow?) -> Void)?

        override func didMoveToWindow() {
            super.didMoveToWindow()
            // Later windows open after the accent was applied to the first.
            if let window { window.tintColor = NSColor.ak_accentColor }
            window?.rootViewController?.traitOverrides.horizontalSizeClass = .regular
            let window = window
            Task { @MainActor [weak self] in self?.changed?(window) }
        }
    }
}
