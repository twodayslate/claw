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
        guard let entry = latest(story), records.verification(for: entry) == nil else { return .unknown }
        return entry.state
    }

    func needsRefresh(_ story: some GenericStory) -> Bool {
        guard let entry = latest(story), let cause = records.verification(for: entry) else { return false }
        return records.shouldCheck(entry, for: cause)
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
            changed = true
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
              let cause = records.verification(for: entry), records.shouldCheck(entry, for: cause),
              let page = lookup.next() {
            let candidate = entry.merged ? nil : story.short_id
            let pagination = await batch.load(page, using: client, candidate: candidate,
                                              after: cause.date) { [weak self] snapshot in
                guard let self, self.checks === batch else { return }
                // Keep the batch and its limits. Only pages older than the
                // conflicting evidence need a second request.
                if self.records.accept(snapshot, checkedFor: cause) { self.revision += 1 }
            }
            guard let pagination else { return }
            lookup.advance(after: page, pagination: pagination)
        }
    }

    /// A check belongs to the observation that prompted it. Equal dates on
    /// different submissions do not make them the same merge.
    private struct Verification: Equatable {
        let id: String?
        let date: Date
        // Freeze the page that supplied the marker. The next read of the
        // same headline must not change what this check already verified.
        let pageStarted: Date?
    }

    private struct BookmarkObservation {
        let started: Date
        let checkedFor: Verification?
    }

    private struct Entry {
        let id: String
        var state: State
        let observation: BookmarkObservation
        let membership: TopicMembership
        let membershipObservedAt: Date
        var membershipSince: Date
        let change: BookmarkObservation
        let previousMatch: BookmarkObservation?
        var started: Date { observation.started }
        var merged: Bool { membership.isMerged }

        /// A single disagreement can be a reversal. Once both submissions
        /// independently repeat their answers since the last change, further
        /// identical reads should not send them back to each other.
        func isIndependent(of other: Entry) -> Bool {
            guard state != .unknown, other.state != .unknown, state != other.state else { return false }
            return repeated(since: other.change) && other.repeated(since: change)
        }

        private func repeated(since change: BookmarkObservation) -> Bool {
            guard let previousMatch, started > change.started else { return false }
            if previousMatch.started >= change.started { return true }
            // Two authors checked for the very same submission can respond
            // in either order. The first answer also counts if a later read
            // confirmed it. An account-wide Saved refresh is not such a link.
            return change.checkedFor?.id != nil && previousMatch.checkedFor == change.checkedFor
        }
    }

    /// Only a submission's own answer can change its flag. Compare it with
    /// individual merge observations, including when a row first appears after
    /// its request finished. A completed Saved list alone covers the account.
    private struct Records {
        private(set) var entries: [String: Entry] = [:]
        private var mergedIDs = Set<String>()
        private var membershipChanges: [String: (former: Entry, date: Date)] = [:]
        private var completedList: (ids: Set<String>, started: Date)?

        func newerEntry(_ id: String, saved: Bool, started: Date, membership: TopicMembership?,
                        membershipObservedAt: Date? = nil, checkedFor: Verification? = nil) -> Entry? {
            let previous = entries[id]
            guard started > (previous?.started ?? .distantPast) else { return nil }
            let observed = membershipObservedAt ?? started
            // A foreground refresh can finish while a POST is in flight.
            let newer = previous.flatMap { $0.started > observed ? $0 : nil }
            let marker = newer?.membership ?? membership
            var current = marker ?? previous?.membership ?? .standalone
            if current == .merged(count: nil), let previous, previous.merged {
                current = previous.membership
            }
            var state = State(saved)
            if saved, let list = completedList, started <= list.started, !list.ids.contains(id) {
                state = .unknown
            }
            let sameMembership = previous.flatMap { $0.membership == current ? $0 : nil }
            let match = sameMembership.flatMap { $0.state == state ? $0 : nil }
            // An unnumbered secondary cannot date a change in the topic's size.
            let since = marker == .merged(count: nil) && match == nil
                ? newer?.started ?? observed : sameMembership?.membershipSince ?? observed
            let observation = BookmarkObservation(started: started, checkedFor: checkedFor ?? match?.observation.checkedFor)
            return Entry(id: id, state: state, observation: observation, membership: current,
                         membershipObservedAt: newer?.started ?? observed, membershipSince: since,
                         change: match?.change ?? observation, previousMatch: match?.observation)
        }

        mutating func completeSavedList(_ ids: Set<String>, started: Date) {
            // Absence can be a filter. It invalidates older positive facts only.
            // A listed ID keeps the timestamp of the page that actually showed it.
            completedList = (ids, started)
            for (id, entry) in entries where entry.state == .saved && entry.started <= started {
                if !ids.contains(id) { entries[id]?.state = .unknown }
            }
        }

        func verification(for entry: Entry) -> Verification? {
            var result: Verification?
            func consider(_ id: String?, _ date: Date, pageStarted: Date? = nil) {
                guard date > entry.started else { return }
                // Multiple forms in one response must give a deterministic cause.
                if let result, (result.date, result.id ?? "") >= (date, id ?? "") { return }
                result = Verification(id: id, date: date, pageStarted: pageStarted)
            }
            if entry.merged {
                if let list = completedList { consider(nil, list.started) }
                for (id, change) in membershipChanges where id != entry.id && change.date > entry.started {
                    if !entry.isIndependent(of: change.former) { consider(id, change.date) }
                }
            }
            for id in mergedIDs where id != entry.id {
                guard let other = entries[id], other.state != .unknown, other.state != entry.state else { continue }
                if entry.merged {
                    if !entry.isIndependent(of: other) { consider(id, other.started) }
                } else {
                    // Keep standalone answers from the triggering page and
                    // from other pages checked for that same discovery.
                    if let cause = other.observation.checkedFor, let page = cause.pageStarted,
                       cause == entry.observation.checkedFor || page == entry.started { continue }
                    consider(id, other.membershipSince, pageStarted: other.membershipObservedAt)
                }
            }
            return result
        }

        func shouldCheck(_ entry: Entry, for cause: Verification) -> Bool {
            // Prefer a pending check for a known merged submission to a guess
            // about an older standalone row.
            guard !entry.merged, let id = cause.id, let source = entries[id] else { return true }
            return !mergedIDs.contains { peerID in
                guard let peer = entries[peerID], peer.started < cause.date, peer.state == entry.state else { return false }
                return !peer.isIndependent(of: source)
            }
        }

        mutating func accept(_ snapshot: BookmarkClient.Snapshot, checkedFor: Verification? = nil) -> Bool {
            var changed = false
            for (id, item) in snapshot.byID {
                if accept(id, saved: item.saved, started: snapshot.started, membership: item.membership,
                          checkedFor: checkedFor) {
                    changed = true
                }
            }
            return changed
        }

        mutating func accept(_ id: String, saved: Bool, started: Date, membership: TopicMembership?,
                             membershipObservedAt: Date? = nil, checkedFor: Verification? = nil) -> Bool {
            guard let entry = newerEntry(id, saved: saved, started: started, membership: membership,
                                         membershipObservedAt: membershipObservedAt, checkedFor: checkedFor)
            else { return false }
            let old = entries.updateValue(entry, forKey: id)
            if entry.merged { mergedIDs.insert(id) } else { mergedIDs.remove(id) }
            if let old, old.merged, old.membership != entry.membership {
                membershipChanges[id] = (old, started)
                if !entry.merged {
                    // A member leaving can coincide with a replacement. An
                    // unchanged count no longer proves the old group survived.
                    for peer in mergedIDs {
                        guard let candidate = entries[peer], candidate.membershipSince < started,
                              !candidate.isIndependent(of: old) else { continue }
                        entries[peer]?.membershipSince = started
                    }
                }
            }
            return entry.merged || old?.merged == true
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
        var completedRequestStart: Date?
    }
    private var pages: [StoryListPage: Read] = [:]
    // A failure can be retried, but it still spent a request slot.
    private var attempts: [StoryListPage: Int] = [:]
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
        }
        let count = attempts[page, default: 0]
        guard count < 2, count > 0 || attempts.count < Self.pageLimit else { return nil }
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
        attempts[page] = count + 1
        pages[page] = Read(task: task)
        last = task
        return await task.value
    }
}
