//
//  WebpageFetcherTests.swift
//  clawTests
//

import Combine
import SwiftUI
import XCTest
import Security
import WebKit
import StoreKitTest
import StoreKit
@testable import claw

final class WebpageFetcherTests: XCTestCase {
    @MainActor
    func testRestoredIdentityRefreshesFailedFeedAfterValidation() async throws {
        let baseURL = APIConfiguration.shared.baseURL
        XCTAssertTrue(["localhost", "127.0.0.1"].contains(baseURL.host ?? ""))
        for recoverByReconnect in [false, true] {
            for storedUsername: String? in [nil, "test"] {
                let store = LobstersCredentialStore(service: "claw.tests.refresh.\(UUID())", accessGroup: nil)
                defer { try? store.deleteCookie(for: baseURL) }
                let cookie = try XCTUnwrap(HTTPCookie(properties: [
                    .name: LobstersCredentialStore.cookieName, .value: "review-local-cookie",
                    .domain: baseURL.host!, .path: "/", .expires: Date().addingTimeInterval(3600)
                ]))
                try store.saveCookie(cookie, for: baseURL, username: storedUsername)
                let config = URLSessionConfiguration.ephemeral
                config.protocolClasses = [WebpageURLProtocol.self]
                let network = URLSession(configuration: config)
                defer { WebpageURLProtocol.requestHandler = nil; network.invalidateAndCancel() }
                var online = false
                WebpageURLProtocol.requestHandler = { request in
                    XCTAssertEqual(request.url?.host, baseURL.host)
                    if !online { throw URLError(.notConnectedToInternet) }
                    let html = "<html><body data-username='test'><ol class='stories'></ol></body></html>"
                    return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(html.utf8))
                }
                let loader = LobstersPageLoader(session: network, credentialStore: store,
                    storedCredentialPolicy: .always, throttle: LobstersRequestThrottle(minimumInterval: 0))
                let feed = HottestFetcher(pageLoader: loader)
                do { try await feed.load(); XCTFail("Expected offline failure") } catch {}
                XCTAssertTrue(feed.loadFailed)
                let dataStore = WKWebsiteDataStore.nonPersistent()
                let avatarLoader = LobstersAvatarLoader(pageLoader: loader)
                let connectivity = ConnectivityRecovery(monitor: nil)
                var refreshCount = 0
                let session = LobstersSession(credentialStore: store, pageLoader: loader,
                    webClient: LobstersWebViewClient(dataStore: dataStore),
                    storyWebClient: LobstersWebViewClient(dataStore: dataStore),
                    avatarLoader: avatarLoader,
                    contentRefresher: LobstersContentRefresher(refreshLiveContent: {
                        refreshCount += 1
                        try? await feed.load()
                    }),
                    coordinator: LobstersSessionCoordinator(), connectivity: connectivity)
                session.setEntitlementAvailable(true)
                await session.start()
                online = true
                if recoverByReconnect {
                    connectivity.update(isConnected: false)
                    XCTAssertTrue(connectivity.isOffline)
                    connectivity.update(isConnected: true)
                    XCTAssertFalse(connectivity.isOffline)
                } else {
                    session.applicationDidBecomeActive()
                }
                for _ in 0..<100 where !session.isAuthenticated || session.errorMessage != nil || feed.loadFailed {
                    try await Task.sleep(for: .milliseconds(20))
                }
                XCTAssertTrue(session.isAuthenticated)
                XCTAssertNil(session.errorMessage)
                XCTAssertFalse(feed.loadFailed, "Feed must recover after validation; stored username = \(String(describing: storedUsername))")
                XCTAssertEqual(refreshCount, 1)
                await session.start(force: true)
                await Task.yield()
                XCTAssertEqual(refreshCount, 1, "An ordinary validation must not refresh content again")
                _ = try? await avatarLoader.avatar(for: "test")
            }
        }
    }

    @MainActor
    func testVerifiedPurchaseSurvivesUnavailableProductCatalog() async throws {
        let configuration = try XCTUnwrap(Bundle(for: Self.self).url(
            forResource: "pro", withExtension: "storekit", subdirectory: "Fixtures"
        ))
        let storeKit = try SKTestSession(contentsOf: configuration)
        storeKit.resetToDefaultState()
        storeKit.disableDialogs = true
        storeKit.clearTransactions()
        defer { storeKit.clearTransactions() }
        let productID = "claw.cosmetics.yearly.renew"
        let purchase = try await storeKit.buyProduct(identifier: productID)
        await purchase.finish()

        // Wait for StoreKit's actual entitlement publication instead of invoking
        // the restore flow immediately after a fresh simulator's first purchase.
        func waitForEntitlement(_ expected: Bool) async throws {
            for _ in 0..<100 {
                var available = false
                for await result in Transaction.currentEntitlements {
                    if case .verified(let transaction) = result, transaction.productID == productID {
                        available = true
                    }
                }
                if available == expected { return }
                try await Task.sleep(for: .milliseconds(100))
            }
            throw NSError(domain: "clawTests.StoreKit", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "StoreKit did not publish the expected entitlement state: \(expected)"
            ])
        }
        try await waitForEntitlement(true)
        let connectivity = ConnectivityRecovery(monitor: nil)
        var catalogRequested = false
        var catalogUnavailable = true
        let model = StoreKitModel(defaultId: productID, ids: [], connectivity: connectivity) { ids in
            catalogRequested = true
            if catalogUnavailable { throw URLError(.notConnectedToInternet) }
            return try await Product.products(for: ids)
        }
        try await model.initialize()
        for _ in 0..<100 where !catalogRequested {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(catalogRequested)
        XCTAssertTrue(model.hasInitialized)
        XCTAssertTrue(model.owned)
        XCTAssertTrue(LobstersEntitlementStore.allowsAuthenticatedRequests)
        XCTAssertNil(model.products)

        do {
            try await model.update()
            XCTFail("The offline catalog request should fail")
        } catch {
            XCTAssertTrue(model.owned, "A catalog failure must not revoke a verified purchase")
        }
        connectivity.update(isConnected: false)
        catalogUnavailable = false
        connectivity.update(isConnected: true)
        for _ in 0..<100 where model.products == nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(model.defaultProduct?.id, productID, "Reconnect must retry the catalog automatically")
        XCTAssertTrue(model.owned)

        try storeKit.expireSubscription(productIdentifier: productID)
        try await AppStore.sync()
        // Expiration is published asynchronously. Reconnect only after StoreKit
        // reflects it, so recovery cannot race an older entitlement snapshot.
        try await waitForEntitlement(false)
        connectivity.update(isConnected: false)
        connectivity.update(isConnected: true)
        for _ in 0..<100 where model.owned {
            if model.owned { try await Task.sleep(for: .milliseconds(20)) }
        }
        XCTAssertFalse(model.owned, "An expired subscription must still lose access")
        XCTAssertFalse(LobstersEntitlementStore.allowsAuthenticatedRequests)
    }

    @MainActor
    func testColdLaunchRetainsVerifiedAccountOfflineAndRevalidatesOnReconnect() async throws {
        let baseURL = APIConfiguration.shared.baseURL
        XCTAssertTrue(["localhost", "127.0.0.1"].contains(baseURL.host ?? ""))
        let store = LobstersCredentialStore(service: "claw.tests.offline.\(UUID())", accessGroup: nil)
        defer { try? store.deleteCookie(for: baseURL) }
        let cookie = try XCTUnwrap(HTTPCookie(properties: [
            .name: LobstersCredentialStore.cookieName, .value: "offline-local-fixture",
            .domain: baseURL.host!, .path: "/", .expires: Date().addingTimeInterval(3600)
        ]))
        try store.saveCookie(cookie, for: baseURL, username: "test")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WebpageURLProtocol.self]
        let network = URLSession(configuration: config)
        defer { WebpageURLProtocol.requestHandler = nil; network.invalidateAndCancel() }
        var networkError: URLError? = URLError(.notConnectedToInternet)
        var rejected = false
        WebpageURLProtocol.requestHandler = { request in
            XCTAssertEqual(request.url?.host, baseURL.host)
            if let networkError { throw networkError }
            let url = rejected ? APIConfiguration.shared.loginURL() : request.url!
            let html = rejected
                ? "<form action='/login' method='post'><input name='email'><input name='password' type='password'></form>"
                : "<html><body data-username='test'></body></html>"
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(html.utf8))
        }
        let loader = LobstersPageLoader(session: network, credentialStore: store,
            storedCredentialPolicy: .always, throttle: LobstersRequestThrottle(minimumInterval: 0))
        let connectivity = ConnectivityRecovery(monitor: nil)
        func reopenedSession() -> LobstersSession {
            let dataStore = WKWebsiteDataStore.nonPersistent()
            let session = LobstersSession(credentialStore: store, pageLoader: loader,
                webClient: LobstersWebViewClient(dataStore: dataStore),
                storyWebClient: LobstersWebViewClient(dataStore: dataStore),
                avatarLoader: LobstersAvatarLoader(pageLoader: loader),
                contentRefresher: LobstersContentRefresher(refreshLiveContent: {}),
                coordinator: LobstersSessionCoordinator(), connectivity: connectivity)
            session.setEntitlementAvailable(true)
            return session
        }
        for code: URLError.Code in [.notConnectedToInternet, .networkConnectionLost, .timedOut, .cannotFindHost] {
            networkError = URLError(code)
            let session = reopenedSession()
            await session.start()
            XCTAssertEqual(session.state, .signedIn(username: "test"), "Cold launch with \(code)")
            XCTAssertEqual(try store.loadCookie(for: baseURL)?.username, "test")
            XCTAssertNotNil(session.errorMessage)
        }
        let session = reopenedSession()
        await session.start()
        connectivity.update(isConnected: false)
        networkError = nil
        connectivity.update(isConnected: true)
        // Fresh simulators can take several seconds to finish WebKit cookie
        // operations. Keep the wait bounded without racing that startup work.
        for _ in 0..<500 where session.errorMessage != nil {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(session.isAuthenticated)
        XCTAssertNil(session.errorMessage)
        rejected = true
        connectivity.update(isConnected: false)
        connectivity.update(isConnected: true)
        for _ in 0..<500 where session.isAuthenticated {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(session.state, .signedOut, "Confirmed server rejection must still clear the login")
        XCTAssertNil(try store.loadCookie(for: baseURL))
        let signedOut = reopenedSession()
        await signedOut.start()
        XCTAssertEqual(signedOut.state, .signedOut)
    }

    @MainActor
    func testReconnectRetriesAfterAnInflightValidationTimesOut() async throws {
        let baseURL = APIConfiguration.shared.baseURL
        let store = LobstersCredentialStore(service: "claw.tests.reconnect.\(UUID())", accessGroup: nil)
        defer { try? store.deleteCookie(for: baseURL) }
        let cookie = try XCTUnwrap(HTTPCookie(properties: [
            .name: LobstersCredentialStore.cookieName, .value: "local-reconnect-fixture",
            .domain: baseURL.host!, .path: "/", .expires: Date().addingTimeInterval(3600)
        ]))
        try store.saveCookie(cookie, for: baseURL, username: "test")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PendingWebpageURLProtocol.self]
        let network = URLSession(configuration: config)
        defer {
            PendingWebpageURLProtocol.onLoad = nil
            network.invalidateAndCancel()
        }
        let requestStarted = expectation(description: "Validation started before reconnect")
        let retried = expectation(description: "Validation retried after timeout")
        let recovered = expectation(description: "Reconnected validation finished installing the account")
        let settingsRequests = StoryRequestCounter()
        var pending: PendingWebpageURLProtocol?
        PendingWebpageURLProtocol.onLoad = { request in
            XCTAssertTrue(["localhost", "127.0.0.1"].contains(request.request.url?.host ?? ""))
            if request.request.url?.path == "/settings" {
                settingsRequests.increment()
                // Exhaust the loader's three read-only attempts before the
                // pending reconnect starts a new session validation.
                if settingsRequests.count <= 3 {
                    if settingsRequests.count == 1 {
                        pending = request
                        requestStarted.fulfill()
                    } else {
                        request.fail(with: URLError(.timedOut))
                    }
                    return
                }
                retried.fulfill()
            }
            request.respond(with: "<html><body data-username='test'></body></html>")
        }
        let loader = LobstersPageLoader(session: network, credentialStore: store,
            storedCredentialPolicy: .always, throttle: LobstersRequestThrottle(minimumInterval: 0))
        let connectivity = ConnectivityRecovery(monitor: nil)
        let dataStore = WKWebsiteDataStore.nonPersistent()
        let avatarLoader = LobstersAvatarLoader(pageLoader: loader)
        // Resolve the absent avatar before recovery, so teardown cannot race
        // the deferred profile read at the end of session validation.
        _ = try await avatarLoader.avatar(for: "test")
        let session = LobstersSession(credentialStore: store, pageLoader: loader,
            webClient: LobstersWebViewClient(dataStore: dataStore),
            storyWebClient: LobstersWebViewClient(dataStore: dataStore),
            avatarLoader: avatarLoader,
            contentRefresher: LobstersContentRefresher(refreshLiveContent: {}),
            coordinator: LobstersSessionCoordinator(), connectivity: connectivity)
        session.setEntitlementAvailable(true)
        defer { session.setEntitlementAvailable(false) }
        let recovery = session.$errorMessage.sink { error in
            if error == nil, settingsRequests.count == 4, session.isAuthenticated {
                recovered.fulfill()
            }
        }
        defer { recovery.cancel() }
        let startup = Task { await session.start() }
        defer { startup.cancel() }
        await fulfillment(of: [requestStarted], timeout: 15)
        connectivity.update(isConnected: false)
        connectivity.update(isConnected: true)
        connectivity.update(isConnected: true)
        try XCTUnwrap(pending).fail(with: URLError(.timedOut))
        await startup.value
        // Cookie installation uses WebKit's other process. Wait for the
        // published recovery instead of assuming it finishes within five seconds.
        await fulfillment(of: [retried, recovered], timeout: 15)
        XCTAssertEqual(session.state, .signedIn(username: "test"))
        XCTAssertNil(session.errorMessage)
        XCTAssertEqual(settingsRequests.count, 4, "Repeated reachable updates must not cause a request storm")
        XCTAssertEqual(try store.loadCookie(for: baseURL)?.username, "test")
    }

    @MainActor
    func testExpiredCookiesRequireLoginOnForeground() async throws {
        let baseURL = APIConfiguration.shared.baseURL
        guard ["localhost", "127.0.0.1"].contains(baseURL.host ?? "") else {
            throw XCTSkip("Session tests only run against local Lobsters.")
        }
        let store = LobstersCredentialStore(service: "claw.tests.expiry.\(UUID())", accessGroup: nil)
        defer { try? store.deleteCookie(for: baseURL) }
        let cookie = try XCTUnwrap(HTTPCookie(properties: [
            .name: LobstersCredentialStore.cookieName, .value: "expiring-local-fixture",
            .domain: baseURL.host!, .path: "/", .expires: Date().addingTimeInterval(10)
        ]))
        try store.saveCookie(cookie, for: baseURL)
        let dataStore = WKWebsiteDataStore.nonPersistent()
        let feed = LobstersWebViewClient(dataStore: dataStore)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WebpageURLProtocol.self]
        let network = URLSession(configuration: config)
        defer { WebpageURLProtocol.requestHandler = nil; network.invalidateAndCancel() }
        WebpageURLProtocol.requestHandler = { request in
            (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
             Data("<html><body data-username='test'></body></html>".utf8))
        }
        let loader = LobstersPageLoader(session: network, credentialStore: store,
            storedCredentialPolicy: .always, throttle: LobstersRequestThrottle(minimumInterval: 0))
        let session = LobstersSession(credentialStore: store, pageLoader: loader,
            webClient: feed, storyWebClient: LobstersWebViewClient(dataStore: dataStore),
            avatarLoader: LobstersAvatarLoader(pageLoader: loader),
            // Session expiry must not refresh global feeds or fetchers owned by
            // the next test after this test's session has been released.
            contentRefresher: LobstersContentRefresher(refreshLiveContent: {}),
            coordinator: LobstersSessionCoordinator())
        session.setEntitlementAvailable(true)
        await session.start()
        XCTAssertTrue(session.isAuthenticated)
        // Exercise foreground validation after its 60-second freshness window
        // and the cookie expiry have both elapsed.
        try await Task.sleep(for: .seconds(61))
        XCTAssertNil(try store.loadCookie(for: baseURL))
        let remainingCookies = await feed.allCookies()
        XCTAssertFalse(remainingCookies.contains { cookie in
            guard let stored = StoredLobstersCookie(cookie, for: baseURL) else { return false }
            return !stored.isExpired
        })
        session.errorMessage = "An earlier temporary verification error"
        session.applicationDidBecomeActive()
        for _ in 0..<100 where session.isAuthenticated {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(session.state, .signedOut, "Expired cookies must request login again")
        XCTAssertNil(session.errorMessage)
        XCTAssertNil(try store.loadCookie(for: baseURL))
    }

    @MainActor
    func testUnverifiedPagesAndErrorsKeepBrowserCookiesAndSavedLogin() async throws {
        let baseURL = APIConfiguration.shared.baseURL
        let store = LobstersCredentialStore(service: "claw.tests.preserve.\(UUID())", accessGroup: nil)
        defer { try? store.deleteCookie(for: baseURL) }
        let cookie = try XCTUnwrap(HTTPCookie(properties: [
            .name: LobstersCredentialStore.cookieName, .value: "saved-local-session",
            .domain: baseURL.host!, .path: "/", .expires: Date().addingTimeInterval(3600)
        ]))
        let preference = try XCTUnwrap(HTTPCookie(properties: [
            .name: "test_preference", .value: "keep-me", .domain: baseURL.host!, .path: "/"
        ]))
        let dataStore = WKWebsiteDataStore.nonPersistent()
        let feed = LobstersWebViewClient(dataStore: dataStore)
        let story = LobstersWebViewClient(dataStore: dataStore)
        await feed.setCookie(cookie)
        await feed.setCookie(preference)
        // Keychain may still contain an older cookie after WebKit rotates it.
        let olderCookie = try XCTUnwrap(HTTPCookie(properties: [
            .name: LobstersCredentialStore.cookieName, .value: "older-copy",
            .domain: baseURL.host!, .path: "/"
        ]))
        try store.saveCookie(olderCookie, for: baseURL)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WebpageURLProtocol.self]
        let network = URLSession(configuration: config)
        defer {
            WebpageURLProtocol.requestHandler = nil
            network.invalidateAndCancel()
        }
        var html = "<html><body data-username='test'></body></html>"
        var status = 200
        var networkError: Error?
        WebpageURLProtocol.requestHandler = { request in
            if request.value(forHTTPHeaderField: "Cookie") == "lobster_trap=anonymous-replacement" {
                let loginForm = "<form action='/login' method='post'><input name='email'><input name='password' type='password'></form>"
                return (HTTPURLResponse(url: APIConfiguration.shared.loginURL(), statusCode: 200,
                                        httpVersion: nil, headerFields: nil)!, Data(loginForm.utf8))
            }
            if request.url?.path == "/settings" {
                XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "lobster_trap=saved-local-session")
            }
            if let networkError { throw networkError }
            return (HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!, Data(html.utf8))
        }
        let loader = LobstersPageLoader(session: network, credentialStore: store,
                                       storedCredentialPolicy: .never,
                                       throttle: LobstersRequestThrottle(minimumInterval: 0))
        let session = LobstersSession(credentialStore: store, pageLoader: loader,
                                     webClient: feed, storyWebClient: story,
                                     avatarLoader: LobstersAvatarLoader(pageLoader: loader),
                                     contentRefresher: LobstersContentRefresher(refreshLiveContent: {}),
                                     coordinator: LobstersSessionCoordinator())
        session.setEntitlementAvailable(true)
        await session.start()
        XCTAssertTrue(session.isAuthenticated)
        XCTAssertEqual(try store.loadCookie(for: baseURL)?.value, cookie.value)

        let anonymousReplacement = try XCTUnwrap(HTTPCookie(properties: [
            .name: cookie.name, .value: "anonymous-replacement", .domain: baseURL.host!, .path: "/"
        ]))
        await feed.setCookie(anonymousReplacement)
        await session.start(force: true)
        XCTAssertTrue(session.isAuthenticated, "Rejecting the browser cookie must still try the valid recovery copy")
        XCTAssertEqual(try store.loadCookie(for: baseURL)?.value, cookie.value)
        let recovered = await feed.allCookies()
        XCTAssertTrue(recovered.contains { $0.name == cookie.name && $0.value == cookie.value })

        html = "<html><body>Unexpected maintenance page</body></html>"
        for code in [200, 401, 403, 500, 502, 503, 504] {
            status = code
            await session.start(force: true)
            XCTAssertTrue(session.isAuthenticated, "HTTP \(code) must not clear a confirmed login")
            XCTAssertEqual(try store.loadCookie(for: baseURL)?.value, cookie.value)
            let cookies = await feed.allCookies()
            XCTAssertTrue(cookies.contains { $0.name == cookie.name && $0.value == cookie.value })
            XCTAssertTrue(cookies.contains { $0.name == preference.name && $0.value == preference.value })
        }
        networkError = URLError(.notConnectedToInternet)
        await session.start(force: true)
        XCTAssertTrue(session.isAuthenticated)
        XCTAssertNotNil(try store.loadCookie(for: baseURL))
        networkError = nil
        status = 429
        await session.start(force: true)
        XCTAssertTrue(session.isAuthenticated)
        XCTAssertNotNil(try store.loadCookie(for: baseURL))

        session.setEntitlementAvailable(false)
        XCTAssertNotNil(try store.loadCookie(for: baseURL), "Entitlement changes are not sign-out")
        let retainedCookies = await feed.allCookies()
        XCTAssertTrue(retainedCookies.contains { $0.name == cookie.name })
    }

    @MainActor
    func testNativeHTMLAndDataRequestsReuseLoginOnlyOnConfiguredOrigin() async throws {
        let baseURL = APIConfiguration.shared.baseURL
        let store = LobstersCredentialStore(service: "claw.tests.native-cookie.\(UUID())", accessGroup: nil)
        defer { try? store.deleteCookie(for: baseURL) }
        let cookie = try XCTUnwrap(HTTPCookie(properties: [
            .name: LobstersCredentialStore.cookieName, .value: "native-cookie",
            .domain: baseURL.host!, .path: "/"
        ]))
        try store.saveCookie(cookie, for: baseURL)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WebpageURLProtocol.self]
        let network = URLSession(configuration: config)
        let loader = LobstersPageLoader(session: network, credentialStore: store,
                                       storedCredentialPolicy: .always,
                                       throttle: LobstersRequestThrottle(minimumInterval: 0))
        WebpageURLProtocol.requestHandler = { request in
            let expected = APIConfiguration.shared.isLobstersURL(request.url) ? "lobster_trap=native-cookie" : nil
            XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), expected)
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data("{}".utf8))
        }
        defer {
            WebpageURLProtocol.requestHandler = nil
            network.invalidateAndCancel()
        }
        _ = try await loader.load(baseURL)
        _ = try await loader.data(from: APIConfiguration.shared.userStoriesURL(username: "test", page: 1))
        var other = URLComponents(url: baseURL, resolvingAgainstBaseURL: false)!
        other.port = (other.port ?? 80) + 1
        _ = try await loader.data(from: try XCTUnwrap(other.url))
    }

    func testRateLimitRetryHeadersAndExpiry() throws {
        let url = URL(string: "http://localhost:3000/")!
        let now = Date(timeIntervalSince1970: 1_700_000_000)
        let cases: [([String: String], TimeInterval)] = [
            (["Retry-After": "12"], 12),
            (["Retry-After": "Tue, 14 Nov 2023 22:14:20 GMT"], 60),
            (["RateLimit-Reset": "1700000030"], 30),
            (["Retry-After": "5", "RateLimit-Reset": "1700000030"], 30),
            (["Retry-After": "invalid"], 60),
            (["RateLimit-Reset": "1699999999"], 60)
        ]
        for (headers, expected) in cases {
            let response = HTTPURLResponse(url: url, statusCode: 429, httpVersion: nil, headerFields: headers)!
            let throttle = LobstersRequestThrottle(minimumInterval: 0)
            XCTAssertNotNil(throttle.observe(response, now: now))
            XCTAssertThrowsError(try throttle.check(url, now: now))
            XCTAssertNoThrow(try throttle.check(url, now: now.addingTimeInterval(expected)))
            XCTAssertEqual(LobstersRequestThrottle.retryDate(for: response, now: now), now.addingTimeInterval(expected))
            XCTAssertNoThrow(try throttle.check(URL(string: "http://localhost:3001/")!, now: now))
        }
    }

    @MainActor
    func testRateLimitStopsQueuedRequestsAcrossLoaders() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WebpageURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let throttle = LobstersRequestThrottle(minimumInterval: 0.1)
        let first = LobstersPageLoader(session: session, storedCredentialPolicy: .never, throttle: throttle)
        let second = LobstersPageLoader(session: session, storedCredentialPolicy: .never, throttle: throttle)
        let url = URL(string: "http://localhost:3000/")!
        var requestCount = 0
        WebpageURLProtocol.requestHandler = { request in
            requestCount += 1
            return (HTTPURLResponse(url: request.url!, statusCode: 429, httpVersion: nil, headerFields: ["Retry-After": "60"])!, Data())
        }
        defer {
            WebpageURLProtocol.requestHandler = nil
            session.invalidateAndCancel()
        }
        let requests = [
            Task { try await first.data(from: url) },
            Task { try await second.data(from: url.appendingPathComponent("avatar")) },
            Task { Data(try await first.load(url).html.utf8) }
        ]
        for request in requests {
            do {
                _ = try await request.value
                XCTFail("Expected a rate-limit error")
            } catch LobstersPageLoaderError.rateLimited {
                // One server response must stop the rest of the queued burst.
            }
        }
        XCTAssertEqual(requestCount, 1)
    }

    @MainActor
    func testRequestPacingAndCancellation() async throws {
        let throttle = LobstersRequestThrottle(minimumInterval: 0.1)
        let url = URL(string: "http://localhost:3000/")!
        try await throttle.acquire(url)
        let cancelled = Task { try await throttle.acquire(url) }
        cancelled.cancel()
        do {
            try await cancelled.value
            XCTFail("A cancelled request must not run")
        } catch is CancellationError {}
        let start = ContinuousClock.now
        try await throttle.acquire(url)
        XCTAssertGreaterThanOrEqual(start.duration(to: .now), .milliseconds(80))
    }

    @MainActor
    func testFetchBuildsHTMLRequest() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WebpageURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let fetcher = WebpageFetcher(session: session)
        let url = URL(string: "https://lobste.rs/s/test/a_story")!

        WebpageURLProtocol.requestHandler = { request in
            XCTAssertEqual(
                request.value(forHTTPHeaderField: "Accept"),
                "text/html,application/xhtml+xml"
            )
            XCTAssertFalse(
                try XCTUnwrap(request.value(forHTTPHeaderField: "User-Agent")).isEmpty
            )

            let response = HTTPURLResponse(
                url: url,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "text/html; charset=utf-8"]
            )!
            return (response, Data("<html><body>Claw</body></html>".utf8))
        }
        defer {
            WebpageURLProtocol.requestHandler = nil
            session.invalidateAndCancel()
        }

        let webpage = try await fetcher.fetch(url)

        XCTAssertEqual(webpage.url, url)
        XCTAssertEqual(webpage.html, "<html><body>Claw</body></html>")
        XCTAssertEqual(webpage.response.statusCode, 200)
    }

    @MainActor
    func testReloadingLiveStoryFetchersRefreshesRetainedStory() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WebpageURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let webpageFetcher = WebpageFetcher(session: session)
        let storyURL = APIConfiguration.shared.storyURL(shortId: "test01")
        var title = "Anonymous story"

        WebpageURLProtocol.requestHandler = { request in
            let response = HTTPURLResponse(
                url: request.url ?? storyURL,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "text/html; charset=utf-8"]
            )!
            let html = """
            <ol class="stories">
              <li data-shortid="test01" class="story">
                <div class="voters"><a class="upvoter" title="1">1</a></div>
                <div class="details">
                  <span class="link"><a class="u-url" href="/s/test01/story">\(title)</a></span>
                  <div class="byline"><a href="/~alice">alice</a></div>
                </div>
              </li>
            </ol>
            """
            return (response, Data(html.utf8))
        }
        defer {
            WebpageURLProtocol.requestHandler = nil
            session.invalidateAndCancel()
            StoryFetcher.cachedStories.removeAll()
        }

        let fetcher = StoryFetcher("test01", webpageFetcher: webpageFetcher)
        let unvisited = StoryFetcher("unvisited", webpageFetcher: webpageFetcher)
        try await fetcher.load()
        try await assertEventually(
            "Anonymous story",
            isLoadedBy: fetcher
        )
        let initialRequestTime = try XCTUnwrap(fetcher.story?.swipeState.requestStartedAt)

        title = "Authenticated story"
        StoryFetcher.cachedStories.removeAll()
        await StoryFetcher.reloadLiveFetchers()
        XCTAssertNil(unvisited.story, "Constructing a navigation destination must not request it")

        try await assertEventually(
            "Authenticated story",
            isLoadedBy: fetcher
        )
        XCTAssertGreaterThan(try XCTUnwrap(fetcher.story?.swipeState.requestStartedAt), initialRequestTime)
    }

    @MainActor
    func testStoryFetcherRejectsPageURLFromDifferentOrigin() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WebpageURLProtocol.self]
        let session = URLSession(configuration: configuration)
        let webpageFetcher = WebpageFetcher(
            session: session,
            storedCredentialPolicy: .never
        )
        let configuredURL = APIConfiguration.shared.storyURL(shortId: "test01")
        var otherOrigin = URLComponents(
            url: configuredURL,
            resolvingAgainstBaseURL: false
        )!
        otherOrigin.port = (configuredURL.port ?? 80) + 1
        let untrustedPageURL = try XCTUnwrap(otherOrigin.url)
        var requestedURL: URL?

        WebpageURLProtocol.requestHandler = { request in
            requestedURL = request.url
            let response = HTTPURLResponse(
                url: request.url ?? configuredURL,
                statusCode: 200,
                httpVersion: nil,
                headerFields: ["Content-Type": "text/html; charset=utf-8"]
            )!
            let html = """
            <ol class="stories">
              <li data-shortid="test01" class="story">
                <div class="voters"><a class="upvoter" title="1">1</a></div>
                <div class="details">
                  <span class="link"><a class="u-url" href="/s/test01/story">Story</a></span>
                  <div class="byline"><a href="/~alice">alice</a></div>
                </div>
              </li>
            </ol>
            """
            return (response, Data(html.utf8))
        }
        defer {
            WebpageURLProtocol.requestHandler = nil
            session.invalidateAndCancel()
            StoryFetcher.cachedStories.removeAll()
        }

        let fetcher = StoryFetcher("test01", webpageFetcher: webpageFetcher)
        fetcher.pageURL = untrustedPageURL
        try await fetcher.load()

        XCTAssertEqual(requestedURL, configuredURL)
        XCTAssertEqual(fetcher.story?.short_id, "test01")
    }

    @MainActor
    private func assertEventually(
        _ expectedTitle: String,
        isLoadedBy fetcher: StoryFetcher
    ) async throws {
        for _ in 0..<100 {
            if fetcher.story?.title == expectedTitle {
                return
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail(
            "Expected retained story title \(expectedTitle), got \(fetcher.story?.title ?? "nil")"
        )
    }
}

private final class WebpageURLProtocol: URLProtocol {
    static var requestHandler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool {
        true
    }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest {
        request
    }

    override func startLoading() {
        guard let requestHandler = Self.requestHandler else {
            client?.urlProtocol(
                self,
                didFailWithError: URLError(.resourceUnavailable)
            )
            return
        }

        do {
            let (response, data) = try requestHandler(request)
            client?.urlProtocol(
                self,
                didReceive: response,
                cacheStoragePolicy: .notAllowed
            )
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private final class PendingWebpageURLProtocol: URLProtocol {
    static var onStart: ((URLRequest) -> Void)?
    static var onLoad: ((PendingWebpageURLProtocol) -> Void)?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        Self.onStart?(request)
        Self.onLoad?(self)
    }
    override func stopLoading() {}

    func fail(with error: Error) {
        client?.urlProtocol(self, didFailWithError: error)
    }

    func respond(with html: String) {
        let response = HTTPURLResponse(url: request.url!, statusCode: 200,
            httpVersion: nil, headerFields: ["Content-Type": "text/html"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(html.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
}

extension WebpageFetcherTests {
    @MainActor
    func testWidgetCacheIsolatesAccountsAndRejectsLateWrites() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WebpageURLProtocol.self]
        config.httpCookieStorage = nil
        let session = URLSession(configuration: config)
        defer {
            WebpageURLProtocol.requestHandler = nil
            session.invalidateAndCancel()
        }
        let suite = "claw.tests.widgets.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let store = LobstersCredentialStore(service: suite, accessGroup: nil)
        let server = APIConfiguration.shared.baseURL
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? store.deleteCookie(for: server)
        }
        func signIn(_ username: String?) throws {
            let cookie = try XCTUnwrap(HTTPCookie(properties: [
                .name: LobstersCredentialStore.cookieName, .value: UUID().uuidString,
                .domain: server.host!, .path: "/"
            ]))
            try store.saveCookie(cookie, for: server, username: username)
        }

        for feed in [WidgetFeed.hottest, .newest, .tags] {
            let tags = feed == .tags ? ["swift"] : []
            func cache(_ policy: LobstersStoredCredentialPolicy = .always) -> WidgetCache {
                WidgetCache(feed: feed, tags: tags, credentialStore: store, policy: policy, defaults: defaults)
            }
            let suffix = tags.isEmpty ? "" : "-swift"
            let key = "\(feed.rawValue)-widget-stories-v3-\(server.absoluteString)\(suffix)"
            defaults.set(try JSONEncoder().encode([NewestStory.placeholder]), forKey: key)
            XCTAssertNil(cache().load(), "Legacy entries have no owner")
            try signIn("alice")
            let alice = cache()
            alice.save([.placeholder])
            try signIn("alice")
            XCTAssertEqual(cache().load(), [.placeholder], "Cookie rotation preserves offline fallback")
            XCTAssertNil(cache(.never).load())

            let expectedCookie = try XCTUnwrap(store.loadCookie(for: server))
            WebpageURLProtocol.requestHandler = { request in
                XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), expectedCookie.requestHeaderValue)
                try signIn("bob")
                let response = HTTPURLResponse(url: request.url!, statusCode: 200,
                    httpVersion: nil, headerFields: nil)!
                return (response, Data("<ol class='stories'></ol>".utf8))
            }
            do {
                _ = try await alice.refresh(session: session)
                XCTFail("A response for the previous account must not reach the timeline")
            } catch is CancellationError {}
            XCTAssertNil(alice.load())
            XCTAssertNil(cache().load())
            let bob = cache()
            bob.save([])
            alice.save([.placeholder])
            XCTAssertEqual(cache().load(), [])

            try store.deleteCookie(for: server)
            XCTAssertNil(bob.load())
            XCTAssertNil(cache().load())
            cache().save([.placeholder])
            bob.save([])
            XCTAssertEqual(cache().load(), [.placeholder])

            try signIn(nil)
            let unverified = cache()
            XCTAssertNil(unverified.load(), "An unverified cookie is not anonymous")
            WebpageURLProtocol.requestHandler = { request in
                XCTAssertNil(request.value(forHTTPHeaderField: "Cookie"))
                let response = HTTPURLResponse(url: request.url!, statusCode: 200,
                    httpVersion: nil, headerFields: nil)!
                return (response, Data("<ol class='stories'></ol>".utf8))
            }
            let publicFeed = try await unverified.refresh(session: session)
            XCTAssertTrue(publicFeed.stories.isEmpty)
            XCTAssertNil(unverified.load())
            try store.deleteCookie(for: server)
            XCTAssertEqual(cache().load(), [.placeholder])
        }
    }

    @MainActor
    func testVerifiedLegacySessionPreservesWidgetFallbackThroughRenewal() throws {
        let server = try XCTUnwrap(URL(string: "http://localhost:3093"))
        let suite = "claw.tests.widgets.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let store = LobstersCredentialStore(service: suite, accessGroup: nil)
        defer {
            defaults.removePersistentDomain(forName: suite)
            try? store.deleteCookie(for: server)
        }

        // Before session IDs, verified Keychain entries contained only the
        // cookie and username. The widget can run before the upgraded app.
        let legacy = """
        {"name":"lobster_trap","value":"old","domain":"localhost","path":"/",
         "isSecure":false,"isHTTPOnly":true,"username":"alice"}
        """
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: suite,
            kSecAttrAccount as String: "localhost:3093",
            kSecValueData as String: Data(legacy.utf8)
        ]
        XCTAssertEqual(SecItemAdd(query as CFDictionary, nil), errSecSuccess)
        XCTAssertEqual(try store.loadCookie(for: server)?.username, "alice")

        func caches() -> [WidgetCache] {
            [WidgetFeed.hottest, .newest, .tags].map { feed in
                WidgetCache(feed: feed, tags: feed == .tags ? ["swift"] : [], baseURL: server,
                            credentialStore: store, policy: .always, defaults: defaults)
            }
        }
        let original = caches()
        for cache in original { cache.save([.placeholder]) }
        let renewed = try XCTUnwrap(HTTPCookie(properties: [
            .name: LobstersCredentialStore.cookieName, .value: "renewed",
            .domain: "localhost", .path: "/"
        ]))
        try store.saveCookie(renewed, for: server, username: "alice")
        XCTAssertEqual(try store.loadCookie(for: server)?.value, "renewed")
        for cache in caches() { XCTAssertEqual(cache.load(), [.placeholder]) }

        try store.deleteCookie(for: server)
        try store.saveCookie(renewed, for: server, username: "alice")
        for cache in original { cache.save([]) }
        for cache in caches() { XCTAssertNil(cache.load()) }
    }

    @MainActor
    func testWidgetRejectsResponseAfterSameAccountSignsBackIn() async throws {
        let server = APIConfiguration.shared.baseURL
        let suite = "claw.tests.widgets.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let store = LobstersCredentialStore(service: suite, accessGroup: nil)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WebpageURLProtocol.self]
        config.httpCookieStorage = nil
        let session = URLSession(configuration: config)
        defer {
            WebpageURLProtocol.requestHandler = nil
            session.invalidateAndCancel()
            defaults.removePersistentDomain(forName: suite)
            try? store.deleteCookie(for: server)
        }
        let cookie = try XCTUnwrap(HTTPCookie(properties: [
            .name: LobstersCredentialStore.cookieName, .value: "local-session",
            .domain: server.host!, .path: "/"
        ]))
        for feed in [WidgetFeed.hottest, .newest, .tags] {
            func cache() -> WidgetCache {
                WidgetCache(feed: feed, tags: feed == .tags ? ["swift"] : [],
                            credentialStore: store, policy: .always, defaults: defaults)
            }
            try store.saveCookie(cookie, for: server, username: "alice")
            let original = cache()
            original.save([.placeholder])
            WebpageURLProtocol.requestHandler = { request in
                try store.deleteCookie(for: server)
                // Even an identical cookie must not revive a signed-out session.
                try store.saveCookie(cookie, for: server, username: "alice")
                let response = HTTPURLResponse(url: request.url!, statusCode: 200,
                    httpVersion: nil, headerFields: nil)!
                return (response, Data("<ol class='stories'></ol>".utf8))
            }
            do {
                _ = try await original.refresh(session: session)
                XCTFail("The previous login's response reached the timeline")
            } catch is CancellationError {}
            XCTAssertNil(cache().load())
            cache().save([.placeholder])
            original.save([])
            XCTAssertEqual(cache().load(), [.placeholder])
        }
    }

    @MainActor
    func testLocalWidgetRefresh() async throws {
        guard ["localhost", "127.0.0.1"].contains(APIConfiguration.shared.baseURL.host) else {
            throw XCTSkip("Widget integration requires the local Lobsters server")
        }
        let suite = "claw.tests.widgets.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var tags = [String]()
        for feed in [WidgetFeed.hottest, .newest, .tags] {
            let cache = WidgetCache(feed: feed, tags: tags, policy: .never, defaults: defaults)
            let result: ParsedStoryList
            do {
                result = try await cache.refresh()
            } catch let error as URLError where error.code == .cannotConnectToHost {
                throw XCTSkip("The disposable local Lobsters server is not running.")
            }
            XCTAssertFalse(result.stories.isEmpty)
            XCTAssertEqual(result.skippedStoryCount, 0)
            XCTAssertEqual(cache.load(), Array(result.stories.prefix(10)))
            if feed == .newest {
                tags = [try XCTUnwrap(result.stories.first?.tags.first)]
            }
        }
    }

    @MainActor
    func testWidgetCacheBoundsTagSelectionsByLastSuccessfulSave() throws {
        let suite = "claw.tests.widgets.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let server = try XCTUnwrap(URL(string: "http://localhost:3043"))
        func cache(_ index: Int) -> WidgetCache {
            WidgetCache(feed: .tags, tags: ["swift", "tag\(index)"], baseURL: server, defaults: defaults)
        }
        let hottest = WidgetCache(feed: .hottest, baseURL: server, defaults: defaults)
        let newest = WidgetCache(feed: .newest, baseURL: server, defaults: defaults)
        hottest.save([.placeholder])
        newest.save([])
        let stories = (0..<15).map { index in
            var story = NewestStory.placeholder
            story.short_id = String(index)
            return story
        }
        for index in 0..<10 { cache(index).save(stories) }
        XCTAssertEqual(cache(0).load(), Array(stories.prefix(10)))
        cache(0).save([])
        cache(10).save(stories)
        XCTAssertEqual(cache(0).load(), [])
        XCTAssertNil(cache(1).load())
        for index in 2...10 { XCTAssertEqual(cache(index).load()?.count, 10) }
        XCTAssertEqual(hottest.load(), [.placeholder])
        XCTAssertEqual(newest.load(), [])
    }

    @MainActor
    func testWidgetCachePrunesUnindexedTagsAndKeepsOriginsSeparate() throws {
        let suite = "claw.tests.widgets.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefix = "tags-widget-stories-v3-"
        let data = try JSONEncoder().encode([NewestStory.placeholder])
        for index in 0..<15 {
            defaults.set(data, forKey: "\(prefix)http://localhost:3043-tag\(index)")
        }
        let first = try XCTUnwrap(URL(string: "http://localhost:3043"))
        let second = try XCTUnwrap(URL(string: "http://localhost:3044"))
        let a = WidgetCache(feed: .tags, tags: ["swift"], baseURL: first, defaults: defaults)
        let b = WidgetCache(feed: .tags, tags: ["swift"], baseURL: second, defaults: defaults)
        a.save([.placeholder])
        XCTAssertNil(b.load())
        b.save([])
        XCTAssertEqual(a.load(), [.placeholder])
        XCTAssertEqual(b.load(), [])
        XCTAssertEqual(defaults.dictionaryRepresentation().keys.filter { $0.hasPrefix(prefix) }.count, 10)
    }

    private static let partialFeedHTML = """
    <ol class='stories'>
      <li class='story' data-shortid='good'><h2 class='link'><a class='u-url' href='/s/good'>Good</a></h2></li>
      <li class='story' data-shortid='broken'>Changed title markup</li>
    </ol>
    """

    @MainActor
    func testReturningToFeedBeforeCancellationFinishesRetriesOnce() async throws {
        try await checkRapidReturn(afterFailure: false)
        try await checkRapidReturn(afterFailure: true)
    }

    @MainActor
    private func checkRapidReturn(afterFailure: Bool) async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PendingWebpageURLProtocol.self]
        let session = URLSession(configuration: config)
        let loader = LobstersPageLoader(session: session, storedCredentialPolicy: .never,
            throttle: LobstersRequestThrottle(minimumInterval: 0))
        let tags = ["rapid-return"]
        defer {
            PendingWebpageURLProtocol.onLoad = nil
            session.invalidateAndCancel()
            TagStoryFetcher.cachedStories[tags] = nil
        }
        let fetchers: [GenericArrayFetcher<NewestStory>] = [
            HottestFetcher(pageLoader: loader), NewestFetcher(pageLoader: loader),
            TagStoryFetcher(tags: tags, pageLoader: loader)
        ]
        for fetcher in fetchers {
            if afterFailure {
                PendingWebpageURLProtocol.onLoad = { $0.respond(with: "<html>Error</html>") }
                do {
                    try await fetcher.loadIfEmpty()
                    XCTFail("Invalid markup should fail the initial request")
                } catch StoryListHTMLParserError.missingStories {}
                XCTAssertTrue(fetcher.loadFailed)
            }
            let started = expectation(description: "Initial feed request started")
            let requests = StoryRequestCounter()
            PendingWebpageURLProtocol.onLoad = { request in
                XCTAssertTrue(["localhost", "127.0.0.1"].contains(request.request.url?.host ?? ""))
                requests.increment()
                if requests.count == 1 {
                    started.fulfill()
                } else {
                    request.respond(with: Self.partialFeedHTML)
                }
            }
            let first = Task { try await fetcher.loadIfEmpty() }
            await fulfillment(of: [started], timeout: 5)
            first.cancel()
            // Reappear on the main actor before the cancelled load can run its defer.
            XCTAssertTrue(fetcher.isLoading)
            try await fetcher.loadIfEmpty()
            await assertCancelled(first)
            XCTAssertEqual(requests.count, 2)
            XCTAssertEqual(fetcher.items.map(\.short_id), ["good"])
            XCTAssertFalse(fetcher.isLoading)
            XCTAssertFalse(fetcher.loadFailed)
        }
    }

    @MainActor
    func testOverlappingFeedAppearancesDoNotRetrySuccessOrFailure() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PendingWebpageURLProtocol.self]
        let session = URLSession(configuration: config)
        defer { PendingWebpageURLProtocol.onLoad = nil; session.invalidateAndCancel() }
        let loader = LobstersPageLoader(session: session, storedCredentialPolicy: .never,
            throttle: LobstersRequestThrottle(minimumInterval: 0))
        for shouldFail in [false, true] {
            let fetcher = HottestFetcher(pageLoader: loader)
            let started = expectation(description: "Initial feed request started")
            var pending: PendingWebpageURLProtocol?
            PendingWebpageURLProtocol.onLoad = { request in
                pending = request
                started.fulfill()
            }
            let first = Task { try await fetcher.loadIfEmpty() }
            await fulfillment(of: [started], timeout: 5)
            let request = try XCTUnwrap(pending)
            PendingWebpageURLProtocol.onLoad = { request in
                XCTFail("A second appearance must reuse the first request")
                request.respond(with: Self.partialFeedHTML)
            }
            Task { @MainActor in
                request.respond(with: shouldFail ? "<html>Error</html>" : Self.partialFeedHTML)
            }
            try await fetcher.loadIfEmpty()
            do {
                try await first.value
                XCTAssertFalse(shouldFail)
            } catch StoryListHTMLParserError.missingStories {
                XCTAssertTrue(shouldFail)
            }
            XCTAssertEqual(fetcher.loadFailed, shouldFail)
            XCTAssertEqual(fetcher.hasLoadedContent, !shouldFail)
        }
    }

    @MainActor
    func testCancelledFeedLoadsLeaveTheFeedReadyToRetry() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WebpageURLProtocol.self]
        let session = URLSession(configuration: config)
        let loader = LobstersPageLoader(
            session: session, storedCredentialPolicy: .never,
            throttle: LobstersRequestThrottle(minimumInterval: 0)
        )
        let tags = ["cancellation"]
        defer {
            WebpageURLProtocol.requestHandler = nil
            session.invalidateAndCancel()
            TagStoryFetcher.cachedStories[tags] = nil
        }
        let fetchers: [GenericArrayFetcher<NewestStory>] = [
            HottestFetcher(pageLoader: loader), NewestFetcher(pageLoader: loader),
            TagStoryFetcher(tags: tags, pageLoader: loader)
        ]
        for fetcher in fetchers {
            // Leaving a tab before the request starts cancels the throttle wait.
            let task = Task { @MainActor in try await fetcher.loadIfEmpty() }
            task.cancel()
            await assertCancelled(task)
            XCTAssertFalse(fetcher.isLoading)
            XCTAssertTrue(fetcher.hasRequestedContent)
            XCTAssertFalse(fetcher.hasLoadedContent)
            XCTAssertFalse(fetcher.hasAttemptedLoad)
            XCTAssertFalse(fetcher.loadFailed)

            // A live appearance can receive cancellation from URLSession itself.
            // If both attempts are interrupted, show the recoverable empty state.
            let interrupted = StoryRequestCounter()
            WebpageURLProtocol.requestHandler = { _ in
                interrupted.increment()
                throw URLError(.cancelled)
            }
            await assertCancelled(Task { try await fetcher.loadIfEmpty() })
            XCTAssertEqual(interrupted.count, 2)
            XCTAssertTrue(fetcher.hasAttemptedLoad)
            XCTAssertTrue(fetcher.loadFailed)
            XCTAssertFalse(fetcher.isLoading)
            XCTAssertFalse(fetcher.hasLoadedContent)

            // A single interruption is recovered without another appearance.
            let recovered = StoryRequestCounter()
            WebpageURLProtocol.requestHandler = { request in
                recovered.increment()
                if recovered.count == 1 { throw URLError(.cancelled) }
                let url = try XCTUnwrap(request.url)
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (response, Data(Self.partialFeedHTML.utf8))
            }
            try await fetcher.loadIfEmpty()
            XCTAssertEqual(recovered.count, 2)
            XCTAssertFalse(fetcher.loadFailed)
            XCTAssertTrue(fetcher.hasAttemptedLoad)
            XCTAssertEqual(fetcher.items.map(\.short_id), ["good"])

            let subsequent = StoryRequestCounter()
            WebpageURLProtocol.requestHandler = { _ in
                subsequent.increment()
                throw URLError(.cancelled)
            }
            await assertCancelled(Task { try await fetcher.reload() })
            XCTAssertFalse(fetcher.isReloading)
            XCTAssertFalse(fetcher.loadFailed)
            XCTAssertEqual(subsequent.count, 1, "A refresh of loaded stories should not retry")

            // The last row stays visible, so a second interruption needs a warning.
            await assertCancelled(Task { try await fetcher.more(fetcher.items.last) })
            XCTAssertEqual(subsequent.count, 3, "Pagination gets exactly one retry")
            XCTAssertFalse(fetcher.isLoadingMore)
            XCTAssertTrue(fetcher.loadFailed)
            XCTAssertEqual(fetcher.items.map(\.short_id), ["good"])
            XCTAssertEqual(fetcher.page, 2)
            XCTAssertEqual(fetcher.skippedStoryCount, 1)

            let pagination = StoryRequestCounter()
            WebpageURLProtocol.requestHandler = { request in
                let url = try XCTUnwrap(request.url)
                XCTAssertTrue(url.path.hasSuffix("/page/2"))
                pagination.increment()
                if pagination.count == 1 { throw URLError(.cancelled) }
                let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!
                return (response, Data(Self.nextFeedHTML.utf8))
            }
            let last = fetcher.items.last
            try await fetcher.more(last)
            try await fetcher.more(last)
            XCTAssertEqual(pagination.count, 2)
            XCTAssertFalse(fetcher.loadFailed)
            XCTAssertEqual(fetcher.items.map(\.short_id), ["good", "next"])
            XCTAssertEqual(fetcher.page, 3)
            XCTAssertEqual(fetcher.skippedStoryCount, 1)
            if fetcher is TagStoryFetcher {
                XCTAssertEqual(TagStoryFetcher.cachedStories[tags]?.stories.map(\.short_id), ["good", "next"])
            }
        }
    }

    private static let nextFeedHTML = """
    <ol class='stories'>
      <li class='story' data-shortid='next'><h2 class='link'><a class='u-url' href='/s/next'>Next</a></h2></li>
    </ol>
    """

    @MainActor
    func testReturningLastRowTakesOverCancelledPaginationOnly() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PendingWebpageURLProtocol.self]
        let session = URLSession(configuration: config)
        let loader = LobstersPageLoader(session: session, storedCredentialPolicy: .never,
            throttle: LobstersRequestThrottle(minimumInterval: 0))
        let tags = ["return-to-pagination"]
        defer {
            PendingWebpageURLProtocol.onLoad = nil
            session.invalidateAndCancel()
            TagStoryFetcher.cachedStories[tags] = nil
        }
        for cancelled in [true, false] {
            let fetchers: [GenericArrayFetcher<NewestStory>] = [
                HottestFetcher(pageLoader: loader), NewestFetcher(pageLoader: loader),
                TagStoryFetcher(tags: tags, pageLoader: loader)
            ]
            for fetcher in fetchers {
                PendingWebpageURLProtocol.onLoad = { $0.respond(with: Self.partialFeedHTML) }
                try await fetcher.loadIfEmpty()
                let row = try XCTUnwrap(fetcher.items.last)
                let started = expectation(description: "Page two started")
                let requests = StoryRequestCounter()
                var pending: PendingWebpageURLProtocol?
                PendingWebpageURLProtocol.onLoad = { request in
                    XCTAssertTrue(request.request.url?.path.hasSuffix("/page/2") == true)
                    requests.increment()
                    if requests.count == 1 {
                        pending = request
                        started.fulfill()
                    } else {
                        request.respond(with: Self.nextFeedHTML)
                    }
                }
                let first = Task { try await fetcher.more(row) }
                await fulfillment(of: [started], timeout: 5)
                let request = try XCTUnwrap(pending)
                if cancelled {
                    first.cancel()
                } else {
                    Task { @MainActor in request.respond(with: Self.nextFeedHTML) }
                }
                XCTAssertTrue(fetcher.isLoadingMore)
                try await fetcher.more(row)
                if cancelled {
                    await assertCancelled(first)
                } else {
                    try await first.value
                }
                XCTAssertEqual(requests.count, cancelled ? 2 : 1)
                XCTAssertEqual(fetcher.items.map(\.short_id), ["good", "next"])
                XCTAssertEqual(fetcher.page, 3)
                XCTAssertFalse(fetcher.isLoadingMore)
                XCTAssertFalse(fetcher.loadFailed)
            }
        }
    }

    @MainActor
    func testFeedPartialResultsPaginationAndRecovery() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WebpageURLProtocol.self]
        let session = URLSession(configuration: config)
        let loader = LobstersPageLoader(session: session, storedCredentialPolicy: .never)
        let fetchers: [GenericArrayFetcher<NewestStory>] = [
            HottestFetcher(pageLoader: loader), NewestFetcher(pageLoader: loader),
            TagStoryFetcher(tags: ["resilience"], pageLoader: loader)
        ]
        defer {
            WebpageURLProtocol.requestHandler = nil
            session.invalidateAndCancel()
            TagStoryFetcher.cachedStories.removeAll()
        }
        for fetcher in fetchers {
            var responseHTML = Self.partialFeedHTML
            var requestedPaths: [String] = []
            WebpageURLProtocol.requestHandler = { request in
                let url = try XCTUnwrap(request.url)
                XCTAssertTrue(["localhost", "127.0.0.1"].contains(url.host ?? ""))
                requestedPaths.append(url.path)
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: ["Content-Type": "text/html"])!, Data(responseHTML.utf8))
            }
            try await fetcher.load()
            XCTAssertEqual(fetcher.items.map(\.short_id), ["good"])
            let initialRequestTime = try XCTUnwrap(fetcher.items.first?.swipeState.requestStartedAt)
            XCTAssertEqual(fetcher.skippedStoryCount, 1)
            XCTAssertEqual(fetcher.page, 2)
            responseHTML = "<html><h1>Temporary server error</h1></html>"
            do {
                try await fetcher.reload()
                XCTFail("An unexpected page must fail, even with HTTP 200")
            } catch StoryListHTMLParserError.missingStories {}
            XCTAssertTrue(fetcher.loadFailed)
            XCTAssertEqual(fetcher.items.map(\.short_id), ["good"])
            XCTAssertEqual(fetcher.items.first?.swipeState.requestStartedAt, initialRequestTime,
                           "Failed refreshes must not make retained account state authoritative")
            XCTAssertEqual(fetcher.skippedStoryCount, 1)
            XCTAssertEqual(fetcher.page, 2, "A failed refresh must preserve the pagination cursor")
            responseHTML = "<ol class='stories'><li class='story' data-shortid='next'><h2 class='link'><a class='u-url' href='/s/next'>Next</a></h2></li></ol>"
            try await fetcher.more(fetcher.items.last)
            XCTAssertTrue(requestedPaths.last?.hasSuffix("/page/2") == true)
            XCTAssertEqual(fetcher.items.map(\.short_id), ["good", "next"])
            XCTAssertEqual(fetcher.items.first?.swipeState.requestStartedAt, initialRequestTime)
            XCTAssertGreaterThan(try XCTUnwrap(fetcher.items.last?.swipeState.requestStartedAt), initialRequestTime)
            XCTAssertEqual(fetcher.skippedStoryCount, 1, "A successful next page must retain the earlier warning")
            XCTAssertFalse(fetcher.loadFailed)
            try await fetcher.load()
            XCTAssertEqual(fetcher.items.map(\.short_id), ["next"])
            XCTAssertGreaterThan(try XCTUnwrap(fetcher.items.first?.swipeState.requestStartedAt), initialRequestTime)
            XCTAssertEqual(fetcher.skippedStoryCount, 0)
            fetcher.invalidateContent()
            XCTAssertTrue(fetcher.items.isEmpty)
            XCTAssertFalse(fetcher.loadFailed)
            XCTAssertEqual(fetcher.skippedStoryCount, 0)
        }
    }

    @MainActor
    func testStoryFetcherPublishesReadableStoryWhenCommentsBreakAndRecovers() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WebpageURLProtocol.self]
        let session = URLSession(configuration: config)
        let fetcher = StoryFetcher("test01", webpageFetcher: WebpageFetcher(session: session, storedCredentialPolicy: .never))
        var comments = "<ol class='comments'><li>Unrecognized comments</li></ol>"
        var responseOverride: String?
        WebpageURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            let html = responseOverride ?? ("<ol class='stories'><li class='story' data-shortid='test01'><h2 class='link'><a class='u-url' href='/s/test01'>Readable story</a></h2></li></ol>" + comments)
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(html.utf8))
        }
        defer {
            WebpageURLProtocol.requestHandler = nil
            session.invalidateAndCancel()
            StoryFetcher.cachedStories.removeAll()
        }
        try await fetcher.load()
        XCTAssertEqual(fetcher.story?.title, "Readable story")
        XCTAssertEqual(fetcher.story?.comments_unavailable, true)
        XCTAssertEqual(StoryFetcher.cachedStories.first?.comments_unavailable, true)
        comments = "<ol class='comments'></ol>"
        try await fetcher.reload()
        XCTAssertEqual(fetcher.story?.comments_unavailable, false)
        XCTAssertEqual(fetcher.story?.comment_count, 0)
        responseOverride = "<html><form action='/login'>Sign in</form></html>"
        do {
            try await fetcher.reload()
            XCTFail("An HTTP 200 login page is not a story")
        } catch {}
        XCTAssertTrue(fetcher.loadFailed)
        XCTAssertEqual(fetcher.story?.title, "Readable story")
        responseOverride = nil
        try await fetcher.reload()
        XCTAssertFalse(fetcher.loadFailed)
    }
}

