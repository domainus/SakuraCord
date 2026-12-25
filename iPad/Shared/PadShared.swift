import Foundation

/// The folder the app shares with its widget and its share extension.
nonisolated enum PadSharedFolder {
    /// Stores that sign the app give the group a name of their own, which only the
    /// provisioning profile says. Nil when the app was signed without a group.
    static let url: URL? = {
        let signed = profileGroups
        // SideStore adds its own group, which every app it installs can read.
        let candidates = signed.filter { $0.contains("SakuraCord") } + ["group.io.github.domainus.SakuraCord"]
            + signed.filter { !$0.contains("SakuraCord") && !$0.contains("SideStore") && !$0.contains("AltStore") }.sorted()
        return candidates.lazy.compactMap {
            FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: $0)
        }.first
    }()

    private static var profileGroups: [String] {
        guard let url = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
              let data = try? Data(contentsOf: url),
              let start = data.range(of: Data("<?xml".utf8))?.lowerBound,
              let end = data.range(of: Data("</plist>".utf8), in: start ..< data.endIndex)?.upperBound,
              let profile = (try? PropertyListSerialization.propertyList(from: data[start ..< end], options: 0, format: nil)) as? [String: Any],
              let entitlements = profile["Entitlements"] as? [String: Any]
        else { return [] }
        return entitlements["com.apple.security.application-groups"] as? [String] ?? []
    }
}

/// Links into the app, from the widget and the share extension.
nonisolated enum PadLinkURL {
    static let scheme = "sakuracord"
    static let mentions = URL(string: "\(scheme)://mentions")!
    static let share = URL(string: "\(scheme)://share")!
    static let shareFromClipboard = URL(string: "\(scheme)://share?from=clipboard")!
}

/// What the widget shows.
nonisolated struct PadWidgetContent: Codable, Equatable {
    struct Conversation: Codable, Equatable, Identifiable {
        var title: String
        var detail: String
        var count: Int
        var url: URL
        var id: URL { url }
    }

    var isSignedIn = false
    var count = 0
    /// Names stay out of the file, not only off the screen, while the app is private.
    var isPrivate = false
    var conversations: [Conversation] = []

    private static var file: URL? { PadSharedFolder.url?.appending(path: "widget.json") }

    /// Nil when nothing is shared with the widget.
    static func load() -> Self? {
        file.flatMap { try? Data(contentsOf: $0) }.flatMap { try? JSONDecoder().decode(Self.self, from: $0) }
    }

    func save() throws {
        guard let file = Self.file else { return }
        try JSONEncoder().encode(self).write(to: file, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

/// Something shared from another app, waiting to be sent: a folder with its files and text.
nonisolated struct PadSharedItem {
    private static let textName = "text.json"
    let directory: URL

    private static var root: URL? { PadSharedFolder.url?.appending(path: "Shared", directoryHint: .isDirectory) }
    private var filesDirectory: URL { directory.appending(path: "Files", directoryHint: .isDirectory) }

    /// Nil when the app was signed without a group.
    static func make() throws -> Self? {
        guard let root else { return nil }
        let item = Self(directory: root.appending(path: UUID().uuidString, directoryHint: .isDirectory))
        try FileManager.default.createDirectory(at: item.filesDirectory, withIntermediateDirectories: true)
        return item
    }

    /// Keeps a file under its own name; a folder each lets two share one.
    func destination(named name: String) throws -> URL {
        let folder = filesDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: name.replacing("/", with: "-"))
    }

    /// Written last: an item without its text is still being copied.
    func finish(text: String) throws {
        try JSONEncoder().encode([text]).write(to: directory.appending(path: Self.textName), options: .atomic)
    }

    /// The newest item, after removing the older ones nobody sent.
    static func takeNewest() -> Self? {
        let manager = FileManager.default
        guard let root, let folders = try? manager.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey]) else { return nil }
        let date = { (url: URL) in (try? url.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast }
        let finished = folders.filter { manager.fileExists(atPath: $0.appending(path: textName).path) }
            .sorted { date($0) > date($1) }
        let abandoned = folders.filter { !finished.contains($0) && date($0) < .now.addingTimeInterval(-3600) }
        for folder in finished.dropFirst() + abandoned { try? manager.removeItem(at: folder) }
        return finished.first.map(Self.init(directory:))
    }

    var text: String {
        (try? JSONDecoder().decode([String].self, from: Data(contentsOf: directory.appending(path: Self.textName))))?.first ?? ""
    }

    var files: [URL] {
        let manager = FileManager.default
        let folders = (try? manager.contentsOfDirectory(at: filesDirectory, includingPropertiesForKeys: nil)) ?? []
        return folders.flatMap { (try? manager.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil)) ?? [] }
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }
}
