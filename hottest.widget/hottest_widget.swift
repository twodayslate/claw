import AppIntents
import WidgetKit
import SwiftUI

enum WidgetFeed: String {
    case hottest, newest, tags

    var title: LocalizedStringKey {
        switch self {
        case .hottest: "Hottest"
        case .newest: "Newest"
        case .tags: "Tags"
        }
    }

    var icon: String {
        switch self {
        case .hottest: "flame"
        case .newest: "clock"
        case .tags: "tag"
        }
    }

    var color: Color {
        switch self {
        case .hottest: .red
        case .newest: .blue
        case .tags: .purple
        }
    }
}

enum SmallWidgetStyle: String, AppEnum {
    case backgroundIcon = "backgroundIcon"
    case header = "header"
    case plain = "plain"

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Style"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .backgroundIcon: "Background Icon",
        .header: "Title and Icon",
        .plain: "Plain"
    ]
}

enum SmallStoryCount: Int, AppEnum {
    case one = 1
    case two = 2

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Stories"
    static let caseDisplayRepresentations: [Self: DisplayRepresentation] = [
        .one: "One Story",
        .two: "Two Stories"
    ]
}

struct WidgetOptions {
    var showHeader = true
    var smallStyle: SmallWidgetStyle = .backgroundIcon
    var smallCount: SmallStoryCount = .one
}

struct FeedConfiguration: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Story Feed"

    @Parameter(title: "Show Title and Icon", default: true)
    var showHeader: Bool

    @Parameter(title: "Stories", default: .one)
    var smallCount: SmallStoryCount

    @Parameter(title: "Style", default: .backgroundIcon)
    var smallStyle: SmallWidgetStyle

    static var parameterSummary: some ParameterSummary {
        When(widgetFamily: .equalTo, .systemSmall) {
            Summary {
                \.$smallCount
                \.$smallStyle
            }
        } otherwise: {
            Summary {
                \.$showHeader
            }
        }
    }

    var options: WidgetOptions {
        WidgetOptions(showHeader: showHeader, smallStyle: smallStyle, smallCount: smallCount)
    }
}

struct Provider: AppIntentTimelineProvider {
    let feed: WidgetFeed

    func snapshot(for configuration: FeedConfiguration, in context: Context) async -> SimpleEntry {
        SimpleEntry(date: .now, stories: WidgetCache(feed: feed).load(), options: configuration.options)
    }

    func timeline(for configuration: FeedConfiguration, in context: Context) async -> Timeline<SimpleEntry> {
        await timeline(for: configuration)
    }

    @MainActor
    func timeline(for configuration: FeedConfiguration) async -> Timeline<SimpleEntry> {
        let fetcher: GenericArrayFetcher<NewestStory> = feed == .hottest ? HottestFetcher() : NewestFetcher()
        return await WidgetCache(feed: feed).timeline(fetcher: fetcher, options: configuration.options)
    }

    func placeholder(in context: Context) -> SimpleEntry {
        SimpleEntry(date: .now, stories: nil)
    }
}

struct WidgetCache {
    private let suiteName = "group.com.twodayslate.claw"
    private let key: String

    init(feed: WidgetFeed, tags: [String] = []) {
        let baseURL = APIConfiguration.shared.baseURL
        var origin = URLComponents()
        origin.scheme = baseURL.scheme
        origin.host = baseURL.host
        origin.port = baseURL.port
        let suffix = tags.isEmpty ? "" : "-\(tags.joined(separator: ","))"
        key = "\(feed.rawValue)-widget-stories-v3-\(origin.string ?? baseURL.absoluteString)\(suffix)"
    }

    @MainActor
    func timeline(
        fetcher: GenericArrayFetcher<NewestStory>,
        tagTitle: String? = nil,
        options: WidgetOptions
    ) async -> Timeline<SimpleEntry> {
        var entry: SimpleEntry
        do {
            try await fetcher.load()
            let incomplete = fetcher.skippedStoryCount > 0
            if !incomplete {
                save(fetcher.items)
            }
            entry = SimpleEntry(date: Date(), stories: fetcher.items, isIncomplete: incomplete)
        } catch {
            entry = SimpleEntry(date: Date(), stories: load() ?? [], loadFailed: true)
        }
        entry.tagTitle = tagTitle
        entry.options = options
        return Timeline(entries: [entry], policy: .after(entry.date.addingTimeInterval(3600)))
    }