extension WebpageFetcherTests {
    @MainActor
    func testFailedTagRefreshPreservesContentAndWarningAcrossViews() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WebpageURLProtocol.self]
        let session = URLSession(configuration: config)
        let loader = LobstersPageLoader(session: session, storedCredentialPolicy: .never)
        let first = TagStoryFetcher(tags: ["shared-cache"], pageLoader: loader)
        let second = TagStoryFetcher(tags: ["shared-cache"], pageLoader: loader)
        func row(_ id: String) -> String {
            "<li class='story' data-shortid='\(id)'><h2 class='link'><a class='u-url' href='/s/\(id)'>\(id)</a></h2></li>"
        }
        var responseHTML = "<ol class='stories'>\(row("a"))</ol>"
        var paths: [String] = []
        WebpageURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertTrue(["localhost", "127.0.0.1"].contains(url.host ?? ""))
            paths.append(url.path)
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(responseHTML.utf8))
        }
        defer {
            WebpageURLProtocol.requestHandler = nil
            TagStoryFetcher.cachedStories.removeAll()
            session.invalidateAndCancel()
        }
        TagStoryFetcher.cachedStories.removeAll()
        try await first.load()
        responseHTML = "<ol class='stories'>\(row("b"))<li class='story' data-shortid='bad'>Missing title</li></ol>"
        try await first.more(first.items.last)
        XCTAssertEqual(first.items.map(\.short_id), ["a", "b"])
        XCTAssertEqual(first.skippedStoryCount, 1)
        XCTAssertEqual(first.page, 3)
        // A second view refreshes the same tag, replacing the shared cache
        // with page 1 while the first view still displays two pages.
        responseHTML = "<ol class='stories'>\(row("a"))</ol>"
        try await second.load()
        responseHTML = "<html>Temporary error</html>"
        do {
            try await first.reload()
            XCTFail("Expected the malformed refresh response to fail")
        } catch {}
        XCTAssertTrue(first.loadFailed)
        XCTAssertEqual(first.page, 3)
        XCTAssertEqual(first.items.map(\.short_id), ["a", "b"], "Failed refresh must retain this view's loaded pages")
        XCTAssertEqual(first.skippedStoryCount, 1, "Failed refresh must retain this view's warning")
        responseHTML = "<ol class='stories'>\(row("c"))</ol>"
        try await first.more(first.items.last)
        XCTAssertTrue(paths.last?.hasSuffix("/page/3") == true)
        XCTAssertEqual(first.items.map(\.short_id), ["a", "b", "c"], "Pagination must not skip the discarded page")
        XCTAssertEqual(first.skippedStoryCount, 1)
        XCTAssertFalse(first.loadFailed)

        // Only a successful refresh should replace the loaded pages and clear
        // the warning about the previously skipped row.
        responseHTML = "<ol class='stories'>\(row("fresh"))</ol>"
        try await first.reload()
        XCTAssertEqual(first.items.map(\.short_id), ["fresh"])
        XCTAssertEqual(first.skippedStoryCount, 0)
        XCTAssertEqual(first.page, 2)
    }
}


