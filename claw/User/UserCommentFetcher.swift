import Foundation
import SwiftSoup

struct UserComment: Codable, Hashable, Identifiable {
    let id: String
    let storyTitle: String
    let storyURL: URL
    let url: URL
    let html: String
    let date: Date?
}

enum UserCommentParser {
    static func parse(_ html: String, pageURL: URL, username: String) throws -> [UserComment] {
        let document = try SwiftSoup.parse(html, pageURL.absoluteString)
        let comments = try StoryHTMLParser.parseComments(document: document, pageURL: pageURL)
        var stories: [String: (title: String, url: URL)] = [:]
        for element in try document.select(".comment[data-shortid]").array() {
            let id = try element.attr("data-shortid")
            if let link = try element.select(".byline a[href^='/s/']").first(),
               let url = UserProfileParser.webURL(try link.attr("href"), relativeTo: pageURL) {
                stories[id] = (try link.text(), url)
            }
        }
        return try comments.filter {
            $0.commenting_user.caseInsensitiveCompare(username) == .orderedSame
        }.map { comment in
            guard let story = stories[comment.id], !story.title.isEmpty,
                  let url = UserProfileParser.webURL(comment.short_id_url, relativeTo: pageURL),
                  case .comment = LobstersLink(url: url, baseURL: pageURL) else {
                throw UserProfileParserError.invalidComments
            }
            return UserComment(id: comment.id, storyTitle: story.title, storyURL: story.url, url: url,
                               html: comment.comment, date: comment.displayDate)
        }.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
    }
}

@MainActor
final class UserCommentFetcher: GenericArrayFetcher<UserComment> {
    private final class WeakReference {
        weak var value: UserCommentFetcher?

        init(_ value: UserCommentFetcher) { self.value = value }
    }

    private static var liveFetchers = [WeakReference]()
    let username: String
    private let pageLoader: LobstersPageLoader

    init(username: String, pageLoader: LobstersPageLoader = .shared) {
        self.username = username
        self.pageLoader = pageLoader
        super.init()
        Self.liveFetchers.append(WeakReference(self))
    }

    static func invalidateLiveContent() {
        liveFetchers.removeAll { $0.value == nil }
        for fetcher in liveFetchers.compactMap(\.value) {
            // Reject pending authenticated results as well as clearing cached rows.
            fetcher.invalidateContent()
        }
    }

    static func reloadLiveFetchers() async {
        liveFetchers.removeAll { $0.value == nil }
        for fetcher in liveFetchers.compactMap(\.value) where fetcher.hasRequestedContent {
            try? await fetcher.loadSupersedingPendingLoads()
        }
    }

    override func load() async throws {
        guard !isLoading else { return }
        let generation = captureContentGeneration()
        hasAttemptedLoad = true
        isLoading = true
        defer {
            if isCurrentContentGeneration(generation) { isLoading = false }
        }
        do {
            let url = APIConfiguration.shared.userCommentsURL(username: username)
            let page = try await pageLoader.load(url)
            let username = self.username
            let comments = try await Task.detached(priority: .userInitiated) {
                try UserCommentParser.parse(page.html, pageURL: url, username: username)
            }.value
            guard isCurrentContentGeneration(generation) else { return }
            items = comments
            hasLoadedContent = true
            loadFailed = false
        } catch {
            guard isCurrentContentGeneration(generation) else { return }
            if !(error is CancellationError) { loadFailed = true }
            throw error
        }
    }
}
