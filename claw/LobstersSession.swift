//
//  LobstersSession.swift
//  claw
//

import Combine
import Foundation
import OSLog
import UIKit
import WebKit

@MainActor
final class LobstersSession: ObservableObject {
    private static let logger = Logger(
        subsystem: "com.twodayslate.claw",
        category: "LobstersSession"
    )

    enum State: Equatable {
        case checking
        case signingIn
        case signedOut
        case signedIn(username: String)
        case signingOut(username: String)
        case unavailable(message: String)
    }

    enum Action: Equatable {
        case storyVote(String)
        case storySave(String)
        case storyHide(String)
        case commentVote(String)
        case postComment
        case reply(String)
        case edit(String)
        case delete(String)
        case signOut
    }

    enum SessionError: LocalizedError {
        case signedOut
        case actionInProgress
        case emptyComment
        case storyPageUnavailable
        case commentActionFailed
        case voteDidNotChange
        case storyActionFailed
        case logoutPageUnavailable
        case unverifiedSession

        var errorDescription: String? {
            switch self {
            case .signedOut:
                return "Sign in to your Lobsters account to continue."
            case .actionInProgress:
                return "Another Lobsters action is still in progress."
            case .emptyComment:
                return "Enter a comment before posting."
            case .storyPageUnavailable:
                return "The Lobsters webpage did not contain this story."
            case .commentActionFailed:
                return "Lobsters did not confirm the comment action."
            case .storyActionFailed:
                return "Lobsters did not confirm the story action."
            case .voteDidNotChange:
                return "Lobsters did not confirm the vote change."
            case .logoutPageUnavailable:
                return "The Lobsters webpage did not contain its logout form."
            case .unverifiedSession:
                return "Claw could not verify the Lobsters session. Your saved login has been kept. Please try again later."
            }
        }
    }

    @Published private(set) var state: State = .checking {
        didSet {
            let account = isAuthenticated ? username : nil
            guard savedStories?.username != account else { return }
            savedStories?.invalidateContent()
            savedStories = account.map { SavedStoriesFetcher(username: $0, pageLoader: pageLoader) }
            lastCompleteSavedRequest = .distantPast
            lastMergeObservation = .distantPast
            mergedBookmarksChangedAt = nil
            savedStates.removeAll()
            savedStories?.didLoadPage = { [weak self] list, page, started in
                self?.reconcileSavedPage(list, page: page, started: started)
            }
        }
    }
    private var savedStories: SavedStoriesFetcher?
    private var lastCompleteSavedRequest = Date.distantPast
    private struct SavedState {
        var isSaved: Bool?
        let confirmedAt: Date
        var isMerged = false
    }
    @Published private var savedStates: [String: SavedState] = [:]
    // A local change or a merged headline in Saved can reveal a merge that
    // happened after a visible row loaded. Ordinary Saved refreshes can't.
    private var lastMergeObservation = Date.distantPast {
        didSet { checkedSubmissionIDs.removeAll() }
    }
    private var checkedSubmissionIDs = Set<String>()
    @Published private(set) var mergedBookmarksChangedAt: Date? {
        didSet {
            for check in mergedPageChecks.values { check.cancel() }
            mergedPageChecks.removeAll()
        }
    }
    private typealias BookmarkPagination = StoryListHTMLParser.BookmarkPagination
    private var mergedPageChecks: [StoryListPage: Task<BookmarkPagination?, Never>] = [:]
    @Published private(set) var avatarURL: URL?
    @Published private(set) var avatarImage: UIImage?
    @Published private(set) var activeAction: Action?
    @Published var errorMessage: String?

    private let credentialStore: LobstersCredentialStore
    private let pageLoader: LobstersPageLoader
    // The primary client hosts visible login/submission pages. Story actions
    // load a second retained client on demand and reuse its document. Native
    // navigation does not preload either WebView.
    private let webClient: LobstersWebViewClient
    private let storyWebClient: LobstersWebViewClient
    private let avatarLoader: LobstersAvatarLoader
    private let contentRefresher: LobstersContentRefresher
    private let coordinator: LobstersSessionCoordinator
    private var hasStarted = false
    private var isStarting = false
    private var isEntitled = false
    private var selectedTab: TabSelection = .Hottest
    private var restoreSelectedPageWhenPrimaryNavigationFinishes = false
    private var sessionGeneration: UInt = 0
    private var coordinatedAuthenticationUsername: String?
    private var signOutRequested = false
    private var signOutWaiters = [CheckedContinuation<Void, Never>]()
    private var validationTask: (generation: UInt, task: Task<Void, Error>)?
    private var lastValidatedAt: Date?
    private var connectivitySubscription: AnyCancellable?
    private var needsConnectivityValidation = false
    // A restored identity may match the server while native content is still
    // anonymous or failed. Consume this only after authentication succeeds.
    private var needsAuthenticatedContentRefresh = false

    init(
        credentialStore: LobstersCredentialStore = LobstersCredentialStore(),
        pageLoader: LobstersPageLoader = .shared,
        webClient: LobstersWebViewClient = LobstersWebViewClient(),
        storyWebClient: LobstersWebViewClient = LobstersWebViewClient(
            reloadsAfterWebContentProcessTermination: false
        ),
        avatarLoader: LobstersAvatarLoader = LobstersAvatarLoader(),
        contentRefresher: LobstersContentRefresher = LobstersContentRefresher(),
        coordinator: LobstersSessionCoordinator = .shared,
        connectivity: ConnectivityRecovery = .shared
    ) {
        self.credentialStore = credentialStore
        self.pageLoader = pageLoader
        self.webClient = webClient
        self.storyWebClient = storyWebClient
        self.avatarLoader = avatarLoader
        self.contentRefresher = contentRefresher
        self.coordinator = coordinator

        webClient.onPageLoaded = { [weak self] _ in
            Task { @MainActor in
                await self?.captureSessionFromWebView()
                self?.restoreSelectedPageIfRequested()
            }
        }
        webClient.onError = { [weak self] error in
            self?.errorMessage = error.localizedDescription
            self?.restoreSelectedPageIfRequested()
        }
        webClient.onLogoutRequested = { [weak self] in
            self?.logoutRequestedFromWebpage()
        }
        storyWebClient.onPageLoaded = { [weak self, weak storyWebClient] _ in
            guard let storyWebClient else {
                return
            }
            Task { @MainActor in
                await self?.captureSession(from: storyWebClient)
            }
        }
        storyWebClient.onError = { [weak self] error in
            self?.errorMessage = error.localizedDescription
        }
        coordinator.register(self)
        connectivitySubscription = connectivity.reconnections.sink { [weak self] in
            guard let self, self.isEntitled, self.hasStarted,
                  self.state != .signingIn, self.activeAction != .signOut else { return }
            self.needsConnectivityValidation = true
            self.needsAuthenticatedContentRefresh = true
            self.retryConnectivityValidationIfNeeded()
        }
    }

    var webView: WKWebView {
        webClient.webView
    }

    var username: String? {
        switch state {
        case .signedIn(let username), .signingOut(let username):
            return username
        default:
            return nil
        }
    }

    var isAuthenticated: Bool {
        if case .signedIn = state {
            return true
        }
        return false
    }

    var isBusy: Bool {
        activeAction != nil || state == .checking || state == .signingIn
    }

