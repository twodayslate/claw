import WebKit
import XCTest
@testable import claw

/// Bookmark fixtures use the same request path and authenticated HTML parser as the app.
private func bookmarkRow(_ id: String, _ source: StoryListPage, merged: Bool = false) -> NewestStory {
    var row = NewestStory.placeholder
    row.short_id = id
    row.listPage = source
    row.submitter_user = "test"
    row.membership = merged ? .merged(count: 2) : .standalone
    row.user_saved = false
    row.swipeStateRequestStartedAt = Date()
    return row
}

private func unrelatedNewestRows() -> [NewestStory] {
    (1...6).map { index in
        var row = bookmarkRow("item\(index)", .newest(1))
        row.submitter_user = "author\(index)"
        return row
    }
}

private func form(_ id: String, saved: Bool = false, merged: Bool = false, count: Int? = 2) -> String {
    let label = count.map(String.init) ?? "merged"
    let marker = merged ? #"<span class="merge">\#(label)</span>"# : ""
    return """
    <li id="story_\(id)">\(marker)
    <form class="saver" action="/stories/\(id)/\(saved ? "unsave" : "save")"></form></li>
    """
}

private func bookmarkPage(_ content: String, token: String = "token", username: String = "alice") -> String {
    #"<meta name="csrf-token" content="\#(token)"><body data-username="\#(username)">\#(content)</body>"#
}

private func stubRequests(_ response: @escaping (URLRequest, URL) throws -> String) {
    WebpageURLProtocol.requestHandler = { request in
        let url = try XCTUnwrap(request.url)
        XCTAssertFalse(url.path.hasPrefix("/s/") || url.path.hasPrefix("/newest"), url.path)
        let body = try response(request, url)
        return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
    }
}

/// Simulate a topic saved through any of its submissions. Tests decide which
/// forms appear on each list and can change the topic between requests.
private final class BookmarkSite {
    var saved = false
    var paths: [String] = []

    init(rows: @escaping (_ path: String, _ saved: Bool) throws -> String) {
        stubRequests { [self] request, url in
            let path = url.path == "/" ? "" : url.path
            paths.append(path)
            if request.httpMethod == "POST" {
                XCTAssertEqual(request.value(forHTTPHeaderField: "X-CSRF-Token"), "token")
                saved = path.hasSuffix("/save")
                return #"{"saved":\#(saved)}"#
            }
            return try bookmarkPage(rows(path, saved))
        }
    }
}

extension WebpageFetcherTests {
    @MainActor
    private func withBookmarkSession(
        pendingRequests: Bool = false,
        _ test: (LobstersSession, LobstersPageLoader) async throws -> Void
    ) async throws {
        let base = APIConfiguration.shared.baseURL
        let store = LobstersCredentialStore(service: "claw.tests.bookmark.\(UUID())", accessGroup: nil)
        defer { try? store.deleteCookie(for: base) }
        let cookie = try XCTUnwrap(HTTPCookie(properties: [
            .name: LobstersCredentialStore.cookieName, .value: "bookmark-test",
            .domain: base.host!, .path: "/"
        ]))
        try store.saveCookie(cookie, for: base, username: "alice")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = pendingRequests ? [PendingWebpageURLProtocol.self] : [WebpageURLProtocol.self]
        let network = URLSession(configuration: config)
        defer {
            PendingWebpageURLProtocol.onLoad = nil
            WebpageURLProtocol.requestHandler = nil
            network.invalidateAndCancel()
        }
        let loader = LobstersPageLoader(session: network, credentialStore: store,
            storedCredentialPolicy: .always, throttle: LobstersRequestThrottle(minimumInterval: 0))
        let coordinator = LobstersSessionCoordinator()
        let dataStore = WKWebsiteDataStore.nonPersistent()
        let session = LobstersSession(credentialStore: store, pageLoader: loader,
            webClient: LobstersWebViewClient(dataStore: dataStore),
            storyWebClient: LobstersWebViewClient(dataStore: dataStore),
            avatarLoader: LobstersAvatarLoader(pageLoader: loader),
            contentRefresher: LobstersContentRefresher(refreshLiveContent: {
                XCTFail("A bookmark must not reload retained discussions")
            }), coordinator: coordinator)
        let source = LobstersSession(coordinator: coordinator)
        session.setEntitlementAvailable(true)
        PendingWebpageURLProtocol.onLoad = { $0.respond(with: "") }
        stubRequests { _, url in
            XCTAssertEqual(url.path, "/~alice")
            return ""
        }
        await coordinator.didAuthenticate(username: "alice", cookie: cookie, source: source)
        try await test(session, loader)
    }

    @MainActor
    func testBookmarkStoreOrdersResponsesByRequestStartAcrossScreens() {
        let store = BookmarkStore(username: "alice", pageLoader: .shared)
        var profile = NewestStory.placeholder
        profile.short_id = "story"
        XCTAssertEqual(store.state(for: profile), .unknown)

        for desired in [true, false] {
            var feed = bookmarkRow(profile.id, .hottest(1))
            feed.user_saved = !desired
            store.confirm(profile.id, saved: desired, membership: .standalone)
            // This feed request started before the action and completed after it.
            store.observe(feed)
            XCTAssertEqual(store.state(for: feed).value, desired)
            XCTAssertEqual(store.state(for: profile).value, desired)

            // A newer read may return the same bytes after an external reversal.
            feed.swipeStateRequestStartedAt = Date()
            store.observe(feed)
            XCTAssertEqual(store.state(for: feed).value, !desired)
            XCTAssertEqual(store.state(for: profile).value, !desired)
        }
    }

    @MainActor
    func testInterruptedListBookmarkKeepsResolvedActionForRetry() async throws {
        try await withBookmarkSession { session, _ in
            var row = NewestStory.placeholder
            row.short_id = "item"
            row.listPage = .submitted("test", 1)
            var saved = false
            var posts: [String] = []
            var interruptLookup = true
            var interruptPost = false
            stubRequests { request, url in
                if request.httpMethod == "POST" {
                    posts.append(url.path)
                    saved = url.lastPathComponent == "save"
                    // The server commits the first attempt but we lose its response.
                    if interruptPost { throw URLError(.cancelled) }
                    return #"{"saved":\#(saved)}"#
                } else {
                    XCTAssertEqual(url.path, "/~test/stories")
                    if interruptLookup { throw URLError(.cancelled) }
                    return bookmarkPage(form("item", saved: saved))
                }
            }
            do {
                try await session.saveFromList(row, desiredState: nil)
                XCTFail("An interrupted lookup should offer a retry")
            } catch LobstersSession.SessionError.storyActionFailed {}
            XCTAssertTrue(posts.isEmpty)
            interruptLookup = false
            for desired in [true, false] {
                interruptPost = true
                let previous = session.isSaved(row)
                do {
                    try await session.saveFromList(row, desiredState: nil)
                    XCTFail("Wait for the user to retry an unconfirmed action")
                } catch let failure as LobstersSession.SaveFailure {
                    XCTAssertFalse(Task.isCancelled)
                    XCTAssertEqual(session.isSaved(row), previous)
                    XCTAssertEqual(saved, desired)
                    XCTAssertEqual(failure.desiredState, desired)
                    interruptPost = false
                    try await session.saveFromList(row, desiredState: failure.desiredState)
                }
                XCTAssertEqual(saved, desired)
                XCTAssertEqual(session.isSaved(row), desired)
            }
            XCTAssertEqual(posts, ["/stories/item/save", "/stories/item/save",
                                   "/stories/item/unsave", "/stories/item/unsave"])
        }
    }

    @MainActor
    func testCancellingListBookmarkTaskDoesNotOfferRetry() async throws {
        try await withBookmarkSession { session, _ in
            let row = NewestStory.placeholder
            let task = Task { try await session.saveFromList(row, desiredState: true) }
            stubRequests { request, _ in
                if request.httpMethod == "POST" {
                    task.cancel()
                    throw URLError(.cancelled)
                }
                return bookmarkPage("")
            }
            do {
                try await task.value
                XCTFail("The caller cancelled the save")
            } catch is CancellationError {}
            XCTAssertTrue(task.isCancelled)
            XCTAssertNil(session.isSaved(row))
        }
    }

    @MainActor
    func testExplicitBookmarkSurvivesRenamedSubmitter() async throws {
        try await withBookmarkSession { session, _ in
            var row = bookmarkRow("item", .newest(1))
            row.submitter_user = "oldname"
            var paths: [String] = []
            var status = 404
            WebpageURLProtocol.requestHandler = { request in
                let url = try XCTUnwrap(request.url)
                let path = url.path == "/" ? "" : url.path
                paths.append(path)
                let body: String
                switch path {
                case "/~oldname/stories":
                    return (HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!, Data())
                case "":
                    body = bookmarkPage("", token: "fresh")
                case "/stories/item/save", "/stories/item/unsave":
                    XCTAssertEqual(request.httpMethod, "POST")
                    XCTAssertEqual(request.value(forHTTPHeaderField: "X-CSRF-Token"), "fresh")
                    body = #"{"saved":\#(path.hasSuffix("/save"))}"#
                default:
                    XCTFail("Unexpected bookmark request \(path)")
                    throw URLError(.badURL)
                }
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
            }

            for desired in [true, false] {
                paths.removeAll()
                try await session.saveFromList(row, desiredState: desired)
                XCTAssertEqual(session.isSaved(row), desired)
                XCTAssertEqual(paths, ["/~oldname/stories", "", "/stories/item/\(desired ? "save" : "unsave")"])
            }
            for desired: Bool? in [nil, true] {
                paths.removeAll()
                status = desired == nil ? 404 : 403
                do {
                    try await session.saveFromList(row, desiredState: desired)
                    XCTFail("Do not guess the action or bypass a forbidden response")
                } catch LobstersPageLoaderError.unsuccessfulStatusCode(let code) {
                    XCTAssertEqual(code, status)
                }
                XCTAssertEqual(paths, ["/~oldname/stories"])
            }
        }
    }

