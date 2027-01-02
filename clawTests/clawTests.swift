//
//  clawTests.swift
//  clawTests
//
//  Created by Zachary Gorak on 9/11/20.
//

import XCTest
import UIKit
import WebKit
import SwiftSoup
import Security
import SwiftUI
@testable import claw

class clawTests: XCTestCase {

    #if DEBUG
    func testUITestInitialTabAllowsLaterSelectionChanges() throws {
        let name = "claw.tests.initial-tab.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let originalArguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defer {
            defaults.setVolatileDomain(originalArguments, forName: UserDefaults.argumentDomain)
            defaults.removePersistentDomain(forName: name)
        }
        defaults.setVolatileDomain([
            "contentViewSelection": "Hottest",
            "tabBarMinimizePreference": "never"
        ], forName: UserDefaults.argumentDomain)

        UITestLaunchConfiguration.seedInitialTab(arguments: ["--claw-ui-testing"], defaults: defaults)
        XCTAssertEqual(defaults.string(forKey: "contentViewSelection"), "Hottest")
        XCTAssertEqual(defaults.persistentDomain(forName: name)?["contentViewSelection"] as? String, "Hottest")
        XCTAssertNil(defaults.volatileDomain(forName: UserDefaults.argumentDomain)["contentViewSelection"])
        XCTAssertEqual(defaults.string(forKey: "tabBarMinimizePreference"), "never")

