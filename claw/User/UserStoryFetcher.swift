import Foundation

@MainActor
final class UserStoryFetcher: GenericArrayFetcher<NewestStory> {
    private final class WeakReference {
        weak var value: UserStoryFetcher?

        init(_ value: UserStoryFetcher) { self.value = value }
    }

    private static var liveFetchers = [WeakReference]()
    private static let storiesPerPage = 25

    let username: String
    private var canLoadMore = true
    private let pageLoader: LobstersPageLoader

    init(username: String, pageLoader: LobstersPageLoader = .shared) {
        self.username = username
        self.pageLoader = pageLoader
        super.init()
        Self.liveFetchers.append(WeakReference(self))
    }

    static func confirmInteraction(_ interaction: LobstersSession.StoryInteraction, shortID: String,
                                   enabled: Bool, refreshedStory: NewestStory? = nil) {
        liveFetchers.removeAll { $0.value == nil }
        for fetcher in liveFetchers.compactMap(\.value) {
            fetcher.applyConfirmedInteraction(interaction, shortID: shortID, enabled: enabled,
                                              refreshedStory: refreshedStory)
        }
    }

    static func containsStory(shortID: String) -> Bool {
        liveFetchers.contains { $0.value?.items.contains { $0.short_id == shortID } == true }
    }

    // Profile JSON omits account state. Look up the matching HTML page for
    // a neutral Save / Unsave action, including on later pages.
    static func submissionPage(shortID: String) -> Int? {
        for fetcher in liveFetchers.compactMap(\.value) {
            if let index = fetcher.items.firstIndex(where: { $0.short_id == shortID }) {
                return index / storiesPerPage + 1
            }
        }
        return nil
    }

    func clearConfirmedInteractions() {
        items = items.map { item in
            var story = item
            story.user_upvoted = nil
            story.user_saved = nil
            story.user_hidden = nil
            return story
        }
    }

    override func load() async throws {
        guard !isLoading else {
            return
        }

        if isLoadingMore { supersedePendingLoads() }
        let generation = captureContentGeneration()
        hasAttemptedLoad = true
        isLoading = true
        defer {
            if isCurrentContentGeneration(generation) {
                isLoading = false
            }
        }

        let stories: [NewestStory]
        do {
            stories = try await fetch(page: 1)
        } catch {
            guard isCurrentContentGeneration(generation) else {
                return
            }
            if !(error is CancellationError) { loadFailed = true }
            throw error
        }
        guard isCurrentContentGeneration(generation) else {
            return
        }
        hasLoadedContent = true
        loadFailed = false
        items = stories
        canLoadMore = stories.count == Self.storiesPerPage
        page = 2
    }

    override func more(_ story: NewestStory? = nil) async throws {
        guard let story, items.last?.id == story.id, canLoadMore, !isLoading, !isLoadingMore else {
            return
        }

        let generation = captureContentGeneration()
        isLoadingMore = true
        defer {
            if isCurrentContentGeneration(generation) {
                isLoadingMore = false
            }
        }

        let stories: [NewestStory]
        do {
            stories = try await fetch(page: page)
        } catch {
            guard isCurrentContentGeneration(generation) else {
                return
            }
            throw error
        }
        guard isCurrentContentGeneration(generation) else {
            return
        }
        let existingIDs = Set(items.map(\.id))
        for story in stories where !existingIDs.contains(story.id) {
            items.append(story)
        }
        canLoadMore = stories.count == Self.storiesPerPage
        page += 1
    }

    private func fetch(page: Int) async throws -> [NewestStory] {
        let url = APIConfiguration.shared.userStoriesURL(
            username: username,
            page: page
        )
        let data = try await pageLoader.data(from: url)
        return try JSONDecoder().decode([NewestStory].self, from: data)
    }
}

// Submitted and saved stories share the same row updates while keeping separate pagination.
extension GenericArrayFetcher where T == NewestStory {
    func applyConfirmedInteraction(_ interaction: LobstersSession.StoryInteraction, shortID: String,
                                   enabled: Bool, refreshedStory: NewestStory?) {
        guard let index = items.firstIndex(where: { $0.short_id == shortID }) else { return }
        var story = items[index]
        story.applyConfirmedInteraction(interaction, enabled: enabled, refreshedStory: refreshedStory)
        // Update the loaded row without replacing pagination or navigation.
        items[index] = story
    }
}

extension NewestStory {
    mutating func applyConfirmedInteraction(_ interaction: LobstersSession.StoryInteraction,
                                            enabled: Bool, refreshedStory: NewestStory?) {
        switch interaction {
        case .vote:
            // The retained webpage adjusts its old score locally. Only a fresh
            // server read can reconcile votes made by other accounts meanwhile.
            if let refreshedStory, refreshedStory.short_id == short_id {
                score = refreshedStory.score
                score_is_hidden = refreshedStory.score_is_hidden
                score_is_unavailable = refreshedStory.score_is_unavailable
            }
            user_upvoted = enabled
        case .save:
            user_saved = enabled
        case .hide:
            user_hidden = enabled
        }
    }
}