    @MainActor
    func testRetainedHeadlineFollowsMergeToNeighboringPage() async throws {
        try await withBookmarkSession { session, _ in
            var lead = bookmarkRow("lead", .hottest(1))
            lead.swipeStateRequestStartedAt = try XCTUnwrap(session.bookmarks?.savedStories.signedInAt)
            let other = bookmarkRow("other", .hottest(1))
            let sub = bookmarkRow("sub", .newest(1), merged: true)
            let site = BookmarkSite { path, saved in
                switch path {
                case "": return form("other")
                case "/page/2": return form("lead", saved: saved, merged: true)
                default: throw URLError(.badURL)
                }
            }
            try await session.saveFromList(sub, desiredState: true)
            await session.refreshBookmark(for: other)
            XCTAssertEqual(session.isSaved(other), false, "The token page already verified this standalone row")
            XCTAssertEqual(site.paths, ["", "/stories/sub/save"])
            XCTAssertNil(session.isSaved(lead), "The token page did not contain the displaced headline")
            await session.refreshBookmark(for: lead)
            await session.refreshBookmark(for: lead)
            XCTAssertEqual(session.isSaved(lead), true)
            XCTAssertEqual(session.isSaved(other), false)
            XCTAssertEqual(site.paths, ["", "/stories/sub/save", "", "/page/2"])
        }
    }

    @MainActor
    func testOpenDiscussionDiscoversMergeAfterLoading() async throws {
        try await withBookmarkSession { session, _ in
            let html = """
            <li class="story" data-shortid="sub">
              <span class="link"><a class="u-url" href="/s/sub">Submission</a></span>
              <div class="byline"><a href="/~author">author</a></div>
              <form class="saver" action="/stories/sub/save"></form>
            </li>
            """
            var detail = try StoryHTMLParser.parse(html, pageURL: APIConfiguration.shared.storyURL(shortId: "sub"))
            detail.swipeStateRequestStartedAt = Date()
            XCTAssertEqual(detail.isMerged, false)
            let lead = bookmarkRow("lead", .hottest(1), merged: true)
            let site = BookmarkSite { path, saved in
                switch path {
                case "": return ""
                case "/~author/stories": return form("sub", saved: saved, merged: true)
                default: throw URLError(.badURL)
                }
            }
            await session.refreshBookmark(for: detail)
            XCTAssertTrue(site.paths.isEmpty)
            for desired in [true, false] {
                site.paths.removeAll()
                try await session.saveFromList(lead, desiredState: desired)
                await session.refreshBookmark(for: detail)
                await session.refreshBookmark(for: detail)
                XCTAssertEqual(session.isSaved(detail), desired)
                XCTAssertEqual(site.paths, ["", "/stories/lead/\(desired ? "save" : "unsave")", "/~author/stories"])
            }
        }
    }

    @MainActor
    func testRetainedHeadlineDiscoversMergeAfterFeedLoaded() async throws {
        try await withBookmarkSession { session, _ in
            let lead = bookmarkRow("lead", .hottest(1))
            let older = bookmarkRow("older", .hottest(2))
            let other = bookmarkRow("other", .hottest(1))
            let sub = bookmarkRow("sub", .newest(1), merged: true)
            let site = BookmarkSite { path, saved in
                let id = path.isEmpty ? "lead" : "older"
                return form(id, saved: saved, merged: true) + form("other")
            }
            XCTAssertEqual(session.isSaved(lead), false)
            for desired in [true, false] {
                site.paths.removeAll()
                try await session.saveFromList(sub, desiredState: desired)
                XCTAssertNil(session.isSaved(lead), "Do not offer the old action before checking the topic")
                await session.refreshBookmark(for: other)
                await session.refreshBookmark(for: lead)
                await session.refreshBookmark(for: older)
                await session.refreshBookmark(for: older)
                XCTAssertEqual(session.isSaved(lead), desired)
                XCTAssertEqual(session.isSaved(older), desired)
                XCTAssertEqual(session.isSaved(other), false)
                XCTAssertEqual(site.paths, ["", "/stories/sub/\(desired ? "save" : "unsave")", "", "/page/2"])
            }
        }
    }

    @MainActor
    func testRetainedNewestDiscoversMergeThroughSharedSubmitterPages() async throws {
        try await withBookmarkSession { session, _ in
            let sub = bookmarkRow("sub", .newest(1))
            let ordinary = bookmarkRow("ordinary", .newest(1))
            let older = bookmarkRow("older", .newest(2))
            let lead = bookmarkRow("lead", .hottest(1), merged: true)
            let site = BookmarkSite { path, saved in
                switch path {
                case "": return form("lead", saved: saved, merged: true)
                case "/~test/stories":
                    return form("sub", saved: saved, merged: true) + form("ordinary")
                        + #"<a rel="next" href="/~test/stories/page/2">Next</a>"#
                case "/~test/stories/page/2": return form("older", saved: saved, merged: true)
                default: throw URLError(.badURL)
                }
            }
            await session.refreshBookmark(for: sub)
            XCTAssertTrue(site.paths.isEmpty)
            for desired in [true, false] {
                site.paths.removeAll()
                try await session.saveFromList(lead, desiredState: desired)
                await session.refreshBookmark(for: ordinary)
                await session.refreshBookmark(for: sub)
                XCTAssertEqual(session.isSaved(sub), desired)
                XCTAssertEqual(session.isSaved(ordinary), false)
                XCTAssertEqual(site.paths, ["", "/stories/lead/\(desired ? "save" : "unsave")", "/~test/stories"])
                await session.refreshBookmark(for: older)
                await session.refreshBookmark(for: older)
                XCTAssertEqual(session.isSaved(older), desired)
                XCTAssertEqual(site.paths.dropFirst(3), ["/~test/stories/page/2"])
            }
        }
    }

    @MainActor
    func testSaveOnRetainedNewestSubmissionChecksForMergeBeforeUpdatingHeadline() async throws {
        try await withBookmarkSession { session, _ in
            let sub = bookmarkRow("sub", .newest(1))
            let lead = bookmarkRow("lead", .hottest(1), merged: true)
            var moved = true
            let site = BookmarkSite { path, saved in
                switch path {
                case "": return form("lead", saved: saved, merged: true)
                case "/~test/stories": return moved ? form("other") : form("sub", saved: saved, merged: true)
                default: throw URLError(.badURL)
                }
            }
            for desired in [true, false] {
                site.paths.removeAll()
                try await session.saveFromList(sub, desiredState: desired)
                XCTAssertEqual(session.isSaved(sub), desired)
                XCTAssertNil(session.isSaved(lead))
                await session.refreshBookmark(for: lead)
                XCTAssertEqual(session.isSaved(lead), desired)
                XCTAssertEqual(site.paths, ["/~test/stories", "/stories/sub/\(desired ? "save" : "unsave")", ""])
                moved = false
            }
        }
    }

    @MainActor
    func testDisplacedHottestSubmissionUsesAuthorAfterMerge() async throws {
        try await withBookmarkSession { session, _ in
            let lead = bookmarkRow("lead", .hottest(1))
            let sub = bookmarkRow("sub", .hottest(1))
            let site = BookmarkSite { path, saved in
                switch path {
                case "": return form("lead", saved: saved, merged: true)
                case "/page/2", "/hidden": return ""
                case "/~test/stories": return form("sub", saved: saved, merged: true)
                default: throw URLError(.badURL)
                }
            }
            try await session.saveFromList(lead, desiredState: true)
            XCTAssertNil(session.isSaved(sub))
            await session.refreshBookmark(for: sub)
            XCTAssertEqual(session.isSaved(sub), true)
            XCTAssertEqual(site.paths.last, "/~test/stories")
        }
    }

    @MainActor
    func testMergedProfileRechecksConfirmationWithoutFeedTimestamp() async throws {
        try await withBookmarkSession { session, _ in
            var sub = NewestStory.placeholder
            sub.short_id = "sub"
            sub.listPage = .submitted("test", 1)
            var merged = false
            let site = BookmarkSite { path, saved in
                switch path {
                case "/~test/stories": return form("sub", saved: saved, merged: merged)
                case "": return form("lead", saved: saved, merged: merged)
                default: throw URLError(.badURL)
                }
            }
            try await session.saveFromList(sub, desiredState: nil)
            XCTAssertEqual(session.isSaved(sub), true)
            merged = true
            try await session.saveFromList(bookmarkRow("lead", .hottest(1), merged: true), desiredState: false)
            XCTAssertNil(session.isSaved(sub))
            await session.refreshBookmark(for: sub)
            XCTAssertEqual(session.isSaved(sub), false)
            XCTAssertEqual(site.paths.last, "/~test/stories")
        }
    }

    @MainActor
    func testFirstSavedHeadlineRechecksPreviouslyStandaloneNewestRow() async throws {
        try await withBookmarkSession { session, _ in
            var unrelated = bookmarkRow("unrelated", .newest(1))
            unrelated.submitter_user = "other"
            let sub = bookmarkRow("sub", .newest(1))
            await session.refreshBookmark(for: unrelated)
            await session.refreshBookmark(for: sub)
            var lead = bookmarkRow("lead", .hottest(1), merged: true)
            lead.user_saved = true
            let site = BookmarkSite { path, _ in
                switch path {
                case "/~other/stories": return form("unrelated")
                case "/~test/stories": return form("sub", saved: true, merged: true)
                default: throw URLError(.badURL)
                }
            }
            await session.refreshBookmark(for: lead)
            XCTAssertNil(session.isSaved(sub))
            // SwiftUI may resume an unrelated author's row first on tab return.
            await session.refreshBookmark(for: unrelated)
            await session.refreshBookmark(for: sub)
            XCTAssertEqual(session.isSaved(unrelated), false)
            XCTAssertEqual(session.isSaved(sub), true)
            XCTAssertEqual(site.paths, ["/~other/stories", "/~test/stories"])
        }
    }

    @MainActor
    func testSaveAfterDiscoveringUnsavedMergeChecksOlderStandaloneRow() async throws {
        try await withBookmarkSession { session, _ in
            var sub = bookmarkRow("sub", .newest(1))
            sub.swipeStateRequestStartedAt = try XCTUnwrap(session.bookmarks?.savedStories.signedInAt)
            await session.refreshBookmark(for: sub)
            var lead = bookmarkRow("lead", .hottest(1), merged: true)
            await session.refreshBookmark(for: lead)
            XCTAssertEqual(session.isSaved(sub), false)
            let later = bookmarkRow("later", .newest(1))
            await session.refreshBookmark(for: later)
            // Reading the same headline again must not move the merge boundary.
            lead.swipeStateRequestStartedAt = Date()
            await session.refreshBookmark(for: lead)
            let site = BookmarkSite { path, saved in
                switch path {
                case "": return form("lead", saved: saved, merged: true)
                case "/~test/stories": return form("sub", saved: saved, merged: true)
                default: throw URLError(.badURL)
                }
            }
            try await session.saveFromList(lead, desiredState: true)
            XCTAssertEqual(session.isSaved(lead), true)
            XCTAssertEqual(session.isSaved(later), false)
            XCTAssertNil(session.isSaved(sub))
            await session.refreshBookmark(for: sub)
            XCTAssertEqual(session.isSaved(sub), true)
            XCTAssertEqual(site.paths, ["", "/stories/lead/save", "/~test/stories"])
        }
    }

