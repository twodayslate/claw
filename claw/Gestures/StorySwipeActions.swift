import SwiftUI

/// Keep completed actions until their fields catch up or a newer request supersedes them.
struct StorySwipeConfirmations: Equatable {
    private struct Confirmation: Equatable {
        let enabled: Bool
        let confirmedAt: Date

        func isSuperseded(by value: Bool?, requestStartedAt: Date?) -> Bool {
            guard let value else { return false }
            return value == enabled || requestStartedAt.map { $0 > confirmedAt } == true
        }
    }

    private var upvoted: Confirmation?
    private var hidden: Confirmation?

    func resolving(_ state: StorySwipeState) -> StorySwipeState {
        StorySwipeState(upvoted: upvoted?.enabled ?? state.upvoted,
            saved: state.saved, hidden: hidden?.enabled ?? state.hidden,
            requestStartedAt: state.requestStartedAt)
    }

    mutating func confirm(_ interaction: LobstersSession.StoryInteraction, enabled: Bool,
                         confirmedAt: Date = Date()) {
        let confirmation = Confirmation(enabled: enabled, confirmedAt: confirmedAt)
        switch interaction {
        case .vote: upvoted = confirmation
        case .save: break // The account store owns bookmark confirmations.
        case .hide: hidden = confirmation
        }
    }

    mutating func reconcile(with state: StorySwipeState) {
        if upvoted?.isSuperseded(by: state.upvoted, requestStartedAt: state.requestStartedAt) == true { upvoted = nil }
        if hidden?.isSuperseded(by: state.hidden, requestStartedAt: state.requestStartedAt) == true { hidden = nil }
    }
}

private struct BookmarkRefresh: Equatable {
    let id: String
    let started: Date?
    let revision: Date?
}

private struct StoryActions<S: GenericStory, Share: View>: ViewModifier {
    let story: S
    let isHeader: Bool
    @ViewBuilder let share: () -> Share
    let allowsAccountActions: Bool
    let isVoting: Bool
    let voteAction: (() -> Void)?
    @EnvironmentObject private var session: LobstersSession
    @EnvironmentObject private var store: StoreKitModel
    @State private var confirmations = StorySwipeConfirmations()
    @State private var pendingAction = false
    @State private var sharedURL: URL?
    @State private var error: Error?

    @State private var saveFailure: LobstersSession.SaveFailure?

    private var state: StorySwipeState {
        var state = confirmations.resolving(story.swipeState)
        state.saved = session.isSaved(story)
        return state
    }

    private var canUseAccountActions: Bool {
        allowsAccountActions && store.owned && session.isAuthenticated
    }

    private var saveButton: some View {
        Button(title(.save), systemImage: state.saved == true ? "bookmark.fill" : "bookmark") {
            perform(.save)
        }
        .disabled(!isEnabled(.save))
        .accessibilityIdentifier("story-save-\(story.short_id)")
    }

    @ViewBuilder
    private func controls(_ content: Content) -> some View {
        let menu = content.contextMenu {
            if canUseAccountActions { saveButton }
            share()
        }
        if isHeader {
            menu.toolbar {
                if canUseAccountActions {
                    ToolbarItem(placement: .topBarTrailing) { saveButton }
                }
            }
        } else {
            menu
        }
    }

