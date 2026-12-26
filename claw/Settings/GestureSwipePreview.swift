import SwiftUI

@available(iOS 27.0, *)
struct GestureSwipePreview: View {
    let scope: SwipeScope
    private var preferences: SwipePreferences

    init(scope: SwipeScope) {
        self.scope = scope
        preferences = SwipePreferences(scope: scope)
    }

    var body: some View {
        // Match the Form row's clipping shape so its mask cannot crop the border.
        SettingsPreviewCard(shape: ContainerRelativeShape()) {
            if scope == .stories {
                SettingsStoryPreviewRow(story: SettingsPreviewSamples.stories[0],
                    identifier: "gesture-preview-story")
            } else {
                SettingsCommentPreviewRow(indentLevel: 1, commentDepth: 1,
                    identifier: "gesture-preview-comment")
            }
        }
        .contentShape(Rectangle())
        .modifier(ConfiguredSwipeActions(preferences: preferences,
            title: title, isEnabled: { $0 != .none }, perform: { _ in
                // Demonstrate the native swipe without changing the sample or performing an action.
            }))
    }

    private func title(_ action: SwipeAction) -> LocalizedStringKey {
        switch action {
        case .vote: "Upvote"
        case .save: "Save"
        case .hide: "Hide"
        case .collapse: "Collapse"
        default: action.title
        }
    }
}
