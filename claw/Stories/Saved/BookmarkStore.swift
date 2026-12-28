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
        guard let entry = latest(story), records.cutoff(for: entry) == nil else { return .unknown }
        return entry.state
    }

    func needsRefresh(_ story: some GenericStory) -> Bool {
        guard let entry = latest(story), let cutoff = records.cutoff(for: entry) else { return false }
        return records.shouldCheck(entry, before: cutoff)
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
        confirm(story.short_id, saved: result.saved, snapshots: result.snapshots)
    }

    func confirm(_ id: String, saved: Bool, membership: TopicMembership? = nil,
                 snapshots: [BookmarkClient.Snapshot] = []) {
        var changed = false
        for snapshot in snapshots {
            if records.accept(snapshot) { changed = true }
        }
        // The POST confirms only the flag. The form dates the membership
        // evidence, and an absent form cannot rule out a merge.
        let form = snapshots.last
        let marker = form?.byID[id]?.membership ?? membership ?? .merged(count: nil)
        changed = records.accept(id, saved: saved, started: Date(), membership: marker,
                                 membershipObservedAt: form?.started) || changed
        if changed { restartChecks() }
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
            changed = records.invalidateMerged(before: started) || changed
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
              let cutoff = records.cutoff(for: entry), records.shouldCheck(entry, before: cutoff),
              let page = lookup.next() {
            let candidate = entry.merged ? nil : story.short_id
            let pagination = await batch.load(page, using: client, candidate: candidate,
                                              after: cutoff) { [weak self] snapshot in
                guard let self, self.checks === batch else { return }
                // Keep the batch and its limits. Only pages older than the
                // conflicting evidence need a second request.
                if self.records.accept(snapshot) { self.revision += 1 }
            }
            guard let pagination else { return }
            lookup.advance(after: page, pagination: pagination)
        }
    }

    private struct Entry {
        var state: State
        let started: Date
        let membership: TopicMembership
        let membershipSince: Date
        var merged: Bool { membership.isMerged }
    }

    /// Keep the latest evidence for each value. A row is stale only if the
    /// conflicting evidence is newer, so rows from one request can disagree.
    private struct Answers {
        private var saved = Date.distantPast
        private var unsaved = Date.distantPast

        func opposing(_ state: State) -> Date {
            switch state {
            case .saved: unsaved
            case .unsaved: saved
            case .unknown: max(saved, unsaved)
            }
        }

        mutating func record(_ state: State, at date: Date) -> Bool {
            switch state {
            case .saved where date > saved: saved = date
            case .unsaved where date > unsaved: unsaved = date
            default: return false
            }
            return true
        }
    }

    /// Per-submission answers and the evidence that can invalidate them.
    /// Presentation order and the page cache have no bearing on freshness.
    private struct Records {
        private(set) var entries: [String: Entry] = [:]
        private var completedList: (ids: Set<String>, started: Date)?
        private var merged = Answers()      // When was this bookmark value last seen?
        private var discovery = Answers()   // Which standalone rows could have joined since?
        private var recheckMergedBefore = Date.distantPast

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

        mutating func invalidateMerged(before date: Date) -> Bool {
            guard date > recheckMergedBefore else { return false }
            recheckMergedBefore = date
            return true
        }

        func cutoff(for entry: Entry) -> Date? {
            let date = entry.merged ? max(recheckMergedBefore, merged.opposing(entry.state))
                                    : discovery.opposing(entry.state)
            return date > entry.started ? date : nil
        }

        func shouldCheck(_ entry: Entry, before cutoff: Date) -> Bool {
            // Prefer a known merged submission over speculative author lookups.
            entry.merged || !entries.values.contains {
                $0.merged && $0.started < cutoff && $0.state == entry.state
            }
        }

        mutating func accept(_ snapshot: BookmarkClient.Snapshot) -> Bool {
            var changed = false
            for (id, item) in snapshot.byID {
                if accept(id, saved: item.saved, started: snapshot.started, membership: item.membership) {
                    changed = true
                }
            }
            return changed
        }

        /// A fact supersedes only an older fact for the same submission. Other
        /// IDs can require verification, but never inherit its saved flag.
        mutating func accept(_ id: String, saved: Bool, started: Date, membership: TopicMembership?,
                             membershipObservedAt: Date? = nil) -> Bool {
            let observed = membershipObservedAt ?? started
            // A foreground refresh can finish while a POST is in flight.
            let newer = entries[id].flatMap { $0.started > observed ? $0 : nil }
            let marker = newer?.membership ?? membership
            guard let entry = newerEntry(id, saved: saved, started: started, membership: marker) else { return false }
            let previous = entries.updateValue(entry, forKey: id)
            var changed = false
            if let previous, previous.merged, previous.membership != entry.membership {
                // Splits and count changes can affect even matching bookmarks.
                changed = invalidateMerged(before: started)
            }
            guard entry.merged else { return changed }

            // A repeated value can contradict an intervening answer on another
            // submission. Record it even when this ID's own value didn't change.
            changed = merged.record(entry.state, at: started) || changed

            // A numbered marker dates the possible merge. A secondary form
            // cannot tell us when another submission joined the topic.
            var since = entry.membershipSince
            if marker == .merged(count: nil) {
                since = newer?.started ?? observed
            }
            if let previous, !previous.merged, previous.state == State(!saved), let trigger = cutoff(for: previous) {
                // Only agreement with the trigger can spare authors already
                // checked since then. A reversal is new evidence.
                since = min(since, trigger)
            }
            return discovery.record(entry.state, at: since) || changed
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
              receive: @escaping @MainActor (BookmarkClient.Snapshot) -> Void) async -> Pagination? {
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
            do {
                let result = try await client.load(page) { snapshot in
                    if let candidate, snapshot.byID[candidate]?.membership.isMerged == true {
                        self?.foundCandidate = true
                    }
                    receive(snapshot)
                    self?.pages[page]?.completedRequestStart = snapshot.started
                }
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