    func start(force: Bool = false) async {
        guard isEntitled else {
            state = .signedOut
            return
        }
        guard !isStarting else {
            return
        }
        if hasStarted && !force {
            guard case .unavailable = state else {
                return
            }
        }

        isStarting = true
        hasStarted = true
        var previousState = state
        if !isAuthenticated { state = .checking }
        defer {
            isStarting = false
            retryConnectivityValidationIfNeeded()
        }
        let generation = sessionGeneration

        do {
            let browserCookie = await sessionCookie()
            guard isEntitled, isCurrentSession(generation) else { return }
            let savedCredential = try credentialStore.loadCookie(for: baseURL)
            let savedCookie = savedCredential?.makeCookie()
            if !isAuthenticated, let username = savedCredential?.username {
                // Restore the last verified identity before attempting network
                // validation. A connection failure does not revoke this login.
                previousState = .signedIn(username: username)
                needsAuthenticatedContentRefresh = true
                state = previousState
            }
            guard browserCookie != nil || savedCookie != nil else {
                if isCurrentSession(generation) { state = .signedOut }
                return
            }
            // Migrate the previous Keychain-only implementation into WebKit.
            // Never overwrite either existing candidate before server validation.
            if browserCookie == nil, let savedCookie {
                await webClient.setCookie(savedCookie)
                await storyWebClient.setCookie(savedCookie)
            }
            guard isCurrentSession(generation) else { return }
            try await validateSession(generation: generation)
            guard isCurrentSession(generation) else {
                return
            }
            webClient.reloadIfNeeded()
            storyWebClient.reloadIfNeeded()
        } catch {
            guard isCurrentSession(generation) else {
                return
            }
            if case .signedIn = previousState {
                state = previousState
            } else {
                state = .unavailable(message: error.localizedDescription)
            }
            errorMessage = error.localizedDescription
        }
    }

    func markEntitlementUnavailable(_ error: Error) {
        guard state == .checking else {
            return
        }
        state = .unavailable(message: error.localizedDescription)
    }

    func setEntitlementAvailable(_ available: Bool) {
        guard isEntitled != available else {
            return
        }
        isEntitled = available
        if !available {
            needsConnectivityValidation = false
            needsAuthenticatedContentRefresh = false
            sessionGeneration &+= 1
            hasStarted = false
            state = .signedOut
            webClient.webView.stopLoading()
            storyWebClient.webView.stopLoading()
        }
    }

    func beginLogin() {
        needsConnectivityValidation = false
        guard isEntitled else {
            state = .signedOut
            return
        }
        sessionGeneration &+= 1
        restoreSelectedPageWhenPrimaryNavigationFinishes = false
        errorMessage = nil
        state = .signingIn
        do {
            try webClient.navigateIfNeeded(to: APIConfiguration.shared.loginURL())
        } catch {
            state = .signedOut
            errorMessage = error.localizedDescription
        }
    }

    func cancelLogin() {
        if state == .signingIn {
            sessionGeneration &+= 1
            restoreSelectedPageWhenPrimaryNavigationFinishes = false
            let cancellationGeneration = sessionGeneration
            state = .signedOut
            Task {
                await discardCancelledLogin(generation: cancellationGeneration)
            }
        }
    }

    func endLoginPresentation() {
        if state == .signingIn {
            cancelLogin()
        } else {
            restoreSelectedPageAfterPrimaryFlow()
        }
    }

    func beginStorySubmission() throws {
        guard isEntitled, isAuthenticated else {
            throw SessionError.signedOut
        }
        restoreSelectedPageWhenPrimaryNavigationFinishes = false
        try webClient.navigateIfNeeded(to: APIConfiguration.shared.newStoryURL())
    }

    func endStorySubmissionPresentation() {
        restoreSelectedPageAfterPrimaryFlow()
    }

    func preparePage(for tab: TabSelection) {
        if tab != .Settings { selectedTab = tab }
        // Native feeds load their own HTML. Keep the selected tab for login
        // cleanup, but do not preload a hidden WebKit page and its subresources.
    }

    #if DEBUG
    func switchDebugServer(to server: APIConfiguration.DebugServer) async {
        guard server != APIConfiguration.shared.debugServer else {
            return
        }

        // Sign out while the old origin is still configured so its Keychain and
        // WebKit cookies are removed from the correct host.
        await signOut()
        APIConfiguration.shared.setDebugServer(server)

        sessionGeneration &+= 1
        hasStarted = false
        isStarting = false
        restoreSelectedPageWhenPrimaryNavigationFinishes = false
        errorMessage = nil
        avatarURL = nil
        avatarImage = nil
        state = isEntitled ? .checking : .signedOut

        do {
            try webClient.reset(to: APIConfiguration.shared.hottestWebpageURL())
            try storyWebClient.reset(to: APIConfiguration.shared.hottestWebpageURL())
        } catch {
            errorMessage = error.localizedDescription
        }
        contentRefresher.invalidate(clearingLiveContent: true)

        if isEntitled {
            await start(force: true)
        }
    }
    #endif

    enum StoryInteraction: String {
        case vote, save, hide

        var cssClass: String {
            switch self {
            case .vote: "upvoted"
            case .save: "saved"
            case .hide: "hidden"
            }
        }
    }

    struct StoryInteractionConfirmation {
        let enabled: Bool
        let confirmedAt: Date
    }

    struct SaveFailure: LocalizedError {
        let error: Error
        let desiredState: Bool?

        var errorDescription: String? { error.localizedDescription }
    }

    func savedStories(forProfile username: String?) -> SavedStoriesFetcher? {
        guard let username, let savedStories,
              savedStories.username.caseInsensitiveCompare(username) == .orderedSame else { return nil }
        return savedStories
    }

    private func latestBookmark(for story: some GenericStory) -> SavedState? {
        var bookmark = savedStates[story.short_id]
        if let aliases = (story as? Story)?.mergedSubmissionIDs {
            for id in aliases {
                if let update = savedStates[id], update.confirmedAt > (bookmark?.confirmedAt ?? .distantPast) {
                    bookmark = update
                }
            }
        }
        return bookmark
    }

    /// A menu and a swipe may be on different copies of the same story.
    /// Prefer the latest action or Saved refresh until this copy has a newer server response.
    func isSaved(_ story: some GenericStory) -> Bool? {
        guard let savedStories else { return nil }
        let state = story.swipeState
        let bookmark = latestBookmark(for: story)
        if needsMergedBookmarkCheck(story, bookmark: bookmark) { return nil }
        if let bookmark,
           state.saved == nil || (state.requestStartedAt ?? .distantPast) <= bookmark.confirmedAt {
            return bookmark.isSaved
        }
        // Public feed rows can outlive an account switch while refreshing.
        guard let started = state.requestStartedAt, started >= savedStories.signedInAt else { return nil }
        // A missing bookmark makes an older positive feed row uncertain, even if
        // only the feed had seen it. A confirmed removal still agrees with Saved.
        if state.saved == true, started <= lastCompleteSavedRequest, bookmark?.isSaved != true {
            return nil
        }
        return state.saved
    }

    fileprivate func confirmSave(shortID: String, change: StoryInteractionConfirmation,
                                 merged: Bool?, aliases: [String], observedMerges: Set<String>) {
        let isMerged = merged == true || !aliases.isEmpty || savedStates[shortID]?.isMerged == true
        let bookmark = SavedState(isSaved: change.enabled, confirmedAt: change.confirmedAt, isMerged: isMerged)
        var states = savedStates
        states[shortID] = bookmark
        for id in aliases { states[id] = bookmark }
        if isMerged || merged == nil {
            // A row absent from the token page could have merged. Recheck other
            // headlines without recording an unconfirmed merge for this story.
            for id in observedMerges {
                states[id, default: .init(isSaved: nil, confirmedAt: .distantPast)].isMerged = true
            }
            lastMergeObservation = change.confirmedAt
            mergedBookmarksChangedAt = change.confirmedAt
        }
        savedStates = states
        savedStories?.confirm(shortID: shortID, saved: change.enabled)
    }

