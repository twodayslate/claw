//
//  clawUITests.swift
//  clawUITests
//
//  Created by Zachary Gorak on 9/11/20.
//

import XCTest

class clawUITests: XCTestCase {

    private let storyVotePrefix = "story-vote-"
    private let voteFixtureTitle = "Claw UI Vote Fixture"
    private let profileFixtureTitle = "Claw UI Profile Story Fixture"

    override func setUpWithError() throws {
        // Put setup code here. This method is called before the invocation of each test method in the class.

        // In UI tests it is usually best to stop immediately when a failure occurs.
        continueAfterFailure = false
        XCUIDevice.shared.orientation = .portrait

        // In UI tests it’s important to set the initial state - such as interface orientation - required for your tests before they run. The setUp method is a good place to do this.
    }

    override func tearDownWithError() throws {
        XCUIDevice.shared.orientation = .portrait
        // Put teardown code here. This method is called after the invocation of each test method in the class.
    }

    private func configuredApplication() -> XCUIApplication {
        let app = XCUIApplication()
        app.launchArguments.append("--claw-ui-testing")
        if let baseURL = ProcessInfo.processInfo.environment[
            "CLAW_UI_TEST_BASE_URL"
        ] {
            app.launchEnvironment["CLAW_UI_TEST_BASE_URL"] = baseURL
        }
        return app
    }

