import Foundation

/// Takes tracking parameters off links in a message being sent. They tell the site who
/// shared the link and with whom; the link works the same without them.
nonisolated enum PadLinkCleaner {
    static let defaultsKey = "padRemovesLinkTracking"

    static var isEnabled: Bool { UserDefaults.standard.object(forKey: defaultsKey) as? Bool ?? true }

    private static let everywhere: Set<String> = [
        "fbclid", "gclid", "gbraid", "wbraid", "dclid", "msclkid", "ttclid", "twclid", "yclid", "igshid", "mc_eid", "_hsenc", "_hsmi",
    ]
    /// Short names that mean something else on other sites.
    private static let bySite: [String: Set<String>] = [
        "youtube.com": ["si", "pp"], "youtu.be": ["si"], "spotify.com": ["si"], "instagram.com": ["igsh"],
        "x.com": ["s", "t"], "twitter.com": ["s", "t"], "tiktok.com": ["_r", "_t"], "reddit.com": ["share_id"],
    ]

    static func outgoing(_ text: String) -> String { isEnabled ? clean(text) : text }

    static func clean(_ text: String) -> String {
        guard text.contains("?") else { return text }
        // Code is sent exactly as written.
        let code = text.ranges(of: /```(?s:.*?)```|`[^`\n]*`/)
        var result = text
        for match in text.matches(of: /https?:\/\/[^\s<>]+\?[^\s<>]+/).reversed()
        where !code.contains(where: { $0.overlaps(match.range) }) {
            result.replaceSubrange(match.range, with: cleanLink(match.output))
        }
        return result
    }

    /// Works on the text itself, so everything it keeps stays as it was typed.
    private static func cleanLink(_ link: Substring) -> String {
        guard let question = link.firstIndex(of: "?") else { return String(link) }
        let host = link.dropFirst(link.hasPrefix("https") ? 8 : 7).prefix { !"/?#:".contains($0) }.lowercased()
        let site = bySite.first { host == $0.key || host.hasSuffix("." + $0.key) }?.value ?? []
        let rest = link[link.index(after: question)...]
        // A fragment, or punctuation that closes a Markdown link, follows the parameters.
        let end = rest.firstIndex { "#)|*".contains($0) } ?? rest.endIndex
        let parameters = rest[..<end].split(separator: "&", omittingEmptySubsequences: false)
        let kept = parameters.filter { parameter in
            let name = parameter.prefix { $0 != "=" }.lowercased()
            return !(name.hasPrefix("utm_") || everywhere.contains(name) || site.contains(name))
        }
        guard kept.count < parameters.count else { return String(link) }
        return link[..<question] + (kept.isEmpty ? "" : "?" + kept.joined(separator: "&")) + rest[end...]
    }
}
