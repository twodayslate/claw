import Foundation
import Observation

/// One signed-in account owns the private Saved list and all bookmark decisions.
/// A Lobsters bookmark belongs to a topic, but lists expose only submission IDs.
/// A merge or split can change that relationship while a view is still on screen.
@MainActor @Observable
final class BookmarkStore {
    enum State {
        case saved, unsaved, unknown

        init(_ saved: Bool) { self = saved ? .saved : .unsaved }

        var value: Bool? {
            switch self {
            case .saved: true
            case .unsaved: false
            case .unknown: nil
            }
        }
    }

    let savedStories: SavedStoriesFetcher
    var username: String { savedStories.username }
    private var records = Records()
    private(set) var revision = 0
    @ObservationIgnored private var checks = BookmarkChecks()
    @ObservationIgnored private var writes = 0
    @ObservationIgnored private var deferredChecks = false

    init(username: String, pageLoader: LobstersPageLoader) {
        savedStories = SavedStoriesFetcher(username: username, pageLoader: pageLoader)
        savedStories.didLoadPage = { [weak self] _, page, started in
            self?.reconcile(page, started: started)
        }
    }

    func invalidate() {
        savedStories.invalidateContent()
        records = Records()
        restartChecks()
    }

    private func latest(_ story: some GenericStory) -> Entry? {
        let cached = records.entries[story.short_id]
        let row = story.swipeState
        guard let saved = row.saved, let started = row.requestStartedAt,
              started >= savedStories.signedInAt else { return cached }
        return records.newerEntry(story.short_id, saved: saved, started: started, membership: story.membership) ?? cached
    }

    func state(for story: some GenericStory) -> State {
        guard let entry = latest(story), records.reason(for: entry) == nil else { return .unknown }
        return entry.state
    }

    func needsRefresh(_ story: some GenericStory) -> Bool {
        guard let entry = latest(story), let reason = records.reason(for: entry) else { return false }
        return records.shouldCheck(entry, for: reason)
    }

    func observe(_ story: some GenericStory) {
        let row = story.swipeState
        guard let saved = row.saved, let started = row.requestStartedAt,
              started >= savedStories.signedInAt else { return }
        record(story.short_id, saved: saved, started: started, membership: story.membership)
    }

    func record(_ id: String, saved: Bool, started: Date, membership: TopicMembership? = nil) {
        if records.accept(id, saved: saved, started: started, membership: membership) { restartChecks() }
    }

    /// A user action gets the next available request slot, even when another
    /// window has queued background reads on the same account.
    func save(_ story: NewestStory, desiredState: Bool?, using client: BookmarkClient) async throws {
        writes += 1
        if checks.hasPending { restartChecks() }
        defer {
            writes -= 1
            if writes == 0, deferredChecks {
                deferredChecks = false
                revision += 1
            }
        }
        let result = try await client.save(story, desiredState: desiredState)
        try client.checkSession()
        confirm(story.short_id, saved: result.saved, membership: result.membership)
    }

    func confirm(_ id: String, saved: Bool, membership: TopicMembership?) {
        let now = Date()
        // An absent form supplies a token but cannot rule out a merge.
        if records.accept(id, saved: saved, started: now, membership: membership ?? .merged(count: nil),
                          source: .confirmation) {
            restartChecks()
        }
        savedStories.confirm(shortID: id, saved: saved)
    }

    private func reconcile(_ page: [NewestStory], started: Date) {
        let complete = !savedStories.hasMorePages && savedStories.skippedStoryCount == 0
        var changed = false
        for story in page {
            if records.accept(story.id, saved: true, started: started, membership: story.membership) {
                changed = true
            }
        }
        if complete {
            records.completeSavedList(Set(savedStories.items.map(\.id)), started: started)
        }
        if complete || page.contains(where: { $0.isMerged == true }) {
            changed = records.invalidate(.merged, before: started) || changed
        }
        if changed { restartChecks() }
    }

    private func restartChecks() {
        checks.cancel()
        checks = BookmarkChecks()
        if writes > 0 { deferredChecks = true } else { revision += 1 }
    }