    func testGestureSettingsAvailability() throws {
        let app = configuredApplication()
        app.launchArguments += ["-tabBarMinimizePreference", "never"]
        app.launch()
        selectTab("Settings", in: app)
        let gestures = app.buttons["gesture-settings"]
        if #available(iOS 27.0, *) {
            XCTAssertTrue(gestures.waitForExistence(timeout: 10))
        } else {
            XCTAssertFalse(gestures.exists)
        }
    }

    func testGestureSettingsPersistAndReset() throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("Gestures require iOS 27") }
        let app = configuredApplication()
        app.launchArguments += ["-tabBarMinimizePreference", "never"]
        app.launch()
        selectTab("Settings", in: app)
        let gestures = app.buttons["gesture-settings"]
        XCTAssertTrue(gestures.waitForExistence(timeout: 10))
        gestures.tap()
        let short = app.buttons["stories-right-short"]
        XCTAssertTrue(short.waitForExistence(timeout: 5))
        short.tap()
        app.buttons["Share Story URL"].tap()
        app.terminate()
        app.launch()
        selectTab("Settings", in: app)
        app.buttons["gesture-settings"].tap()
        XCTAssertTrue(app.buttons["stories-right-short"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["stories-right-short"].staticTexts["Share Story URL"].exists)
        let reset = app.buttons["Reset Gestures to Defaults"]
        for _ in 0..<4 where !reset.isHittable { app.swipeUp() }
        reset.tap()
        for _ in 0..<4 where !app.buttons["stories-right-short"].isHittable { app.swipeDown() }
        XCTAssertTrue(app.buttons["stories-right-short"].staticTexts["Vote / Unvote"].exists)
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = "Gesture settings"
        capture.lifetime = .keepAlways
        add(capture)
    }

    func testGestureSettingsScopeAndLivePreview() throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("Gestures require iOS 27") }
        let app = configuredApplication()
        app.launchArguments += ["-tabBarMinimizePreference", "never"]
        app.launch()
        selectTab("Settings", in: app)
        app.buttons["gesture-settings"].tap()
        let reset = app.buttons["Reset Gestures to Defaults"]
        for _ in 0..<4 where !reset.isHittable { app.swipeUp() }
        reset.tap()
        let scope = app.segmentedControls["gesture-scope"]
        for _ in 0..<4 where !scope.isHittable { app.swipeDown() }
        XCTAssertTrue(scope.buttons["Stories"].isSelected)
        XCTAssertFalse(app.buttons["comments-right-short"].exists)

        // A preference change must update the currently visible sample.
        app.buttons["stories-right-short"].tap()
        app.buttons["Save / Unsave"].tap()
        let story = app.descendants(matching: .any)["gesture-preview-story"].firstMatch
        swipeGesturePreview(story, from: 0.12, to: 0.62, in: app)
        XCTAssertTrue(app.buttons["swipe-save"].waitForExistence(timeout: 5))
        app.buttons["swipe-save"].tap()
        XCTAssertEqual(story.label, "A story worth sharing")

        app.buttons["stories-right-long"].tap()
        app.buttons["Hide / Unhide"].tap()
        let storyFrame = story.frame
        swipeGesturePreview(story, from: 0.12, to: 0.95, in: app)
        XCTAssertEqual(story.frame, storyFrame)
        captureGesture("Stories gesture settings and live preview", in: app)

        scope.buttons["Comments"].tap()
        XCTAssertTrue(app.buttons["comments-right-short"].exists)
        XCTAssertFalse(app.buttons["stories-right-short"].exists)
        app.buttons["comments-right-short"].tap()
        app.buttons["Expand / Collapse"].tap()
        let comment = app.staticTexts["gesture-preview-comment"]
        let body = app.staticTexts["gesture-preview-comment-body"]
        let bodyFrame = body.frame
        swipeGesturePreview(comment, from: 0.12, to: 0.62, in: app)
        app.buttons["swipe-collapse"].tap()
        XCTAssertTrue(body.exists, "Preview actions must not collapse the comment")
        XCTAssertEqual(body.frame, bodyFrame, "Preview actions must keep the row stable")
        swipeGesturePreview(comment, from: 0.12, to: 0.62, in: app)
        XCTAssertEqual(app.buttons["swipe-collapse"].label, "Collapse")
        app.buttons["swipe-collapse"].tap()
        XCTAssertTrue(body.exists)

        app.buttons["comments-right-long"].tap()
        app.buttons["Share Comment"].tap()
        swipeGesturePreview(comment, from: 0.12, to: 0.95, in: app)
        XCTAssertTrue(app.navigationBars["Gestures"].exists)
        XCTAssertFalse(app.buttons["Copy"].exists, "Preview actions must not open sharing")
        XCTAssertEqual(body.frame, bodyFrame)

        swipeGesturePreview(comment, from: 0.88, to: 0.38, in: app)
        app.buttons["swipe-reply"].tap()
        XCTAssertTrue(app.navigationBars["Gestures"].exists)
        XCTAssertFalse(app.sheets.firstMatch.exists, "Preview actions must not start a reply")
        XCTAssertEqual(body.frame, bodyFrame)
        captureGesture("Comments gesture settings and live preview", in: app)

        scope.buttons["Stories"].tap()
        XCTAssertTrue(app.buttons["stories-right-short"].staticTexts["Save / Unsave"].exists)
        XCTAssertTrue(app.buttons["stories-right-long"].staticTexts["Hide / Unhide"].exists)
        reset.tap()
    }

    func testSettingsPreviewsReflectLayoutAndCommentColors() throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("Gesture preview requires iOS 27") }
        let app = configuredApplication()
        app.launchArguments += ["-tabBarMinimizePreference", "never"]
        app.launch()
        selectTab("Hottest", in: app)
        // The skeleton rows all use NewestStory.placeholder's short ID.
        let loadedStory = app.staticTexts.matching(NSPredicate(
            format: "identifier BEGINSWITH 'story-row-' AND identifier != 'story-row-bmqi6l'")).firstMatch
        XCTAssertTrue(loadedStory.waitForExistence(timeout: 15))
        var seenRows = Set<String>()
        let loadedRows = app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH 'story-row-'"))
            .allElementsBoundByIndex.map(\.identifier).filter { seenRows.insert($0).inserted }.prefix(2)
        XCTAssertEqual(loadedRows.count, 2, "The local feed must contain at least two stories")
        selectTab("Settings", in: app)
        let layout = app.segmentedControls["story-layout"]
        XCTAssertTrue(layout.waitForExistence(timeout: 10))
        layout.buttons["Default"].tap()
        for row in loadedRows {
            let identifier = row.replacingOccurrences(of: "story-row-", with: "layout-preview-")
            let preview = app.descendants(matching: .any)[identifier].firstMatch
            XCTAssertTrue(preview.exists, "Layout should use the loaded story \(row)")
            let viewport = app.scrollViews.containing(.any, identifier: identifier).firstMatch
            XCTAssertTrue(preview.frame.intersects(viewport.frame), "Multiple story rows should be visible")
        }
        captureGesture("Layout settings preview — default", in: app)

        app.buttons["gesture-settings"].tap()
        let story = app.descendants(matching: .any)["gesture-preview-story"].firstMatch
        XCTAssertTrue(story.waitForExistence(timeout: 5))
        let defaultHeight = story.frame.height
        app.navigationBars["Gestures"].buttons.firstMatch.tap()
        layout.buttons["Compact"].tap()
        captureGesture("Layout settings preview — compact", in: app)
        app.buttons["gesture-settings"].tap()
        XCTAssertLessThan(story.frame.height, defaultHeight,
            "The gesture sample should reflect the selected story layout")
        captureGesture("Gesture settings preview — compact story", in: app)
        app.navigationBars["Gestures"].buttons.firstMatch.tap()
        layout.buttons["Default"].tap()

        app.buttons["comment-color-settings"].tap()
        app.buttons["comment-color-3"].tap() // Blue
        let comment = app.descendants(matching: .any)["comment-color-preview"].firstMatch
        for _ in 0..<4 where !comment.isHittable { app.swipeDown() }
        captureGesture("Comment Colors preview — blue", in: app)
        XCTAssertTrue(comment.exists, app.debugDescription)
        XCTAssertEqual(comment.value as? String, "Blue")
        let commentFrame = comment.frame
        comment.tap()
        XCTAssertEqual(comment.frame, commentFrame, "Tapping a settings sample must keep it stable")
        XCTAssertEqual(comment.value as? String, "Blue")
        app.navigationBars["Comment Colors"].buttons.firstMatch.tap()
        app.buttons["gesture-settings"].tap()
        app.segmentedControls["gesture-scope"].buttons["Comments"].tap()
        XCTAssertTrue(app.staticTexts["gesture-preview-comment-body"].exists)
        captureGesture("Gesture settings preview — blue comment guides", in: app)

        app.navigationBars["Gestures"].buttons.firstMatch.tap()
        app.buttons["comment-color-settings"].tap()
        app.buttons["comment-color-0"].tap() // Restore Default.
    }

    private func swipeGesturePreview(_ preview: XCUIElement, from start: CGFloat, to end: CGFloat,
                                     in app: XCUIApplication) {
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let y = preview.frame.midY
        origin.withOffset(CGVector(dx: app.frame.width * start, dy: y)).press(forDuration: 0.1,
            thenDragTo: origin.withOffset(CGVector(dx: app.frame.width * end, dy: y)))
    }

    func testSignedOutAccountSwipesShowSignInAlert() throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("Gestures require iOS 27") }
        let app = configuredApplication()
        app.launchArguments += [
            "-tabBarMinimizePreference", "never",
            "-swipe.stories.right.short", "vote", "-swipe.stories.right.long", "vote",
            "-swipe.stories.left.short", "save", "-swipe.stories.left.long", "hide",
            "-swipe.comments.right.short", "vote", "-swipe.comments.right.long", "none",
            "-swipe.comments.left.short", "reply", "-swipe.comments.left.long", "reply"
        ]
        app.launch()
        selectTab("Settings", in: app)
        let signIn = app.buttons["Sign In to Lobsters"]
        let signOut = app.buttons["Sign Out"]
        for _ in 0..<6 where !signIn.exists && !signOut.exists { app.collectionViews.firstMatch.swipeUp() }
        if signOut.exists { signOut.tap() }
        XCTAssertTrue(signIn.waitForExistence(timeout: 60))

        func expectSignInAlert(_ capture: String? = nil) {
            let alert = app.alerts["Sign In Required"]
            XCTAssertTrue(alert.waitForExistence(timeout: 5))
            XCTAssertTrue(alert.staticTexts["Sign in to your Lobsters account in Settings to use this gesture."].exists)
            if let capture { captureGesture(capture, in: app) }
            alert.buttons["OK"].tap()
            XCTAssertTrue(alert.waitForNonExistence(timeout: 5))
            XCTAssertFalse(app.navigationBars["Reply to ~System"].exists)
        }
        let storyID = try localStoryID()
        selectTab("Newest", in: app)
        let row = app.staticTexts.matching(identifier: "story-row-\(storyID)")
            .matching(NSPredicate(format: "label == %@", voteFixtureTitle)).firstMatch
        let fixture = app.staticTexts.matching(NSPredicate(format:
            "identifier BEGINSWITH 'story-row-' AND label == %@", "Claw Parser Compatibility Fixture")).firstMatch
        scrollToStory(fixture, in: app)
        let commentStoryID = String(fixture.identifier.dropFirst("story-row-".count))
        scrollToStory(row, in: app)
        swipeGesturePreview(row, from: 0.1, to: 0.45, in: app)
        let vote = app.buttons["swipe-vote"]
        XCTAssertTrue(vote.waitForExistence(timeout: 5))
        XCTAssertTrue(vote.isEnabled)
        vote.tap()
        expectSignInAlert("After sign-in prompt — story list")
        for action in ["save", "hide"] {
            swipeGesturePreview(row, from: 0.95, to: 0.55, in: app)
            let button = app.buttons["swipe-\(action)"]
            XCTAssertTrue(button.waitForExistence(timeout: 5))
            button.tap()
            expectSignInAlert()
        }
        swipeGesturePreview(row, from: 0.95, to: 0.05, in: app)
        expectSignInAlert()
        XCTAssertTrue(row.exists, "A signed-out hide gesture must keep the story")
        try openLocalStory(storyID, in: app)
        let header = app.descendants(matching: .any)["story-title-\(storyID)"].firstMatch
        XCTAssertTrue(header.waitForExistence(timeout: 20))
        swipeGesturePreview(header, from: 0.1, to: 0.45, in: app)
        XCTAssertTrue(vote.waitForExistence(timeout: 5))
        vote.tap()
        expectSignInAlert("After sign-in prompt — story header")
        swipeGesturePreview(header, from: 0.1, to: 0.95, in: app)
        expectSignInAlert()
        app.staticTexts["No comments"].tap()
        app.buttons["Close"].tap()
        try openLocalStory(commentStoryID, in: app)
        let body = app.textViews.matching(NSPredicate(format: "value CONTAINS %@", "Parser parent")).firstMatch
        XCTAssertTrue(body.waitForExistence(timeout: 20))
        let comment = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'toggle-comment-'")).firstMatch
        swipeComment(comment, from: 0.1, to: 0.45, in: app)
        XCTAssertTrue(vote.waitForExistence(timeout: 5))
        vote.tap()
        expectSignInAlert("After sign-in prompt — comments")
        swipeComment(comment, from: 0.95, to: 0.55, in: app)
        let reply = app.buttons["swipe-reply"]
        XCTAssertTrue(reply.waitForExistence(timeout: 5))
        reply.tap()
        expectSignInAlert()
        swipeComment(comment, from: 0.95, to: 0.05, in: app)
        expectSignInAlert()
        XCTAssertTrue(body.exists, "Account gestures must keep the signed-out comment unchanged")
    }

    func testProfileStorySwipeVoteReconcilesDetailChanges() throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("Gestures require iOS 27") }
        let base = try localBaseURL()
        let storyID = try localStoryID()
        let app = configuredApplication()
        app.launchArguments += [
            "-tabBarMinimizePreference", "never",
            "-swipe.stories.right.short", "vote", "-swipe.stories.right.long", "none"
        ]
        app.launch()
        try signInToLocalLobstersIfNeeded(app)
        let layout = app.segmentedControls["story-layout"]
        for _ in 0..<6 where !layout.isHittable { app.swipeDown() }
        layout.buttons["Default"].tap()
        try openLocalStory(storyID, in: app)
        let headerVotes = app.buttons.matching(identifier: "story-vote-\(storyID)")
        func visibleHeaderVote() -> XCUIElement? {
            headerVotes.allElementsBoundByIndex.first { $0.isHittable && $0.isEnabled }
        }
        func waitForHeader(upvoted: Bool? = nil) -> XCUIElement {
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                guard let vote = visibleHeaderVote() else { return false }
                return upvoted == nil || vote.label == (upvoted == true ? "Remove upvote" : "Upvote")
            }, object: app)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 60), .completed)
            return visibleHeaderVote() ?? headerVotes.firstMatch
        }
        var headerVote: XCUIElement { visibleHeaderVote() ?? headerVotes.firstMatch }
        _ = waitForHeader()
        let initialUpvoted = headerVote.label == "Remove upvote"
        let initialScore = try XCTUnwrap(Int(headerVote.staticTexts.firstMatch.label))
        app.buttons["Close"].tap()
        app.open(try XCTUnwrap(URL(string: "claw://open?url=\(base.absoluteString)/~System")))
        XCTAssertTrue(app.navigationBars["System"].waitForExistence(timeout: 20))
        // Profile metadata inserts content above the stories when its request completes.
        XCTAssertTrue(app.staticTexts["user-profile-name"].waitForExistence(timeout: 30))
        let title = app.staticTexts.matching(identifier: "story-row-\(storyID)")
            .matching(NSPredicate(format: "label == %@", voteFixtureTitle)).firstMatch
        for _ in 0..<12 where !title.isHittable { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(title.isHittable)
        title.tap()
        waitForHeader(upvoted: initialUpvoted).tap()
        _ = waitForHeader(upvoted: !initialUpvoted)
        let back = app.navigationBars.buttons["System"]
        if back.exists { back.tap() } else { app.buttons["BackButton"].tap() }
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        let score = app.staticTexts.matching(identifier: "story-row-\(storyID)")
            .matching(NSPredicate(format: "label MATCHES %@", "^[0-9]+$")).firstMatch
        let profileScoreAfterDetailVote = try XCTUnwrap(Int(score.label))
        swipeGesturePreview(title, from: 0.1, to: 0.6, in: app)
        let swipe = app.buttons["swipe-vote"]
        XCTAssertTrue(swipe.waitForExistence(timeout: 5))
        swipe.tap()
        swipeGesturePreview(title, from: 0.1, to: 0.6, in: app)
        XCTAssertTrue(swipe.waitForExistence(timeout: 5))
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(
            format: "label == %@ AND enabled == true", initialUpvoted ? "Unvote" : "Upvote"), object: swipe)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 20), .completed)
        let profileScore = try XCTUnwrap(Int(score.label))
        captureGesture("Profile score after detail and swipe votes", in: app)
        try openLocalStory(storyID, in: app)
        _ = waitForHeader(upvoted: initialUpvoted)
        let serverScore = try XCTUnwrap(Int(headerVote.staticTexts.firstMatch.label))
        XCTAssertEqual(serverScore, initialScore, "The two actions should restore the original server vote")
        XCTAssertEqual(profileScoreAfterDetailVote, initialScore + (initialUpvoted ? -1 : 1),
                       "Returning from detail must show its confirmed vote in the loaded profile")
        XCTAssertEqual(profileScore, serverScore, "Profile score must match the confirmed story score")
    }

    func testProfileStorySwipeVoteUsesFreshScoreAfterAnotherAccountVotes() throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("Gestures require iOS 27") }
        let original = try feedSwipeVoteFixture(blocked: false)
        let app = configuredApplication()
        addTeardownBlock {
            app.terminate()
            _ = try self.feedSwipeVoteFixture(blocked: false, upvoted: original.upvoted,
                                             authorUpvoted: original.authorUpvoted)
        }
        let baseline = try feedSwipeVoteFixture(upvoted: false, authorUpvoted: true)
        let base = try localBaseURL()
        let storyID = try localStoryID()
        app.launchArguments += [
            "-tabBarMinimizePreference", "never",
            "-swipe.stories.right.short", "vote", "-swipe.stories.right.long", "none"
        ]
        app.launch()
        try signInToLocalLobstersIfNeeded(app)
        let layout = app.segmentedControls["story-layout"]
        for _ in 0..<6 where !layout.isHittable { app.swipeDown() }
        layout.buttons["Default"].tap()
        app.open(try XCTUnwrap(URL(string: "claw://open?url=\(base.absoluteString)/~System")))
        XCTAssertTrue(app.navigationBars["System"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["user-profile-name"].waitForExistence(timeout: 30))
        var title: XCUIElement {
            let matches = app.staticTexts.matching(identifier: "story-row-\(storyID)")
                .matching(NSPredicate(format: "label == %@", voteFixtureTitle))
            return matches.allElementsBoundByIndex.first { $0.isHittable } ?? matches.firstMatch
        }
        var score: XCUIElement {
            let matches = app.staticTexts.matching(identifier: "story-row-\(storyID)")
                .matching(NSPredicate(format: "label MATCHES %@", "^-?[0-9]+$"))
            return matches.allElementsBoundByIndex.first { $0.isHittable } ?? matches.firstMatch
        }
        for _ in 0..<12 where !title.isHittable { app.scrollViews.firstMatch.swipeUp() }
        XCTAssertTrue(title.isHittable)
        title.tap()
        let header = app.buttons.matching(identifier: "story-vote-\(storyID)").firstMatch
        let headerReady = XCTNSPredicateExpectation(predicate: NSPredicate(
            format: "label == 'Upvote' AND enabled == true"), object: header)
        XCTAssertEqual(XCTWaiter.wait(for: [headerReady], timeout: 30), .completed)
        header.tap()
        let voted = XCTNSPredicateExpectation(predicate: NSPredicate(
            format: "label == 'Remove upvote' AND enabled == true"), object: header)
        XCTAssertEqual(XCTWaiter.wait(for: [voted], timeout: 30), .completed)
        let back = app.navigationBars.buttons["System"]
        if back.exists { back.tap() } else { app.buttons["BackButton"].tap() }
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertEqual(Int(score.label), baseline.score + 1)

        // Change another account's vote, then push a fresh profile through the
        // author link. An external deep link would also refresh retained WebKit.
        let external = try feedSwipeVoteFixture(authorUpvoted: false)
        let authors = app.staticTexts.matching(identifier: "story-row-\(storyID)")
            .matching(NSPredicate(format: "label BEGINSWITH %@", "via System "))
        try XCTUnwrap(authors.allElementsBoundByIndex.first { $0.isHittable }).tap()
        XCTAssertTrue(app.navigationBars["System"].waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["user-profile-name"].firstMatch.waitForExistence(timeout: 30))
        for _ in 0..<24 where !title.isHittable { app.scrollViews.firstMatch.swipeUp() }
        let refreshed = XCTNSPredicateExpectation(predicate: NSPredicate(
            format: "label == %@", String(external.score)), object: score)
        XCTAssertEqual(XCTWaiter.wait(for: [refreshed], timeout: 30), .completed)

        swipeGesturePreview(title, from: 0.1, to: 0.6, in: app)
        let swipe = app.buttons["swipe-vote"]
        XCTAssertTrue(swipe.waitForExistence(timeout: 5))
        swipe.tap()
        swipeGesturePreview(title, from: 0.1, to: 0.6, in: app)
        XCTAssertTrue(swipe.waitForExistence(timeout: 5))
        let finished = XCTNSPredicateExpectation(predicate: NSPredicate(
            format: "label == 'Upvote' AND enabled == true"), object: swipe)
        XCTAssertEqual(XCTWaiter.wait(for: [finished], timeout: 30), .completed)
        let server = try feedSwipeVoteFixture()
        captureGesture("Profile score after another account votes — server score \(server.score)", in: app)
        XCTAssertFalse(server.upvoted)
        XCTAssertEqual(Int(score.label), server.score,
                       "A fresh profile must not receive an older retained webpage's score")
    }

    func testProfileStorySwipeVoteUpdatesScoreAndSurvivesActivityChanges() throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("Gestures require iOS 27") }
        let base = try localBaseURL()
        let storyID = try localStoryID()
        let app = configuredApplication()
        app.launchArguments += [
            "-tabBarMinimizePreference", "never",
            "-swipe.stories.right.short", "vote", "-swipe.stories.right.long", "none"
        ]
        app.launch()
        try signInToLocalLobstersIfNeeded(app)
        let layout = app.segmentedControls["story-layout"]
        for _ in 0..<6 where !layout.isHittable { app.swipeDown() }
        layout.buttons["Default"].tap()
        try openLocalStory(storyID, in: app)
        let headerVote = app.buttons["story-vote-\(storyID)"]
        XCTAssertTrue(headerVote.waitForExistence(timeout: 20))
        let initialUpvoted = headerVote.label == "Remove upvote"
        let initialScore = try XCTUnwrap(Int(headerVote.staticTexts.firstMatch.label))
        app.buttons["Close"].tap()
        app.open(try XCTUnwrap(URL(string: "claw://open?url=\(base.absoluteString)/~System")))
        XCTAssertTrue(app.navigationBars["System"].waitForExistence(timeout: 20))
        // Profile metadata inserts content above the stories when its request completes.
        XCTAssertTrue(app.staticTexts["user-profile-name"].waitForExistence(timeout: 30))
        let title = app.descendants(matching: .any).matching(identifier: "story-row-\(storyID)")
            .matching(NSPredicate(format: "label == %@", voteFixtureTitle)).firstMatch
        let profileScroll = app.scrollViews["user-profile-scroll"]
        let row = app.descendants(matching: .any).matching(identifier: "story-row-\(storyID)")
        let swipe = app.buttons["swipe-vote"]
        func revealVote() {
            // Changing activity recreates the lazy rows and can restore a different
            // scroll offset. Resolve the current accessibility element before dragging.
            scrollToStory(title, in: app, scrollView: profileScroll)
            // A short title can make a text-relative drag too short to reveal the row action.
            swipeGesturePreview(title, from: 0.1, to: 0.6, in: app)
            XCTAssertTrue(swipe.waitForExistence(timeout: 5))
            XCTAssertTrue(swipe.isHittable)
        }
        func assertVote(upvoted: Bool, score: Int) {
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate(
                format: "label == %@ AND enabled == true", upvoted ? "Unvote" : "Upvote"), object: swipe)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 20), .completed)
            XCTAssertTrue(row.matching(NSPredicate(format: "label == %@", String(score)))
                .firstMatch.waitForExistence(timeout: 20))
            XCTAssertFalse(app.alerts["Error!"].exists)
        }

        revealVote()
        swipe.tap()
        revealVote()
        let changedScore = initialScore + (initialUpvoted ? -1 : 1)
        assertVote(upvoted: !initialUpvoted, score: changedScore)
        captureGesture(initialUpvoted ? "Profile swipe vote — unvoted" : "Profile swipe vote — upvoted", in: app)

        // Recreate the rows to verify the profile model owns the confirmed state.
        let activity = app.segmentedControls["user-activity-picker"]
        activity.buttons["Comments"].tap()
        XCTAssertTrue(activity.buttons["Comments"].isSelected)
        XCTAssertTrue(title.waitForNonExistence(timeout: 5))
        activity.buttons["Stories"].tap()
        XCTAssertTrue(activity.buttons["Stories"].isSelected)
        revealVote()
        assertVote(upvoted: !initialUpvoted, score: changedScore)
        swipe.tap()
        revealVote()
        assertVote(upvoted: initialUpvoted, score: initialScore)
        captureGesture(initialUpvoted ? "Profile swipe vote — upvoted" : "Profile swipe vote — unvoted", in: app)
    }

    func testStorySwipeVoteStaysInSyncWithHeader() throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("Gestures require iOS 27") }
        let app = configuredApplication()
        app.launchArguments += [
            "-tabBarMinimizePreference", "never",
            "-swipe.stories.right.short", "vote", "-swipe.stories.right.long", "none"
        ]
        app.launch()
        try signInToLocalLobstersIfNeeded(app)
        // Keep both feeds loaded, as in the regression where their background
        // refresh delayed the story reload after an otherwise completed swipe.
        for tab in ["Hottest", "Newest"] {
            selectTab(tab, in: app)
            let loadedStory = app.staticTexts.matching(NSPredicate(
                format: "identifier BEGINSWITH 'story-row-' AND identifier != 'story-row-bmqi6l'")).firstMatch
            XCTAssertTrue(loadedStory.waitForExistence(timeout: 15))
        }
        let storyID = try localStoryID()
        try openLocalStory(storyID, in: app)
        let vote = app.buttons["story-vote-\(storyID)"]
        XCTAssertTrue(vote.waitForExistence(timeout: 20))
        let initialUpvoted = vote.label == "Remove upvote"
        let initialScore = try XCTUnwrap(Int(vote.staticTexts.firstMatch.label))
        let changedScore = initialScore + (initialUpvoted ? -1 : 1)
        let header = app.descendants(matching: .any)["story-title-\(storyID)"].firstMatch
        let swipe = app.buttons["swipe-vote"]

        func revealVote() {
            header.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).press(forDuration: 0.1,
                thenDragTo: header.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.5)))
            XCTAssertTrue(swipe.waitForExistence(timeout: 5))
        }
        func assertHeader(upvoted: Bool, score: Int) {
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate(
                format: "label == %@ AND enabled == true", upvoted ? "Remove upvote" : "Upvote"), object: vote)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 20), .completed)
            XCTAssertTrue(vote.staticTexts[String(score)].exists)
            XCTAssertFalse(app.alerts["Error!"].exists)
        }
        func assertSwipe(upvoted: Bool) {
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate(
                format: "label == %@ AND enabled == true", upvoted ? "Unvote" : "Upvote"), object: swipe)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 20), .completed)
            // Native swipe presentation disables the underlying header controls.
            XCTAssertEqual(vote.label, upvoted ? "Remove upvote" : "Upvote")
        }

        revealVote()
        swipe.tap()
        revealVote()
        assertSwipe(upvoted: !initialUpvoted)
        captureGesture(initialUpvoted ? "Swipe vote — unvoted" : "Swipe vote — upvoted", in: app)

        // The ordinary button must undo the swipe, rather than resubmit the
        // same vote using its old model state.
        app.staticTexts["No comments"].tap()
        assertHeader(upvoted: !initialUpvoted, score: changedScore)
        vote.tap()
        assertHeader(upvoted: initialUpvoted, score: initialScore)
        vote.tap()
        assertHeader(upvoted: !initialUpvoted, score: changedScore)

        // Exercise the reverse transition and restore the original vote.
        revealVote()
        swipe.tap()
        revealVote()
        assertSwipe(upvoted: initialUpvoted)
        captureGesture(initialUpvoted ? "Swipe vote — upvoted" : "Swipe vote — unvoted", in: app)
        app.staticTexts["No comments"].tap()
        assertHeader(upvoted: initialUpvoted, score: initialScore)
    }

    @MainActor
    func testFeedSwipeVoteMatchesDisplayedActionWhenRefreshFails() throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("Gestures require iOS 27") }
        let original = try feedSwipeVoteFixture(blocked: false)
        let app = configuredApplication()
        app.launchArguments += ["-tabBarMinimizePreference", "never",
            "-swipe.stories.right.short", "vote", "-swipe.stories.right.long", "none"]
        addTeardownBlock {
            _ = try self.feedSwipeVoteFixture(blocked: false, upvoted: original.upvoted)
        }
        let storyID = try localStoryID()
        var outcomes = [(action: String, expected: FeedSwipeVoteState, actual: FeedSwipeVoteState)]()
        for initiallyUpvoted in [false, true] {
            app.terminate()
            _ = try feedSwipeVoteFixture(blocked: false, upvoted: initiallyUpvoted)
            app.launch()
            // Let the initial feed task finish before opening Settings for login.
            // Switching tabs during that task can present its cancellation alert.
            if app.tabBars.buttons["Hottest"].isSelected {
                let loadedStory = app.staticTexts.matching(NSPredicate(
                    format: "identifier BEGINSWITH 'story-row-' AND identifier != 'story-row-bmqi6l'")).firstMatch
                XCTAssertTrue(loadedStory.waitForExistence(timeout: 30))
            }
            try signInToLocalLobstersIfNeeded(app)
            selectTab("Hottest", in: app)
            let row = app.descendants(matching: .any).matching(identifier: "story-row-\(storyID)")
                .matching(NSPredicate(format: "label == %@", voteFixtureTitle)).firstMatch
            scrollToStory(row, in: app)
            let comments = app.buttons.matching(identifier: "story-row-\(storyID)")
                .matching(NSPredicate(format: "label MATCHES %@", "^[0-9]+ comments?$")).firstMatch
            XCTAssertTrue(comments.waitForExistence(timeout: 5))
            comments.tap()
            let votes = app.buttons.matching(identifier: "story-vote-\(storyID)")
            func waitForHeader(upvoted: Bool) -> XCUIElement {
                let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    votes.allElementsBoundByIndex.contains {
                        $0.isHittable && $0.isEnabled && $0.label == (upvoted ? "Remove upvote" : "Upvote")
                    }
                }, object: app)
                let result = XCTWaiter.wait(for: [ready], timeout: 40)
                XCTAssertEqual(result, .completed)
                return votes.allElementsBoundByIndex.first { $0.isHittable && $0.isEnabled } ?? votes.firstMatch
            }
            let header = waitForHeader(upvoted: initiallyUpvoted)
            _ = try feedSwipeVoteFixture(blocked: true)
            header.tap()
            _ = waitForHeader(upvoted: !initiallyUpvoted)
            let beforeSwipe = try feedSwipeVoteFixture()
            XCTAssertEqual(beforeSwipe.upvoted, !initiallyUpvoted)
            app.navigationBars.buttons["Hottest"].firstMatch.tap()
            // The status is above the lazy rows and may be offscreen when the
            // shared vote fixture is near the bottom of the feed.
            let refreshFailure = app.staticTexts["story-feed-load-failed"]
            for _ in 0..<12 where !refreshFailure.exists { app.swipeDown() }
            XCTAssertTrue(refreshFailure.waitForExistence(timeout: 20))
            scrollToStory(row, in: app)
            let swipe = app.buttons["swipe-vote"]
            func revealVote() {
                // Reopen if the presentation captured a disabled in-flight action.
                for _ in 0..<10 {
                    scrollToStory(row, in: app)
                    swipeGesturePreview(row, from: 0.1, to: 0.6, in: app)
                    if swipe.waitForExistence(timeout: 3), swipe.isHittable && swipe.isEnabled { return }
                    if swipe.exists { app.navigationBars.firstMatch.tap() }
                }
                XCTAssertTrue(swipe.isEnabled)
            }
            revealVote()
            let displayedAction = swipe.label
            XCTAssertEqual(displayedAction, initiallyUpvoted ? "Unvote" : "Upvote")
            captureGesture("Stale feed \(displayedAction) before acting", in: app)
            swipe.tap()
            revealVote()
            let actual = try feedSwipeVoteFixture()
            captureGesture("Feed after stale \(displayedAction) — server upvoted \(actual.upvoted), score \(actual.score)", in: app)
            outcomes.append((displayedAction, beforeSwipe, actual))
        }
        // Restore before reporting mismatches, including both directions on a regression.
        app.terminate()
        _ = try feedSwipeVoteFixture(blocked: false, upvoted: original.upvoted)
        continueAfterFailure = true
        for outcome in outcomes {
            XCTAssertEqual(outcome.actual.upvoted, outcome.expected.upvoted,
                "\(outcome.action) must preserve the matching server vote")
            XCTAssertEqual(outcome.actual.score, outcome.expected.score,
                "An already-applied \(outcome.action) must not change the score")
        }
    }

    private struct FeedSwipeVoteState: Decodable {
        let upvoted: Bool
        let authorUpvoted: Bool
        let score: Int
    }

    private func feedSwipeVoteFixture(blocked: Bool? = nil, upvoted: Bool? = nil,
                                     authorUpvoted: Bool? = nil) throws -> FeedSwipeVoteState {
        var components = try XCTUnwrap(URLComponents(url: localBaseURL(), resolvingAgainstBaseURL: true))
        components.path = "/_claw_test/feed_swipe_vote"
        components.queryItems = [URLQueryItem(name: "story_id", value: try localStoryID())]
        if let blocked { components.queryItems?.append(URLQueryItem(name: "blocked", value: String(blocked))) }
        if let upvoted { components.queryItems?.append(URLQueryItem(name: "upvoted", value: String(upvoted))) }
        if let authorUpvoted {
            components.queryItems?.append(URLQueryItem(name: "author_upvoted", value: String(authorUpvoted)))
        }
        var request = URLRequest(url: try XCTUnwrap(components.url))
        if blocked != nil || upvoted != nil || authorUpvoted != nil { request.httpMethod = "POST" }
        let response = FeedSwipeVoteResponse()
        let completed = expectation(description: "Configure or read the local feed swipe fixture")
        URLSession.shared.dataTask(with: request) { data, urlResponse, error in
            response.store(Result {
                if let error { throw error }
                guard (urlResponse as? HTTPURLResponse)?.statusCode == 200 else {
                    throw URLError(.badServerResponse)
                }
                return try JSONDecoder().decode(FeedSwipeVoteState.self, from: data ?? Data())
            })
            completed.fulfill()
        }.resume()
        wait(for: [completed], timeout: 10)
        return try response.value()
    }

    private final class FeedSwipeVoteResponse: @unchecked Sendable {
        private let lock = NSLock()
        private var result: Result<FeedSwipeVoteState, Error>?

        func store(_ result: Result<FeedSwipeVoteState, Error>) {
            lock.lock()
            defer { lock.unlock() }
            self.result = result
        }

        func value() throws -> FeedSwipeVoteState {
            lock.lock()
            defer { lock.unlock() }
            return try XCTUnwrap(result).get()
        }
    }

    func testStorySwipeVoteAfterAnotherClientChangesVote() throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("Gestures require iOS 27") }
        let original = try feedSwipeVoteFixture(blocked: false)
        let app = configuredApplication()
        addTeardownBlock {
            app.terminate()
            _ = try self.feedSwipeVoteFixture(blocked: false, upvoted: original.upvoted)
        }
        _ = try feedSwipeVoteFixture(upvoted: false)
        app.launchArguments += ["-tabBarMinimizePreference", "never",
            "-swipe.stories.right.short", "vote", "-swipe.stories.right.long", "none"]
        app.launch()
        try signInToLocalLobstersIfNeeded(app)
        let layout = app.segmentedControls["story-layout"]
        for _ in 0..<6 where !layout.isHittable { app.swipeDown() }
        layout.buttons["Default"].tap()
        let storyID = try localStoryID()
        try openLocalStory(storyID, in: app)
        let votes = app.buttons.matching(identifier: "story-vote-\(storyID)")
        func waitForVote(upvoted: Bool) -> XCUIElement {
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                votes.allElementsBoundByIndex.contains {
                    $0.isHittable && $0.isEnabled && $0.label == (upvoted ? "Remove upvote" : "Upvote")
                }
            }, object: app)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 30), .completed)
            return votes.allElementsBoundByIndex.first { $0.isHittable && $0.isEnabled } ?? votes.firstMatch
        }
        // Retain an upvoted webpage, then remove the vote outside Claw.
        waitForVote(upvoted: false).tap()
        _ = waitForVote(upvoted: true)
        _ = try feedSwipeVoteFixture(upvoted: false)
        let scroll = app.scrollViews.containing(.any, identifier: "story-title-\(storyID)").firstMatch
        XCTAssertTrue(scroll.exists)
        scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).press(forDuration: 0.1,
            thenDragTo: scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)))
        _ = waitForVote(upvoted: false)
        let titles = app.descendants(matching: .any).matching(identifier: "story-title-\(storyID)")
        var header: XCUIElement { titles.allElementsBoundByIndex.first { $0.isHittable } ?? titles.firstMatch }
        let swipe = app.buttons["swipe-vote"]
        func revealVote(label: String? = nil) {
            for _ in 0..<12 {
                swipeGesturePreview(header, from: 0.1, to: 0.6, in: app)
                // The native refresh can replace the row during the first swipe.
                if !swipe.waitForExistence(timeout: 2) { continue }
                if swipe.isEnabled && (label == nil || swipe.label == label) { return }
                app.staticTexts["No comments"].tap()
            }
            XCTFail("The refreshed vote action did not become available")
        }
        revealVote(label: "Upvote")
        swipe.tap()
        revealVote()
        let persisted = try feedSwipeVoteFixture()
        app.buttons["Close"].tap()
        try openLocalStory(storyID, in: app)
        _ = waitForVote(upvoted: persisted.upvoted)
        revealVote(label: persisted.upvoted ? "Unvote" : "Upvote")
        captureGesture("Reopened story after Upvote — server upvoted \(persisted.upvoted)", in: app)
        XCTAssertTrue(persisted.upvoted, "Upvote must persist after another client removes the vote")
        XCTAssertEqual(swipe.label, "Unvote")
    }

    private func openSavedStories(in app: XCUIApplication, username: String = "test") {
        XCTAssertFalse(app.tabBars.buttons["Saved"].exists)
        app.buttons["lobsters-account-profile"].tap()
        XCTAssertTrue(app.navigationBars[username].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["Status"].waitForExistence(timeout: 20))
        let picker = app.segmentedControls["user-activity-picker"]
        let saved = picker.buttons["Saved"]
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        scroll(app.scrollViews["user-profile-scroll"].firstMatch, untilHittable: saved)
        XCTAssertTrue(picker.buttons["Stories"].isSelected)
        saved.tap()
    }

    func testSavedStoriesFromWebMenuAndDiscussion() throws {
        let original = try storyActionState()
        let storyID = try localStoryID()
        let app = configuredApplication()
        addTeardownBlock {
            app.terminate()
            _ = try self.storyActionState(saved: original.saved, hidden: original.hidden)
        }
        _ = try storyActionState(saved: true, hidden: false)
        app.launchArguments += ["-tabBarMinimizePreference", "never", "-contentViewSelection", "Hottest"]
        app.launch()
        try signInToLocalLobstersIfNeeded(app)
        openSavedStories(in: app)
        let profile = app.navigationBars["test"]
        let scrollView = app.scrollViews["user-profile-scroll"].firstMatch
        let picker = app.segmentedControls["user-activity-picker"]
        let saved = picker.buttons["Saved"]
        let row = app.staticTexts["story-row-\(storyID)"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        scroll(scrollView, untilHittable: row)
        addScreenshot(named: "Saved stories on own profile")
        row.press(forDuration: 1.2)
        let unsave = app.buttons["Unsave"].firstMatch
        XCTAssertTrue(unsave.waitForExistence(timeout: 5))
        addScreenshot(named: "Saved story menu")
        unsave.tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 20))
        XCTAssertFalse(try storyActionState().saved)

        // Save again on the website while the profile is open. Refresh should
        // recover the row even when the list was previously empty.
        _ = try storyActionState(saved: true)
        refreshSavedStories(in: app, untilVisible: row)
        row.tap()
        let bookmark = app.buttons["story-save-\(storyID)"].firstMatch
        XCTAssertTrue(bookmark.waitForExistence(timeout: 20))
        waitForLabel("Unsave", on: bookmark)
        bookmark.tap()
        waitForLabel("Save", on: bookmark)
        XCTAssertFalse(try storyActionState().saved)
        bookmark.tap()
        waitForLabel("Unsave", on: bookmark)
        addScreenshot(named: "Saved discussion")
        XCTAssertTrue(try storyActionState().saved)
        app.navigationBars.buttons["test"].tap()
        XCTAssertTrue(profile.waitForExistence(timeout: 10))
        XCTAssertTrue(saved.isSelected)
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        scroll(scrollView, untilHittable: row)
        row.tap()
        XCTAssertTrue(bookmark.waitForExistence(timeout: 20))
        waitForLabel("Unsave", on: bookmark)
        bookmark.tap()
        waitForLabel("Save", on: bookmark)
        XCTAssertFalse(try storyActionState().saved)
        app.navigationBars.buttons["test"].tap()
        XCTAssertTrue(profile.waitForExistence(timeout: 10))
        XCTAssertTrue(saved.isSelected)
        XCTAssertTrue(row.waitForNonExistence(timeout: 10))
        addScreenshot(named: "Saved after removing a story")

        picker.buttons["Comments"].tap()
        saved.tap()
        XCTAssertTrue(saved.isSelected)
        app.buttons["user-profile-actions"].tap()
        app.buttons["user-profile-sign-out"].tap()
        XCTAssertTrue(saved.waitForNonExistence(timeout: 5))
        XCTAssertTrue(picker.buttons["Stories"].isSelected)
        addScreenshot(named: "Profile after sign out")
        // Signing out removes the account NavigationLink and returns to Settings.
        XCTAssertTrue(app.buttons["Sign In to Lobsters"].waitForExistence(timeout: 60))
    }

    func testSavedStoryReflectsDiscussionVote() throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("Gestures require iOS 27") }
        let storyID = try localStoryID()
        let original = try storyActionState()
        let originalVote = try feedSwipeVoteFixture()
        let app = configuredApplication()
        addTeardownBlock {
            app.terminate()
            _ = try self.storyActionState(saved: original.saved, hidden: original.hidden)
            _ = try self.feedSwipeVoteFixture(upvoted: originalVote.upvoted)
        }
        _ = try storyActionState(saved: true, hidden: false)
        _ = try feedSwipeVoteFixture(upvoted: false)
        app.launchArguments += ["-tabBarMinimizePreference", "never",
            "-swipe.stories.right.short", "vote", "-swipe.stories.right.long", "none"]
        app.launch()
        try signInToLocalLobstersIfNeeded(app)
        let layout = app.segmentedControls["story-layout"]
        for _ in 0..<6 where !layout.isHittable { app.swipeDown() }
        layout.buttons["Default"].tap()
        scroll(app.collectionViews.firstMatch, untilHittable: app.buttons["lobsters-account-profile"])
        openSavedStories(in: app)
        let scrollView = app.scrollViews["user-profile-scroll"].firstMatch
        let texts = app.staticTexts.matching(identifier: "story-row-\(storyID)")
        let title = texts.matching(NSPredicate(format: "label == %@", voteFixtureTitle)).firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 20))
        scroll(scrollView, untilHittable: title)
        title.tap()
        let vote = app.buttons["story-vote-\(storyID)"].firstMatch
        waitForLabel("Upvote", on: vote)
        vote.tap()
        waitForLabel("Remove upvote", on: vote)
        let confirmed = try feedSwipeVoteFixture()
        XCTAssertTrue(confirmed.upvoted)
        app.navigationBars.buttons["test"].tap()
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        scroll(scrollView, untilHittable: title)
        let score = texts.matching(NSPredicate(format: "label MATCHES %@", "^[0-9]+$")).firstMatch
        XCTAssertEqual(score.label, String(confirmed.score))
        swipeGesturePreview(title, from: 0.1, to: 0.6, in: app)
        waitForLabel("Unvote", on: app.buttons["swipe-vote"])
    }

    private struct SavedPaginationState: Decodable {
        let username: String
        let firstTitle: String
        let firstID: String
        let incomingID: String
        let incomingTitle: String
        let commentID: String?
        let rank: Int
        let upvoted: Bool
    }

    private func savedPaginationFixture(reset: Bool = false, commentVote: Bool = false) async throws -> SavedPaginationState {
        let base = try localBaseURL()
        var url = try XCTUnwrap(URLComponents(url: base.appendingPathComponent("_claw_test/saved_pagination"),
                                             resolvingAgainstBaseURL: false))
        if commentVote { url.queryItems = [URLQueryItem(name: "kind", value: "comment")] }
        var request = URLRequest(url: try XCTUnwrap(url.url))
        if reset { request.httpMethod = "POST" }
        let (data, response) = try await URLSession.shared.data(for: request)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        return try JSONDecoder().decode(SavedPaginationState.self, from: data)
    }

    @MainActor
    func testSavedPaginationRebuildsAfterDiscussionUnvote() async throws {
        try await assertSavedPaginationRebuildsAfterUnvote(commentVote: false)
    }

    @MainActor
    func testSavedPaginationRebuildsAfterCommentUnvote() async throws {
        try await assertSavedPaginationRebuildsAfterUnvote(commentVote: true)
    }

    @MainActor
    private func assertSavedPaginationRebuildsAfterUnvote(commentVote: Bool) async throws {
        let initial = try await savedPaginationFixture(reset: true, commentVote: commentVote)
        XCTAssertEqual(initial.rank, 1)
        XCTAssertTrue(initial.upvoted)
        let app = configuredApplication()
        addTeardownBlock { app.terminate() }
        app.launchArguments += ["-tabBarMinimizePreference", "never", "-contentViewSelection", "Hottest"]
        app.launch()
        let username = initial.username
        try signInToLocalLobstersIfNeeded(app, username: username)
        openSavedStories(in: app, username: username)
        let first = app.staticTexts.matching(identifier: "story-row-\(initial.firstID)")
            .matching(NSPredicate(format: "label == %@", initial.firstTitle)).firstMatch
        XCTAssertTrue(first.waitForExistence(timeout: 20))
        first.tap()
        let identifier = commentVote ? "comment-vote-\(try XCTUnwrap(initial.commentID))" : "story-vote-\(initial.firstID)"
        let vote = app.buttons[identifier].firstMatch
        waitForLabel(commentVote ? "Remove comment upvote" : "Remove upvote", on: vote)
        vote.tap()
        waitForLabel(commentVote ? "Upvote comment" : "Upvote", on: vote)
        let changed = try await savedPaginationFixture(commentVote: commentVote)
        XCTAssertFalse(changed.upvoted)
        XCTAssertEqual(changed.rank, 26)
        addScreenshot(named: commentVote ? "Discussion after Saved comment rank change" : "Discussion after Saved rank change")
        let back = app.navigationBars.buttons.matching(NSPredicate(
            format: "identifier == %@ OR identifier == 'BackButton'", username)).firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 10))
        back.tap()
        XCTAssertTrue(app.segmentedControls["user-activity-picker"].buttons["Saved"].isSelected)
        let incoming = app.staticTexts.matching(identifier: "story-row-\(initial.incomingID)")
            .matching(NSPredicate(format: "label == %@", initial.incomingTitle)).firstMatch
        let scrollView = app.scrollViews["user-profile-scroll"].firstMatch
        for _ in 0..<16 where !incoming.isHittable { scrollView.swipeUp() }
        addScreenshot(named: commentVote ? "Saved after comment rank change" : "Saved after rank change")
        XCTAssertTrue(incoming.isHittable, "A ranked page boundary must not skip a saved story")
    }

    private func refreshSavedStories(in app: XCUIApplication, untilVisible element: XCUIElement) {
        let scrollView = app.scrollViews["user-profile-scroll"].firstMatch
        // The first pull can just return to the top of the profile.
        for _ in 0..<2 where !element.exists {
            scrollView.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.35)).press(forDuration: 0.1,
                thenDragTo: scrollView.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.9)))
            if element.waitForExistence(timeout: 8) { return }
        }
        // Rows below the profile header are lazy and may still be offscreen.
        scroll(scrollView, untilHittable: element)
        XCTAssertTrue(element.waitForExistence(timeout: 5))
    }

    @MainActor
    func testFeedSaveAndUnsavePreserveUnreadComments() async throws {
        let id = "lnktgt"
        let original = try storyActionState(storyID: id)
        let app = configuredApplication()
        addTeardownBlock {
            app.terminate()
            _ = try self.storyActionState(saved: original.saved, hidden: original.hidden,
                                          filtered: original.filtered, storyID: id)
        }
        _ = try storyActionState(saved: false, hidden: false, filtered: false, storyID: id)
        app.launchArguments += ["-tabBarMinimizePreference", "never", "-contentViewSelection", "Hottest"]
        app.launch()
        try signInToLocalLobstersIfNeeded(app)
        selectTab("Hottest", in: app)
        let row = app.staticTexts.matching(identifier: "story-row-\(id)")
            .matching(NSPredicate(format: "label == %@", "Claw native link target")).firstMatch
        scrollToStory(row, in: app)
        let before = try await linkTargetReadTimestamp()
        for saving in [true, false] {
            row.press(forDuration: 1.2)
            let action = app.buttons["story-save-\(id)"].firstMatch
            waitForLabel(saving ? "Save" : "Unsave", on: action)
            action.tap()
            for _ in 0..<40 {
                if try storyActionState(storyID: id).saved == saving { break }
                try await Task.sleep(for: .milliseconds(500))
            }
            XCTAssertEqual(try storyActionState(storyID: id).saved, saving)
            XCTAssertTrue(row.isHittable)
            let after = try await linkTargetReadTimestamp()
            XCTAssertEqual(after, before, "Changing a feed bookmark must not visit the discussion")
        }
    }

    @MainActor
    func testSavingHiddenProfileStoryDoesNotReopenDiscussion() async throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("Gestures require iOS 27") }
        let id = "lnktgt"
        let base = try localBaseURL()
        let original = try storyActionState(storyID: id)
        let app = configuredApplication()
        addTeardownBlock {
            app.terminate()
            _ = try self.storyActionState(saved: original.saved, hidden: original.hidden,
                                          filtered: original.filtered, storyID: id)
        }
        _ = try storyActionState(saved: false, hidden: false, filtered: false, storyID: id)
        app.launchArguments += ["-clawUITestBaseURL", base.absoluteString, "-tabBarMinimizePreference", "never",
                                "-swipe.stories.right.short", "hide", "-swipe.stories.right.long", "none"]
        app.launch()
        try signInToLocalLobstersIfNeeded(app)
        app.open(try XCTUnwrap(URL(string: "claw://open?url=\(base.absoluteString)/~test")))
        XCTAssertTrue(app.navigationBars["test"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Status"].waitForExistence(timeout: 20))
        let row = app.staticTexts.matching(identifier: "story-row-\(id)")
            .matching(NSPredicate(format: "label == %@", "Claw native link target")).firstMatch
        scroll(app.scrollViews["user-profile-scroll"].firstMatch, untilHittable: row)
        XCTAssertTrue(row.isHittable)
        swipeGesturePreview(row, from: 0.1, to: 0.6, in: app)
        let hide = app.buttons["swipe-hide"].firstMatch
        XCTAssertTrue(hide.waitForExistence(timeout: 10))
        hide.tap()
        for _ in 0..<40 {
            if try storyActionState(storyID: id).hidden { break }
            try await Task.sleep(for: .milliseconds(500))
        }
        XCTAssertTrue(try storyActionState(storyID: id).hidden)
        row.press(forDuration: 1.2)
        let save = app.buttons["story-save-\(id)"].firstMatch
        waitForLabel("Save", on: save)
        // The server can report Hidden before Claw finishes the Hide action.
        // Measure only the bookmark, once the menu is ready to submit it.
        let before = try await linkTargetReadTimestamp()
        save.tap()
        for _ in 0..<40 {
            if try storyActionState(storyID: id).saved { break }
            try await Task.sleep(for: .milliseconds(500))
        }
        let updated = try storyActionState(storyID: id)
        XCTAssertTrue(updated.saved)
        XCTAssertTrue(updated.hidden)
        let after = try await linkTargetReadTimestamp()
        XCTAssertEqual(after, before)
    }

    @MainActor
    func testSavedRefreshPreservesUnreadCommentsAfterExternalUnsave() async throws {
        let original = try storyActionState(storyID: "lnktgt")
        let replacement = try storyActionState()
        let app = configuredApplication()
        addTeardownBlock {
            app.terminate()
            _ = try self.storyActionState(saved: original.saved, hidden: original.hidden,
                                          filtered: original.filtered, storyID: "lnktgt")
            _ = try self.storyActionState(saved: replacement.saved, hidden: replacement.hidden,
                                          filtered: replacement.filtered)
        }
        _ = try storyActionState(saved: false, hidden: false, filtered: false)
        _ = try storyActionState(saved: true, hidden: false, filtered: false, storyID: "lnktgt")
        app.launchArguments += ["-tabBarMinimizePreference", "never"]
        app.launch()
        try signInToLocalLobstersIfNeeded(app)
        openSavedStories(in: app)
        let row = app.staticTexts["story-row-lnktgt"].firstMatch
        let newRow = app.staticTexts["story-row-\(try localStoryID())"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        XCTAssertFalse(newRow.exists)
        let before = try await linkTargetReadTimestamp()
        _ = try storyActionState(saved: false, storyID: "lnktgt")
        _ = try storyActionState(saved: true)
        // A lazy row can disappear just by scrolling. Require the new bookmark
        // to appear so we know the refresh actually reached the server.
        refreshSavedStories(in: app, untilVisible: newRow)
        XCTAssertFalse(row.exists)
        // A discussion request could finish after the list has already updated.
        try await Task.sleep(for: .seconds(3))
        let after = try await linkTargetReadTimestamp()
        XCTAssertEqual(after, before, "Refreshing Saved must not mark a missing story read")
    }

    func testFilteredSavedStoryKeepsBookmarkAndShowsNeutralAction() throws {
        let original = try storyActionState()
        let storyID = try localStoryID()
        let app = configuredApplication()
        addTeardownBlock {
            app.terminate()
            _ = try self.storyActionState(saved: original.saved, hidden: original.hidden, filtered: original.filtered)
        }
        _ = try storyActionState(saved: true, hidden: false, filtered: false)
        app.launchArguments += ["-tabBarMinimizePreference", "never", "-contentViewSelection", "Hottest"]
        app.launch()
        try signInToLocalLobstersIfNeeded(app)
        openSavedStories(in: app)
        let row = app.staticTexts["story-row-\(storyID)"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        _ = try storyActionState(filtered: true)
        let scrollView = app.scrollViews["user-profile-scroll"].firstMatch
        refreshSavedStories(in: app, untilVisible: app.staticTexts["No saved stories"])
        // The tag filter can also remove this story from Hottest. Follow the
        // profile's inviter link without relaunching the app and its session.
        let inviter = app.buttons["Invited by System"]
        for _ in 0..<8 where !inviter.isHittable { scrollView.swipeDown() }
        XCTAssertTrue(inviter.waitForExistence(timeout: 10))
        inviter.tap()
        XCTAssertTrue(app.navigationBars["System"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Status"].waitForExistence(timeout: 20))
        let title = app.staticTexts.matching(identifier: "story-row-\(storyID)")
            .matching(NSPredicate(format: "label == %@", voteFixtureTitle)).firstMatch
        // Profile rows are lazy; reveal the activity section before waiting
        // for this row to appear in the accessibility tree.
        scroll(app.scrollViews["user-profile-scroll"].firstMatch, untilHittable: title)
        XCTAssertTrue(title.waitForExistence(timeout: 20))
        title.press(forDuration: 1.2)
        let action = app.buttons["story-save-\(storyID)"].firstMatch
        XCTAssertTrue(action.waitForExistence(timeout: 10))
        addScreenshot(named: "Filtered story bookmark")
        XCTAssertTrue(try storyActionState().saved)
        XCTAssertEqual(action.label, "Save / Unsave")
    }

    func testSavedStoriesArePrivateToOwnProfile() throws {
        let base = try localBaseURL()
        let app = configuredApplication()
        app.launchArguments += ["-clawUITestBaseURL", base.absoluteString]
        app.launch()
        try signInToLocalLobstersIfNeeded(app)
        app.open(try XCTUnwrap(URL(string: "claw://open?url=\(base.absoluteString)/~System")))
        XCTAssertTrue(app.navigationBars["System"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Status"].waitForExistence(timeout: 20))
        let picker = app.segmentedControls["user-activity-picker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 10))
        XCTAssertTrue(picker.buttons["Stories"].exists)
        XCTAssertTrue(picker.buttons["Comments"].exists)
        XCTAssertFalse(picker.buttons["Saved"].exists)
        addScreenshot(named: "Other user profile")
    }

    func testRetryAfterLostConfirmationPreservesProfileSave() throws {
        let base = try localBaseURL()
        let storyID = try localStoryID()
        let original = try storyActionState()
        let app = configuredApplication()
        addTeardownBlock {
            app.terminate()
            _ = try self.storyActionState(saved: original.saved, hidden: original.hidden, loseSaveResponse: false)
        }
        _ = try storyActionState(saved: false, hidden: false, loseSaveResponse: true)
        // Start outside the feed so it cannot supply the answer before the
        // profile resolves its neutral action from the authenticated form.
        app.launchArguments += ["-clawUITestBaseURL", base.absoluteString, "-contentViewSelection", "Settings"]
        app.launch()
        try signInToLocalLobstersIfNeeded(app)
        app.open(try XCTUnwrap(URL(string: "claw://open?url=\(base.absoluteString)/~System")))
        XCTAssertTrue(app.navigationBars["System"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Status"].waitForExistence(timeout: 20))
        let row = app.staticTexts.matching(identifier: "story-row-\(storyID)")
            .matching(NSPredicate(format: "label == %@", voteFixtureTitle)).firstMatch
        scroll(app.scrollViews["user-profile-scroll"].firstMatch, untilHittable: row)
        XCTAssertTrue(row.waitForExistence(timeout: 20))
        row.press(forDuration: 1.2)
        let action = app.buttons["story-save-\(storyID)"].firstMatch
        waitForLabel("Save / Unsave", on: action)
        action.tap()
        let failure = app.alerts["Couldn’t Update Saved Stories"]
        XCTAssertTrue(failure.waitForExistence(timeout: 25))
        XCTAssertTrue(try storyActionState().saved)
        failure.buttons["Retry"].tap()
        XCTAssertTrue(app.images.matching(NSPredicate(format: "label == 'Saved'")).firstMatch
            .waitForExistence(timeout: 20))
        XCTAssertTrue(try storyActionState().saved, "Retry must not undo the committed save")
    }

    func testFailedSaveOffersRetryAndKeepsBookmarkUnchanged() throws {
        let app = configuredApplication()
        app.launch()
        try signInToLocalLobstersIfNeeded(app)
        // This local fixture has a readable story but no usable save form.
        try openLocalStory("errcmt", in: app)
        let commentsError = app.alerts["Error!"]
        XCTAssertTrue(commentsError.waitForExistence(timeout: 20))
        commentsError.buttons["Okay"].tap()
        let bookmark = app.buttons["story-save-errcmt"].firstMatch
        // A story loaded before account restoration can have unknown bookmark
        // state. Neither valid starting label should become a confirmed Unsave
        // when this malformed fixture rejects both Save and Retry.
        let unsavedLabels = ["Save", "Save / Unsave"]
        waitForLabel(unsavedLabels, on: bookmark)
        bookmark.tap()
        let failure = app.alerts["Couldn’t Update Saved Stories"]
        XCTAssertTrue(failure.waitForExistence(timeout: 20))
        addScreenshot(named: "Failed save with retry")
        failure.buttons["Retry"].tap()
        XCTAssertTrue(failure.waitForExistence(timeout: 20))
        failure.buttons["Cancel"].tap()
        waitForLabel(unsavedLabels, on: bookmark)
    }

    func testStorySaveAndUnhideAfterAnotherClientChangesState() throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("Gestures require iOS 27") }
        let original = try storyActionState()
        let originalVote = try feedSwipeVoteFixture(blocked: false)
        let app = configuredApplication()
        addTeardownBlock {
            app.terminate()
            _ = try self.storyActionState(saved: original.saved, hidden: original.hidden)
            _ = try self.feedSwipeVoteFixture(blocked: false, upvoted: originalVote.upvoted)
        }
        _ = try storyActionState(saved: true, hidden: false)
        app.launchArguments += ["-tabBarMinimizePreference", "never",
            "-swipe.stories.left.short", "save", "-swipe.stories.left.long", "hide"]
        app.launch()
        try signInToLocalLobstersIfNeeded(app)
        let layout = app.segmentedControls["story-layout"]
        for _ in 0..<6 where !layout.isHittable { app.swipeDown() }
        layout.buttons["Default"].tap()
        let storyID = try localStoryID()
        try openLocalStory(storyID, in: app)
        let votes = app.buttons.matching(identifier: "story-vote-\(storyID)")
        func waitForVote(upvoted: Bool) -> XCUIElement {
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                votes.allElementsBoundByIndex.contains {
                    $0.isHittable && $0.isEnabled && $0.label == (upvoted ? "Remove upvote" : "Upvote")
                }
            }, object: app)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 30), .completed)
            return votes.allElementsBoundByIndex.first { $0.isHittable && $0.isEnabled } ?? votes.firstMatch
        }
        // Prime retained WebKit without creating native save/hide confirmations.
        waitForVote(upvoted: originalVote.upvoted).tap()
        _ = waitForVote(upvoted: !originalVote.upvoted)
        _ = try storyActionState(saved: false, hidden: true)
        let scroll = app.scrollViews.containing(.any, identifier: "story-title-\(storyID)").firstMatch
        XCTAssertTrue(scroll.exists)
        scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).press(
            forDuration: 0.1,
            thenDragTo: scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)))
        let titles = app.descendants(matching: .any).matching(identifier: "story-title-\(storyID)")
        var header: XCUIElement {
            titles.allElementsBoundByIndex.first { $0.isHittable } ?? titles.firstMatch
        }
        let save = app.buttons["swipe-save"]
        let hide = app.buttons["swipe-hide"]
        func reveal(saveLabel: String? = nil, hideLabel: String? = nil) {
            // Reopen a presentation created before its native model refresh completed.
            for _ in 0..<12 {
                swipeGesturePreview(header, from: 0.95, to: 0.4, in: app)
                XCTAssertTrue(save.waitForExistence(timeout: 5))
                if save.isEnabled && hide.isEnabled &&
                    (saveLabel == nil || save.label == saveLabel) &&
                    (hideLabel == nil || hide.label == hideLabel) { return }
                app.staticTexts["No comments"].tap()
            }
            XCTFail("The refreshed story actions did not become available")
        }
        reveal(saveLabel: "Save", hideLabel: "Unhide")
        save.tap()
        reveal(saveLabel: "Unsave")
        hide.tap()
        reveal(hideLabel: "Hide")
        let persisted = try storyActionState()
        app.buttons["Close"].tap()
        try openLocalStory(storyID, in: app)
        _ = waitForVote(upvoted: !originalVote.upvoted)
        reveal(saveLabel: "Unsave", hideLabel: "Hide")
        captureGesture("Reopened story — server saved \(persisted.saved), hidden \(persisted.hidden)", in: app)
        XCTAssertTrue(persisted.saved, "Save must persist after another client unsaves the story")
        XCTAssertFalse(persisted.hidden, "Unhide must persist after another client hides the story")
        XCTAssertEqual(save.label, "Unsave")
        XCTAssertEqual(hide.label, "Hide")
    }

    private struct StoryActionState: Decodable {
        let saved: Bool
        let hidden: Bool
        let filtered: Bool
    }

    private final class StoryActionStateResponse: @unchecked Sendable {
        private let lock = NSLock()
        private var result: Result<StoryActionState, Error>?
        func store(_ result: Result<StoryActionState, Error>) {
            lock.lock()
            defer { lock.unlock() }
            self.result = result
        }
        func value() throws -> StoryActionState {
            lock.lock()
            defer { lock.unlock() }
            return try XCTUnwrap(result).get()
        }
    }

    private func storyActionState(saved: Bool? = nil, hidden: Bool? = nil,
                                  loseSaveResponse: Bool? = nil, filtered: Bool? = nil,
                                  storyID: String? = nil) throws -> StoryActionState {
        var url = try XCTUnwrap(URLComponents(url: localBaseURL(), resolvingAgainstBaseURL: true))
        url.path = "/_claw_test/story_action_state"
        url.queryItems = [URLQueryItem(name: "story_id", value: try storyID ?? localStoryID())]
        if let saved { url.queryItems?.append(URLQueryItem(name: "saved", value: String(saved))) }
        if let hidden { url.queryItems?.append(URLQueryItem(name: "hidden", value: String(hidden))) }
        if let filtered { url.queryItems?.append(URLQueryItem(name: "filtered", value: String(filtered))) }
        if let loseSaveResponse {
            url.queryItems?.append(URLQueryItem(name: "lose_save_response", value: String(loseSaveResponse)))
        }
        var request = URLRequest(url: try XCTUnwrap(url.url))
        if saved != nil || hidden != nil || loseSaveResponse != nil || filtered != nil { request.httpMethod = "POST" }
        let response = StoryActionStateResponse()
        let completed = expectation(description: "Read or change the local story action state")
        URLSession.shared.dataTask(with: request) { data, urlResponse, error in
            response.store(Result {
                if let error { throw error }
                guard (urlResponse as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                return try JSONDecoder().decode(StoryActionState.self, from: data ?? Data())
            })
            completed.fulfill()
        }.resume()
        wait(for: [completed], timeout: 10)
        return try response.value()
    }

    @MainActor
    func testStorySaveConfirmationYieldsToFreshStateAfterRefreshFailure() async throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("Gestures require iOS 27") }
        let original = try storyActionState()
        let originalVote = try feedSwipeVoteFixture(blocked: false)
        _ = try storyActionState(saved: false, hidden: false)
        try setStoryActionSnapshotHeld(false)
        let app = configuredApplication()
        app.launchArguments += ["-tabBarMinimizePreference", "never",
            "-swipe.stories.left.short", "save", "-swipe.stories.left.long", "none"]
        addTeardownBlock {
            app.terminate()
            try self.setStoryActionSnapshotHeld(false)
            _ = try self.storyActionState(saved: original.saved, hidden: original.hidden)
            _ = try self.feedSwipeVoteFixture(blocked: false, upvoted: originalVote.upvoted)
        }
        app.launch()
        try signInToLocalLobstersIfNeeded(app)
        let layout = app.segmentedControls["story-layout"]
        for _ in 0..<6 where !layout.isHittable { app.swipeDown() }
        layout.buttons["Default"].tap()
        let storyID = try localStoryID()
        try openLocalStory(storyID, in: app)
        let votes = app.buttons.matching(identifier: "story-vote-\(storyID)")
        func waitForHeader(_ upvoted: Bool) {
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                votes.allElementsBoundByIndex.contains {
                    $0.isHittable && $0.isEnabled && $0.label == (upvoted ? "Remove upvote" : "Upvote")
                }
            }, object: app)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 30), .completed)
        }
        waitForHeader(originalVote.upvoted)
        let titles = app.descendants(matching: .any).matching(identifier: "story-title-\(storyID)")
        var header: XCUIElement { titles.allElementsBoundByIndex.first { $0.isHittable } ?? titles.firstMatch }
        let save = app.buttons["swipe-save"]
        let scroll = app.scrollViews.containing(.any, identifier: "story-title-\(storyID)").firstMatch
        func refresh() {
            scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).press(forDuration: 0.1,
                thenDragTo: scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9)))
        }
        func reveal() {
            for _ in 0..<10 {
                swipeGesturePreview(header, from: 0.95, to: 0.4, in: app)
                if save.waitForExistence(timeout: 2), save.isEnabled { return }
                app.staticTexts["No comments"].tap()
            }
            XCTFail("Save action did not become available")
        }
        reveal()
        // The server is unsaved; the native row may predate account restoration.
        // The action must confirm Save from either known or unknown state.
        waitForLabel(["Save", "Save / Unsave"], on: save)
        // Fail only native reads. Save still uses the real authenticated webpage.
        try setStoryActionSnapshotHeld(true, failRequests: true)
        save.tap()
        reveal()
        XCTAssertEqual(save.label, "Unsave")
        XCTAssertTrue(try storyActionState().saved)
        app.staticTexts["No comments"].tap()

        // Saving triggers a real native background refresh. Observe its failed
        // request on the server instead of coupling this state regression to
        // UIKit's refresh-control/error-alert animation synchronization.
        try await waitForFailedStoryActionRefresh()
        reveal()
        XCTAssertEqual(save.label, "Unsave", "A failed refresh must preserve the completed Save")
        app.staticTexts["No comments"].tap()

        // Another client reverses Save before the native model catches up.
        XCTAssertFalse(try storyActionState(saved: false).saved)
        _ = try feedSwipeVoteFixture(upvoted: !originalVote.upvoted)
        try setStoryActionSnapshotHeld(false)
        refresh()
        // The changed vote proves the successful native refresh was published.
        waitForHeader(!originalVote.upvoted)
        XCTAssertFalse(try storyActionState().saved)
        reveal()
        captureGesture("After refresh — server unsaved, gesture \(save.label)", in: app)
        XCTAssertEqual(save.label, "Save", "A newer successful refresh must supersede the Save confirmation")
    }

    func testStorySaveAndHideConfirmationsSurviveHeaderVotes() throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("Gestures require iOS 27") }
        try setStoryActionSnapshotHeld(false)
        addTeardownBlock { try self.setStoryActionSnapshotHeld(false) }
        let app = configuredApplication()
        app.launchArguments += [
            "-tabBarMinimizePreference", "never",
            "-swipe.stories.left.short", "save", "-swipe.stories.left.long", "hide"
        ]
        app.launch()
        try signInToLocalLobstersIfNeeded(app)
        let storyID = try localStoryID()
        try openLocalStory(storyID, in: app)
        let votes = app.buttons.matching(identifier: "story-vote-\(storyID)")
        func headerVote() -> XCUIElement {
            votes.allElementsBoundByIndex.first { $0.isHittable && $0.isEnabled } ?? votes.firstMatch
        }
        func waitForHeader(upvoted: Bool? = nil) {
            let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                let vote = headerVote()
                return vote.isHittable && vote.isEnabled &&
                    (upvoted == nil || vote.label == (upvoted == true ? "Remove upvote" : "Upvote"))
            }, object: app)
            XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 30), .completed)
        }
        waitForHeader()
        let initialUpvoted = headerVote().label == "Remove upvote"
        let headers = app.descendants(matching: .any).matching(identifier: "story-title-\(storyID)")
        let header = headers.allElementsBoundByIndex.first { $0.isHittable } ?? headers.firstMatch
        let save = app.buttons["swipe-save"]
        let hide = app.buttons["swipe-hide"]
        func revealActions() {
            // Native swipe presentations can retain disabled buttons if opened
            // before an asynchronous action finishes. Reopen once it settles.
            for _ in 0..<8 {
                swipeGesturePreview(header, from: 0.95, to: 0.4, in: app)
                XCTAssertTrue(save.waitForExistence(timeout: 5))
                if save.isEnabled { return }
                app.staticTexts["No comments"].tap()
            }
            XCTAssertTrue(save.isEnabled)
        }
        revealActions()
        let initialSaved = save.label == "Unsave"
        let initialHidden = hide.label == "Unhide"
        save.tap()
        revealActions()
        XCTAssertEqual(save.label, initialSaved ? "Save" : "Unsave")
        app.staticTexts["No comments"].tap()
        headerVote().tap()
        waitForHeader(upvoted: !initialUpvoted)
        revealActions()
        let savedAfterVote = save.label
        captureGesture("Confirmed save after header vote", in: app)

        hide.tap()
        revealActions()
        XCTAssertEqual(hide.label, initialHidden ? "Hide" : "Unhide")
        app.staticTexts["No comments"].tap()
        headerVote().tap()
        waitForHeader(upvoted: initialUpvoted)
        revealActions()
        let savedAfterSecondVote = save.label
        let hiddenAfterSecondVote = hide.label
        captureGesture("Confirmed save and hide after header vote", in: app)

        // Restore the real account state before reporting any label mismatch.
        hide.tap()
        revealActions()
        save.tap()
        revealActions()
        XCTAssertEqual(save.label, initialSaved ? "Unsave" : "Save")
        XCTAssertEqual(hide.label, initialHidden ? "Unhide" : "Hide")
        XCTAssertEqual(savedAfterVote, initialSaved ? "Save" : "Unsave")
        XCTAssertEqual(savedAfterSecondVote, initialSaved ? "Save" : "Unsave")
        XCTAssertEqual(hiddenAfterSecondVote, initialHidden ? "Hide" : "Unhide")
        XCTAssertFalse(app.alerts["Error!"].exists)
    }

    private func setStoryActionSnapshotHeld(_ held: Bool, failRequests: Bool = false) throws {
        let url = try XCTUnwrap(URL(string: "/_claw_test/story_action_snapshot", relativeTo: localBaseURL()))
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("held=\(held)&fail_requests=\(failRequests)&story_id=\(try localStoryID())".utf8)
        let completed = expectation(description: "Configure the local story action snapshot")
        URLSession.shared.dataTask(with: request) { _, response, error in
            XCTAssertNil(error)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
            completed.fulfill()
        }.resume()
        wait(for: [completed], timeout: 10)
    }

    private func waitForFailedStoryActionRefresh() async throws {
        struct Observation: Decodable { let failed: Bool }
        let url = try XCTUnwrap(URL(string: "/_claw_test/story_action_snapshot", relativeTo: localBaseURL()))
        let request = URLRequest(url: url, timeoutInterval: 5)
        for _ in 0..<50 {
            let (data, response) = try await URLSession.shared.data(for: request)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
            if try JSONDecoder().decode(Observation.self, from: data).failed { return }
            try await Task.sleep(for: .milliseconds(200))
        }
        XCTFail("The local fixture did not receive a failing native story refresh")
    }

    func testStorySwipeShareAndAccountActions() throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("Gestures require iOS 27") }
        let app = configuredApplication()
        app.launchArguments += [
            "-swipe.stories.right.short", "vote", "-swipe.stories.right.long", "shareLobsters",
            "-swipe.stories.left.short", "save", "-swipe.stories.left.long", "hide"
        ]
        app.launchArguments += ["-tabBarMinimizePreference", "never"]
        app.launch()
        try signInToLocalLobstersIfNeeded(app)
        let storyID = try localStoryID()
        try openLocalStory(storyID, in: app)
        let header = app.descendants(matching: .any)["story-title-\(storyID)"]
        XCTAssertTrue(header.waitForExistence(timeout: 20))
        // A partial swipe exposes both actions without activating the full-swipe share.
        header.coordinate(withNormalizedOffset: CGVector(dx: 0.1, dy: 0.5)).press(forDuration: 0.1,
            thenDragTo: header.coordinate(withNormalizedOffset: CGVector(dx: 0.65, dy: 0.5)))
        let vote = app.buttons["swipe-vote"]
        XCTAssertTrue(vote.waitForExistence(timeout: 5))
        captureGesture("Story right swipe", in: app)
        vote.tap()
        XCTAssertTrue(header.waitForExistence(timeout: 10))
        header.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.5)).press(forDuration: 0.1,
            thenDragTo: header.coordinate(withNormalizedOffset: CGVector(dx: 0.4, dy: 0.5)))
        let save = app.buttons["swipe-save"]
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        captureGesture("Story left swipe", in: app)
        save.tap()
        XCTAssertFalse(app.alerts["Error!"].waitForExistence(timeout: 2))
        app.staticTexts["No comments"].tap()
        swipeGesturePreview(header, from: 0.05, to: 0.95, in: app)
        XCTAssertTrue(shareCopyAction(in: app).waitForExistence(timeout: 15),
            "Full swipe did not present sharing: \(app.debugDescription)")
    }

    func testCommentSwipeReplyUsesExistingComposer() throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("Gestures require iOS 27") }
        let app = configuredApplication()
        app.launchArguments += [
            "-tabBarMinimizePreference", "never",
            "-swipe.comments.left.short", "reply", "-swipe.comments.left.long", "none"
        ]
        app.launch()
        try signInToLocalLobstersIfNeeded(app)
        selectTab("Newest", in: app)
        let fixture = app.staticTexts["Claw Parser Compatibility Fixture"]
        for _ in 0..<8 where !fixture.isHittable { app.swipeUp() }
        XCTAssertTrue(fixture.waitForExistence(timeout: 10))
        fixture.tap()
        let body = app.textViews.matching(NSPredicate(format: "value CONTAINS %@", "Parser parent")).firstMatch
        XCTAssertTrue(body.waitForExistence(timeout: 15))
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'toggle-comment-'")).firstMatch
        swipeComment(row, from: 0.95, to: 0.45, in: app)
        let reply = app.buttons["swipe-reply"]
        XCTAssertTrue(reply.waitForExistence(timeout: 5))
        captureGesture("Comment reply swipe", in: app)
        reply.tap()
        XCTAssertTrue(app.navigationBars["Reply to ~System"].waitForExistence(timeout: 5))
        captureGesture("Comment reply composer from swipe", in: app)
    }

    func testCommentSwipeCollapseShareAndReply() throws {
        guard #available(iOS 27.0, *) else { throw XCTSkip("Gestures require iOS 27") }
        let app = configuredApplication()
        app.launchArguments += [
            "-swipe.comments.right.short", "collapse", "-swipe.comments.right.long", "shareComment",
            "-swipe.comments.left.short", "reply", "-swipe.comments.left.long", "none"
        ]
        app.launchArguments += ["-tabBarMinimizePreference", "never"]
        app.launch()
        try signInToLocalLobstersIfNeeded(app)
        selectTab("Newest", in: app)
        let fixture = app.staticTexts["Claw Parser Compatibility Fixture"]
        for _ in 0..<8 where !fixture.isHittable { app.swipeUp() }
        XCTAssertTrue(fixture.waitForExistence(timeout: 10))
        fixture.tap()
        let body = app.textViews.matching(NSPredicate(format: "value CONTAINS %@", "Parser parent")).firstMatch
        XCTAssertTrue(body.waitForExistence(timeout: 15))
        let row = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'toggle-comment-'")).firstMatch
        swipeComment(row, from: 0.05, to: 0.6, in: app)
        let collapse = app.buttons["swipe-collapse"]
        XCTAssertTrue(collapse.waitForExistence(timeout: 5))
        captureGesture("Comment right swipe", in: app)
        collapse.tap()
        XCTAssertFalse(body.exists)
        swipeComment(row, from: 0.05, to: 0.6, in: app)
        app.buttons["swipe-collapse"].tap()
        XCTAssertTrue(body.waitForExistence(timeout: 5))
        swipeComment(row, from: 0.05, to: 0.95, in: app)
        let closeShare = app.buttons["Close"]
        XCTAssertTrue(shareCopyAction(in: app).waitForExistence(timeout: 15), app.debugDescription)
        XCTAssertTrue(closeShare.exists)
        captureGesture("Comment full swipe sharing", in: app)
        closeShare.tap()
        XCTAssertTrue(body.waitForExistence(timeout: 5))
        swipeComment(row, from: 0.95, to: 0.45, in: app)
        let reply = app.buttons["swipe-reply"]
        XCTAssertTrue(reply.waitForExistence(timeout: 5))
        reply.tap()
        XCTAssertTrue(app.navigationBars["Reply to ~System"].waitForExistence(timeout: 5))
        captureGesture("Comment reply from swipe", in: app)
    }

    private func swipeComment(_ row: XCUIElement, from start: CGFloat, to end: CGFloat, in app: XCUIApplication) {
        // Anchor to the comment's collapse control and drag across the full
        // scroll width, independent of the control's small touch target.
        let scroll = app.scrollViews.firstMatch.frame
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let y = row.frame.midY
        origin.withOffset(CGVector(dx: scroll.minX + scroll.width * start, dy: y)).press(forDuration: 0.1,
            thenDragTo: origin.withOffset(CGVector(dx: scroll.minX + scroll.width * end, dy: y)))
    }

    private func captureGesture(_ name: String, in app: XCUIApplication) {
        let capture = XCTAttachment(screenshot: app.screenshot())
        capture.name = name
        capture.lifetime = .keepAlways
        add(capture)
    }

    private func shareCopyAction(in app: XCUIApplication) -> XCUIElement {
        // The system share sheet exposes Copy as a cell on some iOS releases.
        app.descendants(matching: .any).matching(NSPredicate(format: "label == 'Copy'")).firstMatch
    }

    private func scrollToStory(_ story: XCUIElement, in app: XCUIApplication,
                               scrollView: XCUIElement? = nil) {
        let scroll = scrollView ?? app.scrollViews.firstMatch
        XCTAssertTrue(scroll.waitForExistence(timeout: 5))
        // A hittable title can still sit behind the floating tab bar or at the
        // edge of a lazy row. Keep gesture targets in the middle of the viewport.
        var previousFrame: CGRect?
        for _ in 0..<20 {
            let viewport = scroll.frame.intersection(app.frame)
            let safeTop = viewport.minY + viewport.height * 0.2
            let safeBottom = viewport.minY + viewport.height * 0.65
            var scrollDown = false
            if story.exists {
                let frame = story.frame
                if story.isHittable && frame.midY >= safeTop && frame.midY <= safeBottom { return }
                // The final row cannot be centered when there is no content
                // below it. Do not keep swiping at an already-reached boundary.
                if story.isHittable, let previousFrame,
                   abs(frame.midY - previousFrame.midY) < 4 { return }
                previousFrame = frame
                scrollDown = frame.midY < safeTop
            }
            scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: scrollDown ? 0.35 : 0.7))
                .press(forDuration: 0.1, thenDragTo: scroll.coordinate(
                    withNormalizedOffset: CGVector(dx: 0.5, dy: scrollDown ? 0.65 : 0.4)))
        }
        XCTAssertTrue(story.isHittable, app.debugDescription)
    }

    func testCompactStorySelectionPreservesTagHistory() throws {
        try requireSplitNavigationFixture()
        try XCTSkipIf(
            ProcessInfo.processInfo.environment["CLAW_UI_TEST_EXPECT_SPLIT"] == "1",
            "Run this back-navigation check in a compact window."
        )
        let app = configuredApplication()
        app.launchArguments += ["-contentViewSelection", "Hottest"]
        app.launch()

        let tag = app.buttons["story-tag-split1-programming"].firstMatch
        XCTAssertTrue(tag.waitForExistence(timeout: 30))
        tag.tap()
        let filteredFeed = app.navigationBars["programming"]
        XCTAssertTrue(filteredFeed.waitForExistence(timeout: 10))
        let row = app.staticTexts["story-row-split1"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 15))
        row.tap()
        XCTAssertTrue(renderedText("Discussion for Reading stories side by side.", in: app).waitForExistence(timeout: 30))

        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(filteredFeed.waitForExistence(timeout: 10), "Back must restore the originating tag feed.")
        addScreenshot(named: "Back to the filtered story list")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["Hottest"].waitForExistence(timeout: 10))
    }

    func testTagNavigationKeepsStoriesInSplitDetail() throws {
        try requireSplitNavigationFixture()
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["CLAW_UI_TEST_EXPECT_SPLIT"] == "1",
            "Requires a sidebar beside the detail column."
        )
        let app = configuredApplication()
        app.launchArguments += ["-contentViewSelection", "Hottest"]
        app.launch()

        let row = app.staticTexts["story-row-split1"].firstMatch
        let otherRow = app.staticTexts["story-row-split2"].firstMatch
        let title = app.staticTexts["story-title-split1"].firstMatch
        let otherTitle = app.staticTexts["story-title-split2"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        XCTAssertTrue(title.waitForExistence(timeout: 20))
        XCTAssertTrue(renderedText("Discussion for Reading stories side by side.", in: app).waitForExistence(timeout: 30))
        XCTAssertTrue(row.isHittable)
        XCTAssertGreaterThan(title.frame.minX, row.frame.maxX, "Run this check with both split-view columns visible.")

        let detailTag = try XCTUnwrap(app.buttons.matching(identifier: "story-tag-split1-programming")
            .allElementsBoundByIndex.first { $0.isHittable && $0.frame.minX >= title.frame.minX })
        detailTag.tap()
        let filteredFeed = app.navigationBars["programming"].firstMatch
        XCTAssertTrue(filteredFeed.waitForExistence(timeout: 10))
        let filteredRows = NSPredicate { _, _ in
            app.staticTexts.matching(identifier: "story-row-split2").allElementsBoundByIndex.contains {
                $0.isHittable && $0.frame.midX >= filteredFeed.frame.minX && $0.frame.midX <= filteredFeed.frame.maxX
            }
        }
        let feedLoaded = expectation(for: filteredRows, evaluatedWith: app)
        wait(for: [feedLoaded], timeout: 30)
        addScreenshot(named: "Tag tapped from a discussion")
        XCTAssertTrue(title.exists, "Filtering the sidebar must preserve the open discussion.")
        XCTAssertLessThan(filteredFeed.frame.maxX, title.frame.minX)
        XCTAssertTrue(otherRow.waitForExistence(timeout: 15))
        otherRow.tap()
        XCTAssertTrue(otherTitle.waitForExistence(timeout: 20))
        XCTAssertTrue(renderedText("Discussion for Keeping your place as the window changes.", in: app).waitForExistence(timeout: 30))
        XCTAssertTrue(otherRow.isSelected)
        addScreenshot(named: "Story opened from a filtered sidebar")

        let repeatedTag = try XCTUnwrap(app.buttons.matching(identifier: "story-tag-split2-programming")
            .allElementsBoundByIndex.first { $0.isHittable && $0.frame.minX >= otherTitle.frame.minX })
        repeatedTag.tap()
        filteredFeed.buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Hottest"].waitForExistence(timeout: 10), "Tapping the same tag must not duplicate the sidebar route.")
        let sidebarTag = try XCTUnwrap(app.buttons.matching(identifier: "story-tag-split1-programming")
            .allElementsBoundByIndex.first { $0.isHittable && $0.frame.maxX < otherTitle.frame.minX })
        sidebarTag.tap()
        XCTAssertTrue(filteredFeed.waitForExistence(timeout: 10))
        XCTAssertTrue(otherTitle.exists)
        row.tap()
        XCTAssertTrue(title.waitForExistence(timeout: 20))
        XCTAssertTrue(renderedText("Discussion for Reading stories side by side.", in: app).waitForExistence(timeout: 30))
        addScreenshot(named: "Tag tapped from a sidebar row")
    }

    func testCompactStorySelectionFromDiscussionTag() throws {
        try requireSplitNavigationFixture()
        try XCTSkipIf(
            ProcessInfo.processInfo.environment["CLAW_UI_TEST_EXPECT_SPLIT"] == "1",
            "Run this back-navigation check in a compact window."
        )
        let app = configuredApplication()
        app.launchArguments += ["-contentViewSelection", "Hottest"]
        app.launch()
        let row = app.staticTexts["story-row-split1"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        let originalDiscussion = renderedText("Discussion for Reading stories side by side.", in: app)
        XCTAssertTrue(originalDiscussion.waitForExistence(timeout: 30))
        app.buttons["story-tag-split1-programming"].firstMatch.tap()
        let filteredFeed = app.navigationBars["programming"]
        XCTAssertTrue(filteredFeed.waitForExistence(timeout: 10))
        let otherRow = app.staticTexts["story-row-split2"].firstMatch
        XCTAssertTrue(otherRow.waitForExistence(timeout: 15))
        otherRow.tap()
        XCTAssertTrue(renderedText("Discussion for Keeping your place as the window changes.", in: app).waitForExistence(timeout: 30))
        addScreenshot(named: "Story opened from a discussion tag on a compact screen")
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(filteredFeed.waitForExistence(timeout: 10))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(originalDiscussion.waitForExistence(timeout: 10))
    }

    func testStoryDraftSurvivesSizeChanges() throws {
        try requireSplitNavigationFixture()
        try requireCompactRotation()
        let app = configuredApplication()
        app.launchArguments += ["-contentViewSelection", "Hottest"]
        app.launch()
        try signInToLocalLobstersIfNeeded(app)
        selectTab("Hottest", in: app)
        let row = app.staticTexts["story-row-split1"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        let addComment = app.buttons["Add Comment"]
        XCTAssertTrue(addComment.waitForExistence(timeout: 30))
        addComment.tap()
        let editor = app.textViews["Comment"]
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        editor.tap()
        let draft = "Unsent comment survives resizing"
        editor.typeText(draft)

        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            rotate(to: orientation, observing: editor)
            XCTAssertTrue(editor.waitForExistence(timeout: 5), "Resizing must keep the composer open.")
            XCTAssertTrue(editor.isHittable)
            XCTAssertEqual(editor.value as? String, draft)
            addScreenshot(named: "Draft retained in \(orientation == .portrait ? "portrait" : "landscape")")
        }
        app.buttons["Cancel"].tap()
        addComment.tap()
        XCTAssertTrue(editor.waitForExistence(timeout: 10))
        XCTAssertEqual(editor.value as? String, "", "A new composer must not reopen a discarded draft.")
        app.buttons["Cancel"].tap()
    }

    func testStoryProfileSurvivesSizeChanges() throws {
        try requireSplitNavigationFixture()
        try requireCompactRotation()
        let app = configuredApplication()
        app.launchArguments += ["-contentViewSelection", "Hottest"]
        app.launch()
        let row = app.staticTexts["story-row-split1"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        XCTAssertTrue(renderedText("Discussion for Reading stories side by side.", in: app).waitForExistence(timeout: 30))
        let title = app.staticTexts["story-title-split1"].firstMatch
        let detailMinimumX = title.frame.minX
        let authors = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'via System'"))
        let author = try XCTUnwrap(authors.allElementsBoundByIndex.first {
            $0.isHittable && $0.frame.minX >= detailMinimumX
        })
        author.tap()
        let profile = app.descendants(matching: .any)["user-activity-picker"].firstMatch
        XCTAssertTrue(profile.waitForExistence(timeout: 20))
        let profileName = app.staticTexts["user-profile-name"]
        XCTAssertTrue(profileName.waitForExistence(timeout: 30))

        for orientation in [UIDeviceOrientation.landscapeLeft, .portrait] {
            rotate(to: orientation, observing: profile)
            XCTAssertTrue(profile.waitForExistence(timeout: 5), "Resizing must preserve the pushed profile.")
            XCTAssertTrue(profileName.isHittable)
            addScreenshot(named: "Profile retained in \(orientation == .portrait ? "portrait" : "landscape")")
        }
        // Duo moves the detail toolbar outside its navigation bar.
        let back = app.buttons.matching(NSPredicate(
            format: "identifier == 'BackButton' OR identifier == 'Back'"
        )).firstMatch
        XCTAssertTrue(back.waitForExistence(timeout: 5))
        back.tap()
        XCTAssertTrue(title.waitForExistence(timeout: 10))
    }

    func testSplitProfileSheetPreservesDiscussionAndRoutesTag() throws {
        try requireSplitNavigationFixture()
        try XCTSkipUnless(ProcessInfo.processInfo.environment["CLAW_UI_TEST_EXPECT_SPLIT"] == "1",
                          "Requires a sidebar beside the detail column.")
        let app = configuredApplication()
        app.launchArguments += ["-contentViewSelection", "Hottest"]
        app.launch()
        let row = app.staticTexts["story-row-split1"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        let title = app.staticTexts["story-title-split1"].firstMatch
        let discussion = renderedText("Discussion for Reading stories side by side.", in: app)
        XCTAssertTrue(discussion.waitForExistence(timeout: 30))
        let detailMinimumX = title.frame.minX
        let originalFrame = title.frame
        let authors = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'via System'"))
        let sidebarAuthor = try XCTUnwrap(authors.allElementsBoundByIndex.first {
            $0.isHittable && $0.frame.maxX < detailMinimumX
        })
        sidebarAuthor.tap()
        let close = app.buttons["profile-sheet-close"]
        XCTAssertTrue(app.staticTexts["user-profile-name"].waitForExistence(timeout: 30))
        XCTAssertTrue(app.images["user-profile-avatar"].waitForExistence(timeout: 30))
        addScreenshot(named: "Profile opened from the sidebar")
        XCTAssertTrue(close.isHittable, "A split-view profile must be a dismissible sheet.")
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 10))
        XCTAssertTrue(title.isHittable)
        XCTAssertTrue(row.isSelected)
        XCTAssertEqual(title.frame.minY, originalFrame.minY, accuracy: 1)

        let detailAuthor = try XCTUnwrap(authors.allElementsBoundByIndex.first {
            $0.isHittable && $0.frame.minX >= detailMinimumX
        })
        detailAuthor.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 15))
        addScreenshot(named: "Profile opened from a discussion")
        let tag = app.descendants(matching: .any)["profile-tag-programming"].firstMatch
        reveal(tag, in: app)
        tag.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 10))
        XCTAssertTrue(app.navigationBars["programming"].waitForExistence(timeout: 10))
        XCTAssertTrue(discussion.isHittable, "A profile tag must preserve the open discussion.")
        let otherRow = app.staticTexts["story-row-split2"].firstMatch
        XCTAssertTrue(otherRow.waitForExistence(timeout: 30))
        otherRow.tap()
        XCTAssertTrue(renderedText("Discussion for Keeping your place as the window changes.", in: app)
            .waitForExistence(timeout: 30))
        XCTAssertTrue(otherRow.isSelected)
        addScreenshot(named: "Profile tag dismissed the sheet and opened a sidebar story")

        let commentAuthor = app.descendants(matching: .any).matching(NSPredicate(
            format: "identifier BEGINSWITH 'comment-author-'"
        )).firstMatch
        XCTAssertTrue(commentAuthor.isHittable)
        commentAuthor.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 15))
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 10))
        XCTAssertTrue(otherRow.isSelected)
    }

    func testSplitProfileSheetAvatarCollapsesWhileScrolling() throws {
        try requireSplitNavigationFixture()
        try XCTSkipUnless(ProcessInfo.processInfo.environment["CLAW_UI_TEST_EXPECT_SPLIT"] == "1",
                          "Requires a sidebar beside the detail column.")
        let app = configuredApplication()
        app.launchArguments += ["-contentViewSelection", "Hottest"]
        app.launch()
        let row = app.staticTexts["story-row-split1"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        let discussion = app.staticTexts["story-title-split1"].firstMatch
        XCTAssertTrue(discussion.waitForExistence(timeout: 30))
        let authors = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'via System'"))
        let sidebarAuthor = try XCTUnwrap(authors.allElementsBoundByIndex.first {
            $0.isHittable && $0.frame.maxX < discussion.frame.minX
        })
        sidebarAuthor.tap()
        let close = app.buttons["profile-sheet-close"]
        XCTAssertTrue(close.waitForExistence(timeout: 15))
        XCTAssertTrue(app.images["user-profile-avatar"].waitForExistence(timeout: 30))
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 10))
        let detailAuthor = try XCTUnwrap(authors.allElementsBoundByIndex.first {
            $0.isHittable && $0.frame.minX >= discussion.frame.minX
        })
        detailAuthor.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 15))
        let avatar = app.images["user-profile-avatar"]
        XCTAssertTrue(avatar.waitForExistence(timeout: 30))
        let expandedWidth = avatar.frame.width
        let scrollView = app.scrollViews["user-profile-scroll"]
        XCTAssertTrue(scrollView.exists)
        addScreenshot(named: "Profile sheet avatar expanded")
        let start = scrollView.coordinate(withNormalizedOffset: CGVector(dx: 0.6, dy: 0.65))
        start.press(forDuration: 0.1,
                    thenDragTo: start.withOffset(CGVector(dx: 0, dy: -30)),
                    withVelocity: XCUIGestureVelocity(rawValue: 60),
                    thenHoldForDuration: 1)
        addScreenshot(named: "Profile sheet avatar after a short scroll")
        XCTAssertLessThan(avatar.frame.width, expandedWidth)
        XCTAssertGreaterThan(avatar.frame.width, 35)
        scrollView.swipeUp()
        scrollView.swipeUp()
        let name = app.navigationBars["System"].staticTexts["user-profile-name"]
        XCTAssertTrue(name.exists)
        XCTAssertLessThan(avatar.frame.width, 35)
        XCTAssertEqual(avatar.frame.midY, name.frame.midY, accuracy: 2)
        XCTAssertLessThan(avatar.frame.maxX, name.frame.minX)
        addScreenshot(named: "Profile sheet avatar collapsed into the navigation bar")
        for _ in 0..<6 where avatar.frame.width < expandedWidth - 2 {
            scrollView.swipeDown(velocity: .fast)
        }
        XCTAssertEqual(avatar.frame.width, expandedWidth, accuracy: 2)
        addScreenshot(named: "Profile sheet avatar expanded after returning to the top")
    }

    func testSplitProfileSheetOpensStoriesAndComments() throws {
        try requireSplitNavigationFixture()
        try XCTSkipUnless(ProcessInfo.processInfo.environment["CLAW_UI_TEST_EXPECT_SPLIT"] == "1",
                          "Requires a sidebar beside the detail column.")
        let app = configuredApplication()
        app.launchArguments += ["-contentViewSelection", "Hottest"]
        app.launch()
        let row = app.staticTexts["story-row-split1"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        let author = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'via System'")).firstMatch
        XCTAssertTrue(author.isHittable)
        author.tap()
        let close = app.buttons["profile-sheet-close"]
        XCTAssertTrue(close.waitForExistence(timeout: 15))
        let profileStory = app.staticTexts["story-row-split2"].firstMatch
        reveal(profileStory, in: app)
        addScreenshot(named: "Story activity inside a profile sheet")
        profileStory.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 10))
        let otherTitle = app.staticTexts["story-title-split2"].firstMatch
        XCTAssertTrue(otherTitle.waitForExistence(timeout: 30))
        XCTAssertTrue(renderedText("Discussion for Keeping your place as the window changes.", in: app)
            .waitForExistence(timeout: 30))
        XCTAssertTrue(app.staticTexts["story-row-split2"].firstMatch.isSelected)
        addScreenshot(named: "Profile story opened in the split detail")

        let detailAuthor = try XCTUnwrap(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'via System'"))
            .allElementsBoundByIndex.first { $0.isHittable && $0.frame.minX >= otherTitle.frame.minX })
        detailAuthor.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 15))
        let picker = app.segmentedControls["user-activity-picker"]
        reveal(picker, in: app)
        picker.buttons["Comments"].tap()
        let comment = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'profile-comment-' AND label CONTAINS 'Reading stories side by side'"
        )).firstMatch
        reveal(comment, in: app)
        addScreenshot(named: "Comment activity inside a profile sheet")
        comment.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 10))
        XCTAssertTrue(renderedText("Discussion for Reading stories side by side.", in: app)
            .waitForExistence(timeout: 30))
        XCTAssertTrue(app.staticTexts["Linked comment"].exists)
        XCTAssertFalse(otherTitle.exists)
        XCTAssertFalse(app.staticTexts["story-row-split2"].firstMatch.isSelected)
        addScreenshot(named: "Profile comment opened in the split detail")
        row.tap()
        XCTAssertTrue(app.staticTexts["story-title-split1"].firstMatch.waitForExistence(timeout: 30))
        XCTAssertTrue(row.isSelected)
        XCTAssertFalse(app.staticTexts["Linked comment"].exists)
    }

    func testCompactProfileNavigationKeepsBackHistory() throws {
        try requireSplitNavigationFixture()
        try XCTSkipIf(ProcessInfo.processInfo.environment["CLAW_UI_TEST_EXPECT_SPLIT"] == "1",
                      "Run this navigation check in a compact window.")
        let app = configuredApplication()
        app.launchArguments += ["-contentViewSelection", "Hottest"]
        app.launch()
        let row = app.staticTexts["story-row-split1"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        XCTAssertTrue(renderedText("Discussion for Reading stories side by side.", in: app)
            .waitForExistence(timeout: 30))
        app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'via System'")).firstMatch.tap()
        XCTAssertTrue(app.staticTexts["user-profile-name"].waitForExistence(timeout: 30))
        XCTAssertFalse(app.buttons["profile-sheet-close"].exists)
        XCTAssertTrue(app.images["user-profile-avatar"].waitForExistence(timeout: 30))
        let tag = app.descendants(matching: .any)["profile-tag-programming"].firstMatch
        reveal(tag, in: app)
        tag.tap()
        XCTAssertTrue(app.navigationBars["programming"].waitForExistence(timeout: 10))
        let otherRow = app.staticTexts["story-row-split2"].firstMatch
        XCTAssertTrue(otherRow.waitForExistence(timeout: 30))
        otherRow.tap()
        XCTAssertTrue(renderedText("Discussion for Keeping your place as the window changes.", in: app)
            .waitForExistence(timeout: 30))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.navigationBars["programming"].waitForExistence(timeout: 10))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertTrue(app.staticTexts["user-profile-name"].waitForExistence(timeout: 10))
        addScreenshot(named: "Compact profile retains push navigation and Back history")
    }

    func testStorySelectionDismissesContinuedThreads() throws {
        try requireSplitNavigationFixture()
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["CLAW_UI_TEST_EXPECT_SPLIT"] == "1",
            "Requires a sidebar beside the detail column."
        )
        let app = configuredApplication()
        app.launchArguments += ["-contentViewSelection", "Hottest"]
        app.launch()
        let originalRow = app.staticTexts["story-row-split3"].firstMatch
        XCTAssertTrue(originalRow.waitForExistence(timeout: 30))
        originalRow.tap()
        let originalTitle = app.staticTexts["story-title-split3"].firstMatch
        XCTAssertTrue(originalTitle.waitForExistence(timeout: 20))
        XCTAssertTrue(renderedText("Continued discussion depth 0.", in: app).waitForExistence(timeout: 30))
        let detailMinimumX = originalTitle.frame.minX
        let sidebarMaximumX = originalRow.frame.maxX

        for storyID in ["split3", "split2"] {
            let continuations = app.buttons.matching(NSPredicate(
                format: "identifier BEGINSWITH 'continue-thread-sdep'"
            ))
            let detailScroll = try XCTUnwrap(app.scrollViews.allElementsBoundByIndex.first {
                $0.frame.minX > sidebarMaximumX && $0.frame.maxX > detailMinimumX
            })
            var continuation: XCUIElement?
            for _ in 0..<20 {
                continuation = continuations.allElementsBoundByIndex.first {
                    $0.isHittable && $0.frame.minX >= detailMinimumX
                }
                if continuation != nil { break }
                detailScroll.swipeUp()
            }
            try XCTUnwrap(continuation, "Could not reveal the continued thread").tap()
            XCTAssertTrue(app.navigationBars["Thread"].waitForExistence(timeout: 10))
            addScreenshot(named: "Continued thread before selecting \(storyID)")

            let row = try XCTUnwrap(app.staticTexts.matching(identifier: "story-row-\(storyID)")
                .allElementsBoundByIndex.first { $0.isHittable && $0.frame.maxX < detailMinimumX })
            row.tap()
            // Capture the settled mismatch on an unfixed build as well.
            let title = app.staticTexts["story-title-\(storyID)"].firstMatch
            let returned = title.waitForExistence(timeout: 10)
            addScreenshot(named: "Discussion after selecting \(storyID)")
            XCTAssertTrue(returned, "Story selection must dismiss a continued thread, including when reselecting the same story.")
            XCTAssertTrue(title.isHittable)
            XCTAssertFalse(app.navigationBars["Thread"].exists)
        }
        XCTAssertTrue(renderedText("Discussion for Keeping your place as the window changes.", in: app).waitForExistence(timeout: 30))
    }

    func testContinuedThreadUpdatesAfterVoting() throws {
        try requireSplitNavigationFixture()
        let app = configuredApplication()
        app.launchArguments += ["-contentViewSelection", "Hottest"]
        app.launch()
        try signInToLocalLobstersIfNeeded(app)
        selectTab("Hottest", in: app)
        let row = app.staticTexts["story-row-split3"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        row.tap()
        let title = app.staticTexts["story-title-split3"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 20))
        XCTAssertTrue(renderedText("Continued discussion depth 0.", in: app).waitForExistence(timeout: 30))

        let expectsSplit = ProcessInfo.processInfo.environment["CLAW_UI_TEST_EXPECT_SPLIT"] == "1"
        let detailScroll = try XCTUnwrap(app.scrollViews.allElementsBoundByIndex.first {
            !expectsSplit || $0.frame.minX > row.frame.maxX
        })
        let continuation = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'continue-thread-sdep'"
        )).firstMatch
        for _ in 0..<20 {
            if continuation.exists && continuation.isHittable { break }
            detailScroll.swipeUp()
        }
        XCTAssertTrue(continuation.isHittable)
        let commentID = String(continuation.identifier.dropFirst("continue-thread-".count))
        continuation.tap()
        XCTAssertTrue(app.navigationBars["Thread"].waitForExistence(timeout: 10))

        let vote = app.buttons["comment-vote-\(commentID)"].firstMatch
        XCTAssertTrue(vote.waitForExistence(timeout: 10))
        let originalLabel = vote.label
        XCTAssertTrue(["Upvote comment", "Remove comment upvote"].contains(originalLabel))
        let changedLabel = originalLabel == "Upvote comment" ? "Remove comment upvote" : "Upvote comment"
        addScreenshot(named: "Continued thread before voting")
        vote.tap()
        let changed = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@ AND enabled == true", changedLabel), object: vote
        )
        let result = XCTWaiter.wait(for: [changed], timeout: 30)
        addScreenshot(named: "Continued thread after voting")
        XCTAssertEqual(result, .completed, "The continued thread must reflect its updated vote.")

        // Undo the action and verify the same row updates in both directions.
        vote.tap()
        let restored = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@ AND enabled == true", originalLabel), object: vote
        )
        XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 30), .completed)
        XCTAssertTrue(app.navigationBars["Thread"].exists)
        addScreenshot(named: "Continued thread after undoing the vote")
    }

    private func requireCompactRotation() throws {
        try XCTSkipIf(
            ProcessInfo.processInfo.environment["CLAW_UI_TEST_EXPECT_SPLIT"] == "1",
            "Run rotation checks on a narrow phone; verify Duo size changes by folding its displays."
        )
    }

    private func requireSplitNavigationFixture() throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["RUN_SPLIT_NAVIGATION_UI_TESTS"] == "1",
            "Requires the disposable split navigation fixture."
        )
        _ = try localBaseURL()
    }

    private func rotate(to orientation: UIDeviceOrientation, observing content: XCUIElement) {
        // The Duo's application frame can describe its inactive display.
        // Observe the visible content that actually moves between layouts.
        let previousSize = content.frame.size
        XCUIDevice.shared.orientation = orientation
        let changedSize = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in
                !content.exists || content.frame.size != previousSize
            }, object: content
        )
        XCTAssertEqual(XCTWaiter.wait(for: [changedSize], timeout: 10), .completed)
    }

    func testStorySelectionEmptyAndLoading() throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["RUN_SPLIT_NAVIGATION_UI_TESTS"] == "1"
                && ProcessInfo.processInfo.environment["CLAW_UI_TEST_EXPECT_SPLIT"] == "1",
            "Requires a wide display and the disposable split navigation fixture."
        )
        try setSplitNavigationDelay(seconds: 20)
        defer { try? setSplitNavigationDelay(seconds: 0) }

        let app = configuredApplication()
        app.launchArguments += ["-contentViewSelection", "Hottest"]
        app.launch()
        let row = app.descendants(matching: .any)["story-row-split1"].firstMatch
        let empty = app.descendants(matching: .any)["story-selection-empty"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 30))
        XCTAssertTrue(empty.waitForExistence(timeout: 10))
        XCTAssertGreaterThan(empty.frame.minX, row.frame.maxX)
        assertAvoidsDivision(list: row, detail: empty)
        addScreenshot(named: "No story selected")

        row.tap()
        let title = app.descendants(matching: .any)["story-title-split1"].firstMatch
        let loading = app.descendants(matching: .any)["story-comments-loading"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 10))
        XCTAssertTrue(loading.waitForExistence(timeout: 5))
        XCTAssertFalse(empty.exists)
        XCTAssertTrue(row.isHittable)
        assertAvoidsDivision(list: row, detail: title)
        assertAvoidsDivision(list: row, detail: loading)
        addScreenshot(named: "Loading discussion")

        XCTAssertTrue(renderedText("Discussion for Reading stories side by side.", in: app).waitForExistence(timeout: 60))
        XCTAssertFalse(loading.exists)
        addScreenshot(named: "Loaded discussion")
    }

    private func assertAvoidsDivision(list: XCUIElement, detail: XCUIElement) {
        let environment = ProcessInfo.processInfo.environment
        guard let minimum = environment["CLAW_UI_TEST_DIVISION_MIN_X"].flatMap(Double.init),
              let maximum = environment["CLAW_UI_TEST_DIVISION_MAX_X"].flatMap(Double.init) else { return }
        XCTAssertLessThanOrEqual(list.frame.maxX, minimum + 1)
        XCTAssertGreaterThanOrEqual(detail.frame.minX, maximum - 1)
    }

    private func addScreenshot(named name: String) {
        let capture = XCTAttachment(screenshot: XCUIApplication().screenshot())
        capture.name = name
        capture.lifetime = .keepAlways
        add(capture)
    }

    private func setSplitNavigationDelay(seconds: Int) throws {
        let url = try XCTUnwrap(URL(string: "/_claw_test/split_navigation_delay", relativeTo: localBaseURL()))
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("seconds=\(seconds)".utf8)
        let completed = expectation(description: "Set local story response delay")
        URLSession.shared.dataTask(with: request) { _, response, error in
            XCTAssertNil(error)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
            completed.fulfill()
        }.resume()
        wait(for: [completed], timeout: 30)
    }

    func testStorySelectionHighlightMatchesLayout() throws {
        try requireSplitNavigationFixture()
        let app = configuredApplication()
        app.launchArguments += ["-contentViewSelection", "Hottest"]
        let expectsSplit = ProcessInfo.processInfo.environment["CLAW_UI_TEST_EXPECT_SPLIT"] == "1"
        // Keep the configured split layout. Rotating a book-mode Duo can turn
        // its side-by-side regions into a narrow column and invalidate this expectation.
        let row = app.staticTexts["story-row-split1"].firstMatch
        let otherRow = app.staticTexts["story-row-split2"].firstMatch
        let detail = app.staticTexts["story-title-split1"].firstMatch
        for tab in ["Hottest", "Newest", "Tags"] {
            app.launch()
            selectTab(tab, in: app)
            XCTAssertTrue(app.scrollViews.firstMatch.waitForExistence(timeout: 30))
            scroll(app.scrollViews.firstMatch, untilHittable: row)
            XCTAssertTrue(row.exists)
            row.tap()
            XCTAssertTrue(detail.waitForExistence(timeout: 20))
            XCTAssertTrue(renderedText("Discussion for Reading stories side by side.", in: app).waitForExistence(timeout: 30))
            if expectsSplit {
                XCTAssertTrue(row.isHittable)
                XCTAssertGreaterThan(detail.frame.minX, row.frame.maxX)
            } else {
                app.navigationBars.buttons.element(boundBy: 0).tap()
                XCTAssertTrue(row.waitForExistence(timeout: 5))
            }
            XCTAssertEqual(row.isSelected, expectsSplit)
            XCTAssertFalse(otherRow.isSelected)
            addScreenshot(named: "Story selection - \(tab)")
            app.terminate()
        }
    }

    func testStoryShareToolbarUsesVerticalBar() throws {
        try requireSplitNavigationFixture()
        let app = configuredApplication()
        app.launchArguments += ["-contentViewSelection", "Hottest"]
        let expectsShare = ProcessInfo.processInfo.environment["CLAW_UI_TEST_EXPECT_STORY_SHARE"] == "1"
        let expectsSplit = ProcessInfo.processInfo.environment["CLAW_UI_TEST_EXPECT_SPLIT"] == "1"
        app.launch()
        for storyID in ["split1", "share1"] {
            let row = app.staticTexts["story-row-\(storyID)"].firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 30))
            app.buttons["story-row-\(storyID)"].firstMatch.tap()
            let title = app.descendants(matching: .any)["story-title-\(storyID)"].firstMatch
            XCTAssertTrue(title.waitForExistence(timeout: 20))
            let discussion = storyID == "split1" ? "Reading stories side by side" : "Sharing a linked story"
            XCTAssertTrue(renderedText("Discussion for \(discussion).", in: app).waitForExistence(timeout: 30))
            let share = app.buttons["story-share-\(storyID)"].firstMatch
            XCTAssertEqual(share.waitForExistence(timeout: 3), expectsShare)
            if storyID == "share1" {
                XCTAssertFalse(app.buttons["story-share-split1"].exists)
            }
            addScreenshot(named: "Story share toolbar - \(storyID)")
            if expectsShare {
                share.tap()
                if storyID == "share1" {
                    XCTAssertTrue(app.buttons["Lobsters URL"].waitForExistence(timeout: 5))
                    XCTAssertTrue(app.buttons["Story URL"].exists)
                    XCTAssertTrue(app.buttons["Story Cache URL"].exists)
                    addScreenshot(named: "Story share menu")
                    app.buttons["Lobsters URL"].tap()
                }
                let copy = app.cells.matching(NSPredicate(format: "label == 'Copy'")).firstMatch
                XCTAssertTrue(copy.waitForExistence(timeout: 10), app.debugDescription)
                XCTAssertEqual(app.otherElements["LP.CaptionBar.BottomCaption"].label, "localhost")
                copy.tap()
                XCTAssertTrue(copy.waitForNonExistence(timeout: 10))
            }
            if !expectsSplit {
                app.navigationBars.buttons.element(boundBy: 0).tap()
            }
        }
    }

    func testStoryListSelectionAcrossTabsAndSizes() throws {
        try XCTSkipUnless(
            ProcessInfo.processInfo.environment["RUN_SPLIT_NAVIGATION_UI_TESTS"] == "1",
            "Requires the disposable split navigation fixture."
        )
        _ = try localBaseURL()
        let app = configuredApplication()
        app.launchArguments += ["-contentViewSelection", "Hottest"]
        app.launch()
        let expectsSplit = ProcessInfo.processInfo.environment["CLAW_UI_TEST_EXPECT_SPLIT"] == "1"
        // The Duo's inner display is landscape when the physical device reports portrait.
        if expectsSplit && app.frame.width < app.frame.height {
            XCUIDevice.shared.orientation = .landscapeLeft
        }
        let wideOrientation = XCUIDevice.shared.orientation
        let firstTitle = "Reading stories side by side"
        let secondTitle = "Keeping your place as the window changes"
        let firstRow = app.descendants(matching: .any)["story-row-split1"].firstMatch
        let secondRow = app.descendants(matching: .any)["story-row-split2"].firstMatch
        let firstDetail = app.descendants(matching: .any)["story-title-split1"].firstMatch
        let secondDetail = app.descendants(matching: .any)["story-title-split2"].firstMatch

        for tab in ["Hottest", "Newest", "Tags"] {
            selectTab(tab, in: app)
            XCTAssertTrue(firstRow.waitForExistence(timeout: 30))
            firstRow.tap()
            XCTAssertTrue(firstDetail.waitForExistence(timeout: 20))
            XCTAssertTrue(renderedText("Discussion for \(firstTitle).", in: app).waitForExistence(timeout: 60))

            if expectsSplit {
                XCTAssertTrue(secondRow.isHittable, "The list must remain available beside the discussion.")
                XCTAssertGreaterThan(firstDetail.frame.minX, firstRow.frame.maxX)
            } else {
                let duoBack = app.buttons["BackButton"].firstMatch
                let nativeBack = app.buttons["Back"].firstMatch
                let back = duoBack.exists ? duoBack : (nativeBack.exists ? nativeBack : app.navigationBars.buttons.element(boundBy: 0))
                XCTAssertTrue(back.isHittable)
                back.tap()
                XCTAssertTrue(secondRow.waitForExistence(timeout: 5))
            }

            // Comment-count taps must select the same detail column as title taps.
            let replacementID = tab == "Newest" ? "split1" : "split2"
            let replacementDetail = tab == "Newest" ? firstDetail : secondDetail
            let replacementTitle = tab == "Newest" ? firstTitle : secondTitle
            // SwiftUI propagates the row identifier to its comment-count button.
            app.buttons["story-row-\(replacementID)"].tap()
            XCTAssertTrue(replacementDetail.waitForExistence(timeout: 20))
            if tab != "Newest" { XCTAssertFalse(firstDetail.exists) }
            XCTAssertTrue(renderedText("Discussion for \(replacementTitle).", in: app).waitForExistence(timeout: 60))

            if expectsSplit {
                app.buttons["Hide Sidebar"].tap()
                XCTAssertTrue(replacementDetail.waitForExistence(timeout: 5))
                XCTAssertFalse(firstRow.isHittable)
                app.buttons["Show Sidebar"].tap()
                XCTAssertTrue(firstRow.isHittable)

                XCUIDevice.shared.orientation = wideOrientation == .portrait ? .landscapeLeft : .portrait
                XCTAssertTrue(replacementDetail.waitForExistence(timeout: 5))
                XCUIDevice.shared.orientation = wideOrientation
                XCTAssertTrue(replacementDetail.waitForExistence(timeout: 5))
                XCTAssertTrue(firstRow.isHittable)
            }

            let capture = XCTAttachment(screenshot: app.screenshot())
            capture.name = "Split navigation - \(tab)"
            capture.lifetime = .keepAlways
            add(capture)
        }

        // Switching tabs must restore each tab's discussion.
        selectTab("Hottest", in: app)
        XCTAssertTrue(secondDetail.waitForExistence(timeout: 5))
        selectTab("Newest", in: app)
        XCTAssertTrue(firstDetail.waitForExistence(timeout: 5))
    }

    func testOfflineBannerAcrossTabs() throws {
        let app = configuredApplication()
        app.launchArguments.append("--claw-ui-testing-offline")
        app.launch()
        for tab in ["Hottest", "Newest", "Tags", "Settings"] {
            selectTab(tab, in: app)
            let alert = app.alerts.firstMatch
            if alert.waitForExistence(timeout: 12) {
                alert.buttons.firstMatch.tap()
            }
            let banner = app.descendants(matching: .any)["offline-status-banner"].firstMatch
            XCTAssertTrue(banner.waitForExistence(timeout: 5))
            XCTAssertTrue(app.frame.intersects(banner.frame))
            let screenshot = XCTAttachment(screenshot: app.screenshot())
            screenshot.name = "Offline - \(tab)"
            screenshot.lifetime = .keepAlways
            add(screenshot)
        }
        app.terminate()

        let onlineApp = configuredApplication()
        onlineApp.launch()
        XCTAssertFalse(onlineApp.descendants(matching: .any)["offline-status-banner"].firstMatch.exists)
    }

    func testStoryPullToRefreshDisplaysUpdatedContent() throws {
        try setRefreshFixture(updated: false)
        let app = configuredApplication()
        try openLocalStory("rfrsh1", in: app)
        let title = app.descendants(matching: .any)["story-title-rfrsh1"]
        XCTAssertTrue(title.waitForExistence(timeout: 20))
        waitForLabel("Initial refresh fixture", on: title)
        // Exercise refreshing an already-open story after navigation settles;
        // pulling immediately can miss SwiftUI's refresh-cancellation behavior.
        sleep(3)

        try setRefreshFixture(updated: true)
        let scroll = app.scrollViews.containing(.any, identifier: "story-title-rfrsh1").firstMatch
        XCTAssertTrue(scroll.exists)
        scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.15)).press(
            forDuration: 0.1,
            thenDragTo: scroll.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.9))
        )

        // A disappearing spinner does not prove the request completed: a
        // cancelled refresh can leave the cached story visible without an alert.
        waitForLabel("Updated refresh fixture", on: title)
        XCTAssertFalse(app.alerts["Error!"].exists)
    }

    private func setRefreshFixture(updated: Bool) throws {
        let url = try XCTUnwrap(URL(string: "/_claw_test/story_refresh", relativeTo: localBaseURL()))
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("updated=\(updated)".utf8)
        let completed = expectation(description: "Update the local refresh fixture")
        URLSession.shared.dataTask(with: request) { _, response, error in
            XCTAssertNil(error)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
            completed.fulfill()
        }.resume()
        wait(for: [completed], timeout: 10)
    }

    func testStoryCanBeUpvotedThenUnvoted() throws {
        let app = configuredApplication()
        app.launch()

        try signInToLocalLobstersIfNeeded(app)
        app.terminate()

        let storyID = try localStoryID()
        try openLocalStory(storyID, in: app)
        let storyTitle = app.descendants(matching: .any)[
            "story-title-\(storyID)"
        ]
        XCTAssertTrue(
            storyTitle.waitForExistence(timeout: 20),
            "Opening the local vote fixture did not present its story."
        )
        XCTAssertEqual(storyTitle.label, voteFixtureTitle)

        let voteButton = app.buttons[storyVotePrefix + storyID]
        XCTAssertTrue(
            voteButton.waitForExistence(timeout: 20),
            "The story vote control did not load."
        )

        // A reused local test user may already have voted for this fixture.
        // Normalize it before testing the requested upvote -> unvote sequence.
        if voteButton.label == "Remove upvote" {
            voteButton.tap()
            waitForLabel("Upvote", on: voteButton)
        }

        XCTAssertEqual(voteButton.label, "Upvote")
        voteButton.tap()
        waitForLabel("Remove upvote", on: voteButton)

        voteButton.tap()
        waitForLabel("Upvote", on: voteButton)
    }

    func testStoryCanBeOpenedFromWidgetURL() throws {
        let app = configuredApplication()
        let storyID = try localStoryID()

        // open(_:) launches the target with its configured arguments and
        // environment while delivering the URL, matching a widget launch.
        try openLocalStory(storyID, in: app)

        // A linked story title is exposed as a button, while a text-only story
        // is exposed as static text, so match either accessibility element.
        let storyTitle = app.descendants(matching: .any)[
            "story-title-\(storyID)"
        ]
        XCTAssertTrue(
            storyTitle.waitForExistence(timeout: 20),
            "Opening the widget URL did not present the requested story."
        )
        XCTAssertEqual(storyTitle.label, voteFixtureTitle)
    }

    func testProfileTitleAndAvatarStaySeparateWhileScrolling() throws {
        try checkProfileTitleAndAvatarWhileScrolling(rightToLeft: false)
    }

    func testSettingsProfileAvatarCollapsesWhileScrolling() throws {
        _ = try localBaseURL()
        let app = configuredApplication()
        app.launchArguments += ["-contentViewSelection", "Settings"]
        app.launch()
        try signInToLocalLobstersIfNeeded(app)
        let account = app.buttons["lobsters-account-profile"]
        XCTAssertTrue(account.waitForExistence(timeout: 10))
        account.tap()

        let avatar = app.images["user-profile-avatar"]
        let name = app.staticTexts["user-profile-name"]
        XCTAssertTrue(avatar.waitForExistence(timeout: 30))
        XCTAssertTrue(name.waitForExistence(timeout: 10))
        let expandedWidth = avatar.frame.width
        addScreenshot(named: "Settings profile avatar expanded")
        XCTAssertGreaterThan(expandedWidth, 70)
        let scrollView = app.scrollViews["user-profile-scroll"]
        XCTAssertTrue(scrollView.exists)
        scrollView.swipeUp()
        scrollView.swipeUp()
        addScreenshot(named: "Settings profile avatar collapsed")
        XCTAssertTrue(name.exists, "The profile title must stay visible while scrolling.")
        XCTAssertLessThan(avatar.frame.width, 35)
        XCTAssertEqual(avatar.frame.midY, name.frame.midY, accuracy: 2)
        XCTAssertLessThan(avatar.frame.maxX, name.frame.minX)
        XCTAssertTrue(app.frame.contains(avatar.frame), "The avatar must stay inside the app window.")

        for _ in 0..<6 where avatar.frame.width < expandedWidth - 2 {
            scrollView.swipeDown(velocity: .fast)
        }
        addScreenshot(named: "Settings profile avatar returned to the top")
        XCTAssertEqual(avatar.frame.width, expandedWidth, accuracy: 2)
    }

    func testRightToLeftProfileTitleAndAvatarStaySeparateWhileScrolling() throws {
        try checkProfileTitleAndAvatarWhileScrolling(rightToLeft: true)
    }

    private func checkProfileTitleAndAvatarWhileScrolling(rightToLeft: Bool) throws {
        _ = try localBaseURL()
        addTeardownBlock { try self.setProfileResponseHeld(false) }
        try setProfileResponseHeld(true)
        let app = configuredApplication()
        app.launchArguments += ["-contentViewSelection", "Hottest"]
        if rightToLeft {
            app.launchArguments += [
                "-AppleTextDirection", "YES",
                "-NSForceRightToLeftWritingDirection", "YES"
            ]
        }
        app.launch()

        let byline = app.staticTexts.matching(NSPredicate(
            format: "label BEGINSWITH 'via test '"
        )).firstMatch
        XCTAssertTrue(byline.waitForExistence(timeout: 30))
        byline.tap()

        let bar = app.navigationBars["test"]
        let avatar = app.images["user-profile-avatar"]
        let name = bar.staticTexts["user-profile-name"]
        let loading = app.staticTexts["Loading profile"]
        XCTAssertTrue(loading.waitForExistence(timeout: 5))
        XCTAssertFalse(avatar.exists)
        XCTAssertTrue(name.waitForExistence(timeout: 5), "The username must be available while profile content loads.")
        let loadingTitleFrame = name.frame
        let loadingBarFrame = bar.frame
        XCTAssertTrue(loading.exists, "The first title frame must be captured before the profile response is released.")
        addScreenshot(named: "Profile title with the response held")
        try setProfileResponseHeld(false)
        XCTAssertTrue(avatar.waitForExistence(timeout: 20))
        XCTAssertTrue(loading.waitForNonExistence(timeout: 5))
        XCTAssertEqual(name.frame.midX, loadingTitleFrame.midX, accuracy: 1)
        XCTAssertEqual(name.frame.midY, loadingTitleFrame.midY, accuracy: 1)
        XCTAssertEqual(name.frame.width, loadingTitleFrame.width, accuracy: 1)
        XCTAssertEqual(name.frame.height, loadingTitleFrame.height, accuracy: 1)
        XCTAssertEqual(bar.frame.height, loadingBarFrame.height, accuracy: 1)
        let expandedWidth = avatar.frame.width
        // Duo's bar bounds include the side rail. Preserve the title's resting
        // position until the scrolling avatar needs room beside it.
        let expandedTitleCenterX = name.frame.midX
        let scrollView = app.scrollViews.firstMatch

        func checkTitle(_ state: String) {
            XCTAssertLessThan(bar.frame.height, 70, "Unexpected large title at \(state)")
            if avatar.frame.minY > bar.frame.maxY {
                XCTAssertEqual(
                    name.frame.midX, expandedTitleCenterX, accuracy: 1,
                    "The username moved before the avatar enters the bar at \(state)."
                )
            }
            XCTAssertFalse(
                avatar.frame.intersects(name.frame),
                "The avatar covers the username at \(state)."
            )
            let capture = XCTAttachment(screenshot: app.screenshot())
            capture.name = "Profile - \(state)"
            capture.lifetime = .keepAlways
            add(capture)
        }

        checkTitle("top")
        for step in 1...7 {
            let start = scrollView.coordinate(
                withNormalizedOffset: CGVector(dx: 0.6, dy: 0.65)
            )
            start.press(
                forDuration: 0.1,
                thenDragTo: start.withOffset(CGVector(dx: 0, dy: -30)),
                withVelocity: XCUIGestureVelocity(rawValue: 60),
                thenHoldForDuration: 1
            )
            checkTitle("partial scroll \(step)")
            if step == 1 {
                XCTAssertLessThan(avatar.frame.width, expandedWidth)
                XCTAssertGreaterThan(avatar.frame.width, 35)
            }
        }
        XCTAssertLessThan(avatar.frame.width, expandedWidth)

        // Keep checking after LazyVStack recycles the original avatar marker.
        scrollView.swipeUp()
        scrollView.swipeUp()
        XCTAssertTrue(avatar.exists)
        XCTAssertLessThan(avatar.frame.width, 35)
        checkTitle("collapsed")
        XCTAssertLessThan(avatar.frame.maxX, name.frame.minX)

        for _ in 0..<6 where avatar.frame.width < expandedWidth - 2 {
            scrollView.swipeDown(velocity: .fast)
        }
        XCTAssertEqual(avatar.frame.width, expandedWidth, accuracy: 2)
        checkTitle("returned to top")
    }

    private func setProfileResponseHeld(_ held: Bool) throws {
        let url = try XCTUnwrap(URL(string: "/_claw_test/profile_loading", relativeTo: localBaseURL()))
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("held=\(held)".utf8)
        let completed = expectation(description: "\(held ? "Hold" : "Release") local profile response")
        URLSession.shared.dataTask(with: request) { _, response, error in
            XCTAssertNil(error)
            XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 204)
            completed.fulfill()
        }.resume()
        wait(for: [completed], timeout: 30)
    }

    func testSignedInProfileShowsSubmittedStoryAndOpensIt() throws {
        let app = configuredApplication()
        app.launch()

        try signInToLocalLobstersIfNeeded(app)

        let profileLink = app.buttons["lobsters-account-profile"]
        XCTAssertTrue(
            profileLink.waitForExistence(timeout: 5),
            "The signed-in username was not available as a profile link."
        )
        profileLink.tap()

        XCTAssertTrue(
            app.navigationBars["test"].waitForExistence(timeout: 10),
            "Tapping the signed-in username did not open its profile."
        )

        let storyID = try localProfileStoryID()
        let storyIdentifier = "story-row-\(storyID)"
        let profileStory = app.staticTexts
            .matching(identifier: storyIdentifier)
            .matching(NSPredicate(format: "label == %@", profileFixtureTitle))
            .firstMatch

        let profileScrollView = app.scrollViews.firstMatch
        XCTAssertTrue(profileScrollView.waitForExistence(timeout: 5))
        let profileAvatar = app.descendants(matching: .any)[
            "user-profile-avatar"
        ]
        XCTAssertTrue(
            profileAvatar.waitForExistence(timeout: 5),
            "The user's profile avatar was not visible."
        )
        profileScrollView.swipeUp()
        profileScrollView.swipeUp()

        XCTAssertTrue(
            profileAvatar.waitForExistence(timeout: 5),
            "The user's avatar did not move into the title after scrolling."
        )
        XCTAssertLessThan(
            profileAvatar.frame.width,
            50,
            "The profile avatar did not shrink to its title size."
        )
        XCTAssertLessThan(
            profileAvatar.frame.midY,
            120,
            "The same profile avatar did not move into the navigation title."
        )

        scroll(profileScrollView, untilHittable: profileStory)
        XCTAssertTrue(
            profileStory.isHittable,
            "The signed-in user's submitted story was not visible."
        )
        XCTAssertTrue(
            profileAvatar.waitForExistence(timeout: 5),
            "The title avatar disappeared after its profile row was recycled."
        )
        XCTAssertLessThan(
            profileAvatar.frame.midY,
            120,
            "The title avatar left the navigation title after prolonged scrolling."
        )
        profileStory.tap()

        let loadedStory = app.descendants(matching: .any)[
            "story-title-\(storyID)"
        ]
        XCTAssertTrue(
            loadedStory.waitForExistence(timeout: 20),
            "Tapping the profile story did not load its local story page."
        )
        XCTAssertEqual(loadedStory.label, profileFixtureTitle)
        let profileBackButton = app.navigationBars.buttons["test"]
        let backButton = profileBackButton.exists
            ? profileBackButton
            : app.buttons["BackButton"]
        XCTAssertTrue(backButton.waitForExistence(timeout: 5))
        backButton.tap()
        XCTAssertTrue(app.navigationBars["test"].waitForExistence(timeout: 5))
    }

    private func revealInStoryFeed(_ element: XCUIElement, in app: XCUIApplication) {
        // Placeholder rows are disabled. Wait for real content before scrolling
        // since the lazy stack may not have created the target row yet.
        let loadedTag = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'story-tag-' AND enabled == true"
        )).firstMatch
        XCTAssertTrue(loadedTag.waitForExistence(timeout: 30))
        reveal(element, in: app)
    }

    func testFeedTagKeepsStoryShareMenu() throws {
        _ = try localBaseURL()
        let app = configuredApplication()
        app.launch()
        selectTab("Newest", in: app)
        revealInStoryFeed(app.buttons["story-tag-lnkusr-test"], in: app)
        assertStoryShareMenuOnTag(in: app)
    }

    func testHeaderTagKeepsStoryShareMenu() throws {
        let app = configuredApplication()
        try openLocalStory("lnkusr", in: app)
        XCTAssertTrue(app.buttons["Open story"].waitForExistence(timeout: 30))
        assertStoryShareMenuOnTag(in: app)
    }

    private func assertStoryShareMenuOnTag(in app: XCUIApplication) {
        // A long press on the bordered button should reach the parent story.
        let tag = app.buttons["story-tag-lnkusr-test"]
        XCTAssertTrue(tag.waitForExistence(timeout: 30))
        tag.press(forDuration: 1.2)
        let share = app.buttons["Share"].firstMatch
        XCTAssertTrue(share.waitForExistence(timeout: 5))
        share.tap()
        for action in ["Lobsters URL", "Story URL", "Story Cache URL"] {
            XCTAssertTrue(app.buttons[action].waitForExistence(timeout: 5))
        }
    }

    func testTagNavigationFromFeedAndStory() throws {
        _ = try localBaseURL()
        let app = configuredApplication()
        app.launch()
        selectTab("Newest", in: app)

        let title = app.staticTexts["Claw Parser Compatibility Fixture"].firstMatch
        revealInStoryFeed(title, in: app)
        let rowPrefix = "story-row-"
        XCTAssertTrue(title.identifier.hasPrefix(rowPrefix))
        let storyID = title.identifier.dropFirst(rowPrefix.count)
        let tag = app.buttons["story-tag-\(storyID)-test"]
        let filtered = app.navigationBars["test"]
        reveal(tag, in: app)
        tag.tap()
        XCTAssertTrue(filtered.waitForExistence(timeout: 5))
        revealInStoryFeed(title, in: app)
        filtered.buttons.firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Newest"].waitForExistence(timeout: 5))

        title.tap()
        let comment = renderedText("Parser parent body.", in: app)
        XCTAssertTrue(comment.waitForExistence(timeout: 15))
        tag.tap()
        XCTAssertTrue(filtered.waitForExistence(timeout: 5))
        filtered.buttons.firstMatch.tap()
        XCTAssertTrue(comment.waitForExistence(timeout: 5))
    }

    func testLatestLobstersStoryDisplaysCommentsAndReplies() throws {
        _ = try localBaseURL()
        let app = configuredApplication()
        app.launch()
        try signInToLocalLobstersIfNeeded(app)
        selectTab("Newest", in: app)

        let fixture = app.staticTexts.matching(NSPredicate(
            format: "identifier BEGINSWITH 'story-row-' AND label == %@",
            "Claw Parser Compatibility Fixture"
        )).firstMatch
        let feed = app.scrollViews.firstMatch
        XCTAssertTrue(feed.waitForExistence(timeout: 10))
        _ = fixture.waitForExistence(timeout: 15)
        scroll(feed, untilHittable: fixture)
        XCTAssertTrue(fixture.isHittable, "Seed the local server with .ci/seed-parser-fixture.rb")
        fixture.tap()

        // A successfully loaded header alone does not prove comments loaded.
        // Exercise the actual fetcher and native comment rendering for #73.
        for body in ["Parser parent body.", "Parser child body.", "Parser second root body."] {
            let comment = renderedText(body, in: app)
            if !comment.waitForExistence(timeout: 15) {
                scroll(app.scrollViews.firstMatch, untilHittable: comment)
            }
            XCTAssertTrue(comment.exists, "Missing rendered comment: \(body)")
        }
        XCTAssertFalse(app.descendants(matching: .any)["story-comments-unavailable"].exists)
    }

    func testStoryRateLimitOffersCopyableReportAndRetryTime() throws {
        let app = configuredApplication()
        app.launch()
        selectTab("Hottest", in: app)
        try openLocalStory("err429", in: app)
        let alert = app.alerts["Error!"]
        XCTAssertTrue(alert.waitForExistence(timeout: 20))
        let message = alert.staticTexts.allElementsBoundByIndex.map(\.label).joined(separator: "\n")
        XCTAssertTrue(message.contains("Lobsters Is Limiting Requests"))
        XCTAssertTrue(message.contains("Try again after"))
        assertCopyableStoryAlert(in: app)
    }

    func testStoryMarkupErrorOffersCopyableReport() throws {
        let app = configuredApplication()
        app.launch()
        selectTab("Hottest", in: app)
        try openLocalStory("errhtm", in: app)
        let alert = app.alerts["Error!"]
        XCTAssertTrue(alert.waitForExistence(timeout: 20))
        XCTAssertTrue(alert.staticTexts.containing(NSPredicate(
            format: "label CONTAINS %@", "Story Could Not Be Read")).firstMatch.exists)
        assertCopyableStoryAlert(in: app)
        XCTAssertTrue(app.staticTexts["Story Unavailable"].exists)
    }

    func testCommentMarkupErrorKeepsStoryAndOffersCopyableReport() throws {
        let app = configuredApplication()
        app.launch()
        selectTab("Hottest", in: app)
        try openLocalStory("errcmt", in: app)
        let alert = app.alerts["Error!"]
        XCTAssertTrue(alert.waitForExistence(timeout: 20))
        XCTAssertTrue(alert.staticTexts.containing(NSPredicate(
            format: "label CONTAINS %@", "Comments Could Not Be Read")).firstMatch.exists)
        alert.buttons["Okay"].tap()
        XCTAssertTrue(app.descendants(matching: .any)["story-title-errcmt"].exists)
        XCTAssertTrue(app.staticTexts["story-comments-unavailable"].exists)
        XCTAssertFalse(app.buttons["copy-story-error-details"].exists)
    }

    private func assertCopyableStoryAlert(in app: XCUIApplication) {
        let alert = app.alerts["Error!"]
        XCTAssertTrue(alert.buttons["Okay"].exists)
        alert.buttons["Copy Error Details"].tap()
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: alert)
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 5), .completed)
        XCTAssertFalse(app.buttons["copy-story-error-details"].exists)
    }

    private func commentFixtureApplication() -> XCUIApplication {
        let app = configuredApplication()
        app.launchEnvironment["CLAW_UI_TEST_BASE_URL"] =
            ProcessInfo.processInfo.environment["CLAW_UI_TEST_BASE_URL"] ?? "http://localhost:3006"
        return app
    }

    func testCommentDepthContinuation() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["RUN_COMMENT_DEPTH_UI_TEST"] == "1",
                          "Seed the local Lobsters instance with scripts/seed_comment_depth.rb first.")
        let app = commentFixtureApplication()
        app.launch()
        app.buttons["Newest"].firstMatch.tap()
        let story = app.staticTexts["Claw comment depth regression fixture"]
        XCTAssertTrue(story.waitForExistence(timeout: 10))
        story.tap()
        XCTAssertTrue(renderedText("Depth 0 comment", in: app).waitForExistence(timeout: 15))

        func reveal(_ element: XCUIElement) {
            for _ in 0..<12 {
                if element.exists && element.isHittable { return }
                app.scrollViews.firstMatch.swipeUp()
            }
            XCTFail("Could not reveal \(element)")
        }

        let firstContinuation = app.buttons["continue-thread-depth3"]
        reveal(firstContinuation)
        XCTAssertTrue(firstContinuation.label.contains("7 more comments"), firstContinuation.label)
        XCTAssertGreaterThanOrEqual(firstContinuation.frame.height, 44)
        XCTAssertFalse(renderedText("Depth 4 comment", in: app).exists)
        XCTAssertFalse(app.buttons["continue-thread-leaf3"].exists)
        let originalIndent = renderedText("Depth 3 comment", in: app).frame.minX
        firstContinuation.tap()

        XCTAssertTrue(app.navigationBars["Thread"].waitForExistence(timeout: 5))
        XCTAssertTrue(renderedText("Depth 3 comment", in: app).exists)
        XCTAssertLessThan(renderedText("Depth 3 comment", in: app).frame.minX, originalIndent)
        XCTAssertTrue(renderedText("Depth 4 comment", in: app).exists)
        XCTAssertFalse(renderedText("Depth 7 comment", in: app).exists)

        let secondContinuation = app.buttons["continue-thread-depth6"]
        reveal(secondContinuation)
        XCTAssertTrue(secondContinuation.label.contains("3 more comments"), secondContinuation.label)
        secondContinuation.tap()
        XCTAssertTrue(renderedText("Depth 6 comment", in: app).waitForExistence(timeout: 5))
        renderedText("Depth 6 comment", in: app).tap()
        XCTAssertEqual(XCTWaiter.wait(for: [XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == false"),
            object: renderedText("Depth 7 comment", in: app))], timeout: 5), .completed)
        // The context comment remains available through its header when collapsed.
        app.buttons["toggle-comment-depth6"].tap()
        XCTAssertTrue(renderedText("Depth 7 comment", in: app).waitForExistence(timeout: 5))
        reveal(renderedText("Depth 9 comment", in: app))
        XCTAssertFalse(app.buttons["continue-thread-depth9"].exists)

        app.navigationBars.buttons.firstMatch.tap()
        reveal(renderedText("Sibling reply at depth 4", in: app))
        app.navigationBars.buttons.firstMatch.tap()
        reveal(renderedText("Independent root comment", in: app))
        reveal(renderedText("Short branch depth 3", in: app))
        XCTAssertFalse(app.buttons["continue-thread-leaf3"].exists)
        let singleContinuation = app.buttons["continue-thread-single3"]
        reveal(singleContinuation)
        XCTAssertTrue(singleContinuation.label.contains("1 more comment"), singleContinuation.label)
        XCTAssertFalse(singleContinuation.label.contains("1 more comments"), singleContinuation.label)
        singleContinuation.tap()
        XCTAssertTrue(renderedText("Single reply branch depth 4", in: app).waitForExistence(timeout: 5))
    }

    func testCommentContinuationReplyPresentsComposerWithoutNavigatingBack() throws {
        try requireCommentFixture()
        let app = commentFixtureApplication()
        app.launch()
        try signInToLocalLobstersIfNeeded(app)
        selectTab("Newest", in: app)
        let story = app.staticTexts["Claw comment depth regression fixture"]
        XCTAssertTrue(story.waitForExistence(timeout: 10))
        story.tap()
        XCTAssertTrue(renderedText("Depth 0 comment", in: app).waitForExistence(timeout: 15))

        let continuation = app.buttons["continue-thread-depth3"]
        reveal(continuation, in: app)
        continuation.tap()
        XCTAssertTrue(app.navigationBars["Thread"].waitForExistence(timeout: 5))

        let contextComment = renderedText("Depth 3 comment", in: app)
        contextComment.press(forDuration: 1.5)
        let contextReply = app.buttons["Reply"].firstMatch
        XCTAssertTrue(contextReply.waitForExistence(timeout: 5))
        contextReply.tap()
        XCTAssertTrue(app.navigationBars["Reply to ~test"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.navigationBars["Thread"].waitForExistence(timeout: 5))

        // The inline control uses the same local presenter as the context menu.
        app.buttons["Reply"].firstMatch.tap()
        XCTAssertTrue(app.navigationBars["Reply to ~test"].waitForExistence(timeout: 5))
        app.buttons["Cancel"].tap()
        app.navigationBars["Thread"].buttons.firstMatch.tap()
        XCTAssertFalse(app.navigationBars["Reply to ~test"].exists,
                       "Returning to the discussion must not present a deferred composer")
    }

    private func requireCommentFixture() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["RUN_COMMENT_DEPTH_UI_TEST"] == "1",
                          "Seed the disposable local Lobsters instance first.")
    }

    private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<16 {
            if element.exists && element.isHittable { return }
            app.scrollViews.firstMatch.swipeUp()
        }
        XCTFail("Could not reveal \(element)")
    }

    private func renderedText(_ text: String, in app: XCUIApplication) -> XCUIElement {
        app.textViews.matching(NSPredicate(format: "value == %@", text)).firstMatch
    }

    private func assertVisibleComment(_ text: String, in app: XCUIApplication) {
        // The full discussion behind an iPad sheet can retain a second copy of
        // the same lazy row. Check the visible copy, not the first AX match.
        let matches = app.textViews.matching(NSPredicate(format: "value == %@", text))
        let visible = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            matches.allElementsBoundByIndex.contains { $0.isHittable }
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [visible], timeout: 5), .completed)
    }

    func testCommentDepthAdaptsToWidth() throws {
        try requireCommentFixture()
        XCUIDevice.shared.orientation = .portrait
        defer { XCUIDevice.shared.orientation = .portrait }
        let app = commentFixtureApplication()
        app.launch()
        app.buttons["Newest"].firstMatch.tap()
        let story = app.staticTexts["Claw comment depth regression fixture"]
        XCTAssertTrue(story.waitForExistence(timeout: 10))
        story.tap()
        XCTAssertTrue(renderedText("Depth 0 comment", in: app).waitForExistence(timeout: 15))
        if app.frame.width < 700 {
            reveal(app.buttons["continue-thread-depth3"], in: app)
            XCTAssertFalse(renderedText("Depth 4 comment", in: app).exists)
            XCUIDevice.shared.orientation = .landscapeLeft
            reveal(renderedText("Depth 4 comment", in: app), in: app)
            XCTAssertFalse(app.buttons["continue-thread-depth3"].exists)
            XCUIDevice.shared.orientation = .portrait
            reveal(app.buttons["continue-thread-depth3"], in: app)
            XCTAssertFalse(renderedText("Depth 4 comment", in: app).exists)
        } else {
            reveal(renderedText("Depth 9 comment", in: app), in: app)
            XCTAssertFalse(app.buttons["continue-thread-depth3"].exists)
        }
    }

    @MainActor
    func testCommentLinksOpenHiddenReplies() async throws {
        try requireCommentFixture()
        let base = try XCTUnwrap(URL(string: ProcessInfo.processInfo.environment["CLAW_UI_TEST_BASE_URL"]
                                     ?? "http://localhost:3006"))
        XCTAssertTrue(["localhost", "127.0.0.1", "::1"].contains(base.host ?? ""))
        guard ["localhost", "127.0.0.1", "::1"].contains(base.host ?? "") else { return }
        let (data, _) = try await URLSession.shared.data(from: base.appendingPathComponent("newest.json"))
        let feed = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]])
        let fixture = try XCTUnwrap(feed.first { ($0["title"] as? String) == "Claw comment depth regression fixture" })
        let storyURL = try XCTUnwrap(fixture["comments_url"] as? String)

        func wrapped(_ url: URL) -> URL {
            var components = URLComponents(string: "claw://open")!
            components.queryItems = [URLQueryItem(name: "url", value: url.absoluteString)]
            return components.url!
        }

        let app = commentFixtureApplication()
        app.launch()
        app.buttons["Newest"].firstMatch.tap()
        let story = app.staticTexts["Claw comment depth regression fixture"]
        XCTAssertTrue(story.waitForExistence(timeout: 10))
        story.tap()
        XCTAssertTrue(renderedText("Depth 0 comment", in: app).waitForExistence(timeout: 15))
        let internalLink = app.buttons["link-card-/c/depth4"]
        reveal(internalLink, in: app)
        internalLink.tap()
        XCTAssertTrue(app.staticTexts["Linked comment"].waitForExistence(timeout: 10))
        assertVisibleComment("Depth 4 comment", in: app)
        XCTAssertFalse(renderedText("Depth 0 comment", in: app).isHittable)
        if app.frame.width < 700 {
            reveal(app.buttons["continue-thread-depth7"], in: app)
            app.buttons["continue-thread-depth7"].tap()
            reveal(renderedText("Depth 9 comment", in: app), in: app)
        }

        // Replace an already-open thread with another comment in the same story.
        app.open(wrapped(try XCTUnwrap(URL(string: storyURL + "#c_depth9"))))
        assertVisibleComment("Depth 9 comment", in: app)
        XCTAssertTrue(app.staticTexts["Linked comment"].exists)
        XCTAssertFalse(renderedText("Depth 4 comment", in: app).isHittable)
        app.buttons["View all comments"].tap()
        XCTAssertTrue(app.staticTexts["Claw comment depth regression fixture"].waitForExistence(timeout: 5))

        app.open(wrapped(base.appendingPathComponent("c/depth7")))
        assertVisibleComment("Depth 7 comment", in: app)
        XCTAssertTrue(app.staticTexts["Linked comment"].exists)
        XCTAssertFalse(renderedText("Depth 0 comment", in: app).isHittable)

        app.open(wrapped(try XCTUnwrap(URL(string: storyURL + "#c_missing"))))
        XCTAssertTrue(app.staticTexts["Comment unavailable"].waitForExistence(timeout: 10))
        app.open(wrapped(base.appendingPathComponent("c/missing")))
        XCTAssertTrue(app.alerts.firstMatch.waitForExistence(timeout: 10))
        app.alerts.buttons["Okay"].tap()
        XCTAssertTrue(app.staticTexts["Story Unavailable"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Retry"].exists)
    }

    func testFollowProfileRelativeLink() throws {
        let base = try localBaseURL()
        let app = configuredApplication()
        app.open(try XCTUnwrap(URL(string: "claw://open?url=\(base.absoluteString)/~test")))
        let picker = app.segmentedControls["user-activity-picker"]
        XCTAssertTrue(picker.waitForExistence(timeout: 30))
        reveal(picker, in: app)
        picker.buttons["Comments"].tap()
        // Newer comments can push the relative link outside the lazy stack.
        let firstComment = app.buttons.matching(NSPredicate(
            format: "identifier BEGINSWITH 'profile-comment-'"
        )).firstMatch
        XCTAssertTrue(firstComment.waitForExistence(timeout: 25))
        let card = app.buttons["link-card-../lnktgt"]
        reveal(card, in: app)
        card.tap()
        XCTAssertTrue(app.staticTexts["story-title-lnktgt"].waitForExistence(timeout: 30))
    }

    func testStoryAndUserLinksOpenNatively() throws {
        let app = configuredApplication()
        try openLocalStory("lnksrc", in: app)
        let storyLink = app.buttons["link-card-/s/lnktgt"]
        XCTAssertTrue(storyLink.waitForExistence(timeout: 30))
        storyLink.tap()
        XCTAssertTrue(app.staticTexts["story-title-lnktgt"].waitForExistence(timeout: 30))

        // Follow another native destination while a story sheet is already open.
        let profileLink = app.buttons["link-card-/~test"]
        XCTAssertTrue(profileLink.waitForExistence(timeout: 5))
        profileLink.tap()
        XCTAssertTrue(renderedText("Claw native profile destination.", in: app).waitForExistence(timeout: 30))
        XCTAssertTrue(app.staticTexts["Stories"].exists)

        try openLocalStory("lnksrc", in: app)
        let legacyProfile = app.buttons["link-card-/u/test"]
        XCTAssertTrue(legacyProfile.waitForExistence(timeout: 30))
        reveal(legacyProfile, in: app)
        legacyProfile.tap()
        XCTAssertTrue(renderedText("Claw native profile destination.", in: app).waitForExistence(timeout: 30))

        // The title/domain/chevron action must use the same native URL routing.
        try openLocalStory("lnksrc", in: app)
        let title = app.buttons["story-title-lnksrc"]
        XCTAssertTrue(title.waitForExistence(timeout: 30))
        title.tap()
        XCTAssertTrue(app.staticTexts["story-title-lnktgt"].waitForExistence(timeout: 30))
        try openLocalStory("lnkusr", in: app)
        let openStory = app.buttons["Open story"]
        XCTAssertTrue(openStory.waitForExistence(timeout: 30))
        openStory.tap()
        XCTAssertTrue(renderedText("Claw native profile destination.", in: app).waitForExistence(timeout: 30))

        var wrapper = URLComponents(string: "claw://open")!
        wrapper.queryItems = [URLQueryItem(name: "url", value: try localBaseURL().absoluteString + "/u/test")]
        app.open(try XCTUnwrap(wrapper.url))
        XCTAssertTrue(renderedText("Claw native profile destination.", in: app).waitForExistence(timeout: 30))
        XCTAssertFalse(app.webViews.firstMatch.exists)
    }

    func testLinkPeekAdvancedSetting() throws {
        let app = configuredApplication()
        func openSetting() -> XCUIElement {
            app.launch()
            selectTab("Settings", in: app)
            let advanced = app.buttons["Advanced"]
            if !advanced.exists || !advanced.isHittable { app.swipeUp() }
            advanced.tap()
            let toggle = app.switches["Link Peek"].firstMatch
            XCTAssertTrue(toggle.waitForExistence(timeout: 5))
            return toggle
        }
        let toggle = openSetting()
        let initial = try XCTUnwrap(toggle.value as? String)
        let changed = initial == "1" ? "0" : "1"
        // SwiftUI exposes the whole row as a switch. Tap the control at its trailing edge.
        func flip(_ control: XCUIElement, expecting value: String) {
            control.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.5)).tap()
            let updated = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "value == %@", value), object: control)
            XCTAssertEqual(XCTWaiter.wait(for: [updated], timeout: 5), .completed)
        }
        flip(toggle, expecting: changed)
        app.terminate()
        let restored = openSetting()
        XCTAssertEqual(restored.value as? String, changed)
        flip(restored, expecting: initial)
    }

    private func linkTargetReadTimestamp() async throws -> Double {
        let marker = try localBaseURL().appendingPathComponent("_claw_test/link_read_timestamp")
        let (data, response) = try await URLSession.shared.data(from: marker)
        XCTAssertEqual((response as? HTTPURLResponse)?.statusCode, 200)
        return try XCTUnwrap(Double(String(decoding: data, as: UTF8.self)))
    }

    @MainActor
    func testSignedInStoryPreviewOnlyMarksReadOnCommit() async throws {
        let app = configuredApplication()
        app.launchArguments += ["-linkPeekEnabled", "YES"]
        app.launch()
        try signInToLocalLobstersIfNeeded(app)
        try openLocalStory("lnksrc", in: app)
        let card = app.buttons["link-card-/s/lnktgt"]
        XCTAssertTrue(card.waitForExistence(timeout: 30))
        let before = try await linkTargetReadTimestamp()
        card.press(forDuration: 1)
        let preview = app.otherElements["Preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 10))
        // Allow the preview request to complete before dismissing it.
        try await Task.sleep(for: .seconds(3))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.01, dy: 0.5)).tap()
        XCTAssertTrue(preview.waitForNonExistence(timeout: 5))
        let dismissed = try await linkTargetReadTimestamp()
        XCTAssertEqual(dismissed, before)

        card.press(forDuration: 1)
        XCTAssertTrue(preview.waitForExistence(timeout: 10))
        preview.tap()
        XCTAssertTrue(app.staticTexts["story-title-lnktgt"].waitForExistence(timeout: 30))
        for _ in 0..<30 {
            if try await linkTargetReadTimestamp() > before { return }
            try await Task.sleep(for: .milliseconds(500))
        }
        XCTFail("Opening the preview did not advance the signed-in read marker")
    }

    func testIncomingLinkReplacesExpandedPreview() throws {
        let baseURL = try localBaseURL()
        let app = configuredApplication()
        app.launchArguments += ["-linkPeekEnabled", "YES"]
        app.launch()
        selectTab("Newest", in: app)
        // Push from a tab so no root sheet is already tracking the presentation.
        let source = app.staticTexts["Claw native link source"].firstMatch
        revealInStoryFeed(source, in: app)
        source.tap()
        let card = app.buttons["link-card-/s/lnktgt"]
        XCTAssertTrue(card.waitForExistence(timeout: 30))
        card.press(forDuration: 1)
        let preview = app.otherElements["Preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 10))
        preview.tap()
        XCTAssertTrue(app.staticTexts["story-title-lnktgt"].waitForExistence(timeout: 30))

        // Exercise the running scene, without relaunching the app.
        let url = try XCTUnwrap(URL(string: "claw://open?url=" + baseURL.absoluteString + "/s/lnkctx"))
        XCUIDevice.shared.system.open(url)
        let destination = app.staticTexts["story-title-lnkctx"]
        XCTAssertTrue(destination.waitForExistence(timeout: 30))
        XCTAssertTrue(destination.isHittable)
        app.buttons["Close"].firstMatch.tap()
        XCTAssertTrue(card.waitForExistence(timeout: 10))
        XCTAssertTrue(card.isHittable)
    }

    func testLinkPeekDisabledKeepsMenuAndTap() throws {
        let app = configuredApplication()
        app.launchArguments += ["-linkPeekEnabled", "NO"]
        try openLocalStory("lnkctx", in: app)
        let link = app.buttons["link-card-/~test"]
        XCTAssertTrue(link.waitForExistence(timeout: 30))
        // The comment can still be moving as the story sheet lays out.
        // Press the card once its center has settled inside the visible area.
        var lastFrame = CGRect.zero
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard link.exists, link.isHittable else { return false }
            let frame = link.frame
            defer { lastFrame = frame }
            return frame == lastFrame && app.frame.contains(frame)
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 10), .completed)
        link.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5)).press(forDuration: 1.2)
        let share = app.buttons["Share Link"]
        XCTAssertTrue(share.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["Open in Browser"].exists)
        // The menu should lift just the card, without loading a destination.
        let preview = app.otherElements["Preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        XCTAssertEqual(preview.frame.height, lastFrame.height, accuracy: 10)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
        XCTAssertTrue(share.waitForNonExistence(timeout: 5))
        link.tap()
        XCTAssertTrue(renderedText("Claw native profile destination.", in: app).waitForExistence(timeout: 30))
    }

    func testCommentLinkPreviewOpensProfile() throws {
        let app = configuredApplication()
        try openLocalStory("lnkctx", in: app)
        let link = app.buttons["link-card-/~test"]
        XCTAssertTrue(link.waitForExistence(timeout: 30))
        link.press(forDuration: 1)
        let menu = app.buttons["Open in Browser"]
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        let preview = app.otherElements["Preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        preview.tap()
        XCTAssertTrue(menu.waitForNonExistence(timeout: 5))
        XCTAssertTrue(renderedText("Claw native profile destination.", in: app).waitForExistence(timeout: 30))
        XCTAssertTrue(app.staticTexts["Stories"].isHittable)
        app.buttons["Close"].tap()
        XCTAssertTrue(link.waitForExistence(timeout: 10))
        XCTAssertTrue(link.isHittable)
    }

    func testWebLinkPreviewOpensBrowser() throws {
        let app = configuredApplication()
        try openLocalStory("lnkweb", in: app)
        let link = app.buttons["link-card-/about"]
        XCTAssertTrue(link.waitForExistence(timeout: 30))
        link.press(forDuration: 1)
        let menu = app.buttons["Share Link"]
        XCTAssertTrue(menu.waitForExistence(timeout: 10))
        let preview = app.otherElements["Preview"]
        XCTAssertTrue(preview.waitForExistence(timeout: 5))
        preview.tap()
        XCTAssertTrue(menu.waitForNonExistence(timeout: 5))
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 30))
    }

    func testNativeLinkCanOpenInBrowser() throws {
        let app = configuredApplication()
        try openLocalStory("lnksrc", in: app)
        let profileLink = app.buttons["link-card-/~test"]
        XCTAssertTrue(profileLink.waitForExistence(timeout: 30))
        profileLink.press(forDuration: 1)
        let browserAction = app.buttons["Open in Browser"]
        XCTAssertTrue(browserAction.waitForExistence(timeout: 5))
        browserAction.tap()
        XCTAssertTrue(app.webViews.firstMatch.waitForExistence(timeout: 30))
    }

    func testCommentGesturesAcrossCodeAndProse() throws {
        let app = configuredApplication()
        try openLocalStory("lnkctx", in: app)
        let body = app.textViews["comment-body-selblk"]
        XCTAssertTrue(body.waitForExistence(timeout: 30))
        reveal(body, in: app)
        XCTAssertEqual(body.value as? String, """
        if ready {
            start()
        }
        Select this middle paragraph too.
        print("second  block")
        """)
        let toggle = app.buttons["toggle-comment-selblk"]
        body.coordinate(withNormalizedOffset: CGVector(dx: 0.12, dy: 0.08)).tap()
        XCTAssertTrue(body.waitForNonExistence(timeout: 5))
        toggle.tap()
        XCTAssertTrue(body.waitForExistence(timeout: 5))
        body.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.9)).press(forDuration: 1)
        XCTAssertTrue(app.buttons["Share"].waitForExistence(timeout: 5))
        app.buttons["Collapse"].tap()
        XCTAssertTrue(body.waitForNonExistence(timeout: 5))
    }

    func testCommentAndLinkContextMenusStaySeparate() throws {
        let app = configuredApplication()
        try openLocalStory("lnkctx", in: app)
        let body = app.textViews["comment-body-lnkcom"]
        let reply = app.textViews["comment-body-lnkrpl"]
        let toggle = app.buttons["toggle-comment-lnkcom"]
        XCTAssertTrue(body.waitForExistence(timeout: 30))
        XCTAssertTrue(reply.exists)
        XCTAssertFalse(app.buttons["Open story"].exists, "Text stories have no outbound chevron.")

        // Press the prose above the inline link.
        body.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.2)).press(forDuration: 1)
        XCTAssertTrue(app.buttons["Share"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["Collapse"].exists)
        let liftedComment = app.otherElements["Preview"]
        XCTAssertTrue(liftedComment.exists)
        XCTAssertGreaterThan(liftedComment.frame.height, body.frame.height + toggle.frame.height)
        XCTAssertFalse(app.buttons["Open in Browser"].exists)
        XCTAssertFalse(app.buttons["Share Link"].exists)
        app.buttons["Collapse"].tap()
        XCTAssertFalse(body.exists)
        XCTAssertFalse(reply.exists)
        toggle.tap()
        XCTAssertTrue(body.waitForExistence(timeout: 5))

        // The child link menu has only link actions, not the parent comment's actions.
        let link = app.buttons["link-card-/~test"]
        link.press(forDuration: 1)
        XCTAssertTrue(app.buttons["Open in Browser"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["Share"].exists)
        XCTAssertFalse(app.buttons["Collapse"].exists)
        app.buttons["Share Link"].tap()
        let copy = app.cells["Copy"]
        XCTAssertTrue(copy.waitForExistence(timeout: 10))
        copy.tap()
        XCTAssertTrue(copy.waitForNonExistence(timeout: 10))
        XCTAssertTrue(link.waitForExistence(timeout: 5))
        XCTAssertTrue(body.exists)
        XCTAssertTrue(reply.exists)
        body.press(forDuration: 1)
        XCTAssertTrue(app.buttons["Share"].waitForExistence(timeout: 10))
        app.buttons["Share"].tap()
        XCTAssertTrue(app.cells["Copy"].waitForExistence(timeout: 10))
    }

    func testCommentLinkRefocusesAfterViewAll() throws {
        try requireCommentFixture()
        let app = commentFixtureApplication()
        let base = ProcessInfo.processInfo.environment["CLAW_UI_TEST_BASE_URL"] ?? "http://localhost:3006"
        var wrapper = URLComponents(string: "claw://open")!
        wrapper.queryItems = [URLQueryItem(name: "url", value: base + "/c/depth4")]
        app.open(try XCTUnwrap(wrapper.url))
        XCTAssertTrue(app.staticTexts["Linked comment"].waitForExistence(timeout: 15))
        // Repeatedly replace the focused subtree with the full tree in the same
        // sheet. On iPad this used to hang in nested lazy-stack layout on scroll.
        for _ in 0..<3 {
            app.buttons["View all comments"].tap()
            let link = app.buttons["link-card-/c/depth4"]
            reveal(link, in: app)
            link.tap()
            XCTAssertTrue(app.staticTexts["Linked comment"].waitForExistence(timeout: 5),
                          "The same comment link no longer focuses its target after View all comments")
            assertVisibleComment("Depth 4 comment", in: app)
        }
    }

    func testCommentContinuationSurvivesWidthChange() throws {
        try requireCommentFixture()
        let app = commentFixtureApplication()
        app.launch()
        app.buttons["Newest"].firstMatch.tap()
        let story = app.staticTexts["Claw comment depth regression fixture"]
        XCTAssertTrue(story.waitForExistence(timeout: 10))
        story.tap()
        XCTAssertTrue(renderedText("Depth 0 comment", in: app).waitForExistence(timeout: 15))
        let continuation = app.buttons["continue-thread-depth3"]
        reveal(continuation, in: app)
        continuation.tap()
        XCTAssertTrue(app.navigationBars["Thread"].waitForExistence(timeout: 5))
        XCUIDevice.shared.orientation = .landscapeLeft
        XCTAssertTrue(app.navigationBars["Thread"].waitForExistence(timeout: 5),
                      "Widening the window unexpectedly popped the active thread")
    }

    func testLaunchPerformance() throws {
        if #available(macOS 10.15, iOS 13.0, tvOS 13.0, *) {
            // This measures how long it takes to launch your application.
            measure(metrics: [XCTApplicationLaunchMetric()]) {
                configuredApplication().launch()
            }
        }
    }

    private struct LocalAccountSetupError: Error, CustomStringConvertible {
        let description: String
    }

    private func waitForLocalAccountSetup(
        _ message: String,
        in app: XCUIApplication,
        timeout: TimeInterval = 60,
        condition: @escaping () -> Bool
    ) throws {
        let ready = XCTNSPredicateExpectation(
            predicate: NSPredicate { _, _ in condition() },
            object: nil
        )
        guard XCTWaiter.wait(for: [ready], timeout: timeout) == .completed else {
            // Throw instead of aborting an async test through XCTAssert. That
            // lets XCTest report the setup failure without exiting its runner.
            throw LocalAccountSetupError(description: "\(message)\n\(app.debugDescription)")
        }
    }

    private func signInToLocalLobstersIfNeeded(
        _ app: XCUIApplication,
        username: String = "test"
    ) throws {
        selectTab("Settings", in: app)

        let accountSection = app.staticTexts["Lobsters Account · Beta"]
        let account = app.buttons["lobsters-account-profile"]
        let signOutButton = app.buttons["Sign Out"]
        let signInButton = app.buttons["Sign In to Lobsters"]
        let settingsList = app.collectionViews.firstMatch
        try waitForLocalAccountSetup("Settings did not become available.", in: app, timeout: 15) {
            settingsList.exists
        }
        // Stop at the account section even while session validation is busy,
        // rather than scrolling past its temporarily absent buttons.
        for _ in 0..<4 where !(accountSection.exists && accountSection.isHittable) {
            settingsList.swipeUp()
        }

        let signedOutReady = {
            signInButton.exists && signInButton.isEnabled && !account.exists
        }
        let signedInReady = {
            account.exists && signOutButton.exists && signOutButton.isEnabled
        }
        // Account transitions include several separate WebKit operations with
        // 15-second deadlines, plus cookie cleanup. Poll the completed state
        // with room for a busy runner; successful transitions return early.
        try waitForLocalAccountSetup("The local account did not become ready.", in: app) {
            signedOutReady() || signedInReady()
        }
        if signedInReady() {
            if account.staticTexts["Signed in as \(username)"].exists { return }
            try waitForLocalAccountSetup("Sign Out did not become actionable.", in: app) {
                signOutButton.isHittable && signOutButton.isEnabled
            }
            signOutButton.tap()
            try waitForLocalAccountSetup(
                "Sign-out did not finish before switching to \(username).", in: app
            ) {
                signedOutReady()
            }
        }

        // A webpage logout failure can leave Claw signed out with a warning
        // covering Sign In. Handle that completed transition before requiring
        // the control to be hittable, and preserve the warning in diagnostics.
        let alert = app.alerts.firstMatch
        try waitForLocalAccountSetup("The local login control did not become available.", in: app) {
            alert.exists || (signedOutReady() && signInButton.isHittable)
        }
        if alert.exists {
            let warning = alert.staticTexts.matching(NSPredicate(
                format: "label BEGINSWITH %@",
                "You were signed out of Claw, but Lobsters could not confirm its webpage logout:"
            )).firstMatch
            guard signedOutReady(), alert.label == "Lobsters Error", warning.exists else {
                throw LocalAccountSetupError(description: "Unexpected alert during local login setup.\n\(app.debugDescription)")
            }
            let diagnostic = XCTAttachment(string: alert.debugDescription)
            diagnostic.name = "Completed sign-out webpage warning"
            diagnostic.lifetime = .keepAlways
            add(diagnostic)
            let dismissButton = alert.buttons["OK"]
            try waitForLocalAccountSetup("The sign-out warning could not be dismissed.", in: app, timeout: 15) {
                dismissButton.exists && dismissButton.isEnabled && dismissButton.isHittable
            }
            dismissButton.tap()
        }
        try waitForLocalAccountSetup("The local login control did not become actionable.", in: app) {
            !alert.exists && signedOutReady() && signInButton.isHittable
        }
        signInButton.tap()
        let webView = app.webViews.firstMatch
        let usernameField = webView.descendants(matching: .textField)
            .matching(
                NSPredicate(
                    format: "identifier == 'email' OR label CONTAINS[c] 'Username'"
                )
            )
            .firstMatch
        try waitForLocalAccountSetup("The local login form did not become ready.", in: app) {
            usernameField.exists && usernameField.isEnabled && usernameField.isHittable
        }
        usernameField.tap()
        usernameField.typeText(username)

        let passwordField = webView.secureTextFields.firstMatch
        try waitForLocalAccountSetup("The local password field did not become ready.", in: app, timeout: 15) {
            passwordField.exists && passwordField.isEnabled && passwordField.isHittable
        }
        passwordField.tap()
        passwordField.typeText("test")
        // Submit from the focused field so keyboard dismissal cannot move the
        // Login button between its accessibility snapshot and the tap.
        passwordField.typeText(XCUIKeyboardKey.return.rawValue)

        try waitForLocalAccountSetup("The local account \(username) did not finish signing in.", in: app) {
            signedInReady() && account.staticTexts["Signed in as \(username)"].exists
        }
    }

    private func selectTab(_ label: String, in app: XCUIApplication) {
        // The iPhone Duo's side tab rail lives outside the tab bar.
        let tabBarDestination = app.tabBars.buttons[label].firstMatch
        let destination = tabBarDestination.exists
            ? tabBarDestination
            : app.buttons[label].firstMatch
        if !destination.exists {
            // iOS 26 collapses the tab bar after the Settings form scrolls.
            // Pressing the selected compact tab expands the other choices.
            let selectedTab = app.tabBars.buttons.matching(
                NSPredicate(format: "isSelected == true")
            ).firstMatch
            if selectedTab.exists {
                selectedTab.tap()
            }
        }
        XCTAssertTrue(
            destination.waitForExistence(timeout: 5),
            "Missing tab \(label): \(app.debugDescription)"
        )
        destination.tap()
    }

    private func openLocalStory(
        _ storyID: String,
        in app: XCUIApplication
    ) throws {
        let baseURL = try localBaseURL()
        let storyURL = try XCTUnwrap(
            URL(string: "/s/\(storyID)", relativeTo: baseURL)?.absoluteURL
        )
        // This is the same custom URL shape emitted by the widget's Link and
        // widgetURL modifiers.
        let appURL = try XCTUnwrap(
            URL(string: "claw://open?url=\(storyURL.absoluteString)")
        )
        app.open(appURL)
    }

    private func localBaseURL() throws -> URL {
        let value = try XCTUnwrap(
            ProcessInfo.processInfo.environment["CLAW_UI_TEST_BASE_URL"]
        )
        let url = try XCTUnwrap(URL(string: value))
        XCTAssertTrue(
            ["localhost", "127.0.0.1"].contains(url.host?.lowercased() ?? ""),
            "Widget UI tests must use the local Lobsters server."
        )
        return url
    }

    private func localStoryID() throws -> String {
        let storyID = try XCTUnwrap(
            ProcessInfo.processInfo.environment["CLAW_UI_TEST_STORY_ID"]
        )
        XCTAssertFalse(storyID.isEmpty)
        XCTAssertFalse(
            storyID.contains("/"),
            "The local story fixture must be a Lobsters short ID."
        )
        return storyID
    }

    private func localProfileStoryID() throws -> String {
        let storyID = try XCTUnwrap(
            ProcessInfo.processInfo.environment[
                "CLAW_UI_TEST_PROFILE_STORY_ID"
            ]
        )
        XCTAssertFalse(storyID.isEmpty)
        XCTAssertFalse(
            storyID.contains("/"),
            "The profile story fixture must be a Lobsters short ID."
        )
        return storyID
    }

    private func waitForLabel(
        _ label: String,
        on element: XCUIElement,
        timeout: TimeInterval = 20
    ) {
        waitForLabel([label], on: element, timeout: timeout)
    }

    private func waitForLabel(
        _ labels: [String],
        on element: XCUIElement,
        timeout: TimeInterval = 20
    ) {
        // For vote controls, also wait for server confirmation to re-enable
        // the control before attempting the opposite vote.
        let expectation = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label IN %@ AND enabled == true", labels),
            object: element
        )
        XCTAssertEqual(
            XCTWaiter.wait(for: [expectation], timeout: timeout),
            .completed,
            "Expected \(element.identifier) to have one of \(labels) and be enabled."
        )
    }

    private func scroll(
        _ container: XCUIElement,
        untilHittable element: XCUIElement
    ) {
        for _ in 0..<8 where !element.isHittable {
            container.swipeUp()
        }
    }
}