        defaults.set("Settings", forKey: "contentViewSelection")
        XCTAssertEqual(defaults.string(forKey: "contentViewSelection"), "Settings",
                       "Refreshing the tab preference must preserve the user's current selection")
    }

    func testNormalLaunchKeepsArgumentDefaults() throws {
        let name = "claw.tests.initial-tab.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        let originalArguments = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        defer {
            defaults.setVolatileDomain(originalArguments, forName: UserDefaults.argumentDomain)
            defaults.removePersistentDomain(forName: name)
        }
        let launchDefaults = ["contentViewSelection": "Hottest"]
        defaults.setVolatileDomain(launchDefaults, forName: UserDefaults.argumentDomain)
        defaults.set("Settings", forKey: "contentViewSelection")

        UITestLaunchConfiguration.seedInitialTab(arguments: [], defaults: defaults)
        XCTAssertEqual(defaults.string(forKey: "contentViewSelection"), "Hottest")
        XCTAssertEqual(defaults.persistentDomain(forName: name)?["contentViewSelection"] as? String, "Settings")
    }
    #endif

    @MainActor
    func testSwipePreferencesPersistAndKeepStoriesSeparateFromComments() throws {
        let name = "claw.tests.swipes.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let stories = SwipePreferences(scope: .stories, store: defaults)
        let comments = SwipePreferences(scope: .comments, store: defaults)
        XCTAssertEqual(stories.rightShort, .vote)
        XCTAssertEqual(stories.rightLong, .shareLobsters)
        XCTAssertEqual(stories.leftShort, .save)
        XCTAssertEqual(stories.leftLong, .hide)
        XCTAssertEqual(comments.rightShort, .vote)
        XCTAssertEqual(comments.rightLong, .none)
        XCTAssertEqual(comments.leftShort, .reply)
        XCTAssertEqual(comments.leftLong, .none)
        stories.rightShort = .none
        stories.leftLong = .shareCache
        let restored = SwipePreferences(scope: .stories, store: defaults)
        XCTAssertEqual(restored.rightShort, .none)
        XCTAssertEqual(restored.leftLong, .shareCache)
        XCTAssertEqual(comments.rightShort, .vote)
        XCTAssertEqual(comments.leftLong, .none)
    }

    func testSwipeFullActionComesFirstAndNoneAndDuplicatesDoNotCreateButtons() {
        XCTAssertEqual(SwipePreferences.orderedActions(short: .vote, long: .shareLobsters), [.shareLobsters, .vote])
        XCTAssertEqual(SwipePreferences.orderedActions(short: .reply, long: .none), [.reply])
        XCTAssertEqual(SwipePreferences.orderedActions(short: .none, long: .hide), [.hide])
        XCTAssertEqual(SwipePreferences.orderedActions(short: .save, long: .save), [.save])
        XCTAssertTrue(SwipePreferences.orderedActions(short: .none, long: .none).isEmpty)
    }

    func testStorySwipeConfirmationsSurviveUnrelatedModelChanges() {
        var confirmations = StorySwipeConfirmations()
        var model = StorySwipeState(upvoted: false, saved: false, hidden: false)
        confirmations.confirm(.hide, enabled: true)

        // A native vote updates optimistically while the hide refresh is pending.
        model.upvoted = true
        confirmations.reconcile(with: model)
        XCTAssertEqual(confirmations.resolving(model),
            StorySwipeState(upvoted: true, saved: false, hidden: true))

        // A failed vote may roll back without discarding the completed hide.
        model.upvoted = false
        confirmations.reconcile(with: model)
        XCTAssertEqual(confirmations.resolving(model),
            StorySwipeState(upvoted: false, saved: false, hidden: true))

        // Changes to the bookmark must leave Hide intact.
        model.saved = true
        confirmations.reconcile(with: model)
        model.saved = false
        confirmations.reconcile(with: model)
        XCTAssertEqual(confirmations.resolving(model),
            StorySwipeState(upvoted: false, saved: false, hidden: true))

        model.hidden = true
        confirmations.reconcile(with: model)
        model.hidden = false
        confirmations.reconcile(with: model)
        XCTAssertEqual(confirmations.resolving(model), model)
    }

    func testStorySwipeConfirmationsRetainFalseAndUnknownModelValues() {
        var confirmations = StorySwipeConfirmations()
        var model = StorySwipeState(upvoted: true, saved: true, hidden: true)
        confirmations.confirm(.vote, enabled: false)
        confirmations.confirm(.save, enabled: false)
        confirmations.confirm(.hide, enabled: false)
        XCTAssertEqual(confirmations.resolving(model),
            StorySwipeState(upvoted: false, saved: true, hidden: false), "Swipe state must defer to the bookmark store")
        model = StorySwipeState()
        confirmations.reconcile(with: model)
        XCTAssertEqual(confirmations.resolving(model),
            StorySwipeState(upvoted: false, saved: nil, hidden: false))

        model = StorySwipeState(upvoted: false, saved: false, hidden: false)
        confirmations.reconcile(with: model)
        XCTAssertEqual(confirmations, StorySwipeConfirmations())
        model = StorySwipeState(upvoted: true, saved: true, hidden: true)
        XCTAssertEqual(confirmations.resolving(model), model)
    }

    func testStoryParsersRetainAuthenticatedSwipeState() throws {
        let html = """
        <ol class="stories"><li class="story upvoted saved hidden" data-shortid="swipe1">
          <span class="link"><a class="u-url" href="https://example.com">Swipe fixture</a></span>
          <div class="voters"><a class="upvoter">4</a></div>
          <span class="comments_label"><a href="/s/swipe1">0 comments</a></span>
        </li></ol>
        """
        let url = URL(string: "http://localhost:3000/s/swipe1")!
        let feed = try StoryListHTMLParser.parse(html, pageURL: url)
        let expected = StorySwipeState(upvoted: true, saved: true, hidden: true)
        XCTAssertEqual(feed.stories.first?.swipeState, expected)
        XCTAssertEqual(try StoryHTMLParser.parse(html, pageURL: url).swipeState, expected)
        let anonymous = html.replacingOccurrences(of: "story upvoted saved hidden", with: "story")
        XCTAssertEqual(try StoryListHTMLParser.parse(anonymous, pageURL: url).stories.first?.swipeState, StorySwipeState(upvoted: false, saved: false, hidden: false))
    }

    func testStorySwipeConfirmationsYieldToNewerRequestsIncludingUnchangedValues() {
        for enabled in [true, false] {
            var confirmations = StorySwipeConfirmations()
            for interaction in [LobstersSession.StoryInteraction.vote, .save, .hide] {
                confirmations.confirm(interaction, enabled: enabled, confirmedAt: Date(timeIntervalSince1970: 200))
            }
            var model = StorySwipeState(upvoted: !enabled, saved: !enabled, hidden: !enabled,
                                       requestStartedAt: Date(timeIntervalSince1970: 100))
            // A response begun before the actions can arrive after they finish.
            confirmations.reconcile(with: model)
            XCTAssertEqual(confirmations.resolving(model).saved, model.saved)
            XCTAssertEqual(confirmations.resolving(model).hidden, enabled)
            XCTAssertEqual(confirmations.resolving(model).upvoted, enabled)
            // The next successful request returns the same Boolean values after
            // another client has reversed the actions. Its timing must win.
            model.requestStartedAt = Date(timeIntervalSince1970: 300)
            confirmations.reconcile(with: model)
            XCTAssertEqual(confirmations.resolving(model), model)
            XCTAssertEqual(confirmations, StorySwipeConfirmations())
        }
    }

    func testStorySwipeConfirmationsOrderFieldsAndHandleRefreshBeforeTaskResumes() {
        var confirmations = StorySwipeConfirmations()
        let model = StorySwipeState(upvoted: false, saved: false, hidden: false,
                                   requestStartedAt: Date(timeIntervalSince1970: 200))
        // A refresh may publish between webpage confirmation and the caller resuming.
        confirmations.confirm(.vote, enabled: true, confirmedAt: Date(timeIntervalSince1970: 100))
        confirmations.confirm(.hide, enabled: true, confirmedAt: Date(timeIntervalSince1970: 300))
        confirmations.reconcile(with: model)
        XCTAssertEqual(confirmations.resolving(model).upvoted, false)
        XCTAssertEqual(confirmations.resolving(model).hidden, true, "The same response predates the later Hide")
        var optimistic = model
        optimistic.upvoted = true
        confirmations.reconcile(with: optimistic)
        XCTAssertEqual(confirmations.resolving(optimistic).hidden, true, "An optimistic vote is not a fresh read")
        let unknown = StorySwipeState(requestStartedAt: Date(timeIntervalSince1970: 400))
        confirmations.reconcile(with: unknown)
        XCTAssertEqual(confirmations.resolving(unknown).hidden, true, "Missing account fields cannot supersede a confirmation")
    }

    func testSettingsIconsFollowPrimaryAccentAppearance() {
        var environment = EnvironmentValues()
        environment.colorScheme = .light
        XCTAssertEqual(SettingsColorContrast(background: Color(uiColor: .label), environment: environment).foreground, .white)
        environment.colorScheme = .dark
        XCTAssertEqual(SettingsColorContrast(background: Color(uiColor: .label), environment: environment).foreground, .black)
        environment.colorScheme = .light
        XCTAssertEqual(SettingsColorContrast(background: Color(uiColor: .label), environment: environment).foreground, .white)
    }

    func testSettingsIconsContrastWithCustomAndTranslucentColors() {
        var environment = EnvironmentValues()
        for scheme in [ColorScheme.light, .dark] {
            environment.colorScheme = scheme
            for background in [Color.white, .yellow, Color(red: 0.95, green: 0.9, blue: 0.8)] {
                XCTAssertEqual(SettingsColorContrast(background: background, environment: environment).foreground, .black)
            }
            for background in [Color.black, Color(uiColor: .lobsterRed), Color(red: 0.1, green: 0.2, blue: 0.3)] {
                XCTAssertEqual(SettingsColorContrast(background: background, environment: environment).foreground, .white)
            }
            XCTAssertEqual(
                SettingsColorContrast(background: .clear, environment: environment).foreground,
                scheme == .dark ? .white : .black
            )
        }
    }

    func testReaderSwitchMaintainsContrastAgainstWhiteThumb() {
        var environment = EnvironmentValues()
        for scheme in [ColorScheme.light, .dark] {
            environment.colorScheme = scheme
            for accent in [Color(uiColor: .label), .white, .yellow, Color(uiColor: .lobsterRed), .white.opacity(0.5)] {
                let tint = SettingsColorContrast(background: accent, environment: environment).switchTint.resolve(in: environment)
                let luminance = 0.2126 * tint.linearRed + 0.7152 * tint.linearGreen + 0.0722 * tint.linearBlue
                XCTAssertGreaterThanOrEqual(1.05 / (luminance + 0.05), 3 - 0.001)
            }
            let red = Color(uiColor: .lobsterRed)
            let tint = SettingsColorContrast(background: red, environment: environment).switchTint.resolve(in: environment)
            XCTAssertEqual(tint.red, red.resolve(in: environment).red, accuracy: 0.001)
            XCTAssertEqual(tint.green, red.resolve(in: environment).green, accuracy: 0.001)
            XCTAssertEqual(tint.blue, red.resolve(in: environment).blue, accuracy: 0.001)
        }
    }

    override func setUpWithError() throws {
        // Put setup code here. This method is called before the invocation of each test method in the class.
    }

    override func tearDownWithError() throws {
        // Put teardown code here. This method is called after the invocation of each test method in the class.
    }

    func testExample() throws {
        let scheme = CommentColorScheme.custom(.blue, .link, .black, .black, .black.withAlphaComponent(0.7), .black, .red)
        let data = try JSONEncoder().encode(scheme)
        let converted = try JSONDecoder().decode(CommentColorScheme.self, from: data)
        XCTAssertEqual(scheme, converted)
    }

    func testTabBarMinimizePreferences() {
        XCTAssertEqual(
            TabBarMinimizePreference.allCases,
            [.automatic, .never, .onScroll]
        )
        XCTAssertEqual(TabBarMinimizePreference.automatic.title, "Automatic")
        XCTAssertEqual(TabBarMinimizePreference.never.title, "Never")
        XCTAssertEqual(TabBarMinimizePreference.onScroll.title, "On Scroll")
        XCTAssertEqual(TabBarMinimizePreference.automatic.behavior, .automatic)
        XCTAssertEqual(TabBarMinimizePreference.never.behavior, .never)
        XCTAssertEqual(TabBarMinimizePreference.onScroll.behavior, .onScrollDown)
    }

    func testUserStoriesURLsUseTheUserFeedAndPaginationRoutes() {
        XCTAssertEqual(
            APIConfiguration.shared.userStoriesURL(
                username: "alice",
                page: 1
            ).path,
            "/~alice/stories.json"
        )
        XCTAssertEqual(
            APIConfiguration.shared.userStoriesURL(
                username: "alice",
                page: 2
            ).path,
            "/~alice/stories/page/2.json"
        )
    }

    func testUserStoriesDecodeNullAndEmptyURLsAsTextPosts() throws {
        let article = NewestStory.placeholder
        let data = try JSONEncoder().encode(article)
        let link = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        XCTAssertEqual(link["url"] as? String, article.url)

        var text = link
        text["short_id"] = "text"
        text["url"] = NSNull()
        var legacy = link
        legacy["short_id"] = "legacy"
        legacy["url"] = ""

        let page = try JSONSerialization.data(withJSONObject: [text, link, legacy])
        let stories = try JSONDecoder().decode([NewestStory].self, from: page)
        XCTAssertEqual(stories.map(\.url), ["", article.url, ""])

        text["url"] = 42
        let malformed = try JSONSerialization.data(withJSONObject: text)
        XCTAssertThrowsError(try JSONDecoder().decode(NewestStory.self, from: malformed))
    }

    func testUserStoriesDecodeNullDescriptionsAsEmpty() throws {
        let article = NewestStory.placeholder
        var link = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(article)) as? [String: Any])
        link["description"] = NSNull()
        let page = try JSONSerialization.data(withJSONObject: [link])
        let stories = try JSONDecoder().decode([NewestStory].self, from: page)
        XCTAssertEqual(stories.first?.description, "")
        XCTAssertEqual(stories.first?.url, article.url)

        link["description"] = 42
        XCTAssertThrowsError(try JSONDecoder().decode(NewestStory.self,
            from: JSONSerialization.data(withJSONObject: link)))
    }

    func testCommentDepthUsesAvailableWidth() {
        XCTAssertEqual(CommentThreadLayout.maximumIndentLevel(width: 390), 3)
        XCTAssertGreaterThan(CommentThreadLayout.maximumIndentLevel(width: 820), 3)
        XCTAssertEqual(CommentThreadLayout.maximumIndentLevel(width: 320), 1)
        XCTAssertEqual(CommentThreadLayout.maximumIndentLevel(width: 0), 1)
        XCTAssertLessThan(CommentThreadLayout.maximumIndentLevel(width: 820, minimumReadingWidth: 560),
                          CommentThreadLayout.maximumIndentLevel(width: 820))
    }

    func testNativeCommentLinksPreserveTheirTargets() throws {
        let base = URL(string: "http://localhost:3006")!
        let comment = base.appendingPathComponent("c/deep123")
        XCTAssertEqual(LobstersLink(url: comment, baseURL: base), .comment(id: "deep123", url: comment))
        XCTAssertEqual(LobstersLink.commentID(in: comment), "deep123")

        let story = URL(string: "http://localhost:3006/s/story1/title?source=a&other=b#c_deep123")!
        var wrapper = URLComponents(string: "claw://open")!
        wrapper.queryItems = [URLQueryItem(name: "source", value: "extension"),
                              URLQueryItem(name: "url", value: story.absoluteString)]
        XCTAssertEqual(LobstersLink.unwrap(try XCTUnwrap(wrapper.url)), story)
        XCTAssertEqual(LobstersLink(url: try XCTUnwrap(wrapper.url), baseURL: base),
                       .story(id: "story1", url: story))
        XCTAssertEqual(LobstersLink.commentID(in: story), "deep123")
        XCTAssertEqual(LobstersLink.commentID(in: LobstersLink.unwrap(
            URL(string: "claw://open?url=http://localhost:3006/s/story1/title#c_deep123")!)), "deep123")
        XCTAssertNil(LobstersLink.commentID(in: URL(string: "http://localhost:3006/s/story1#comments")))
        XCTAssertNil(LobstersLink(url: URL(string: "http://example.com/c/deep123")!, baseURL: base))
        XCTAssertNil(LobstersLink(url: URL(string: "http://localhost:3007/c/deep123")!, baseURL: base))
        XCTAssertNil(LobstersLink(url: URL(string: "https://localhost:3006/c/deep123")!, baseURL: base))
        let defaultPort = URL(string: "http://localhost:80/c/deep123")!
        XCTAssertEqual(LobstersLink(url: defaultPort, baseURL: URL(string: "http://localhost")!),
                       .comment(id: "deep123", url: defaultPort))
        XCTAssertNil(LobstersLink(url: URL(string: "file://localhost:3006/c/deep123")!, baseURL: base))
        XCTAssertNil(LobstersLink(url: base.appendingPathComponent("c"), baseURL: base))
    }

    func testNativeStoryAndUserLinks() throws {
        let base = URL(string: "http://localhost:3007")!
        for path in ["/s/story1", "/s/story1/title?source=link#comments"] {
            let url = try XCTUnwrap(URL(string: path, relativeTo: base)?.absoluteURL)
            XCTAssertEqual(LobstersLink(url: url, baseURL: base), .story(id: "story1", url: url))
            XCTAssertEqual(LobstersLink(url: try XCTUnwrap(URL(string: path)), baseURL: base),
                           .story(id: "story1", url: url))
        }
        for path in ["/~test", "/u/test", "/~test?source=link", "/%7Etest"] {
            let url = try XCTUnwrap(URL(string: path, relativeTo: base)?.absoluteURL)
            XCTAssertEqual(LobstersLink(url: url, baseURL: base), .user(username: "test"))
            var wrapper = URLComponents(string: "claw://open")!
            wrapper.queryItems = [URLQueryItem(name: "url", value: url.absoluteString)]
            XCTAssertEqual(LobstersLink(url: try XCTUnwrap(wrapper.url), baseURL: base),
                           .user(username: "test"))
        }
        for path in ["/s", "/u", "/~", "/~test/stories", "/settings"] {
            XCTAssertNil(LobstersLink(url: try XCTUnwrap(URL(string: path)), baseURL: base))
        }
        for address in ["http://example.com/s/story1", "http://example.com/~test",
                        "http://localhost:3008/s/story1", "http://localhost:3008/~test"] {
            XCTAssertNil(LobstersLink(url: try XCTUnwrap(URL(string: address)), baseURL: base))
        }
    }

    func testDeepCommentLookupRetainsReplies() throws {
        func node(_ id: String, children: [CommentStructure] = []) -> CommentStructure {
            var comment = Comment.placeholder
            comment.short_id = id
            return CommentStructure(comment: comment, children: children)
        }
        let leaf = node("leaf")
        let target = node("target", children: [leaf])
        let tree = node("root", children: [node("sibling"), node("parent", children: [target])])
        let focused = try XCTUnwrap(tree.find("target"))
        XCTAssertEqual(focused.thread, target)
        XCTAssertEqual(focused.thread.children.first?.id, "leaf")
        XCTAssertEqual(focused.depth, 2)
        XCTAssertEqual(tree.find("root")?.depth, 0)
        XCTAssertEqual(tree.find("sibling")?.depth, 1)
        // Searching again after re-rooting must retain the full discussion depth.
        let nested = focused.thread.find("leaf", atDepth: focused.depth)
        XCTAssertEqual(nested?.depth, 3)
        XCTAssertEqual(nested?.depth, tree.find("leaf")?.depth)
        XCTAssertNil(tree.find("missing"))
    }

    func testContinuationCountsAllHiddenRepliesWithoutIncludingParentOrOtherThreads() throws {
        func node(_ id: String, _ children: [CommentStructure] = []) -> CommentStructure {
            var comment = Comment.placeholder
            comment.short_id = id
            return CommentStructure(comment: comment, children: children)
        }
        let branch = node("boundary", [node("reply", [node("deepReply")]), node("siblingReply")])
        let roots = [node("root", [branch, node("unrelatedReply")]), node("otherThread")]
        let rows = CommentThreadLayout.rows(for: roots, maximumIndentLevel: 1)
        let continuation = try XCTUnwrap(rows.first { $0.id == "boundary" }?.continuation)
        XCTAssertEqual(continuation.descendantCount, 3)
        XCTAssertEqual(node("leaf").descendantCount, 0)
        XCTAssertEqual(node("single", [node("onlyReply")]).descendantCount, 1)

        // Re-rooting and a new page boundary must count only what remains hidden there.
        let nested = CommentThreadLayout.rows(for: [continuation], rootDepth: 1, maximumIndentLevel: 1)
        XCTAssertEqual(nested.first { $0.id == "reply" }?.continuation?.descendantCount, 1)
        let collapsed = CommentThreadLayout.rows(for: roots, maximumIndentLevel: 1,
            collapsedIDs: ["boundary"])
        XCTAssertNil(collapsed.first { $0.id == "boundary" }?.continuation)
    }

    func testVisibleCommentRowsRespectCollapseAndContinuation() {
        func node(_ id: String, _ children: [CommentStructure] = []) -> CommentStructure {
            var comment = Comment.placeholder
            comment.short_id = id
            return CommentStructure(comment: comment, children: children)
        }
        let roots = [node("root", [node("child", [node("grandchild", [node("leaf")])]),
                                    node("sibling")]), node("other")]
        let limited = CommentThreadLayout.rows(for: roots, maximumIndentLevel: 1)
        XCTAssertEqual(limited.map(\.id), ["root", "child", "sibling", "other"])
        XCTAssertEqual(limited.map(\.indentLevel), [0, 1, 1, 0])
        XCTAssertEqual(limited.filter(\.continuesThread).map(\.id), ["child"])

        var expansion = CommentExpansionState()
        expansion[expanded: "child"] = false
        expansion[expanded: "root"] = false
        XCTAssertEqual(CommentThreadLayout.rows(for: roots, maximumIndentLevel: 10,
            collapsedIDs: expansion.collapsedIDs).map(\.id), ["root", "other"])
        expansion[expanded: "root"] = true
        let reopened = CommentThreadLayout.rows(for: roots, maximumIndentLevel: 10,
            collapsedIDs: expansion.collapsedIDs)
        XCTAssertEqual(reopened.map(\.id), ["root", "child", "sibling", "other"])
        XCTAssertFalse(reopened.contains(where: \.continuesThread))
        expansion[expanded: "child"] = true
        XCTAssertEqual(CommentThreadLayout.rows(for: roots, maximumIndentLevel: 10,
            collapsedIDs: expansion.collapsedIDs).map(\.id),
            ["root", "child", "grandchild", "leaf", "sibling", "other"])
    }

    func testVisibleCommentRowsKeepIdentityAndDepthWhenRerooted() throws {
        var parent = Comment.placeholder
        parent.short_id = "parent"
        var reply = Comment.placeholder
        reply.short_id = "reply"
        let subtree = CommentStructure(comment: parent, children: [CommentStructure(comment: reply)])
        var root = Comment.placeholder
        root.short_id = "root"
        let full = CommentThreadLayout.rows(for: [CommentStructure(comment: root, children: [subtree])],
            maximumIndentLevel: 3)
        let focused = CommentThreadLayout.rows(for: [subtree], rootDepth: 1, maximumIndentLevel: 3)
        let originalReply = try XCTUnwrap(full.first { $0.id == "reply" })
        let focusedReply = try XCTUnwrap(focused.first { $0.id == "reply" })
        XCTAssertEqual(originalReply.id, focusedReply.id)
        XCTAssertEqual(originalReply.commentDepth, focusedReply.commentDepth)
        XCTAssertEqual(originalReply.indentLevel, 2)
        XCTAssertEqual(focusedReply.indentLevel, 1)

        // Identity stays stable on refresh, but edited/voted content must still
        // invalidate the row instead of comparing equal by IDs alone.
        var updated = subtree
        updated.children[0].comment.comment = "Edited reply"
        updated.children[0].comment.score += 1
        XCTAssertNotEqual(subtree, updated)
        let refreshed = CommentThreadLayout.rows(for: [updated], rootDepth: 1, maximumIndentLevel: 3)
        XCTAssertEqual(refreshed.map(\.id), focused.map(\.id))
        XCTAssertEqual(refreshed.last?.comment.comment, "Edited reply")
    }

    func testStoryHTMLParserParsesNestedComments() throws {
        let html = """
        <html>
          <body>
            <ol class="stories">
              <li id="story_abc123" data-shortid="abc123" class="story upvoted">
                <div class="story_liner h-entry">
                  <div class="voters"><a class="upvoter" title="42">42</a></div>
                  <div class="details">
                    <h2 class="link h-cite u-repost-of"><a class="u-url" href="https://example.com/article">An article</a></h2>
                    <ul class="tags"><li><a>swift</a></li><li><a>ios</a></li></ul>
                    <div class="byline">
                      <span>authored by</span>
                      <a href="/~alice">alice</a>
                      <time datetime="2026-07-29T12:00:00Z" data-at-unix="1785326400"></time>
                    </div>
                  </div>
                </div>
              </li>
            </ol>
            <div class="story_content"><div class="story_text"><p>Story body</p></div></div>
            <div class="comment_form_container">
              <form><input name="story_id" value="abc123"></form>
            </div>
            <ol class="comments">
              <li class="comments_subtree">
                <div id="c_parent1" data-shortid="parent1" class="comment upvoted">
                  <div class="voters"><button class="upvoter" title="8">8</button></div>
                  <div class="details">
                    <div class="byline">
                      <a aria-hidden="true" href="/~bob"></a><a href="/~bob">bob</a>
                      <a href="/c/parent1"><time data-at-unix="1785326460"></time></a>
                      <a class="comment_editor">edit</a>
                      <a class="comment_deletor">delete</a>
                      <a class="comment_replier">reply</a>
                    </div>
                    <div class="comment_text"><p>Parent <strong>comment</strong></p></div>
                  </div>
                </div>
                <ol class="comments">
                  <li class="comments_subtree">
                    <div id="c_child1" data-shortid="child1" class="comment flagged">
                      <div class="voters"><button class="upvoter" title="3">3</button></div>
                      <div class="details">
                        <div class="byline">
                          <a href="/~carol">carol</a>
                          <a href="/c/child1"><time data-at-unix="1785326520"></time></a>
                          <a class="comment_replier">reply</a>
                        </div>
                        <div class="comment_text"><p>Child comment</p></div>
                      </div>
                    </div>
                  </li>
                </ol>
              </li>
              <li class="comments_subtree">
                <div id="c_deleted1" data-shortid="deleted1" class="comment">
                  <div class="details">
                    <div class="byline"><a href="/~dave">dave</a><a href="/c/deleted1"><time data-at-unix="1785326580"></time></a></div>
                    <div class="comment_text"><span class="na">[deleted by moderator]</span></div>
                  </div>
                </div>
              </li>
            </ol>
          </body>
        </html>
        """

        let story = try StoryHTMLParser.parse(
            html,
            pageURL: URL(string: "https://lobste.rs/s/abc123/an_article?source=test#comments")!
        )

        XCTAssertEqual(story.short_id, "abc123")
        XCTAssertEqual(story.title, "An article")
        XCTAssertEqual(story.url, "https://example.com/article")
        XCTAssertEqual(story.score, 42)
        XCTAssertEqual(story.comment_count, 3)
        XCTAssertEqual(story.comments_url, "https://lobste.rs/s/abc123/an_article")
        XCTAssertEqual(story.submitter_user, "alice")
        XCTAssertTrue(story.user_is_author)
        XCTAssertTrue(story.user_upvoted)
        XCTAssertTrue(story.can_comment)
        XCTAssertEqual(story.tags, ["swift", "ios"])
        XCTAssertEqual(story.description, "<p>Story body</p>")

        let parent = try XCTUnwrap(story.comments.first { $0.short_id == "parent1" })
        XCTAssertNil(parent.parent_comment)
        XCTAssertEqual(parent.commenting_user, "bob")
        XCTAssertEqual(parent.score, 8)
        XCTAssertEqual(parent.user_upvoted, true)
        XCTAssertEqual(parent.can_edit, true)
        XCTAssertEqual(parent.can_delete, true)
        XCTAssertEqual(parent.can_reply, true)
        XCTAssertEqual(parent.can_vote, true)
        XCTAssertTrue(parent.comment.contains("<strong>comment</strong>"))

        let child = try XCTUnwrap(story.comments.first { $0.short_id == "child1" })
        XCTAssertEqual(child.parent_comment, "parent1")
        XCTAssertEqual(child.flags, 1)
        XCTAssertEqual(child.can_reply, false)
        XCTAssertEqual(child.can_vote, true)

        let deleted = try XCTUnwrap(story.comments.first { $0.short_id == "deleted1" })
        XCTAssertTrue(deleted.is_deleted)
        XCTAssertTrue(deleted.is_moderated)
        XCTAssertEqual(deleted.can_vote, false)
    }

    func testStoryHTMLParserPreservesUsernameStatesFromTheVisibleBylineLink() throws {
        let users = [
            ("regular", "", false, false),
            ("newuser", "new_user", true, false),
            ("inactive", "inactive_user", false, true),
            ("both", "new_user inactive_user", true, true)
        ]
        let comments = users.map { name, classes, _, _ in
            """
            <li class="comments_subtree">
              <div class="comment" data-shortid="\(name)">
                <div class="details">
                  <div class="byline">
                    <a href="/~\(name)" aria-hidden="true" class="new_user inactive_user"><img alt="avatar"></a>
                    <a href="/~\(name)" class="\(classes)">\(name)</a>
                    <a href="/c/\(name)"><time data-at-unix="1785326460"></time></a>
                  </div>
                  <div class="comment_text"><p><a href="/~other" class="new_user inactive_user">Quoted user</a></p></div>
                </div>
              </div>
            </li>
            """
        }.joined()
        let html = """
        <ol class="stories"><li class="story" data-shortid="colors">
          <span class="link"><a class="u-url" href="http://localhost:3010/about">Username colors</a></span>
          <div class="byline"><a href="/~submitter">submitter</a></div>
        </li></ol>
        <ol class="comments">\(comments)</ol>
        """
        let story = try StoryHTMLParser.parse(html, pageURL: URL(string: "http://localhost:3010/s/colors")!)

        XCTAssertEqual(story.comments.count, users.count)
        for (name, _, isNew, isInactive) in users {
            let comment = try XCTUnwrap(story.comments.first { $0.commenting_user == name })
            XCTAssertEqual(comment.user_is_new, isNew, name)
            XCTAssertEqual(comment.user_is_inactive, isInactive, name)
        }
    }

    func testCommentUsernameStatesSurviveCachingAndOlderCommentsStillDecode() throws {
        var comment = Comment.placeholder
        comment.user_is_new = true
        comment.user_is_inactive = true
        comment.user_is_submitter = true
        let data = try JSONEncoder().encode(comment)
        let cached = try JSONDecoder().decode(Comment.self, from: data)
        XCTAssertEqual(cached.user_is_new, true)
        XCTAssertEqual(cached.user_is_inactive, true)
        XCTAssertEqual(cached.user_is_submitter, true)

        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        legacy.removeValue(forKey: "user_is_new")
        legacy.removeValue(forKey: "user_is_inactive")
        legacy.removeValue(forKey: "user_is_submitter")
        let decoded = try JSONDecoder().decode(Comment.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertNil(decoded.user_is_new)
        XCTAssertNil(decoded.user_is_inactive)
        XCTAssertNil(decoded.user_is_submitter)
        XCTAssertTrue(decoded.isOriginalPoster(storySubmitter: decoded.commenting_user))
        XCTAssertFalse(decoded.isOriginalPoster(storySubmitter: "another_submitter"))
        XCTAssertEqual(decoded.usernameColor(isAuthor: false), .gray)
    }

    func testOriginalPosterUsesEachCommentsBylineAfterStoriesMerge() throws {
        let html = """
        <ol class="stories"><li class="story" data-shortid="merged">
          <span class="link"><a class="u-url" href="http://localhost:3010/about">Merged discussion</a></span>
          <div class="byline"><a href="/~maya">maya</a></div>
        </li></ol>
        <ol class="comments">
          <li class="comments_subtree"><div class="comment" data-shortid="source">
            <div class="byline"><a href="/~linus" class="user_is_submitter">linus</a></div>
            <div class="comment_text"><p>I submitted the original discussion.</p></div>
          </div></li>
          <li class="comments_subtree"><div class="comment" data-shortid="destination">
            <div class="byline">
              <a href="/~maya" class="user_is_submitter" aria-hidden="true"><img alt="avatar"></a>
              <a href="/~maya">maya</a>
            </div>
            <div class="comment_text"><p><a href="/~maya" class="user_is_submitter">Quoted user</a></p></div>
          </div></li>
        </ol>
        """
        let story = try StoryHTMLParser.parse(html, pageURL: URL(string: "http://localhost:3010/s/merged")!)
        let original = try XCTUnwrap(story.comments.first { $0.short_id == "source" })
        let destination = try XCTUnwrap(story.comments.first { $0.short_id == "destination" })
        XCTAssertEqual(story.submitter_user, "maya")
        XCTAssertEqual(original.user_is_submitter, true)
        XCTAssertTrue(original.isOriginalPoster(storySubmitter: story.submitter_user))
        XCTAssertEqual(destination.user_is_submitter, false)
        XCTAssertFalse(destination.isOriginalPoster(storySubmitter: story.submitter_user))
    }

    func testCommentUsernameColorsKeepLobstersAuthorAndNewUserPrecedence() {
        var comment = Comment.placeholder
        comment.user_is_new = true
        comment.user_is_inactive = true
        XCTAssertEqual(comment.usernameColor(isAuthor: true), .blue)
        XCTAssertEqual(comment.usernameColor(isAuthor: false), Color("NewUserUsername"))
        comment.user_is_new = false
        XCTAssertEqual(comment.usernameColor(isAuthor: false), .secondary)
    }

    func testStoryHTMLParserPreservesMergedDescriptionsAndCodeSpacing() throws {
        let html = """
        <ol class="stories"><li class="story" data-shortid="merged">
          <span class="link"><a class="u-url" href="/s/merged">Combined story</a></span>
        </li></ol>
        <div class="story_content">
          <div class="story_text"><p>First</p></div>
          <details><summary>Unavailable</summary>
            <div class="story_text"><blockquote>Cached article</blockquote></div>
          </details>
        </div>
        <div class="story_content"><div class="story_text"><p>Second</p></div></div>
        <ol class="comments"><li class="comments_subtree">
          <div class="comment" data-shortid="sample">
            <div class="comment_text"><p><code>a  b</code></p><pre><code>one
              two
        </code></pre></div>
          </div>
        </li></ol>
        """
        let page = URL(string: "http://localhost:3049/s/merged")!
        let story = try StoryHTMLParser.parse(html, pageURL: page)
        XCTAssertEqual(story.description, "<p>First</p><hr><p>Second</p>")
        let comment = try XCTUnwrap(story.comments.first)
        XCTAssertEqual(comment.comment, "<p><code>a  b</code></p><pre><code>one\n      two\n</code></pre>")
    }

    func testStoryHTMLParserRecognizesSelfPost() throws {
        let html = """
        <ol class="stories">
          <li data-shortid="self01" class="story">
            <div class="voters"><a class="upvoter" title="1">1</a></div>
            <div class="details">
              <span class="link"><a class="u-url" href="/s/self01/a_self_post">A self post</a></span>
              <div class="byline"><span>via</span><a href="/~alice">alice</a><time data-at-unix="1785326400"></time></div>
            </div>
          </li>
        </ol>
        """

        let story = try StoryHTMLParser.parse(
            html,
            pageURL: URL(string: "https://lobste.rs/s/self01/a_self_post")!
        )

        XCTAssertEqual(story.url, "")
        XCTAssertFalse(story.user_is_author)
        XCTAssertFalse(story.user_upvoted)
        XCTAssertFalse(story.can_comment)
        XCTAssertEqual(story.comment_count, 0)
    }

    func testStoryHTMLParserPreservesHiddenScores() throws {
        let html = """
        <ol class="stories">
          <li data-shortid="hidden1" class="story flagged">
            <div class="voters"><a class="upvoter">~</a></div>
            <div class="details">
              <span class="link"><a class="u-url" href="https://example.com/hidden">Hidden scores</a></span>
              <div class="byline"><a href="/~alice">alice</a><time data-at-unix="1785326400"></time></div>
            </div>
          </li>
        </ol>
        <ol class="comments">
          <li class="comments_subtree">
            <div id="c_hidden2" data-shortid="hidden2" class="comment">
              <div class="voters"><button class="upvoter" title="~">~</button></div>
              <div class="details">
                <div class="byline"><a href="/~bob">bob</a><a href="/c/hidden2"><time data-at-unix="1785326460"></time></a></div>
                <div class="comment_text"><p>Hidden comment score</p></div>
              </div>
            </div>
          </li>
        </ol>
        """

        let story = try StoryHTMLParser.parse(
            html,
            pageURL: URL(string: "https://lobste.rs/s/hidden1/hidden_scores")!
        )
        let comment = try XCTUnwrap(story.comments.first)

        XCTAssertEqual(story.score, 0)
        XCTAssertEqual(story.score_is_hidden, true)
        XCTAssertEqual(story.displayedScore, "~")
        XCTAssertEqual(comment.score, 0)
        XCTAssertEqual(comment.score_is_hidden, true)
        XCTAssertEqual(comment.displayedScore, "~")
    }

    func testStoryListHTMLParserParsesRenderedWebpage() throws {
        let html = """
        <html>
          <body data-username="alice">
            <ol class="stories list">
              <li id="story_abc123" data-shortid="abc123" class="story upvoted">
                <div class="story_liner">
                  <div class="voters"><a class="upvoter" title="42">42</a></div>
                  <div class="details">
                    <h2 class="link h-cite u-repost-of"><a class="u-url" href="https://example.com/article">An article</a></h2>
                    <ul class="tags"><li><a>swift</a></li><li><a>ios</a></li></ul>
                    <details class="story_content"><summary>Preview text</summary></details>
                    <div class="byline">
                      <span>authored by</span>
                      <a tabindex="-1" aria-hidden="true" href="/~alice"><img class="avatar" alt=""></a>
                      <a class="u-author" href="/~alice">alice</a>
                      <time data-at-unix="1785326400"></time>
                      <span class="comments_label"><a href="/s/abc123/an_article">12 comments</a></span>
                    </div>
                  </div>
                </div>
              </li>
            </ol>
          </body>
        </html>
        """

        let stories = try StoryListHTMLParser.parse(
            html,
            pageURL: URL(string: "https://lobste.rs/")!
        ).stories
        let story = try XCTUnwrap(stories.first)

        XCTAssertEqual(story.short_id, "abc123")
        XCTAssertEqual(story.title, "An article")
        XCTAssertEqual(story.url, "https://example.com/article")
        XCTAssertEqual(story.score, 42)
        XCTAssertEqual(story.comment_count, 12)
        XCTAssertEqual(story.submitter_user, "alice")
        XCTAssertTrue(story.user_is_author)
        XCTAssertEqual(story.tags, ["swift", "ios"])
        XCTAssertEqual(story.description, "Preview text")
    }

    func testStoryParsersSupportLegacyAndHeadingTitleContainers() throws {
        // Lobsters switched story titles from span.link to h2.link in
        // 7718b811 (2026-10-30). Cached pages can still use the old markup.
        let rows = ["span", "h2"].enumerated().map { index, container in
            """
            <li class="story" data-shortid="story\(index)">
              <div class="details">
                <\(container) class="link h-cite u-repost-of">
                  <a class="u-url" href="/s/story\(index)/title">Title \(index)</a>
                </\(container)>
                <ul class="tags"><li><a>swift</a></li></ul>
                <div class="byline"><a href="/~alice">alice</a></div>
              </div>
            </li>
            """
        }
        let pageURL = URL(string: "http://localhost:3000/")!
        let stories = try StoryListHTMLParser.parse(
            "<ol class='stories'>\(rows.joined())</ol>",
            pageURL: pageURL
        ).stories
        XCTAssertEqual(stories.map(\.title), ["Title 0", "Title 1"])
        XCTAssertEqual(stories.map(\.short_id), ["story0", "story1"])
        for (index, row) in rows.enumerated() {
            let story = try StoryHTMLParser.parse(row, pageURL: pageURL)
            XCTAssertEqual(story.title, "Title \(index)")
            XCTAssertEqual(story.url, "")
            XCTAssertEqual(story.submitter_user, "alice")
            XCTAssertEqual(story.tags, ["swift"])
        }
    }

    func testStoryListHTMLParserAllowsEmptyFeed() throws {
        let stories = try StoryListHTMLParser.parse(
            "<html><body><ol class='stories list'></ol></body></html>",
            pageURL: URL(string: "http://localhost:3000/")!
        ).stories
        XCTAssertTrue(stories.isEmpty)
    }

    func testStoryListHTMLParserRejectsUnknownNonemptyMarkup() throws {
        let html = """
        <ol class="stories">
          <li class="story" data-shortid="changed"><a class="new-title">Changed</a></li>
        </ol>
        """

        XCTAssertThrowsError(
            try StoryListHTMLParser.parse(
                html,
                pageURL: URL(string: "http://localhost:3000/")!
            )
        ) { error in
            XCTAssertEqual(error as? StoryListHTMLParserError, .incompatibleStoryMarkup)
        }
    }

    func testStoryListHTMLParserPreservesPartiallyCompatibleMarkup() throws {
        let html = """
        <ol class="stories">
          <li class="story" data-shortid="valid">
            <div class="voters"><a class="upvoter" title="1">1</a></div>
            <span class="link"><a class="u-url" href="/s/valid/story">Story</a></span>
            <div class="byline"><a href="/~alice">alice</a></div>
          </li>
          <li class="story" data-shortid="changed"><a class="new-title">Changed</a></li>
        </ol>
        """

        let result = try StoryListHTMLParser.parse(html, pageURL: URL(string: "http://localhost:3000/")!)
        XCTAssertEqual(result.stories.map(\.short_id), ["valid"])
        XCTAssertEqual(result.skippedStoryCount, 1)
    }

    func testStoryListHTMLParserSkipsStoryMissingShortID() throws {
        let html = """
        <ol class="stories">
          <li class="story" data-shortid="valid">
            <div class="voters"><a class="upvoter" title="1">1</a></div>
            <span class="link"><a class="u-url" href="/s/valid/story">Story</a></span>
            <div class="byline"><a href="/~alice">alice</a></div>
          </li>
          <li class="story">
            <div class="voters"><a class="upvoter" title="2">2</a></div>
            <span class="link"><a class="u-url" href="/s/changed/story">Changed story</a></span>
            <div class="byline"><a href="/~bob">bob</a></div>
          </li>
        </ol>
        """

        let result = try StoryListHTMLParser.parse(html, pageURL: URL(string: "http://localhost:3000/")!)
        XCTAssertEqual(result.stories.map(\.short_id), ["valid"])
        XCTAssertEqual(result.skippedStoryCount, 1)
    }

    func testStoryListHTMLParserRejectsStoryMissingDestination() throws {
        let html = """
        <ol class="stories">
          <li class="story" data-shortid="missing-href">
            <div class="voters"><a class="upvoter" title="1">1</a></div>
            <span class="link"><a class="u-url">Story</a></span>
            <div class="byline"><a href="/~alice">alice</a></div>
          </li>
        </ol>
        """

        XCTAssertThrowsError(
            try StoryListHTMLParser.parse(
                html,
                pageURL: URL(string: "http://localhost:3000/")!
            )
        ) { error in
            XCTAssertEqual(
                error as? StoryListHTMLParserError,
                .incompatibleStoryMarkup
            )
        }
    }

    func testLobstersHTMLParserReadsAuthenticatedIdentityAndAvatar() throws {
        let html = """
        <html><body data-username="alice">
          <div id="gravatar"><img class="avatar" src="/avatars/alice-100.png"></div>
        </body></html>
        """
        let pageURL = URL(string: "https://lobste.rs/~alice")!

        XCTAssertEqual(try LobstersHTMLParser.username(from: html), "alice")
        XCTAssertEqual(
            try LobstersHTMLParser.avatarURL(from: html, pageURL: pageURL),
            URL(string: "https://lobste.rs/avatars/alice-100.png")
        )
        XCTAssertNil(try LobstersHTMLParser.username(from: "<body data-username=''></body>"))
    }

    func testStoredLobstersCookieRequiresExactHostAndRoundTrips() throws {
        let url = URL(string: "https://lobste.rs/")!
        let cookie = try XCTUnwrap(HTTPCookie(properties: [
            .name: LobstersCredentialStore.cookieName,
            .value: "encrypted-session",
            .domain: "lobste.rs",
            .path: "/",
            .secure: "TRUE",
            .expires: Date().addingTimeInterval(3600)
        ]))

        let stored = try XCTUnwrap(StoredLobstersCookie(cookie, for: url))
        XCTAssertEqual(stored.requestHeaderValue, "lobster_trap=encrypted-session")
        XCTAssertFalse(stored.isExpired)
        XCTAssertEqual(stored.makeCookie()?.value, cookie.value)

        let wrongHost = URL(string: "https://example.com/")!
        XCTAssertNil(StoredLobstersCookie(cookie, for: wrongHost))
    }

    func testCredentialStorePersistsAndDeletesCookie() throws {
        let service = "com.twodayslate.claw.tests.\(UUID().uuidString)"
        let store = LobstersCredentialStore(service: service, accessGroup: nil)
        let url = URL(string: "http://localhost:3000/")!
        let cookie = try XCTUnwrap(HTTPCookie(properties: [
            .name: LobstersCredentialStore.cookieName,
            .value: "local-test-session",
            .domain: "localhost",
            .path: "/",
            .expires: Date().addingTimeInterval(3600)
        ]))
        defer { try? store.deleteCookie(for: url) }

        try store.saveCookie(cookie, for: url)
        XCTAssertEqual(try store.loadCookie(for: url)?.value, "local-test-session")
        try store.deleteCookie(for: url)
        XCTAssertNil(try store.loadCookie(for: url))
    }

    func testCredentialStoreDeletesUnreadableCookie() throws {
        let service = "com.twodayslate.claw.tests.\(UUID().uuidString)"
        let store = LobstersCredentialStore(service: service, accessGroup: nil)
        let url = URL(string: "http://localhost:3000/")!
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "localhost:3000",
            kSecValueData as String: Data("not-json".utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        defer { try? store.deleteCookie(for: url) }

        XCTAssertEqual(SecItemAdd(query as CFDictionary, nil), errSecSuccess)
        XCTAssertNil(try store.loadCookie(for: url))
        XCTAssertNil(try store.loadCookie(for: url))
    }

    func testConfiguredLobstersOriginIncludesSchemeAndPort() {
        let configuration = APIConfiguration.shared
        XCTAssertTrue(configuration.isLobstersURL(configuration.baseURL))
        XCTAssertFalse(configuration.isLobstersURL(URL(string: "https://localhost:3000/")))
        var otherOrigin = URLComponents(
            url: configuration.baseURL,
            resolvingAgainstBaseURL: false
        )!
        otherOrigin.port = (configuration.baseURL.port ?? 80) + 1
        XCTAssertFalse(configuration.isLobstersURL(otherOrigin.url))
        XCTAssertFalse(configuration.isLobstersURL(URL(string: "http://example.com:3000/")))
    }

    @MainActor
    func testRetainedWebViewNavigationDeduplication() throws {
        let loginURL = try XCTUnwrap(URL(string: "http://localhost:3000/login"))
        let redirectedURL = try XCTUnwrap(URL(string: "http://localhost:3000/"))

        XCTAssertFalse(
            LobstersWebViewClient.shouldNavigate(
                to: loginURL,
                targetURL: loginURL,
                currentURL: loginURL,
                isLoading: false
            )
        )
        XCTAssertFalse(
            LobstersWebViewClient.shouldNavigate(
                to: loginURL,
                targetURL: loginURL,
                currentURL: redirectedURL,
                isLoading: true
            )
        )
        XCTAssertTrue(
            LobstersWebViewClient.shouldNavigate(
                to: loginURL,
                targetURL: loginURL,
                currentURL: redirectedURL,
                isLoading: false
            )
        )
        XCTAssertFalse(
            LobstersWebViewClient.shouldNavigate(
                to: loginURL,
                targetURL: loginURL,
                currentURL: redirectedURL,
                isLoading: false,
                hasActiveNavigation: true
            )
        )

        XCTAssertTrue(
            LobstersWebViewClient.hasLoadedPage(
                targetURL: loginURL,
                currentURL: loginURL,
                isLoading: false
            )
        )
        XCTAssertFalse(
            LobstersWebViewClient.hasLoadedPage(
                targetURL: nil,
                currentURL: loginURL,
                isLoading: false
            )
        )
        XCTAssertFalse(
            LobstersWebViewClient.hasLoadedPage(
                targetURL: loginURL,
                currentURL: loginURL,
                isLoading: true
            )
        )
    }

    @MainActor
    func testReadOnlyJavaScriptRetryPolicy() {
        XCTAssertTrue(
            LobstersWebViewClient.shouldRetryJavaScriptEvaluation(
                after: NSError(
                    domain: "WebKit.NavigationState",
                    code: 1,
                    userInfo: nil
                )
            )
        )
        XCTAssertFalse(
            LobstersWebViewClient.shouldRetryJavaScriptEvaluation(
                after: LobstersWebViewClient.ClientError.javaScriptTimedOut
            )
        )
        XCTAssertFalse(
            LobstersWebViewClient.shouldRetryJavaScriptEvaluation(
                after: NSError(
                    domain: WKError.errorDomain,
                    code: WKError.Code.javaScriptExceptionOccurred.rawValue,
                    userInfo: nil
                )
            )
        )
    }

    func testReadOnlyPageRequestRetryPolicy() {
        XCTAssertTrue(
            LobstersPageLoader.shouldRetryReadOnlyRequest(
                after: NSError(
                    domain: "com.apple.extensionKit.errorDomain",
                    code: 18,
                    userInfo: nil
                )
            )
        )
        XCTAssertFalse(
            LobstersPageLoader.shouldRetryReadOnlyRequest(
                after: URLError(.cancelled)
            )
        )
        XCTAssertFalse(
            LobstersPageLoader.shouldRetryReadOnlyRequest(
                after: LobstersPageLoaderError.cannotDecodeContent
            )
        )
    }

    @MainActor
    func testRetainedWebViewIgnoresSupersededNavigationErrors() {
        XCTAssertFalse(LobstersWebViewClient.shouldReportNavigationError(CancellationError()))
        XCTAssertFalse(LobstersWebViewClient.shouldReportNavigationError(
            NSError(domain: "WebKitErrorDomain", code: 102)
        ))
        XCTAssertTrue(LobstersWebViewClient.shouldReportNavigationError(
            NSError(domain: "WebKitErrorDomain", code: 101)
        ))
        XCTAssertFalse(
            LobstersWebViewClient.shouldReportNavigationError(
                URLError(.cancelled)
            )
        )
        XCTAssertTrue(
            LobstersWebViewClient.shouldReportNavigationError(
                URLError(.timedOut)
            )
        )
    }

    @MainActor
    func testFeedAndStoryClientsUseDistinctLazyWebViewsWithSharedCookies() {
        let feedClient = LobstersWebViewClient()
        let storyClient = LobstersWebViewClient(
            reloadsAfterWebContentProcessTermination: false
        )

        XCTAssertFalse(feedClient.hasCreatedWebView)
        XCTAssertFalse(storyClient.hasCreatedWebView)

        feedClient.setBackgrounded(true)
        storyClient.reloadIfNeeded()

        XCTAssertFalse(feedClient.hasCreatedWebView)
        XCTAssertFalse(storyClient.hasCreatedWebView)

        let feedWebView = feedClient.webView
        let storyWebView = storyClient.webView

        XCTAssertFalse(feedWebView === storyWebView)
        XCTAssertTrue(feedWebView.configuration.websiteDataStore.isPersistent,
                      "The production webpage cookie jar must survive app launches")
        XCTAssertTrue(
            feedWebView.configuration.websiteDataStore
                === storyWebView.configuration.websiteDataStore
        )
    }

    @MainActor
    func testSupersedingLoadsInvalidatePriorGeneration() {
        let fetcher = GenericArrayFetcher<Int>()
        let priorGeneration = fetcher.captureContentGeneration()
        fetcher.isLoading = true
        fetcher.isLoadingMore = true

        fetcher.supersedePendingLoads()

        XCTAssertFalse(fetcher.isCurrentContentGeneration(priorGeneration))
        XCTAssertFalse(fetcher.isLoading)
        XCTAssertFalse(fetcher.isLoadingMore)
    }

    @MainActor
    func testClearingLiveContentRemovesModelsFromThePriorOrigin() {
        let story = NewestStory.placeholder
        let comments = UserCommentFetcher(username: "alice")
        comments.items = [UserComment(id: "oldcomment", storyTitle: "Old origin",
            storyURL: URL(string: "http://localhost:3000/s/old01/title")!,
            url: URL(string: "http://localhost:3000/c/oldcomment")!,
            html: "<p>Old comment</p>", date: nil)]
        let tagFetcher = TagStoryFetcher(tags: ["test"])
        let storyFetcher = StoryFetcher("old01")
        let detail = Story(
            short_id: "old01",
            short_id_url: "http://localhost:3000/s/old01",
            created_at: "2026-07-29T12:00:00.000+0000",
            title: "Old origin",
            url: "https://example.com/old",
            score: 1,
            flags: 0,
            comment_count: 0,
            description: "",
            comments_url: "http://localhost:3000/s/old01",
            submitter_user: "alice",
            user_is_author: false,
            tags: ["test"],
            comments: []
        )

        HottestFetcher.shared.items = [story]
        NewestFetcher.shared.items = [story]
        tagFetcher.items = [story]
        storyFetcher.story = detail
        StoryFetcher.cachedStories = [detail]
        TagStoryFetcher.cachedStories[["test"]] = ParsedStoryList(stories: [story], skippedStoryCount: 1)

        LobstersContentRefresher.clearLiveContent()

        XCTAssertTrue(HottestFetcher.shared.items.isEmpty)
        XCTAssertTrue(NewestFetcher.shared.items.isEmpty)
        XCTAssertTrue(tagFetcher.items.isEmpty)
        XCTAssertTrue(comments.items.isEmpty)
        XCTAssertNil(storyFetcher.story)
        XCTAssertTrue(StoryFetcher.cachedStories.isEmpty)
        XCTAssertTrue(TagStoryFetcher.cachedStories.isEmpty)
    }

    @MainActor
    func testCancelledLoginCannotCaptureACompletedNavigation() {
        XCTAssertTrue(
            LobstersSession.shouldCaptureSession(
                state: .signingIn,
                coordinatedAuthenticationUsername: nil
            )
        )
        XCTAssertFalse(
            LobstersSession.shouldCaptureSession(
                state: .signedOut,
                coordinatedAuthenticationUsername: nil
            )
        )
    }

    func testStoredCredentialsRequireAnActiveEntitlement() {
        let now = Date(timeIntervalSince1970: 1_700_000_000)

        XCTAssertFalse(
            LobstersEntitlementSnapshot(
                isEntitled: false,
                validUntil: nil
            ).allowsAuthenticatedRequests(at: now)
        )
        XCTAssertFalse(
            LobstersEntitlementSnapshot(
                isEntitled: true,
                validUntil: now.addingTimeInterval(-1)
            ).allowsAuthenticatedRequests(at: now)
        )
        XCTAssertTrue(
            LobstersEntitlementSnapshot(
                isEntitled: true,
                validUntil: now.addingTimeInterval(1)
            ).allowsAuthenticatedRequests(at: now)
        )
        XCTAssertTrue(
            LobstersEntitlementSnapshot(
                isEntitled: true,
                validUntil: nil
            ).allowsAuthenticatedRequests(at: now)
        )
    }

    func testLocalLobstersMainHTMLMatchesCurrentParsers() async throws {
        let baseURL = APIConfiguration.shared.baseURL
        guard baseURL.host == "localhost" || baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Integration tests only run against the configured local Lobsters server.")
        }

        let store = LobstersCredentialStore(
            service: "com.twodayslate.claw.tests.local-public",
            accessGroup: nil
        )
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        // A cold Simulator can take several seconds to launch its networking
        // process on CI even after the host-side readiness check succeeds.
        sessionConfiguration.timeoutIntervalForRequest = 15
        let loader = LobstersPageLoader(
            session: URLSession(configuration: sessionConfiguration),
            credentialStore: store
        )
        let page: LoadedLobstersPage
        do {
            page = try await loader.load(baseURL)
        } catch let error as URLError where error.code == .cannotConnectToHost {
            throw XCTSkip("The disposable local Lobsters server is not running.")
        }
        let parsedFeed = try await StoryListHTMLParser.parseOffMain(
            page.html,
            pageURL: page.response.url ?? baseURL
        )
        XCTAssertEqual(parsedFeed.skippedStoryCount, 0)
        let stories = parsedFeed.stories

        let first = try XCTUnwrap(
            stories.first,
            "The local compatibility test needs at least one seeded story."
        )
        let tag = try XCTUnwrap(first.tags.first)
        for feedURL in [
            APIConfiguration.shared.newestWebpageURL(),
            APIConfiguration.shared.tagStoryWebpageURL(tags: [tag])
        ] {
            let feed = try await loader.load(feedURL)
            let feedStories = try StoryListHTMLParser.parse(
                feed.html,
                pageURL: feed.response.url ?? feedURL
            )
            XCTAssertEqual(feedStories.skippedStoryCount, 0)
            XCTAssertFalse(feedStories.stories.isEmpty, "Expected stories at \(feedURL.path)")
        }
        let detailURL = APIConfiguration.shared.storyURL(shortId: first.short_id)
        let detail = try await loader.load(detailURL)
        let story = try await StoryHTMLParser.parseOffMain(
            detail.html,
            pageURL: detail.response.url ?? detailURL
        )
        XCTAssertEqual(story.short_id, first.short_id)
        XCTAssertEqual(story.title, first.title)
        XCTAssertEqual(story.submitter_user, first.submitter_user)
        XCTAssertEqual(story.comments_unavailable, false)
    }

    @MainActor
    func testLocalWebViewClearsCancelledLoginForm() async throws {
        let configuration = APIConfiguration.shared
        guard configuration.baseURL.host == "localhost"
                || configuration.baseURL.host == "127.0.0.1" else {
            throw XCTSkip("WebView integration tests only run against local Lobsters.")
        }

        let client = LobstersWebViewClient(dataStore: .nonPersistent())
        do {
            _ = try await client.load(configuration.loginURL())
        } catch let error as URLError where error.code == .cannotConnectToHost {
            throw XCTSkip("The disposable local Lobsters server is not running.")
        }
        _ = try await client.callAsyncJavaScript(
            """
            const email = document.getElementById('email');
            const password = document.getElementById('password');
            if (!email || !password) return false;
            email.value = 'cancelled-user';
            password.value = 'cancelled-password';
            return true;
            """
        )

        await client.clearSensitivePageContents()

        let fieldCount = try await client.webView.evaluateJavaScript(
            "document.querySelectorAll('input, textarea').length"
        ) as? Int
        XCTAssertEqual(fieldCount, 0)

        try client.reset(to: configuration.loginURL())
        _ = try await client.load(configuration.loginURL())
        let restoredPassword = try await client.evaluateJavaScript(
            "document.getElementById('password')?.value || ''"
        ) as? String
        XCTAssertEqual(restoredPassword, "")
    }

    @MainActor
    func testLocalWebViewJavaScriptTimeoutDoesNotHang() async throws {
        let configuration = APIConfiguration.shared
        guard configuration.baseURL.host == "localhost"
                || configuration.baseURL.host == "127.0.0.1" else {
            throw XCTSkip("WebView integration tests only run against local Lobsters.")
        }

        let client = LobstersWebViewClient(dataStore: .nonPersistent())
        do {
            _ = try await client.load(configuration.loginURL())
        } catch let error as URLError where error.code == .cannotConnectToHost {
            throw XCTSkip("The disposable local Lobsters server is not running.")
        }

        do {
            _ = try await client.callAsyncJavaScript(
                "await new Promise(() => {})",
                timeout: .milliseconds(100)
            )
            XCTFail("Expected JavaScript execution to time out.")
        } catch LobstersWebViewClient.ClientError.javaScriptTimedOut {
            // Expected: this must complete even when page JavaScript cannot.
        }
    }

    @MainActor
    func testLocalRateLimitPreservesLoginAndStopsFurtherRequests() async throws {
        let configuration = APIConfiguration.shared
        let baseURL = configuration.baseURL
        guard ["localhost", "127.0.0.1"].contains(baseURL.host ?? "") else {
            throw XCTSkip("Authenticated integration tests only run against local Lobsters.")
        }
        let credentialStore = LobstersCredentialStore(
            service: "com.twodayslate.claw.tests.rate-limit.\(UUID().uuidString)",
            accessGroup: nil
        )
        defer { try? credentialStore.deleteCookie(for: baseURL) }
        let throttle = LobstersRequestThrottle(minimumInterval: 1)
        let dataStore = WKWebsiteDataStore.nonPersistent()
        let feedClient = LobstersWebViewClient(dataStore: dataStore, throttle: throttle)
        let storyClient = LobstersWebViewClient(dataStore: dataStore, throttle: throttle)
        let pageLoader = LobstersPageLoader(
            credentialStore: credentialStore,
            storedCredentialPolicy: .always,
            throttle: throttle
        )
        let session = LobstersSession(
            credentialStore: credentialStore,
            pageLoader: pageLoader,
            webClient: feedClient,
            storyWebClient: storyClient,
            avatarLoader: LobstersAvatarLoader(pageLoader: pageLoader),
            coordinator: LobstersSessionCoordinator()
        )
        session.setEntitlementAvailable(true)
        await session.start()
        session.beginLogin()
        _ = try await feedClient.load(configuration.loginURL())
        _ = try await feedClient.callAsyncJavaScriptWaitingForNavigation(
            """
            const email = document.getElementById('email');
            email.value = 'test';
            document.getElementById('password').value = 'test';
            setTimeout(() => email.form.requestSubmit(), 0);
            return true;
            """
        )
        for _ in 0..<200 where !session.isAuthenticated {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(session.isAuthenticated)
        let cookie = try XCTUnwrap(credentialStore.loadCookie(for: baseURL))
        let navigationCount = feedClient.completedNavigationCount
        do {
            _ = try await feedClient.load(baseURL.appendingPathComponent("_claw_test/rate_limit"))
            XCTFail("The local fixture must return upstream's HTTP 429 response")
        } catch LobstersPageLoaderError.rateLimited {}
        XCTAssertTrue(session.isAuthenticated)
        XCTAssertEqual(session.username, "test")
        XCTAssertEqual(try credentialStore.loadCookie(for: baseURL), cookie)
        XCTAssertEqual(feedClient.completedNavigationCount, navigationCount,
                       "A throttle page must never be captured as an anonymous login")
        XCTAssertTrue(session.errorMessage?.contains("temporarily limiting requests") == true)
        do {
            _ = try await pageLoader.load(baseURL)
            XCTFail("Native requests must honor a cooldown learned by WebKit")
        } catch LobstersPageLoaderError.rateLimited {}
        do {
            _ = try await storyClient.load(configuration.newestWebpageURL())
            XCTFail("Other WebViews must honor the same cooldown")
        } catch LobstersPageLoaderError.rateLimited {}
        XCTAssertTrue(session.isAuthenticated)
        XCTAssertEqual(try credentialStore.loadCookie(for: baseURL), cookie)
    }

    @MainActor
    func testLocalSessionRecoversWhenRetainedWebViewLosesCookie() async throws {
        let configuration = APIConfiguration.shared
        let baseURL = configuration.baseURL
        guard ["localhost", "127.0.0.1"].contains(baseURL.host ?? "") else {
            throw XCTSkip("Authenticated integration tests only run against local Lobsters.")
        }

        let credentialStore = LobstersCredentialStore(
            service: "com.twodayslate.claw.tests.login-cookie-recovery.\(UUID().uuidString)",
            accessGroup: nil
        )
        defer { try? credentialStore.deleteCookie(for: baseURL) }
        let dataStore = WKWebsiteDataStore.nonPersistent()
        let feedClient = LobstersWebViewClient(dataStore: dataStore)
        let storyClient = LobstersWebViewClient(dataStore: dataStore)
        let coordinator = LobstersSessionCoordinator()
        let pageLoader = LobstersPageLoader(
            credentialStore: credentialStore,
            storedCredentialPolicy: .always
        )
        let session = LobstersSession(
            credentialStore: credentialStore,
            pageLoader: pageLoader,
            webClient: feedClient,
            storyWebClient: storyClient,
            coordinator: coordinator
        )
        session.setEntitlementAvailable(true)
        await session.start()
        session.beginLogin()
        _ = try await feedClient.load(configuration.loginURL())
        _ = try await feedClient.callAsyncJavaScriptWaitingForNavigation(
            """
            const email = document.getElementById('email');
            const password = document.getElementById('password');
            email.value = 'test';
            password.value = 'test';
            setTimeout(() => email.form.requestSubmit(), 0);
            return true;
            """
        )
        for _ in 0..<200 where !session.isAuthenticated {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(session.isAuthenticated)
        XCTAssertNotNil(try credentialStore.loadCookie(for: baseURL))

        // An anonymous response that started before login can expire WebKit's
        // cookie after login completes. The Keychain credential is still valid.
        for cookie in await feedClient.allCookies()
        where cookie.name == LobstersCredentialStore.cookieName {
            await feedClient.deleteCookie(cookie)
        }
        _ = try await storyClient.load(configuration.hottestWebpageURL())
        for _ in 0..<200 {
            let cookies = await feedClient.allCookies()
            if !session.isAuthenticated || cookies.contains(where: {
                $0.name == LobstersCredentialStore.cookieName
            }) {
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertTrue(session.isAuthenticated, "An anonymous retained page must not discard a valid login.")
        // Lobsters may rotate the cookie during authenticated validation.
        XCTAssertNotNil(try credentialStore.loadCookie(for: baseURL))
        let cookies = await feedClient.allCookies()
        XCTAssertTrue(cookies.contains { $0.name == LobstersCredentialStore.cookieName })

        let restored = LobstersSession(
            credentialStore: credentialStore,
            pageLoader: pageLoader,
            webClient: LobstersWebViewClient(dataStore: .nonPersistent()),
            storyWebClient: LobstersWebViewClient(dataStore: .nonPersistent()),
            coordinator: coordinator
        )
        restored.setEntitlementAvailable(true)
        await restored.start()
        XCTAssertEqual(restored.username, "test", "The recovered login must survive a new session.")

        _ = try await feedClient.load(configuration.settingsURL())
        _ = try await feedClient.callAsyncJavaScriptWaitingForNavigation(
            LobstersWebActions.logout
        )
        for _ in 0..<200 where session.state != .signedOut {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(session.state, .signedOut, "An explicit website logout must not recover the old cookie.")
        XCTAssertNil(try credentialStore.loadCookie(for: baseURL))
        await restored.signOut()
        await session.signOut()
    }

    @MainActor
    func testLocalSessionRestoresFromPersistentBrowserCookiesWithoutKeychain() async throws {
        let configuration = APIConfiguration.shared
        let baseURL = configuration.baseURL
        guard ["localhost", "127.0.0.1"].contains(baseURL.host ?? "") else {
            throw XCTSkip("Authenticated integration tests only run against local Lobsters.")
        }
        let store = LobstersCredentialStore(service: "claw.tests.persistent.\(UUID())", accessGroup: nil)
        defer { try? store.deleteCookie(for: baseURL) }
        let identifier = UUID()
        let browserStore = WKWebsiteDataStore(forIdentifier: identifier)
        let feed = LobstersWebViewClient(dataStore: browserStore)
        let loader = LobstersPageLoader(credentialStore: store, storedCredentialPolicy: .always)
        let session = LobstersSession(
            credentialStore: store, pageLoader: loader, webClient: feed,
            storyWebClient: LobstersWebViewClient(dataStore: browserStore),
            coordinator: LobstersSessionCoordinator()
        )
        session.setEntitlementAvailable(true)
        session.preparePage(for: .Hottest)
        XCTAssertFalse(feed.hasCreatedWebView, "A hidden page must not load before cookie restoration")
        await session.start()
        session.beginLogin()
        _ = try await feed.load(configuration.loginURL())
        _ = try await feed.callAsyncJavaScriptWaitingForNavigation(
            """
            const email = document.getElementById('email');
            email.value = 'test';
            document.getElementById('password').value = 'test';
            setTimeout(() => email.form.requestSubmit(), 0);
            return true;
            """
        )
        for _ in 0..<200 where !session.isAuthenticated {
            try await Task.sleep(for: .milliseconds(50))
        }
        XCTAssertEqual(session.username, "test")
        let preference = try XCTUnwrap(HTTPCookie(properties: [
            .name: "tag_filters", .value: "test", .domain: baseURL.host!,
            .path: "/", .expires: Date().addingTimeInterval(3600)
        ]))
        await feed.setCookie(preference)
        try store.deleteCookie(for: baseURL)

        let reopenedStore = WKWebsiteDataStore(forIdentifier: identifier)
        let reopenedFeed = LobstersWebViewClient(dataStore: reopenedStore)
        let restored = LobstersSession(
            credentialStore: store, pageLoader: loader, webClient: reopenedFeed,
            storyWebClient: LobstersWebViewClient(dataStore: reopenedStore),
            coordinator: LobstersSessionCoordinator()
        )
        restored.setEntitlementAvailable(true)
        await restored.start()
        XCTAssertEqual(restored.username, "test", "The browser session must be sufficient to restore login")
        XCTAssertEqual(try store.loadCookie(for: baseURL)?.username, "test")
        let cookies = await reopenedFeed.allCookies()
        XCTAssertTrue(cookies.contains { $0.name == preference.name && $0.value == preference.value })

        await restored.signOut()
        XCTAssertNil(try store.loadCookie(for: baseURL))
        let signedOutCookies = await reopenedFeed.allCookies()
        XCTAssertFalse(signedOutCookies.contains { $0.name == LobstersCredentialStore.cookieName })
        XCTAssertTrue(signedOutCookies.contains { $0.name == preference.name }, "Sign-out need not erase website preferences")
        await browserStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
    }

    @MainActor
    func testLocalSessionRejectsInvalidSavedCookie() async throws {
        let baseURL = APIConfiguration.shared.baseURL
        guard ["localhost", "127.0.0.1"].contains(baseURL.host ?? "") else {
            throw XCTSkip("Authenticated integration tests only run against local Lobsters.")
        }
        let credentialStore = LobstersCredentialStore(
            service: "com.twodayslate.claw.tests.invalid-login.\(UUID().uuidString)",
            accessGroup: nil
        )
        defer { try? credentialStore.deleteCookie(for: baseURL) }
        let cookie = try XCTUnwrap(HTTPCookie(properties: [
            .name: LobstersCredentialStore.cookieName,
            .value: "invalid-local-test-session",
            .domain: try XCTUnwrap(baseURL.host),
            .path: "/"
        ]))
        try credentialStore.saveCookie(cookie, for: baseURL)
        let session = LobstersSession(
            credentialStore: credentialStore,
            pageLoader: LobstersPageLoader(
                credentialStore: credentialStore,
                storedCredentialPolicy: .always
            ),
            webClient: LobstersWebViewClient(dataStore: .nonPersistent()),
            storyWebClient: LobstersWebViewClient(dataStore: .nonPersistent()),
            coordinator: LobstersSessionCoordinator()
        )
        session.setEntitlementAvailable(true)
        await session.start()
        XCTAssertEqual(session.state, .signedOut)
        XCTAssertNil(try credentialStore.loadCookie(for: baseURL))
    }

    @MainActor
    func testLocalSessionReloadsRetainedAnonymousStoryAfterLogin() async throws {
        let configuration = APIConfiguration.shared
        let baseURL = configuration.baseURL
        guard baseURL.host == "localhost" || baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Authenticated integration tests only run against local Lobsters.")
        }

        let credentialStore = LobstersCredentialStore(
            service: "com.twodayslate.claw.tests.login-story-reload.\(UUID().uuidString)",
            accessGroup: nil
        )
        defer { try? credentialStore.deleteCookie(for: baseURL) }

        let dataStore = WKWebsiteDataStore.nonPersistent()
        let feedClient = LobstersWebViewClient(dataStore: dataStore)
        let storyClient = LobstersWebViewClient(
            dataStore: dataStore,
            reloadsAfterWebContentProcessTermination: false
        )
        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.httpCookieStorage = nil
        sessionConfiguration.httpShouldSetCookies = false
        let pageLoader = LobstersPageLoader(
            session: URLSession(configuration: sessionConfiguration),
            credentialStore: credentialStore,
            storedCredentialPolicy: .always
        )
        let session = LobstersSession(
            credentialStore: credentialStore,
            pageLoader: pageLoader,
            webClient: feedClient,
            storyWebClient: storyClient,
            coordinator: LobstersSessionCoordinator()
        )
        session.setEntitlementAvailable(true)
        await session.start()
        XCTAssertFalse(session.isAuthenticated)

        do {
            _ = try await storyClient.load(configuration.hottestWebpageURL())
        } catch let error as URLError where error.code == .cannotConnectToHost {
            throw XCTSkip("The disposable local Lobsters server is not running.")
        }
        let loadedShortID = try await storyClient.evaluateJavaScript(
            "document.querySelector('li.story[data-shortid]')?.dataset.shortid || ''"
        ) as? String
        let shortID = try XCTUnwrap(loadedShortID)
        guard !shortID.isEmpty else {
            throw XCTSkip("The disposable local Lobsters server has no stories.")
        }

        let storyURL = configuration.storyURL(shortId: shortID)
        _ = try await storyClient.load(storyURL)
        let anonymousUsername = try await storyClient.evaluateJavaScript(
            "document.body?.dataset?.username || ''"
        ) as? String
        XCTAssertEqual(anonymousUsername, "")
        let anonymousNavigationCount = storyClient.completedNavigationCount

        session.beginLogin()
        _ = try await feedClient.load(configuration.loginURL())
        let submitted = try await feedClient.callAsyncJavaScriptWaitingForNavigation(
            """
            const email = document.getElementById('email');
            const password = document.getElementById('password');
            const form = email?.form;
            if (!email || !password || !form) return false;
            email.value = username;
            password.value = passphrase;
            setTimeout(() => form.requestSubmit(), 0);
            return true;
            """,
            arguments: ["username": "test", "passphrase": "test"]
        )
        XCTAssertEqual(submitted as? Bool, true)

        for _ in 0..<200 {
            if session.isAuthenticated,
               storyClient.completedNavigationCount > anonymousNavigationCount {
                break
            }
            try await Task.sleep(for: .milliseconds(50))
        }

        XCTAssertTrue(session.isAuthenticated)
        XCTAssertGreaterThan(
            storyClient.completedNavigationCount,
            anonymousNavigationCount
        )
        let authenticatedUsername = try await storyClient.evaluateJavaScript(
            "document.body?.dataset?.username || ''"
        ) as? String
        XCTAssertEqual(authenticatedUsername, "test")

        await session.signOut()
    }

    @MainActor
    func testLocalAuthenticatedWebpageActionsRoundTrip() async throws {
        let configuration = APIConfiguration.shared
        let baseURL = configuration.baseURL
        guard baseURL.host == "localhost" || baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Authenticated integration tests only run against local Lobsters.")
        }

        let probeConfiguration = URLSessionConfiguration.ephemeral
        // A cold Simulator can take several seconds to launch its networking
        // process on CI even after the host-side readiness check succeeds.
        probeConfiguration.timeoutIntervalForRequest = 15
        let probe = LobstersPageLoader(
            session: URLSession(configuration: probeConfiguration),
            credentialStore: LobstersCredentialStore(
                service: "com.twodayslate.claw.tests.web-actions-probe",
                accessGroup: nil
            )
        )
        do {
            _ = try await probe.load(baseURL)
        } catch let error as URLError where error.code == .cannotConnectToHost {
            throw XCTSkip("The disposable local Lobsters server is not running.")
        }

        let client = LobstersWebViewClient(dataStore: .nonPersistent())
        // Exercise the real login redirect in a visible WebKit view. An
        // offscreen view can be suspended between the POST and the new page.
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first { $0.activationState == .foregroundActive })
        let previousWindow = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        controller.view = client.webView
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer {
            client.webView.stopLoading()
            window.isHidden = true
            window.rootViewController = nil
            previousWindow?.makeKey()
        }
        XCTAssertTrue(client.webView.window === window)
        _ = try await client.load(configuration.loginURL())
        let submitted = try await client.callAsyncJavaScriptWaitingForNavigation(
            """
            const email = document.getElementById('email');
            const password = document.getElementById('password');
            const form = email?.form;
            if (!email || !password || !form) return false;
            email.value = username;
            password.value = passphrase;
            setTimeout(() => form.requestSubmit(), 0);
            return true;
            """,
            arguments: ["username": "test", "passphrase": "test"]
        )
        XCTAssertEqual(submitted as? Bool, true)
        let signedInUsername = try await client.evaluateJavaScript(
            "document.body?.dataset?.username || ''"
        ) as? String
        XCTAssertEqual(signedInUsername, "test")

        let fixtureID = try await createFixtureStory(in: client, configuration: configuration)
        do {
            try await assertAuthenticatedActions(
                in: client,
                storyID: fixtureID,
                configuration: configuration
            )
            try await deleteFixtureStory(
                fixtureID,
                in: client,
                configuration: configuration
            )
            try await logOut(client, configuration: configuration)
        } catch {
            try? await deleteFixtureStory(
                fixtureID,
                in: client,
                configuration: configuration
            )
            try? await logOut(client, configuration: configuration)
            throw error
        }
    }

    @MainActor
    func testLocalSessionKeepsFeedLoadedAndDoesNotReloadAfterSuccessfulVote() async throws {
        let configuration = APIConfiguration.shared
        let baseURL = configuration.baseURL
        guard baseURL.host == "localhost" || baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Authenticated integration tests only run against local Lobsters.")
        }

        let credentialStore = LobstersCredentialStore(
            service: "com.twodayslate.claw.tests.two-webviews.\(UUID().uuidString)",
            accessGroup: nil
        )
        defer { try? credentialStore.deleteCookie(for: baseURL) }

        let dataStore = WKWebsiteDataStore.nonPersistent()
        let feedClient = LobstersWebViewClient(dataStore: dataStore)
        let storyClient = LobstersWebViewClient(
            dataStore: dataStore,
            reloadsAfterWebContentProcessTermination: false
        )
        do {
            _ = try await feedClient.load(configuration.loginURL())
        } catch let error as URLError where error.code == .cannotConnectToHost {
            throw XCTSkip("The disposable local Lobsters server is not running.")
        }
        let submitted = try await feedClient.callAsyncJavaScriptWaitingForNavigation(
            """
            const email = document.getElementById('email');
            const password = document.getElementById('password');
            const form = email?.form;
            if (!email || !password || !form) return false;
            email.value = username;
            password.value = passphrase;
            setTimeout(() => form.requestSubmit(), 0);
            return true;
            """,
            arguments: ["username": "test", "passphrase": "test"]
        )
        XCTAssertEqual(submitted as? Bool, true)

        let cookies = await feedClient.allCookies()
        let cookie = try XCTUnwrap(cookies.first(where: {
            StoredLobstersCookie($0, for: baseURL) != nil
        }))
        try credentialStore.saveCookie(cookie, for: baseURL)

        let sessionConfiguration = URLSessionConfiguration.ephemeral
        sessionConfiguration.httpCookieStorage = nil
        sessionConfiguration.httpShouldSetCookies = false
        let pageLoader = LobstersPageLoader(
            session: URLSession(configuration: sessionConfiguration),
            credentialStore: credentialStore,
            storedCredentialPolicy: .always
        )
        let session = LobstersSession(
            credentialStore: credentialStore,
            pageLoader: pageLoader,
            webClient: feedClient,
            storyWebClient: storyClient,
            coordinator: LobstersSessionCoordinator()
        )
        session.setEntitlementAvailable(true)
        await session.start()
        XCTAssertTrue(session.isAuthenticated)

        let fixtureID = try await createFixtureStory(
            in: feedClient,
            configuration: configuration
        )
        do {
            let feedURL = configuration.hottestWebpageURL()
            session.preparePage(for: .Hottest)
            _ = try await feedClient.load(feedURL)
            let loadedFeedURL = try XCTUnwrap(feedClient.currentURL)

            let storyURL = configuration.storyURL(shortId: fixtureID)
            // Opening the native story no longer primes WebKit. The first
            // action must load its own page; later votes reuse that document.
            XCTAssertNil(storyClient.currentURL)
            try await session.setStoryUpvoted(false, shortID: fixtureID, commentsURL: storyURL)
            let loadedStoryURL = try XCTUnwrap(storyClient.currentURL)
            let initialState = try await voteState(
                in: storyClient,
                selector: "#story_\(fixtureID)"
            )
            let completedNavigations = storyClient.completedNavigationCount

            try await session.setStoryUpvoted(
                !initialState,
                shortID: fixtureID,
                commentsURL: storyURL
            )

            XCTAssertEqual(feedClient.currentURL, loadedFeedURL)
            XCTAssertEqual(storyClient.currentURL, loadedStoryURL)
            XCTAssertEqual(storyClient.completedNavigationCount, completedNavigations)
            let updatedState = try await voteState(
                in: storyClient,
                selector: "#story_\(fixtureID)"
            )
            XCTAssertEqual(updatedState, !initialState)

            let swipeConfirmed = try await session.performStoryInteraction(.vote, desiredState: initialState,
                shortID: fixtureID, commentsURL: storyURL)
            XCTAssertEqual(swipeConfirmed.enabled, initialState)
            XCTAssertEqual(storyClient.completedNavigationCount, completedNavigations,
                           "A completed swipe vote request must keep the loaded page")

            // The discussion form supplies membership even on an idempotent
            // save. A standalone action must not invalidate unrelated rows.
            var unrelated = NewestStory.placeholder
            unrelated.user_saved = false
            unrelated.membership = .standalone
            unrelated.swipeStateRequestStartedAt = Date()
            await session.refreshBookmark(for: unrelated)
            for interaction in [LobstersSession.StoryInteraction.vote, .save, .hide] {
                // A stale row can request a state the retained webpage already has.
                // Repeating that request must never reverse the displayed action.
                for desiredState in [true, true, false, false] {
                    let confirmed = try await session.performStoryInteraction(interaction, desiredState: desiredState,
                        shortID: fixtureID, commentsURL: storyURL)
                    XCTAssertEqual(confirmed.enabled, desiredState)
                    if interaction == .save {
                        XCTAssertEqual(session.isSaved(unrelated), false)
                        XCTAssertFalse(try XCTUnwrap(session.bookmarks).needsRefresh(unrelated))
                    }
                    let actualState = try await storyClient.callAsyncJavaScript(
                        "return document.getElementById('story_' + shortID).classList.contains(cssClass);",
                        arguments: ["shortID": fixtureID, "cssClass": interaction.cssClass])
                    XCTAssertEqual(actualState as? Bool, desiredState, "\(interaction) must apply the requested state")
                }
                // JSON profile rows have neutral labels until account state is known.
                for expected in [true, false] {
                    let confirmed = try await session.performStoryInteraction(interaction, desiredState: nil,
                        shortID: fixtureID, commentsURL: storyURL)
                    XCTAssertEqual(confirmed.enabled, expected, "A neutral action must resolve the current webpage state")
                }
            }

            // Another webpage can change the account while the action client
            // retains a document whose class already matches the next request.
            let otherClient = LobstersWebViewClient(dataStore: dataStore)
            func persistedState(_ interaction: LobstersSession.StoryInteraction) async throws -> Bool? {
                let page = try await pageLoader.load(storyURL)
                let story = try StoryHTMLParser.parse(page.html, pageURL: storyURL)
                switch interaction {
                case .vote: return story.user_upvoted
                case .save: return story.user_saved
                case .hide: return story.user_hidden
                }
            }
            func changeElsewhere(_ interaction: LobstersSession.StoryInteraction, to desired: Bool) async throws {
                _ = try await otherClient.load(storyURL, refresh: true)
                let script = interaction == .vote ? LobstersWebActions.storyVote : LobstersWebActions.storyFormAction
                let result = try await otherClient.callAsyncJavaScript(script,
                    arguments: ["shortID": fixtureID, "kind": interaction.rawValue,
                                "cssClass": interaction.cssClass, "desiredState": desired])
                let confirmed = (result as? [String: Any])?[interaction == .vote ? "upvoted" : "enabled"] as? Bool
                XCTAssertEqual(confirmed, desired)
                let persisted = try await persistedState(interaction)
                XCTAssertEqual(persisted, desired)
            }
            for interaction in [LobstersSession.StoryInteraction.vote, .save, .hide] {
                for desired in [true, false] {
                    _ = try await session.performStoryInteraction(interaction, desiredState: desired,
                        shortID: fixtureID, commentsURL: storyURL)
                    try await changeElsewhere(interaction, to: !desired)

                    let confirmed = try await session.performStoryInteraction(interaction, desiredState: desired,
                        shortID: fixtureID, commentsURL: storyURL)
                    XCTAssertEqual(confirmed.enabled, desired)
                    let persisted = try await persistedState(interaction)
                    XCTAssertEqual(persisted, desired,
                                   "\(interaction) must persist after another client changes the account")
                    if interaction == .vote {
                        try await changeElsewhere(interaction, to: !desired)
                        let toggled = try await session.performStoryInteraction(interaction, desiredState: nil,
                            shortID: fixtureID, commentsURL: storyURL)
                        XCTAssertEqual(toggled.enabled, desired, "A neutral vote must toggle the current server state")
                        let toggledState = try await persistedState(interaction)
                        XCTAssertEqual(toggledState, desired)
                    }
                }
            }

            try await deleteFixtureStory(
                fixtureID,
                in: feedClient,
                configuration: configuration
            )
            try await logOut(feedClient, configuration: configuration)
        } catch {
            try? await deleteFixtureStory(
                fixtureID,
                in: feedClient,
                configuration: configuration
            )
            try? await logOut(feedClient, configuration: configuration)
            throw error
        }
    }

    @MainActor
    func testLocalStoryVoteRetriesUntilWebpageHandlerIsReady() async throws {
        let configuration = APIConfiguration.shared
        let baseURL = configuration.baseURL
        guard baseURL.host == "localhost" || baseURL.host == "127.0.0.1" else {
            throw XCTSkip("Authenticated integration tests only run against local Lobsters.")
        }

        let client = LobstersWebViewClient(dataStore: .nonPersistent())
        do {
            _ = try await client.load(configuration.loginURL())
        } catch let error as URLError where error.code == .cannotConnectToHost {
            throw XCTSkip("The disposable local Lobsters server is not running.")
        }
        let submitted = try await client.callAsyncJavaScriptWaitingForNavigation(
            """
            const email = document.getElementById('email');
            const password = document.getElementById('password');
            const form = email?.form;
            if (!email || !password || !form) return false;
            email.value = username;
            password.value = passphrase;
            setTimeout(() => form.requestSubmit(), 0);
            return true;
            """,
            arguments: ["username": "test", "passphrase": "test"]
        )
        XCTAssertEqual(submitted as? Bool, true)

        let fixtureID = try await createFixtureStory(
            in: client,
            configuration: configuration
        )
        do {
            let initialState = try await voteState(
                in: client,
                selector: "#story_\(fixtureID)"
            )
            try await assertStoryVoteRoundTripAfterIgnoredFirstClick(
                client: client,
                storyID: fixtureID,
                initialState: initialState
            )
            try await deleteFixtureStory(
                fixtureID,
                in: client,
                configuration: configuration
            )
            try await logOut(client, configuration: configuration)
        } catch {
            try? await deleteFixtureStory(
                fixtureID,
                in: client,
                configuration: configuration
            )
            try? await logOut(client, configuration: configuration)
            throw error
        }
    }

    @MainActor
    private func createFixtureStory(
        in client: LobstersWebViewClient,
        configuration: APIConfiguration
    ) async throws -> String {
        let marker = UUID().uuidString
        _ = try await client.load(configuration.newStoryURL())
        let submitted = try await client.callAsyncJavaScriptWaitingForNavigation(
            """
            const form = document.querySelector('#story_holder form');
            const title = document.getElementById('story_title');
            const tags = document.getElementById('story_tags');
            const description = document.getElementById('story_description');
            const submit = form?.querySelector('input[type="submit"][value="Submit"]');
            if (!form || !title || !tags || !description || !submit) return false;
            title.value = storyTitle;
            description.value = storyDescription;
            for (const option of tags.options) option.selected = option.value === 'test';
            setTimeout(() => form.requestSubmit(submit), 0);
            return true;
            """,
            arguments: [
                "storyTitle": "Claw webpage integration fixture \(marker)",
                "storyDescription": "Disposable local-only Claw integration fixture \(marker)."
            ]
        )
        XCTAssertEqual(submitted as? Bool, true)
        let shortID = try await client.evaluateJavaScript(
            "document.querySelector('li.story[data-shortid]')?.dataset.shortid || ''"
        ) as? String
        return try XCTUnwrap(shortID.flatMap { $0.isEmpty ? nil : $0 })
    }

    @MainActor
    private func assertAuthenticatedActions(
        in client: LobstersWebViewClient,
        storyID: String,
        configuration: APIConfiguration
    ) async throws {
        let storyURL = configuration.storyURL(shortId: storyID)
        _ = try await client.load(storyURL)
        let initialStoryVote = try await voteState(
            in: client,
            selector: "#story_\(storyID)"
        )
        try await assertVoteRoundTrip(
            client: client,
            script: LobstersWebActions.storyVote,
            id: storyID,
            initialState: initialStoryVote
        )
        try await assertStoryVoteRoundTripWithURLInput(
            client: client,
            storyID: storyID,
            initialState: initialStoryVote
        )

        // Exercise the real save/hide forms and verify persistence across navigation.
        for (kind, cssClass) in [("save", "saved"), ("hide", "hidden")] {
            for desired in [true, false] {
                let result = try await client.callAsyncJavaScript(LobstersWebActions.storyFormAction,
                    arguments: ["shortID": storyID, "kind": kind, "cssClass": cssClass, "desiredState": desired])
                XCTAssertEqual((result as? [String: Any])?["enabled"] as? Bool, desired)
                _ = try await client.load(storyURL)
                let persisted = try StoryHTMLParser.parse(try await pageHTML(from: client), pageURL: storyURL)
                XCTAssertEqual(kind == "save" ? persisted.user_saved : persisted.user_hidden, desired)
            }
        }

        let marker = "Claw webpage action \(UUID().uuidString)"
        let parentResult = try await client.callAsyncJavaScript(
            LobstersWebActions.submitComment,
            arguments: [
                "mode": "new",
                "targetID": "",
                "storyID": storyID,
                "text": marker + " parent"
            ]
        )
        let parentCommentID = try XCTUnwrap(parentResult as? String)
        var parsedStory = try await waitForStory(
            in: client,
            pageURL: storyURL
        ) { story in
            story.comments.contains { $0.short_id == parentCommentID }
        }
        let parentComment = try XCTUnwrap(parsedStory.comments.first(where: {
            $0.short_id == parentCommentID
        }))
        XCTAssertTrue(parentComment.comment.contains(marker + " parent"))
        XCTAssertEqual(parentComment.can_vote, true)
        let initialCommentVote = try await voteState(
            in: client,
            selector: "#c_\(parentComment.short_id)"
        )
        try await assertVoteRoundTrip(
            client: client,
            script: LobstersWebActions.commentVote,
            id: parentComment.short_id,
            initialState: initialCommentVote
        )

        let edited = try await client.callAsyncJavaScript(
            LobstersWebActions.submitComment,
            arguments: [
                "mode": "edit",
                "targetID": parentComment.short_id,
                "storyID": storyID,
                "text": marker + " edited"
            ]
        )
        XCTAssertEqual(edited as? String, parentComment.short_id)
        parsedStory = try await waitForStory(
            in: client,
            pageURL: storyURL
        ) { story in
            story.comments.contains {
                $0.short_id == parentComment.short_id
                    && $0.comment.contains(marker + " edited")
            }
        }
        XCTAssertTrue(parsedStory.comments.contains(where: {
            $0.short_id == parentComment.short_id && $0.comment.contains(marker + " edited")
        }))

        let replyResult = try await client.callAsyncJavaScript(
            LobstersWebActions.submitComment,
            arguments: [
                "mode": "reply",
                "targetID": parentComment.short_id,
                "storyID": storyID,
                "text": marker + " reply"
            ]
        )
        let replyCommentID = try XCTUnwrap(replyResult as? String)
        parsedStory = try await waitForStory(
            in: client,
            pageURL: storyURL
        ) { story in
            story.comments.contains { $0.short_id == replyCommentID }
        }
        let reply = try XCTUnwrap(parsedStory.comments.first(where: {
            $0.short_id == replyCommentID
        }))
        XCTAssertTrue(reply.comment.contains(marker + " reply"))
        XCTAssertEqual(reply.parent_comment, parentComment.short_id)

        var rejectedInvalidComment = false
        do {
            _ = try await client.callAsyncJavaScript(
                LobstersWebActions.submitComment,
                arguments: [
                    "mode": "reply",
                    "targetID": parentComment.short_id,
                    "storyID": storyID,
                    "text": "+1"
                ]
            )
        } catch {
            rejectedInvalidComment = true
        }
        XCTAssertTrue(rejectedInvalidComment)
        parsedStory = try StoryHTMLParser.parse(
            try await pageHTML(from: client),
            pageURL: storyURL
        )
        XCTAssertFalse(parsedStory.comments.contains(where: {
            (try? SwiftSoup.parseBodyFragment($0.comment).text()) == "+1"
        }))

        for commentID in [reply.short_id, parentComment.short_id] {
            let deleted = try await client.callAsyncJavaScript(
                LobstersWebActions.deleteComment,
                arguments: ["shortID": commentID]
            )
            XCTAssertEqual(deleted as? Bool, true)
        }
    }

    @MainActor
    private func deleteFixtureStory(
        _ storyID: String,
        in client: LobstersWebViewClient,
        configuration: APIConfiguration
    ) async throws {
        let editURL = URL(
            string: "/stories/\(storyID)/edit",
            relativeTo: configuration.baseURL
        )!.absoluteURL
        _ = try await client.load(editURL)
        let submitted = try await client.callAsyncJavaScriptWaitingForNavigation(
            """
            const form = document.getElementById('edit_story');
            const button = [...(form?.querySelectorAll('input[type="submit"]') || [])]
              .find(input => input.value === 'Delete');
            if (!form || !button) return false;
            button.removeAttribute('data-confirm');
            setTimeout(() => form.requestSubmit(button), 0);
            return true;
            """
        )
        XCTAssertEqual(submitted as? Bool, true)
    }

    @MainActor
    private func logOut(
        _ client: LobstersWebViewClient,
        configuration: APIConfiguration
    ) async throws {
        _ = try await client.load(configuration.settingsURL())
        let loggedOut = try await client.callAsyncJavaScriptWaitingForNavigation(
            LobstersWebActions.logout
        )
        XCTAssertEqual(loggedOut as? Bool, true)
        let signedOutUsername = try await client.evaluateJavaScript(
            "document.body?.dataset?.username || ''"
        ) as? String
        XCTAssertEqual(signedOutUsername, "")
    }

    @MainActor
    private func pageHTML(from client: LobstersWebViewClient) async throws -> String {
        let value = try await client.evaluateJavaScript("document.documentElement.outerHTML")
        return try XCTUnwrap(value as? String)
    }

    @MainActor
    private func waitForStory(
        in client: LobstersWebViewClient,
        pageURL: URL,
        until expectedState: (Story) -> Bool
    ) async throws -> Story {
        var latestStory: Story?
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(10))

        repeat {
            let html = try await pageHTML(from: client)
            let story = try StoryHTMLParser.parse(
                html,
                pageURL: pageURL
            )
            latestStory = story
            if expectedState(story) {
                return story
            }
            try await Task.sleep(for: .milliseconds(50))
        } while clock.now < deadline

        XCTFail("The Lobsters webpage did not reflect the expected comment state.")
        return try XCTUnwrap(latestStory)
    }

    @MainActor
    private func voteState(
        in client: LobstersWebViewClient,
        selector: String
    ) async throws -> Bool {
        let value = try await client.callAsyncJavaScript(
            "return document.querySelector(selector)?.classList.contains('upvoted') ?? null;",
            arguments: ["selector": selector]
        )
        return try XCTUnwrap(value as? Bool)
    }

    @MainActor
    private func assertVoteRoundTrip(
        client: LobstersWebViewClient,
        script: String,
        id: String,
        initialState: Bool
    ) async throws {
        for desiredState in [!initialState, initialState] {
            let result = try await client.callAsyncJavaScript(
                script,
                arguments: ["shortID": id, "desiredState": desiredState]
            ) as? [String: Any]
            XCTAssertEqual(result?["upvoted"] as? Bool, desiredState)
        }
    }

    @MainActor
    private func assertStoryVoteRoundTripWithURLInput(
        client: LobstersWebViewClient,
        storyID: String,
        initialState: Bool
    ) async throws {
        for desiredState in [!initialState, initialState] {
            let installed = try await client.callAsyncJavaScript(
                """
                document.addEventListener('click', event => {
                  const voter = event.target.closest('a.upvoter');
                  const story = voter?.closest('li.story');
                  if (story?.dataset.shortid !== shortID) return;

                  event.preventDefault();
                  event.stopImmediatePropagation();
                  story.classList.toggle('upvoted', desiredState);

                  const headers = new Headers();
                  headers.append(
                    'X-CSRF-Token',
                    document.querySelector('meta[name="csrf-token"]')?.content || ''
                  );
                  headers.append('X-Requested-With', 'XMLHttpRequest');
                  const action = desiredState ? 'upvote' : 'unvote';
                  fetch(
                    new URL('/stories/' + shortID + '/' + action, document.baseURI),
                    { method: 'post', headers: headers, body: new FormData() }
                  );
                }, { capture: true, once: true });
                return true;
                """,
                arguments: [
                    "shortID": storyID,
                    "desiredState": desiredState
                ]
            )
            XCTAssertEqual(installed as? Bool, true)

            let result = try await client.callAsyncJavaScript(
                LobstersWebActions.storyVote,
                arguments: [
                    "shortID": storyID,
                    "desiredState": desiredState
                ]
            ) as? [String: Any]
            XCTAssertEqual(result?["upvoted"] as? Bool, desiredState)
        }
    }

    @MainActor
    private func assertStoryVoteRoundTripAfterIgnoredFirstClick(
        client: LobstersWebViewClient,
        storyID: String,
        initialState: Bool
    ) async throws {
        for desiredState in [!initialState, initialState] {
            let installed = try await client.callAsyncJavaScript(
                """
                document.addEventListener('click', event => {
                  const voter = event.target.closest('a.upvoter');
                  const story = voter?.closest('li.story');
                  if (story?.dataset.shortid !== shortID) return;
                  event.preventDefault();
                  event.stopImmediatePropagation();
                }, { capture: true, once: true });
                return true;
                """,
                arguments: ["shortID": storyID]
            )
            XCTAssertEqual(installed as? Bool, true)

            let result = try await client.callAsyncJavaScript(
                LobstersWebActions.storyVote,
                arguments: [
                    "shortID": storyID,
                    "desiredState": desiredState
                ]
            ) as? [String: Any]
            XCTAssertEqual(result?["upvoted"] as? Bool, desiredState)

            _ = try await client.reload()
            let persistedState = try await voteState(
                in: client,
                selector: "#story_\(storyID)"
            )
            XCTAssertEqual(persistedState, desiredState)
        }
    }

    func testPerformanceExample() throws {
        // This is an example of a performance test case.
        self.measure {
            // Put the code you want to measure the time of here.
        }
    }

}

