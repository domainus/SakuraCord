import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Copies what was shared to where the app can read it, then opens the app, which asks
/// where to send it. Signing in and uploading stay in one place that way.
@objc(ShareViewController)
final class ShareViewController: UIViewController {
    private let status = ShareStatus()

    override func viewDidLoad() {
        super.viewDidLoad()
        let host = UIHostingController(rootView: ShareStatusView(status: status) { [weak self] in self?.finish() })
        addChild(host)
        host.view.frame = view.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        view.addSubview(host.view)
        host.didMove(toParent: self)
        Task { await share() }
    }

    private func share() async {
        let items = (extensionContext?.inputItems ?? []).compactMap { $0 as? NSExtensionItem }
        let providers = items.flatMap { $0.attachments ?? [] }
        do {
            let link: URL
            if let item = try PadSharedItem.make() {
                var lines: [String] = []
                for provider in providers {
                    if let line = try await receive(provider, into: item) { lines.append(line) }
                }
                guard !lines.isEmpty || !item.files.isEmpty else {
                    item.remove()
                    throw CocoaError(.fileReadUnsupportedScheme)
                }
                try item.finish(text: lines.joined(separator: "\n"))
                link = PadLinkURL.share
            } else {
                try await copyToClipboard(providers)
                link = PadLinkURL.shareFromClipboard
            }
            if await open(link) { finish() } else { status.message = .saved }
        } catch {
            status.message = .failed
        }
    }

    /// Returns text and links; files go into the item.
    private func receive(_ provider: NSItemProvider, into item: PadSharedItem) async throws -> String? {
        if let type = fileType(of: provider) {
            var original = provider.suggestedName
            if original == nil, provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                original = (try? await load(NSURL.self, from: provider) as? URL)?.lastPathComponent
            }
            let suggested = original
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                _ = provider.loadFileRepresentation(forTypeIdentifier: type.identifier) { @Sendable source, error in
                    continuation.resume(with: Result {
                        guard let source else { throw error ?? CocoaError(.fileReadUnknown) }
                        var name = suggested ?? source.lastPathComponent
                        if (name as NSString).pathExtension.isEmpty { name += "." + source.pathExtension }
                        try FileManager.default.copyItem(at: source, to: item.destination(named: name))
                    })
                }
            }
            return nil
        }
        return try await text(of: provider)
    }

    /// Photos, videos and files, but not a web link or plain text, which go in the message.
    private func fileType(of provider: NSItemProvider) -> UTType? {
        let types = provider.registeredTypeIdentifiers.compactMap { UTType($0) }
        if let media = types.first(where: { $0.conforms(to: .image) || $0.conforms(to: .audiovisualContent) }) { return media }
        let isFile = types.contains(.fileURL)
        if !isFile, types.contains(where: { $0.conforms(to: .url) || $0.conforms(to: .text) }) { return nil }
        return types.first { $0 != .fileURL && $0.conforms(to: .data) }
    }

    private func text(of provider: NSItemProvider) async throws -> String? {
        if provider.canLoadObject(ofClass: NSURL.self), provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            return (try await load(NSURL.self, from: provider) as? URL)?.absoluteString
        }
        guard provider.canLoadObject(ofClass: NSString.self) else { return nil }
        return try await load(NSString.self, from: provider) as? String
    }

    private func load(_ type: any NSItemProviderReading.Type, from provider: NSItemProvider) async throws -> any Sendable {
        try await withCheckedThrowingContinuation { continuation in
            _ = provider.loadObject(ofClass: type) { @Sendable object, error in
                let value: (any Sendable)? = (object as? URL) ?? (object as? String)
                continuation.resume(with: value.map(Result.success) ?? .failure(error ?? CocoaError(.fileReadUnknown)))
            }
        }
    }

    /// Without a shared folder the clipboard is the only way across. Extensions have little
    /// memory, so large files are refused there.
    private func copyToClipboard(_ providers: [NSItemProvider]) async throws {
        var items: [[String: Any]] = []
        var size = 0
        for provider in providers {
            if let type = fileType(of: provider) {
                let data = try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, any Error>) in
                    _ = provider.loadDataRepresentation(forTypeIdentifier: type.identifier) { @Sendable data, error in
                        continuation.resume(with: data.map(Result.success) ?? .failure(error ?? CocoaError(.fileReadUnknown)))
                    }
                }
                size += data.count
                guard size < 40_000_000 else { throw CocoaError(.fileReadTooLarge) }
                items.append([type.identifier: data])
            } else if let text = try await text(of: provider) {
                items.append([UTType.utf8PlainText.identifier: text])
            }
        }
        guard !items.isEmpty else { throw CocoaError(.fileReadUnsupportedScheme) }
        UIPasteboard.general.setItems(items, options: [.localOnly: true, .expirationDate: Date.now.addingTimeInterval(300)])
    }

    /// Extensions have no call of their own to open an app; the application is found up the responder chain.
    private func open(_ url: URL) async -> Bool {
        var responder: UIResponder? = self
        while let current = responder {
            if let application = current as? UIApplication {
                return await withCheckedContinuation { continuation in
                    application.open(url, options: [:]) { continuation.resume(returning: $0) }
                }
            }
            responder = current.next
        }
        return false
    }

    private func finish() { extensionContext?.completeRequest(returningItems: nil) }
}

@Observable
final class ShareStatus {
    enum Message { case working, saved, failed }
    var message = Message.working
}

private struct ShareStatusView: View {
    let status: ShareStatus
    let done: () -> Void

    var body: some View {
        Group {
            switch status.message {
            case .working: ProgressView("Opening SakuraCord…")
            case .saved:
                notice("Almost There", "arrow.up.forward.app", "Open SakuraCord to choose where to send this.")
            case .failed:
                notice("Can’t Share This", "exclamationmark.triangle", "SakuraCord couldn’t read what you shared. Try attaching it inside the app.")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemBackground))
    }

    private func notice(_ title: String, _ symbol: String, _ text: String) -> some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            Text(text)
        } actions: {
            Button("Done", action: done).buttonStyle(.borderedProminent)
        }
    }
}