    private func reconcileSavedPage(_ list: SavedStoriesFetcher, page: [NewestStory], started: Date) {
        guard list === savedStories else { return }
        // Profile JSON has no account state. Carry newer web saves over to those
        // rows without triggering another reload or treating a partial list as complete.
        var states = savedStates
        for story in page where (states[story.id]?.confirmedAt ?? .distantPast) <= started {
            states[story.id] = .init(isSaved: true, confirmedAt: started, isMerged: story.isMerged == true)
        }
        let complete = !list.hasMorePages && list.skippedStoryCount == 0
        if complete {
            // Tag filters can hide a bookmark. Fetching its discussion to check
            // would mark comments read, so wait for a normal, newer response.
            let firstRequest = list.items.first?.swipeStateRequestStartedAt ?? started
            let ids = Set(list.items.map(\.id))
            // Keep the last confirmation time so a newer feed can still establish
            // an unsave. The final request covers rows loaded between pages.
            for (id, bookmark) in savedStates where bookmark.isSaved == true && bookmark.confirmedAt <= firstRequest {
                if !ids.contains(id) {
                    states[id]?.isSaved = nil
                }
            }
            lastCompleteSavedRequest = started
        }
        savedStates = states
        // Saved only lists the headline of each topic. A merged headline may
        // represent an external save, and a complete list can reveal removals.
        // Recheck against this page's start time, including submissions loaded
        // after page one. A missing ID alone doesn't establish an unsave.
        let hasMergedHeadline = page.contains { $0.isMerged == true }
        if (complete || hasMergedHeadline), started > (mergedBookmarksChangedAt ?? .distantPast) {
            if hasMergedHeadline { lastMergeObservation = started }
            mergedBookmarksChangedAt = started
        }
    }

    private struct BookmarkResponse: Decodable { let saved: Bool }