// Historical input plus deliberate changes exercise the parser's contract,
// independently of whatever markup the latest local server happens to render.
extension clawTests {
    private func historicalStoryHTML() throws -> String {
        let url = try XCTUnwrap(Bundle(for: clawTests.self).url(
            forResource: "story-before-heading", withExtension: "html", subdirectory: "Fixtures"
        ))
        return try String(contentsOf: url, encoding: .utf8)
    }

    func testHistoricalMarkupAndHarmlessLayoutMutationsPreserveContent() throws {
        let original = try historicalStoryHTML()
        let variants = [
            original,
            original.replacingOccurrences(of: "<span class=\"link\">", with: "<h2 class=\"link\">")
                .replacingOccurrences(of: "</a></span>", with: "</a></h2>"),
            original.replacingOccurrences(of: "<span class=\"link\">", with: "<section><span class=\"link\">")
                .replacingOccurrences(of: "</a></span>", with: "</a></span></section>"),
            original.replacingOccurrences(of: "<div", with: "<section")
                .replacingOccurrences(of: "</div>", with: "</section>")
        ]
        let pageURL = URL(string: "http://localhost:3000/s/abc123/an_article")!
        for html in variants {
            let feed = try StoryListHTMLParser.parse(html, pageURL: pageURL)
            XCTAssertEqual(feed.skippedStoryCount, 0)
            XCTAssertEqual(feed.stories.map(\.short_id), ["abc123"])
            let story = try StoryHTMLParser.parse(html, pageURL: pageURL)
            XCTAssertEqual(story.title, "An article")
            XCTAssertEqual(story.url, "https://example.com/article")
            XCTAssertEqual(story.submitter_user, "alice")
            XCTAssertEqual(story.tags, ["swift", "ios"])
            XCTAssertEqual(story.score, 42)
            XCTAssertEqual(story.comments_unavailable, false)
            XCTAssertEqual(story.comments.map(\.short_id), ["parent1", "child1", "deleted1"])
            XCTAssertEqual(story.comments.first { $0.short_id == "child1" }?.parent_comment, "parent1")
            XCTAssertNil(story.comments.first { $0.short_id == "deleted1" }?.parent_comment)
            XCTAssertTrue(story.comments.first?.comment.contains("Parent") == true)
            XCTAssertTrue(story.comments.last?.is_deleted == true)
        }
    }

