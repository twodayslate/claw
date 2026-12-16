import Foundation

enum WidgetFeed: String {
    case hottest, newest, tags
}

struct WidgetCache {
    // Extra Large without a header displays two columns of five stories.
    private static let storyLimit = 10
    private static let tagSelectionLimit = 10
    private static let tagIndex = "widget-tag-selections-v3"
    private static let tagPrefix = "tags-widget-stories-v3-"

    private let defaults: UserDefaults?
    private let key: String
    private let feed: WidgetFeed

    init(
        feed: WidgetFeed,
        tags: [String] = [],
        baseURL: URL = APIConfiguration.shared.baseURL,
        defaults: UserDefaults? = UserDefaults(suiteName: "group.com.twodayslate.claw")
    ) {
        self.defaults = defaults
        self.feed = feed
        var origin = URLComponents()
        origin.scheme = baseURL.scheme
        origin.host = baseURL.host
        origin.port = baseURL.port
        let suffix = tags.isEmpty ? "" : "-\(tags.joined(separator: ","))"
        key = "\(feed.rawValue)-widget-stories-v3-\(origin.string ?? baseURL.absoluteString)\(suffix)"
    }

    func load() -> [NewestStory]? {
        guard let data = defaults?.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode([NewestStory].self, from: data)
    }

    // Serialize index updates from overlapping timeline refreshes.
    @MainActor
    func save(_ stories: [NewestStory]) {
        guard let defaults,
              let data = try? JSONEncoder().encode(Array(stories.prefix(Self.storyLimit))) else { return }
        defaults.set(data, forKey: key)
        guard feed == .tags else { return }

        // Include selections saved before the index existed on the first refresh.
        var keys = defaults.stringArray(forKey: Self.tagIndex)
            ?? defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(Self.tagPrefix) }.sorted()
        keys.removeAll { $0 == key }
        keys.insert(key, at: 0)
        for expired in keys.dropFirst(Self.tagSelectionLimit) where expired.hasPrefix(Self.tagPrefix) {
            defaults.removeObject(forKey: expired)
        }
        defaults.set(Array(keys.prefix(Self.tagSelectionLimit)), forKey: Self.tagIndex)
    }
}
