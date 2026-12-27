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
              started >= savedStories.signedInAt, started > (cached?.started ?? .distantPast)
        else { return cached }
        let missing = saved && started <= records.completeThrough && cached?.state != .saved
        return Entry(state: missing ? .unknown : State(saved), started: started,
                     merged: story.isMerged == true)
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
        record(story.short_id, saved: saved, started: started, merged: story.isMerged)
    }

    func record(_ id: String, saved: Bool, started: Date, merged: Bool? = nil) {
        let change = records.accept(id, saved: saved, started: started, merged: merged)
        if let change { publish([change], at: started) }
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
        confirm(story.short_id, saved: result.saved, merged: result.merged)
    }

    func confirm(_ id: String, saved: Bool, merged: Bool?) {
        let now = Date()
        // An absent form supplies a token but cannot rule out a merge.
        if let change = records.accept(id, saved: saved, started: now, merged: merged != false, write: true) {
            publish([change], at: now)
        }
        savedStories.confirm(shortID: id, saved: saved)
    }

    private func reconcile(_ page: [NewestStory], started: Date) {
        let complete = !savedStories.hasMorePages && savedStories.skippedStoryCount == 0
        var changes = Set<Change>()
        for story in page {
            if let change = records.accept(story.id, saved: true, started: started, merged: story.isMerged) {
                changes.insert(change)
            }
        }
        if complete {
            records.completeSavedList(Set(savedStories.items.map(\.id)), started: started)
        }
        if complete || page.contains(where: { $0.isMerged == true }) { changes.insert(.merged) }
        publish(changes, at: started)
    }

    private func publish(_ changes: Set<Change>, at date: Date) {
        if records.requireVerification(changes, at: date) { restartChecks() }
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
            let pagination = await batch.load(page, using: client, candidate: candidate) { [weak self] result, started in
                guard let self, self.checks === batch else { return }
                let conflicts = self.records.acceptPage(result, started: started, checkedAt: batch.completedDates)
                if batch.retryEarlierPages(checkedAt: conflicts) {
                    self.revision += 1
                }
            }
            guard let pagination else { return }
            lookup.advance(after: page, pagination: pagination)
        }
    }

    private struct Entry {
        var state: State
        let started: Date
        let merged: Bool
        var needsFollowUp = false
    }

    /// Each event applies only to observations older than its request. Keeping
    /// the latest event of each kind also covers rows first displayed later.
    private enum Change: Hashable {
        case merged, membershipChanged, firstMerged(State)

        func affects(_ entry: Entry) -> Bool {
            switch self {
            case .merged: entry.merged
            case .membershipChanged: true
            case .firstMerged(let state): entry.state != state
            }
        }
    }

    /// Pure account state. A merge marker never proves that two IDs share a topic.
    private struct Records {
        var entries: [String: Entry] = [:]
        var completeThrough = Date.distantPast
        private var changes: [Change: Date] = [:]

        mutating func requireVerification(_ events: Set<Change>, at date: Date) -> Bool {
            var changed = false
            for event in events where date > (changes[event] ?? .distantPast) {
                changes[event] = date
                changed = true
            }
            return changed
        }

        func reason(for entry: Entry) -> Change? {
            if entry.needsFollowUp { return .merged }
            for change in [Change.membershipChanged, .merged, .firstMerged(.saved), .firstMerged(.unsaved)]
                where change.affects(entry) && entry.started < (changes[change] ?? .distantPast) {
                return change
            }
            return nil
        }

        func shouldCheck(_ entry: Entry, for change: Change) -> Bool {
            guard !entry.merged, case .firstMerged = change, let date = changes[change] else { return true }
            // Prefer an already known merged submission over speculative author lookups.
            return !entries.values.contains { $0.merged && $0.started < date && change.affects($0) }
        }

        mutating func accept(_ id: String, saved: Bool, started: Date, merged: Bool?, write: Bool = false) -> Change? {
            let previous = entries[id]
            guard started >= completeThrough, started > (previous?.started ?? .distantPast) else { return nil }
            let entry = Entry(state: State(saved), started: started, merged: merged ?? previous?.merged ?? false)
            entries[id] = entry
            if previous?.merged == true {
                return write || !entry.merged || previous?.state != entry.state ? .merged : nil
            }
            guard entry.merged else { return nil }
            if write || previous != nil { return .membershipChanged }
            return .firstMerged(entry.state)
        }

        mutating func completeSavedList(_ listed: Set<String>, started: Date) {
            // A filter can hide a saved story. Absence only invalidates positive
            // observations through the last request. A local write restarts pagination.
            for (id, entry) in entries where entry.state == .saved && entry.started <= started {
                if !listed.contains(id) { entries[id]?.state = .unknown }
            }
            completeThrough = started
        }

        mutating func acceptPage(_ page: StoryListHTMLParser.Bookmarks, started: Date,
                                 checkedAt: Set<Date>) -> Set<Date> {
            var changedStates = Set<State>()
            var split = false
            for (id, saved) in page.saved {
                let merged = page.merged.contains(id)
                guard accept(id, saved: saved, started: started, merged: merged) != nil else { continue }
                if merged { changedStates.insert(State(saved)) } else { split = true }
            }
            guard !checkedAt.isEmpty, split || !changedStates.isEmpty else { return [] }
            // Consider only answers from earlier pages of this batch. A newer
            // feed response or a confirmed action keeps its own request time.
            var conflicts = Set<Date>()
            for (id, entry) in entries where entry.merged && checkedAt.contains(entry.started) {
                guard split || changedStates.contains(where: { $0 != entry.state }) else { continue }
                entries[id]?.needsFollowUp = true
                conflicts.insert(entry.started)
            }
            return conflicts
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
    private var tasks: [StoryListPage: Task<Pagination?, Never>] = [:]
    private var completed: [StoryListPage: Date] = [:]
    private var last: Task<Pagination?, Never>?
    private var speculativeAuthors = Set<String>()
    private var foundCandidate = false
    private var followedUp = false
    var completedDates: Set<Date> { followedUp ? [] : Set(completed.values) }
    var hasPending: Bool { tasks.count > completed.count }

    func cancel() {
        for task in tasks.values { task.cancel() }
    }

    func retryEarlierPages(checkedAt dates: Set<Date>) -> Bool {
        guard !dates.isEmpty else { return false }
        followedUp = true
        for (page, date) in completed where dates.contains(date) {
            tasks[page] = nil
            completed[page] = nil
        }
        return true
    }

    func load(_ page: StoryListPage, using client: BookmarkClient, candidate: String?,
              receive: @escaping @MainActor (StoryListHTMLParser.Bookmarks, Date) -> Void) async -> Pagination? {
        if let task = tasks[page] { return await task.value }
        guard tasks.count < Self.pageLimit else { return nil }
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
                if let candidate, result.merged.contains(candidate) { self?.foundCandidate = true }
                receive(result, started)
                self?.completed[page] = started
                return result.pagination
            } catch {
                self?.tasks[page] = nil
                return nil
            }
        }
        tasks[page] = task
        last = task
        return await task.value
    }
}