    func testMissingOptionalMetadataDoesNotInventValues() throws {
        let html = """
        <ol class="stories"><li class="story" data-shortid="minimal">
          <h2 class="link"><a class="u-url" href="/s/minimal/title">Minimal story</a></h2>
        </li></ol><ol class="comments"></ol>
        """
        let url = URL(string: "http://localhost:3000/")!
        let feed = try StoryListHTMLParser.parse(html, pageURL: url)
        let row = try XCTUnwrap(feed.stories.first)
        XCTAssertEqual(feed.skippedStoryCount, 0)
        XCTAssertEqual(row.title, "Minimal story")
        XCTAssertEqual(row.created_at, "")
        XCTAssertEqual(row.time_ago, "")
        XCTAssertEqual(row.displayedScore, "—")
        XCTAssertEqual(row.score_is_unavailable, true)
        XCTAssertEqual(row.comment_count_is_unavailable, true)
        XCTAssertEqual(row.submitter_user, "")
        let detail = try StoryHTMLParser.parse(html, pageURL: url)
        XCTAssertEqual(detail.comments_unavailable, false)
        XCTAssertEqual(detail.comment_count, 0)
        XCTAssertEqual(detail.comment_count_is_unavailable, false)
    }

    func testUnknownFeedMarkupAndLoginErrorPagesAreNotEmptyFeeds() throws {
        for html in [
            "<html><form action='/login'><input name='password'></form></html>",
            "<html><h1>Service unavailable</h1></html>",
            "<ol class='stories'><article>Changed story markup</article></ol>",
            "<ol class='stories'><li class='renamed' data-shortid='abc123'></li></ol>"
        ] {
            XCTAssertThrowsError(try StoryListHTMLParser.parse(html, pageURL: URL(string: "http://localhost:3000/")!))
            XCTAssertThrowsError(try StoryHTMLParser.parse(html, pageURL: URL(string: "http://localhost:3000/s/abc123")!))
        }
    }

