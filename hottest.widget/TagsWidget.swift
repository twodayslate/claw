import AppIntents
import SwiftUI
import WidgetKit

struct WidgetTag: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Tag"
    static let defaultQuery = WidgetTagQuery()

    let id: String
    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(id)") }
}

struct WidgetTagQuery: EntityStringQuery {
    func entities(for identifiers: [String]) async throws -> [WidgetTag] {
        // Saved selections must resolve even when the catalog is offline.
        identifiers.map(WidgetTag.init(id:))
    }

    func suggestedEntities() async throws -> [WidgetTag] {
        try await TagCatalog.shared.tags()
    }

    func entities(matching string: String) async throws -> [WidgetTag] {
        let tags = try await suggestedEntities()
        return string.isEmpty ? tags : tags.filter { $0.id.localizedCaseInsensitiveContains(string) }
    }
}

private actor TagCatalog {
    static let shared = TagCatalog()
    private var cached: (url: URL, expires: Date, tags: [WidgetTag])?

    func tags() async throws -> [WidgetTag] {
        let url = APIConfiguration.shared.tagsURL()
        if let cached, cached.url == url, cached.expires > Date.now {
            return cached.tags
        }
        let data = try await LobstersPageLoader.shared.data(from: url)
        let tags = try JSONDecoder().decode([Tag].self, from: data)
            .filter(\.active)
            .map { WidgetTag(id: $0.tag) }
            .sorted { $0.id < $1.id }
        cached = (url, Date.now.addingTimeInterval(3600), tags)
        return tags
    }
}

struct TagsConfiguration: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Choose Tags"

    @Parameter(title: "Tags")
    var tags: [WidgetTag]?

    @Parameter(title: "Custom Title")
    var customTitle: String?

    @Parameter(title: "Show Title and Icon", default: true)
    var showHeader: Bool

    @Parameter(title: "Stories", default: .one)
    var smallCount: SmallStoryCount

    @Parameter(title: "Style", default: .backgroundIcon)
    var smallStyle: SmallWidgetStyle

    static var parameterSummary: some ParameterSummary {
        When(widgetFamily: .equalTo, .systemSmall) {
            Summary {
                \.$tags
                \.$customTitle
                \.$smallCount
                \.$smallStyle
            }
        } otherwise: {
            Summary {
                \.$tags
                \.$customTitle
                \.$showHeader
            }
        }
    }

    var options: WidgetOptions {
        WidgetOptions(showHeader: showHeader, smallStyle: smallStyle, smallCount: smallCount)
    }

    var selection: [String] {
        Set((tags ?? []).map(\.id)).sorted()
    }

    var header: String? {
        guard !selection.isEmpty else { return nil }
        let title = customTitle?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return title.isEmpty ? selection.joined(separator: ", ") : title
    }
}

struct TagsProvider: AppIntentTimelineProvider {
    func placeholder(in context: Context) -> SimpleEntry {
        SimpleEntry(date: .now, stories: nil, tagTitle: "Tags")
    }

    func snapshot(for configuration: TagsConfiguration, in context: Context) async -> SimpleEntry {
        let cache = WidgetCache(feed: .tags, tags: configuration.selection)
        return SimpleEntry(date: .now, stories: cache.load(), tagTitle: configuration.header,
                           options: configuration.options)
    }

    func timeline(for configuration: TagsConfiguration, in context: Context) async -> Timeline<SimpleEntry> {
        await timeline(for: configuration)
    }

    @MainActor
    func timeline(for configuration: TagsConfiguration) async -> Timeline<SimpleEntry> {
        guard let header = configuration.header else {
            return Timeline(entries: [SimpleEntry(date: .now, stories: nil, options: configuration.options)], policy: .never)
        }
        let tags = configuration.selection
        return await WidgetCache(feed: .tags, tags: tags)
            .timeline(fetcher: TagStoryFetcher(tags: tags), tagTitle: header, options: configuration.options)
    }
}

struct TagsWidget: Widget {
    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "tags_widget", intent: TagsConfiguration.self, provider: TagsProvider()) { entry in
            StoryWidgetView(feed: .tags, entry: entry)
        }
        .configurationDisplayName("Tags")
        .description("Show Lobsters stories matching any of your chosen tags.")
        .supportedFamilies(WidgetFeed.families)
    }
}
