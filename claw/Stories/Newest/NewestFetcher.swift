//
//  newest.swift
//  claw
//
//  Created by Zachary Gorak on 9/11/20.
//

import Foundation
import SwiftUI

@MainActor
class NewestFetcher: GenericArrayFetcher<NewestStory> {
    static var shared = NewestFetcher()
    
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
            let url = APIConfiguration.shared.newestWebpageURL(page: 1)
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
                                    urlForPage: APIConfiguration.shared.newestWebpageURL(page:))
    }
}