    func testBrokenCommentsKeepStoryReadableWithoutPublishingAnIncorrectTree() throws {
        let html = try historicalStoryHTML()
        let variants = [
            html.replacingOccurrences(of: "class=\"comments\"", with: "class=\"changed-comments\""),
            html.replacingOccurrences(of: "class=\"comment_text\"", with: "class=\"changed-body\""),
            html.replacingOccurrences(of: "comments_subtree", with: "changed-subtree"),
            html.replacingOccurrences(of: "comments_subtree", with: "changed-subtree")
                .replacingOccurrences(of: "<body>", with: "<body><div class='comments_subtree'>")
                .replacingOccurrences(of: "</body>", with: "</div></body>"),
            html.replacingOccurrences(of: "data-shortid=\"parent1\"", with: "data-other-id=\"parent1\""),
            html.replacingOccurrences(of: "data-shortid=\"child1\"", with: "data-shortid=\"parent1\""),
            html.replacingOccurrences(of: "class=\"comment upvoted\"", with: "class=\"changed-comment\"")
        ]
        for variant in variants {
            let story = try StoryHTMLParser.parse(variant, pageURL: URL(string: "http://localhost:3000/s/abc123")!)
            XCTAssertEqual(story.title, "An article")
            XCTAssertTrue(story.description.contains("Story body"))
            XCTAssertEqual(story.comments_unavailable, true)
            XCTAssertEqual(story.comment_count_is_unavailable, true)
            XCTAssertTrue(story.comments.isEmpty)
        }
    }

