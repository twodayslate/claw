import Foundation

/// Owned by one signed-in session. Private pages never enter the shared feed caches.
@MainActor
final class SavedStoriesFetcher: GenericArrayFetcher<NewestStory> {
    let username: String
    let signedInAt = Date()
    private let pageLoader: LobstersPageLoader
    @Published private(set) var revision = 0
    private(set) var failedPage: Int?
    var didLoadPage: ((SavedStoriesFetcher, [NewestStory], Date) async -> Void)?

    private struct Confirmation {
        let enabled: Bool
        let refreshedStory: NewestStory?
        let confirmedAt: Date
    }
    private var confirmations: [String: [LobstersSession.StoryInteraction: Confirmation]] = [:]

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
        guard hasLoadedContent,
              let generation = try await beginStoryPagination(after: story) else { return }
        try await fetch(page, generation: generation)
    }

    private func fetch(_ number: Int, generation: UInt? = nil) async throws {
        let generation = generation ?? captureContentGeneration()
        guard isCurrentContentGeneration(generation) else { return }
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
            let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
            let loaded = try await loadStoryPage(request, using: pageLoader, generation: generation)
            // A redirect to a public feed or login must never become a saved list.
            guard loaded.response.url == url else { throw LobstersPageLoaderError.invalidResponse }
            let result = try await StoryListHTMLParser.parseSaved(loaded.html, pageURL: url, username: username)
            try Task.checkCancellation()
            guard isCurrentContentGeneration(generation) else { return }
            let parsed = result.stories.recordingRequestStarted(at: started)
            let stories = ParsedStoryList(stories: parsed.stories.map { item in
                var story = item
                for (interaction, confirmation) in confirmations[item.id] ?? [:] {
                    if confirmation.confirmedAt >= started {
                        story.applyConfirmedInteraction(interaction, enabled: confirmation.enabled,
                                                        refreshedStory: confirmation.refreshedStory)
                    } else {
                        confirmations[item.id]?[interaction] = nil
                    }
                }
                if confirmations[item.id]?.isEmpty == true { confirmations[item.id] = nil }
                return story
            }, skippedStoryCount: parsed.skippedStoryCount)
            if number == 1 {
                replaceStoryPage(stories)
            } else {
                appendStoryPage(stories)
            }
            hasMorePages = result.hasNext
            failedPage = nil
            if result.hasNext {
                await didLoadPage?(self, stories.stories, started)
            } else {
                // Publishing the final page removes its footer. Finish its
                // bookmark verification independently of that appearance's
                // cancellation, while rejecting superseded content.
                await Task {
                    guard isCurrentContentGeneration(generation) else { return }
                    await didLoadPage?(self, stories.stories, started)
                }.value
            }
        } catch {
            guard isCurrentContentGeneration(generation) else { return }
            defer { if loadFailed { failedPage = number } }
            try handleStoryPageError(error, generation: generation)
        }
    }

    func confirmInteraction(_ interaction: LobstersSession.StoryInteraction, shortID: String,
                            enabled: Bool, refreshedStory: NewestStory?) {
        guard interaction != .save else { return }
        confirmations[shortID, default: [:]][interaction] = .init(
            enabled: enabled, refreshedStory: refreshedStory, confirmedAt: Date())
        applyConfirmedInteraction(interaction, shortID: shortID, enabled: enabled,
                                  refreshedStory: refreshedStory)
        if interaction == .vote { invalidatePagination() }
    }

    func confirm(shortID: String, saved: Bool) {
        invalidatePagination()
        if !saved { items.removeAll { $0.short_id == shortID } }
    }

    func invalidatePagination() {
        // Saves change membership; story and comment actions can change ranking.
        // Either can move unseen stories ahead of a cursor, including a page in flight.
        // Keep the displayed rows and their discussion until page one refreshes.
        supersedePendingLoads()
        hasLoadedContent = false
        failedPage = nil
        loadFailed = false
        revision += 1
    }
}
