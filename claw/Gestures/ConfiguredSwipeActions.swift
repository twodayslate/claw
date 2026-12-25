import SwiftUI

@available(iOS 27.0, *)
struct ConfiguredSwipeActions: ViewModifier {
    var preferences: SwipePreferences
    let title: (SwipeAction) -> LocalizedStringKey
    let isEnabled: (SwipeAction) -> Bool
    let perform: (SwipeAction) -> Void
    @Environment(\.layoutDirection) private var layoutDirection

    func body(content: Content) -> some View {
        // Preferences describe physical directions, including in right-to-left layouts.
        content
            .swipeActions(edge: layoutDirection == .leftToRight ? .leading : .trailing,
                          allowsFullSwipe: preferences.rightLong != .none && isEnabled(preferences.rightLong)) {
                buttons(short: preferences.rightShort, long: preferences.rightLong)
            }
            .swipeActions(edge: layoutDirection == .leftToRight ? .trailing : .leading,
                          allowsFullSwipe: preferences.leftLong != .none && isEnabled(preferences.leftLong)) {
                buttons(short: preferences.leftShort, long: preferences.leftLong)
            }
    }

    @ViewBuilder
    private func buttons(short: SwipeAction, long: SwipeAction) -> some View {
        ForEach(SwipePreferences.orderedActions(short: short, long: long)) { action in
            Button { perform(action) } label: {
                Label(title(action), systemImage: action.symbol)
            }
            .tint(action.tint)
            .disabled(!isEnabled(action))
            .accessibilityIdentifier("swipe-\(action.rawValue)")
        }
    }
}

extension View {
    @ViewBuilder
    func clawSwipeActionsContainer() -> some View {
        if #available(iOS 27.0, *) {
            swipeActionsContainer()
        } else {
            self
        }
    }
}