    func testDuplicateAndUnrecognizedFeedRowsAreReported() throws {
        let html = """
        <ol class="stories">
          <li class="story" data-shortid="good"><h2 class="link"><a class="u-url" href="/s/good/title">Good</a></h2></li>
          <li class="story" data-shortid="good"><h2 class="link"><a class="u-url" href="/s/good/title">Duplicate</a></h2></li>
          <li class="changed-story">Unrecognized</li>
          <div class="last_read_newest">Last Read</div>
        </ol>
        """
        let result = try StoryListHTMLParser.parse(html, pageURL: URL(string: "http://localhost:3000/")!)
        XCTAssertEqual(result.stories.map(\.title), ["Good"])
        XCTAssertEqual(result.skippedStoryCount, 2)
        let wrapped = html.replacingOccurrences(of: "<ol class=\"stories\">", with: "<ol class=\"stories\"><section>")
            .replacingOccurrences(of: "</ol>", with: "</section></ol>")
        let wrappedResult = try StoryListHTMLParser.parse(wrapped, pageURL: URL(string: "http://localhost:3000/")!)
        XCTAssertEqual(wrappedResult.stories.map(\.title), ["Good"])
        XCTAssertEqual(wrappedResult.skippedStoryCount, 2)
    }
}

extension clawTests {
    @MainActor
    func testLocalParserCompatibilityContentAndMutations() async throws {
        let config = APIConfiguration.shared
        guard ["localhost", "127.0.0.1"].contains(config.baseURL.host ?? "") else {
            throw XCTSkip("Compatibility traffic is restricted to the disposable local server.")
        }
        let loader = LobstersPageLoader(storedCredentialPolicy: .never)
        let feedURL = config.newestWebpageURL()
        let page = try await loader.load(feedURL)
        let result = try StoryListHTMLParser.parse(page.html, pageURL: feedURL)
        XCTAssertEqual(result.skippedStoryCount, 0, "Current upstream markup must parse completely")
        let row = try XCTUnwrap(result.stories.first { $0.title == "Claw Parser Compatibility Fixture" },
            "Seed the local server with .ci/seed-parser-fixture.rb")
        XCTAssertEqual(row.submitter_user, "System")
        XCTAssertEqual(row.tags, ["test"])
        XCTAssertEqual(row.url, "")
        XCTAssertFalse(row.created_at.isEmpty)
        let detailURL = config.storyURL(shortId: row.short_id)
        let detail = try await loader.load(detailURL)
        let story = try StoryHTMLParser.parse(detail.html, pageURL: detail.response.url ?? detailURL)
        XCTAssertEqual(story.title, row.title)
        XCTAssertEqual(story.short_id, row.short_id)
        XCTAssertEqual(story.comments_unavailable, false)
        XCTAssertTrue(story.description.contains("<strong>stable story body</strong>"))
        XCTAssertEqual(story.comments.count, 3)
        let parent = try XCTUnwrap(story.comments.first { $0.comment.contains("Parser parent") })
        let child = try XCTUnwrap(story.comments.first { $0.comment.contains("Parser child") })
        let secondRoot = try XCTUnwrap(story.comments.first { $0.comment.contains("Parser second root") })
        XCTAssertEqual(parent.commenting_user, "System")
        XCTAssertNil(parent.parent_comment)
        XCTAssertNil(secondRoot.parent_comment)
        XCTAssertEqual(child.parent_comment, parent.short_id)
        XCTAssertTrue(parent.comment.contains("<strong>body</strong>"))

        // Cover the application's real short-link and canonical-link fetch
        // paths as well as direct parsing (#73). Both must return the same tree.
        for pageURL in [nil, URL(string: row.comments_url)] as [URL?] {
            let fetcher = StoryFetcher(row.short_id,
                webpageFetcher: WebpageFetcher(storedCredentialPolicy: .never))
            fetcher.pageURL = pageURL
            try await fetcher.load()
            let fetched = try XCTUnwrap(fetcher.story)
            XCTAssertFalse(fetcher.loadFailed)
            XCTAssertEqual(fetched.comments_unavailable, false)
            XCTAssertEqual(fetched.comments.map(\.short_id), story.comments.map(\.short_id))
            XCTAssertEqual(fetched.comments.map(\.parent_comment), story.comments.map(\.parent_comment))
            XCTAssertEqual(fetched.comments.map(\.comment), story.comments.map(\.comment))
        }

        // Mutate actual upstream HTML in memory; no production traffic and no
        // fixture-specific behavior added to the shipped application.
        let document = try SwiftSoup.parse(page.html)
        let malformed = try XCTUnwrap(document.select(".story").first())
        let removedID = try malformed.attr("data-shortid")
        try malformed.select(".link a.u-url").remove()
        let partial = try StoryListHTMLParser.parse(document.outerHtml(), pageURL: feedURL)
        XCTAssertEqual(partial.skippedStoryCount, 1)
        XCTAssertEqual(partial.stories.map(\.short_id), result.stories.filter { $0.short_id != removedID }.map(\.short_id))
        let changedComments = detail.html.replacingOccurrences(of: "comment_text", with: "changed_comment_body")
        let degraded = try StoryHTMLParser.parse(changedComments, pageURL: detailURL)
        XCTAssertEqual(degraded.title, row.title)
        XCTAssertEqual(degraded.comments_unavailable, true)
    }
}

