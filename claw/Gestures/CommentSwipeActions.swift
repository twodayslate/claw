import SwiftUI

@available(iOS 27.0, *)
private struct CommentSwipeActions: ViewModifier {
    let comment: Comment
    @Binding var isExpanded: Bool
    @Binding var sharedComment: Comment?
    let isEnabled: (SwipeAction, Comment) -> Bool
    let perform: (SwipeAction, Comment) -> Void
    @EnvironmentObject private var session: LobstersSession

    func body(content: Content) -> some View {
        content.modifier(ConfiguredSwipeActions(preferences: SwipePreferences(scope: .comments),
            title: { action in
                switch action {
                case .vote: comment.user_upvoted == true ? "Unvote" : "Upvote"
                case .collapse: isExpanded ? "Collapse" : "Expand"
                case .shareComment: "Share"
                default: action.title
                }
            }, isEnabled: { action in
                switch action {
                case .collapse: true
                case .shareComment: URL(string: comment.short_id_url) != nil
                default: isEnabled(action, comment)
                }
            }, perform: { action in
                switch action {
                case .collapse: withAnimation { isExpanded.toggle() }
                case .shareComment: sharedComment = comment
                default: perform(action, comment)
                }
            }, requiresSignIn: { action in
                (action == .vote || action == .reply) && !session.isAuthenticated && isEnabled(action, comment)
            }))
    }
}

extension View {
    @ViewBuilder
    func commentSwipeActions(_ comment: Comment, isExpanded: Binding<Bool>, sharedComment: Binding<Comment?>,
                             isEnabled: @escaping (SwipeAction, Comment) -> Bool,
                             perform: @escaping (SwipeAction, Comment) -> Void) -> some View {
        if #available(iOS 27.0, *) {
            modifier(CommentSwipeActions(comment: comment, isExpanded: isExpanded,
                sharedComment: sharedComment, isEnabled: isEnabled, perform: perform))
        } else {
            self
        }
    }
}