extension WebpageFetcherTests {
    @MainActor
    func testStoryErrorReportsDistinguishFailuresAndClearOnRecovery() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WebpageURLProtocol.self]
        let session = URLSession(configuration: config)
        let fetcher = StoryFetcher("errors", webpageFetcher: WebpageFetcher(
            session: session, storedCredentialPolicy: .never,
            throttle: LobstersRequestThrottle(minimumInterval: 0)))
        var status = 503
        var html = "<html>Temporary server error</html>"
        var networkError: Error?
        WebpageURLProtocol.requestHandler = { request in
            if let networkError { throw networkError }
            return (HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil,
                headerFields: ["Retry-After": "60"])!, Data(html.utf8))
        }
        defer {
            WebpageURLProtocol.requestHandler = nil
            session.invalidateAndCancel()
            StoryFetcher.cachedStories.removeAll()
        }
        do { try await fetcher.load(); XCTFail("Expected HTTP failure") } catch {}
        XCTAssertEqual(fetcher.loadFailure?.kind, .http)
        XCTAssertEqual(fetcher.loadFailure?.statusCode, 503)
        XCTAssertEqual(fetcher.loadFailure?.stage, .request)

        status = 200
        do { try await fetcher.load(); XCTFail("Expected story parsing failure") } catch {}
        XCTAssertEqual(fetcher.loadFailure?.kind, .storyMarkup)
        XCTAssertEqual(fetcher.loadFailure?.statusCode, 200)
        XCTAssertEqual(fetcher.loadFailure?.parserReason, "missingStory")

        let header = "<ol class='stories'><li class='story' data-shortid='errors'><h2 class='link'><a class='u-url' href='/s/errors'>Readable</a></h2></li></ol>"
        html = header + "<ol class='comments'><li>Changed comment markup</li></ol>"
        try await fetcher.load()
        XCTAssertFalse(fetcher.loadFailed)
        XCTAssertEqual(fetcher.story?.title, "Readable")
        XCTAssertEqual(fetcher.loadFailure?.kind, .commentMarkup)
        XCTAssertEqual(fetcher.loadFailure?.stage, .commentsParsing)
        XCTAssertEqual(fetcher.loadFailure?.statusCode, 200)

        html = header + "<ol class='comments'></ol>"
        try await fetcher.load()
        XCTAssertNil(fetcher.loadFailure)
        XCTAssertFalse(fetcher.loadFailed)

        networkError = URLError(.notConnectedToInternet)
        do { try await fetcher.load(); XCTFail("Expected connection failure") } catch {}
        XCTAssertEqual(fetcher.loadFailure?.kind, .network)
        XCTAssertEqual(fetcher.loadFailure?.underlyingCode, URLError.notConnectedToInternet.rawValue)
        XCTAssertEqual(fetcher.story?.title, "Readable", "Keep cached content on failure")
        networkError = nil
        status = 429
        do { try await fetcher.load(); XCTFail("Expected rate limit") } catch {}
        XCTAssertEqual(fetcher.loadFailure?.kind, .rateLimited)
        XCTAssertNotNil(fetcher.loadFailure?.retryAt)
        XCTAssertTrue(fetcher.loadFailure?.report.contains("HTTP 429") == true)
        XCTAssertNotEqual(fetcher.loadFailure?.title, StoryLoadFailure(
            error: StoryHTMLParserError.incompatibleComments, stage: .commentsParsing,
            url: APIConfiguration.shared.baseURL).title)
        StoryFetcher.invalidateLiveContent()
        XCTAssertNil(fetcher.loadFailure)
        XCTAssertFalse(fetcher.loadFailed)
    }

    func testStoryErrorReportExcludesSensitiveErrorAndURLData() throws {
        let error = NSError(domain: NSURLErrorDomain, code: -1009, userInfo: [
            NSLocalizedDescriptionKey: "secret-cookie secret-html",
            NSURLErrorFailingURLErrorKey: URL(string: "http://localhost/s/errors?token=secret-token")!
        ])
        let failure = StoryLoadFailure(error: error, stage: .request,
            url: URL(string: "http://secret-user:secret-password@localhost:3000/s/errors?token=secret-token#secret-fragment")!,
            now: Date(timeIntervalSince1970: 0))
        XCTAssertEqual(failure.url, "http://localhost:3000/s/errors")
        XCTAssertFalse(failure.report.contains("secret"))
        XCTAssertTrue(failure.report.contains("Underlying error code: -1009"))
        XCTAssertTrue(failure.report.contains("1970-01-01T00:00:00Z"))
        XCTAssertTrue(failure.report.contains("App:"))
        XCTAssertTrue(failure.report.contains("OS:"))
    }
}