    func load() -> [NewestStory]? {
        guard let defaults = UserDefaults(suiteName: suiteName),
              let data = defaults.data(forKey: key) else {
            return nil
        }
        return try? JSONDecoder().decode([NewestStory].self, from: data)
    }

    func save(_ stories: [NewestStory]) {
        guard let data = try? JSONEncoder().encode(stories) else {
            return
        }
        UserDefaults(suiteName: suiteName)?.set(data, forKey: key)
    }
}

struct SimpleEntry: TimelineEntry {
    let date: Date
    let stories: [NewestStory]?
    var isIncomplete = false
    var loadFailed = false
    var tagTitle: String?
    var options = WidgetOptions()
}

struct StoryWidgetView: View {
    let feed: WidgetFeed
    let entry: SimpleEntry
    @Environment(\.widgetFamily) private var family

    private var showHeader: Bool {
        family == .systemSmall ? entry.options.smallStyle == .header : entry.options.showHeader
    }

    private var rowAlignment: Alignment {
        showHeader ? .topLeading : .leading
    }

    private var rowCount: Int {
        let extraRow = showHeader ? 0 : 1
        #if compiler(>=6.4)
        if #available(iOS 27, *), family == .systemExtraLargePortrait { return 8 + extraRow }
        #endif
        switch family {
        case .systemSmall: return entry.options.smallCount.rawValue
        case .systemMedium: return 2 + extraRow
        default: return 4 + extraRow
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if showHeader {
                HStack(spacing: 4) {
                    Image(systemName: feed.icon)
                    if let title = entry.tagTitle {
                        Text(title)
                    } else {
                        Text(feed.title)
                    }
                }
                .font(family == .systemSmall ? .caption.bold() : .subheadline.bold())
                .lineLimit(1)
                .foregroundStyle(feed.color)
                .layoutPriority(1)
                Divider()
            }

            if feed == .tags && entry.tagTitle == nil {
                Text("Edit this widget to choose tags.")
                    .font(.subheadline)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if entry.loadFailed && entry.stories?.isEmpty != false {
                Label("Stories unavailable", systemImage: "exclamationmark.triangle")
                    .font(.callout)
            } else if entry.stories?.isEmpty == true {
                WidgetEmptyStateView()
            } else if family == .systemSmall {
                Group {
                    if rowCount == 1 || entry.stories?.count == 1 {
                        SmallStoryView(story: entry.stories?.first)
                    } else {
                        StoryColumn(stories: entry.stories?.prefix(rowCount), rows: rowCount, rowAlignment: .leading)
                    }
                }
                .background(alignment: .topLeading) {
                    if entry.options.smallStyle == .backgroundIcon {
                        Image(systemName: feed.icon)
                            .font(.system(size: 125))
                            .foregroundStyle(feed.color)
                            .opacity(0.22)
                            .offset(x: -25, y: -25)
                            .accessibilityHidden(true)
                    }
                }
            } else if family == .systemExtraLarge && (entry.stories?.count ?? 2 * rowCount) > rowCount {
                HStack(spacing: 16) {
                    StoryColumn(stories: entry.stories?.prefix(rowCount), rows: rowCount, rowAlignment: rowAlignment)
                    Divider()
                    StoryColumn(stories: entry.stories?.dropFirst(rowCount).prefix(rowCount), rows: rowCount, rowAlignment: rowAlignment)
                }
            } else {
                StoryColumn(stories: entry.stories?.prefix(rowCount), rows: rowCount, rowAlignment: rowAlignment)
            }
            if entry.isIncomplete {
                Label("Some stories unavailable", systemImage: "exclamationmark.triangle")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            } else if entry.loadFailed && entry.stories?.isEmpty == false {
                Label("Unable to refresh", systemImage: "arrow.clockwise")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .containerBackground(for: .widget) {
            Color(UIColor.systemBackground)
                .opacity(0.5)
                .ignoresSafeArea()
        }
    }
}

struct SmallStoryView: View {
    let story: NewestStory?

    var body: some View {
        let content = story ?? .placeholder
        VStack(alignment: .leading, spacing: 4) {
            Spacer(minLength: 0)
            Text(content.title)
                .font(.subheadline)
                .frame(maxWidth: .infinity, alignment: .leading)
            Spacer(minLength: 0)
            HStack(spacing: 4) {
                VStack(alignment: .leading) {
                    Text(content.submitter_user).font(.caption)
                    Text(content.time_ago).font(.caption2)
                }
                Spacer(minLength: 0)
                StoryScore(score: content.displayedScore).font(.footnote)
            }
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .foregroundStyle(.secondary)
            .layoutPriority(1)
        }
        .redacted(reason: story == nil ? .placeholder : [])
        .widgetURL(story.flatMap { URL(string: "claw://open?url=\($0.short_id_url)") })
    }
}

struct StoryScore: View {
    let score: String

    var body: some View {
        HStack(spacing: 2) {
            Image(systemName: "arrow.up")
            Text(score)
        }
    }
}

struct StoryColumn: View {
    let stories: ArraySlice<NewestStory>?
    let rows: Int
    let rowAlignment: Alignment

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let stories {
                ForEach(stories) { story in
                    StoryRow(story: story)
                        .frame(maxHeight: .infinity, alignment: rowAlignment)
                }
            } else {
                ForEach(0..<rows, id: \.self) { _ in
                    StoryRow(story: nil)
                        .frame(maxHeight: .infinity, alignment: rowAlignment)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct WidgetEmptyStateView: View {
    var body: some View {
        VStack {
            Spacer(minLength: 0)
            Text("No stories available")
                .font(.caption)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: .infinity)
            Spacer(minLength: 0)
        }
    }
}

struct StoryRow: View {
    let story: NewestStory?

    var body: some View {
        if let story, let destination = URL(string: "claw://open?url=\(story.short_id_url)") {
            Link(destination: destination) {
                StoryRowContent(story: story)
            }
            .buttonStyle(.plain)
        } else {
            StoryRowContent(story: .placeholder)
                .redacted(reason: .placeholder)
        }
    }
}

struct StoryRowContent: View {
    let story: NewestStory

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(story.title)
                .font(.subheadline)
                .lineLimit(2)
                .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: 4) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 4) {
                        Text("via \(story.submitter_user)")
                        Text(story.time_ago)
                    }
                    Text(story.time_ago)
                }
                Spacer(minLength: 0)
                StoryScore(score: story.displayedScore)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .layoutPriority(1)
        }
    }
}