    @MainActor
    func testExpandingMergeRechecksNewerStandaloneSubmission() async throws {
        for refreshBeforeSave in [true, false] {
            try await withBookmarkSession { session, _ in
                let url = APIConfiguration.shared.hottestWebpageURL()
                func headline(_ count: Int) throws -> NewestStory {
                    let html = """
                    <ol class="stories"><li class="story" data-shortid="lead">
                      <h2 class="link"><a class="u-url" href="/s/lead">Headline</a></h2>
                      <span class="merge">\(count)</span></li></ol>
                    """
                    let page = try StoryListHTMLParser.parse(html, pageURL: url)
                        .recordingRequestStarted(at: Date(), page: .hottest(1))
                    return try XCTUnwrap(page.stories.first)
                }
                var lead = try headline(2)
                await session.refreshBookmark(for: lead)
                let sub = bookmarkRow("sub", .newest(1))
                await session.refreshBookmark(for: sub)
                if refreshBeforeSave {
                    lead = try headline(3)
                    await session.refreshBookmark(for: lead)
                }
                let site = BookmarkSite { path, saved in
                    switch path {
                    case "":
                        return form("lead", saved: saved, merged: true, count: 3)
                    case "/~test/stories": return form("sub", saved: saved, merged: true)
                    default: throw URLError(.badURL)
                    }
                }
                try await session.saveFromList(lead, desiredState: true)
                XCTAssertNil(session.isSaved(sub))
                await session.refreshBookmark(for: sub)
                XCTAssertEqual(session.isSaved(sub), true)
                XCTAssertEqual(site.paths, ["", "/stories/lead/save", "/~test/stories"])
            }
        }
    }

    @MainActor
    func testSavingSecondaryUsesMergeEvidenceFromTokenPage() async throws {
        for sawHeadline in [true, false] {
            try await withBookmarkSession { session, _ in
                let lead = bookmarkRow("lead", .hottest(1), merged: true)
                if sawHeadline { await session.refreshBookmark(for: lead) }
                var early = bookmarkRow("early", .newest(1), merged: true)
                early.membership = .merged(count: nil)
                early.submitter_user = "another"
                var later = bookmarkRow("later", .newest(1))
                later.swipeStateRequestStartedAt = early.swipeStateRequestStartedAt
                await session.refreshBookmark(for: early)
                await session.refreshBookmark(for: later)

                // Another author joins the topic. Hottest only lists its headline.
                let site = BookmarkSite { path, saved in
                    switch path {
                    case "": return form("lead", saved: saved, merged: true, count: 3)
                    case "/~test/stories": return form("later", saved: saved, merged: true)
                    default: throw URLError(.badURL)
                    }
                }
                try await session.saveFromList(early, desiredState: true)
                XCTAssertNil(session.isSaved(later))
                await session.refreshBookmark(for: later)
                XCTAssertEqual(session.isSaved(later), true)
                XCTAssertEqual(session.isSaved(early), true)
                XCTAssertEqual(site.paths, ["", "/stories/early/save", "/~test/stories"])
            }
        }
    }

    @MainActor
    func testBookmarkLookupRetainsAnswersFromEveryPage() async throws {
        try await withBookmarkSession { session, _ in
            let first = bookmarkRow("first", .hottest(1))
            let target = bookmarkRow("target", .hottest(1))
            let last = bookmarkRow("last", .hottest(2))
            let site = BookmarkSite { path, _ in
                switch path {
                case "": return form("first", saved: true)
                case "/page/2": return form("target") + form("last", saved: true)
                default: throw URLError(.badURL)
                }
            }
            try await session.saveFromList(target, desiredState: nil)
            XCTAssertEqual(session.isSaved(first), true)
            XCTAssertEqual(session.isSaved(last), true)
            XCTAssertEqual(session.isSaved(target), true)
            XCTAssertEqual(site.paths, ["", "/page/2", "/stories/target/save"])
        }
    }