    func refresh(_ story: some GenericStory, using client: BookmarkClient) async {
        guard writes == 0 else {
            deferredChecks = true
            return
        }
        let batch = checks
        var lookup = BookmarkLookup(story)
        while !Task.isCancelled, batch === checks, let entry = latest(story),
              let reason = records.reason(for: entry), records.shouldCheck(entry, for: reason),
              let page = lookup.next() {
            let candidate = entry.merged ? nil : story.short_id
            let pagination = await batch.load(page, using: client, candidate: candidate,
                                              after: reason.date) { [weak self] result, started in
                guard let self, self.checks === batch else { return }
                var changed = false
                for (id, item) in result.byID {
                    if self.records.accept(id, saved: item.saved, started: started, membership: item.membership,
                                           source: .check(trigger: reason.date)) {
                        changed = true
                    }
                }
                // Keep the batch and its limits. Only pages older than the
                // conflicting evidence need a second request.
                if changed { self.revision += 1 }
            }
            guard let pagination else { return }
            lookup.advance(after: page, pagination: pagination)
        }
    }

    private enum Source: Equatable {
        case observation, confirmation, check(trigger: Date)
    }

    private struct Entry {
        var state: State
        let started: Date
        let membership: TopicMembership
        let membershipSince: Date
        var merged: Bool { membership.isMerged }
    }

    /// A merge marker is evidence that an older answer may be stale, never
    /// proof that two submissions share a bookmark.
    private enum Scope: Hashable {
        case all, merged, discovery(State), conflict(State)

        func affects(_ entry: Entry) -> Bool {
            switch self {
            case .all: true
            case .merged: entry.merged
            case .discovery(let state): !entry.merged && entry.state != state
            case .conflict(let state): entry.merged && entry.state != state
            }
        }
    }

    private struct Verification {
        let scope: Scope
        let date: Date
    }

    /// Per-submission answers and the evidence that can invalidate them.
    /// Presentation order and the page cache have no bearing on freshness.
    private struct Records {
        private(set) var entries: [String: Entry] = [:]
        private var completedList: (ids: Set<String>, started: Date)?
        private var cutoffs: [Scope: Date] = [:]

        func newerEntry(_ id: String, saved: Bool, started: Date, membership: TopicMembership?) -> Entry? {
            let previous = entries[id]
            guard started > (previous?.started ?? .distantPast) else { return nil }
            var current = membership ?? previous?.membership ?? .standalone
            // A secondary row can omit the count. Preserve the last count until
            // a split or another numbered marker supplies new evidence.
            if current == .merged(count: nil), let previous, previous.merged {
                current = previous.membership
            }
            let since = previous.flatMap { $0.membership == current ? $0.membershipSince : nil } ?? started
            var state = State(saved)
            if saved, let list = completedList, started <= list.started, !list.ids.contains(id) {
                state = .unknown
            }
            return Entry(state: state, started: started, membership: current, membershipSince: since)
        }

        mutating func completeSavedList(_ ids: Set<String>, started: Date) {
            // Absence can be a filter. It invalidates older positive facts only.
            // A listed ID keeps the timestamp of the page that actually showed it.
            completedList = (ids, started)
            for (id, entry) in entries where entry.state == .saved && entry.started <= started {
                if !ids.contains(id) { entries[id]?.state = .unknown }
            }
        }

        mutating func invalidate(_ scope: Scope, before date: Date) -> Bool {
            guard date > (cutoffs[scope] ?? .distantPast) else { return false }
            cutoffs[scope] = date
            return true
        }

        func reason(for entry: Entry) -> Verification? {
            var result: Verification?
            for (scope, date) in cutoffs where date > entry.started && scope.affects(entry) {
                if date > (result?.date ?? .distantPast) {
                    result = Verification(scope: scope, date: date)
                }
            }
            return result
        }

        func shouldCheck(_ entry: Entry, for reason: Verification) -> Bool {
            guard case .discovery(let state) = reason.scope,
                  entry.started >= (cutoffs[.all] ?? .distantPast) else { return true }
            // Prefer a known merged submission over speculative author lookups.
            return !entries.values.contains { $0.merged && $0.started < reason.date && $0.state != state }
        }