extension WebpageFetcherTests {
    @MainActor
    func testFeedAppearanceAndTerminalPaginationDoNotRepeatRequests() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WebpageURLProtocol.self]
        let network = URLSession(configuration: config)
        let loader = LobstersPageLoader(session: network, storedCredentialPolicy: .never,
            throttle: LobstersRequestThrottle(minimumInterval: 0))
        defer {
            WebpageURLProtocol.requestHandler = nil
            network.invalidateAndCancel()
            TagStoryFetcher.cachedStories.removeAll()
        }
        let fetchers: [GenericArrayFetcher<NewestStory>] = [
            HottestFetcher(pageLoader: loader), NewestFetcher(pageLoader: loader),
            TagStoryFetcher(tags: ["request-count"], pageLoader: loader),
            UserStoryFetcher(username: "test", pageLoader: loader)
        ]
        for fetcher in fetchers {
            var count = 0
            var empty = true
            WebpageURLProtocol.requestHandler = { request in
                let url = try XCTUnwrap(request.url)
                XCTAssertTrue(["localhost", "127.0.0.1"].contains(url.host ?? ""))
                count += 1
                let html = empty ? "<ol class='stories'></ol>" : "<ol class='stories'><li class='story' data-shortid='one'><h2 class='link'><a class='u-url' href='/s/one'>One</a></h2></li></ol>"
                let data: Data
                if fetcher is UserStoryFetcher {
                    let stories: [NewestStory] = empty ? [] : (0..<25).map { index in
                        var story = NewestStory.placeholder
                        story.short_id = "story\(index)"
                        return story
                    }
                    data = try JSONEncoder().encode(stories)
                } else {
                    data = Data(html.utf8)
                }
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, data)
            }
            try await fetcher.loadIfEmpty()
            try await fetcher.loadIfEmpty()
            try await fetcher.more()
            XCTAssertEqual(count, 1, "An empty successful feed is already loaded")
            empty = false
            try await fetcher.reload()
            XCTAssertEqual(count, 2, "Pull to refresh must still issue a request")
            let last = try XCTUnwrap(fetcher.items.last)
            fetcher.isLoading = true
            try await fetcher.more(last)
            XCTAssertEqual(count, 2, "Rows must not paginate during a first-page load")
            fetcher.isLoading = false
            empty = true
            try await fetcher.more(last)
            try await fetcher.more(last)
            try await fetcher.loadIfEmpty()
            XCTAssertEqual(count, 3, "The terminal page must be fetched only once")
            fetcher.invalidateContent()
            try await fetcher.loadIfEmpty()
            XCTAssertEqual(count, 4, "Origin invalidation must permit a fresh load")
        }
    }

    @MainActor
    func testStoryLoadsDoNotOverlapOrRepeatOnAppearance() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WebpageURLProtocol.self]
        let network = URLSession(configuration: config)
        let fetcher = StoryFetcher("dedupe", webpageFetcher: WebpageFetcher(session: network,
            storedCredentialPolicy: .never, throttle: LobstersRequestThrottle(minimumInterval: 0)))
        var count = 0
        WebpageURLProtocol.requestHandler = { request in
            count += 1
            let html = "<ol class='stories'><li class='story' data-shortid='dedupe'><h2 class='link'><a class='u-url' href='/s/dedupe'>One</a></h2></li></ol><ol class='comments'></ol>"
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(html.utf8))
        }
        defer {
            WebpageURLProtocol.requestHandler = nil
            network.invalidateAndCancel()
            StoryFetcher.cachedStories.removeAll()
        }
        func loadTitle() async throws -> String? {
            try await fetcher.load()
            return fetcher.story?.title
        }
        async let first = loadTitle()
        async let second = loadTitle()
        let titles = try await (first, second)
        XCTAssertEqual(titles.0, "One")
        XCTAssertEqual(titles.1, "One")
        try await fetcher.loadIfEmpty()
        XCTAssertEqual(count, 1)
        try await fetcher.reload()
        XCTAssertEqual(count, 2)
    }

    @MainActor
    func testSelectingNativeTabsDoesNotNavigateHiddenWebView() async throws {
        let client = LobstersWebViewClient(dataStore: .nonPersistent())
        let store = LobstersCredentialStore(service: "claw.tests.lazy.\(UUID())", accessGroup: nil)
        let session = LobstersSession(credentialStore: store, webClient: client,
            storyWebClient: LobstersWebViewClient(dataStore: .nonPersistent()),
            contentRefresher: LobstersContentRefresher(refreshLiveContent: {}),
            coordinator: LobstersSessionCoordinator())
        session.setEntitlementAvailable(true)
        await session.start()
        for tab: TabSelection in [.Hottest, .Newest, .Tags, .Settings] {
            session.preparePage(for: tab)
        }
        XCTAssertNil(client.currentURL)
        XCTAssertFalse(client.isLoading)
        XCTAssertEqual(client.completedNavigationCount, 0)
    }
}

extension WebpageFetcherTests {
    @MainActor
    func testTagPickerRetriesCancelledMetadataLoadFromTagsTab() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PendingWebpageURLProtocol.self]
        let session = URLSession(configuration: config)
        let loader = LobstersPageLoader(session: session, storedCredentialPolicy: .never,
            throttle: LobstersRequestThrottle(minimumInterval: 0))
        let oldTags = TagFetcher.cachedTags
        defer {
            PendingWebpageURLProtocol.onLoad = nil
            session.invalidateAndCancel()
            TagFetcher.cachedTags = oldTags
        }
        let fetcher = TagFetcher(pageLoader: loader)
        fetcher.tags = []
        let started = expectation(description: "Tags tab requested metadata")
        let requests = StoryRequestCounter()
        PendingWebpageURLProtocol.onLoad = { request in
            requests.increment()
            if requests.count == 1 {
                started.fulfill()
            } else {
                request.respond(with: #"[{"tag":"test","privileged":false,"is_media":false,"active":true,"hotness_mod":0}]"#)
            }
        }
        let tab = Task { try await fetcher.loadIfEmpty() }
        await fulfillment(of: [started], timeout: 5)
        tab.cancel()
        XCTAssertTrue(fetcher.isLoading)
        try await fetcher.loadIfEmpty()
        await assertCancelled(tab)
        XCTAssertEqual(requests.count, 2)
        XCTAssertEqual(fetcher.tags.map(\.tag), ["test"])
        XCTAssertFalse(fetcher.isLoading)
    }

    @MainActor
    func testTagPickerRetriesInterruptedRequestsOnlyWhenEmpty() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WebpageURLProtocol.self]
        let session = URLSession(configuration: config)
        let loader = LobstersPageLoader(session: session, storedCredentialPolicy: .never,
            throttle: LobstersRequestThrottle(minimumInterval: 0))
        let oldTags = TagFetcher.cachedTags
        defer {
            WebpageURLProtocol.requestHandler = nil
            session.invalidateAndCancel()
            TagFetcher.cachedTags = oldTags
        }
        let fetcher = TagFetcher(pageLoader: loader)
        fetcher.tags = []
        let requests = StoryRequestCounter()
        WebpageURLProtocol.requestHandler = { request in
            requests.increment()
            guard requests.count == 4 else { throw URLError(.cancelled) }
            let response = HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 200,
                httpVersion: nil, headerFields: nil)!
            let json = #"[{"tag":"test","privileged":false,"is_media":false,"active":true,"hotness_mod":0}]"#
            return (response, Data(json.utf8))
        }

        let leaving = Task { try await fetcher.loadIfEmpty() }
        leaving.cancel()
        await assertCancelled(leaving)
        XCTAssertEqual(requests.count, 0)
        XCTAssertFalse(fetcher.needsRetry)

        await assertCancelled(Task { try await fetcher.loadIfEmpty() })
        XCTAssertEqual(requests.count, 2)
        XCTAssertTrue(fetcher.needsRetry)
        XCTAssertTrue(fetcher.tags.isEmpty)
        XCTAssertFalse(fetcher.isLoading)

        // A pull to refresh can recover from a single interruption.
        try await fetcher.load()
        XCTAssertEqual(requests.count, 4)
        XCTAssertFalse(fetcher.needsRetry)
        XCTAssertEqual(fetcher.tags.map(\.tag), ["test"])

        // Once populated, preserve metadata without repeating an interrupted refresh.
        await assertCancelled(Task { try await fetcher.load() })
        XCTAssertEqual(requests.count, 5)
        XCTAssertFalse(fetcher.needsRetry)
        XCTAssertEqual(fetcher.tags.map(\.tag), ["test"])
        XCTAssertEqual(TagFetcher.cachedTags, fetcher.tags)
    }

    @MainActor
    func testTagMetadataStaysCachedUntilExplicitRefresh() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WebpageURLProtocol.self]
        let network = URLSession(configuration: config)
        let loader = LobstersPageLoader(session: network, storedCredentialPolicy: .never,
            throttle: LobstersRequestThrottle(minimumInterval: 0))
        let oldTags = TagFetcher.cachedTags
        let tag = Tag(tag: "test", description: "Local test", privileged: false,
            is_media: false, active: true, hotness_mod: 0)
        TagFetcher.cachedTags = [tag]
        var count = 0
        WebpageURLProtocol.requestHandler = { request in
            count += 1
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                try JSONEncoder().encode([tag]))
        }
        defer {
            TagFetcher.cachedTags = oldTags
            WebpageURLProtocol.requestHandler = nil
            network.invalidateAndCancel()
        }
        let fetcher = TagFetcher(pageLoader: loader)
        try await fetcher.loadIfEmpty()
        try await Task.sleep(for: .milliseconds(30))
        XCTAssertEqual(count, 0, "View construction must not refresh cached metadata")
        try await fetcher.load()
        XCTAssertEqual(count, 1)
    }

    @MainActor
    func testRefreshSupersedesPaginationAndKeepsCorrectCursor() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WebpageURLProtocol.self]
        let network = URLSession(configuration: config)
        let loader = LobstersPageLoader(session: network, storedCredentialPolicy: .never,
            throttle: LobstersRequestThrottle(minimumInterval: 0.03))
        defer {
            WebpageURLProtocol.requestHandler = nil
            network.invalidateAndCancel()
            TagStoryFetcher.cachedStories.removeAll()
        }
        WebpageURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            let id = url.path.hasSuffix("/page/2") ? "stale" : "fresh"
            let html = "<ol class='stories'><li class='story' data-shortid='\(id)'><h2 class='link'><a class='u-url' href='/s/\(id)'>\(id)</a></h2></li></ol>"
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(html.utf8))
        }
        let fetchers: [GenericArrayFetcher<NewestStory>] = [HottestFetcher(pageLoader: loader),
            NewestFetcher(pageLoader: loader), TagStoryFetcher(tags: ["race"], pageLoader: loader)]
        for fetcher in fetchers {
            try await fetcher.load()
            let last = fetcher.items.last
            let pagination = Task { try await fetcher.more(last) }
            while !fetcher.isLoadingMore { await Task.yield() }
            try await fetcher.reload()
            try await pagination.value
            XCTAssertEqual(fetcher.items.map(\.id), ["fresh"])
            XCTAssertEqual(fetcher.page, 2)
            XCTAssertFalse(fetcher.isLoadingMore)
        }
    }
}

private final class StoryRequestCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0

    var count: Int { lock.withLock { value } }
    func increment() { lock.withLock { value += 1 } }
}

extension WebpageFetcherTests {
    @MainActor
    private func withQueuedStoryFetcher(
        _ operation: (StoryFetcher, StoryRequestCounter) async throws -> Void
    ) async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WebpageURLProtocol.self]
        let network = URLSession(configuration: configuration)
        let throttle = LobstersRequestThrottle(minimumInterval: 0.5)
        let url = APIConfiguration.shared.storyURL(shortId: "cancel")
        var warmup = URLRequest(url: url)
        await warmup.setUserAgent()
        let fetcher = StoryFetcher("cancel", webpageFetcher: WebpageFetcher(
            session: network, storedCredentialPolicy: .never, throttle: throttle))
        let requests = StoryRequestCounter()
        WebpageURLProtocol.requestHandler = { request in
            XCTAssertTrue(["localhost", "127.0.0.1"].contains(request.url?.host ?? ""))
            requests.increment()
            let html = "<ol class='stories'><li class='story' data-shortid='cancel'><h2 class='link'><a class='u-url' href='/s/cancel'>Cancel</a></h2></li></ol><ol class='comments'></ol>"
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(html.utf8))
        }
        StoryFetcher.cachedStories.removeAll()
        defer {
            WebpageURLProtocol.requestHandler = nil
            network.invalidateAndCancel()
            StoryFetcher.cachedStories.removeAll()
        }
        try await throttle.acquire(url)
        try await operation(fetcher, requests)
    }

    private func assertCancelled(_ task: Task<Void, Error>) async {
        do {
            try await task.value
            XCTFail("The cancelled reader must receive cancellation")
        } catch is CancellationError {
            // Expected even if another reader still owns the shared request.
        } catch {
            XCTFail("Expected CancellationError, got \(error)")
        }
    }

    @MainActor
    func testCancellingOnlyStoryReaderStopsQueuedRequestAndAllowsRetry() async throws {
        try await withQueuedStoryFetcher { fetcher, requests in
            let appearance = Task { try await fetcher.load() }
            defer { appearance.cancel() }
            try await Task.sleep(for: .milliseconds(100))
            XCTAssertEqual(requests.count, 0)
            appearance.cancel()
            await assertCancelled(appearance)
            // Wait past the throttle slot to catch requests left running after
            // the cancelled reader's continuation has already returned.
            try await Task.sleep(for: .milliseconds(600))
            XCTAssertEqual(requests.count, 0)
            XCTAssertNil(fetcher.story)
            XCTAssertFalse(fetcher.loadFailed)
            XCTAssertNil(fetcher.loadFailure)

            try await fetcher.load()
            XCTAssertEqual(requests.count, 1)
            XCTAssertEqual(fetcher.story?.title, "Cancel")
        }
    }

    @MainActor
    func testCancelledCachedStoryAppearanceRetriesUntilLoaded() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PendingWebpageURLProtocol.self]
        let network = URLSession(configuration: config)
        defer {
            PendingWebpageURLProtocol.onLoad = nil
            network.invalidateAndCancel()
            StoryFetcher.cachedStories.removeAll()
        }
        let fetcher = StoryFetcher("cancel", webpageFetcher: WebpageFetcher(
            session: network, storedCredentialPolicy: .never,
            throttle: LobstersRequestThrottle(minimumInterval: 0)))
        let url = APIConfiguration.shared.storyURL(shortId: "cancel")
        let html = "<ol class='stories'><li class='story' data-shortid='cancel'><h2 class='link'><a class='u-url' href='/s/cancel'>Cached title</a></h2></li></ol><ol class='comments'></ol>"
        StoryFetcher.cachedStories = [try await StoryHTMLParser.parseOffMain(html, pageURL: url)]
        let started = expectation(description: "Refresh of provisional cached story started")
        let requests = StoryRequestCounter()
        PendingWebpageURLProtocol.onLoad = { request in
            XCTAssertTrue(["localhost", "127.0.0.1"].contains(request.request.url?.host ?? ""))
            requests.increment()
            if requests.count == 1 {
                started.fulfill()
            } else {
                request.respond(with: html.replacingOccurrences(of: "Cached title", with: "Cancel"))
            }
        }

        let appearance = Task { try await fetcher.loadIfEmpty() }
        defer { appearance.cancel() }
        await fulfillment(of: [started], timeout: 5)
        XCTAssertEqual(fetcher.story?.title, "Cached title")
        appearance.cancel()
        await assertCancelled(appearance)
        XCTAssertEqual(requests.count, 1, "Leaving must not start another request")
        XCTAssertEqual(fetcher.story?.title, "Cached title", "Keep provisional content readable")

        try await fetcher.loadIfEmpty()
        XCTAssertEqual(requests.count, 2, "Returning must retry the unfinished initial load")
        XCTAssertEqual(fetcher.story?.title, "Cancel")
        try await fetcher.loadIfEmpty()
        XCTAssertEqual(requests.count, 2, "A completed load must still be reused")

        StoryFetcher.invalidateLiveContent()
        try await fetcher.loadIfEmpty()
        XCTAssertEqual(requests.count, 3, "Invalidation must clear the completed-load state")
    }

    @MainActor
    func testCancellingOneStoryReaderKeepsRequestForAnotherReader() async throws {
        try await withQueuedStoryFetcher { fetcher, requests in
            let first = Task { try await fetcher.load() }
            let second = Task { try await fetcher.load() }
            defer { first.cancel(); second.cancel() }
            try await Task.sleep(for: .milliseconds(100))
            first.cancel()
            await assertCancelled(first)
            XCTAssertEqual(requests.count, 0, "Cancellation must return without waiting for the shared read")
            try await second.value
            XCTAssertEqual(requests.count, 1)
            XCTAssertEqual(fetcher.story?.title, "Cancel")
        }
    }

    @MainActor
    func testSupersedingSharedStoryLoadCancelsWaitersWithoutCancellingReplacement() async throws {
        try await withQueuedStoryFetcher { fetcher, requests in
            let first = Task { try await fetcher.load() }
            let second = Task { try await fetcher.load() }
            defer { first.cancel(); second.cancel() }
            try await Task.sleep(for: .milliseconds(100))
            StoryFetcher.invalidateLiveContent()
            let replacement = Task { try await fetcher.load() }
            defer { replacement.cancel() }
            await assertCancelled(first)
            await assertCancelled(second)
            try await replacement.value
            XCTAssertEqual(requests.count, 1)
            XCTAssertEqual(fetcher.story?.title, "Cancel")
            XCTAssertFalse(fetcher.loadFailed)
        }
    }
}

