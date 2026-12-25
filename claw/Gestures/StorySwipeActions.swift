import SwiftUI

/// Override only completed actions until their individual model fields catch up.
struct StorySwipeConfirmations: Equatable {
    private var values = StorySwipeState()

    func resolving(_ state: StorySwipeState) -> StorySwipeState {
        StorySwipeState(upvoted: values.upvoted ?? state.upvoted,
            saved: values.saved ?? state.saved, hidden: values.hidden ?? state.hidden)
    }

    mutating func confirm(_ interaction: LobstersSession.StoryInteraction, enabled: Bool) {
        switch interaction {
        case .vote: values.upvoted = enabled
        case .save: values.saved = enabled
        case .hide: values.hidden = enabled
        }
    }

    mutating func reconcile(with state: StorySwipeState) {
        if values.upvoted == state.upvoted { values.upvoted = nil }
        if values.saved == state.saved { values.saved = nil }
        if values.hidden == state.hidden { values.hidden = nil }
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
                let enabled = try await session.performStoryInteraction(interaction, desiredState: desiredState,
                    shortID: story.short_id, commentsURL: URL(string: story.comments_url))
                confirmations.confirm(interaction, enabled: enabled)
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
