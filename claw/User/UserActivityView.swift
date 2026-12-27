import SwiftUI

enum UserActivity: Hashable {
    case stories, comments, saved
}

struct UserActivityView: View {
    @ObservedObject var stories: UserStoryFetcher
    @ObservedObject var comments: UserCommentFetcher
    @EnvironmentObject private var session: LobstersSession
    let saved: SavedStoriesFetcher?
    let activity: UserActivity
    @Binding var error: Error?

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 0) {
            switch activity {
            case .stories:
                if stories.items.isEmpty {
                    if !stories.hasAttemptedLoad || stories.isLoading {
                        ProgressView().frame(maxWidth: .infinity).padding()
                    } else if stories.loadFailed {
                        retry { try await stories.reload() }
                    } else {
                        empty("No submitted stories", systemImage: "newspaper")
                    }
                } else {
                    ForEach(stories.items) { story in
                        VStack(spacing: 0) {
                            StoryListCellView(story: story)
                                .task {
                                    do { try await stories.more(story) }
                                    catch is CancellationError { return }
                                    catch { self.error = error }
                                }
                            Divider().padding(.leading)
                        }
                    }
                }
                if stories.isLoadingMore {
                    ProgressView().frame(maxWidth: .infinity).padding()
                }
            case .comments:
                Text("Comments from recent threads")
                    .font(style: .subheadline).foregroundStyle(.secondary)
                    .padding(.horizontal).padding(.bottom, 12)
                if comments.items.isEmpty {
                    if !comments.hasAttemptedLoad || comments.isLoading {
                        ProgressView().frame(maxWidth: .infinity).padding()
                    } else if comments.loadFailed {
                        retry { try await comments.reload() }
                    } else {
                        empty("No posted comments", systemImage: "bubble.left.and.bubble.right")
                    }
                } else {
                    ForEach(comments.items) { comment in
                        UserCommentRow(comment: comment)
                    }
                }
            case .saved:
                if let saved {
                    SavedStoriesView(saved: saved)
                        .id(ObjectIdentifier(saved))
                }
            }
        }
        .onChange(of: session.username) { stories.clearConfirmedInteractions() }
    }

    private func empty(_ title: LocalizedStringKey, systemImage: String) -> some View {
        Label(title, systemImage: systemImage)
            .foregroundStyle(.secondary).frame(maxWidth: .infinity).padding()
    }

    private func retry(_ action: @escaping () async throws -> Void) -> some View {
        VStack(spacing: 8) {
            Text("Activity could not be loaded").foregroundStyle(.secondary)
            Button("Try Again") {
                Task {
                    do { try await action() }
                    catch is CancellationError { return }
                    catch { self.error = error }
                }
            }
        }
        .frame(maxWidth: .infinity).padding()
    }
}

private struct UserCommentRow: View {
    let comment: UserComment

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 10) {
                SGNavigationLink(destination: StoryView(comment.id, commentsURL: comment.url),
                                 presentation: .button, route: .discussion(id: comment.id, url: comment.url)) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(comment.storyTitle).font(style: .headline)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right").font(style: .caption)
                    }
                    .foregroundStyle(Color.accentColor)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("profile-comment-\(comment.id)")
                if let date = comment.date {
                    Text(date, format: .relative(presentation: .numeric))
                        .font(style: .caption).foregroundStyle(.secondary)
                }
                let html = HTMLView(html: comment.html, pageURL: comment.storyURL)
                html
                ForEach(html.links, id: \.self) { link in
                    URLView(link: link, pageURL: comment.storyURL)
                }
                SGNavigationLink(destination: StoryView(comment.id, commentsURL: comment.url),
                                 presentation: .button, route: .discussion(id: comment.id, url: comment.url)) {
                    Text("View discussion").font(style: .subheadline)
                }
            }
            .padding()
            Divider().padding(.leading)
        }
    }
}