extension clawTests {
    func testWideCommentThreadPreservesAllParents() throws {
        let header = "<ol class='stories'><li class='story' data-shortid='wide'><h2 class='link'><a class='u-url' href='/s/wide'>Wide thread</a></h2></li></ol>"
        func comment(_ id: String) -> String {
            "<div class='comment' data-shortid='\(id)'><div class='comment_text'><p>Body \(id)</p></div></div>"
        }
        let replies = (1...1000).map {
            "<li class='comments_subtree'><section>\(comment("reply\($0)"))</section></li>"
        }.joined()
        let html = header + """
        <ol class='comments'>
          <li class='comments_subtree'>
            \(comment("parent"))<ol class='comments'>\(replies)</ol>
          </li>
          <li class='comments_subtree'>\(comment("independent"))</li>
        </ol>
        """
        let story = try StoryHTMLParser.parse(html, pageURL: URL(string: "http://127.0.0.1:3005/s/wide")!)
        XCTAssertEqual(story.comments_unavailable, false)
        XCTAssertEqual(story.comments.count, 1002)
        XCTAssertNil(story.comments.first?.parent_comment)
        XCTAssertNil(story.comments.last?.parent_comment)
        XCTAssertEqual(story.comments.dropFirst().dropLast().map(\.short_id), (1...1000).map { "reply\($0)" })
        XCTAssertTrue(story.comments.dropFirst().dropLast().allSatisfy { $0.parent_comment == "parent" })
        XCTAssertTrue(story.comments[500].comment.contains("Body reply500"))
    }

