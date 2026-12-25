import AppKitShim
import DiscordProtocol
import SakuraCordModels
import SwiftUI
import UIKit
import UniformTypeIdentifiers

/// Chooses where something shared from another app goes. It lands in that conversation's
/// message box, where a comment can be added before sending.
struct PadShareSheet: View {
    let model: AppModel
    let item: PadSharedItem?
    let text: String
    let files: [URL]

    @State private var index: ConversationDestinationSearchPolicy.Index?
    @State private var results: [ConversationDestination] = []
    @State private var query = ""
    @State private var error: String?
    @Environment(\.dismiss) private var dismiss

    private static var isPresented = false

    static func present(model: AppModel, fromClipboard: Bool) {
        guard !isPresented else { return }
        if fromClipboard {
            // The extension had no folder to share, so what it copied is pasted instead.
            let text = UIPasteboard.general.hasStrings ? UIPasteboard.general.string ?? "" : ""
            let providers = PadPasteboardAttachments.providers()
            guard !providers.isEmpty else { return present(model: model, item: nil, text: text, files: []) }
            PadPasteboardAttachments.receive(providers) { present(model: model, item: nil, text: text, files: $0.urls) }
        } else if let item = PadSharedItem.takeNewest() {
            present(model: model, item: item, text: item.text, files: item.files)
        }
    }

    private static func present(model: AppModel, item: PadSharedItem?, text: String, files: [URL]) {
        guard !text.isEmpty || !files.isEmpty else {
            item?.remove()
            return
        }
        isPresented = true
        PadSheets.present {
            PadShareSheet(model: model, item: item, text: text, files: files)
                .onDisappear {
                    isPresented = false
                    item?.remove()
                }
        }
    }

    private var summary: String {
        guard let first = files.first else { return text }
        return files.count == 1 ? first.lastPathComponent : "\(files.count) files"
    }

    var body: some View {
        List {
            Section {
                Label {
                    Text(summary).lineLimit(2)
                } icon: {
                    if files.count == 1, let image = files.first.flatMap(Self.thumbnail) {
                        Image(uiImage: image).resizable().scaledToFill().frame(width: 32, height: 32)
                            .clipShape(.rect(cornerRadius: 6))
                    } else {
                        Image(systemName: files.isEmpty ? "text.quote" : "paperclip")
                    }
                }
                .font(.callout)
            }
            if let error { Section { Text(error).foregroundStyle(.red) } }
            Section("Send to") {
                ForEach(results) { destination in
                    Button { choose(destination) } label: {
                        HStack(spacing: 12) {
                            ConversationDestinationAvatar(destination: destination)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(destination.title).foregroundStyle(.primary).lineLimit(1)
                                let detail = destination.unavailableReason ?? destination.detail
                                if !detail.isEmpty { Text(detail).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .disabled(destination.unavailableReason != nil)
                }
            }
        }
        .overlay {
            if index == nil { ProgressView() } else if results.isEmpty { ContentUnavailableView.search(text: query) }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search channels and people")
        .navigationTitle("Share")
        .toolbarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel", systemImage: "xmark") { dismiss() } }
        }
        .task(id: model.destinationSearchSourceRevision) {
            index = await ConversationDestinationSearchIndexCache.shared.prepare(for: model, priority: .userInitiated) ?? index
            search()
        }
        .onChange(of: query) { search() }
    }

    private func search() {
        results = index?.results(
            query: query, recentChannelIDs: model.conversationDestinationHistory, pinnedDestinationIDs: [], originChannelID: nil
        ) ?? []
    }

    private static func thumbnail(of url: URL) -> UIImage? {
        guard UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true,
              let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 96,
              ] as CFDictionary)
        else { return nil }
        return UIImage(cgImage: image)
    }

    private func choose(_ destination: ConversationDestination) {
        // Taken before the sheet closes, which removes what is left of the item.
        do {
            let batch = try Self.takeFiles(files)
            dismiss()
            Task { await Self.deliver(text: text, batch: batch, to: destination, in: model) }
        } catch {
            self.error = "The files couldn’t be read. Share them again."
        }
    }

    private static func takeFiles(_ files: [URL]) throws -> ComposerPromisedFileBatch? {
        guard !files.isEmpty else { return nil }
        let directory = try ComposerPromisedFileStorage.makeReceivingDirectory()
        var urls: [URL] = []
        for file in files {
            var target = directory.appending(path: file.lastPathComponent)
            if urls.contains(target) { target = directory.appending(path: "\(urls.count + 1) \(file.lastPathComponent)") }
            try FileManager.default.moveItem(at: file, to: target)
            urls.append(PadPasteboardAttachments.webReadable(target))
        }
        return ComposerPromisedFileBatch(directory: directory, urls: urls)
    }

    private static func deliver(
        text: String, batch: ComposerPromisedFileBatch?, to destination: ConversationDestination, in model: AppModel
    ) async {
        do {
            let channelID: ChannelID
            if let known = destination.resolvedChannelID {
                channelID = known
            } else if let userID = destination.userID {
                let channel = try await model.accountSession().provider.ensurePrivateChannel(for: userID)
                model.mergeOpenedPrivateChannel(channel)
                channelID = channel.id
            } else { return }
            model.navigate(to: destination.guild?.id, linkedChannelID: channelID)
            guard let composer = await composer(for: channelID, in: model) else {
                throw ChatProviderError.invalidRequest("That conversation couldn’t be opened. Share it again.")
            }
            if !text.isEmpty {
                let typed = model.draft(in: composer)
                let draft = typed.isEmpty ? await model.storedDraft(in: channelID, account: model.accountSession()) : typed
                model.updateDraft(draft.isEmpty ? text : draft + "\n" + text, in: composer)
            }
            if let batch, await !model.addPromisedComposerAttachments(batch, to: composer) {
                throw ChatProviderError.invalidRequest("You can’t attach files in \(destination.title).")
            }
        } catch {
            batch?.discard()
            model.errorMessage = error.localizedDescription
        }
    }

    private static func composer(for channelID: ChannelID, in model: AppModel) async -> MessageComposerDestination? {
        for _ in 0 ..< 100 {
            if model.openThread?.id == channelID { return .thread }
            if model.selectedChannelID == channelID { return .channel }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }
}