extension WebpageFetcherTests {
    @MainActor
    func testInterruptedCachedTagLoadWarnsUntilFirstPageSucceeds() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WebpageURLProtocol.self]
        let session = URLSession(configuration: config)
        let loader = LobstersPageLoader(session: session, storedCredentialPolicy: .never,
            throttle: LobstersRequestThrottle(minimumInterval: 0))
        let tags = ["interrupted-tag-cache"]
        defer {
            WebpageURLProtocol.requestHandler = nil
            session.invalidateAndCancel()
            TagStoryFetcher.cachedStories[tags] = nil
        }
        var cached = NewestStory.placeholder
        cached.short_id = "cached"
        TagStoryFetcher.cachedStories[tags] = ParsedStoryList(stories: [cached], skippedStoryCount: 2)
        let fetcher = TagStoryFetcher(tags: tags, pageLoader: loader)
        let requests = StoryRequestCounter()
        WebpageURLProtocol.requestHandler = { request in
            requests.increment()
            if requests.count <= 2 { throw URLError(.cancelled) }
            let response = HTTPURLResponse(url: try XCTUnwrap(request.url), statusCode: 200,
                httpVersion: nil, headerFields: nil)!
            return (response, Data(Self.partialFeedHTML.utf8))
        }

        await assertCancelled(Task { try await fetcher.loadIfEmpty() })
        XCTAssertTrue(fetcher.loadFailed)
        XCTAssertEqual(fetcher.items.map(\.id), ["cached"])
        XCTAssertEqual(fetcher.skippedStoryCount, 2)
        XCTAssertFalse(fetcher.hasLoadedContent)
        XCTAssertFalse(fetcher.hasMorePages)
        try await fetcher.more(fetcher.items.last)
        XCTAssertEqual(requests.count, 2, "The cache has no pagination cursor")

        try await fetcher.reload()
        XCTAssertEqual(requests.count, 3)
        XCTAssertFalse(fetcher.loadFailed)
        XCTAssertEqual(fetcher.items.map(\.id), ["good"])
        XCTAssertEqual(fetcher.skippedStoryCount, 1)
        XCTAssertTrue(fetcher.hasLoadedContent)
        XCTAssertTrue(fetcher.hasMorePages)
        XCTAssertEqual(fetcher.page, 2)
    }

    @MainActor
    func testCancelledCachedTagAppearanceRetriesAndRestoresPagination() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WebpageURLProtocol.self]
        let network = URLSession(configuration: configuration)
        let throttle = LobstersRequestThrottle(minimumInterval: 1)
        let loader = LobstersPageLoader(session: network, storedCredentialPolicy: .never,
            throttle: throttle)
        let tags = ["cancelled-tag-cache"]
        let url = APIConfiguration.shared.tagStoryWebpageURL(tags: tags)
        var warmup = URLRequest(url: url)
        await warmup.setUserAgent()
        var cached = NewestStory.placeholder
        cached.short_id = "cached"
        var cachedNext = cached
        cachedNext.short_id = "cached-next"
        TagStoryFetcher.cachedStories[tags] = ParsedStoryList(
            stories: [cached, cachedNext], skippedStoryCount: 1)
        let requests = StoryRequestCounter()
        WebpageURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertTrue(["localhost", "127.0.0.1"].contains(url.host ?? ""))
            requests.increment()
            let id = url.path.hasSuffix("/page/2") ? "next" : "fresh"
            let html = "<ol class='stories'><li class='story' data-shortid='\(id)'><h2 class='link'><a class='u-url' href='/s/\(id)'>\(id)</a></h2></li></ol>"
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil,
                headerFields: nil)!, Data(html.utf8))
        }
        defer {
            WebpageURLProtocol.requestHandler = nil
            network.invalidateAndCancel()
            TagStoryFetcher.cachedStories.removeValue(forKey: tags)
        }
        try await throttle.acquire(url)
        let fetcher = TagStoryFetcher(tags: tags, pageLoader: loader)
        let appearance = Task { try await fetcher.loadIfEmpty() }
        defer { appearance.cancel() }
        for _ in 0..<100 where fetcher.items.isEmpty {
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTAssertEqual(fetcher.items.map(\.id), ["cached", "cached-next"])
        appearance.cancel()
        _ = await appearance.result
        XCTAssertEqual(requests.count, 0, "Leaving must cancel the queued initial request")
        XCTAssertFalse(fetcher.loadFailed)

        try await fetcher.loadIfEmpty()
        XCTAssertEqual(requests.count, 1, "Returning must retry despite provisional cached rows")
        XCTAssertEqual(fetcher.items.map(\.id), ["fresh"])
        XCTAssertEqual(fetcher.page, 2)
        XCTAssertEqual(fetcher.skippedStoryCount, 0)
        XCTAssertFalse(fetcher.loadFailed)
        try await fetcher.loadIfEmpty()
        XCTAssertEqual(requests.count, 1, "A completed initial load must still be reused")

        try await fetcher.more(fetcher.items.last)
        XCTAssertEqual(requests.count, 2, "Pagination must resume from the refreshed cursor")
        XCTAssertEqual(fetcher.items.map(\.id), ["fresh", "next"])
        XCTAssertEqual(fetcher.page, 3)
    }
}

extension WebpageFetcherTests {
    func testProfilePublicFieldsAndAbsentOptionalValues() throws {
        let url = URL(string: "http://localhost:3012/~test")!
        let html = """
        <section class="profile"><dl>
          <dt>Status:</dt><dd>Active moderator</dd>
          <dt>Stories Submitted</dt><dd><a href="/~test/stories">1,256</a>, most commonly tagged <a class="tag" href="/t/swift">swift</a></dd>
          <dt>Comments Posted</dt><dd><a href="/~test/threads">84</a></dd>
          <dt>Hats</dt><dd><ul><li><span class="hat"><span class="crown"><a href="/about">Claw creator</a></span></span></li><li><span class="hat"><span class="crown">Old role</span></span> doffed yesterday</li></ul></dd>
          <dt>Mastodon</dt><dd><a href="https://example.com/@reader">@reader@example.com</a></dd>
        </dl></section>
        """
        let details = try UserProfileParser.parse(html, pageURL: url)
        XCTAssertEqual(details.status, "Active moderator")
        XCTAssertEqual(details.storyCount, 1256)
        XCTAssertEqual(details.commentCount, 84)
        XCTAssertEqual(details.mostCommonTag, "swift")
        XCTAssertEqual(details.hats.map(\.name), ["Claw creator", "Old role"])
        XCTAssertEqual(details.hats.first?.url?.absoluteString, "http://localhost:3012/about")
        XCTAssertEqual(details.hats.last?.isDoffed, true)
        XCTAssertEqual(details.mastodonUsername, "@reader@example.com")
        let minimal = try UserProfileParser.parse("<section class='profile'><dl><dt>Status</dt><dd>Deactivated</dd></dl></section>", pageURL: url)
        XCTAssertNil(minimal.storyCount)
        XCTAssertNil(minimal.commentCount)
        XCTAssertTrue(minimal.hats.isEmpty)
        XCTAssertThrowsError(try UserProfileParser.parse("<form>Login</form>", pageURL: url))
    }

    func testUserCommentFeedPreservesHTMLAndCommentDestinations() throws {
        let url = URL(string: "http://localhost:3012/~test/threads")!
        let row = """
        <li class="comments_subtree"><div class="comment" data-shortid="abc123">
          <div class="voters"><span class="upvoter">3</span></div>
          <div class="byline"><a href="/~test">test</a><a href="/c/abc123"><time datetime="2026-12-13T09:58:26.000-06:00">now</time></a> | on: <a href="/s/story1/title">Story &amp; discussion</a></div>
          <div class="comment_text"><p>Hello <em>reader</em></p></div>
        </div><ol class="comments"></ol></li>
        """
        let other = row.replacingOccurrences(of: "abc123", with: "other1")
            .replacingOccurrences(of: "href=\"/~test\">test", with: "href=\"/~other\">other")
        let html = "<ol class='comments'>" + row + other + "</ol>"
        let comments = try UserCommentParser.parse(html, pageURL: url, username: "test")
        XCTAssertEqual(comments.count, 1, "Replies by other people are not this user's activity")
        for username in ["TEST", "TeSt"] {
            XCTAssertEqual(try UserCommentParser.parse(html, pageURL: url, username: username), comments)
        }
        let comment = try XCTUnwrap(comments.first)
        XCTAssertEqual(comment.id, "abc123")
        XCTAssertEqual(comment.storyTitle, "Story & discussion")
        XCTAssertEqual(comment.url.absoluteString, "http://localhost:3012/c/abc123")
        XCTAssertEqual(comment.storyURL.absoluteString, "http://localhost:3012/s/story1/title")
        XCTAssertEqual(HTMLLink.destination("../next", relativeTo: comment.storyURL)?.absoluteString,
                       "http://localhost:3012/s/next")
        XCTAssertEqual(comment.html, "<p>Hello <em>reader</em></p>")
        XCTAssertNotNil(comment.date)
        XCTAssertTrue(try UserCommentParser.parse("<ol class='comments'></ol>", pageURL: url, username: "test").isEmpty)
        XCTAssertThrowsError(try UserCommentParser.parse("<html>Login</html>", pageURL: url, username: "test"))
        XCTAssertThrowsError(try UserCommentParser.parse(html.replacingOccurrences(of: "/s/story1/title", with: "/login"), pageURL: url, username: "test"))
        let deleted = row.replacingOccurrences(of: "<p>Hello <em>reader</em></p>", with: "<p><span class='na'>[deleted]</span></p>")
        let deletedComment = try XCTUnwrap(UserCommentParser.parse("<ol class='comments'>" + deleted + "</ol>", pageURL: url, username: "test").first)
        XCTAssertTrue(deletedComment.html.contains("[deleted]"))
    }

    @MainActor
    func testConfirmedProfileStoryInteractionsKeepLoadedPagesAndPagingCursor() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WebpageURLProtocol.self]
        let network = URLSession(configuration: config)
        defer { WebpageURLProtocol.requestHandler = nil; network.invalidateAndCancel() }
        let loader = LobstersPageLoader(session: network, storedCredentialPolicy: .never,
            throttle: LobstersRequestThrottle(minimumInterval: 0))
        let stories = UserStoryFetcher(username: "test", pageLoader: loader)
        let firstPage = (0..<25).map { index in
            var story = NewestStory.placeholder
            story.short_id = "profile-\(index)"
            return story
        }
        var lastStory = NewestStory.placeholder
        lastStory.short_id = "profile-page-two"
        lastStory.score = 10
        let otherProfile = UserStoryFetcher(username: "test", pageLoader: loader)
        otherProfile.items = [lastStory]
        var requests = 0
        WebpageURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertTrue(["localhost", "127.0.0.1"].contains(url.host ?? ""))
            requests += 1
            let page = url.path.contains("/page/2") ? [lastStory] : firstPage
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    try JSONEncoder().encode(page))
        }
        try await stories.loadIfEmpty()
        try await stories.more(try XCTUnwrap(stories.items.last))
        let loadedIDs = stories.items.map(\.id)
        let cursor = stories.page
        XCTAssertEqual(loadedIDs.count, 26)
        XCTAssertEqual(stories.items.first?.listPage, .submitted("test", 1))
        XCTAssertEqual(stories.items.last?.listPage, .submitted("test", 2))

        UserStoryFetcher.confirmInteraction(.save, shortID: lastStory.id, enabled: true)
        UserStoryFetcher.confirmInteraction(.hide, shortID: lastStory.id, enabled: true)
        var refreshedStory = lastStory
        refreshedStory.score = 17
        UserStoryFetcher.confirmInteraction(.vote, shortID: lastStory.id, enabled: true, refreshedStory: refreshedStory)
        UserStoryFetcher.confirmInteraction(.vote, shortID: lastStory.id, enabled: true, refreshedStory: refreshedStory)
        let voted = try XCTUnwrap(stories.items.last)
        XCTAssertEqual(voted.score, 17, "Use the confirmed score even when the public profile is stale or has no account state")
        XCTAssertEqual(otherProfile.items.first?.score, 17, "Every loaded profile must receive the confirmed score")
        XCTAssertEqual(voted.swipeState, StorySwipeState(upvoted: true, saved: true, hidden: true))
        XCTAssertEqual(voted.id, lastStory.id)
        XCTAssertNotEqual(voted, lastStory, "SwiftUI must recognize changed values with the same story identity")
        refreshedStory.score = 16
        UserStoryFetcher.confirmInteraction(.vote, shortID: lastStory.id, enabled: false, refreshedStory: refreshedStory)
        XCTAssertEqual(stories.items.last?.score, 16)
        XCTAssertEqual(otherProfile.items.first?.score, 16)
        stories.clearConfirmedInteractions()
        XCTAssertEqual(stories.items.last?.swipeState, StorySwipeState())
        XCTAssertEqual(stories.items.last?.score, 16, "Changing accounts must retain the public score")
        XCTAssertEqual(stories.items.map(\.id), loadedIDs)
        XCTAssertEqual(stories.page, cursor)
        UserStoryFetcher.confirmInteraction(.vote, shortID: lastStory.id, enabled: true)
        XCTAssertEqual(stories.items.last?.score, 16, "A failed score refresh must retain the last loaded value")
        XCTAssertEqual(stories.items.last?.user_upvoted, true, "The completed vote still updates account state")
        for (hidden, unavailable) in [(true, false), (false, true)] {
            refreshedStory.score_is_hidden = hidden
            refreshedStory.score_is_unavailable = unavailable
            UserStoryFetcher.confirmInteraction(.vote, shortID: lastStory.id, enabled: true, refreshedStory: refreshedStory)
            XCTAssertEqual(stories.items.last?.score_is_hidden, hidden)
            XCTAssertEqual(stories.items.last?.score_is_unavailable, unavailable)
        }
        XCTAssertEqual(requests, 2, "Confirmed actions must preserve loaded pages without reloading page one")
    }

    @MainActor
    func testCancelledProfileActivityRequestsDoNotFail() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PendingWebpageURLProtocol.self]
        let network = URLSession(configuration: config)
        defer { PendingWebpageURLProtocol.onStart = nil; network.invalidateAndCancel() }
        let loader = LobstersPageLoader(session: network, storedCredentialPolicy: .never,
            throttle: LobstersRequestThrottle(minimumInterval: 0))
        let comments = UserCommentFetcher(username: "test", pageLoader: loader)
        let stories = UserStoryFetcher(username: "test", pageLoader: loader)
        let activities: [() async throws -> Void] = [comments.loadIfEmpty, stories.loadIfEmpty]
        for loadActivity in activities {
            let started = expectation(description: "Activity request started")
            PendingWebpageURLProtocol.onStart = { request in
                XCTAssertTrue(["localhost", "127.0.0.1"].contains(request.url?.host ?? ""))
                started.fulfill()
            }
            let task = Task { try await loadActivity() }
            await fulfillment(of: [started], timeout: 5)
            task.cancel()
            do {
                try await task.value
                XCTFail("Expected cancellation")
            } catch is CancellationError {
                // UserView suppresses this when the segmented picker changes.
            } catch {
                XCTFail("Expected CancellationError, got \(error)")
            }
            XCTAssertFalse(comments.loadFailed)
            XCTAssertFalse(stories.loadFailed)
            XCTAssertFalse(comments.isLoading)
            XCTAssertFalse(stories.isLoading)
            XCTAssertFalse(comments.hasLoadedContent)
            XCTAssertFalse(stories.hasLoadedContent)
        }
        XCTAssertTrue(comments.hasAttemptedLoad)
        XCTAssertTrue(stories.hasAttemptedLoad)
    }

    @MainActor
    func testUserCommentsCacheRefreshAndFailureRecovery() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WebpageURLProtocol.self]
        let network = URLSession(configuration: config)
        defer { WebpageURLProtocol.requestHandler = nil; network.invalidateAndCancel() }
        let loader = LobstersPageLoader(session: network, storedCredentialPolicy: .never,
            throttle: LobstersRequestThrottle(minimumInterval: 0))
        let comments = UserCommentFetcher(username: "test", pageLoader: loader)
        var requests = 0
        var fail = false
        WebpageURLProtocol.requestHandler = { request in
            XCTAssertTrue(["localhost", "127.0.0.1"].contains(request.url?.host ?? ""))
            XCTAssertEqual(request.url?.path, "/~test/threads")
            requests += 1
            if fail { throw URLError(.badURL) }
            return (HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data("<ol class='comments'></ol>".utf8))
        }
        try await comments.loadIfEmpty()
        try await comments.loadIfEmpty()
        XCTAssertEqual(requests, 1)
        fail = true
        do { try await comments.reload(); XCTFail("Expected failed refresh") } catch {}
        XCTAssertTrue(comments.loadFailed)
        fail = false
        let requestsAfterFailure = requests
        try await comments.reload()
        XCTAssertFalse(comments.loadFailed)
        XCTAssertTrue(comments.hasLoadedContent)
        XCTAssertEqual(requests, requestsAfterFailure + 1)
    }

    @MainActor
    func testProfileCommentsRemainAvailableDuringActionRefreshes() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WebpageURLProtocol.self]
        let network = URLSession(configuration: config)
        defer { WebpageURLProtocol.requestHandler = nil; network.invalidateAndCancel() }
        let loader = LobstersPageLoader(session: network, storedCredentialPolicy: .never,
            throttle: LobstersRequestThrottle(minimumInterval: 0))
        let comments = UserCommentFetcher(username: "test", pageLoader: loader)
        var html = profileSessionCommentHTML("Original comment")
        var fail = false
        WebpageURLProtocol.requestHandler = { request in
            XCTAssertTrue(["localhost", "127.0.0.1"].contains(request.url?.host ?? ""))
            if fail { throw URLError(.badURL) }
            return (HTTPURLResponse(url: request.url!, statusCode: 200,
                httpVersion: nil, headerFields: nil)!, Data(html.utf8))
        }
        try await comments.loadIfEmpty()
        let originalRows = comments.items
        var refreshed = expectation(description: "Successful action refresh")
        let refresher = LobstersContentRefresher(refreshLiveContent: {
            await UserCommentFetcher.reloadLiveFetchers()
            refreshed.fulfill()
        })
        html = profileSessionCommentHTML("Updated comment")
        refresher.invalidate(reloadWidgets: false)
        XCTAssertEqual(comments.items, originalRows, "Keep navigation rows until refreshed content arrives")
        await fulfillment(of: [refreshed], timeout: 5)
        XCTAssertEqual(comments.items.map(\.html), ["<p>Updated comment</p>"])

        refreshed = expectation(description: "Failed action refresh")
        let refreshedRows = comments.items
        fail = true
        refresher.invalidate(reloadWidgets: false)
        XCTAssertEqual(comments.items, refreshedRows)
        await fulfillment(of: [refreshed], timeout: 5)
        XCTAssertTrue(comments.loadFailed)
        XCTAssertEqual(comments.items, refreshedRows, "A failed routine refresh must preserve navigation")
    }

    @MainActor
    func testProfileCommentsClearImmediatelyAndRecoverAfterFailedSessionRefresh() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WebpageURLProtocol.self]
        let network = URLSession(configuration: config)
        defer { WebpageURLProtocol.requestHandler = nil; network.invalidateAndCancel() }
        let loader = LobstersPageLoader(session: network, storedCredentialPolicy: .never,
            throttle: LobstersRequestThrottle(minimumInterval: 0))
        let comments = UserCommentFetcher(username: "test", pageLoader: loader)
        let unvisited = UserCommentFetcher(username: "unvisited", pageLoader: loader)
        var fail = false
        var html = profileSessionCommentHTML("Moderator-only comment")
        WebpageURLProtocol.requestHandler = { request in
            XCTAssertTrue(["localhost", "127.0.0.1"].contains(request.url?.host ?? ""))
            XCTAssertEqual(request.url?.path, "/~test/threads", "Unvisited profiles must not load")
            if fail { throw URLError(.badURL) }
            return (HTTPURLResponse(url: request.url!, statusCode: 200,
                httpVersion: nil, headerFields: nil)!, Data(html.utf8))
        }
        try await comments.loadIfEmpty()
        XCTAssertTrue(try XCTUnwrap(comments.items.first).html.contains("Moderator-only"))

        var refreshed = expectation(description: "Failed signed-out refresh")
        let refresher = LobstersContentRefresher(refreshLiveContent: {
            await UserCommentFetcher.reloadLiveFetchers()
            refreshed.fulfill()
        })
        fail = true
        refresher.invalidate(reloadWidgets: false, authenticationChanged: true)
        XCTAssertTrue(comments.items.isEmpty, "Clear restricted rows before awaiting the network")
        XCTAssertFalse(comments.hasLoadedContent)
        await fulfillment(of: [refreshed], timeout: 5)
        XCTAssertTrue(comments.loadFailed)
        XCTAssertTrue(comments.items.isEmpty, "A failed refresh cannot restore the old account's rows")

        refreshed = expectation(description: "Recovered signed-out refresh")
        fail = false
        html = profileSessionCommentHTML("Public comment")
        refresher.invalidate(reloadWidgets: false)
        await fulfillment(of: [refreshed], timeout: 5)
        XCTAssertFalse(comments.loadFailed)
        XCTAssertTrue(comments.hasLoadedContent)
        XCTAssertEqual(comments.items.map(\.html), ["<p>Public comment</p>"])
        XCTAssertFalse(unvisited.hasAttemptedLoad)
    }

    @MainActor
    func testProfileCommentsRejectAuthenticatedResponseAfterInvalidation() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PendingWebpageURLProtocol.self]
        let network = URLSession(configuration: config)
        defer { PendingWebpageURLProtocol.onLoad = nil; network.invalidateAndCancel() }
        let loader = LobstersPageLoader(session: network, storedCredentialPolicy: .never,
            throttle: LobstersRequestThrottle(minimumInterval: 0))
        let comments = UserCommentFetcher(username: "test", pageLoader: loader)
        let started = expectation(description: "Authenticated request started")
        var pending: PendingWebpageURLProtocol?
        PendingWebpageURLProtocol.onLoad = { request in
            XCTAssertTrue(["localhost", "127.0.0.1"].contains(request.request.url?.host ?? ""))
            pending = request
            started.fulfill()
        }
        let load = Task { try await comments.loadIfEmpty() }
        await fulfillment(of: [started], timeout: 5)
        let refresher = LobstersContentRefresher(refreshLiveContent: {})
        refresher.invalidate(reloadWidgets: false, authenticationChanged: true)
        try XCTUnwrap(pending).respond(with: profileSessionCommentHTML("Late moderator-only comment"))
        try await load.value
        XCTAssertTrue(comments.items.isEmpty)
        XCTAssertFalse(comments.hasLoadedContent)
        XCTAssertFalse(comments.isLoading)
    }

    private func profileSessionCommentHTML(_ body: String) -> String {
        """
        <ol class="comments"><li class="comments_subtree"><div class="comment" data-shortid="cached">
          <div class="byline"><a href="/~test">test</a><a href="/c/cached"><time datetime="2026-12-13T09:58:26Z">now</time></a> | on: <a href="/s/story1/title">Story</a></div>
          <div class="comment_text"><p>\(body)</p></div>
        </div><ol class="comments"></ol></li></ol>
        """
    }

    @MainActor
    func testLocalExpandedUserProfileAndComments() async throws {
        guard ProcessInfo.processInfo.environment["RUN_PROFILE_FIELDS_TESTS"] == "1" else {
            throw XCTSkip("Requires the disposable profile fixture")
        }
        guard ["localhost", "127.0.0.1"].contains(APIConfiguration.shared.baseURL.host ?? "") else {
            throw XCTSkip("Profile integration checks require a loopback server")
        }
        let user = try await UserFetcher("test").load()
        XCTAssertTrue(user.homepage?.hasSuffix("/about") == true)
        XCTAssertEqual(user.profile?.hats.first?.name, "Claw creator")
        XCTAssertGreaterThanOrEqual(user.profile?.storyCount ?? 0, 3)
        XCTAssertEqual(user.profile?.commentCount, 3)
        let comments = UserCommentFetcher(username: "test")
        try await comments.loadIfEmpty()
        XCTAssertEqual(comments.items.count, 3)
        XCTAssertTrue(comments.items.allSatisfy { $0.storyTitle.hasPrefix("Claw Profile Story") })
        XCTAssertTrue(comments.items.allSatisfy { $0.html.contains("Profile comment") })
        let uppercase = UserCommentFetcher(username: "TEST")
        try await uppercase.loadIfEmpty()
        XCTAssertEqual(uppercase.items, comments.items)
    }
}

