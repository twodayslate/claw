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

    private enum Audience: Codable, Equatable {
        case anonymous
        case unverified
        case account(String, sessionID: UUID?)

        init(cookie: StoredLobstersCookie?) {
            guard let cookie else {
                self = .anonymous
                return
            }
            guard let username = cookie.username, !username.isEmpty else {
                self = .unverified
                return
            }
            self = .account(username, sessionID: cookie.sessionID)
        }
    }

    // Keep the owner and stories in one write. Old unscoped arrays fail decoding.
    private struct Record: Codable {
        let audience: Audience
        let stories: [NewestStory]
    }

    private let audience: Audience?
    private let usesConfiguredServer: Bool
    private let tags: [String]
    private let baseURL: URL
    private let credentialStore: LobstersCredentialStore
    private let policy: LobstersStoredCredentialPolicy
    private let defaults: UserDefaults?
    private let key: String
    private let feed: WidgetFeed

    init(
        feed: WidgetFeed,
        tags: [String] = [],
        baseURL fixedURL: URL? = nil,
        credentialStore: LobstersCredentialStore = LobstersCredentialStore(),
        policy: LobstersStoredCredentialPolicy = .verifiedEntitlement,
        defaults: UserDefaults? = UserDefaults(suiteName: "group.com.twodayslate.claw")
    ) {
        self.defaults = defaults
        self.feed = feed
        let baseURL = fixedURL ?? APIConfiguration.shared.baseURL
        self.baseURL = baseURL
        self.credentialStore = credentialStore
        self.policy = policy
        self.tags = tags
        usesConfiguredServer = fixedURL == nil
        audience = try? Audience(cookie: policy.cookie(for: baseURL, in: credentialStore))
        var origin = URLComponents()
        origin.scheme = baseURL.scheme
        origin.host = baseURL.host
        origin.port = baseURL.port
        let suffix = tags.isEmpty ? "" : "-\(tags.joined(separator: ","))"
        key = "\(feed.rawValue)-widget-stories-v3-\(origin.string ?? baseURL.absoluteString)\(suffix)"
    }

    private var isCurrent: Bool {
        guard let audience, !usesConfiguredServer || APIConfiguration.shared.baseURL == baseURL else {
            return false
        }
        return (try? Audience(cookie: policy.cookie(for: baseURL, in: credentialStore))) == audience
    }

    @MainActor
    func refresh(session: URLSession? = nil) async throws -> ParsedStoryList {
        let api = APIConfiguration.shared
        let url: URL
        switch feed {
        case .hottest: url = api.hottestWebpageURL()
        case .newest: url = api.newestWebpageURL()
        case .tags: url = api.tagStoryWebpageURL(tags: tags)
        }

        // Bind the request to the exact credential we checked. The loader must
        // not pick up another account while preparing an anonymous request.
        guard let audience, api.baseURL == baseURL,
              url.scheme == baseURL.scheme, url.host == baseURL.host, url.port == baseURL.port
        else { throw CancellationError() }
        let cookie = try policy.cookie(for: url, in: credentialStore)
        guard Audience(cookie: cookie) == audience else { throw CancellationError() }
        var request = URLRequest(url: url)
        // Until the app verifies a legacy cookie's owner, show only live
        // public results and leave all persisted feeds untouched.
        if case .account = audience {
            request.setValue(cookie?.requestHeaderValue, forHTTPHeaderField: "Cookie")
        }
        let loader = LobstersPageLoader(session: session, storedCredentialPolicy: .never)
        let result: ParsedStoryList
        do {
            let page = try await loader.load(request)
            result = try await StoryListHTMLParser.parseOffMain(page.html, pageURL: page.response.url ?? url)
        } catch LobstersPageLoaderError.unsuccessfulStatusCode(404) where feed == .tags {
            // A saved tag may not exist on the selected Debug server.
            result = ParsedStoryList(stories: [], skippedStoryCount: 0)
        }
        if result.skippedStoryCount == 0 {
            save(result.stories)
        }
        guard isCurrent else { throw CancellationError() }
        return result
    }

    func load() -> [NewestStory]? {
        guard audience != .unverified, let data = defaults?.data(forKey: key),
              let record = try? JSONDecoder().decode(Record.self, from: data),
              record.audience == audience, isCurrent else { return nil }
        return record.stories
    }

    // Serialize index updates from overlapping timeline refreshes.
    @MainActor
    func save(_ stories: [NewestStory]) {
        guard let defaults, let audience, audience != .unverified else { return }
        let record = Record(audience: audience, stories: Array(stories.prefix(Self.storyLimit)))
        guard let data = try? JSONEncoder().encode(record), isCurrent else { return }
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