    func testCommentValidationIgnoresKnownControlsButRejectsUnknownText() throws {
        let original = try historicalStoryHTML()
        let withControls = original.replacingOccurrences(of: "<ol class=\"comments\">", with: """
        <ol class="comments">
          <div class="comment_form_container"><div class="comment">Unsaved preview without an ID</div></div>
          <div class="thread_summary"><span>Known thread control</span></div>
        """)
        let url = URL(string: "http://127.0.0.1:3005/s/abc123")!
        let story = try StoryHTMLParser.parse(withControls, pageURL: url)
        XCTAssertEqual(story.comments_unavailable, false)
        XCTAssertEqual(story.comments.map(\.short_id), ["parent1", "child1", "deleted1"])
        let changed = withControls.replacingOccurrences(of: "<ol class=\"comments\">", with:
            "<ol class='comments'><section><div>Unrecognized comment content</div></section>")
        let degraded = try StoryHTMLParser.parse(changed, pageURL: url)
        XCTAssertEqual(degraded.comments_unavailable, true)
        XCTAssertTrue(degraded.comments.isEmpty)
        XCTAssertEqual(degraded.title, story.title)
    }
}

extension clawTests {
    func testCurrentLobstersCommentsWithoutLegacyAnchors() throws {
        let fixtureURL = try XCTUnwrap(Bundle(for: clawTests.self).url(
            forResource: "story-lobsters-2026-11-06", withExtension: "html", subdirectory: "Fixtures"
        ))
        let html = try String(contentsOf: fixtureURL, encoding: .utf8)
        let document = try SwiftSoup.parse(html)
        XCTAssertTrue(try document.select(".comment .byline a[name]").isEmpty())
        let baseURL = URL(string: "http://127.0.0.1:3005/s/shcve8/claw_parser_compatibility_fixture")!
        let story = try StoryHTMLParser.parse(html, pageURL: baseURL)
        XCTAssertEqual(story.short_id, "shcve8")
        XCTAssertEqual(story.title, "Claw Parser Compatibility Fixture")
        XCTAssertEqual(story.comments_unavailable, false)
        XCTAssertEqual(story.comment_count, 3)
        XCTAssertEqual(story.comments.map(\.short_id), ["wlbqqq", "2w4r5j", "f9ljpy"])
        XCTAssertEqual(story.comments.map(\.parent_comment), [nil, "wlbqqq", nil])
        XCTAssertEqual(story.comments.map(\.comment), [
            "<p>Parser parent <strong>body</strong>.</p>",
            "<p>Parser child body.</p>",
            "<p>Parser second root body.</p>"
        ])
        for comment in story.comments {
            XCTAssertEqual(comment.commenting_user, "System")
            XCTAssertFalse(comment.created_at.isEmpty)
            XCTAssertEqual(URL(string: comment.url)?.path, "/c/\(comment.short_id)")
            XCTAssertEqual(comment.can_vote, false)
            XCTAssertEqual(comment.can_reply, false)
        }
    }
}

@MainActor
final class HTMLDocumentTests: XCTestCase {
    private let page = URL(string: "http://localhost:3049/s/example/story")!

    private func render(_ html: String) -> NSAttributedString {
        HTMLDocument.parse(html).attributedText(pageURL: page, fontSize: 17)
    }

    func testRemovalNoticesAreSecondaryItalicWithoutChangingTheVisibleBody() throws {
        for notice in [
            "[Comment removed by moderator pushcx: http://localhost:3049/about]",
            "[Comment removed by author]",
            "[Comment from banned user removed]"
        ] {
            let result = render("""
            <p><span class="na">\(notice)</span></p>
            <p>Original comment <strong>visible to moderator</strong>.</p>
            """)
            XCTAssertEqual(result.string, notice + "\nOriginal comment visible to moderator.")
            let noticeRange = (result.string as NSString).range(of: notice)
            result.enumerateAttributes(in: noticeRange) { attributes, _, _ in
                let font = attributes[.font] as? UIFont
                XCTAssertTrue(font?.fontDescriptor.symbolicTraits.contains(.traitItalic) == true)
                XCTAssertEqual(attributes[.foregroundColor] as? UIColor, .secondaryLabel)
            }
            let bodyIndex = (result.string as NSString).range(of: "Original comment").location
            let bodyFont = try XCTUnwrap(result.attribute(.font, at: bodyIndex, effectiveRange: nil) as? UIFont)
            XCTAssertFalse(bodyFont.fontDescriptor.symbolicTraits.contains(.traitItalic))
            XCTAssertEqual(result.attribute(.foregroundColor, at: bodyIndex, effectiveRange: nil) as? UIColor, .label)
            let boldIndex = (result.string as NSString).range(of: "visible to moderator").location
            let boldFont = try XCTUnwrap(result.attribute(.font, at: boldIndex, effectiveRange: nil) as? UIFont)
            XCTAssertTrue(boldFont.fontDescriptor.symbolicTraits.contains(.traitBold))
            XCTAssertFalse(boldFont.fontDescriptor.symbolicTraits.contains(.traitItalic))
        }
    }

    func testOrdinarySpansAndQuotedRemovalTextKeepTheirNormalStyle() {
        let result = render("<p><span>[Comment removed by author]</span> <span class='banana'>ordinary</span></p>")
        XCTAssertEqual(result.string, "[Comment removed by author] ordinary")
        result.enumerateAttributes(in: NSRange(location: 0, length: result.length)) { attributes, _, _ in
            let font = attributes[.font] as? UIFont
            XCTAssertFalse(font?.fontDescriptor.symbolicTraits.contains(.traitItalic) == true)
            XCTAssertEqual(attributes[.foregroundColor] as? UIColor, .label)
        }
    }

    func testCommentBodyOnlyInterceptsActualLinkGlyphs() {
        let view = HTMLText.makeTextView()
        view.frame = CGRect(x: 0, y: 0, width: 300, height: 180)
        view.attributedText = render("<p>Read <a href='/~test'><strong>this</strong></a></p><pre><code>example</code></pre>")
        view.layoutIfNeeded()
        func hits(_ index: Int) -> Bool {
            let glyph = view.layoutManager.glyphIndexForCharacter(at: index)
            let rect = view.layoutManager.boundingRect(forGlyphRange: NSRange(location: glyph, length: 1),
                                                       in: view.textContainer)
            return view.point(inside: CGPoint(x: rect.midX, y: rect.midY), with: nil)
        }
        XCTAssertTrue(hits(0))
        view.allowsTextSelection = false
        XCTAssertFalse(hits(0))
        XCTAssertTrue(hits(5))
        XCTAssertFalse(hits(10))
        XCTAssertFalse(view.point(inside: CGPoint(x: 290, y: 10), with: nil))
    }

    func testSelectionCrossesCodeProseAndCode() throws {
        let view = HTMLText.makeTextView()
        let html = """
        <pre><code>if ready {
            start()
        }
        </code></pre>
        <p>Select 👨‍👩‍👧‍👦 this <strong>middle</strong> paragraph too.</p>
        <pre><code>print(&quot;second  block&quot;)
        </code></pre>
        """
        view.attributedText = render(html)
        XCTAssertTrue(view.isSelectable)
        XCTAssertFalse(view.isEditable)
        XCTAssertFalse(view.isScrollEnabled)
        let text = view.attributedText.string as NSString
        let first = text.range(of: "ready")
        let last = text.range(of: "second  block")
        XCTAssertNotEqual(first.location, NSNotFound)
        XCTAssertNotEqual(last.location, NSNotFound)
        view.selectedRange = NSRange(location: first.location, length: NSMaxRange(last) - first.location)
        let selection = try XCTUnwrap(view.selectedTextRange)
        XCTAssertEqual(view.text(in: selection), """
        ready {
            start()
        }
        Select 👨‍👩‍👧‍👦 this middle paragraph too.
        print("second  block
        """)
    }

    func testInlineCodeIsMonospacedWithoutBackground() throws {
        let result = render("<p>Use <code>start()</code> here.</p>")
        let font = try XCTUnwrap(result.attribute(.font, at: 4, effectiveRange: nil) as? UIFont)
        XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains(.traitMonoSpace))
        XCTAssertNil(result.attribute(.backgroundColor, at: 4, effectiveRange: nil))
    }

    func testPreviewCodeAndNestedFormatting() throws {
        let result = render("""
        <p>Here’s an edge case:</p>
        <pre><code>**Bold and *Italic***
        </code></pre>
        <p>which renders as <strong>Bold and <em>Italic</em></strong>.</p>
        """)
        XCTAssertEqual(result.string, "Here’s an edge case:\n**Bold and *Italic***\nwhich renders as Bold and Italic.")
        let font = try XCTUnwrap(result.attribute(.font, at: result.length - 2, effectiveRange: nil) as? UIFont)
        XCTAssertTrue(font.fontDescriptor.symbolicTraits.contains([.traitBold, .traitItalic]))
    }

    func testPreservesWhitespaceAndLiteralCodeWithoutInterpretingMarkdown() {
        let result = render("""
        <p><strong><em>A</em> <s>B</s></strong>&nbsp;C<br> next<br><br>line</p>
        <pre><code>\t&lt;ret&gt;  &amp; **literal**

          indented
        </code></pre><p>End</p>
        """)
        XCTAssertEqual(result.string, "A B\u{a0}C\nnext\n\nline\n\t<ret>  & **literal**\n\n  indented\nEnd")
        XCTAssertNotNil(result.attribute(.strikethroughStyle, at: 2, effectiveRange: nil))
    }

    func testFormattedAndRepeatedLinksKeepDestinations() {
        let html = """
        <p><strong><a href="../next">A &amp; B</a> <a href="../next">A &amp; B</a></strong>
        <a href="#reply"><code>foo[1]</code></a></p>
        """
        let result = render(html)
        XCTAssertEqual(result.string, "A & B A & B foo[1]")
        XCTAssertEqual(HTMLDocument.parse(html).links.count, 2)
        for offset in [0, 6] {
            XCTAssertEqual(result.attribute(.link, at: offset, effectiveRange: nil) as? URL,
                           URL(string: "http://localhost:3049/s/next"))
        }
        XCTAssertNil(result.attribute(.link, at: 5, effectiveRange: nil))
        XCTAssertEqual(result.attribute(.link, at: result.length - 1, effectiveRange: nil) as? URL,
                       URL(string: page.absoluteString + "#reply"))
    }

    func testNestedListsAndQuotedParagraphs() {
        let result = render("""
        <blockquote><ol start="3"><li><p>Third</p><ul><li>Inside</li></ul></li>
        <li>Fourth</li><li value="9">Last</li></ol></blockquote><p>After</p>
        """)
        XCTAssertEqual(result.string, "3.\tThird\n•\tInside\n4.\tFourth\n9.\tLast\nAfter")
    }

    func testNestedListFirstPreservesParentAndSiblingMarkers() {
        let result = render("""
        <ol start="123"><li><ul><li>Nested</li></ul><p>Parent</p></li>
        <li></li><li>Next</li></ol>
        """)
        XCTAssertEqual(result.string, "123.\n•\tNested\nParent\n124.\n125.\tNext")
    }

    private func paragraph(_ label: String, in result: NSAttributedString) throws -> NSParagraphStyle {
        let index = try XCTUnwrap(result.string.range(of: label)?.lowerBound)
        return try XCTUnwrap(result.attribute(.paragraphStyle, at: index.utf16Offset(in: result.string),
                                              effectiveRange: nil) as? NSParagraphStyle)
    }

    func testWideListMarkerAlignsParagraphsAndNestedItems() throws {
        let result = render("""
        <ol start="123"><li><p>First</p><p>Second</p>
        <ul><li>Child</li></ul><p>Last</p></li></ol>
        """)
        let column = try paragraph("First", in: result).headIndent
        XCTAssertGreaterThan(column, 17 * 1.3)
        for label in ["Second", "Child", "Last"] {
            XCTAssertEqual(try paragraph(label, in: result).firstLineHeadIndent, column, accuracy: 0.01)
        }
    }

    func testListBreaksAndCodeLinesAlignWithItemText() throws {
        let result = render("""
        <ol start="123"><li>First<br>Second<br>Third</li>
        <li><pre><code>one
        two
        </code></pre></li></ol><p>After</p>
        """)
        for (marker, lines) in [("123.", ["Second", "Third"]), ("124.", ["two"])] {
            let first = try paragraph(marker, in: result)
            XCTAssertLessThan(first.firstLineHeadIndent, first.headIndent)
            XCTAssertEqual(first.paragraphSpacing, 0)
            for line in lines {
                let style = try paragraph(line, in: result)
                XCTAssertEqual(style.firstLineHeadIndent, first.headIndent)
                XCTAssertEqual(style.headIndent, first.headIndent)
            }
        }
        XCTAssertEqual(try paragraph("Third", in: result).paragraphSpacing, 4)
        XCTAssertEqual(try paragraph("After", in: result).firstLineHeadIndent, 0)
    }

    func testImageFallbackAndUnknownMarkup() {
        let result = render("""
        <p><span>Before</span> <img src="/plot.png" alt="chart"></p><hr>
        <p><a href="javascript:void(0)">After</a></p>
        """)
        XCTAssertEqual(result.string, "Before chart\n────────\nAfter")
        XCTAssertEqual(result.attribute(.link, at: 7, effectiveRange: nil) as? URL,
                       URL(string: "http://localhost:3049/plot.png"))
        XCTAssertNil(result.attribute(.link, at: result.length - 1, effectiveRange: nil))
        XCTAssertEqual(render("").length, 0)
    }
}