extension WebpageFetcherTests {
    private func savedPage(_ ids: [String], username: String = "alice", more: Bool = false) -> String {
        let rows = ids.map { id in
            """
            <li class="story saved" data-shortid="\(id)">
              <h2 class="link"><a class="u-url" href="/s/\(id)">Story \(id)</a></h2>
            </li>
            """
        }.joined()
        let next = more ? "<a rel='next' href='/saved/page/2'>Page 2</a>" : ""
        return "<body data-username='\(username)'><ol class='stories'>\(rows)</ol>\(next)</body>"
    }

    @MainActor
    func testSavedStoriesPaginationRefreshAndRecovery() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WebpageURLProtocol.self]
        let network = URLSession(configuration: config)
        defer { WebpageURLProtocol.requestHandler = nil; network.invalidateAndCancel() }
        let loader = LobstersPageLoader(session: network, storedCredentialPolicy: .never,
            throttle: LobstersRequestThrottle(minimumInterval: 0))
        let saved = SavedStoriesFetcher(username: "alice", pageLoader: loader)
        var paths: [String] = []
        var html = savedPage(["one", "two"], more: true)
        WebpageURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertTrue(["localhost", "127.0.0.1"].contains(url.host ?? ""))
            paths.append(url.path)
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(html.utf8))
        }
        try await saved.loadIfEmpty()
        try await saved.loadIfEmpty()
        XCTAssertEqual(paths, ["/saved"])
        XCTAssertEqual(saved.items.map(\.id), ["one", "two"])
        XCTAssertTrue(saved.items.allSatisfy { $0.user_saved == true })
        XCTAssertTrue(saved.hasMorePages)

        html = "<body>Login</body>"
        do { try await saved.more(saved.items.last); XCTFail("A login page must fail") } catch {}
        XCTAssertEqual(saved.failedPage, 2)
        XCTAssertEqual(saved.items.map(\.id), ["one", "two"])
        html = savedPage(["two", "three"])
        try await saved.more(saved.items.last)
        try await saved.more(saved.items.last)
        XCTAssertEqual(paths, ["/saved", "/saved/page/2", "/saved/page/2"])
        XCTAssertFalse(saved.loadFailed)
        XCTAssertFalse(saved.hasMorePages)
        XCTAssertEqual(saved.items.map(\.id), ["one", "two", "three"])

        html = savedPage(["private"], username: "bob")
        do { try await saved.reload(); XCTFail("Wrong account") } catch {}
        XCTAssertEqual(saved.failedPage, 1)
        XCTAssertEqual(saved.items.map(\.id), ["one", "two", "three"])
        saved.confirm(shortID: "two", saved: false)
        XCTAssertEqual(saved.items.map(\.id), ["one", "three"])
        html = savedPage([])
        try await saved.loadIfEmpty()
        XCTAssertTrue(saved.hasLoadedContent)
        XCTAssertTrue(saved.items.isEmpty)
        XCTAssertFalse(saved.hasMorePages)
        saved.confirm(shortID: "new", saved: true)
        html = savedPage(["new"])
        try await saved.loadIfEmpty()
        XCTAssertEqual(saved.items.map(\.id), ["new"])
        XCTAssertEqual(paths.last, "/saved")
    }

    @MainActor
    func testReturningSavedFooterTakesOverCancelledPaginationOnly() async throws {
        enum Outcome: CaseIterable { case cancelled, succeeded, failed }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PendingWebpageURLProtocol.self]
        let network = URLSession(configuration: config)
        defer { PendingWebpageURLProtocol.onLoad = nil; network.invalidateAndCancel() }
        let loader = LobstersPageLoader(session: network, storedCredentialPolicy: .never,
            throttle: LobstersRequestThrottle(minimumInterval: 0))
        for outcome in Outcome.allCases {
            let saved = SavedStoriesFetcher(username: "alice", pageLoader: loader)
            PendingWebpageURLProtocol.onLoad = { $0.respond(with: self.savedPage(["one"], more: true)) }
            try await saved.loadIfEmpty()
            let row = try XCTUnwrap(saved.items.last)
            let started = expectation(description: "Saved page two started")
            let requests = StoryRequestCounter()
            var pending: PendingWebpageURLProtocol?
            PendingWebpageURLProtocol.onLoad = { request in
                XCTAssertEqual(request.request.url?.path, "/saved/page/2")
                XCTAssertEqual(request.request.cachePolicy, .reloadIgnoringLocalCacheData)
                requests.increment()
                if requests.count == 1 {
                    pending = request
                    started.fulfill()
                } else {
                    request.respond(with: self.savedPage(["two"]))
                }
            }
            let first = Task { try await saved.more(row) }
            await fulfillment(of: [started], timeout: 5)
            let request = try XCTUnwrap(pending)
            if outcome == .cancelled {
                first.cancel()
            } else {
                Task { @MainActor in
                    request.respond(with: outcome == .failed
                        ? "<body data-username='alice'>Error</body>" : self.savedPage(["two"]))
                }
            }
            // Reappear before the previous footer's request clears its loading flag.
            XCTAssertTrue(saved.isLoadingMore)
            try await saved.loadIfEmpty()
            try await saved.more(row)
            switch outcome {
            case .cancelled: await assertCancelled(first)
            case .succeeded: try await first.value
            case .failed:
                do { try await first.value; XCTFail("Invalid markup must fail") }
                catch StoryListHTMLParserError.missingStories {}
            }
            XCTAssertEqual(requests.count, outcome == .cancelled ? 2 : 1)
            XCTAssertFalse(saved.isLoadingMore)
            XCTAssertEqual(saved.loadFailed, outcome == .failed)
            if outcome == .failed {
                XCTAssertEqual(saved.failedPage, 2)
                XCTAssertEqual(saved.page, 2)
                XCTAssertEqual(saved.items.map(\.id), ["one"])
                try await saved.more(row)
                XCTAssertEqual(requests.count, 2, "A real failure needs an explicit retry")
            }
            XCTAssertEqual(saved.items.map(\.id), ["one", "two"])
            XCTAssertEqual(saved.page, 3)
            XCTAssertFalse(saved.hasMorePages)
            XCTAssertFalse(saved.loadFailed)
            XCTAssertNil(saved.failedPage)
        }
    }

    @MainActor
    func testReturningSavedFooterDiscardsInvalidatedCursor() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PendingWebpageURLProtocol.self]
        let network = URLSession(configuration: config)
        defer { PendingWebpageURLProtocol.onLoad = nil; network.invalidateAndCancel() }
        let loader = LobstersPageLoader(session: network, storedCredentialPolicy: .never,
            throttle: LobstersRequestThrottle(minimumInterval: 0))
        let saved = SavedStoriesFetcher(username: "alice", pageLoader: loader)
        PendingWebpageURLProtocol.onLoad = { $0.respond(with: self.savedPage(["one"], more: true)) }
        try await saved.loadIfEmpty()
        let started = expectation(description: "Saved page two started")
        let requests = StoryRequestCounter()
        var pending: PendingWebpageURLProtocol?
        PendingWebpageURLProtocol.onLoad = { request in
            requests.increment()
            pending = request
            started.fulfill()
        }
        let row = try XCTUnwrap(saved.items.last)
        let first = Task { try await saved.more(row) }
        await fulfillment(of: [started], timeout: 5)
        let appeared = expectation(description: "Saved footer reappeared")
        let returning = Task {
            appeared.fulfill()
            try await saved.more(row)
        }
        await fulfillment(of: [appeared], timeout: 5)
        saved.invalidatePagination()
        try XCTUnwrap(pending).respond(with: savedPage(["two"]))
        try await first.value
        try await returning.value
        XCTAssertEqual(requests.count, 1, "Do not take over an invalidated cursor")
        XCTAssertEqual(saved.items.map(\.id), ["one"])
        XCTAssertEqual(saved.page, 2)
        XCTAssertFalse(saved.hasLoadedContent)
        XCTAssertFalse(saved.isLoadingMore)
        XCTAssertFalse(saved.loadFailed)
    }

    @MainActor
    func testSavedStoriesRecoverInterruptedInitialAndNextPages() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WebpageURLProtocol.self]
        let network = URLSession(configuration: config)
        defer { WebpageURLProtocol.requestHandler = nil; network.invalidateAndCancel() }
        let loader = LobstersPageLoader(session: network, storedCredentialPolicy: .never,
            throttle: LobstersRequestThrottle(minimumInterval: 0))
        let saved = SavedStoriesFetcher(username: "alice", pageLoader: loader)
        for paginating in [false, true] {
            let requests = StoryRequestCounter()
            WebpageURLProtocol.requestHandler = { request in
                let url = try XCTUnwrap(request.url)
                XCTAssertEqual(url.path, paginating ? "/saved/page/2" : "/saved")
                XCTAssertEqual(request.cachePolicy, .reloadIgnoringLocalCacheData)
                requests.increment()
                if requests.count == 1 { throw URLError(.cancelled) }
                let html = self.savedPage(paginating ? ["two"] : ["one"], more: !paginating)
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(html.utf8))
            }
            if paginating { try await saved.more(saved.items.last) }
            else { try await saved.loadIfEmpty() }
            XCTAssertEqual(requests.count, 2, "Recover one interruption without another appearance")
            XCTAssertEqual(saved.items.map(\.id), paginating ? ["one", "two"] : ["one"])
            XCTAssertEqual(saved.page, paginating ? 3 : 2)
            XCTAssertEqual(saved.hasMorePages, !paginating)
            XCTAssertTrue(saved.hasLoadedContent)
            XCTAssertFalse(saved.loadFailed)
            XCTAssertNil(saved.failedPage)
            XCTAssertFalse(saved.isLoading)
            XCTAssertFalse(saved.isLoadingMore)
        }
    }

    @MainActor
    func testSavedStoriesOfferRetryAfterRepeatedInterruptions() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WebpageURLProtocol.self]
        let network = URLSession(configuration: config)
        defer { WebpageURLProtocol.requestHandler = nil; network.invalidateAndCancel() }
        let loader = LobstersPageLoader(session: network, storedCredentialPolicy: .never,
            throttle: LobstersRequestThrottle(minimumInterval: 0))
        let saved = SavedStoriesFetcher(username: "alice", pageLoader: loader)
        for paginating in [false, true] {
            let requests = StoryRequestCounter()
            WebpageURLProtocol.requestHandler = { _ in
                requests.increment()
                throw URLError(.cancelled)
            }
            await assertCancelled(Task {
                if paginating { try await saved.more(saved.items.last) }
                else { try await saved.loadIfEmpty() }
            })
            XCTAssertEqual(requests.count, 2, "Retry automatically only once")
            XCTAssertTrue(saved.loadFailed, "An interrupted visible request needs the Try Again control")
            XCTAssertEqual(saved.failedPage, paginating ? 2 : 1)
            XCTAssertEqual(saved.items.map(\.id), paginating ? ["one"] : [])
            XCTAssertEqual(saved.page, paginating ? 2 : 1, "Never advance an interrupted cursor")
            XCTAssertEqual(saved.hasLoadedContent, paginating)
            XCTAssertTrue(saved.hasAttemptedLoad)
            XCTAssertFalse(saved.isLoading)
            XCTAssertFalse(saved.isLoadingMore)

            WebpageURLProtocol.requestHandler = { request in
                let url = try XCTUnwrap(request.url)
                XCTAssertEqual(url.path, paginating ? "/saved/page/2" : "/saved")
                let html = self.savedPage(paginating ? ["two"] : ["one"], more: !paginating)
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(html.utf8))
            }
            // Match the Saved retry button's first-page versus next-page routing.
            if saved.failedPage == 1 { try await saved.load() }
            else { try await saved.more(saved.items.last) }
            XCTAssertEqual(saved.items.map(\.id), paginating ? ["one", "two"] : ["one"])
            XCTAssertEqual(saved.page, paginating ? 3 : 2)
            XCTAssertFalse(saved.loadFailed)
            XCTAssertNil(saved.failedPage)
        }
    }

    @MainActor
    func testSavedStoriesLeavingAnAppearanceDoesNotShowFailure() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WebpageURLProtocol.self]
        let network = URLSession(configuration: config)
        defer { WebpageURLProtocol.requestHandler = nil; network.invalidateAndCancel() }
        let loader = LobstersPageLoader(session: network, storedCredentialPolicy: .never,
            throttle: LobstersRequestThrottle(minimumInterval: 0))
        let saved = SavedStoriesFetcher(username: "alice", pageLoader: loader)
        let leaving = Task { try await saved.loadIfEmpty() }
        leaving.cancel()
        await assertCancelled(leaving)
        XCTAssertFalse(saved.hasAttemptedLoad)
        XCTAssertFalse(saved.hasLoadedContent)
        XCTAssertFalse(saved.loadFailed)
        XCTAssertNil(saved.failedPage)
        XCTAssertFalse(saved.isLoading)

        WebpageURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!,
                    Data(self.savedPage(["one"]).utf8))
        }
        try await saved.loadIfEmpty()
        XCTAssertEqual(saved.items.map(\.id), ["one"])
        WebpageURLProtocol.requestHandler = { _ in throw URLError(.cancelled) }
        await assertCancelled(Task { try await saved.reload() })
        XCTAssertEqual(saved.items.map(\.id), ["one"], "A refresh keeps the last loaded list")
        XCTAssertTrue(saved.hasLoadedContent)
        XCTAssertFalse(saved.isReloading)
        XCTAssertFalse(saved.loadFailed)
        XCTAssertNil(saved.failedPage)
    }

    @MainActor
    func testSavedStoriesRejectLatePagesAfterUnsaveAndSignOut() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PendingWebpageURLProtocol.self]
        let network = URLSession(configuration: config)
        defer { PendingWebpageURLProtocol.onLoad = nil; network.invalidateAndCancel() }
        let loader = LobstersPageLoader(session: network, storedCredentialPolicy: .never,
            throttle: LobstersRequestThrottle(minimumInterval: 0))
        let saved = SavedStoriesFetcher(username: "alice", pageLoader: loader)
        for signedOut in [false, true] {
            let started = expectation(description: "Saved page requested")
            var pending: PendingWebpageURLProtocol?
            PendingWebpageURLProtocol.onLoad = { request in
                pending = request
                started.fulfill()
            }
            let load = Task { try await saved.load() }
            await fulfillment(of: [started], timeout: 5)
            if signedOut { saved.invalidateContent() }
            else { saved.confirm(shortID: "one", saved: false) }
            try XCTUnwrap(pending).respond(with: savedPage(["one"]))
            try await load.value
            XCTAssertTrue(saved.items.isEmpty)
            XCTAssertFalse(saved.isLoading)
            XCTAssertFalse(saved.hasLoadedContent)
        }
    }

    @MainActor
    func testSavedStoriesSwitchAccountsAndClearConfirmations() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WebpageURLProtocol.self]
        let network = URLSession(configuration: config)
        defer { WebpageURLProtocol.requestHandler = nil; network.invalidateAndCancel() }
        let loader = LobstersPageLoader(session: network, storedCredentialPolicy: .never,
            throttle: LobstersRequestThrottle(minimumInterval: 0))
        let coordinator = LobstersSessionCoordinator()
        let dataStore = WKWebsiteDataStore.nonPersistent()
        let session = LobstersSession(pageLoader: loader,
            webClient: LobstersWebViewClient(dataStore: dataStore),
            storyWebClient: LobstersWebViewClient(dataStore: dataStore),
            avatarLoader: LobstersAvatarLoader(pageLoader: loader), coordinator: coordinator)
        let source = LobstersSession(coordinator: coordinator)
        session.setEntitlementAvailable(true)
        let cookie = try XCTUnwrap(HTTPCookie(properties: [
            .name: LobstersCredentialStore.cookieName, .value: "local-test",
            .domain: APIConfiguration.shared.baseURL.host!, .path: "/"
        ]))
        var html = savedPage(["one"])
        WebpageURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertFalse(url.path.hasPrefix("/s/"), "Saved must never visit a discussion")
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(html.utf8))
        }

        await coordinator.didAuthenticate(username: "alice", cookie: cookie, source: source)
        let first = try XCTUnwrap(session.savedStories(forProfile: "Alice"))
        XCTAssertNil(session.savedStories(forProfile: "bob"))
        try await first.load()
        var story = try XCTUnwrap(first.items.first)
        var profileRow = story
        profileRow.user_saved = nil
        profileRow.swipeStateRequestStartedAt = nil
        XCTAssertEqual(session.isSaved(profileRow), true)
        let now = Date()
        coordinator.didSave(shortID: story.id, change: .init(enabled: false, confirmedAt: now), username: "alice")
        XCTAssertFalse(try XCTUnwrap(session.isSaved(story)))
        XCTAssertEqual(session.isSaved(profileRow), false)
        XCTAssertTrue(first.items.isEmpty)
        html = savedPage([])
        try await first.reload()
        XCTAssertEqual(session.isSaved(profileRow), false, "An empty list must preserve a confirmed unsave")
        story.swipeStateRequestStartedAt = Date()
        XCTAssertTrue(try XCTUnwrap(session.isSaved(story)), "Newer reads must supersede older confirmations")
        try await first.reload()
        XCTAssertNil(session.isSaved(story), "A later removal must invalidate a web save seen only in the feed")
        XCTAssertEqual(session.isSaved(profileRow), false)
        html = savedPage(["one"])
        try await first.load()
        XCTAssertEqual(first.items.count, 1)
        XCTAssertEqual(session.isSaved(profileRow), true, "A web save must supersede the older local removal")

        html = savedPage(["two"], more: true)
        try await first.reload()
        XCTAssertEqual(session.isSaved(profileRow), true, "Missing from page one does not mean unsaved")
        html = savedPage(["three"])
        try await first.more(first.items.last)
        XCTAssertNil(session.isSaved(profileRow), "An external removal and a tag filter look the same in Saved")

        html = savedPage(["other"], username: "bob")
        await coordinator.didAuthenticate(username: "bob", cookie: cookie, source: source)
        XCTAssertNil(session.savedStories(forProfile: "alice"))
        let second = try XCTUnwrap(session.savedStories(forProfile: "bob"))
        XCTAssertTrue(first.items.isEmpty)
        XCTAssertTrue(second.items.isEmpty)
        XCTAssertNil(session.isSaved(profileRow))
        story.swipeStateRequestStartedAt = now
        XCTAssertNil(session.isSaved(story), "Do not show Alice’s saved state while Bob’s feed loads")
        try await second.load()
        XCTAssertEqual(second.items.map(\.id), ["other"])
        await coordinator.didSignOut(source: source)
        XCTAssertNil(session.savedStories(forProfile: "bob"))
        XCTAssertTrue(second.items.isEmpty)
    }
}

