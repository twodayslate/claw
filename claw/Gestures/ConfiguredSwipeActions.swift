import SwiftUI

@available(iOS 27.0, *)
struct ConfiguredSwipeActions: ViewModifier {
    var preferences: SwipePreferences
    let title: (SwipeAction) -> LocalizedStringKey
    let isEnabled: (SwipeAction) -> Bool
    let perform: (SwipeAction) -> Void
    var requiresSignIn: (SwipeAction) -> Bool = { _ in false }
    @Environment(\.layoutDirection) private var layoutDirection
    @State private var showsSignInAlert = false

    func body(content: Content) -> some View {
        // Preferences describe physical directions, including in right-to-left layouts.
        content
            .swipeActions(edge: layoutDirection == .leftToRight ? .leading : .trailing,
                          allowsFullSwipe: preferences.rightLong != .none && canActivate(preferences.rightLong)) {
                buttons(short: preferences.rightShort, long: preferences.rightLong)
            }
            .swipeActions(edge: layoutDirection == .leftToRight ? .trailing : .leading,
                          allowsFullSwipe: preferences.leftLong != .none && canActivate(preferences.leftLong)) {
                buttons(short: preferences.leftShort, long: preferences.leftLong)
            }
            .alert("Sign In Required", isPresented: $showsSignInAlert) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("Sign in to your Lobsters account in Settings to use this gesture.")
            }
    }

    private func canActivate(_ action: SwipeAction) -> Bool {
        isEnabled(action) || requiresSignIn(action)
    }

    @ViewBuilder
    private func buttons(short: SwipeAction, long: SwipeAction) -> some View {
        ForEach(SwipePreferences.orderedActions(short: short, long: long)) { action in
            Button {
                if requiresSignIn(action) {
                    showsSignInAlert = true
                } else if isEnabled(action) {
                    perform(action)
                }
            } label: {
                Label(title(action), systemImage: action.symbol)
            }
            .tint(action.tint)
            .disabled(!canActivate(action))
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
