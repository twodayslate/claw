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
    private var saved: Confirmation?
    private var hidden: Confirmation?

    func resolving(_ state: StorySwipeState) -> StorySwipeState {
        StorySwipeState(upvoted: upvoted?.enabled ?? state.upvoted,
            saved: saved?.enabled ?? state.saved, hidden: hidden?.enabled ?? state.hidden,
            requestStartedAt: state.requestStartedAt)
    }

    mutating func confirm(_ interaction: LobstersSession.StoryInteraction, enabled: Bool,
                         confirmedAt: Date = Date()) {
        let confirmation = Confirmation(enabled: enabled, confirmedAt: confirmedAt)
        switch interaction {
        case .vote: upvoted = confirmation
        case .save: saved = confirmation
        case .hide: hidden = confirmation
        }
    }

    mutating func reconcile(with state: StorySwipeState) {
        if upvoted?.isSuperseded(by: state.upvoted, requestStartedAt: state.requestStartedAt) == true { upvoted = nil }
        if saved?.isSuperseded(by: state.saved, requestStartedAt: state.requestStartedAt) == true { saved = nil }
        if hidden?.isSuperseded(by: state.hidden, requestStartedAt: state.requestStartedAt) == true { hidden = nil }
    }
}

@available(iOS 27.0, *)
private struct StorySwipeActions<S: GenericStory>: ViewModifier {
    let story: S
    let allowsAccountActions: Bool
    let voteAction: (() -> Void)?
    @EnvironmentObject private var session: LobstersSession
    @EnvironmentObject private var store: StoreKitModel
    @State private var confirmations = StorySwipeConfirmations()
    @State private var pendingAction = false
    @State private var sharedURL: URL?
    @State private var error: Error?

    private var state: StorySwipeState { confirmations.resolving(story.swipeState) }

    func body(content: Content) -> some View {
        content
            .modifier(ConfiguredSwipeActions(preferences: SwipePreferences(scope: .stories),
                title: title, isEnabled: isEnabled, perform: perform, requiresSignIn: requiresSignIn))
            .sheet(item: $sharedURL) { ShareSheet(activityItems: [$0]) }
            .errorAlert(error: $error)
            .onChange(of: story.swipeState) { _, state in confirmations.reconcile(with: state) }
            // A refresh can reach the model before the action's Task resumes.
            .onChange(of: confirmations) { confirmations.reconcile(with: story.swipeState) }
            .onChange(of: session.username) { confirmations = StorySwipeConfirmations() }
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
            allowsAccountActions && store.owned && session.isAuthenticated && session.activeAction == nil && !pendingAction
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
        pendingAction = true
        Task {
            defer { pendingAction = false }
            do {
                let confirmation = try await session.performStoryInteraction(interaction, desiredState: desiredState,
                    shortID: story.short_id, commentsURL: URL(string: story.comments_url))
                confirmations.confirm(interaction, enabled: confirmation.enabled, confirmedAt: confirmation.confirmedAt)
            } catch is CancellationError {
                return
            } catch {
                self.error = error
            }
        }
    }
}

extension View {
    @ViewBuilder
    func storySwipeActions<S: GenericStory>(_ story: S, allowsAccountActions: Bool = true,
                                            voteAction: (() -> Void)? = nil) -> some View {
        if #available(iOS 27.0, *) {
            modifier(StorySwipeActions(story: story, allowsAccountActions: allowsAccountActions,
                voteAction: voteAction))
        } else {
            self
        }
    }
}
