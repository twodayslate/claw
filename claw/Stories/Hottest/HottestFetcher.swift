import Foundation
import SwiftUI

@MainActor
class HottestFetcher: GenericArrayFetcher<NewestStory> {

    // we need a shared object as a not singleton will be deinitialized after about 2
    // navigation views deep
    static var shared = HottestFetcher()
    
    private let pageLoader: LobstersPageLoader

    init(pageLoader: LobstersPageLoader = .shared) {
        self.pageLoader = pageLoader
        super.init()
    }

    override func load() async throws {
        if isLoading {
            return
        }
        // A refresh replaces the pagination cursor and supersedes its result.
        if isLoadingMore { supersedePendingLoads() }
        let generation = captureContentGeneration()
        hasAttemptedLoad = true
        isLoading = true
        defer {
            if isCurrentContentGeneration(generation) {
                isLoading = false
            }
        }
        let requestStartedAt = Date()
        let decodedLists: ParsedStoryList
        do {
            let url = APIConfiguration.shared.hottestWebpageURL(page: 1)
            let loadedPage = try await loadStoryPage(url, using: pageLoader, generation: generation)
            decodedLists = try await StoryListHTMLParser.parseOffMain(
                loadedPage.html,
                pageURL: loadedPage.response.url ?? url
            )
        } catch {
            return try handleStoryPageError(error, generation: generation)
        }
        guard isCurrentContentGeneration(generation) else {
            return
        }
        
        replaceStoryPage(decodedLists.recordingRequestStarted(at: requestStartedAt))
    }

    override func more(_ story: NewestStory? = nil) async throws {
        try await loadNextStoryPage(after: story, using: pageLoader,
                                    urlForPage: APIConfiguration.shared.hottestWebpageURL(page:))
    }
}
