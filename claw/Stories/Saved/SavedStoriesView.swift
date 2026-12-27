import SwiftUI

struct SavedStoriesView: View {
    @ObservedObject var saved: SavedStoriesFetcher
    @Environment(\.storySelection) private var storySelection
    @Environment(\.profileSheetNavigation) private var profileSheetNavigation
    @State private var discussion: NewestStory?

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            StoryFeedStatusView(skippedStoryCount: saved.skippedStoryCount, loadFailed: false)
            if saved.items.isEmpty {
                if saved.isLoading || !saved.hasAttemptedLoad {
                    ProgressView("Loading saved stories…")
                        .frame(maxWidth: .infinity).padding()
                } else if !saved.loadFailed {
                    VStack(spacing: 8) {
                        Label("No saved stories", systemImage: "bookmark")
                        Text("Tap the bookmark in a discussion or press and hold a story to save it here.")
                            .font(.subheadline)
                            .multilineTextAlignment(.center)
                    }
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity).padding()
                }
            }
            ForEach(saved.items) { story in
                VStack(spacing: 0) {
                    StoryListCellView(story: story)
                        .environment(\.storySelection, profileSheetNavigation == nil ? storySelection ?? $discussion : nil)
                    Divider().padding(.leading)
                }
            }
            if saved.loadFailed {
                retry
            } else if saved.hasLoadedContent && saved.hasMorePages {
                ProgressView()
                    .frame(maxWidth: .infinity).padding()
                    .task(id: saved.page) { try? await saved.more(saved.items.last) }
            }
        }
        // Leave room for the first story while the profile scrolls to the picker.
        .frame(minHeight: 160, alignment: .top)
        .onChange(of: saved.revision) {
            Task { try? await saved.loadIfEmpty() }
        }
        .background {
            // In Settings the profile owns the push so unsaving the selected
            // row doesn't pop its discussion. Sheets and split views route it themselves.
            NavigationLink(isActive: Binding(
                get: { discussion != nil },
                set: { if !$0 { discussion = nil } }
            )) {
                if let discussion { StoryView(discussion) }
            } label: {
                EmptyView()
            }
            .hidden()
        }
    }

    private var retry: some View {
        VStack(spacing: 8) {
            Text(saved.failedPage == 1 ? "Couldn’t load saved stories." : "Couldn’t load more saved stories.")
                .foregroundStyle(.secondary)
            Button("Try Again") {
                Task {
                    if saved.failedPage == 1 {
                        try? await saved.load()
                    } else {
                        try? await saved.more(saved.items.last)
                    }
                }
            }
            .disabled(saved.isLoading || saved.isLoadingMore)
        }
        .frame(maxWidth: .infinity).padding()
    }
}
