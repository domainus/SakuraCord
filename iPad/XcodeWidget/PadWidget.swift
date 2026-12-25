import SwiftUI
import WidgetKit

@main
struct PadWidgets: WidgetBundle {
    var body: some Widget { PadMentionsWidget() }
}

/// Unread mentions and direct messages, as the app last saw them.
struct PadMentionsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "mentions", provider: PadWidgetProvider()) { entry in
            PadWidgetView(entry: entry)
                .containerBackground(.background, for: .widget)
        }
        .configurationDisplayName("Mentions")
        .description("Your unread mentions and direct messages.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

struct PadWidgetEntry: TimelineEntry {
    let date: Date
    var content: PadWidgetContent?
}

struct PadWidgetProvider: TimelineProvider {
    private static let sample = PadWidgetContent(isSignedIn: true, count: 3, conversations: [
        .init(title: "#general", detail: "My Server", count: 2, url: PadLinkURL.mentions),
        .init(title: "Friend", detail: "Direct message", count: 1, url: PadLinkURL.share),
    ])

    func placeholder(in _: Context) -> PadWidgetEntry { PadWidgetEntry(date: .now, content: Self.sample) }

    func getSnapshot(in context: Context, completion: @escaping (PadWidgetEntry) -> Void) {
        completion(PadWidgetEntry(date: .now, content: context.isPreview ? Self.sample : .load()))
    }

    /// The app asks for a new timeline whenever something changes.
    func getTimeline(in _: Context, completion: @escaping (Timeline<PadWidgetEntry>) -> Void) {
        completion(Timeline(entries: [PadWidgetEntry(date: .now, content: .load())], policy: .never))
    }
}

struct PadWidgetView: View {
    let entry: PadWidgetEntry
    @Environment(\.widgetFamily) private var family

    private static let accent = Color(red: 0.97, green: 0.31, blue: 0.62)
    private var count: Int { entry.content?.count ?? 0 }
    private var conversations: [PadWidgetContent.Conversation] { entry.content?.conversations ?? [] }

    private var status: String {
        if PadSharedFolder.url == nil { return "The store that signed SakuraCord left out its app group, so this widget can’t be filled in." }
        guard let content = entry.content, content.isSignedIn else { return "Open SakuraCord and log in." }
        return content.count == 0 ? "You’re all caught up" : "\(count) unread"
    }

    var body: some View {
        switch family {
        case .accessoryInline:
            Label(status, systemImage: "at").widgetURL(PadLinkURL.mentions)
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                VStack(spacing: 0) {
                    Image(systemName: "at").font(.caption.weight(.semibold))
                    Text(count, format: .number).font(.title2.weight(.semibold)).minimumScaleFactor(0.5)
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(status)
            .widgetURL(PadLinkURL.mentions)
        case .accessoryRectangular:
            VStack(alignment: .leading) {
                Label(status, systemImage: "at").font(.headline).widgetAccentable()
                ForEach(conversations.prefix(2)) { Text($0.title).lineLimit(1) }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .widgetURL(PadLinkURL.mentions)
        case .systemSmall: small
        default: list(rows: family == .systemLarge ? 6 : 2)
        }
    }

    private var small: some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: "at").font(.title3.weight(.semibold)).foregroundStyle(Self.accent).widgetAccentable()
            Spacer(minLength: 0)
            if count > 0 {
                Text(count, format: .number).font(.system(size: 40, weight: .bold, design: .rounded))
                    .minimumScaleFactor(0.6).contentTransition(.numericText())
            }
            Text(count > 0 ? (conversations.first?.title ?? "unread") : status)
                .font(.footnote).foregroundStyle(.secondary).lineLimit(count > 0 ? 1 : 5).minimumScaleFactor(0.7)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(status)
        .widgetURL(conversations.count == 1 ? conversations[0].url : PadLinkURL.mentions)
    }

    private func list(rows: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Link(destination: PadLinkURL.mentions) {
                HStack(spacing: 6) {
                    Image(systemName: "at").foregroundStyle(Self.accent).widgetAccentable()
                    Text(count > 0 ? status : "Mentions")
                }
                .font(.headline)
            }
            if conversations.isEmpty {
                Text(count > 0 ? "Open SakuraCord to see them." : status).font(.callout).foregroundStyle(.secondary)
            }
            ForEach(conversations.prefix(rows)) { conversation in
                Link(destination: conversation.url) {
                    HStack {
                        VStack(alignment: .leading, spacing: 0) {
                            Text(conversation.title).font(.subheadline.weight(.medium)).lineLimit(1)
                            Text(conversation.detail).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Text(conversation.count, format: .number).font(.caption.weight(.bold)).foregroundStyle(.white)
                            .padding(.horizontal, 7).padding(.vertical, 2).background(Self.accent, in: .capsule)
                    }
                }
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}