    @MainActor
    func testLookupDoesNotOverwriteAFresherPageWhilePosting() async throws {
        try await withBookmarkSession(pendingRequests: true) { session, _ in
            let lead = bookmarkRow("lead", .hottest(1), merged: true)
            let posting = expectation(description: "The token page was read")
            var pending: PendingWebpageURLProtocol?
            PendingWebpageURLProtocol.onLoad = { request in
                if request.request.httpMethod == "POST" {
                    pending = request
                    posting.fulfill()
                } else {
                    request.respond(with: bookmarkPage(form("lead", merged: true) + form("other", saved: true)))
                }
            }
            let save = Task { try await session.saveFromList(lead, desiredState: true) }
            await fulfillment(of: [posting], timeout: 5)
            // A concurrent refresh shows a split and a different bookmark on another row.
            let detached = bookmarkRow("lead", .hottest(1))
            let other = bookmarkRow("other", .hottest(1))
            let sub = bookmarkRow("sub", .newest(1), merged: true)
            for row in [detached, other, sub] { await session.refreshBookmark(for: row) }
            try XCTUnwrap(pending).respond(with: #"{"saved":true}"#)
            try await save.value
            XCTAssertEqual(session.isSaved(lead), true)
            XCTAssertEqual(session.isSaved(other), false)
            XCTAssertEqual(session.isSaved(sub), false, "The POST did not reconfirm the old merge marker")
        }
    }

    @MainActor
    func testNewerMergeMarkerSurvivesAConcurrentListSaveInEitherOrder() async throws {
        for deliverAfterSave in [false, true] {
            try await withBookmarkSession(pendingRequests: true) { session, _ in
                let lead = bookmarkRow("lead", .hottest(1))
                let sub = bookmarkRow("sub", .newest(1))
                for row in [lead, sub] { await session.refreshBookmark(for: row) }
                let posting = expectation(description: "Read the standalone form")
                var pending: PendingWebpageURLProtocol?
                PendingWebpageURLProtocol.onLoad = { request in
                    if request.request.httpMethod == "POST" {
                        pending = request
                        posting.fulfill()
                    } else {
                        request.respond(with: bookmarkPage(form("lead")))
                    }
                }
                let save = Task { try await session.saveFromList(lead, desiredState: true) }
                await fulfillment(of: [posting], timeout: 5)
                let merged = bookmarkRow("lead", .hottest(1), merged: true)
                if !deliverAfterSave { await session.refreshBookmark(for: merged) }
                try XCTUnwrap(pending).respond(with: #"{"saved":true}"#)
                try await save.value
                if deliverAfterSave { await session.refreshBookmark(for: merged) }

                XCTAssertEqual(session.isSaved(merged), true, "The POST supplies the bookmark")
                XCTAssertNil(session.isSaved(sub), "The intervening feed supplies the merge")
                PendingWebpageURLProtocol.onLoad = { request in
                    XCTAssertEqual(request.request.url?.path, "/~test/stories")
                    request.respond(with: bookmarkPage(form("sub", saved: true, merged: true, count: nil)))
                }
                await session.refreshBookmark(for: sub)
                XCTAssertEqual(session.isSaved(sub), true)
            }
        }
    }

    @MainActor
    func testDiscussionConfirmationKeepsMergeObservedAfterFormLoad() {
        let store = BookmarkStore(username: "alice", pageLoader: .shared)
        let sub = bookmarkRow("sub", .newest(1))
        store.observe(sub)
        let formStarted = Date()
        let lead = bookmarkRow("lead", .hottest(1), merged: true)
        store.observe(lead)
        store.confirm(lead.id, saved: true, membership: .standalone, membershipObservedAt: formStarted)
        XCTAssertEqual(store.state(for: lead), .saved)
        XCTAssertEqual(store.state(for: sub), .unknown)
        XCTAssertTrue(store.needsRefresh(sub))
    }

    @MainActor
    func testLateSplitKeepsConfirmedBookmarkAndUsesActualSplitTime() {
        let store = BookmarkStore(username: "alice", pageLoader: .shared)
        let lead = bookmarkRow("lead", .hottest(1), merged: true)
        store.observe(lead)
        let form = BookmarkClient.Snapshot(started: Date(), byID: [
            lead.id: .init(saved: false, membership: .merged(count: 2))
        ])
        let detached = bookmarkRow("lead", .hottest(1))
        let later = bookmarkRow("later", .newest(1), merged: true)
        store.observe(later)
        store.confirm(lead.id, saved: true, snapshots: [form])
        store.observe(detached)
        store.observe(lead)
        XCTAssertEqual(store.state(for: lead), .saved)
        XCTAssertEqual(store.state(for: later), .unsaved)
    }

    @MainActor
    func testExplicitSaveFollowsMovedStoryWithoutInvalidatingOtherAuthors() async throws {
        try await withBookmarkSession { session, _ in
            let lead = bookmarkRow("lead", .hottest(1))
            let others = unrelatedNewestRows()
            for row in [lead] + others { await session.refreshBookmark(for: row) }
            let site = BookmarkSite { path, _ in
                switch path {
                case "": return form("replacement")
                case "/page/2": return form("lead")
                default: throw URLError(.badURL)
                }
            }
            try await session.saveFromList(lead, desiredState: true)
            XCTAssertEqual(session.isSaved(lead), true)
            XCTAssertTrue(others.allSatisfy { session.isSaved($0) == false })
            for row in others { await session.refreshBookmark(for: row) }
            XCTAssertEqual(site.paths, ["", "/page/2", "/stories/lead/save"])
        }
    }

    @MainActor
    func testMissingFormDoesNotInventAMergeOrPreventAnExplicitSave() async throws {
        for source in [StoryListPage.newest(1), .hottest(1)] {
            try await withBookmarkSession { session, _ in
                let item = bookmarkRow("item", source)
                let others = unrelatedNewestRows()
                for row in [item] + others { await session.refreshBookmark(for: row) }
                let site = BookmarkSite { _, _ in form("other") }
                try await session.saveFromList(item, desiredState: true)
                XCTAssertTrue(site.saved)
                XCTAssertEqual(session.isSaved(item), true)
                XCTAssertTrue(others.allSatisfy { session.isSaved($0) == false })
                let pages = source == .newest(1) ? ["/~test/stories"] : ["", "/page/2"]
                XCTAssertEqual(site.paths, pages + ["/stories/item/save"])
            }
        }
    }

    @MainActor
    func testExplicitNewestBookmarkFollowsSubmitterPaginationAfterMerge() async throws {
        for desired in [true, false] {
            try await withBookmarkSession { session, _ in
                var lead = bookmarkRow("lead", .hottest(1))
                var sub = bookmarkRow("sub", .newest(2))
                lead.user_saved = !desired
                sub.user_saved = !desired
                for row in [lead, sub] { await session.refreshBookmark(for: row) }
                let site = BookmarkSite { path, saved in
                    switch path {
                    case "/~test/stories": return form("other") + #"<a rel="next" href="/~test/stories/page/2">Next</a>"#
                    case "/~test/stories/page/2": return form("sub", saved: saved, merged: true, count: nil)
                    case "": return form("lead", saved: saved, merged: true)
                    default: throw URLError(.badURL)
                    }
                }
                site.saved = !desired
                try await session.saveFromList(sub, desiredState: desired)
                XCTAssertEqual(site.saved, desired)
                XCTAssertEqual(session.isSaved(sub), desired)
                XCTAssertNil(session.isSaved(lead), "The submission's marker invalidates its older headline")
                await session.refreshBookmark(for: lead)
                XCTAssertEqual(session.isSaved(lead), desired)
                let action = desired ? "save" : "unsave"
                XCTAssertEqual(site.paths, ["/~test/stories", "/~test/stories/page/2", "/stories/sub/\(action)", ""])
            }
        }
    }

    @MainActor
    func testExplicitBookmarkKeepsAuthenticatedTokenAfterOptionalLookupFails() async throws {
        let failures: [Error] = [404, 500, 502, 503, 504].map(LobstersPageLoaderError.unsuccessfulStatusCode)
            + [URLError(.timedOut), URLError(.networkConnectionLost)]
        for failure in failures {
            for desired in [true, false] {
                try await withBookmarkSession { session, _ in
                    let row = bookmarkRow("story", .hottest(1))
                    var paths = [String]()
                    WebpageURLProtocol.requestHandler = { request in
                        let url = try XCTUnwrap(request.url)
                        let path = url.path.isEmpty ? "/" : url.path
                        paths.append(path)
                        let body: String
                        switch path {
                        case "/": body = bookmarkPage(form("other"), token: "retained-token")
                        case "/page/2":
                            if case LobstersPageLoaderError.unsuccessfulStatusCode(let status) = failure {
                                return (HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!, Data())
                            }
                            throw failure
                        case "/stories/story/save", "/stories/story/unsave":
                            XCTAssertEqual(request.value(forHTTPHeaderField: "X-CSRF-Token"), "retained-token")
                            body = #"{"saved":\#(desired)}"#
                        default: throw URLError(.badURL)
                        }
                        return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
                    }
                    try await session.saveFromList(row, desiredState: desired)
                    XCTAssertEqual(session.isSaved(row), desired)
                    let attempts = failure is URLError ? 3 : 1
                    XCTAssertEqual(paths, ["/"] + Array(repeating: "/page/2", count: attempts) + ["/stories/story/\(desired ? "save" : "unsave")"])
                }
            }
        }
    }

    @MainActor
    func testOptionalBookmarkLookupStillRejectsUntrustedAndThrottledResponses() async throws {
        for status in [302, 401, 403, 429, 200, URLError.cancelled.rawValue] {
            try await withBookmarkSession { session, _ in
                let row = bookmarkRow("story", .hottest(1))
                var paths = [String]()
                WebpageURLProtocol.requestHandler = { request in
                    let url = try XCTUnwrap(request.url)
                    let path = url.path.isEmpty ? "/" : url.path
                    paths.append(path)
                    XCTAssertEqual(request.httpMethod, "GET")
                    if path == "/page/2", status == URLError.cancelled.rawValue { throw URLError(.cancelled) }
                    let body = bookmarkPage(form("other"), username: path == "/" ? "alice" : "bob")
                    return (HTTPURLResponse(url: url, statusCode: path == "/" ? 200 : status, httpVersion: nil,
                        headerFields: ["Retry-After": "60"])!, Data(body.utf8))
                }
                do {
                    try await session.saveFromList(row, desiredState: true)
                    XCTFail("The optional lookup no longer verifies the account or permits a write")
                } catch is LobstersPageLoaderError {}
                catch LobstersSession.SessionError.storyActionFailed {
                    XCTAssertEqual(status, URLError.cancelled.rawValue)
                }
                XCTAssertEqual(paths, ["/", "/page/2"])
                XCTAssertEqual(session.isSaved(row), false)
            }
        }
    }

    @MainActor
    func testBookmarkLookupCannotUseFallbackWithoutAnAuthenticatedExplicitTarget() async throws {
        for desired: Bool? in [nil, true] {
            try await withBookmarkSession { session, _ in
                let row = bookmarkRow("story", .hottest(1))
                var paths = [String]()
                WebpageURLProtocol.requestHandler = { request in
                    let url = try XCTUnwrap(request.url)
                    paths.append(url.path)
                    XCTAssertEqual(request.httpMethod, "GET")
                    let body = bookmarkPage(form("other"))
                    let status = url.path == "/page/2" || desired != nil ? 500 : 200
                    return (HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
                }
                do {
                    try await session.saveFromList(row, desiredState: desired)
                    XCTFail("A missing target or initial token cannot authorize the action")
                } catch LobstersPageLoaderError.unsuccessfulStatusCode(500) {}
                XCTAssertEqual(paths, desired == nil ? ["", "/page/2"] : [""])
                XCTAssertEqual(session.isSaved(row), false)
            }
        }
    }

    @MainActor
    func testMergedAnswersFromOneRequestAreIndependentOfRowOrder() {
        for savedFirst in [true, false] {
            let store = BookmarkStore(username: "alice", pageLoader: .shared)
            let a = bookmarkRow("a", .hottest(1), merged: true)
            let b = bookmarkRow("b", .hottest(1), merged: true)
            let started = Date()
            for row in savedFirst ? [a, b] : [b, a] {
                store.record(row.id, saved: row.id == a.id, started: started, membership: row.membership)
            }
            XCTAssertEqual(store.state(for: a), .saved)
            XCTAssertEqual(store.state(for: b), .unsaved)
            store.record(b.id, saved: false, started: started.addingTimeInterval(1), membership: b.membership)
            XCTAssertEqual(store.state(for: a), .unknown)
            XCTAssertEqual(store.state(for: b), .unsaved)
        }
    }

    @MainActor
    func testDiscoveredMergeThatContradictsItsTriggerRechecksNewerRows() {
        let store = BookmarkStore(username: "alice", pageLoader: .shared)
        let start = Date()
        let candidate = bookmarkRow("candidate", .newest(1))
        var later = bookmarkRow("later", .newest(1))
        later.user_saved = true
        later.swipeStateRequestStartedAt = start.addingTimeInterval(2)
        store.observe(candidate)
        store.record("lead", saved: true, started: start.addingTimeInterval(1), membership: .merged(count: 2))
        XCTAssertEqual(store.state(for: candidate), .unknown)
        store.observe(later)
        // A second client undoes the save before verification finds the merge.
        store.record(candidate.id, saved: false, started: start.addingTimeInterval(3), membership: .merged(count: nil))
        XCTAssertEqual(store.state(for: candidate), .unsaved)
        XCTAssertEqual(store.state(for: later), .unknown)
    }

    @MainActor
    func testReplacingAMergedSubmissionRechecksTheNewMemberAtTheSameCount() async throws {
        for splitFirst in [false, true] {
            try await withBookmarkSession { session, _ in
                let lead = bookmarkRow("lead", .hottest(1), merged: true)
                var former = bookmarkRow("former", .newest(1), merged: true)
                former.membership = .merged(count: nil)
                let joined = bookmarkRow("joined", .newest(1))
                for row in [lead, former, joined] { await session.refreshBookmark(for: row) }

                // One submission leaves and another joins. The headline still says "2".
                let site = BookmarkSite { path, saved in
                    switch path {
                    case "": return form("lead", saved: saved, merged: true) + form("former")
                    case "/~test/stories": return form("joined", saved: saved, merged: true)
                    default: throw URLError(.badURL)
                    }
                }
                if splitFirst {
                    await session.refreshBookmark(for: bookmarkRow("former", .newest(1)))
                }
                try await session.saveFromList(lead, desiredState: true)
                XCTAssertNil(session.isSaved(joined))
                await session.refreshBookmark(for: joined)
                XCTAssertEqual(session.isSaved(joined), true)
                XCTAssertEqual(session.isSaved(former), false)
                var updated = bookmarkRow("lead", .hottest(1), merged: true)
                updated.user_saved = true
                await session.refreshBookmark(for: updated)
                XCTAssertEqual(session.isSaved(former), false)
                XCTAssertEqual(site.paths, ["", "/stories/lead/save", "/~test/stories"])
            }
        }
    }

    @MainActor
    func testIndependentMergeDoesNotInheritAnEarlierSavedPagesDate() async throws {
        try await withBookmarkSession { session, _ in
            let lead = bookmarkRow("lead", .hottest(1))
            await session.refreshBookmark(for: lead)
            let site = BookmarkSite { path, _ in
                switch path {
                case "/saved": return self.savedPage(["other"], merged: true)
                case "/~test/stories": return form("joined", saved: true, merged: true)
                default: throw URLError(.badURL)
                }
            }
            let saved = try XCTUnwrap(session.savedStories(forProfile: "alice"))
            try await saved.load()
            XCTAssertNil(session.isSaved(lead))
            let joined = bookmarkRow("joined", .newest(1))
            await session.refreshBookmark(for: joined)
            XCTAssertEqual(session.isSaved(joined), false)

            // This merge happened after the unrelated Saved request.
            var latest = bookmarkRow("lead", .hottest(1), merged: true)
            latest.user_saved = true
            await session.refreshBookmark(for: latest)
            XCTAssertNil(session.isSaved(joined))
            await session.refreshBookmark(for: joined)
            XCTAssertEqual(session.isSaved(joined), true)
            XCTAssertEqual(site.paths, ["/saved", "/~test/stories"])
        }
    }

    @MainActor
    func testIndependentMergedTopicsSettleAndOnlyRecheckAfterAChange() async throws {
        try await withBookmarkSession { session, _ in
            let lead = bookmarkRow("lead", .hottest(1), merged: true)
            var other = bookmarkRow("other", .newest(1), merged: true)
            other.membership = .merged(count: nil)
            for row in [lead, other] { await session.refreshBookmark(for: row) }
            let site = BookmarkSite { path, saved in
                switch path {
                case "": return form("lead", saved: saved, merged: true) + form("second", merged: true)
                case "/~test/stories": return form("other", merged: true)
                default: throw URLError(.badURL)
                }
            }
            try await session.saveFromList(lead, desiredState: true)
            for _ in 0..<4 {
                await session.refreshBookmark(for: other)
                await session.refreshBookmark(for: lead)
            }
            XCTAssertEqual(session.isSaved(lead), true)
            XCTAssertEqual(session.isSaved(other), false)
            XCTAssertFalse(try XCTUnwrap(session.bookmarks).needsRefresh(other))
            let count = site.paths.count
            other.swipeStateRequestStartedAt = Date()
            await session.refreshBookmark(for: other)
            await session.refreshBookmark(for: lead)
            XCTAssertEqual(site.paths.count, count)
            XCTAssertEqual(session.isSaved(lead), true)
            other.user_saved = true
            other.swipeStateRequestStartedAt = Date()
            await session.refreshBookmark(for: other)
            other.user_saved = false
            other.swipeStateRequestStartedAt = Date()
            await session.refreshBookmark(for: other)
            XCTAssertNil(session.isSaved(lead), "A real change must reopen verification")
        }
    }

    @MainActor
    func testTwoMergedTopicsSettleInEitherAuthorOrder() async throws {
        for unrelatedFirst in [true, false] {
            try await withBookmarkSession { session, _ in
                let lead = bookmarkRow("lead", .hottest(1), merged: true)
                let second = bookmarkRow("second", .hottest(1), merged: true)
                var sub = bookmarkRow("sub", .newest(1), merged: true)
                var other = bookmarkRow("other", .newest(1), merged: true)
                sub.membership = .merged(count: nil)
                other.membership = .merged(count: nil)
                other.submitter_user = "another"
                let rows = unrelatedFirst ? [other, sub] : [sub, other]
                for row in [lead, second] + rows { await session.refreshBookmark(for: row) }
                let site = BookmarkSite { path, saved in
                    switch path {
                    case "": return form("lead", saved: saved, merged: true) + form("second", merged: true)
                    case "/~test/stories": return form("sub", saved: saved, merged: true, count: nil)
                    case "/~another/stories": return form("other", merged: true, count: nil)
                    default: throw URLError(.badURL)
                    }
                }
                try await session.saveFromList(lead, desiredState: true)
                for _ in 0..<4 {
                    for row in rows + [lead, second] { await session.refreshBookmark(for: row) }
                }
                XCTAssertEqual(session.isSaved(lead), true, "\(site.paths)")
                XCTAssertEqual(session.isSaved(sub), true, "\(site.paths)")
                XCTAssertEqual(session.isSaved(second), false, "\(site.paths)")
                XCTAssertEqual(session.isSaved(other), false, "\(site.paths)")
            }
        }
    }

    @MainActor
    func testFailedBookmarkLookupsStillConsumeThePageBudget() async throws {
        try await withBookmarkSession { session, _ in
            let rows = (0..<10).map { index in
                var row = bookmarkRow("story\(index)", .newest(1), merged: true)
                row.submitter_user = "author\(index)"
                return row
            }
            for row in rows { await session.refreshBookmark(for: row) }
            session.bookmarks?.confirm("lead", saved: true, membership: .merged(count: 2))
            let revision = session.bookmarks?.revision
            var paths: [String] = []
            stubRequests { _, url in
                paths.append(url.path)
                throw URLError(.notConnectedToInternet)
            }
            for row in rows { await session.refreshBookmark(for: row) }
            XCTAssertEqual(session.bookmarks?.revision, revision)
            XCTAssertEqual(Set(paths).count, 6)
            XCTAssertLessThanOrEqual(paths.count, 18, "At most three transport attempts for each GET")

            // A transient failure permits a retry on the same page. Repeated
            // SwiftUI tasks cannot keep spending slots on a failing request.
            paths.removeAll()
            for _ in 0..<5 { await session.refreshBookmark(for: rows[0]) }
            XCTAssertFalse(paths.isEmpty)
            XCTAssertLessThanOrEqual(paths.count, 3)
            XCTAssertEqual(Set(paths), ["/~author0/stories"])
        }
    }

    @MainActor
    func testShrinkingMergeInvalidatesOlderMergedRows() {
        let store = BookmarkStore(username: "alice", pageLoader: .shared)
        let start = store.savedStories.signedInAt
        let sub = bookmarkRow("sub", .newest(1), merged: true)
        store.observe(sub)
        func observe(_ count: Int?, at offset: TimeInterval) {
            store.record("lead", saved: false, started: start.addingTimeInterval(offset),
                         membership: .merged(count: count))
        }
        observe(3, at: 1)
        observe(nil, at: 2)
        observe(3, at: 3)
        XCTAssertEqual(store.state(for: sub), .unsaved)
        observe(2, at: 4)
        XCTAssertTrue(store.needsRefresh(sub))
    }

    @MainActor
    func testCheckedHeadlineRevisitsRowsOlderThanTheMerge() async throws {
        try await withBookmarkSession { session, _ in
            var sub = bookmarkRow("sub", .newest(1))
            sub.swipeStateRequestStartedAt = try XCTUnwrap(session.bookmarks?.savedStories.signedInAt)
            await session.refreshBookmark(for: sub)
            let lead = bookmarkRow("lead", .hottest(1), merged: true)
            await session.refreshBookmark(for: lead)
            let site = BookmarkSite { path, _ in
                switch path {
                case "/saved": return self.savedPage([])
                case "": return form("lead", saved: true, merged: true)
                case "/~test/stories": return form("sub", saved: true, merged: true)
                default: throw URLError(.badURL)
                }
            }
            let saved = try XCTUnwrap(session.savedStories(forProfile: "alice"))
            try await saved.load()
            await session.refreshBookmark(for: lead)
            XCTAssertNil(session.isSaved(sub))
            await session.refreshBookmark(for: sub)
            XCTAssertEqual(session.isSaved(sub), true)
            XCTAssertEqual(site.paths, ["/saved", "", "/~test/stories"])
        }
    }

    @MainActor
    func testSavedPaginationOrdersOffscreenObservationsByStory() async throws {
        for displayBeforeLastPage in [false, true] {
            try await withBookmarkSession { session, _ in
                let saved = try XCTUnwrap(session.savedStories(forProfile: "alice"))
                stubRequests { _, url in
                    switch url.path {
                    case "/saved": return self.savedPage(["first"], more: true)
                    case "/saved/page/2": return self.savedPage(["last"])
                    default: throw URLError(.badURL)
                    }
                }
                try await saved.load()
                let first = try XCTUnwrap(saved.items.first)
                let removal = bookmarkRow("first", .hottest(1))
                let oldLast = bookmarkRow("last", .hottest(1))
                var absent = bookmarkRow("absent", .hottest(1))
                absent.user_saved = true
                let rows = [removal, oldLast, absent]
                if displayBeforeLastPage {
                    for row in rows { await session.refreshBookmark(for: row) }
                }
                try await saved.more(saved.items.last)
                for row in rows { await session.refreshBookmark(for: row) }
                var profile = NewestStory.placeholder
                profile.short_id = first.id
                XCTAssertEqual(session.isSaved(removal), false)
                XCTAssertEqual(session.isSaved(first), false)
                XCTAssertEqual(session.isSaved(profile), false)
                XCTAssertEqual(session.isSaved(oldLast), true, "The last page actually listed this story")
                XCTAssertNil(session.isSaved(absent), "A missing story could have been filtered")
            }
        }
    }

    @MainActor
    func testBackgroundChangeRechecksManuallyRefreshedHeadline() async throws {
        try await checkLaterBookmarkChange(checkFirst: true, pullToRefresh: true)
        try await checkLaterBookmarkChange(checkFirst: false, pullToRefresh: true)
    }

    @MainActor
    func testNewerMergeCanInvalidateAnEarlierConfirmation() async throws {
        try await withBookmarkSession { session, _ in
            let sub = bookmarkRow("sub", .newest(1), merged: true)
            let site = BookmarkSite { _, saved in form("sub", saved: saved, merged: true) }
            try await session.saveFromList(sub, desiredState: true)
            XCTAssertEqual(session.isSaved(sub), true)

            site.saved = false
            let lead = bookmarkRow("lead", .hottest(1), merged: true)
            await session.refreshBookmark(for: lead)
            XCTAssertNil(session.isSaved(sub))
            await session.refreshBookmark(for: sub)
            XCTAssertEqual(session.isSaved(sub), false)
            XCTAssertEqual(site.paths.last, "/~test/stories")
        }
    }

    @MainActor
    func testLaterBookmarkCheckRevalidatesEarlierPageOnce() async throws {
        try await checkLaterBookmarkChange(checkFirst: true, pullToRefresh: false)
    }

    @MainActor
    private func checkLaterBookmarkChange(checkFirst: Bool, pullToRefresh: Bool) async throws {
        try await withBookmarkSession { session, _ in
            let sub = bookmarkRow("sub", .newest(1), merged: true)
            var lead = bookmarkRow("lead", .hottest(1), merged: true)
            await session.refreshBookmark(for: sub)
            await session.refreshBookmark(for: lead)
            let site = BookmarkSite { path, saved in
                switch path {
                case "/saved": return self.savedPage([])
                case "": return form("lead", saved: saved, merged: true)
                case "/~test/stories": return form("sub", saved: saved, merged: true)
                default: throw URLError(.badURL)
                }
            }
            let saved = try XCTUnwrap(session.savedStories(forProfile: "alice"))
            try await saved.load()
            if checkFirst { await session.refreshBookmark(for: lead) }
            if pullToRefresh {
                lead.swipeStateRequestStartedAt = Date()
                await session.refreshBookmark(for: lead)
            }
            XCTAssertEqual(session.isSaved(lead), false)
            site.saved = true // Another client saves between the two checks.
            await session.refreshBookmark(for: sub)
            XCTAssertEqual(session.isSaved(sub), true)
            XCTAssertNil(session.isSaved(lead))
            for _ in 0..<3 {
                await session.refreshBookmark(for: lead)
                await session.refreshBookmark(for: sub)
            }
            XCTAssertEqual(session.isSaved(lead), true)
            let initial = checkFirst ? ["/saved", ""] : ["/saved"]
            XCTAssertEqual(site.paths, initial + ["/~test/stories", ""])
        }
    }

    @MainActor
    func testReversalAfterConfirmationOrFeedRefreshRechecksTheHeadline() async throws {
        for local in [true, false] {
            for original in [true, false] {
                try await withBookmarkSession { session, _ in
                    var sub = bookmarkRow("sub", .newest(1), merged: true)
                    var lead = bookmarkRow("lead", .hottest(1), merged: true)
                    sub.user_saved = original
                    lead.user_saved = original
                    await session.refreshBookmark(for: sub)
                    await session.refreshBookmark(for: lead)
                    let site = BookmarkSite { path, saved in
                        switch path {
                        case "": return form("lead", saved: saved, merged: true)
                        case "/~test/stories": return form("sub", saved: saved, merged: true)
                        default: throw URLError(.badURL)
                        }
                    }
                    site.saved = original
                    if local {
                        try await session.saveFromList(lead, desiredState: !original)
                    } else {
                        site.saved.toggle()
                        lead.user_saved = site.saved
                        lead.swipeStateRequestStartedAt = Date()
                        await session.refreshBookmark(for: lead)
                    }
                    XCTAssertNil(session.isSaved(sub))
                    XCTAssertEqual(session.isSaved(lead), !original)
                    site.paths.removeAll()
                    site.saved = original
                    await session.refreshBookmark(for: sub)
                    XCTAssertNil(session.isSaved(lead))
                    await session.refreshBookmark(for: lead)
                    XCTAssertEqual(session.isSaved(lead), original)
                    XCTAssertEqual(session.isSaved(sub), original)
                    XCTAssertEqual(site.paths, ["/~test/stories", ""])
                }
            }
        }
    }

    @MainActor
    func testFollowUpRechecksAnExternalReversalAndStopsAtThePageLimit() async throws {
        for reverseAgain in [false, true] {
            try await withBookmarkSession { session, _ in
                let lead = bookmarkRow("lead", .hottest(1), merged: true)
                let sub = bookmarkRow("sub", .newest(1), merged: true)
                await session.refreshBookmark(for: lead)
                await session.refreshBookmark(for: sub)
                let site = BookmarkSite { path, saved in
                    switch path {
                    case "/saved": return self.savedPage([])
                    case "": return form("lead", saved: saved, merged: true)
                    case "/~test/stories": return form("sub", saved: saved, merged: true)
                    default: throw URLError(.badURL)
                    }
                }
                let saved = try XCTUnwrap(session.savedStories(forProfile: "alice"))
                try await saved.load()
                await session.refreshBookmark(for: lead)
                site.saved = true
                await session.refreshBookmark(for: sub)
                XCTAssertNil(session.isSaved(lead))
                site.saved = false
                await session.refreshBookmark(for: lead)
                XCTAssertEqual(session.isSaved(lead), false)
                XCTAssertNil(session.isSaved(sub), "The headline repeated its original value after a conflicting save")
                site.saved = reverseAgain
                for _ in 0..<3 {
                    await session.refreshBookmark(for: sub)
                    await session.refreshBookmark(for: lead)
                }
                XCTAssertEqual(session.isSaved(sub), reverseAgain)
                XCTAssertEqual(session.isSaved(lead), reverseAgain ? nil : false)
                XCTAssertEqual(site.paths, ["/saved", "", "/~test/stories", "", "/~test/stories"])
            }
        }
    }

    @MainActor
    func testBookmarkWritePreemptsBackgroundCheckAndAllowsRetry() async throws {
        try await withBookmarkSession(pendingRequests: true) { session, _ in
            let sub = bookmarkRow("sub", .newest(1), merged: true)
            let item = bookmarkRow("item", .hottest(1))
            session.bookmarks?.confirm("lead", saved: true, membership: .merged(count: 2))
            let checking = expectation(description: "Checking a retained row")
            PendingWebpageURLProtocol.onLoad = { request in
                switch request.request.url?.path {
                case "/~test/stories": checking.fulfill() // Leave the check in flight.
                case "", "/": request.respond(with: bookmarkPage(form("item")))
                case "/stories/item/save": request.respond(with: #"{"saved":true}"#)
                default: XCTFail("Unexpected lookup")
                }
            }
            let check = Task { await session.refreshBookmark(for: sub) }
            await fulfillment(of: [checking], timeout: 5)
            try await session.saveFromList(item, desiredState: true)
            await check.value
            XCTAssertEqual(session.isSaved(item), true)
            XCTAssertNil(session.isSaved(sub))

            PendingWebpageURLProtocol.onLoad = { request in
                request.respond(with: bookmarkPage(form("sub", saved: true, merged: true)))
            }
            await session.refreshBookmark(for: sub)
            XCTAssertEqual(session.isSaved(sub), true)
        }
    }

    @MainActor
    func testBookmarkDiscoveryDefersExtraAuthorsUntilUserActs() async throws {
        try await withBookmarkSession { session, _ in
            let first = bookmarkRow("first", .newest(1))
            var other = bookmarkRow("other", .newest(1))
            other.submitter_user = "another"
            await session.refreshBookmark(for: first)
            await session.refreshBookmark(for: other)
            let site = BookmarkSite { path, _ in
                switch path {
                case "/~test/stories": return form("first", saved: true, merged: true)
                case "/~another/stories": return form("other")
                default: throw URLError(.badURL)
                }
            }
            var lead = bookmarkRow("lead", .hottest(1), merged: true)
            lead.user_saved = true
            await session.refreshBookmark(for: lead)
            await session.refreshBookmark(for: first)
            await session.refreshBookmark(for: other)
            XCTAssertEqual(site.paths, ["/~test/stories"])
            XCTAssertEqual(session.isSaved(first), true)
            XCTAssertNil(session.isSaved(other))

            try await session.saveFromList(other, desiredState: nil)
            XCTAssertEqual(site.paths.suffix(2), ["/~another/stories", "/stories/other/save"])
            XCTAssertEqual(session.isSaved(other), true)
        }
    }

    @MainActor
    func testMergeDiscoveryStopsAfterTwoUnrelatedAuthors() async throws {
        try await withBookmarkSession { session, _ in
            let rows = unrelatedNewestRows()
            for row in rows { await session.refreshBookmark(for: row) }
            let site = BookmarkSite { path, _ in
                switch path {
                case "/~author1/stories": return form("item1")
                case "/~author2/stories": return form("item2")
                default: throw URLError(.badURL)
                }
            }
            var lead = bookmarkRow("lead", .hottest(1), merged: true)
            lead.user_saved = true
            await session.refreshBookmark(for: lead)
            for row in rows { await session.refreshBookmark(for: row) }
            XCTAssertEqual(site.paths, ["/~author1/stories", "/~author2/stories"])
            XCTAssertEqual(rows.map { session.isSaved($0) }, [false, false, nil, nil, nil, nil])
        }
    }

    @MainActor
    func testKnownMergedSaveLeavesUnrelatedNewestAuthorsAlone() async throws {
        try await withBookmarkSession { session, _ in
            let site = BookmarkSite { _, saved in form("lead", saved: saved, merged: true) }
            // Every row in this response was observed alongside the merge marker.
            let page = ParsedStoryList(stories: unrelatedNewestRows() + [bookmarkRow("lead", .newest(1), merged: true)],
                                       skippedStoryCount: 0)
                .recordingRequestStarted(at: Date(), page: .newest(1))
            let lead = try XCTUnwrap(page.stories.last)
            let rows = page.stories.dropLast()
            for row in page.stories { await session.refreshBookmark(for: row) }
            try await session.saveFromList(lead, desiredState: true)
            for row in rows {
                XCTAssertEqual(session.isSaved(row), false)
                await session.refreshBookmark(for: row)
            }
            XCTAssertEqual(site.paths, ["", "/stories/lead/save"])
        }
    }

    @MainActor
    func testFirstMergedObservationOnlyRechecksConflictingOlderBookmarks() {
        let store = BookmarkStore(username: "alice", pageLoader: .shared)
        let ordinary = bookmarkRow("ordinary", .newest(1))
        let sub = bookmarkRow("sub", .newest(1), merged: true)
        store.observe(ordinary)
        store.observe(sub)
        store.observe(bookmarkRow("other", .hottest(1), merged: true))
        XCTAssertFalse(store.needsRefresh(sub))

        var lead = bookmarkRow("lead", .hottest(1), merged: true)
        lead.user_saved = true
        store.observe(lead)
        XCTAssertTrue(store.needsRefresh(sub))
        XCTAssertFalse(store.needsRefresh(ordinary))
        XCTAssertFalse(store.needsRefresh(lead))
    }

    @MainActor
    func testFeedChangeRechecksRetainedMergedSubmissionOnce() async throws {
        try await withBookmarkSession { session, _ in
            let sub = bookmarkRow("sub", .newest(1), merged: true)
            let lead = bookmarkRow("lead", .hottest(1), merged: true)
            await session.refreshBookmark(for: sub)
            await session.refreshBookmark(for: lead)
            XCTAssertEqual(session.isSaved(sub), false)
            let site = BookmarkSite { path, saved in
                XCTAssertEqual(path, "/~test/stories")
                return form("sub", saved: saved, merged: true)
            }
            for saved in [true, false] {
                site.saved = saved
                var fresh = bookmarkRow("lead", .hottest(1), merged: true)
                fresh.user_saved = saved
                await session.refreshBookmark(for: fresh)
                XCTAssertEqual(session.isSaved(lead), saved)
                XCTAssertNil(session.isSaved(sub))
                await session.refreshBookmark(for: sub)
                XCTAssertEqual(session.isSaved(sub), saved)

                // Neither a late response nor another read of the same state
                // should send the submission back to the server.
                await session.refreshBookmark(for: lead)
                fresh.swipeStateRequestStartedAt = Date()
                await session.refreshBookmark(for: fresh)
                await session.refreshBookmark(for: sub)
                XCTAssertEqual(session.isSaved(sub), saved)
                XCTAssertEqual(site.paths, ["/~test/stories"])
                site.paths.removeAll()
            }
        }
    }

    @MainActor
    func testSplitRechecksFormerHeadlineEvenWhenSubmissionStaysSaved() async throws {
        for reloadBeforeAction in [true, false] {
            try await withBookmarkSession { session, _ in
                let lead = bookmarkRow("lead", .hottest(1), merged: true)
                let sub = bookmarkRow("sub", .newest(1), merged: true)
                await session.refreshBookmark(for: lead)
                await session.refreshBookmark(for: sub)
                var split = false
                let site = BookmarkSite { path, saved in
                    switch path {
                    case "": return form("lead", saved: saved && !split, merged: !split)
                    case "/~test/stories": return form("sub", saved: saved, merged: !split)
                    default: throw URLError(.badURL)
                    }
                }
                try await session.saveFromList(sub, desiredState: true)
                await session.refreshBookmark(for: lead)
                XCTAssertEqual(session.isSaved(lead), true)

                split = true
                if reloadBeforeAction {
                    var detached = bookmarkRow("sub", .newest(1))
                    detached.user_saved = true
                    await session.refreshBookmark(for: detached)
                    XCTAssertNil(session.isSaved(lead))
                }
                try await session.saveFromList(sub, desiredState: nil)
                XCTAssertFalse(site.saved)
                XCTAssertNil(session.isSaved(lead))
                await session.refreshBookmark(for: lead)
                XCTAssertEqual(session.isSaved(lead), false)
                XCTAssertEqual(site.paths.last, "")
            }
        }
    }

    @MainActor
    func testSplitDoesNotForwardSaveToFormerHeadline() async throws {
        try await withBookmarkSession { session, _ in
            let html = """
            <li class="story" data-shortid="lead">
              <span class="link"><a class="u-url" href="/s/lead">Headline</a></span>
              <form class="saver" action="/stories/lead/save"></form>
              <form class="saver" action="/stories/sub/save"></form>
            </li>
            """
            var detail = try StoryHTMLParser.parse(html, pageURL: APIConfiguration.shared.storyURL(shortId: "lead"))
            detail.swipeStateRequestStartedAt = Date()
            XCTAssertEqual(detail.isMerged, true)
            let sub = bookmarkRow("sub", .newest(1))
            let site = BookmarkSite { _, saved in form("sub", saved: saved) }
            try await session.saveFromList(sub, desiredState: true)
            XCTAssertEqual(session.isSaved(sub), true)
            XCTAssertEqual(session.isSaved(detail), false)
            XCTAssertEqual(site.paths, ["/~test/stories", "/stories/sub/save"])
        }
    }

    @MainActor
    func testSavedRefreshDiscoversMergeAfterNewestLoaded() async throws {
        try await withBookmarkSession { session, _ in
            let saved = try XCTUnwrap(session.savedStories(forProfile: "alice"))
            let row = bookmarkRow("sub", .newest(1))
            var merged = false
            var paths: [String] = []
            stubRequests { _, url in
                paths.append(url.path)
                switch url.path {
                case "/saved":
                    return merged ? self.savedPage(["lead"], more: true, merged: true) : self.savedPage([])
                case "/~test/stories":
                    return bookmarkPage(form("sub", saved: true, merged: true))
                default:
                    XCTFail("Unexpected lookup \(url)")
                    throw URLError(.badURL)
                }
            }
            try await saved.load()
            await session.refreshBookmark(for: row)
            XCTAssertEqual(paths, ["/saved"])
            XCTAssertEqual(session.isSaved(row), false)
            merged = true
            try await saved.load()
            XCTAssertTrue(saved.hasMorePages)
            await session.refreshBookmark(for: row)
            await session.refreshBookmark(for: row)
            XCTAssertEqual(session.isSaved(row), true)
            XCTAssertEqual(paths, ["/saved", "/saved", "/~test/stories"])
        }
    }

    @MainActor
    func testListBookmarksRequireTheCurrentAccountAndConfirmedState() async throws {
        try await withBookmarkSession { session, _ in
            let base = APIConfiguration.shared.baseURL
            var story = NewestStory.placeholder
            story.short_id = "lnktgt"
            story.submitter_user = "test"
            var username = "bob"
            var result = #"{"saved":false}"#
            var posts: [String] = []
            stubRequests { request, url in
                XCTAssertEqual(url.host, base.host)
                if request.httpMethod == "POST" {
                    posts.append(url.path)
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
                    XCTAssertEqual(request.value(forHTTPHeaderField: "X-CSRF-Token"), "test-token")
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "\(LobstersCredentialStore.cookieName)=bookmark-test")
                    return result
                } else {
                    XCTAssertTrue(["", "/", "/~alice", "/~test/stories"].contains(url.path), url.path)
                    return bookmarkPage(form("lnktgt"), token: "test-token", username: username)
                }
            }
            do {
                try await session.saveFromList(story, desiredState: true)
                XCTFail("The list belongs to another account")
            } catch LobstersPageLoaderError.invalidResponse {}
            XCTAssertTrue(posts.isEmpty)
            username = "alice"
            do {
                try await session.saveFromList(story, desiredState: nil)
                XCTFail("The response disagrees with the requested save")
            } catch let failure as LobstersSession.SaveFailure {
                XCTAssertEqual(failure.desiredState, true)
            }
            XCTAssertNil(session.isSaved(story))
            result = #"{"saved":true}"#
            try await session.saveFromList(story, desiredState: true)
            XCTAssertEqual(session.isSaved(story), true)
            result = "<html>Unexpected page</html>"
            do {
                try await session.saveFromList(story, desiredState: false)
                XCTFail("HTML is not a confirmed unsave")
            } catch let failure as LobstersSession.SaveFailure {
                XCTAssertEqual(failure.desiredState, false)
            }
            XCTAssertEqual(session.isSaved(story), true)
            XCTAssertEqual(posts, ["/stories/lnktgt/save", "/stories/lnktgt/save", "/stories/lnktgt/unsave"])
        }
    }

    @MainActor
    func testNeutralBookmarkAfterExternalUnsaveUsesOriginalFeedPage() async throws {
        try await withBookmarkSession { session, loader in
            let feed = HottestFetcher(pageLoader: loader)
            let saved = try XCTUnwrap(session.savedStories(forProfile: "alice"))
            var paths: [String] = []
            var html = savedPage(["first"])
            stubRequests { request, url in
                paths.append(url.path)
                return request.httpMethod == "POST" ? #"{"saved":true}"# : html
            }
            try await feed.load()
            html = savedPage(["first", "older"])
            try await feed.more(feed.items.last)
            let row = try XCTUnwrap(feed.items.last)
            XCTAssertEqual(row.listPage, .hottest(2))
            XCTAssertEqual(session.isSaved(row), true)
            html = savedPage(["first"])
            try await saved.load()
            XCTAssertNil(session.isSaved(row))

            let revision = session.bookmarks?.revision
            paths.removeAll()
            html = bookmarkPage(form("older"))
            try await session.saveFromList(row, desiredState: nil)
            XCTAssertEqual(paths, ["/page/2", "/stories/older/save"])
            XCTAssertEqual(session.isSaved(row), true)
            XCTAssertEqual(session.bookmarks?.revision, revision, "An ordinary save should not recheck merged rows")
        }
    }

    @MainActor
    func testBookmarkLookupFollowsPageMovesAndHiddenRows() async throws {
        try await withBookmarkSession { session, _ in
            let first = "/~test/stories"
            let second = "\(first)/page/2"
            let third = "\(first)/page/3"
            let cases: [(page: StoryListPage, hidden: Bool?, action: String, lookups: [String])] = [
                (.submitted("test", 1), nil, "save", [first, second]),
                (.submitted("test", 2), nil, "unsave", [second, third, first]),
                (.submitted("test", 2), true, "save", ["/hidden"]),
                (.submitted("test", 1), nil, "unsave", [first, second, "/hidden"]),
                (.submitted("test", 1), nil, "save", [first, second, "/hidden", "/hidden/page/2"]),
                (.submitted("test", 2), true, "unsave", ["/hidden", "/hidden/page/2", "/hidden/page/3"]),
                (.hottest(1), nil, "save", ["", "/page/2"]),
                (.hottest(2), nil, "unsave", ["/page/2", "/page/3", ""]),
                (.hottest(1), nil, "save", ["", "/page/2", "/hidden"]),
                (.hottest(1), nil, "unsave", ["", "/page/2", "/hidden", first, "/hidden/page/2"]),
                (.hottest(1), nil, "unsave", ["", "/page/2", "/hidden", first, "/hidden/page/2", second]),
                // The last story on profile page two predates the target. Skip page three.
                (.hottest(1), nil, "save", ["", "/page/2", "/hidden", first, "/hidden/page/2",
                    second, "/hidden/page/3", "/hidden/page/4"]),
                (.tag(["ios"], 2), nil, "save", ["/t/ios/page/2", "/t/ios/page/3", "/t/ios"]),
                (.tag(["ios"], 1), nil, "save", ["/t/ios", "/t/ios/page/2", "/hidden", first,
                    "/hidden/page/2", second, "/hidden/page/3", third]),
                (.saved(1), nil, "unsave", ["/saved", "/saved/page/2"]),
                (.saved(1), nil, "unsave", ["/saved", "/saved/page/2", "/hidden", first, "/hidden/page/2", second]),
                (.newest(2), nil, "save", [first, second]),
                (.newest(3), nil, "unsave", [first, second, third]),
                (.newest(1), nil, "save", [first, second, third]),
                (.newest(1), nil, "unsave", [first, second, "/hidden"]),
                (.newest(5), nil, "save", [first, second, "/hidden"])
            ]
            for (index, scenario) in cases.enumerated() {
                var row = NewestStory.placeholder
                row.short_id = "row\(index)"
                row.submitter_user = "test"
                row.listPage = scenario.page
                row.user_hidden = scenario.hidden
                let postPath = "/stories/\(row.id)/\(scenario.action)"
                var paths: [String] = []
                stubRequests { request, url in
                    let path = url.path == "/" ? "" : url.path
                    paths.append(path)
                    if request.httpMethod == "POST" {
                        XCTAssertEqual(request.value(forHTTPHeaderField: "X-CSRF-Token"), "matching-token")
                        return #"{"saved":\#(scenario.action == "save")}"#
                    } else {
                        let found = path == scenario.lookups.last
                        // Some submitters have more pages even after passing the target date.
                        let longProfile = scenario.page == .newest(1) || scenario.page == .tag(["ios"], 1)
                            || scenario.page == .hottest(1)
                        let timestamp = scenario.lookups.contains(third) ? "1700000000" : "1500000000"
                        let byline = longProfile ? #"<span class="byline"><time data-at-unix="\#(timestamp)"></time></span>"# : ""
                        var next = ""
                        if path == first || (path == second && (longProfile || scenario.lookups.contains(third))) {
                            next = #"<a rel="next" href="\#(path == first ? second : third)">Next</a>"#
                        } else if path.hasPrefix("/hidden") {
                            let number = path == "/hidden" ? 1 : Int(url.lastPathComponent)!
                            next = #"<a rel="next" href="/hidden/page/\#(number + 1)">Next</a>"#
                        }
                        return """
                        <meta name="csrf-token" content="\(found ? "matching-token" : "other-token")">
                        <body data-username="alice">
                        <li id="story_\(found ? row.id : "other")">\(byline)<form class="saver" action="\(postPath)"></form></li>
                        \(next)
                        </body>
                        """
                    }
                }
                try await session.saveFromList(row, desiredState: nil)
                XCTAssertEqual(paths, scenario.lookups + [postPath])
                XCTAssertEqual(session.isSaved(row), scenario.action == "save")
            }
        }
    }

    @MainActor
    func testLaterSavedPageRechecksMergedNewestRowsLoadedBetweenPages() async throws {
        try await withBookmarkSession { session, _ in
            let saved = try XCTUnwrap(session.savedStories(forProfile: "alice"))
            let profile = "/~test/stories"
            var lookups: [String] = []
            stubRequests { request, url in
                XCTAssertEqual(request.httpMethod, "GET")
                if url.path == "/saved" || url.path == "/saved/page/2" {
                    let id = url.path == "/saved" ? "other" : "lead"
                    return self.savedPage([id], more: true, merged: true)
                } else {
                    lookups.append(url.path)
                    let content = url.path == "\(profile)/page/3"
                        ? form("sub", saved: true, merged: true)
                        : #"<a rel="next" href="/unused">Next</a>"#
                    return bookmarkPage(content)
                }
            }
            try await saved.load()
            let sub = bookmarkRow("sub", .newest(3), merged: true)
            XCTAssertEqual(session.isSaved(sub), false)

            // Another client saves the topic before its headline appears on page two.
            try await saved.more(saved.items.last)
            XCTAssertTrue(saved.hasMorePages)
            XCTAssertEqual(saved.items.map(\.id), ["other", "lead"])
            XCTAssertNil(session.isSaved(sub))
            await session.refreshBookmark(for: sub)
            XCTAssertEqual(session.isSaved(sub), true)
            XCTAssertEqual(lookups, [profile, "\(profile)/page/2", "\(profile)/page/3"])
        }
    }

    @MainActor
    func testSavedRefreshRechecksMergedSubmissionsWithoutVisitingNewest() async throws {
        try await withBookmarkSession { session, _ in
            let saved = try XCTUnwrap(session.savedStories(forProfile: "alice"))
            let sub = bookmarkRow("sub", .newest(1), merged: true)
            var onServer = false
            var lookups = 0
            stubRequests { request, url in
                switch url.path {
                case "", "/":
                    return bookmarkPage("")
                case "/stories/sub/save":
                    XCTAssertEqual(request.httpMethod, "POST")
                    onServer = true
                    return #"{"saved":true}"#
                case "/saved":
                    return self.savedPage(onServer ? ["lead"] : [], merged: true)
                case "/~test/stories":
                    lookups += 1
                    return bookmarkPage(form("sub", saved: onServer, merged: true))
                default:
                    XCTFail("Bookmark lookups must preserve the Newest divider and discussion read markers: \(url)")
                    throw URLError(.badURL)
                }
            }

            try await session.saveFromList(sub, desiredState: true)
            XCTAssertEqual(session.isSaved(sub), true)
            // Saved lists only the headline, including after a save on another device.
            for expected in [true, false, true] {
                onServer = expected
                try await saved.load()
                XCTAssertEqual(saved.items.map(\.id), expected ? ["lead"] : [])
                XCTAssertNil(session.isSaved(sub), "Wait until the submission has been checked")
                await session.refreshBookmark(for: sub)
                XCTAssertEqual(session.isSaved(sub), expected)
                await session.refreshBookmark(for: sub)
            }
            XCTAssertEqual(lookups, 3)
        }
    }

    @MainActor
    func testMissingSubmittedBookmarkDoesNotGuessOrOpenDiscussion() async throws {
        try await withBookmarkSession { session, _ in
            var row = NewestStory.placeholder
            row.listPage = .submitted("test", 1)
            var paths: [String] = []
            stubRequests { request, url in
                paths.append(url.path)
                XCTAssertEqual(request.httpMethod, "GET")
                return bookmarkPage("""
                <li id="story_\(row.id)"><form class="saver" action="/stories/other/save"></form></li>
                """)
            }
            do {
                try await session.saveFromList(row, desiredState: nil)
                XCTFail("Only an exact match can resolve a neutral toggle")
            } catch LobstersSession.SessionError.storyPageUnavailable {}
            XCTAssertEqual(paths, ["/~test/stories", "/~test/stories/page/2", "/hidden"])
            XCTAssertNil(session.isSaved(row))
        }
    }

    @MainActor
    func testMergedBookmarksRecheckOnlyStaleListPages() async throws {
        try await withBookmarkSession { session, loader in
            let feed = HottestFetcher(pageLoader: loader)
            var paths: [String] = []
            var saved = true
            var failProfileRefresh = false
            stubRequests { request, url in
                paths.append(url.path)
                switch url.path {
                case "", "/":
                    return """
                    <meta name="csrf-token" content="token"><body data-username="alice"><ol class="stories">
                    <li class="story saved" id="story_lead" data-shortid="lead">
                    <h2 class="link"><a class="u-url" href="/s/lead">Headline</a></h2><span class="merge">2</span>
                    <form class="saver" action="/stories/lead/\(saved ? "unsave" : "save")"></form></li>
                    <li class="story saved" id="story_other" data-shortid="other">
                    <h2 class="link"><a class="u-url" href="/s/other">Other</a></h2><span class="merge">3</span>
                    <form class="saver" action="/stories/other/unsave"></form></li></ol></body>
                    """
                case "/~test/stories/page/2":
                    if failProfileRefresh { throw URLError(.notConnectedToInternet) }
                    return bookmarkPage(form("sub", saved: saved, merged: true))
                case "/stories/sub/unsave":
                    XCTAssertEqual(request.httpMethod, "POST")
                    saved = false
                    return #"{"saved":false}"#
                case "/stories/lead/save":
                    XCTAssertEqual(request.httpMethod, "POST")
                    saved = true
                    return #"{"saved":true}"#
                default:
                    XCTFail("Unexpected request \(url)")
                    throw URLError(.badURL)
                }
            }
            try await feed.load()
            let headline = try XCTUnwrap(feed.items.first)
            let other = try XCTUnwrap(feed.items.last)
            await session.refreshBookmark(for: headline)
            XCTAssertEqual(paths.count, 1)
            XCTAssertEqual(session.isSaved(headline), true)
            let html = """
            <ol class="stories"><li class="story saved" data-shortid="lead">
              <span class="link"><a class="u-url" href="/s/lead">Headline</a></span>
              <form class="saver" action="/stories/lead/unsave"></form>
              <form class="saver" action="/stories/sub/unsave"></form>
              <form class="saver" action="/stories/unrelated/hide"></form>
            </li></ol>
            """
            var detail = try StoryHTMLParser.parse(html, pageURL: APIConfiguration.shared.storyURL(shortId: "lead"))
            detail.swipeStateRequestStartedAt = Date()
            XCTAssertEqual(detail.isMerged, true)
            XCTAssertEqual(session.isSaved(detail), true)
            var submission = NewestStory.placeholder
            submission.short_id = "sub"
            submission.submitter_user = "test"
            submission.listPage = .submitted("test", 2)
            try await session.saveFromList(submission, desiredState: nil)
            XCTAssertEqual(session.isSaved(submission), false)
            XCTAssertNil(session.isSaved(detail), "An old discussion cannot prove that the submissions are still merged")
            XCTAssertNil(session.isSaved(headline), "Do not offer the stale Unsave while checking the topic")
            await session.refreshBookmark(for: headline)
            await session.refreshBookmark(for: other)
            XCTAssertEqual(session.isSaved(headline), false)
            XCTAssertEqual(session.isSaved(detail), false)
            XCTAssertEqual(session.isSaved(other), true, "Other merged topics keep their own state")
            XCTAssertEqual(paths.count, 4, "Recheck the shared page once for all of its merged rows")
            XCTAssertEqual(paths.first, paths.last)

            try await session.saveFromList(headline, desiredState: true)
            XCTAssertEqual(session.isSaved(detail), true, "A newer headline action updates the discussion")
            detail.user_saved = false
            detail.swipeStateRequestStartedAt = Date()
            XCTAssertEqual(session.isSaved(detail), false, "A newer discussion response supersedes both actions")
            failProfileRefresh = true
            await session.refreshBookmark(for: submission)
            XCTAssertEqual(session.isSaved(headline), true, "A failed refresh cannot undo a confirmed save")
            XCTAssertNil(session.isSaved(submission), "Leave the stale submission neutral when offline")
            failProfileRefresh = false
            await session.refreshBookmark(for: submission)
            XCTAssertEqual(session.isSaved(submission), true)
            XCTAssertEqual(paths.suffix(2), ["/~test/stories/page/2", "/~test/stories/page/2"])
        }
    }
}
