import SwiftUI

extension EnvironmentValues {
    @Entry var storySelection: Binding<NewestStory?>? = nil
    @Entry var highlightsStorySelection = false
    @Entry var storyDetailPush: ((AnyView) -> Void)? = nil
    @Entry var storyTagNavigation: StoryTagNavigation? = nil
}

struct StoryTagDestination: Hashable {
    let tag: String
}

struct StoryTagNavigation {
    @Binding var path: [StoryTagDestination]
    @Binding var columnVisibility: NavigationSplitViewVisibility

    func open(_ tag: String) {
        let destination = StoryTagDestination(tag: tag)
        if path.last != destination {
            path.append(destination)
        }
        columnVisibility = .all
    }
}

private struct StoryDetailDestination: Hashable {
    let id = UUID()
    let content: AnyView

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }
}

/// Each feed owns its selection so changing tabs or folding the device keeps
/// the discussion in place. SwiftUI supplies the sidebar toggle and compact back button.
struct StoryNavigationView<Content: View>: View {
    let content: Content

    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var selectedStory: NewestStory?
    @State private var selectedDiscussion: (id: String, url: URL)?
    @State private var presentedProfile: UserProfileDestination?
    @State private var profileDestination: StoryLinkDestination?
    @State private var preferredCompactColumn: NavigationSplitViewColumn = .sidebar
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var detailPresentationID = UUID()
    @State private var detailPath: [StoryDetailDestination] = []
    @State private var sidebarPath: [StoryTagDestination] = []

    var body: some View {
        GeometryReader { geometry in
            let sizeClass: UserInterfaceSizeClass? = geometry.size.width < 700 ? .compact : horizontalSizeClass
            // Collapse the same split view on cover displays and narrow windows.
            // Replacing its hierarchy here would discard navigation and drafts.
            splitView(highlightsSelection: sizeClass == .regular)
                .environment(\.horizontalSizeClass, sizeClass)
                // A narrow sidebar can be compact even while both columns are visible.
                .environment(\.highlightsStorySelection, sizeClass == .regular)
                .environment(\.storyTagNavigation, sizeClass == .regular ? StoryTagNavigation(
                    path: $sidebarPath, columnVisibility: $columnVisibility
                ) : nil)
                .environment(\.userProfileNavigation, sizeClass == .regular
                    ? .sheet($presentedProfile) : nil)
                .sheet(item: $presentedProfile, onDismiss: navigateFromProfile) { profile in
                    UserProfileSheet(username: profile.username)
                        .environment(\.profileSheetNavigation, ProfileSheetNavigation(
                            profile: $presentedProfile, destination: $profileDestination
                        ))
                }
        }
    }

    private var selection: Binding<NewestStory?> {
        Binding(
            get: { selectedStory },
            set: { story in
                selectedStory = story
                selectedDiscussion = nil
                // Selecting even the same row returns from any nested detail route.
                detailPath.removeAll()
                detailPresentationID = UUID()
                preferredCompactColumn = .detail
            }
        )
    }

    private var sidebar: some View {
        content
            .safeAreaInset(edge: .top, spacing: 0) {
                OfflineStatusBanner()
            }
    }

    private var detail: some View {
        Group {
            if let selectedDiscussion {
                StoryView(selectedDiscussion.id, commentsURL: selectedDiscussion.url)
            } else if let selectedStory {
                StoryView(selectedStory)
            } else {
                ContentUnavailableView(
                    "Select a Story",
                    systemImage: "text.bubble",
                    description: Text("Choose a story to read its discussion.")
                )
                .accessibilityIdentifier("story-selection-empty")
            }
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            OfflineStatusBanner()
        }
    }

    private func navigateFromProfile() {
        guard let destination = profileDestination else { return }
        profileDestination = nil
        // Wait for the sheet to finish dismissing before navigating the split view.
        switch destination {
        case .tag(let tag):
            StoryTagNavigation(path: $sidebarPath, columnVisibility: $columnVisibility).open(tag)
            preferredCompactColumn = .sidebar
        case .story(let story):
            selection.wrappedValue = story
        case .discussion(let id, let url):
            selectedStory = nil
            selectedDiscussion = (id, url)
            detailPath.removeAll()
            detailPresentationID = UUID()
            preferredCompactColumn = .detail
        case .user(let username):
            presentedProfile = UserProfileDestination(username: username)
        }
    }

    private func splitView(highlightsSelection: Bool) -> some View {
        // System column sizing follows the Duo's active fold regions in book mode
        // and returns to standard sidebar proportions when the display is flat.
        NavigationSplitView(
            columnVisibility: $columnVisibility,
            preferredCompactColumn: $preferredCompactColumn
        ) {
            NavigationStack(path: $sidebarPath) {
                sidebar
                    .navigationDestination(for: StoryTagDestination.self) { destination in
                        TagStoryView(tags: [destination.tag])
                            .environment(\.storySelection, selection)
                            .environment(\.highlightsStorySelection, highlightsSelection)
                    }
                    .containerBackground(Color(uiColor: .systemBackground), for: .navigation)
                    .containerBackground(Color(uiColor: .separator), for: .navigationSplitView)
            }
            .environment(\.storySelection, selection)
        } detail: {
            NavigationStack(path: $detailPath) {
                detail
                    .id(detailPresentationID)
                    .navigationDestination(for: StoryDetailDestination.self) { destination in
                        destination.content
                    }
            }
            .environment(\.storyDetailPush) { destination in
                detailPath.append(StoryDetailDestination(content: destination))
            }
            // Lists reached inside a discussion keep their normal push navigation.
            .environment(\.storySelection, nil)
        }
    }
}
