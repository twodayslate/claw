//
//  StoryCell.swift
//  claw
//
//  Created by Zachary Gorak on 9/11/20.
//

import SwiftUI
import SwiftData

struct StoryCell: View {
    @Environment(Settings.self) var settings
    @Environment(\.storySelection) private var storySelection
    @Environment(\.highlightsStorySelection) private var highlightsStorySelection
    
    var story: NewestStory
    var isSaved = false
    
    @Query(ViewedItem.fetchAllDescriptor) var viewedItems: [ViewedItem]
    
    var body: some View {
        let contains = viewedItems.contains { element in
            element.short_id == story.short_id && element.isStory
        }
        let isSelected = highlightsStorySelection && storySelection?.wrappedValue?.short_id == story.short_id
        ZStack(alignment: .trailing) {
            Spacer(minLength: 0)// ensure full width
            if !story.url.isEmpty {
                // make chevron bold like navigationlink
                Text("\(Image(systemName: "chevron.right"))").bold().foregroundColor(Color(UIColor.systemGray3))
            }
            HStack(alignment: .center, spacing: 16.0) {
                if settings.layout > .comfortable {
                    VStack(alignment: .center) {
                        Text("\(Image(systemName: "arrowtriangle.up.fill"))").foregroundColor(Color(UIColor.systemGray3))
                        Text(story.displayedScore).foregroundColor(.gray)
                    }
                }
                
                VStack(alignment: .leading) {
                    Text(story.title)
                        .font(style: .headline)
                        .foregroundColor(isSelected ? .primary : Color.accentColor
                        .opacity(contains ? 0.69 : 1.0))
                    if settings.layout > .compact {
                        Text(URL(string: story.url)?.host ?? "")
                            .font(style: .callout)
                            .foregroundColor(Color.secondary)
                    }
                    if settings.layout > .compact {
                        TagList(storyID: story.short_id, tags: story.tags)
                    }
                    HStack {
                        if !story.submitter_user.isEmpty {
                            SGNavigationLink(destination: UserView(story.submitter_user), presentation: .inline, route: .user(story.submitter_user)) {
                                Text("via ").foregroundColor(Color.secondary) +
                                Text(story.submitter_user)
                                    .foregroundColor(story.user_is_author == true ? .blue : .gray) +
                                Text(" " +
                                     story.time_ago).foregroundColor(Color.secondary)
                            }
                            .font(style: .subheadline)
                        } else if !story.time_ago.isEmpty {
                            Text(story.time_ago).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if isSaved {
                            Image(systemName: "bookmark.fill")
                                .font(.caption)
                                .foregroundStyle(Color.accentColor)
                                .accessibilityLabel("Saved")
                        }
                        Group {
                            if let storySelection {
                                Button {
                                    storySelection.wrappedValue = story
                                } label: {
                                    commentCount
                                }
                                .buttonStyle(.plain)
                            } else {
                                SGNavigationLink(destination: StoryView(story), presentation: .inline, route: .story(story)) {
                                    commentCount
                                }
                            }
                        }
                        .fixedSize()
                        .font(style: .subheadline)
                    }
                }
            }
        }.opacity(contains ? 0.9 : 1.0)
    }

    private var commentCount: some View {
        Group {
            if story.comment_count_is_unavailable == true {
                Text("Comments")
            } else if story.comment_count == 1 {
                Text("1 comment")
            } else {
                Text("\(story.comment_count) comments")
            }
        }
        .foregroundStyle(.secondary)
    }
}

struct StoryCell_Previews: PreviewProvider {
    static var previews: some View {
        Group {
            StoryCell(story: NewestStory(short_id: "", short_id_url: "", created_at: "2020-09-17T08:35:19.000-05:00", title: "A title here", url: "https://zac.gorak.us/story", score: 45, flags: 1, comment_count: 4, description: "A description", comments_url: "https://lobste.rs/c/asdf", submitter_user: "placeholder", user_is_author: false, tags: ["ios", "programming"]))
        }
        .previewLayout(.sizeThatFits)
        .modelContainer(PersistenceControllerV2.preview.container)
        .environment(SettingsV2())
        .environmentObject(ObservableURL())
    }
}
