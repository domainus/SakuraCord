import AppKitShim
import Foundation
import Photos

/// This build's own project page. Its bugs are not the macOS project's to triage.
nonisolated enum PadLinks {
    static let project = "https://github.com/domainus/sakuracord-ios"

    @MainActor static func openProject() { NSWorkspace.shared.open(URL(string: project)!) }
    @MainActor static func openNewIssue() { NSWorkspace.shared.open(URL(string: project + "/issues/new/choose")!) }
}

extension RichMediaItem {
    var isImage: Bool { if case .image = kind { true } else { false } }

    var isPhotoOrVideo: Bool {
        switch kind {
        case .image, .video: canSave
        default: false
        }
    }
}

/// Saves a photo or video to the photo library, which has no equivalent on a Mac.
enum PadPhotos {
    private enum Failure: LocalizedError {
        case notAllowed
        var errorDescription: String? { "Allow SakuraCord to add photos in Settings, then save again." }
    }

    static func save(_ item: RichMediaItem) async throws -> URL {
        guard await PHPhotoLibrary.requestAuthorization(for: .addOnly) == .authorized else { throw Failure.notAllowed }
        let name = MediaViewerFilePolicy.suggestedFilename(title: item.title, sourceURL: item.url, contentType: item.contentType)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent(name)
        try await MediaViewerActionService.copyMedia(from: MediaViewerActionService.resolveRemoteURL?(item.url) ?? item.url, to: file)
        let type: PHAssetResourceType = item.kind == .video ? .video : .photo
        try await addToLibrary(file, as: type)
        return file
    }

    private nonisolated static func addToLibrary(_ file: URL, as type: PHAssetResourceType) async throws {
        try await PHPhotoLibrary.shared().performChanges {
            PHAssetCreationRequest.forAsset().addResource(with: type, fileURL: file, options: nil)
        }
    }
}