extension clawUITests {
    func testProfileDiscussionStaysOpenAfterVoting() throws {
        guard ProcessInfo.processInfo.environment["RUN_PROFILE_FIELDS_TESTS"] == "1" else {
            throw XCTSkip("Requires the disposable profile fixture")
        }
        let base = try localBaseURL()
        let app = configuredApplication()
        app.launchArguments += ["-clawUITestBaseURL", base.absoluteString]
        app.launch()
        try signInToLocalLobstersIfNeeded(app, username: "profile_moderator")
        app.open(try XCTUnwrap(URL(string: "claw://open?url=\(base.absoluteString)/~profile_moderator")))
        XCTAssertTrue(app.staticTexts["Status"].waitForExistence(timeout: 20))
        let scrollView = app.scrollViews.firstMatch
        let picker = app.segmentedControls["user-activity-picker"]
        scroll(scrollView, untilHittable: picker)
        picker.buttons["Comments"].tap()
        let comment = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "profile-comment-")
        ).firstMatch
        scroll(scrollView, untilHittable: comment)
        XCTAssertTrue(comment.waitForExistence(timeout: 20))
        comment.tap()
        let viewAll = app.buttons["View all comments"]
        XCTAssertTrue(viewAll.waitForExistence(timeout: 20))
        viewAll.tap()
        let firstVote = app.buttons.matching(
            NSPredicate(format: "identifier BEGINSWITH %@", "story-vote-")
        ).firstMatch
        XCTAssertTrue(firstVote.waitForExistence(timeout: 20))
        let vote = app.buttons[firstVote.identifier]
        let originalLabel = vote.label
        let changedLabel = originalLabel == "Upvote" ? "Remove upvote" : "Upvote"
        captureProfile("Discussion before vote", app: app)
        vote.tap()
        waitForLabel(changedLabel, on: vote)
        assertDiscussionRemainsOpen(vote)
        captureProfile("Discussion after vote refresh", app: app)
        guard vote.exists else { return }
        // Restore the fixture's vote and cover the reverse action too.
        vote.tap()
        waitForLabel(originalLabel, on: vote)
        assertDiscussionRemainsOpen(vote)
    }

    private func assertDiscussionRemainsOpen(_ vote: XCUIElement) {
        let popped = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            !vote.exists
        }, object: nil)
        popped.isInverted = true
        XCTAssertEqual(XCTWaiter.wait(for: [popped], timeout: 5), .completed,
                       "Refreshing profile comments must keep the discussion open")
    }

    func testProfileSignOutRemovesModeratorOnlyComments() throws {
        guard ProcessInfo.processInfo.environment["RUN_PROFILE_FIELDS_TESTS"] == "1" else {
            throw XCTSkip("Requires the disposable profile fixture")
        }
        let base = try localBaseURL()
        let app = configuredApplication()
        app.launchArguments += ["-clawUITestBaseURL", base.absoluteString]
        app.launch()
        try signInToLocalLobstersIfNeeded(app, username: "profile_moderator")
        // The link presents a profile independently of the Settings account row.
        app.open(try XCTUnwrap(URL(string: "claw://open?url=\(base.absoluteString)/~profile_moderator")))
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH %@", "Active moderator"))
            .firstMatch.waitForExistence(timeout: 20))
        let scrollView = app.scrollViews.firstMatch
        let picker = app.segmentedControls["user-activity-picker"]
        scroll(scrollView, untilHittable: picker)
        picker.buttons["Comments"].tap()
        let privateText = renderedText("Moderator-only profile comment for sign-out.", in: app)
        scroll(scrollView, untilHittable: privateText)
        XCTAssertTrue(privateText.waitForExistence(timeout: 15))
        let publicText = renderedText("Public profile comment for sign-out.", in: app)
        scroll(scrollView, untilHittable: publicText)
        XCTAssertTrue(privateText.isHittable, "Both comment bodies must be visible before sign-out")
        captureProfile("Moderator comment before sign-out", app: app)

        let actions = app.buttons["user-profile-actions"]
        actions.tap()
        let signOut = app.buttons["user-profile-sign-out"]
        XCTAssertTrue(signOut.waitForExistence(timeout: 5))
        signOut.tap()
        actions.tap()
        XCTAssertTrue(signOut.waitForNonExistence(timeout: 20))
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.5)).tap()
        XCTAssertTrue(app.staticTexts["user-profile-name"].exists, "The profile must remain open")
        XCTAssertTrue(publicText.waitForExistence(timeout: 15))
        captureProfile("Profile comments after sign-out", app: app)
        XCTAssertTrue(privateText.waitForNonExistence(timeout: 8),
                      "Signing out must remove moderator-only comment bodies")
    }

    func testProfileSharingAndSignOut() throws {
        guard ProcessInfo.processInfo.environment["RUN_PROFILE_FIELDS_TESTS"] == "1" else {
            throw XCTSkip("Requires the disposable profile fixture")
        }
        let base = try localBaseURL()
        guard ["localhost", "127.0.0.1"].contains(base.host) else {
            throw XCTSkip("Profile actions must use the local Lobsters server")
        }
        let app = configuredApplication()
        app.launchArguments += ["-clawUITestBaseURL", base.absoluteString]
        app.launch()
        try signInToLocalLobstersIfNeeded(app)
        app.buttons["lobsters-account-profile"].tap()
        XCTAssertTrue(app.staticTexts["Status"].waitForExistence(timeout: 20))
        captureProfile("After - Own profile", app: app)

        let actions = app.buttons["user-profile-actions"]
        XCTAssertTrue(actions.waitForExistence(timeout: 5))
        actions.tap()
        XCTAssertTrue(app.buttons["user-profile-sign-out"].waitForExistence(timeout: 5))
        captureProfile("After - Own profile actions", app: app)
        try copyProfileURL(in: app, expected: URL(string: "/~test", relativeTo: base)!.absoluteURL)

        let inviter = app.buttons["Invited by System"]
        scroll(app.scrollViews.firstMatch, untilHittable: inviter)
        inviter.tap()
        XCTAssertTrue(app.navigationBars["System"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["Status"].waitForExistence(timeout: 20))
        captureProfile("After - Other profile", app: app)
        actions.tap()
        XCTAssertTrue(app.buttons["user-profile-share"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["user-profile-sign-out"].exists)
        captureProfile("After - Other profile actions", app: app)
        try copyProfileURL(in: app, expected: URL(string: "/~System", relativeTo: base)!.absoluteURL)

        app.navigationBars.buttons["test"].tap()
        XCTAssertTrue(app.navigationBars["test"].waitForExistence(timeout: 5))
        actions.tap()
        app.buttons["user-profile-sign-out"].tap()
        app.navigationBars.buttons["Settings"].tap()
        XCTAssertTrue(app.buttons["Sign In to Lobsters"].waitForExistence(timeout: 20))
        // Successful sign-out removes the account-only action while keeping
        // the public profile available to share.
        app.open(try XCTUnwrap(URL(string: "claw://open?url=\(base.absoluteString)/~test")))
        XCTAssertTrue(actions.waitForExistence(timeout: 10))
        actions.tap()
        XCTAssertTrue(app.buttons["user-profile-share"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["user-profile-sign-out"].exists)
        captureProfile("After - Signed-out profile actions", app: app)
    }

    private func copyProfileURL(in app: XCUIApplication, expected: URL) throws {
        app.buttons["user-profile-share"].tap()
        let copy = app.cells.matching(NSPredicate(format: "label == 'Copy'")).firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 10), app.debugDescription)
        let username = String(expected.lastPathComponent.dropFirst())
        XCTAssertEqual(app.otherElements["LP.CaptionBar.TopCaption"].label, username)
        XCTAssertEqual(app.otherElements["LP.CaptionBar.BottomCaption"].label, expected.host)
        captureProfile("After - Share \(username) profile URL", app: app)
        copy.tap()
    }

    func testExpandedProfileActivity() throws {
        guard ProcessInfo.processInfo.environment["RUN_PROFILE_FIELDS_TESTS"] == "1" else {
            throw XCTSkip("Requires the disposable profile fixture")
        }
        let app = configuredApplication()
        let base = try localBaseURL()
        app.launchArguments += ["-clawUITestBaseURL", base.absoluteString]
        app.launch()
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        if springboard.buttons["Open"].waitForExistence(timeout: 2) { springboard.buttons["Open"].tap() }
        app.open(try XCTUnwrap(URL(string: "claw://open?url=\(base.absoluteString)/~test")))
        if springboard.buttons["Open"].waitForExistence(timeout: 2) { springboard.buttons["Open"].tap() }
        let name = app.staticTexts["user-profile-name"]
        XCTAssertTrue(name.waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["Status"].waitForExistence(timeout: 20))
        captureProfile("After - Profile details", app: app)
        let scrollView = app.scrollViews.firstMatch
        let picker = app.segmentedControls["user-activity-picker"]
        scroll(scrollView, untilHittable: picker)
        XCTAssertTrue(picker.isHittable)
        XCTAssertTrue(app.buttons["Claw creator"].exists)
        picker.buttons["Comments"].tap()
        let comment = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "profile-comment-")).firstMatch
        scroll(scrollView, untilHittable: comment)
        XCTAssertTrue(comment.waitForExistence(timeout: 20))
        revealProfileActivity(in: scrollView)
        captureProfile("After - Comments", app: app)
        scrollView.swipeDown()
        scroll(scrollView, untilHittable: picker)
        picker.buttons["Stories"].tap()
        let story = app.staticTexts["Claw Profile Story 3"].firstMatch
        scroll(scrollView, untilHittable: story)
        XCTAssertTrue(story.waitForExistence(timeout: 10))
        revealProfileActivity(in: scrollView)
        captureProfile("After - Stories", app: app)
        scrollView.swipeDown()
        scroll(scrollView, untilHittable: picker)
        picker.buttons["Comments"].tap()
        scroll(scrollView, untilHittable: comment)
        comment.tap()
        XCTAssertTrue(app.buttons["View all comments"].waitForExistence(timeout: 20))
        captureProfile("After - Comment discussion", app: app)
    }

    private func revealProfileActivity(in scrollView: XCUIElement) {
        scrollView.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.75)).press(
            forDuration: 0.1,
            thenDragTo: scrollView.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.45))
        )
    }

    private func captureProfile(_ name: String, app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
