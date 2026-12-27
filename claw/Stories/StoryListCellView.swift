import Foundation
import SwiftUI

@MainActor
public class ObservableActiveSheet: ObservableObject {
    @Published var sheet: ActiveSheet? = nil {
        didSet {
            if sheet != nil {
                presentationID = UUID()
            }
        }
    }

    // A repeated route is a new navigation request, even when its URL is unchanged.
    @Published private(set) var presentationID = UUID()
}

struct StoryListCellView: View {
    var story: NewestStory
    @EnvironmentObject private var session: LobstersSession
    @Environment(Settings.self) var settings
    @Environment(\.storySelection) private var storySelection
    @Environment(\.highlightsStorySelection) private var highlightsStorySelection
    @Environment(\.profileSheetNavigation) private var profileSheetNavigation
    
    @State var activeSheet: ActiveSheet?
    @State var backgroundColorState = Color(UIColor.systemBackground)
    
    @State var navigationLinkActive = false

    private var isSelected: Bool {
        highlightsStorySelection && storySelection?.wrappedValue?.short_id == story.short_id
    }
    
    var body: some View {
        ZStack {
            if storySelection == nil && profileSheetNavigation == nil {
                NavigationLink(
                    destination: StoryView(story),
                    isActive: $navigationLinkActive,
                    label: { EmptyView() }
                )
            }
            StoryCell(story: story, isSaved: session.isSaved(story) == true)
                .padding([.horizontal]).padding([.vertical], settings.layout > .compact ? 8.0 : 4.0)
                .background {
                    if isSelected {
                        RoundedRectangle(cornerRadius: 12)
                            .fill(Color.accentColor.opacity(0.15))
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                    } else if storySelection == nil {
                        backgroundColorState
                    }
                }
                .contentShape(Rectangle())
                .sheet(item: $activeSheet) { item in
                    switch item {
                    case .share(let url):
                        ShareSheet(activityItems: [url])
                    default:
                        Text("\(activeSheet.debugDescription)")
                    }
                }
        }
        .accessibilityIdentifier("story-row-\(story.short_id)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .storyActions(story) { shareMenu }
        .task(id: session.mergedBookmarksChangedAt) {
            await session.refreshMergedBookmarks(for: story)
        }
        .onTapGesture(count: 1, perform: {
            if let profileSheetNavigation {
                profileSheetNavigation.open(.story(story))
                return
            }
            if let storySelection {
                storySelection.wrappedValue = story
                return
            }
            withAnimation(.easeIn) {
                backgroundColorState = Color(UIColor.systemGray4)
                withAnimation(.easeOut) {
                    backgroundColorState = Color(UIColor.systemBackground)
                    navigationLinkActive = true
                }
            }
        })
    }

    @ViewBuilder
    private var shareMenu: some View {
        if story.url.isEmpty {
            Button {
                activeSheet = .share(URL(string: story.short_id_url)!)
            } label: {
                Label("Share", systemImage: "square.and.arrow.up")
            }
        } else {
            Menu {
                Button("Lobsters URL", systemImage: "book") {
                    activeSheet = .share(URL(string: story.short_id_url)!)
                }
                Button("Story URL", systemImage: "link") {
                    activeSheet = .share(URL(string: story.url)!)
                }
                Button("Story Cache URL", systemImage: "archivebox") {
                    activeSheet = .share(URL(string: "https://archive.md/\(story.url)")!)
                }
            } label: {
                Label("Share", systemImage: "square.and.arrow.up.on.square")
            }
        }
    }
}
