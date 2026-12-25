import SwiftUI

@available(iOS 27.0, *)
private struct StorySwipeActions<S: GenericStory>: ViewModifier {
    let story: S
    let allowsAccountActions: Bool
    let voteAction: (() -> Void)?
    let onInteractionConfirmed: ((LobstersSession.StoryInteraction, Bool) -> Void)?
    @EnvironmentObject private var session: LobstersSession
    @EnvironmentObject private var store: StoreKitModel
    @State private var confirmedState: StorySwipeState?
    @State private var pendingAction = false
    @State private var sharedURL: URL?
    @State private var error: Error?

    private var state: StorySwipeState { confirmedState ?? story.swipeState }

    func body(content: Content) -> some View {
        content
            .modifier(ConfiguredSwipeActions(preferences: SwipePreferences(scope: .stories),
                title: title, isEnabled: isEnabled, perform: perform, requiresSignIn: requiresSignIn))
            .sheet(item: $sharedURL) { ShareSheet(activityItems: [$0]) }
            .errorAlert(error: $error)
            .onChange(of: story.swipeState) { confirmedState = nil }
            .onChange(of: session.username) { confirmedState = nil }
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
        pendingAction = true
        Task {
            defer { pendingAction = false }
            do {
                let enabled = try await session.toggleStoryInteraction(interaction,
                    shortID: story.short_id, commentsURL: URL(string: story.comments_url))
                var updated = state
                switch interaction {
                case .vote: updated.upvoted = enabled
                case .save: updated.saved = enabled
                case .hide: updated.hidden = enabled
                }
                confirmedState = updated
                onInteractionConfirmed?(interaction, enabled)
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
                                            voteAction: (() -> Void)? = nil,
                                            onInteractionConfirmed: ((LobstersSession.StoryInteraction, Bool) -> Void)? = nil) -> some View {
        if #available(iOS 27.0, *) {
            modifier(StorySwipeActions(story: story, allowsAccountActions: allowsAccountActions,
                voteAction: voteAction, onInteractionConfirmed: onInteractionConfirmed))
        } else {
            self
        }
    }
}
