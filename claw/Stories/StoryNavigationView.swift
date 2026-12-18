import SwiftUI

extension EnvironmentValues {
    @Entry var storySelection: Binding<NewestStory?>? = nil
    @Entry var highlightsStorySelection = false
    @Entry var storyDetailPush: ((AnyView) -> Void)? = nil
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
    @State private var preferredCompactColumn: NavigationSplitViewColumn = .sidebar
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var detailPresentationID = UUID()
    @State private var detailPath: [StoryDetailDestination] = []

    var body: some View {
        GeometryReader { geometry in
            let sizeClass: UserInterfaceSizeClass? = geometry.size.width < 700 ? .compact : horizontalSizeClass
            // Collapse the same split view on cover displays and narrow windows.
            // Replacing its hierarchy here would discard navigation and drafts.
            splitView
                .environment(\.horizontalSizeClass, sizeClass)
                // A narrow sidebar can be compact even while both columns are visible.
                .environment(\.highlightsStorySelection, sizeClass == .regular)
        }
    }

    private var selection: Binding<NewestStory?> {
        Binding(
            get: { selectedStory },
            set: { story in
                selectedStory = story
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
            if let selectedStory {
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

    private var splitView: some View {
        // System column sizing follows the Duo's active fold regions in book mode
        // and returns to standard sidebar proportions when the display is flat.
        NavigationSplitView(
            columnVisibility: $columnVisibility,
            preferredCompactColumn: $preferredCompactColumn
        ) {
            NavigationStack {
                sidebar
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
