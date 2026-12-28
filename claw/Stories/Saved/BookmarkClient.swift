import Foundation

/// Only authenticated list forms and the site's JSON save action are safe here.
/// Loading a discussion marks it read and visiting Newest moves its divider.
@MainActor
struct BookmarkClient {
    private typealias SessionError = LobstersSession.SessionError
    let username: String
    let cookie: StoredLobstersCookie
    let loader: LobstersPageLoader
    let checkSession: () throws -> Void

    /// Only these facts leave a lookup. Tokens stay with the request that uses them.
    struct Snapshot {
        let started: Date
        let byID: [String: StoryListHTMLParser.Bookmarks.Item]
    }

    func load(_ page: StoryListPage, receive: (Snapshot) -> Void) async throws -> StoryListHTMLParser.Bookmarks {
        try Task.checkCancellation()
        try checkSession()
        if case .newest = page { throw SessionError.storyPageUnavailable }
        let url = page.url
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue(cookie.requestHeaderValue, forHTTPHeaderField: "Cookie")
        do {
            let started = Date()
            let list = try await loader.load(request, followRedirects: false)
            let result = try await StoryListHTMLParser.bookmarks(list.html, username: username)
            try Task.checkCancellation()
            try checkSession()
            guard APIConfiguration.shared.isLobstersURL(url) else { throw SessionError.signedOut }
            receive(Snapshot(started: started, byID: result.byID))
            return result
        } catch is CancellationError where !Task.isCancelled {
            throw SessionError.storyActionFailed
        }
    }

    private func form(for story: NewestStory, explicit: Bool,
                      receive: (Snapshot) -> Void) async throws -> StoryListHTMLParser.Bookmarks {
        var lookup = BookmarkLookup(story, explicit: explicit)
        var fallback: StoryListHTMLParser.Bookmarks?
        while let page = lookup.next() {
            do {
                let form = try await load(page, receive: receive)
                if form.byID[story.id] != nil { return form }
                if explicit {
                    // The token is usable even if the row moved. Check the
                    // neighboring pages for the submission's actual marker.
                    fallback = form
                }
                lookup.advance(after: page, pagination: form.pagination)
            } catch LobstersPageLoaderError.unsuccessfulStatusCode(404) {
                if fallback != nil { continue }
                // A renamed author invalidates the profile URL. Only an explicit
                // action can use a token from a page without the matching form.
                guard explicit, case .submitted = page else {
                    throw LobstersPageLoaderError.unsuccessfulStatusCode(404)
                }
                return try await load(.hottest(1), receive: receive)
            } catch {
                // Optional lookups can fail after a verified page supplied a
                // token. The requested state and account are checked before POST.
                guard fallback != nil, Self.isTransientLookupFailure(error) else { throw error }
            }
        }
        if let fallback { return fallback }
        throw SessionError.storyPageUnavailable
    }

    private static func isTransientLookupFailure(_ error: Error) -> Bool {
        if case LobstersPageLoaderError.unsuccessfulStatusCode(let code) = error {
            return (500..<600).contains(code)
        }
        guard let error = error as? URLError else { return false }
        switch error.code {
        case .timedOut, .cannotFindHost, .cannotConnectToHost, .networkConnectionLost,
             .dnsLookupFailed, .notConnectedToInternet:
            return true
        default:
            return false
        }
    }

    private struct Response: Decodable { let saved: Bool }

    func save(_ story: NewestStory, desiredState: Bool?) async throws -> (saved: Bool, snapshots: [Snapshot]) {
        let id = story.id
        guard !id.isEmpty, id.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
            throw SessionError.storyPageUnavailable
        }
        // Stage every lookup until the POST succeeds. A failed or ambiguous
        // action must not publish the pre-write state as its result.
        var snapshots: [Snapshot] = []
        let form = try await form(for: story, explicit: desiredState != nil) { snapshots.append($0) }
        guard let desired = desiredState ?? form.byID[id].map({ !$0.saved }) else {
            throw SessionError.storyPageUnavailable
        }
        try Task.checkCancellation()
        try checkSession()
        var post = URLRequest(url: APIConfiguration.shared.bookmarkURL(shortID: id, saved: desired))
        post.httpMethod = "POST"
        post.setValue(cookie.requestHeaderValue, forHTTPHeaderField: "Cookie")
        post.setValue(form.token, forHTTPHeaderField: "X-CSRF-Token")
        post.setValue("application/json", forHTTPHeaderField: "Accept")
        do {
            let data = try await loader.data(from: post, followRedirects: false)
            guard let response = try? JSONDecoder().decode(Response.self, from: data),
                  response.saved == desired else { throw SessionError.storyActionFailed }
        } catch {
            try Task.checkCancellation()
            try checkSession()
            // The server may already have committed. Retry the resolved target.
            let failure = error is CancellationError ? SessionError.storyActionFailed : error
            throw LobstersSession.SaveFailure(error: failure, desiredState: desired)
        }
        return (desired, snapshots)
    }
}

/// The same search handles an unknown action and a stale visible bookmark.
/// Only the former needs the CSRF token, which never enters the shared cache.
struct BookmarkLookup {
    private let source: StoryListPage?
    private let hidden: Bool
    private let submittedAt: Date?
    private var pages: [StoryListPage] = []

    init(_ story: some GenericStory, explicit: Bool = false) {
        let row = story as? NewestStory
        source = row?.listPage
        hidden = story.swipeState.hidden == true
        submittedAt = story.submittedAt
        if explicit {
            // Prefer a token page that can also identify a recent merge.
            if story.isMerged == true || hidden { pages = [.hottest(1)] }
            else if case .newest = source { pages = [story.submitterPage ?? .hottest(1)] }
            else if case .hidden = source { pages = [.hottest(1)] }
            else if let source { pages = source.nearby }
            else { pages = [.hottest(1)] }
            return
        }

        if hidden { pages.append(.hidden(1)) }
        if row == nil {
            if let author = story.submitterPage { pages.append(author) }
            return
        }
        let origin = source ?? .hottest(1)
        pages += origin.nearby
        switch origin {
        case .submitted(let author, let number):
            if number > 2 { pages.append(.submitted(author, 1)) }
        case .newest:
            if let author = story.submitterPage { pages.append(author) }
        default:
            // Ranked lists can lose a secondary submission entirely after a
            // merge. Its author's submissions still include its exact form.
            if !hidden { pages.append(.hidden(1)) }
            if let author = story.submitterPage { pages.append(author) }
            return
        }
        if !hidden { pages.append(.hidden(1)) }
    }

    mutating func next() -> StoryListPage? {
        pages.isEmpty ? nil : pages.removeFirst()
    }

    mutating func advance(after page: StoryListPage, pagination: StoryListHTMLParser.BookmarkPagination) {
        guard let nextPath = pagination.nextPath else { return }
        if case .hidden(let number) = page {
            let next = StoryListPage.hidden(number + 1)
            guard nextPath == next.url.path else { return }
            if hidden { pages.insert(next, at: 0) }
            else { pages.append(next) }
            return
        }
        guard case .submitted(let user, let number) = page else { return }
        if case .submitted = source { return } // Already checking both neighbors.
        let next = StoryListPage.submitted(user, number + 1)
        let depth: Int
        if case .newest(let number) = source {
            depth = number
        } else {
            guard nextPath == next.url.path else { return }
            depth = 1
        }
        // Allow one page of movement. Stop when the profile is older than the target.
        if number > depth {
            guard let last = pagination.lastSubmittedAt, let submittedAt, last >= submittedAt else { return }
        }
        if case .newest = source { pages.insert(next, at: 0) }
        else { pages.append(next) }
    }
}
