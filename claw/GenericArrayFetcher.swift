import Foundation
import Combine
import SwiftUI

@MainActor
class GenericArrayFetcher<T: Hashable & Codable>: ObservableObject {
    @Published var items = [T]()

    @Published var isLoadingMore = false
    private var paginationWasCancelled = false
    @Published var isReloading = false
    @Published var isLoading = false {
        didSet {
            if isLoading {
                loadWasCancelled = false
                paginationWasCancelled = false
            }
        }
    }
    private var loadWasCancelled = false
    @Published var hasAttemptedLoad = false {
        didSet { if hasAttemptedLoad { hasRequestedContent = true } }
    }
    // Survives origin invalidation so an already-open screen can be refreshed.
    private(set) var hasRequestedContent = false
    @Published var skippedStoryCount = 0
    @Published var loadFailed = false

    public internal(set) var page: Int = 1
    private var contentGeneration: UInt = 0
    var hasLoadedContent = false
    var hasMorePages = true

    /// Captures the generation associated with a network load. Subclasses must
    /// verify it before publishing results from an asynchronous request.
    func captureContentGeneration() -> UInt {
        contentGeneration
    }

    func isCurrentContentGeneration(_ generation: UInt) -> Bool {
        generation == contentGeneration
    }

    /// Starts a fresh load while making any in-flight load ineligible to
    /// publish. This is used when authentication changes the rendered webpage.
    func supersedePendingLoads() {
        contentGeneration &+= 1
        isLoading = false
        isLoadingMore = false
    }

    /// Removes content associated with a server origin while preventing its
    /// in-flight loads from publishing after the origin changes.
    func invalidateContent() {
        supersedePendingLoads()
        items.removeAll()
        skippedStoryCount = 0
        loadFailed = false
        page = 1
        hasAttemptedLoad = false
        hasLoadedContent = false
        hasMorePages = true
    }

    func loadSupersedingPendingLoads() async throws {
        supersedePendingLoads()
        try await load()
    }
    
    func loadIfEmpty() async throws {
        // Provisional cached rows do not complete the initial page load or
        // establish a pagination cursor. Retry until that load succeeds.
        guard !hasLoadedContent else { return }
        if isLoading {
            // A tab can reappear before its cancelled task clears isLoading.
            // A different waiting appearance may start the retry before we resume.
            let generation = contentGeneration
            for await _ in $isLoading.filter({ !$0 }).values {
                if !isLoading || !isCurrentContentGeneration(generation) { break }
            }
            try Task.checkCancellation()
            // A previous failure can still be visible when its retry is cancelled.
            guard isCurrentContentGeneration(generation), loadWasCancelled else { return }
        }
        try await load()
    }
    
    func reload() async throws {
        if isReloading {
            return
        }
        isReloading = true
        defer {
            isReloading = false
        }
        do {
            try await self.load()
        } catch {
            throw error
        }
    }
    
    func load() async throws {
        assert(true, "override this")
    }

    func more(_ item: T? = nil) async throws {
        assert(true, "should not call this. use the below as an example for the beginning of your function")
        guard self.items.last == item, !isLoadingMore else {
            return
        }
        isLoadingMore = true
        defer {
            isLoadingMore = false
        }
        // no-op
    }
}

// Keep feed publication consistent across Hottest, Newest, Tags, and Saved.
// Callers validate their request generation before applying a page.
extension GenericArrayFetcher where T == NewestStory {
    func loadStoryPage(_ url: URL, using loader: LobstersPageLoader,
                       generation: UInt) async throws -> LoadedLobstersPage {
        try await loadStoryPage(URLRequest(url: url), using: loader, generation: generation)
    }

    func loadStoryPage(_ request: URLRequest, using loader: LobstersPageLoader,
                       generation: UInt) async throws -> LoadedLobstersPage {
        do {
            return try await loader.load(request)
        } catch is CancellationError where !Task.isCancelled && (!hasLoadedContent || isLoadingMore)
            && isCurrentContentGeneration(generation) {
            // A visible feed or last row won't get another appearance task.
            // Retry one interrupted request through the normal throttle.
            return try await loader.load(request)
        }
    }

    /// Reserves pagination for this appearance. The caller clears isLoadingMore
    /// when its request finishes, provided this generation is still current.
    func beginStoryPagination(after story: NewestStory?) async throws -> UInt? {
        guard let story, items.last?.id == story.id, hasMorePages, !isLoading else { return nil }
        let generation = captureContentGeneration()
        if isLoadingMore {
            // A returning last row can overlap its previous task's cancellation.
            // Only take over a cancelled request for the same row and cursor.
            let requestedPage = page
            for await _ in $isLoadingMore.filter({ !$0 }).values {
                if !isLoadingMore || !isCurrentContentGeneration(generation) { break }
            }
            try Task.checkCancellation()
            guard isCurrentContentGeneration(generation), paginationWasCancelled,
                  !isLoading, hasMorePages, page == requestedPage, items.last?.id == story.id else { return nil }
        }

        paginationWasCancelled = false
        isLoadingMore = true
        return generation
    }

    func loadNextStoryPage(after story: NewestStory?, using loader: LobstersPageLoader,
                           source: (Int) -> StoryListPage, onAppend: () -> Void = {}) async throws {
        guard let generation = try await beginStoryPagination(after: story) else { return }
        defer {
            if isCurrentContentGeneration(generation) { isLoadingMore = false }
        }
        let requestStartedAt = Date()
        let listPage = source(page)
        let url = listPage.url
        do {
            let loadedPage = try await loadStoryPage(url, using: loader, generation: generation)
            let stories = try await StoryListHTMLParser.parseOffMain(
                loadedPage.html, pageURL: loadedPage.response.url ?? url
            )
            guard isCurrentContentGeneration(generation) else { return }
            appendStoryPage(stories.recordingRequestStarted(at: requestStartedAt, page: listPage))
            onAppend()
        } catch {
            try handleStoryPageError(error, generation: generation)
        }
    }

    func handleStoryPageError(_ error: Error, generation: UInt) throws {
        guard isCurrentContentGeneration(generation) else { return }
        if error is CancellationError {
            if Task.isCancelled {
                if isLoadingMore {
                    paginationWasCancelled = true
                } else if !hasLoadedContent {
                    loadWasCancelled = true
                    if !loadFailed { hasAttemptedLoad = false }
                }
            } else if !hasLoadedContent || isLoadingMore {
                // Both attempts failed while the feed was still visible.
                loadFailed = true
            }
        } else {
            loadFailed = true
        }
        throw error
    }

    func replaceStoryPage(_ result: ParsedStoryList) {
        hasLoadedContent = true
        hasMorePages = !result.stories.isEmpty
        items = result.stories
        skippedStoryCount = result.skippedStoryCount
        loadFailed = false
        page = 2
    }

    func appendStoryPage(_ result: ParsedStoryList) {
        // An empty terminal page must not be requested again when the last
        // visible row reappears. Deduplicate by identity, not mutable scores.
        hasMorePages = !result.stories.isEmpty
        let existingIDs = Set(items.map(\.id))
        for story in result.stories where !existingIDs.contains(story.id) {
            items.append(story)
        }
        skippedStoryCount += result.skippedStoryCount
        loadFailed = false
        page += 1
    }
}