    private func loadBookmarks(on page: StoryListPage, username: String, cookie: StoredLobstersCookie) async throws
        -> StoryListHTMLParser.Bookmarks {
        // Even a background GET of /newest advances the website's Last Read divider.
        if case .newest = page { throw SessionError.storyPageUnavailable }
        let url = page.url
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData)
        request.setValue(cookie.requestHeaderValue, forHTTPHeaderField: "Cookie")
        let list: LoadedLobstersPage
        do {
            list = try await pageLoader.load(request, followRedirects: false)
        } catch is CancellationError where !Task.isCancelled {
            throw SessionError.storyActionFailed
        }
        let result = try await StoryListHTMLParser.bookmarks(list.html, username: username)
        guard APIConfiguration.shared.isLobstersURL(url) else { throw SessionError.signedOut }
        return result
    }

    // Lobsters bookmarks a whole topic but doesn't expose the shared topic ID
    // in its lists. A different merged submission may now have stale state.
    private func needsMergedBookmarkCheck(_ story: some GenericStory, bookmark: SavedState?) -> Bool {
        guard let mergedBookmarksChangedAt else { return false }
        let merged = (story as? NewestStory)?.isMerged == true
            || (story as? Story)?.mergedSubmissionIDs?.isEmpty == false || bookmark?.isMerged == true
        return merged
            && (bookmark?.confirmedAt ?? .distantPast) < mergedBookmarksChangedAt
            && (story.swipeState.requestStartedAt ?? .distantPast) < mergedBookmarksChangedAt
    }

    /// Rows sharing a page wait for the same read before trying a neighboring page.
    func refreshMergedBookmarks(for story: some GenericStory) async {
        guard let revision = mergedBookmarksChangedAt else { return }
        let bookmark = latestBookmark(for: story)
        let knownMerge = needsMergedBookmarkCheck(story, bookmark: bookmark)
        if !knownMerge {
            // The merge may have happened after this row or discussion loaded.
            guard let started = story.swipeState.requestStartedAt, started < lastMergeObservation,
                  (bookmark?.confirmedAt ?? .distantPast) < lastMergeObservation,
                  !checkedSubmissionIDs.contains(story.short_id) else { return }
        }
        var pages: [StoryListPage]
        if let row = story as? NewestStory, knownMerge {
            pages = bookmarkPages(for: row, desiredState: nil)
        } else if let row = story as? NewestStory {
            guard let page = row.listPage, row.isMerged == false else { return }
            if case .newest = page {
                // Recheck the author's submissions without moving the Last Read divider.
                guard let author = row.submitterPage else { return }
                pages = [author]
            } else {
                // Even if another row started this page's check, this headline
                // may need a neighboring page before its merge is discovered.
                pages = page.nearby
            }
        } else {
            // An open discussion only knows the submissions present at load time.
            // The author's list still includes a submission that lost headline status.
            guard let author = story.submitterPage else { return }
            pages = story.swipeState.hidden == true ? [.hidden(1), author] : [author]
        }
        guard let username, let generation = try? authenticatedGeneration(),
              let cookie = try? credentialStore.loadCookie(for: baseURL),
              !cookie.isSecure || baseURL.scheme == "https" else { return }
        while !pages.isEmpty {
            let page = pages.removeFirst()
            guard !Task.isCancelled, isCurrentSession(generation), revision == mergedBookmarksChangedAt else { return }
            let check = mergedPageChecks[page] ?? Task {
                await checkMergedPage(page, username: username, cookie: cookie,
                                      generation: generation, revision: revision)
            }
            mergedPageChecks[page] = check
            guard let pagination = await check.value else { return }
            if knownMerge {
                guard needsMergedBookmarkCheck(story, bookmark: latestBookmark(for: story)) else { return }
            } else if checkedSubmissionIDs.contains(story.short_id) {
                return
            }
            enqueueNextBookmarkPage(for: story, after: page, pagination: pagination, in: &pages)
        }
    }

    private func checkMergedPage(_ page: StoryListPage, username: String, cookie: StoredLobstersCookie,
                                 generation: UInt, revision: Date) async -> BookmarkPagination? {
        let started = Date()
        do {
            try Task.checkCancellation()
            let bookmarks = try await loadBookmarks(on: page, username: username, cookie: cookie)
            guard isCurrentSession(generation), revision == mergedBookmarksChangedAt else { return nil }
            // One page can settle several visible rows, including ordinary submissions.
            // Only the merged rows below need a bookmark update.
            checkedSubmissionIDs.formUnion(bookmarks.saved.keys)
            guard !bookmarks.merged.isEmpty else { return bookmarks.pagination }
            var states = savedStates
            for id in bookmarks.merged {
                guard let saved = bookmarks.saved[id],
                      (states[id]?.confirmedAt ?? .distantPast) < revision else { continue }
                states[id] = .init(isSaved: saved, confirmedAt: started, isMerged: true)
            }
            savedStates = states
            return bookmarks.pagination
        } catch {
            // Keep the action neutral and allow another appearance to retry.
            if isCurrentSession(generation), revision == mergedBookmarksChangedAt {
                mergedPageChecks[page] = nil
            }
            return nil
        }
    }

    private func enqueueNextBookmarkPage(for story: some GenericStory, after page: StoryListPage,
                                         pagination: BookmarkPagination, in pages: inout [StoryListPage]) {
        guard let nextPath = pagination.nextPath else { return }
        if case .hidden(let number) = page {
            let next = StoryListPage.hidden(number + 1)
            guard nextPath == next.url.path else { return }
            // Prefer Hidden for a known hide. Otherwise alternate the two
            // fallbacks so neither can monopolize the search.
            if story.swipeState.hidden == true { pages.insert(next, at: 0) }
            else { pages.append(next) }
            return
        }
        guard case .submitted(let user, let number) = page else { return }
        // Profile rows already have an explicit set of neighboring pages.
        let source = (story as? NewestStory)?.listPage
        if case .submitted = source { return }
        let next = StoryListPage.submitted(user, number + 1)
        let depth: Int
        if case .newest(let number) = source {
            depth = number
        } else {
            guard nextPath == next.url.path else { return }
            depth = 1
        }
        // Allow one page of movement, then only search deeper while the
        // author's oldest submission on this page is as recent as the target.
        if number > depth {
            guard let last = pagination.lastSubmittedAt, let target = story.submittedAt,
                  last >= target else { return }
        }
        if case .newest = source { pages.insert(next, at: 0) }
        else { pages.append(next) }
    }

    /// Ranking changes and new submissions can move a retained story across
    /// either page boundary. Only an exact form can resolve an unknown action.
    private func bookmarkPages(for story: NewestStory, desiredState: Bool?) -> [StoryListPage] {
        let source = story.listPage ?? .hottest(1)
        if desiredState != nil {
            // Prefer a token page that can also reveal a new merge. Hottest
            // only lists the headline, so check Newest rows via the author.
            if story.isMerged == true || story.user_hidden == true { return [.hottest(1)] }
            if case .newest = source { return [story.submitterPage ?? .hottest(1)] }
            return [source]
        }
        var pages: [StoryListPage] = []
        if story.user_hidden == true { pages.append(.hidden(1)) }
        pages.append(contentsOf: source.nearby)
        var authorFallback = story.submitterPage
        switch source {
        case .submitted(let author, let number):
            if number > 2 { pages.append(.submitted(author, 1)) }
            authorFallback = nil
        case .newest:
            if let authorFallback { pages.append(authorFallback) }
            authorFallback = nil
        case .hidden, .hottest, .tag, .saved: break
        }
        // A hidden story disappears from its author's submissions. Check
        // Hidden before searching the entire profile for a ranked feed row.
        if story.user_hidden != true { pages.append(.hidden(1)) }
        if let authorFallback { pages.append(authorFallback) }
        return pages
    }

    /// Loading a discussion advances its read marker. Use a list page for the
    /// account's CSRF token and the same JSON action as the site's save form.
    func saveFromList(_ story: NewestStory, desiredState: Bool?) async throws {
        let shortID = story.short_id
        try await perform(.storySave(shortID), reloadOnFailure: false) {
            let generation = try authenticatedGeneration()
            let api = APIConfiguration.shared
            guard let username,
                  let cookie = try credentialStore.loadCookie(for: baseURL),
                  !cookie.isSecure || baseURL.scheme == "https" else { throw SessionError.signedOut }
            guard !shortID.isEmpty, shortID.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) else {
                throw SessionError.storyPageUnavailable
            }
            var match: StoryListHTMLParser.Bookmarks?
            var pages = bookmarkPages(for: story, desiredState: desiredState)
            while !pages.isEmpty {
                let page = pages.removeFirst()
                try Task.checkCancellation()
                guard isCurrentSession(generation) else { throw SessionError.signedOut }
                let bookmarks: StoryListHTMLParser.Bookmarks
                do {
                    bookmarks = try await loadBookmarks(on: page, username: username, cookie: cookie)
                } catch {
                    // A rename invalidates the old profile URL, not the story ID.
                    // Only an explicit action can use a token without a matching form.
                    guard case LobstersPageLoaderError.unsuccessfulStatusCode(404) = error,
                          case .submitted = page, desiredState != nil else { throw error }
                    pages = [.hottest(1)]
                    continue
                }
                if desiredState != nil || bookmarks.saved[shortID] != nil {
                    match = bookmarks
                    break
                }
                enqueueNextBookmarkPage(for: story, after: page, pagination: bookmarks.pagination, in: &pages)
            }
            guard let form = match, let desired = desiredState ?? form.saved[shortID].map({ !$0 }) else {
                throw SessionError.storyPageUnavailable
            }
            try Task.checkCancellation()
            guard isCurrentSession(generation) else { throw SessionError.signedOut }
            var post = URLRequest(url: api.bookmarkURL(shortID: shortID, saved: desired))
            post.httpMethod = "POST"
            post.setValue(cookie.requestHeaderValue, forHTTPHeaderField: "Cookie")
            post.setValue(form.token, forHTTPHeaderField: "X-CSRF-Token")
            post.setValue("application/json", forHTTPHeaderField: "Accept")
            do {
                let data = try await pageLoader.data(from: post, followRedirects: false)
                guard let response = try? JSONDecoder().decode(BookmarkResponse.self, from: data),
                      response.saved == desired else { throw SessionError.storyActionFailed }
            } catch {
                try Task.checkCancellation()
                guard isCurrentSession(generation) else { throw SessionError.signedOut }
                // URLSession can cancel a request while the caller is still active.
                // The server may have committed the write before the response was lost.
                let failure = error is CancellationError ? SessionError.storyActionFailed : error
                throw SaveFailure(error: failure, desiredState: desired)
            }
            guard isCurrentSession(generation) else { throw SessionError.signedOut }
            // A global content refresh would also reload retained discussions.
            let confirmation = StoryInteractionConfirmation(enabled: desired, confirmedAt: Date())
            let merged = story.isMerged == true || form.merged.contains(shortID)
            let observed = merged || form.saved[shortID] != nil
            coordinator.didSave(shortID: shortID, change: confirmation, username: username,
                                merged: observed ? merged : nil,
                                observedMerges: form.merged)
            UserStoryFetcher.confirmInteraction(.save, shortID: shortID, enabled: desired)
        }
    }

    /// Apply the displayed state; neutral labels without account state still toggle the webpage.
    func performStoryInteraction(_ interaction: StoryInteraction, desiredState: Bool?,
                                 shortID: String, commentsURL: URL?, mergedSubmissionIDs: [String] = []) async throws
        -> StoryInteractionConfirmation {
        let action: Action
        switch interaction {
        case .vote: action = .storyVote(shortID)
        case .save: action = .storySave(shortID)
        case .hide: action = .storyHide(shortID)
        }
        return try await perform(action) {
            let generation = try authenticatedGeneration()
            // Form actions and the direction of a neutral toggle need current account state.
            let started = Date()
            try await ensureStoryPage(shortID: shortID, commentsURL: commentsURL,
                                      refresh: interaction != .vote || desiredState == nil)
            guard isCurrentSession(generation) else { throw SessionError.signedOut }
            let desired: Bool
            if let desiredState {
                desired = desiredState
            } else {
                let current = try await storyWebClient.callAsyncJavaScript(
                    "return document.getElementById('story_' + shortID)?.classList.contains(cssClass) ?? null;",
                    arguments: ["shortID": shortID, "cssClass": interaction.cssClass])
                guard let current = current as? Bool else { throw SessionError.storyPageUnavailable }
                desired = !current
            }
            if interaction == .vote {
                try await performVoteAction(script: LobstersWebActions.storyVote, shortID: shortID,
                    desiredState: desired, selector: "#story_\(shortID)", generation: generation)
            } else {
                do {
                    let result = try await storyWebClient.callAsyncJavaScript(
                        LobstersWebActions.storyFormAction,
                        arguments: ["shortID": shortID, "kind": interaction.rawValue,
                                    "cssClass": interaction.cssClass, "desiredState": desired])
                    guard result as? Bool == desired else { throw SessionError.storyActionFailed }
                } catch where interaction == .save && !(error is CancellationError) {
                    guard isCurrentSession(generation) else { throw SessionError.signedOut }
                    // A neutral toggle has a definite target by the time the form is sent.
                    // If only the response was lost, retrying a toggle would undo the write.
                    throw SaveFailure(error: error, desiredState: desired)
                }
            }
            // Hide already loaded a fresh discussion. Keep its bookmark for
            // the retained profile row, even if filters or pagination keep the
            // story off the first Hidden page. Never open it again for Save.
            if interaction == .hide, desired, UserStoryFetcher.containsStory(shortID: shortID),
               let saved = try? await storyWebClient.callAsyncJavaScript(
                "return document.getElementById('story_' + shortID)?.classList.contains('saved') ?? null;",
                arguments: ["shortID": shortID]) as? Bool,
               isCurrentSession(generation), lastCompleteSavedRequest <= started,
               (savedStates[shortID]?.confirmedAt ?? .distantPast) <= started {
                savedStates[shortID] = .init(isSaved: saved, confirmedAt: started,
                                              isMerged: savedStates[shortID]?.isMerged == true)
            }
            guard isCurrentSession(generation) else { throw SessionError.signedOut }
            let confirmation = StoryInteractionConfirmation(enabled: desired, confirmedAt: Date())
            if interaction == .save, let username {
                coordinator.didSave(shortID: shortID, change: confirmation, username: username,
                                    aliases: mergedSubmissionIDs)
            }
            try await confirmStoryInteraction(interaction, shortID: shortID, enabled: desired,
                                              generation: generation)
            return confirmation
        }
    }

    func setStoryUpvoted(
        _ upvoted: Bool,
        shortID: String,
        commentsURL: URL?
    ) async throws {
        Self.logger.info(
            "Story vote requested shortID=\(shortID, privacy: .public) desired=\(upvoted) page=\(Self.logDescription(for: self.storyWebClient.currentURL), privacy: .public)"
        )
        try await perform(.storyVote(shortID), reloadOnFailure: false) {
            let generation = try authenticatedGeneration()
            try await ensureStoryPage(
                shortID: shortID,
                commentsURL: commentsURL
            )
            guard isCurrentSession(generation) else {
                throw SessionError.signedOut
            }

            try await performVoteAction(
                script: LobstersWebActions.storyVote,
                shortID: shortID,
                desiredState: upvoted,
                selector: "#story_\(shortID)",
                generation: generation
            )
            guard isCurrentSession(generation) else { throw SessionError.signedOut }
            try await confirmStoryInteraction(.vote, shortID: shortID, enabled: upvoted,
                                              generation: generation)
            Self.logger.info(
                "Story vote confirmed shortID=\(shortID, privacy: .public) desired=\(upvoted)"
            )
        }
    }

    func setCommentUpvoted(
        _ upvoted: Bool,
        commentID: String,
        storyID: String,
        commentsURL: URL?
    ) async throws {
        try await perform(.commentVote(commentID), reloadOnFailure: false) {
            let generation = try authenticatedGeneration()
            try await ensureStoryPage(
                shortID: storyID,
                commentsURL: commentsURL
            )
            guard isCurrentSession(generation) else {
                throw SessionError.signedOut
            }

            try await performVoteAction(
                script: LobstersWebActions.commentVote,
                shortID: commentID,
                desiredState: upvoted,
                selector: "#c_\(commentID)",
                generation: generation
            )
            try confirmCommentInteraction(generation: generation)
        }
    }

    func commentDraft(
        commentID: String,
        storyID: String,
        commentsURL: URL?
    ) async throws -> String {
        try await perform(.edit(commentID)) {
            let generation = try authenticatedGeneration()
            try await ensureStoryPage(shortID: storyID, commentsURL: commentsURL)
            guard isCurrentSession(generation) else {
                throw SessionError.signedOut
            }
            let result = try await storyWebClient.callAsyncJavaScript(
                LobstersWebActions.commentDraft,
                arguments: ["shortID": commentID]
            )
            guard let draft = result as? String else {
                throw SessionError.commentActionFailed
            }
            return draft
        }
    }

    func submitComment(
        _ text: String,
        storyID: String,
        parentCommentID: String? = nil,
        editingCommentID: String? = nil,
        commentsURL: URL?
    ) async throws {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else {
            throw SessionError.emptyComment
        }

        let action: Action
        let mode: String
        let targetID: String
        if let editingCommentID {
            action = .edit(editingCommentID)
            mode = "edit"
            targetID = editingCommentID
        } else if let parentCommentID {
            action = .reply(parentCommentID)
            mode = "reply"
            targetID = parentCommentID
        } else {
            action = .postComment
            mode = "new"
            targetID = ""
        }

        try await perform(action) {
            let generation = try authenticatedGeneration()
            try await ensureStoryPage(shortID: storyID, commentsURL: commentsURL)
            guard isCurrentSession(generation) else {
                throw SessionError.signedOut
            }
            if mode == "new" {
                let formExists = try await storyWebClient.callAsyncJavaScript(
                    LobstersWebActions.newCommentFormExists,
                    arguments: ["storyID": storyID]
                )
                if formExists as? Bool != true {
                    _ = try await storyWebClient.reload()
                    guard isCurrentSession(generation) else {
                        throw SessionError.signedOut
                    }
                }
            }
            let result = try await storyWebClient.callAsyncJavaScript(
                LobstersWebActions.submitComment,
                arguments: [
                    "mode": mode,
                    "targetID": targetID,
                    "storyID": storyID,
                    "text": text
                ]
            )
            guard let persistedID = result as? String, !persistedID.isEmpty else {
                throw SessionError.commentActionFailed
            }
            try confirmCommentInteraction(generation: generation)
        }
    }

    func deleteComment(
        commentID: String,
        storyID: String,
        commentsURL: URL?
    ) async throws {
        try await perform(.delete(commentID)) {
            let generation = try authenticatedGeneration()
            try await ensureStoryPage(shortID: storyID, commentsURL: commentsURL)
            guard isCurrentSession(generation) else {
                throw SessionError.signedOut
            }
            let result = try await storyWebClient.callAsyncJavaScript(
                LobstersWebActions.deleteComment,
                arguments: ["shortID": commentID]
            )
            guard result as? Bool == true else {
                throw SessionError.commentActionFailed
            }
            try confirmCommentInteraction(generation: generation)
        }
    }

    func applicationDidEnterBackground() {
        webClient.setBackgrounded(true)
        storyWebClient.setBackgrounded(true)
    }

    func applicationDidBecomeActive() {
        webClient.setBackgrounded(false)
        storyWebClient.setBackgrounded(false)
        guard isAuthenticated else {
            if case .unavailable = state {
                Task { await start(force: true) }
            }
            return
        }

        let generation = sessionGeneration
        Task {
            do {
                // Scene activation can fire repeatedly around sheets and system
                // prompts. A freshly confirmed login does not need another GET.
                if let lastValidatedAt, Date().timeIntervalSince(lastValidatedAt) < 60 {
                    return
                }
                try await validateSession(generation: generation)
            } catch {
                if isCurrentSession(generation) {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    func signOut() async {
        needsConnectivityValidation = false
        if activeAction == .signOut {
            await waitForSignOut()
            return
        }
        signOutRequested = true
        guard activeAction == nil else {
            await waitForSignOut()
            return
        }
        await performPendingSignOut()
    }

    private func performPendingSignOut() async {
        guard signOutRequested, activeAction == nil else {
            return
        }
        signOutRequested = false
        activeAction = .signOut
        let signedInUsername = username
        if let signedInUsername {
            state = .signingOut(username: signedInUsername)
        }
        sessionGeneration &+= 1

        var websiteLogoutError: Error?
        if signedInUsername != nil {
            do {
                try await logoutThroughWebpage()
            } catch {
                websiteLogoutError = error
            }
        }

        do {
            try await clearSession(reloadWidgets: true)
        } catch {
            errorMessage = error.localizedDescription
        }
        activeAction = nil
        resumeSignOutWaiters()
        if let websiteLogoutError {
            errorMessage = "You were signed out of Claw, but Lobsters could not confirm its webpage logout: \(websiteLogoutError.localizedDescription)"
        }
    }

    private func waitForSignOut() async {
        await withCheckedContinuation { continuation in
            signOutWaiters.append(continuation)
        }
    }

    private func resumeSignOutWaiters() {
        let waiters = signOutWaiters
        signOutWaiters.removeAll()
        waiters.forEach { $0.resume() }
    }

    private var baseURL: URL {
        APIConfiguration.shared.baseURL
    }

    private static func log(_ error: Error, message: String) {
        let error = error as NSError
        logger.error(
            "\(message, privacy: .public) domain=\(error.domain, privacy: .public) code=\(error.code) description=\(error.localizedDescription, privacy: .public)"
        )
    }

    private static func logDescription(for url: URL?) -> String {
        guard let url else {
            return "none"
        }
        var components = URLComponents()
        components.scheme = url.scheme
        components.host = url.host
        components.port = url.port
        components.path = url.path
        return components.string ?? url.path
    }

    private func authenticatedGeneration() throws -> UInt {
        guard isEntitled, isAuthenticated else {
            throw SessionError.signedOut
        }
        return sessionGeneration
    }

    private func confirmCommentInteraction(generation: UInt) throws {
        guard isCurrentSession(generation) else { throw SessionError.signedOut }
        // Comment points contribute to Saved's hotness ordering too. Rebuild
        // its cursor after comment actions, just as after a story vote.
        for list in coordinator.savedLists(for: username) {
            list.invalidatePagination()
        }
        contentRefresher.invalidate()
    }

    private func confirmStoryInteraction(
        _ interaction: StoryInteraction,
        shortID: String,
        enabled: Bool,
        generation: UInt
    ) async throws {
        var refreshedStory: NewestStory?
        if interaction == .vote,
           UserStoryFetcher.containsStory(shortID: shortID) ||
            coordinator.savedLists(for: username).contains(where: { $0.items.contains { $0.id == shortID } }) {
            do {
                let url = APIConfiguration.shared.storyURL(shortId: shortID)
                let page = try await pageLoader.load(URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData))
                let result = try await StoryListHTMLParser.parseOffMain(
                    page.html, pageURL: page.response.url ?? url)
                refreshedStory = result.stories.first { $0.short_id == shortID }
            } catch {
                // The vote already succeeded. Keep the last loaded score if its
                // follow-up read fails, rather than reporting a failed action.
                Self.log(error, message: "Profile story score refresh failed shortID=\(shortID)")
            }
        }
        guard isCurrentSession(generation) else { throw SessionError.signedOut }
        UserStoryFetcher.confirmInteraction(interaction, shortID: shortID, enabled: enabled,
                                           refreshedStory: refreshedStory)
        if interaction != .save {
            for list in coordinator.savedLists(for: username) {
                list.confirmInteraction(interaction, shortID: shortID, enabled: enabled,
                                        refreshedStory: refreshedStory)
            }
        }
        contentRefresher.invalidate()
    }

    private func performVoteAction(
        script: String,
        shortID: String,
        desiredState: Bool,
        selector: String,
        generation: UInt
    ) async throws {
        var actionError: Error?
        do {
            let arguments: [String: Any] = ["shortID": shortID, "desiredState": desiredState]
            var result = try await storyWebClient.callAsyncJavaScript(script, arguments: arguments)
            guard isCurrentSession(generation) else { throw SessionError.signedOut }
            if (result as? [String: Any])?["stage"] as? String == "already-matched" {
                // Revalidate a retained story match on its current server page.
                try await ensureStoryPage(shortID: shortID, commentsURL: nil, refresh: true)
                guard isCurrentSession(generation) else { throw SessionError.signedOut }
                result = try await storyWebClient.callAsyncJavaScript(script, arguments: arguments)
            }
            let values = result as? [String: Any]
            let reportedState = values?["upvoted"] as? Bool
            let stage = values?["stage"] as? String ?? "missing"
            let pageError = values?["error"] as? String
            let pagePath = values?["pagePath"] as? String ?? "missing"
            let documentState = values?["documentState"] as? String ?? "missing"
            let online = (values?["online"] as? NSNumber)?.boolValue
            let requestPath = values?["requestPath"] as? String ?? "none"
            let requestMethod = values?["requestMethod"] as? String ?? "none"
            let responseStatus = (values?["responseStatus"] as? NSNumber)?.stringValue ?? "none"
            Self.logger.info(
                "Vote webpage result shortID=\(shortID, privacy: .public) desired=\(desiredState) reported=\(String(describing: reportedState), privacy: .public) stage=\(stage, privacy: .public) page=\(pagePath, privacy: .public) document=\(documentState, privacy: .public) online=\(String(describing: online), privacy: .public) request=\(requestMethod, privacy: .public) \(requestPath, privacy: .public) status=\(responseStatus, privacy: .public)"
            )
            if let pageError {
                Self.logger.error(
                    "Vote webpage error shortID=\(shortID, privacy: .public) stage=\(stage, privacy: .public) message=\(pageError, privacy: .public)"
                )
            }
            guard reportedState == desiredState, pageError == nil else {
                throw SessionError.voteDidNotChange
            }
            // The handler completed its request, or a fresh document confirmed the state.
            // StoryView updates its native model optimistically; no follow-up reload is needed.
            return
        } catch {
            // The webpage action can finish before WebKit reports a JavaScript
            // bridge error. Verify the persisted page before surfacing failure.
            actionError = error
            Self.log(
                error,
                message: "Vote webpage action failed shortID=\(shortID) desired=\(desiredState)"
            )
        }

        guard isCurrentSession(generation) else {
            throw SessionError.signedOut
        }

        do {
            _ = try await storyWebClient.reload()
            guard isCurrentSession(generation) else {
                throw SessionError.signedOut
            }
            let result = try await storyWebClient.callAsyncJavaScript(
                """
                const item = document.querySelector(selector);
                return {
                  upvoted: item?.classList.contains('upvoted') ?? null
                };
                """,
                arguments: ["selector": selector]
            )
            guard isCurrentSession(generation) else { throw SessionError.signedOut }
            let values = result as? [String: Any]
            let persistedState = values?["upvoted"] as? Bool
            Self.logger.info(
                "Vote reload verification shortID=\(shortID, privacy: .public) desired=\(desiredState) persisted=\(String(describing: persistedState), privacy: .public)"
            )
            if persistedState == desiredState {
                return
            }
        } catch {
            Self.log(
                error,
                message: "Vote reload verification failed shortID=\(shortID) desired=\(desiredState)"
            )
            if actionError == nil {
                throw error
            }
        }

        // WKWebView discards the underlying JavaScript exception message. Once
        // the reloaded webpage confirms no change, show the actionable vote error.
        throw SessionError.voteDidNotChange
    }

    private func perform<T>(
        _ action: Action,
        reloadOnFailure: Bool = true,
        operation: () async throws -> T
    ) async throws -> T {
        guard activeAction == nil, !signOutRequested else {
            throw SessionError.actionInProgress
        }
        activeAction = action
        do {
            let value = try await operation()
            activeAction = nil
            await performPendingSignOut()
            return value
        } catch {
            activeAction = nil
            Self.log(
                error,
                message: "Lobsters action failed action=\(String(describing: action))"
            )
            if reloadOnFailure, !signOutRequested {
                _ = try? await storyWebClient.reload()
            }
            await performPendingSignOut()
            throw error
        }
    }

    private func storyURL(shortID: String, commentsURL: URL?) -> URL {
        if APIConfiguration.shared.isLobstersURL(commentsURL) {
            return commentsURL!
        }
        return APIConfiguration.shared.storyURL(shortId: shortID)
    }

    private func ensureStoryPage(
        shortID: String,
        commentsURL: URL?,
        refresh: Bool = false
    ) async throws {
        if !refresh, !storyWebClient.isLoading,
           APIConfiguration.shared.isLobstersURL(storyWebClient.currentURL),
           (try? await pageContainsStory(shortID)) == true {
            return
        }

        _ = try await storyWebClient.load(
            storyURL(shortID: shortID, commentsURL: commentsURL), refresh: refresh
        )
        guard try await pageContainsStory(shortID) else {
            throw SessionError.storyPageUnavailable
        }
    }

    private func pageContainsStory(_ shortID: String) async throws -> Bool {
        let result = try await storyWebClient.callAsyncJavaScript(
            "return document.getElementById('story_' + shortID) !== null;",
            arguments: ["shortID": shortID]
        )
        return result as? Bool ?? false
    }

    private func logoutThroughWebpage() async throws {
        guard let storedCookie = try credentialStore.loadCookie(for: baseURL),
              let cookie = storedCookie.makeCookie() else {
            return
        }

        await webClient.setCookie(cookie)
        _ = try await webClient.load(APIConfiguration.shared.settingsURL())
        let submitted = try await webClient.callAsyncJavaScriptWaitingForNavigation(
            LobstersWebActions.logout
        ) as? Bool ?? false
        guard submitted else {
            throw SessionError.logoutPageUnavailable
        }
    }

    private func discardCancelledLogin(generation: UInt) async {
        guard isCancelledLogin(generation: generation) else {
            return
        }
        await webClient.clearSensitivePageContents()
        guard isCancelledLogin(generation: generation) else {
            return
        }
        // Dismissing a form is not signing out. Keep the website's cookies.
        do {
            try webClient.reset(to: selectedPageURL())
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func restoreSelectedPageAfterPrimaryFlow() {
        guard isEntitled else {
            restoreSelectedPageWhenPrimaryNavigationFinishes = false
            return
        }
        if webClient.isLoading {
            restoreSelectedPageWhenPrimaryNavigationFinishes = true
            return
        }
        restoreSelectedPageWhenPrimaryNavigationFinishes = false
        preparePage(for: selectedTab)
    }

    private func restoreSelectedPageIfRequested() {
        guard restoreSelectedPageWhenPrimaryNavigationFinishes else {
            return
        }
        restoreSelectedPageWhenPrimaryNavigationFinishes = false
        restoreSelectedPageAfterPrimaryFlow()
    }

    private func selectedPageURL() -> URL {
        switch selectedTab {
        case .Hottest:
            return APIConfiguration.shared.hottestWebpageURL()
        case .Newest:
            return APIConfiguration.shared.newestWebpageURL()
        case .Tags:
            let tags = UserDefaults.standard.stringArray(
                forKey: "selectedTags"
            ) ?? ["programming"]
            return APIConfiguration.shared.tagStoryWebpageURL(tags: tags)
        case .Settings:
            // Settings never replaces the last selected content tab.
            return APIConfiguration.shared.hottestWebpageURL()
        }
    }

    private func isCancelledLogin(generation: UInt) -> Bool {
        isCurrentSession(generation) && state == .signedOut
    }

    private func retryConnectivityValidationIfNeeded() {
        guard needsConnectivityValidation, !isStarting, validationTask == nil else { return }
        needsConnectivityValidation = false
        guard isEntitled, state != .signingIn, activeAction != .signOut else { return }
        let generation = sessionGeneration
        Task { [weak self] in
            guard let self, self.isCurrentSession(generation) else { return }
            // A reconnect bypasses the foreground freshness window. If an old
            // request is still finishing, its defer drains this pending retry.
            await self.start(force: true)
        }
    }

    private func validateSession(generation: UInt) async throws {
        if let validationTask, validationTask.generation == generation {
            return try await validationTask.task.value
        }
        let task = Task { try await performSessionValidation(generation: generation) }
        validationTask = (generation, task)
        defer {
            if validationTask?.generation == generation { validationTask = nil }
            retryConnectivityValidationIfNeeded()
        }
        try await task.value
    }

    private func performSessionValidation(generation: UInt) async throws {
        // If a usable cookie remains, only a protected route redirecting to
        // Lobsters' actual login form confirms server-side invalidation.
        // Missing identity markup alone proves nothing.
        let browserCookie = await sessionCookie().flatMap { StoredLobstersCookie($0, for: baseURL) }
        let savedCookie = try credentialStore.loadCookie(for: baseURL)
        var candidates = [StoredLobstersCookie]()
        for cookie in [browserCookie, savedCookie].compactMap({ $0 })
        where !candidates.contains(where: { $0.value == cookie.value }) {
            candidates.append(cookie)
        }
        guard isEntitled, isCurrentSession(generation) else { return }
        guard !candidates.isEmpty else {
            // Both copies may expire while the app is backgrounded. There is
            // no remaining credential to preserve or verify with the server.
            errorMessage = nil
            try await clearSession(reloadWidgets: true)
            return
        }
        var confirmed: (page: LoadedLobstersPage, username: String, cookie: StoredLobstersCookie)?
        for credential in candidates {
            var request = URLRequest(
                url: APIConfiguration.shared.settingsURL(),
                cachePolicy: .reloadIgnoringLocalCacheData
            )
            // This session already checked entitlement. A delayed entitlement
            // snapshot must not turn verification into an anonymous request.
            request.setValue(credential.requestHeaderValue, forHTTPHeaderField: "Cookie")
            let page = try await pageLoader.load(request)
            guard isEntitled, isCurrentSession(generation) else { return }
            guard APIConfiguration.shared.isLobstersURL(page.response.url) else {
                throw SessionError.unverifiedSession
            }
            if let username = try LobstersHTMLParser.username(from: page.html) {
                confirmed = (page, username, credential)
                break
            }
            guard page.response.url?.path == APIConfiguration.shared.loginURL().path,
                  try LobstersHTMLParser.containsLoginForm(page.html) else {
                throw SessionError.unverifiedSession
            }
            // The server rejected this candidate. Try the recovery copy before
            // deciding that the login has really expired or been revoked.
        }
        guard let confirmed else {
            try await clearSession(reloadWidgets: true)
            return
        }
        let page = confirmed.page
        let username = confirmed.username

        // A response started before login can remove the shared WebKit cookie.
        // Only reinstall it after the server has confirmed the saved session.
        let responseCookies = HTTPCookie.cookies(
            withResponseHeaderFields: page.response.allHeaderFields.reduce(into: [String: String]()) {
                if let key = $1.key as? String, let value = $1.value as? String { $0[key] = value }
            },
            for: page.response.url ?? baseURL
        )
        let rotatedCookie = responseCookies.first { StoredLobstersCookie($0, for: baseURL) != nil }
        if let cookie = rotatedCookie ?? confirmed.cookie.makeCookie() {
            try credentialStore.saveCookie(cookie, for: baseURL, username: username)
            await webClient.setCookie(cookie)
            await storyWebClient.setCookie(cookie)
            guard isEntitled, isCurrentSession(generation) else {
                return
            }
        }

        let previousUsername = self.username
        coordinatedAuthenticationUsername = nil
        if previousUsername != username || needsAuthenticatedContentRefresh {
            needsAuthenticatedContentRefresh = false
            contentRefresher.invalidate(authenticationChanged: true)
            // Install authenticated controls before exposing signed-in actions.
            // This retains the story WebView and refreshes its existing document.
            storyWebClient.reloadIfNeeded()
        }
        state = .signedIn(username: username)
        errorMessage = nil
        lastValidatedAt = Date()
        if let cookie = await sessionCookie() {
            await coordinator.didAuthenticate(
                username: username,
                cookie: cookie,
                source: self
            )
        }
        guard isCurrentSession(generation) else {
            return
        }
        await loadAvatarIfNeeded(for: username, generation: generation)
    }

    private func captureSessionFromWebView() async {
        await captureSession(from: webClient)
    }

    private func captureSession(from client: LobstersWebViewClient) async {
        guard isEntitled,
              activeAction != .signOut,
              Self.shouldCaptureSession(
                state: state,
                coordinatedAuthenticationUsername: coordinatedAuthenticationUsername
              ) else {
            return
        }
        let generation = sessionGeneration
        guard isCurrentSession(generation) else {
            return
        }

        do {
            let value = try await client.evaluateJavaScript(
                "document.body?.dataset?.username || ''"
            )
            guard isCurrentSession(generation) else {
                return
            }
            guard let username = value as? String, !username.isEmpty else {
                if coordinatedAuthenticationUsername != nil {
                    coordinatedAuthenticationUsername = nil
                    webClient.reloadIfNeeded()
                    return
                }
                if isAuthenticated {
                    try await recoverSessionAfterAnonymousPage(
                        in: client,
                        generation: generation
                    )
                }
                return
            }

            let cookies = await client.allCookies()
            guard isCurrentSession(generation) else {
                return
            }
            guard let sessionCookie = cookies.first(where: {
                StoredLobstersCookie($0, for: baseURL) != nil
            }) else {
                if isAuthenticated {
                    try await recoverSessionAfterAnonymousPage(
                        in: client,
                        generation: generation
                    )
                }
                return
            }

            if isAuthenticated,
               let saved = try credentialStore.loadCookie(for: baseURL),
               saved.value != sessionCookie.value {
                // Another WebView can change the shared jar while this document
                // still shows the old identity. Validate before replacing backup.
                try await validateSession(generation: generation)
                return
            }
            try credentialStore.saveCookie(sessionCookie, for: baseURL, username: username)
            let previousUsername = self.username
            coordinatedAuthenticationUsername = nil
            if previousUsername != username || needsAuthenticatedContentRefresh {
                needsAuthenticatedContentRefresh = false
                contentRefresher.invalidate(authenticationChanged: true)
                // The shared data store now has the authenticated cookie, but a
                // retained story document may still contain anonymous controls.
                storyWebClient.reloadIfNeeded()
            }
            state = .signedIn(username: username)
            lastValidatedAt = Date()
            await coordinator.didAuthenticate(
                username: username,
                cookie: sessionCookie,
                source: self
            )
            guard isCurrentSession(generation) else {
                return
            }
            await loadAvatarIfNeeded(for: username, generation: generation)
        } catch is CancellationError {
            return
        } catch LobstersWebViewClient.ClientError.pageUnavailable {
            // The page can change between a navigation callback and this
            // deferred session capture. The next completed page will capture
            // the session, so this is not a user-visible login failure.
            return
        } catch {
            if isCurrentSession(generation) {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func recoverSessionAfterAnonymousPage(
        in client: LobstersWebViewClient,
        generation: UInt
    ) async throws {
        let saved = try credentialStore.loadCookie(for: baseURL)
        let browserCookies = await client.allCookies()
        let hadSavedCookie = browserCookies.contains {
            $0.name == saved?.name && $0.value == saved?.value
        }
        try await validateSession(generation: generation)
        guard isCurrentSession(generation), isAuthenticated else {
            return
        }
        // A missing identity marker with the correct cookie may be a markup
        // change. Repeated reloads cannot fix that and would create a request loop.
        if !hadSavedCookie { client.reloadIfNeeded() }
    }

    private func logoutRequestedFromWebpage() {
        // A user submitting Lobsters' own logout form must not have their old
        // cookie recovered. App-initiated logout already performs this cleanup.
        guard activeAction != .signOut, let username else {
            return
        }
        sessionGeneration &+= 1
        coordinatedAuthenticationUsername = nil
        state = .signingOut(username: username)
        Task {
            do {
                try await clearSession(reloadWidgets: true)
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    private func loadAvatarIfNeeded(for username: String, generation: UInt) async {
        if self.username == username, avatarImage != nil {
            return
        }

        do {
            guard let avatar = try await avatarLoader.avatar(for: username) else {
                self.avatarURL = nil
                self.avatarImage = nil
                return
            }
            guard isCurrentSession(generation) else {
                return
            }
            self.avatarURL = avatar.url
            self.avatarImage = avatar.image
        } catch {
            if isCurrentSession(generation) {
                avatarURL = nil
                avatarImage = nil
            }
        }
    }

    private func clearSession(reloadWidgets: Bool) async throws {
        needsConnectivityValidation = false
        var credentialError: Error?
        do {
            try credentialStore.deleteCookie(for: baseURL)
        } catch {
            credentialError = error
        }

        await coordinator.didSignOut(source: self)
        contentRefresher.invalidate(reloadWidgets: reloadWidgets, authenticationChanged: true)
        if let credentialError {
            throw credentialError
        }
    }

    private func isCurrentSession(_ generation: UInt) -> Bool {
        generation == sessionGeneration
    }

    static func shouldCaptureSession(
        state: State,
        coordinatedAuthenticationUsername: String?
    ) -> Bool {
        if coordinatedAuthenticationUsername != nil {
            return true
        }
        switch state {
        case .signingIn, .signedIn:
            return true
        case .checking, .signedOut, .signingOut, .unavailable:
            return false
        }
    }

    fileprivate func applyCoordinatedAuthentication(
        username: String,
        cookie: HTTPCookie
    ) async {
        guard isEntitled, activeAction != .signOut else {
            return
        }
        await webClient.setCookie(cookie)
        await storyWebClient.setCookie(cookie)
        guard isEntitled, activeAction != .signOut else {
            return
        }
        if self.username == username, isAuthenticated {
            return
        }

        sessionGeneration &+= 1
        let generation = sessionGeneration
        coordinatedAuthenticationUsername = username
        webClient.reloadIfNeeded()
        storyWebClient.reloadIfNeeded()
        state = .signedIn(username: username)
        await loadAvatarIfNeeded(for: username, generation: generation)
    }

    fileprivate func applyCoordinatedSignOut(completeWaiters: Bool) async {
        needsAuthenticatedContentRefresh = false
        sessionGeneration &+= 1
        restoreSelectedPageWhenPrimaryNavigationFinishes = false
        for client in [webClient, storyWebClient] {
            for cookie in await client.allCookies()
            where StoredLobstersCookie(cookie, for: baseURL) != nil {
                await client.deleteCookie(cookie)
            }
        }

        state = .signedOut
        avatarURL = nil
        avatarImage = nil
        coordinatedAuthenticationUsername = nil
        signOutRequested = false
        if completeWaiters {
            resumeSignOutWaiters()
        }
        webClient.reloadIfNeeded()
        storyWebClient.reloadIfNeeded()
    }

    private func sessionCookie() async -> HTTPCookie? {
        let cookies = await webClient.allCookies()
        return cookies.first(where: {
            guard let stored = StoredLobstersCookie($0, for: baseURL) else { return false }
            return !stored.isExpired
        })
    }

}

@MainActor
final class LobstersSessionCoordinator {
    static let shared = LobstersSessionCoordinator()

    private final class WeakSession {
        weak var value: LobstersSession?

        init(_ value: LobstersSession) {
            self.value = value
        }
    }

    private var sessions = [WeakSession]()

    func register(_ session: LobstersSession) {
        compactSessions()
        guard !sessions.contains(where: { $0.value === session }) else {
            return
        }
        sessions.append(WeakSession(session))
    }

    func didAuthenticate(
        username: String,
        cookie: HTTPCookie,
        source: LobstersSession
    ) async {
        compactSessions()
        for session in sessions.compactMap(\.value) where session !== source {
            await session.applyCoordinatedAuthentication(
                username: username,
                cookie: cookie
            )
        }
    }

    func didSignOut(source: LobstersSession) async {
        compactSessions()
        for session in sessions.compactMap(\.value) {
            await session.applyCoordinatedSignOut(
                completeWaiters: session !== source
            )
        }
    }

    func didSave(shortID: String, change: LobstersSession.StoryInteractionConfirmation, username: String,
                 merged: Bool? = false, aliases: [String] = [], observedMerges: Set<String> = []) {
        compactSessions()
        for session in sessions.compactMap(\.value) where session.isAuthenticated && session.username == username {
            session.confirmSave(shortID: shortID, change: change, merged: merged,
                                aliases: aliases, observedMerges: observedMerges)
        }
    }

    func savedLists(for username: String?) -> [SavedStoriesFetcher] {
        sessions.compactMap { $0.value?.savedStories(forProfile: username) }
    }

    private func compactSessions() {
        sessions.removeAll(where: { $0.value == nil })
    }
}
