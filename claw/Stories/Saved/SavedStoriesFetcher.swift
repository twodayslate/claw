import Foundation

/// Owned by one signed-in session. Private pages never enter the shared feed caches.
@MainActor
final class SavedStoriesFetcher: GenericArrayFetcher<NewestStory> {
    let username: String
    let signedInAt = Date()
    private let pageLoader: LobstersPageLoader
    @Published private(set) var revision = 0
    private(set) var failedPage: Int?
    var didLoadPage: ((SavedStoriesFetcher, [NewestStory], Date) -> Void)?

    init(username: String, pageLoader: LobstersPageLoader = .shared) {
        self.username = username
        self.pageLoader = pageLoader
        super.init()
    }

    override func load() async throws {
        guard !isLoading else { return }
        if isLoadingMore { supersedePendingLoads() }
        try await fetch(1)
    }

    override func more(_ story: NewestStory? = nil) async throws {
        guard let story, story.id == items.last?.id, hasLoadedContent, hasMorePages,
              !isLoading, !isLoadingMore else { return }
        try await fetch(page)
    }

    private func fetch(_ number: Int) async throws {
        let generation = captureContentGeneration()
        hasAttemptedLoad = true
        isLoading = number == 1
        isLoadingMore = number > 1
        defer {
            if isCurrentContentGeneration(generation) {
                isLoading = false
                isLoadingMore = false
            }
        }

        let url = APIConfiguration.shared.savedWebpageURL(page: number)
        let started = Date()
        do {
            let loaded = try await pageLoader.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
            // A redirect to a public feed or login must never become a saved list.
            guard loaded.response.url == url else { throw LobstersPageLoaderError.invalidResponse }
            let result = try await StoryListHTMLParser.parseSaved(loaded.html, pageURL: url, username: username)
            try Task.checkCancellation()
            guard isCurrentContentGeneration(generation) else { return }
            let stories = result.stories.recordingRequestStarted(at: started)
            if number == 1 {
                replaceStoryPage(stories)
            } else {
                appendStoryPage(stories)
            }
            hasMorePages = result.hasNext
            failedPage = nil
            didLoadPage?(self, stories.stories, started)
        } catch {
            guard isCurrentContentGeneration(generation) else { return }
            if !Task.isCancelled && !(error is CancellationError) {
                failedPage = number
                loadFailed = true
            }
            throw error
        }
    }

    func confirm(shortID: String, saved: Bool) {
        // Saved is ordered by Lobsters. Adding or removing a row also shifts
        // the offsets of subsequent pages, including any request in flight.
        supersedePendingLoads()
        if !saved { items.removeAll { $0.short_id == shortID } }
        hasLoadedContent = false
        failedPage = nil
        loadFailed = false
        revision += 1
    }
}