extension WidgetFeed {
    static var families: [WidgetFamily] {
        var sizes: [WidgetFamily] = [.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge]
        #if compiler(>=6.4)
        if #available(iOS 27, *) { sizes.append(.systemExtraLargePortrait) }
        #endif
        return sizes
    }

    @MainActor
    var configuration: some WidgetConfiguration {
        let feed = self
        return AppIntentConfiguration(
            kind: "\(feed.rawValue)_widget",
            intent: FeedConfiguration.self,
            provider: Provider(feed: feed)
        ) { entry in
            StoryWidgetView(feed: feed, entry: entry)
        }
        .configurationDisplayName(feed.title)
        .description(feed == .hottest ? "The hottest stories from Lobsters" : "The newest stories from Lobsters")
        .supportedFamilies(Self.families)
    }
}

struct HottestWidget: Widget {
    var body: some WidgetConfiguration { WidgetFeed.hottest.configuration }
}

struct NewestWidget: Widget {
    var body: some WidgetConfiguration { WidgetFeed.newest.configuration }
}

@main
struct ClawWidgets: WidgetBundle {
    var body: some Widget {
        HottestWidget()
        NewestWidget()
        TagsWidget()
    }
}

struct StoryWidgetPreviews: PreviewProvider {
    static var previews: some View {
        let stories = (1...8).map { index in
            var story = NewestStory.placeholder
            story.short_id = String(index)
            story.title = "Story \(index) about building software for mobile devices"
            return story
        }
        ForEach(WidgetFeed.families, id: \.self) { family in
            StoryWidgetView(feed: .tags, entry: SimpleEntry(date: Date(), stories: stories, tagTitle: "ios, swift"))
                .previewContext(WidgetPreviewContext(family: family))
            StoryWidgetView(feed: .hottest, entry: SimpleEntry(date: Date(), stories: stories))
                .previewContext(WidgetPreviewContext(family: family))
            StoryWidgetView(feed: .hottest, entry: SimpleEntry(date: Date(), stories: []))
                .previewContext(WidgetPreviewContext(family: family))
            StoryWidgetView(feed: .newest, entry: SimpleEntry(date: Date(), stories: stories))
                .environment(\.colorScheme, .dark)
                .previewContext(WidgetPreviewContext(family: family))
        }
    }
}