    @ViewBuilder
    private func gestures(_ content: Content) -> some View {
        if #available(iOS 27.0, *) {
            controls(content)
                .modifier(ConfiguredSwipeActions(preferences: SwipePreferences(scope: .stories),
                    title: title, isEnabled: isEnabled, perform: perform, requiresSignIn: requiresSignIn))
        } else {
            controls(content)
        }
    }

    func body(content: Content) -> some View {
        gestures(content)
            .sheet(item: $sharedURL) { ShareSheet(activityItems: [$0]) }
            .errorAlert(error: $error)
            .alert("Couldn’t Update Saved Stories", isPresented: Binding(
                get: { saveFailure != nil }, set: { if !$0 { saveFailure = nil } }
            ), presenting: saveFailure) { failure in
                Button("Retry") {
                    guard isEnabled(.save) else { return }
                    submit(.save, desiredState: failure.desiredState)
                }
                Button("Cancel", role: .cancel) {}
            } message: { failure in
                Text(failure.error.localizedDescription)
            }
            .task(id: canUseAccountActions ? BookmarkRefresh(id: story.short_id,
                started: story.swipeState.requestStartedAt, revision: session.bookmarks?.revision) : nil) {
                guard canUseAccountActions else { return }
                await session.refreshBookmark(for: story)
            }
            .onChange(of: story.swipeState) { _, state in confirmations.reconcile(with: state) }
            // A refresh can reach the model before the action's Task resumes.
            .onChange(of: confirmations) { confirmations.reconcile(with: story.swipeState) }
            .onChange(of: session.username) {
                confirmations = StorySwipeConfirmations()
                saveFailure = nil
            }
    }

    private func title(_ action: SwipeAction) -> LocalizedStringKey {
        switch action {
        case .vote: state.upvoted.map { $0 ? "Unvote" : "Upvote" } ?? action.title
        case .save: state.saved.map { $0 ? "Unsave" : "Save" } ?? action.title
        case .hide: state.hidden.map { $0 ? "Unhide" : "Hide" } ?? action.title
        default: action.title
        }
    }

    private func shareURL(_ action: SwipeAction) -> URL? {
        switch action {
        case .shareLobsters: URL(string: story.short_id_url)
        case .shareStory: story.url.isEmpty ? nil : URL(string: story.url)
        case .shareCache: story.url.isEmpty ? nil : URL(string: "https://archive.md/\(story.url)")
        default: nil
        }
    }

    private func isEnabled(_ action: SwipeAction) -> Bool {
        switch action {
        case .vote, .save, .hide:
            canUseAccountActions && !isVoting && session.activeAction == nil && !pendingAction
        case .shareLobsters, .shareStory, .shareCache:
            shareURL(action) != nil
        default: false
        }
    }

    private func requiresSignIn(_ action: SwipeAction) -> Bool {
        switch action {
        case .vote, .save, .hide:
            allowsAccountActions && !session.isAuthenticated && session.activeAction == nil && !pendingAction
        default: false
        }
    }

    private func perform(_ action: SwipeAction) {
        guard isEnabled(action) else { return }
        if let url = shareURL(action) {
            sharedURL = url
            return
        }
        // Detail headers own their optimistic vote state and error handling.
        if action == .vote, let voteAction {
            voteAction()
            return
        }
        guard let interaction = LobstersSession.StoryInteraction(rawValue: action.rawValue) else { return }
        // Match the displayed action even when the feed predates a detail action.
        let desiredState: Bool?
        switch interaction {
        case .vote: desiredState = state.upvoted.map { !$0 }
        case .save: desiredState = state.saved.map { !$0 }
        case .hide: desiredState = state.hidden.map { !$0 }
        }
        submit(interaction, desiredState: desiredState)
    }

    private func submit(_ interaction: LobstersSession.StoryInteraction, desiredState: Bool?) {
        let account = session.username
        pendingAction = true
        Task {
            defer { pendingAction = false }
            guard account == session.username else { return }
            do {
                if interaction == .save, !isHeader {
                    guard let row = story as? NewestStory else { throw LobstersSession.SessionError.storyPageUnavailable }
                    try await session.saveFromList(row, desiredState: desiredState)
                    return
                }
                let confirmation = try await session.performStoryInteraction(interaction, desiredState: desiredState,
                    shortID: story.short_id, commentsURL: URL(string: story.comments_url))
                confirmations.confirm(interaction, enabled: confirmation.enabled, confirmedAt: confirmation.confirmedAt)
            } catch is CancellationError {
                return
            } catch {
                guard account == session.username else { return }
                if interaction == .save {
                    saveFailure = error as? LobstersSession.SaveFailure
                        ?? .init(error: error, desiredState: desiredState)
                } else {
                    self.error = error
                }
            }
        }
    }
}

extension View {
    func storyActions<S: GenericStory, Share: View>(
        _ story: S, isHeader: Bool = false, allowsAccountActions: Bool = true,
        isVoting: Bool = false, voteAction: (() -> Void)? = nil, @ViewBuilder share: @escaping () -> Share
    ) -> some View {
        modifier(StoryActions(story: story, isHeader: isHeader, share: share,
            allowsAccountActions: allowsAccountActions, isVoting: isVoting, voteAction: voteAction))
    }
}