extension WebpageFetcherTests {
    @MainActor
    private func withBookmarkSession(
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
        config.protocolClasses = [WebpageURLProtocol.self]
        let network = URLSession(configuration: config)
        defer { WebpageURLProtocol.requestHandler = nil; network.invalidateAndCancel() }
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
        WebpageURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertEqual(url.path, "/~alice")
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data())
        }
        await coordinator.didAuthenticate(username: "alice", cookie: cookie, source: source)
        try await test(session, loader)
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
            WebpageURLProtocol.requestHandler = { request in
                let url = try XCTUnwrap(request.url)
                let body: String
                if request.httpMethod == "POST" {
                    posts.append(url.path)
                    saved = url.lastPathComponent == "save"
                    // The server commits the first attempt but we lose its response.
                    if interruptPost { throw URLError(.cancelled) }
                    body = #"{"saved":\#(saved)}"#
                } else {
                    XCTAssertEqual(url.path, "/~test/stories")
                    if interruptLookup { throw URLError(.cancelled) }
                    body = """
                    <meta name="csrf-token" content="token"><body data-username="alice">
                    <li id="story_item"><form class="saver" action="/stories/item/\(saved ? "unsave" : "save")"></form></li></body>
                    """
                }
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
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
            WebpageURLProtocol.requestHandler = { request in
                let url = try XCTUnwrap(request.url)
                if request.httpMethod == "POST" {
                    task.cancel()
                    throw URLError(.cancelled)
                }
                let html = #"<meta name="csrf-token" content="token"><body data-username="alice"></body>"#
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(html.utf8))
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
            var row = NewestStory.placeholder
            row.short_id = "item"
            row.listPage = .newest(1)
            row.isMerged = false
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
                    body = #"<meta name="csrf-token" content="fresh"><body data-username="alice"></body>"#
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
            var headline = NewestStory.placeholder
            headline.short_id = "lead"
            headline.listPage = .hottest(1)
            headline.isMerged = false
            headline.user_saved = false
            headline.swipeStateRequestStartedAt = Date()
            var other = headline
            other.short_id = "other"
            var sub = headline
            sub.short_id = "sub"
            sub.listPage = .newest(1)
            sub.isMerged = true
            var paths: [String] = []
            WebpageURLProtocol.requestHandler = { request in
                let url = try XCTUnwrap(request.url)
                let path = url.path == "/" ? "" : url.path
                paths.append(path)
                let body: String
                switch path {
                case "":
                    body = """
                    <meta name="csrf-token" content="token"><body data-username="alice">
                    <li id="story_other"><form class="saver" action="/stories/other/save"></form></li></body>
                    """
                case "/stories/sub/save": body = #"{"saved":true}"#
                case "/page/2":
                    body = """
                    <meta name="csrf-token" content="token"><body data-username="alice">
                    <li id="story_lead"><span class="merge">2</span>
                    <form class="saver" action="/stories/lead/unsave"></form></li></body>
                    """
                default:
                    XCTFail("Unexpected lookup \(path)")
                    throw URLError(.badURL)
                }
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
            }

            try await session.saveFromList(sub, desiredState: true)
            // A different visible row has already checked the original page.
            await session.refreshMergedBookmarks(for: other)
            XCTAssertEqual(paths, ["", "/stories/sub/save", ""])
            await session.refreshMergedBookmarks(for: headline)
            await session.refreshMergedBookmarks(for: headline)
            XCTAssertEqual(session.isSaved(headline), true)
            XCTAssertEqual(session.isSaved(other), false)
            XCTAssertEqual(paths, ["", "/stories/sub/save", "", "/page/2"])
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
            XCTAssertNil(detail.mergedSubmissionIDs)
            var headline = NewestStory.placeholder
            headline.short_id = "lead"
            headline.isMerged = true
            headline.listPage = .hottest(1)
            var paths: [String] = []
            var saved = false
            WebpageURLProtocol.requestHandler = { request in
                let url = try XCTUnwrap(request.url)
                let path = url.path == "/" ? "" : url.path
                paths.append(path)
                let body: String
                switch path {
                case "":
                    body = #"<meta name="csrf-token" content="token"><body data-username="alice"></body>"#
                case "/stories/lead/save", "/stories/lead/unsave":
                    saved = path.hasSuffix("/save")
                    body = #"{"saved":\#(saved)}"#
                case "/~author/stories":
                    body = """
                    <meta name="csrf-token" content="token"><body data-username="alice">
                    <li id="story_sub"><span class="merge">merged</span>
                    <form class="saver" action="/stories/sub/\(saved ? "unsave" : "save")"></form></li></body>
                    """
                default:
                    XCTFail("Updating the header must not open a discussion or Newest: \(path)")
                    throw URLError(.badURL)
                }
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
            }

            await session.refreshMergedBookmarks(for: detail)
            XCTAssertTrue(paths.isEmpty)
            for desired in [true, false] {
                paths.removeAll()
                try await session.saveFromList(headline, desiredState: desired)
                await session.refreshMergedBookmarks(for: detail)
                await session.refreshMergedBookmarks(for: detail)
                XCTAssertEqual(session.isSaved(detail), desired)
                XCTAssertEqual(paths, ["", "/stories/lead/\(desired ? "save" : "unsave")", "/~author/stories"])
            }
        }
    }

    @MainActor
    func testRetainedHeadlineDiscoversMergeAfterFeedLoaded() async throws {
        try await withBookmarkSession { session, _ in
            var headline = NewestStory.placeholder
            headline.short_id = "lead"
            headline.listPage = .hottest(1)
            headline.isMerged = false
            headline.user_saved = false
            headline.swipeStateRequestStartedAt = Date()
            var other = headline
            other.short_id = "other"
            var sub = headline
            sub.short_id = "sub"
            sub.isMerged = true
            sub.listPage = .newest(1)
            var saved = false
            var paths: [String] = []
            WebpageURLProtocol.requestHandler = { request in
                let url = try XCTUnwrap(request.url)
                let path = url.path == "/" ? "" : url.path
                paths.append(path)
                let body: String
                switch path {
                case "", "/page/2":
                    let id = path.isEmpty ? "lead" : "older"
                    body = """
                    <meta name="csrf-token" content="token"><body data-username="alice">
                    <li id="story_\(id)"><span class="merge">2</span>
                    <form class="saver" action="/stories/\(id)/\(saved ? "unsave" : "save")"></form></li>
                    <li id="story_other"><form class="saver" action="/stories/other/save"></form></li></body>
                    """
                case "/stories/sub/save", "/stories/sub/unsave":
                    XCTAssertEqual(request.httpMethod, "POST")
                    saved = path.hasSuffix("/save")
                    body = #"{"saved":\#(saved)}"#
                default:
                    XCTFail("Do not open discussions, visit Newest or search unrelated profiles: \(url)")
                    throw URLError(.badURL)
                }
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
            }
            var older = headline
            older.short_id = "older"
            older.listPage = .hottest(2)
            XCTAssertEqual(session.isSaved(headline), false)
            for desired in [true, false] {
                paths.removeAll()
                try await session.saveFromList(sub, desiredState: desired)
                XCTAssertNil(session.isSaved(headline), "Do not offer an old action for a newly discovered merge")
                XCTAssertEqual(session.isSaved(other), false)
                await session.refreshMergedBookmarks(for: other)
                await session.refreshMergedBookmarks(for: headline)
                await session.refreshMergedBookmarks(for: older)
                await session.refreshMergedBookmarks(for: older)
                XCTAssertEqual(session.isSaved(headline), desired)
                XCTAssertEqual(session.isSaved(older), desired)
                XCTAssertEqual(session.isSaved(other), false)
                XCTAssertEqual(paths, ["", "/stories/sub/\(desired ? "save" : "unsave")", "", "/page/2"])
            }
        }
    }

    @MainActor
    func testRetainedNewestDiscoversMergeThroughSharedSubmitterPages() async throws {
        try await withBookmarkSession { session, _ in
            var sub = NewestStory.placeholder
            sub.short_id = "sub"
            sub.listPage = .newest(1)
            sub.submitter_user = "test"
            sub.isMerged = false
            sub.user_saved = false
            sub.swipeStateRequestStartedAt = Date()
            var ordinary = sub
            ordinary.short_id = "ordinary"
            var older = sub
            older.short_id = "older"
            older.listPage = .newest(2)
            var headline = sub
            headline.short_id = "lead"
            headline.listPage = .hottest(1)
            headline.isMerged = true

            var saved = false
            var paths: [String] = []
            WebpageURLProtocol.requestHandler = { request in
                let url = try XCTUnwrap(request.url)
                let path = url.path == "/" ? "" : url.path
                paths.append(path)
                let body: String
                if request.httpMethod == "POST" {
                    saved = path.hasSuffix("/save")
                    body = #"{"saved":\#(saved)}"#
                } else {
                    let id: String
                    var extra = ""
                    switch path {
                    case "": id = "lead"
                    case "/~test/stories":
                        id = "sub"
                        extra = """
                        <li id="story_ordinary"><form class="saver" action="/stories/ordinary/save"></form></li>
                        <a rel="next" href="/~test/stories/page/2">Next</a>
                        """
                    case "/~test/stories/page/2": id = "older"
                    default:
                        XCTFail("Unexpected lookup \(path)")
                        throw URLError(.badURL)
                    }
                    body = """
                    <meta name="csrf-token" content="token"><body data-username="alice">
                    <li id="story_\(id)"><span class="merge">merged</span>
                    <form class="saver" action="/stories/\(id)/\(saved ? "unsave" : "save")"></form></li>
                    \(extra)</body>
                    """
                }
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
            }

            await session.refreshMergedBookmarks(for: sub)
            XCTAssertTrue(paths.isEmpty)
            for desired in [true, false] {
                paths.removeAll()
                try await session.saveFromList(headline, desiredState: desired)
                await session.refreshMergedBookmarks(for: ordinary)
                await session.refreshMergedBookmarks(for: sub)
                XCTAssertEqual(session.isSaved(sub), desired)
                XCTAssertEqual(session.isSaved(ordinary), false)
                XCTAssertEqual(paths, ["", "/stories/lead/\(desired ? "save" : "unsave")", "/~test/stories"])
                await session.refreshMergedBookmarks(for: older)
                await session.refreshMergedBookmarks(for: older)
                XCTAssertEqual(session.isSaved(older), desired)
                XCTAssertEqual(paths.dropFirst(3), ["/~test/stories/page/2"])
            }
        }
    }

    @MainActor
    func testSaveOnRetainedNewestSubmissionChecksForMergeBeforeUpdatingHeadline() async throws {
        try await withBookmarkSession { session, _ in
            var submission = NewestStory.placeholder
            submission.short_id = "sub"
            submission.listPage = .newest(1)
            submission.submitter_user = "test"
            submission.user_saved = false
            submission.isMerged = false
            submission.swipeStateRequestStartedAt = Date()
            var headline = submission
            headline.short_id = "lead"
            headline.listPage = .hottest(1)
            headline.isMerged = true

            var saved = false
            var paths: [String] = []
            var moved = true
            WebpageURLProtocol.requestHandler = { request in
                let url = try XCTUnwrap(request.url)
                let path = url.path == "/" ? "" : url.path
                paths.append(path)
                let body: String
                switch path {
                case "/~test/stories", "":
                    // The token is still usable if another submission has pushed this one off page one.
                    let id = path.isEmpty ? "lead" : (moved ? "other" : "sub")
                    let marker = id == "other" ? "" : #"<span class="merge">merged</span>"#
                    body = """
                    <meta name="csrf-token" content="token"><body data-username="alice">
                    <li id="story_\(id)">\(marker)<form class="saver"
                    action="/stories/\(id)/\(saved ? "unsave" : "save")"></form></li></body>
                    """
                case "/stories/sub/save", "/stories/sub/unsave":
                    XCTAssertEqual(request.httpMethod, "POST")
                    saved = path.hasSuffix("/save")
                    body = #"{"saved":\#(saved)}"#
                default:
                    XCTFail("Unexpected lookup \(path)")
                    throw URLError(.badURL)
                }
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
            }
            for desired in [true, false] {
                paths.removeAll()
                try await session.saveFromList(submission, desiredState: desired)
                XCTAssertEqual(session.isSaved(submission), desired)
                XCTAssertNil(session.isSaved(headline))
                await session.refreshMergedBookmarks(for: headline)
                XCTAssertEqual(session.isSaved(headline), desired)
                XCTAssertEqual(paths, ["/~test/stories", "/stories/sub/\(desired ? "save" : "unsave")", ""])
                moved = false
            }
        }
    }

    @MainActor
    func testSavedRefreshDiscoversMergeAfterNewestLoaded() async throws {
        try await withBookmarkSession { session, _ in
            let saved = try XCTUnwrap(session.savedStories(forProfile: "alice"))
            var row = NewestStory.placeholder
            row.short_id = "sub"
            row.submitter_user = "test"
            row.listPage = .newest(1)
            row.isMerged = false
            row.user_saved = false
            row.swipeStateRequestStartedAt = Date()
            var merged = false
            var paths: [String] = []
            WebpageURLProtocol.requestHandler = { request in
                let url = try XCTUnwrap(request.url)
                paths.append(url.path)
                let body: String
                switch url.path {
                case "/saved":
                    body = merged ? self.savedPage(["lead"], more: true).replacingOccurrences(
                        of: "<h2", with: "<span class='merge'>2</span><h2") : self.savedPage([])
                case "/~test/stories":
                    body = """
                    <meta name="csrf-token" content="token"><body data-username="alice">
                    <li id="story_sub"><span class="merge">merged</span>
                    <form class="saver" action="/stories/sub/unsave"></form></li></body>
                    """
                default:
                    XCTFail("Unexpected lookup \(url)")
                    throw URLError(.badURL)
                }
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
            }
            try await saved.load()
            await session.refreshMergedBookmarks(for: row)
            XCTAssertEqual(paths, ["/saved"])
            XCTAssertEqual(session.isSaved(row), false)
            merged = true
            try await saved.load()
            XCTAssertTrue(saved.hasMorePages)
            await session.refreshMergedBookmarks(for: row)
            await session.refreshMergedBookmarks(for: row)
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
            WebpageURLProtocol.requestHandler = { request in
                let url = try XCTUnwrap(request.url)
                XCTAssertEqual(url.host, base.host)
                let body: String
                if request.httpMethod == "POST" {
                    posts.append(url.path)
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Accept"), "application/json")
                    XCTAssertEqual(request.value(forHTTPHeaderField: "X-CSRF-Token"), "test-token")
                    XCTAssertEqual(request.value(forHTTPHeaderField: "Cookie"), "\(LobstersCredentialStore.cookieName)=bookmark-test")
                    body = result
                } else {
                    XCTAssertTrue(["", "/", "/~alice", "/~test/stories"].contains(url.path), url.path)
                    body = """
                    <meta name="csrf-token" content="test-token">
                    <body data-username="\(username)">
                    <li id="story_lnktgt"><form class="saver" action="/stories/lnktgt/save"></form></li>
                    </body>
                    """
                }
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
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
            WebpageURLProtocol.requestHandler = { request in
                let url = try XCTUnwrap(request.url)
                paths.append(url.path)
                let body = request.httpMethod == "POST" ? #"{"saved":true}"# : html
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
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

            let revision = session.mergedBookmarksChangedAt
            paths.removeAll()
            html = """
            <meta name="csrf-token" content="token"><body data-username="alice">
            <li id="story_older"><form class="saver" action="/stories/older/save"></form></li>
            </body>
            """
            try await session.saveFromList(row, desiredState: nil)
            XCTAssertEqual(paths, ["/page/2", "/stories/older/save"])
            XCTAssertEqual(session.isSaved(row), true)
            XCTAssertEqual(session.mergedBookmarksChangedAt, revision, "An ordinary save should not recheck merged rows")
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
                WebpageURLProtocol.requestHandler = { request in
                    let url = try XCTUnwrap(request.url)
                    let path = url.path == "/" ? "" : url.path
                    paths.append(path)
                    let body: String
                    if request.httpMethod == "POST" {
                        XCTAssertEqual(request.value(forHTTPHeaderField: "X-CSRF-Token"), "matching-token")
                        body = #"{"saved":\#(scenario.action == "save")}"#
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
                        body = """
                        <meta name="csrf-token" content="\(found ? "matching-token" : "other-token")">
                        <body data-username="alice">
                        <li id="story_\(found ? row.id : "other")">\(byline)<form class="saver" action="\(postPath)"></form></li>
                        \(next)
                        </body>
                        """
                    }
                    return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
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
            WebpageURLProtocol.requestHandler = { request in
                let url = try XCTUnwrap(request.url)
                XCTAssertEqual(request.httpMethod, "GET")
                let body: String
                if url.path == "/saved" || url.path == "/saved/page/2" {
                    let id = url.path == "/saved" ? "other" : "lead"
                    body = self.savedPage([id], more: true).replacingOccurrences(
                        of: "<h2", with: "<span class='merge'>2</span><h2")
                } else {
                    lookups.append(url.path)
                    let content = url.path == "\(profile)/page/3"
                        ? #"<li id="story_sub"><span class="merge">merged</span><form class="saver" action="/stories/sub/unsave"></form></li>"#
                        : #"<a rel="next" href="/unused">Next</a>"#
                    body = #"<meta name="csrf-token" content="token"><body data-username="alice">\#(content)</body>"#
                }
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
            }
            try await saved.load()
            var sub = NewestStory.placeholder
            sub.short_id = "sub"
            sub.listPage = .newest(3)
            sub.submitter_user = "test"
            sub.isMerged = true
            sub.user_saved = false
            sub.swipeStateRequestStartedAt = Date()
            XCTAssertEqual(session.isSaved(sub), false)

            // Another client saves the topic before its headline appears on page two.
            try await saved.more(saved.items.last)
            XCTAssertTrue(saved.hasMorePages)
            XCTAssertEqual(saved.items.map(\.id), ["other", "lead"])
            XCTAssertNil(session.isSaved(sub))
            await session.refreshMergedBookmarks(for: sub)
            XCTAssertEqual(session.isSaved(sub), true)
            XCTAssertEqual(lookups, [profile, "\(profile)/page/2", "\(profile)/page/3"])
        }
    }

    @MainActor
    func testSavedRefreshRechecksMergedSubmissionsWithoutVisitingNewest() async throws {
        try await withBookmarkSession { session, loader in
            let saved = try XCTUnwrap(session.savedStories(forProfile: "alice"))
            var sub = NewestStory.placeholder
            sub.short_id = "sub"
            sub.listPage = .newest(1)
            sub.submitter_user = "test"
            sub.user_saved = false
            sub.swipeStateRequestStartedAt = Date()
            sub.isMerged = true
            var onServer = false
            var lookups = 0
            WebpageURLProtocol.requestHandler = { request in
                let url = try XCTUnwrap(request.url)
                let body: String
                switch url.path {
                case "", "/":
                    body = #"<meta name="csrf-token" content="token"><body data-username="alice"></body>"#
                case "/stories/sub/save":
                    XCTAssertEqual(request.httpMethod, "POST")
                    onServer = true
                    body = #"{"saved":true}"#
                case "/saved":
                    let headline = """
                    <li class="story saved" data-shortid="lead">
                    <h2 class="link"><a class="u-url" href="/s/lead">Headline</a></h2>
                    <span class="merge">2</span></li>
                    """
                    body = "<body data-username='alice'><ol class='stories'>\(onServer ? headline : "")</ol></body>"
                case "/~test/stories":
                    lookups += 1
                    body = """
                    <meta name="csrf-token" content="token"><body data-username="alice">
                    <li id="story_sub"><span class="merge">merged</span>
                    <form class="saver" action="/stories/sub/\(onServer ? "unsave" : "save")"></form></li></body>
                    """
                default:
                    XCTFail("Bookmark lookups must preserve the Newest divider and discussion read markers: \(url)")
                    throw URLError(.badURL)
                }
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
            }

            try await session.saveFromList(sub, desiredState: true)
            XCTAssertEqual(session.isSaved(sub), true)
            // Saved lists only the headline, including after a save on another device.
            for expected in [true, false, true] {
                onServer = expected
                try await saved.load()
                XCTAssertEqual(saved.items.map(\.id), expected ? ["lead"] : [])
                XCTAssertNil(session.isSaved(sub), "Do not offer the old action while confirming an alias")
                await session.refreshMergedBookmarks(for: sub)
                XCTAssertEqual(session.isSaved(sub), expected)
                await session.refreshMergedBookmarks(for: sub)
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
            WebpageURLProtocol.requestHandler = { request in
                let url = try XCTUnwrap(request.url)
                paths.append(url.path)
                XCTAssertEqual(request.httpMethod, "GET")
                let body = """
                <meta name="csrf-token" content="token"><body data-username="alice">
                <li id="story_\(row.id)"><form class="saver" action="/stories/other/save"></form></li>
                </body>
                """
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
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
            WebpageURLProtocol.requestHandler = { request in
                let url = try XCTUnwrap(request.url)
                paths.append(url.path)
                let body: String
                switch url.path {
                case "", "/":
                    body = """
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
                    body = """
                    <meta name="csrf-token" content="token"><body data-username="alice">
                    <li id="story_sub"><span class="merge">merged</span>
                    <form class="saver" action="/stories/sub/\(saved ? "unsave" : "save")"></form></li></body>
                    """
                case "/stories/sub/unsave":
                    XCTAssertEqual(request.httpMethod, "POST")
                    saved = false
                    body = #"{"saved":false}"#
                case "/stories/lead/save":
                    XCTAssertEqual(request.httpMethod, "POST")
                    saved = true
                    body = #"{"saved":true}"#
                default:
                    XCTFail("Unexpected request \(url)")
                    throw URLError(.badURL)
                }
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(body.utf8))
            }
            try await feed.load()
            let headline = try XCTUnwrap(feed.items.first)
            let other = try XCTUnwrap(feed.items.last)
            await session.refreshMergedBookmarks(for: headline)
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
            XCTAssertEqual(detail.mergedSubmissionIDs, ["sub"])
            XCTAssertEqual(session.isSaved(detail), true)
            var submission = NewestStory.placeholder
            submission.short_id = "sub"
            submission.submitter_user = "test"
            submission.listPage = .submitted("test", 2)
            try await session.saveFromList(submission, desiredState: nil)
            XCTAssertEqual(session.isSaved(submission), false)
            XCTAssertEqual(session.isSaved(detail), false, "Update an open discussion before the feed reappears")
            XCTAssertNil(session.isSaved(headline), "Do not offer the stale Unsave while checking the topic")
            await session.refreshMergedBookmarks(for: headline)
            await session.refreshMergedBookmarks(for: other)
            XCTAssertEqual(session.isSaved(headline), false)
            XCTAssertEqual(session.isSaved(other), true, "Other merged topics keep their own state")
            XCTAssertEqual(paths.count, 4, "Recheck the shared page once for all of its merged rows")
            XCTAssertEqual(paths.first, paths.last)

            try await session.saveFromList(headline, desiredState: true)
            XCTAssertEqual(session.isSaved(detail), true, "A newer headline action supersedes an alias")
            detail.user_saved = false
            detail.swipeStateRequestStartedAt = Date()
            XCTAssertEqual(session.isSaved(detail), false, "A newer discussion response supersedes both actions")
            failProfileRefresh = true
            await session.refreshMergedBookmarks(for: submission)
            XCTAssertEqual(session.isSaved(headline), true, "A failed refresh cannot undo a confirmed save")
            XCTAssertNil(session.isSaved(submission), "Leave the stale alias neutral when offline")
            failProfileRefresh = false
            await session.refreshMergedBookmarks(for: submission)
            XCTAssertEqual(session.isSaved(submission), true)
            XCTAssertEqual(paths.suffix(2), ["/~test/stories/page/2", "/~test/stories/page/2"])
        }
    }

    @MainActor
    func testMissingBookmarksNeverOpenDiscussionsOrReviveStaleFeedState() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [WebpageURLProtocol.self]
        let network = URLSession(configuration: config)
        defer { WebpageURLProtocol.requestHandler = nil; network.invalidateAndCancel() }
        let loader = LobstersPageLoader(session: network, storedCredentialPolicy: .never,
            throttle: LobstersRequestThrottle(minimumInterval: 0))
        let coordinator = LobstersSessionCoordinator()
        let dataStore = WKWebsiteDataStore.nonPersistent()
        let session = LobstersSession(pageLoader: loader,
            webClient: LobstersWebViewClient(dataStore: dataStore),
            storyWebClient: LobstersWebViewClient(dataStore: dataStore),
            avatarLoader: LobstersAvatarLoader(pageLoader: loader), coordinator: coordinator)
        let source = LobstersSession(coordinator: coordinator)
        session.setEntitlementAvailable(true)
        let cookie = try XCTUnwrap(HTTPCookie(properties: [
            .name: LobstersCredentialStore.cookieName, .value: "local-test",
            .domain: APIConfiguration.shared.baseURL.host!, .path: "/"
        ]))
        var html = savedPage(["feedonly", "ytdoms"])
        WebpageURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertFalse(url.path.hasPrefix("/s/"), "A background visit would mark comments read")
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(html.utf8))
        }

        await coordinator.didAuthenticate(username: "alice", cookie: cookie, source: source)
        let saved = try XCTUnwrap(session.savedStories(forProfile: "alice"))
        let hottest = HottestFetcher(pageLoader: loader)
        try await hottest.load()
        let feedOnly = try XCTUnwrap(hottest.items.first { $0.id == "feedonly" })
        let row = try XCTUnwrap(hottest.items.first { $0.id == "ytdoms" })
        XCTAssertEqual(session.isSaved(feedOnly), true)
        coordinator.didSave(shortID: row.id, change: .init(enabled: true, confirmedAt: Date()), username: "alice")
        html = savedPage(["other", "other"])
        try await saved.load()
        XCTAssertEqual(saved.skippedStoryCount, 1)
        XCTAssertEqual(session.isSaved(row), true, "An incomplete list cannot invalidate a bookmark")
        XCTAssertEqual(session.isSaved(feedOnly), true)

        html = savedPage(["other"], more: true)
        try await saved.reload()
        XCTAssertEqual(session.isSaved(feedOnly), true, "Page one cannot invalidate a feed-only bookmark")
        html = savedPage([])
        try await saved.reload()
        XCTAssertTrue(saved.items.isEmpty)
        XCTAssertNil(session.isSaved(feedOnly), "Saved must also invalidate bookmarks first seen in Hottest")
        XCTAssertNil(session.isSaved(row), "An old feed row cannot resolve a missing bookmark")

        // Removing a tag filter can make the saved story visible in Hottest again.
        html = savedPage([row.id])
        try await hottest.reload()
        let feedRow = try XCTUnwrap(hottest.items.first)
        XCTAssertEqual(session.isSaved(feedRow), true)

        // An external unsave leaves Saved empty a second time, but the feed is now stale.
        html = savedPage([])
        try await saved.reload()
        XCTAssertNil(session.isSaved(feedRow), "A second refresh must invalidate the intervening Hottest row")
        XCTAssertNil(session.isSaved(feedOnly))
        html = savedPage([row.id]).replacingOccurrences(of: "story saved", with: "story")
        try await hottest.reload()
        let unsaved = try XCTUnwrap(hottest.items.first)
        XCTAssertEqual(session.isSaved(unsaved), false)
        html = savedPage([])
        try await saved.reload()
        XCTAssertEqual(session.isSaved(unsaved), false, "A missing story must not erase a confirmed removal")

        html = savedPage([row.id])
        try await saved.reload()
        XCTAssertEqual(session.isSaved(row), true, "A bookmark reappearing in Saved is confirmed again")
        XCTAssertEqual(session.isSaved(unsaved), true)
        html = savedPage([])
        try await saved.reload()
        XCTAssertNil(session.isSaved(unsaved), "A removal predating a later save is stale too")
    }

    @MainActor
    func testLateSavedRefreshCannotUndoUnsaveOrSignOut() async throws {
        for signOut in [false, true] {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [PendingWebpageURLProtocol.self]
            let network = URLSession(configuration: config)
            defer { PendingWebpageURLProtocol.onLoad = nil; network.invalidateAndCancel() }
            let loader = LobstersPageLoader(session: network, storedCredentialPolicy: .never,
                throttle: LobstersRequestThrottle(minimumInterval: 0))
            let coordinator = LobstersSessionCoordinator()
            let dataStore = WKWebsiteDataStore.nonPersistent()
            let session = LobstersSession(pageLoader: loader,
                webClient: LobstersWebViewClient(dataStore: dataStore),
                storyWebClient: LobstersWebViewClient(dataStore: dataStore),
                avatarLoader: LobstersAvatarLoader(pageLoader: loader), coordinator: coordinator)
            let source = LobstersSession(coordinator: coordinator)
            session.setEntitlementAvailable(true)
            let cookie = try XCTUnwrap(HTTPCookie(properties: [
                .name: LobstersCredentialStore.cookieName, .value: "local-test",
                .domain: APIConfiguration.shared.baseURL.host!, .path: "/"
            ]))
            PendingWebpageURLProtocol.onLoad = { $0.respond(with: "<body></body>") }
            await coordinator.didAuthenticate(username: "alice", cookie: cookie, source: source)
            let saved = try XCTUnwrap(session.savedStories(forProfile: "alice"))
            var row = NewestStory.placeholder
            row.short_id = "one"
            coordinator.didSave(shortID: row.id, change: .init(enabled: true, confirmedAt: Date()), username: "alice")
            let requested = expectation(description: "Saved refresh requested")
            var pending: PendingWebpageURLProtocol?
            PendingWebpageURLProtocol.onLoad = { request in
                if request.request.url?.path == "/saved" {
                    pending = request
                    requested.fulfill()
                } else {
                    request.respond(with: "<body></body>")
                }
            }
            let load = Task { try await saved.load() }
            await fulfillment(of: [requested], timeout: 5)
            if signOut { await coordinator.didSignOut(source: source) }
            else { coordinator.didSave(shortID: row.id, change: .init(enabled: false, confirmedAt: Date()), username: "alice") }
            try XCTUnwrap(pending).respond(with: savedPage(["one"]))
            try await load.value
            XCTAssertEqual(session.isSaved(row), signOut ? nil : false)
            XCTAssertTrue(saved.items.isEmpty)
        }
    }

    @MainActor
    func testSavedStoriesPreserveConfirmedInteractionsDuringOlderRequests() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [PendingWebpageURLProtocol.self]
        let network = URLSession(configuration: config)
        defer { PendingWebpageURLProtocol.onLoad = nil; network.invalidateAndCancel() }
        let loader = LobstersPageLoader(session: network, storedCredentialPolicy: .never,
            throttle: LobstersRequestThrottle(minimumInterval: 0))
        let saved = SavedStoriesFetcher(username: "alice", pageLoader: loader)
        func scoredPage(_ ids: [String], score: Int = 1, more: Bool = false) -> String {
            savedPage(ids, more: more).replacingOccurrences(of: "<h2",
                with: "<div class='voters'><a class='upvoter'>\(score)</a></div><h2")
        }
        for (interaction, paginating) in [(LobstersSession.StoryInteraction.vote, false), (.vote, true),
                                          (.hide, false), (.hide, true)] {
            PendingWebpageURLProtocol.onLoad = { $0.respond(with: scoredPage(["one"], more: paginating)) }
            try await saved.load()
            let requested = expectation(description: "Older Saved page started")
            var pending: PendingWebpageURLProtocol?
            PendingWebpageURLProtocol.onLoad = { request in pending = request; requested.fulfill() }
            let refresh = Task {
                if paginating { try await saved.more(saved.items.last) }
                else { try await saved.reload() }
            }
            await fulfillment(of: [requested], timeout: 5)
            var confirmed = try XCTUnwrap(saved.items.first)
            confirmed.score = 2
            confirmed.score_is_hidden = true
            saved.confirmInteraction(interaction, shortID: "one", enabled: true,
                                     refreshedStory: interaction == .vote ? confirmed : nil)
            let cursor = saved.page
            try XCTUnwrap(pending).respond(with: scoredPage(paginating ? ["one", "two"] : ["one"]))
            try await refresh.value
            let row = try XCTUnwrap(saved.items.first)
            XCTAssertEqual(row.score, interaction == .vote ? 2 : 1)
            XCTAssertEqual(row.score_is_hidden, interaction == .vote)
            XCTAssertEqual(row.user_upvoted, interaction == .vote)
            XCTAssertEqual(row.user_hidden, interaction == .hide)
            if interaction == .vote {
                XCTAssertFalse(saved.hasLoadedContent, "A rank change requires a new cursor")
                XCTAssertEqual(saved.page, cursor, "The older page must not advance the cursor")
                XCTAssertEqual(saved.items.map(\.id), ["one"])
            } else {
                XCTAssertTrue(saved.hasLoadedContent)
                XCTAssertEqual(saved.page, paginating ? cursor + 1 : 2)
                XCTAssertEqual(saved.items.map(\.id), paginating ? ["one", "two"] : ["one"])
            }

            PendingWebpageURLProtocol.onLoad = { $0.respond(with: scoredPage(["one"], score: 3)) }
            try await saved.reload()
            XCTAssertEqual(saved.items.first?.score, 3, "A newer read supersedes the confirmation")
            XCTAssertEqual(saved.items.first?.user_upvoted, false)
            XCTAssertEqual(saved.items.first?.user_hidden, false)
        }
    }

    @MainActor
    func testSavedStoriesReloadRankedPagesAfterVote() async throws {
        for unvoting in [true, false] {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [WebpageURLProtocol.self]
            let network = URLSession(configuration: config)
            defer { WebpageURLProtocol.requestHandler = nil; network.invalidateAndCancel() }
            let loader = LobstersPageLoader(session: network, storedCredentialPolicy: .never,
                throttle: LobstersRequestThrottle(minimumInterval: 0))
            let saved = SavedStoriesFetcher(username: "alice", pageLoader: loader)
            let initialIDs = (1...25).map { "row\($0)" }
            let rankedIDs = unvoting ? Array(initialIDs.dropFirst()) + ["row26", "row1"] : ["row26"] + initialIDs
            var rankChanged = false
            var paths: [String] = []
            WebpageURLProtocol.requestHandler = { request in
                let url = try XCTUnwrap(request.url)
                paths.append(url.path)
                let pageTwo = url.path == "/saved/page/2"
                let ids = pageTwo ? [rankedIDs.last!] : rankChanged ? Array(rankedIDs.prefix(25)) : initialIDs
                let html = self.savedPage(ids, more: !pageTwo)
                return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(html.utf8))
            }
            try await saved.loadIfEmpty()
            rankChanged = true
            let revision = saved.revision
            // The promoted saved story can be outside the loaded prefix.
            saved.confirmInteraction(.vote, shortID: unvoting ? "row1" : "row26",
                                     enabled: !unvoting, refreshedStory: nil)
            XCTAssertEqual(saved.revision, revision + 1)
            XCTAssertFalse(saved.hasLoadedContent)
            XCTAssertEqual(saved.items.map(\.id), initialIDs, "Keep the displayed rows until the new page arrives")
            try await saved.more(saved.items.last)
            XCTAssertEqual(paths, ["/saved"], "Never use the old cursor after a rank change")
            // Returning to Saved or its revision observer rebuilds page one first.
            try await saved.loadIfEmpty()
            try await saved.more(saved.items.last)
            XCTAssertEqual(paths, ["/saved", "/saved", "/saved/page/2"])
            XCTAssertEqual(saved.items.map(\.id), rankedIDs)
            XCTAssertEqual(saved.items.count, 26)
            XCTAssertFalse(saved.hasMorePages)
        }
    }
}

extension WebpageFetcherTests {
    @MainActor
    func testSavedFooterLoadsConsecutivePages() async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [WebpageURLProtocol.self]
        let network = URLSession(configuration: configuration)
        defer { WebpageURLProtocol.requestHandler = nil; network.invalidateAndCancel() }
        let loader = LobstersPageLoader(session: network, storedCredentialPolicy: .never,
            throttle: LobstersRequestThrottle(minimumInterval: 0))
        let saved = SavedStoriesFetcher(username: "alice", pageLoader: loader)
        let lastPage = expectation(description: "Visible Saved footer reaches page four")
        var paths: [String] = []
        WebpageURLProtocol.requestHandler = { request in
            let url = try XCTUnwrap(request.url)
            XCTAssertTrue(["localhost", "127.0.0.1"].contains(url.host ?? ""))
            paths.append(url.path)
            let page = Int(url.lastPathComponent) ?? 1
            let html = self.savedPage(["page\(page)"], more: page < 4)
            if page == 4 { lastPage.fulfill() }
            return (HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!, Data(html.utf8))
        }
        try await saved.loadIfEmpty()
        let (window, previousKeyWindow) = try hostSavedStories(saved, session: LobstersSession())
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previousKeyWindow?.makeKey()
        }
        await fulfillment(of: [lastPage], timeout: 10)
        for _ in 0..<100 where saved.isLoadingMore {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(paths, ["/saved", "/saved/page/2", "/saved/page/3", "/saved/page/4"])
        XCTAssertEqual(saved.items.map(\.id), ["page1", "page2", "page3", "page4"])
        XCTAssertFalse(saved.hasMorePages)
        XCTAssertFalse(saved.isLoadingMore)
        XCTAssertFalse(saved.loadFailed)
    }

    @MainActor
    func testTerminalSavedFooterNeverOpensMissingDiscussions() async throws {
        XCTAssertTrue(["localhost", "127.0.0.1"].contains(APIConfiguration.shared.baseURL.host ?? ""))
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [PendingWebpageURLProtocol.self]
        let network = URLSession(configuration: configuration)
        defer { PendingWebpageURLProtocol.onLoad = nil; network.invalidateAndCancel() }
        let loader = LobstersPageLoader(session: network, storedCredentialPolicy: .never,
            throttle: LobstersRequestThrottle(minimumInterval: 0))
        let coordinator = LobstersSessionCoordinator()
        let dataStore = WKWebsiteDataStore.nonPersistent()
        let session = LobstersSession(pageLoader: loader,
            webClient: LobstersWebViewClient(dataStore: dataStore),
            storyWebClient: LobstersWebViewClient(dataStore: dataStore),
            avatarLoader: LobstersAvatarLoader(pageLoader: loader), coordinator: coordinator)
        let source = LobstersSession(coordinator: coordinator)
        session.setEntitlementAvailable(true)
        let cookie = try XCTUnwrap(HTTPCookie(properties: [
            .name: LobstersCredentialStore.cookieName, .value: "local-test",
            .domain: APIConfiguration.shared.baseURL.host!, .path: "/"
        ]))
        PendingWebpageURLProtocol.onLoad = { $0.respond(with: self.savedPage([])) }
        await coordinator.didAuthenticate(username: "alice", cookie: cookie, source: source)
        let saved = try XCTUnwrap(session.savedStories(forProfile: "alice"))
        var profileRow = NewestStory.placeholder
        profileRow.short_id = "ytdoms"
        profileRow.user_saved = nil
        profileRow.swipeStateRequestStartedAt = nil
        coordinator.didSave(shortID: profileRow.id,
            change: .init(enabled: true, confirmedAt: Date()), username: "alice")
        let requested = expectation(description: "Footer loads the last page of Saved")
        PendingWebpageURLProtocol.onLoad = { request in
            let path = request.request.url?.path
            XCTAssertFalse(path?.hasPrefix("/s/") == true, "Pagination must not mark discussions read")
            switch path {
            case "", "/": request.respond(with: self.savedPage(["ytdoms"]))
            case "/saved": request.respond(with: self.savedPage(["one"], more: true))
            case "/saved/page/2":
                requested.fulfill()
                request.respond(with: self.savedPage(["two"]))
            default: request.respond(with: self.savedPage([]))
            }
        }
        try await saved.load()
        XCTAssertEqual(session.isSaved(profileRow), true)

        // Hottest loads between pages, then another client removes the bookmark.
        let hottest = HottestFetcher(pageLoader: loader)
        try await hottest.load()
        let feedRow = try XCTUnwrap(hottest.items.first)
        XCTAssertEqual(session.isSaved(feedRow), true)

        let (window, previousKeyWindow) = try hostSavedStories(saved, session: session)
        defer {
            window.isHidden = true
            window.rootViewController = nil
            previousKeyWindow?.makeKey()
        }
        await fulfillment(of: [requested], timeout: 10)
        for _ in 0..<100 where saved.isLoadingMore {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertEqual(saved.items.map(\.id), ["one", "two"])
        XCTAssertFalse(saved.hasMorePages)
        XCTAssertFalse(saved.isLoadingMore)
        XCTAssertNil(session.isSaved(profileRow))
        XCTAssertNil(session.isSaved(feedRow), "Finishing Saved must invalidate the intervening Hottest row")
    }

    @MainActor
    private func hostSavedStories(_ saved: SavedStoriesFetcher, session: LobstersSession) throws -> (UIWindow, UIWindow?) {
        let scene = try XCTUnwrap(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first(where: \.isKeyWindow)
        let window = UIWindow(windowScene: scene)
        let content = NavigationStack {
            ScrollView { SavedStoriesView(saved: saved) }
        }
        .environment(SettingsV2())
        .environmentObject(session)
        .environmentObject(StoreKitModel.pro)
        .environmentObject(ObservableURL())
        .modelContainer(PersistenceControllerV2(inMemory: true).container)
        window.rootViewController = UIHostingController(rootView: content)
        window.makeKeyAndVisible()
        return (window, previousKeyWindow)
    }
}
