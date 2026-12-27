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

    private struct Entry {
        var state: State
        let started: Date
        let merged: Bool
    }

    let savedStories: SavedStoriesFetcher
    var username: String { savedStories.username }
    private var entries: [String: Entry] = [:]
    private var completeThrough = Date.distantPast
    private var possibleMerge = Date.distantPast
    private(set) var revision: Date?
    private typealias Pagination = StoryListHTMLParser.BookmarkPagination
    @ObservationIgnored private var checks: [StoryListPage: Task<Pagination?, Never>] = [:]

    init(username: String, pageLoader: LobstersPageLoader) {
        savedStories = SavedStoriesFetcher(username: username, pageLoader: pageLoader)
        savedStories.didLoadPage = { [weak self] _, page, started in
            self?.reconcile(page, started: started)
        }
    }

    func invalidate() {
        savedStories.invalidateContent()
        entries.removeAll()
        resetChecks(at: nil)
    }

    /// Profile JSON lacks account fields and a request time. In that case a
    /// previous confirmation still has its own age and can become stale.
    private func latest(_ story: some GenericStory) -> Entry? {
        let cached = entries[story.short_id]
        let row = story.swipeState
        guard let saved = row.saved, let started = row.requestStartedAt,
              started >= savedStories.signedInAt, started > (cached?.started ?? .distantPast)
        else { return cached }
        let missing = saved && started <= completeThrough && cached?.state != .saved
        return Entry(state: missing ? .unknown : State(saved), started: started,
                     merged: story.isMerged == true)
    }

    private func stale(_ observation: Entry) -> Bool {
        let cutoff = observation.merged ? revision ?? .distantPast : possibleMerge
        return observation.started < cutoff
    }

    func state(for story: some GenericStory) -> State {
        guard let observation = latest(story), !stale(observation) else { return .unknown }
        return observation.state
    }

    func needsRefresh(_ story: some GenericStory) -> Bool {
        latest(story).map(stale) ?? false
    }

    /// Publish a fresh server observation to other copies without treating a
    /// retained row or an optimistic model update as a new request.
    func observe(_ story: some GenericStory) {
        let row = story.swipeState
        guard let saved = row.saved, let started = row.requestStartedAt,
              started >= savedStories.signedInAt else { return }
        record(story.short_id, saved: saved, started: started, merged: story.isMerged)
    }

    enum Source { case observation, confirmation, recheck }

    func record(_ id: String, saved: Bool, started: Date, merged: Bool? = nil,
                source: Source = .observation) {
        let previous = entries[id]
        guard started >= completeThrough, started > (previous?.started ?? .distantPast) else { return }
        let entry = Entry(state: State(saved), started: started, merged: merged ?? previous?.merged ?? false)
        entries[id] = entry

        // A recheck resolves an existing revision. It must not cancel sibling lookups.
        guard source != .recheck else { return }
        if entry.merged && (source == .confirmation || previous?.merged == false) {
            // A write or a newly detected merge can affect feeds that predate the merge.
            resetChecks(at: started, discoverMerges: true)
        } else if previous?.merged == true {
            // A split can leave the bookmark on just one submission, even
            // when the saved flag on this particular row did not change.
            if !entry.merged || previous?.state != entry.state { resetChecks(at: started) }
        } else if entry.merged && entries.values.contains(where: {
            $0.merged && $0.started < started && $0.state != entry.state
        }) {
            // First sight of a merged row contradicts an older merged row.
            resetChecks(at: started)
        }
    }

    func confirm(_ id: String, saved: Bool, merged: Bool?) {
        let now = Date()
        // An absent form provides a token but no proof this is a standalone story.
        record(id, saved: saved, started: now, merged: merged != false, source: .confirmation)
        savedStories.confirm(shortID: id, saved: saved)
    }

    private func reconcile(_ page: [NewestStory], started: Date) {
        for story in page {
            record(story.id, saved: true, started: started, merged: story.isMerged)
        }
        let complete = !savedStories.hasMorePages && savedStories.skippedStoryCount == 0
        if complete {
            // Filters can conceal bookmarks, so absence only invalidates positive
            // observations through the last request. A local write restarts pagination.
            let listed = Set(savedStories.items.map(\.id))
            for (id, entry) in entries where entry.state == .saved && entry.started <= started {
                if !listed.contains(id) { entries[id]?.state = .unknown }
            }
            completeThrough = started
        }
        let merged = page.contains { $0.isMerged == true }
        if complete || merged { resetChecks(at: started, discoverMerges: merged) }
    }

    private func resetChecks(at date: Date?, discoverMerges: Bool = false) {
        // Rows in one response share a timestamp and can reveal both a split and a merge.
        if discoverMerges, let date { possibleMerge = max(possibleMerge, date) }
        if let date, let revision, date <= revision { return }
        for task in checks.values { task.cancel() }
        checks.removeAll()
        revision = date
    }

    /// Share each page across visible rows. Cache pagination, never CSRF tokens.
    func refresh(_ story: some GenericStory, using client: BookmarkClient) async {
        guard let revision else { return }
        var lookup = BookmarkLookup(story)
        while let page = lookup.next(), !Task.isCancelled, self.revision == revision, needsRefresh(story) {
            let task = checks[page] ?? Task { [weak self] () -> Pagination? in
                let started = Date()
                do {
                    let result = try await client.load(page)
                    guard let self, self.revision == revision else { return nil }
                    for (id, saved) in result.saved {
                        self.record(id, saved: saved, started: started, merged: result.merged.contains(id),
                                    source: .recheck)
                    }
                    return result.pagination
                } catch {
                    if self?.revision == revision { self?.checks[page] = nil }
                    return nil
                }
            }
            checks[page] = task
            guard let pagination = await task.value else { return }
            lookup.advance(after: page, pagination: pagination)
        }
    }
}