        /// A fact supersedes only an older fact for the same submission. Other
        /// IDs can require verification, but never inherit its saved flag.
        mutating func accept(_ id: String, saved: Bool, started: Date, membership: TopicMembership?,
                             source: Source = .observation) -> Bool {
            guard let entry = newerEntry(id, saved: saved, started: started, membership: membership) else { return false }
            let previous = entries.updateValue(entry, forKey: id)
            let wasMerged = previous?.merged == true
            guard wasMerged || entry.merged else { return false }
            let membershipChanged = previous?.membership != entry.membership
            // A newer answer may repeat this submission's old value but still
            // contradict the intervening answer that prompted this check.
            if let previous, source != .confirmation, !membershipChanged, previous.state == entry.state {
                guard case .conflict = reason(for: previous)?.scope else { return false }
            }

            guard entry.merged else {
                // A split can affect the other submissions even when this
                // submission retained its bookmark.
                return invalidate(.merged, before: started)
            }
            // A new count moves the boundary even when the saved flag agrees.
            // Ordinary checks spare standalone rows checked since their trigger.
            let scope: Scope
            var since = entry.membershipSince
            if wasMerged && membershipChanged {
                scope = .merged
            } else if case .check(let trigger) = source {
                scope = .conflict(entry.state)
                since = min(since, trigger)
            } else if wasMerged {
                scope = .merged
            } else if previous != nil || source == .confirmation {
                return invalidate(.all, before: started)
            } else {
                scope = .conflict(entry.state)
            }
            let changed = invalidate(scope, before: started)
            return invalidate(.discovery(entry.state), before: since) || changed
        }
    }
}

/// One batch per foreground change. Share page reads across windows, keep
/// completed pagination only, and bound the work caused by a missing form.
@MainActor
private final class BookmarkChecks {
    typealias Pagination = StoryListHTMLParser.BookmarkPagination
    private static let pageLimit = 6
    private static let authorLimit = 2
    private struct Read {
        let task: Task<Pagination?, Never>
        let followUp: Bool
        var completedRequestStart: Date?
    }
    private var pages: [StoryListPage: Read] = [:]
    private var last: Task<Pagination?, Never>?
    private var speculativeAuthors = Set<String>()
    private var foundCandidate = false
    var hasPending: Bool { pages.values.contains { $0.completedRequestStart == nil } }

    func cancel() {
        for page in pages.values { page.task.cancel() }
    }

    func load(_ page: StoryListPage, using client: BookmarkClient, candidate: String?, after cutoff: Date,
              receive: @escaping @MainActor (StoryListHTMLParser.Bookmarks, Date) -> Void) async -> Pagination? {
        let previous = pages[page]
        if let previous {
            guard let started = previous.completedRequestStart, started < cutoff else {
                return await previous.task.value
            }
            guard !previous.followUp else { return nil }
        } else if pages.count >= Self.pageLimit {
            return nil
        }
        // Row tasks resume in arbitrary order. Allow a second author if the
        // first row was unrelated, then leave further guesses to a direct tap.
        if candidate != nil, case .submitted(let author, _) = page, !speculativeAuthors.contains(author) {
            guard !foundCandidate, speculativeAuthors.count < Self.authorLimit else { return nil }
            speculativeAuthors.insert(author)
        }
        // Serial reads keep responses ordered and leave only one background
        // request competing with user actions on the shared throttle.
        let task = Task(priority: .background) { [weak self, last] () -> Pagination? in
            _ = await last?.value
            guard !Task.isCancelled else { return nil }
            let started = Date()
            do {
                let result = try await client.load(page)
                try Task.checkCancellation()
                if let candidate, result.byID[candidate]?.membership.isMerged == true { self?.foundCandidate = true }
                receive(result, started)
                self?.pages[page]?.completedRequestStart = started
                return result.pagination
            } catch {
                self?.pages[page] = previous
                return nil
            }
        }
        pages[page] = Read(task: task, followUp: previous != nil)
        last = task
        return await task.value
    }
}
