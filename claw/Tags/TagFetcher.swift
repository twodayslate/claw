import Foundation
import SwiftUI

@MainActor
class TagFetcher: ObservableObject {
    @Published var tags = TagFetcher.cachedTags
    
    static var userDefaults = UserDefaults.standard
    static private var userDefaultCacheKey = "TagFetcher.cachedTags"

    /// Tag's don't change that often so we can cache them on the device
    static var cachedTags: [Tag] = {
        if let data = userDefaults.object(forKey: userDefaultCacheKey) as? Data, let saved = try? PropertyListDecoder().decode([Tag].self, from: data) {
            return saved
        }
        return [Tag]()
    }() {
        didSet {
            if let encodedTags = try? PropertyListEncoder().encode(cachedTags) {
                userDefaults.set(encodedTags, forKey: userDefaultCacheKey)
            }
        }
    }
        
    static var shared = TagFetcher()
    
    private let pageLoader: LobstersPageLoader

    init(pageLoader: LobstersPageLoader = .shared) {
        self.pageLoader = pageLoader
    }

    @Published var isLoading = false
    @Published private(set) var needsRetry = false
    private var loadWasCancelled = false
    
    func loadIfEmpty() async throws {
        guard tags.isEmpty else { return }
        if isLoading {
            // The tag picker can appear while the Tags tab is still unwinding.
            for await _ in $isLoading.filter({ !$0 }).values {
                if !isLoading { break }
            }
            try Task.checkCancellation()
            guard loadWasCancelled, tags.isEmpty else { return }
        }
        try await load()
    }
    
    func load() async throws {
        if isLoading {
            return
        }
        
        loadWasCancelled = false
        isLoading = true
        defer {
            isLoading = false
        }
        let url = APIConfiguration.shared.tagsURL()
        
        let data: Data
        do {
            data = try await loadTagData(from: url)
        } catch is CancellationError {
            // Only a cancelled appearance should hand the load to a waiting view.
            loadWasCancelled = Task.isCancelled
            if !loadWasCancelled && tags.isEmpty { needsRetry = true }
            throw CancellationError()
        }
        
        let decodedLists = try JSONDecoder().decode([Tag].self, from: data)
        
        let sorted = decodedLists.sorted(by: {$0.tag < $1.tag})
        needsRetry = false
        TagFetcher.cachedTags = sorted
        self.tags = sorted
    }

    private func loadTagData(from url: URL) async throws -> Data {
        do {
            return try await pageLoader.data(from: url)
        } catch is CancellationError where !Task.isCancelled && tags.isEmpty {
            // Keep the same load in progress while retrying one interrupted request.
            return try await pageLoader.data(from: url)
        }
    }
}
