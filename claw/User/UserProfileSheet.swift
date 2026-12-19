import SwiftUI

struct UserProfileDestination: Identifiable {
    let username: String
    var id: String { username }
}

enum StoryLinkDestination {
    case user(String)
    case tag(String)
    case story(NewestStory)
    case discussion(id: String, url: URL)
}

enum UserProfileNavigation {
    case sheet(Binding<UserProfileDestination?>)
    case stack(Binding<[String]>)

    func open(_ username: String) {
        switch self {
        case .sheet(let profile):
            profile.wrappedValue = UserProfileDestination(username: username)
        case .stack(let path):
            path.wrappedValue.append(username)
        }
    }
}

struct ProfileSheetNavigation {
    @Binding var profile: UserProfileDestination?
    @Binding var destination: StoryLinkDestination?

    func open(_ destination: StoryLinkDestination) {
        self.destination = destination
        profile = nil
    }
}

extension EnvironmentValues {
    @Entry var userProfileNavigation: UserProfileNavigation? = nil
    @Entry var profileSheetNavigation: ProfileSheetNavigation? = nil
}

struct UserProfileSheet: View {
    let username: String
    @State private var path: [String] = []
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var parentOpenURL
    @Environment(\.profileSheetNavigation) private var navigation

    var body: some View {
        NavigationStack(path: $path) {
            profile(username)
                .navigationDestination(for: String.self) { username in
                    profile(username)
                }
        }
        .environment(\.userProfileNavigation, .stack($path))
        .environment(\.storySelection, nil)
        .environment(\.highlightsStorySelection, false)
        .environment(\.storyDetailPush, nil)
        .environment(\.storyTagNavigation, nil)
        .environment(\.openURL, OpenURLAction { url in
            switch LobstersLink(url: url) {
            case .user(let username):
                path.append(username)
            case .story(let id, let url), .comment(let id, let url):
                navigation?.open(.discussion(id: id, url: url))
            case nil:
                parentOpenURL(url)
            }
            return .handled
        })
        .presentationDetents([.large])
        .presentationDragIndicator(.visible)
    }

    private func profile(_ username: String) -> some View {
        UserView(username)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close", systemImage: "xmark") { dismiss() }
                        .labelStyle(.iconOnly)
                        .accessibilityIdentifier("profile-sheet-close")
                }
            }
    }
}
