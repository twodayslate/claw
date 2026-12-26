import SwiftUI

@available(iOS 27.0, *)
struct GestureSettingsView: View {
    @State private var scope: SwipeScope = .stories
    private var stories = SwipePreferences(scope: .stories)
    private var comments = SwipePreferences(scope: .comments)

    var body: some View {
        Form {
            Section {
                Picker("Gestures for", selection: $scope) {
                    Text("Stories").tag(SwipeScope.stories)
                    Text("Comments").tag(SwipeScope.comments)
                }
                .pickerStyle(.segmented)
                .accessibilityIdentifier("gesture-scope")
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets())
            Section {
                GestureSwipePreview(scope: scope)
                    .id(scope)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            } header: {
                SettingsPreviewTitle()
            }
            if scope == .stories {
                SwipeDirectionSettings(title: "Swipe Right", scope: .stories,
                    short: stories.$rightShort, long: stories.$rightLong, identifier: "stories-right")
                SwipeDirectionSettings(title: "Swipe Left", scope: .stories,
                    short: stories.$leftShort, long: stories.$leftLong, identifier: "stories-left")
            } else {
                SwipeDirectionSettings(title: "Swipe Right", scope: .comments,
                    short: comments.$rightShort, long: comments.$rightLong, identifier: "comments-right")
                SwipeDirectionSettings(title: "Swipe Left", scope: .comments,
                    short: comments.$leftShort, long: comments.$leftLong, identifier: "comments-left")
            }
            Button("Reset Gestures to Defaults") {
                stories.rightShort = .vote
                stories.rightLong = .shareLobsters
                stories.leftShort = .save
                stories.leftLong = .hide
                comments.rightShort = .vote
                comments.rightLong = .none
                comments.leftShort = .reply
                comments.leftLong = .none
            }
        }
        .swipeActionsContainer()
        .navigationTitle("Gestures")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct SwipeDirectionSettings: View {
    let title: LocalizedStringKey
    let scope: SwipeScope
    @Binding var short: SwipeAction
    @Binding var long: SwipeAction
    let identifier: String

    var body: some View {
        Section(title) {
            SwipeActionPicker(title: "Short Swipe", selection: $short, scope: scope)
                .accessibilityIdentifier("\(identifier)-short")
            SwipeActionPicker(title: "Long Swipe", selection: $long, scope: scope)
                .accessibilityIdentifier("\(identifier)-long")
        }
    }
}

private struct SwipeActionPicker: View {
    let title: LocalizedStringKey
    @Binding var selection: SwipeAction
    let scope: SwipeScope

    var body: some View {
        Picker(title, selection: $selection) {
            ForEach(scope.actions) { action in
                Label(action.title, systemImage: action.symbol).tag(action)
            }
        }
    }
}
