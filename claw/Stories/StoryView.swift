import SwiftUI
import SwiftData

import BetterSafariView
import SimpleCommon

private struct StoryVerticalBarKey: UITraitBridgedEnvironmentKey {
    static let defaultValue = false

    static func read(from traitCollection: UITraitCollection) -> Bool {
        if #available(iOS 27.1, *) {
            return traitCollection.verticalBarEdge != .unspecified
        }
        return false
    }

    static func write(to mutableTraits: inout any UIMutableTraits, value: Bool) {
        // The system owns this read-only trait; SwiftUI only consumes it.
    }
}

private extension EnvironmentValues {
    var storyUsesVerticalBar: Bool { self[StoryVerticalBarKey.self] }
}

struct StoryView: View {
    @EnvironmentObject private var storeModel: StoreKitModel
    @EnvironmentObject private var lobstersSession: LobstersSession
    var short_id: String
    var from_newest: NewestStory?
    var commentsURL: URL?
    @Environment(\.didReselect) var didReselect
    @Environment(\.dismiss) private var dismiss
    @StateObject var story = StoryFetcher()
    @Environment(\.openURL) private var openURL
    @Environment(\.isLinkPreview) private var isLinkPreview
    @Environment(\.storyUsesVerticalBar) private var storyUsesVerticalBar
    @State private var showsAllComments = false

    private var focusedCommentID: String? {
        showsAllComments ? nil : LobstersLink.commentID(in: commentsURL)
    }

    private var resolvedStoryID: String { story.story?.short_id ?? short_id }
    private var resolvedStoryURL: URL? {
        story.story.flatMap { URL(string: $0.comments_url) } ?? commentsURL
    }
    
    init(_ short_id: String, commentsURL: URL? = nil) {
        self.short_id = short_id
        self.commentsURL = commentsURL
    }
    
    init(_ story: NewestStory) {
        self.from_newest = story
        self.short_id = story.short_id
        self.commentsURL = URL(string: story.comments_url)
    }
    
    var title: String {
        if let story = self.story.story{
            if story.comment_count_is_unavailable == true { return String(localized: "Comments") }
            if story.comment_count == 1 {
                return "1 comment"
            }
            return "\(story.comment_count) comments"
        }
        if let story = from_newest {
            if story.comment_count_is_unavailable == true { return String(localized: "Comments") }
            if story.comment_count == 1 {
                return "1 comment"
            }
            return "\(story.comment_count) comments"
        }
        return short_id
    }
    
    // https://stackoverflow.com/questions/58093295/swiftui-avoid-recreating-rerendering-view-in-tabview-with-mkmapviewuiviewrepre
    // this webview is recreated everytime a settings changes and is slow af
        
    @State var activeSheet: ActiveSheet?
    
    @Environment(Settings.self) var settings
    
    @Query(ViewedItem.fetchAllDescriptor) var viewedItems: [ViewedItem]
    
    @Environment(\.modelContext) private var modelContext
    
    @State private var isScrolledFromTop = false
    @State private var isVoting = false
    @State private var presentedError: Error?
    @State private var activeCommentActionID: String?
    @State private var commentComposer: CommentComposerMode?
    @State private var commentDraft: String?
    @State private var commentPendingDeletion: Comment?
    
    @EnvironmentObject var urlToOpen: ObservableURL
    @EnvironmentObject var observableSheet: ObservableActiveSheet

    var body: some View {
        ScrollViewReader { scrollReader in
            
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    if focusedCommentID != nil {
                        Button("View all comments") {
                            showsAllComments = true
                            scrollReader.scrollTo(0, anchor: .top)
                        }
                        .padding()
                        .id(0)
                    } else {
                        if let story = story.story {
                            StoryHeaderView<Story>(
                                story: story,
                                isUpvoted: canVote ? story.user_upvoted : nil,
                                isVoting: isVoting,
                                voteAction: {
                                    toggleStoryVote(currentState: story.user_upvoted)
                                }
                            )
                            .storyActions(story, isHeader: true, allowsAccountActions: allowsAccountActions, isVoting: isVoting,
                                voteAction: { toggleStoryVote(currentState: story.user_upvoted) }) {
                                    StoryShareMenu(story: story)
                                }
                            .task(id: lobstersSession.mergedBookmarksChangedAt) {
                                guard !isLinkPreview else { return }
                                await lobstersSession.refreshMergedBookmarks(for: story)
                            }
                            .id(0)
                            .environmentObject(urlToOpen)
                            .environmentObject(observableSheet)
                        }
                        else if let story = from_newest  {
                            StoryHeaderView<NewestStory>(story: story).id(0).environmentObject(urlToOpen)
                                .environmentObject(observableSheet)
                                .contextMenu { StoryShareMenu(story: story) }
                        } else if story.loadFailed {
                            ContentUnavailableView("Story Unavailable", systemImage: "exclamationmark.triangle")
                        } else {
                            StoryHeaderView<NewestStory>(story: NewestStory.placeholder).id(0).redacted(reason: .placeholder).allowsHitTesting(false)
                        }
                        Divider()
                    }
                    if canAddComment {
                        Button {
                            commentDraft = nil
                            commentComposer = .new
                        } label: {
                            Label("Add Comment", systemImage: "square.and.pencil")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        .padding()
                    }
                    if let my_story = story.story {
                        if my_story.comments_unavailable == true {
                            Text("Comments are unavailable for this story.")
                                .foregroundStyle(.secondary)
                                .padding()
                                .accessibilityIdentifier("story-comments-unavailable")
                        } else if !my_story.comments.isEmpty || focusedCommentID != nil {
                            commentsView(my_story)
                        } else {
                            HStack {
                                Spacer()
                                Text("No comments").foregroundColor(.gray)
                                Spacer()
                            }.padding()
                        }
                    } else if story.loadFailed {
                        if focusedCommentID != nil {
                            ContentUnavailableView("Story Unavailable", systemImage: "exclamationmark.triangle")
                        }
                        Button("Retry") { Task { await loadStory() } }
                            .frame(maxWidth: .infinity)
                            .padding()
                    } else if let story = self.from_newest {
                        if story.comment_count_is_unavailable == true {
                            ProgressView().frame(maxWidth: .infinity).padding()
                        } else if story.comment_count > 0 {
                            LazyVStack(alignment: .leading) {
                                ForEach(1..<(story.comment_count+1)) { count in
                                    VStack(alignment: .leading) {
                                        HStack(alignment: .center) {
                                            SGNavigationLink(destination: UserView(story.submitter_user), presentation: .inline, route: .user(story.submitter_user)) {
                                                Text(String(repeating: " ", count: 8)).foregroundColor(.gray)
                                            }
                                            Spacer()
                                            Text("\(Image(systemName: "arrow.up")) \(count)").foregroundColor(.gray)
                                        }
                                        Text(String(repeating: " ", count: 96))
                                        if count < story.comment_count {
                                            Divider()
                                        }
                                    }.redacted(reason: .placeholder).disabled(true)
                                }
                            }
                            .padding()
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("Loading comments")
                            .accessibilityIdentifier("story-comments-loading")
                        } else {
                            HStack {
                                Spacer()
                                Text("No comments").foregroundColor(.gray)
                                Spacer()
                            }.padding()
                        }
                    } else {
                        HStack {
                            Spacer()
                            ProgressView().progressViewStyle(CircularProgressViewStyle())
                            Spacer()
                        }.padding()
                    }
                }
            }
            .clawSwipeActionsContainer()
            .onScrollGeometryChange(for: Bool.self) { geometry in
                geometry.contentOffset.y + geometry.contentInsets.top > 0
            } action: { _, isScrolled in
                isScrolledFromTop = isScrolled
            }
            .navigationBarTitle(self.title, displayMode: .inline)
            .toolbar {
                if storyUsesVerticalBar && !isLinkPreview {
                    ToolbarItem(placement: .topBarTrailing) {
                        if let story = story.story {
                            StoryShareMenu(story: story, systemImage: "square.and.arrow.up")
                                .accessibilityIdentifier("story-share-\(short_id)")
                                .tint(.primary)
                        } else if let story = from_newest {
                            StoryShareMenu(story: story, systemImage: "square.and.arrow.up")
                                .accessibilityIdentifier("story-share-\(short_id)")
                                .tint(.primary)
                        }
                    }
                }
            }
            .onReceive(didReselect) { _ in
                DispatchQueue.main.async {
                    if isScrolledFromTop {
                        withAnimation {
                            scrollReader.scrollTo(0)
                        }
                    } else {
                        dismiss()
                    }
                }
            }
            .task(id: isLinkPreview) {
                story.setPreviewing(isLinkPreview)
                self.story.short_id = self.short_id
                self.story.pageURL = self.commentsURL
                await loadStory(onlyIfEmpty: true)
            }
            .task(id: isLinkPreview ? nil : story.story?.short_id) {
                guard !isLinkPreview, let loadedStory = story.story else { return }
                let contains = viewedItems.contains { element in
                    element.short_id == loadedStory.short_id && element.isStory
                }
                if !contains {
                    let newViewedItem = ViewedItem(short_id: loadedStory.short_id, isStory: true, isComment: false)
                    modelContext.insert(newViewedItem)
                }
            }
            .refreshable {
                // SwiftUI can cancel the refresh action as cached content is
                // republished. Let the load finish so refreshes and errors arrive.
                await Task { await loadStory() }.value
            }
        } // scrollviewreader
        .environment(\.openURL, OpenURLAction { url in
            let base = resolvedStoryURL ?? APIConfiguration.shared.storyURL(shortId: resolvedStoryID)
            let resolved = URL(string: url.relativeString, relativeTo: base)?.absoluteURL ?? url
            openURL(resolved)
            return .handled
        })
        .safariView(item: $urlToOpen.url,
        content:
        { url in
            SafariView(
                url: url,
                configuration: SafariView.Configuration(
                    entersReaderIfAvailable: settings.readerModeEnabled,
                    barCollapsingEnabled: true
                )
            )
            .preferredControlAccentColor(settings.accentColor)
            .dismissButtonStyle(.close)
        })
        .errorAlert(
            error: $presentedError,
            message: presentedError is StoryLoadFailure ? nil : "Please try again. If this issue persists please contact support.",
            diagnosticDetails: (presentedError as? StoryLoadFailure)?.report
        )
        .sheet(item: $commentComposer) { mode in
            makeCommentComposer(mode)
        }
        .confirmationDialog(
            "Delete this comment?",
            isPresented: Binding(
                get: { commentPendingDeletion != nil },
                set: { if !$0 { commentPendingDeletion = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("Delete Comment", role: .destructive) {
                if let comment = commentPendingDeletion {
                    deleteComment(comment)
                }
            }
            Button("Cancel", role: .cancel) {
                commentPendingDeletion = nil
            }
        } message: {
            Text("This uses the delete control on the Lobsters webpage.")
        }
    }

    @ViewBuilder
    private func commentsView(_ my_story: Story) -> some View {
        let roots = my_story.sorted_comments
        let focused = focusedCommentID.flatMap { id in
            roots.lazy.compactMap { $0.find(id) }.first
        }
        if focusedCommentID != nil && focused == nil {
            ContentUnavailableView("Comment unavailable", systemImage: "bubble.left",
                                   description: Text("This comment could not be found in the discussion."))
        } else {
            commentHierarchy(my_story, roots: focused.map { [$0.thread] } ?? roots,
                highlightedCommentID: focusedCommentID, rootDepth: focused?.depth ?? 0)
        }
    }

    private func commentHierarchy(_ my_story: Story, roots: [CommentStructure],
                                  highlightedCommentID: String? = nil, rootDepth: Int = 0) -> some View {
        HierarchyList(data: roots, header: { comment in
            HStack(alignment: .center, spacing: 8) {
                if !comment.commenting_user.isEmpty {
                    SGNavigationLink(destination: UserView(comment.commenting_user), presentation: .inline, route: .user(comment.commenting_user)) {
                        Text(comment.commenting_user)
                            .foregroundColor(comment.usernameColor(isAuthor:
                                my_story.submitter_user == comment.commenting_user && my_story.user_is_author))
                            .strikethrough(comment.user_is_inactive == true)
                            .accessibilityValue(comment.user_is_inactive == true
                                ? Text("Inactive user")
                                : (comment.user_is_new == true ? Text("New user") : Text("")))
                            .lineLimit(1)
                    }
                    .accessibilityIdentifier("comment-author-\(comment.id)")
                    if comment.isOriginalPoster(storySubmitter: my_story.submitter_user) {
                        Text("OP", comment: "Badge identifying the user who submitted the story.")
                            .font(style: .caption2)
                            .bold()
                            .foregroundStyle(Color.blue)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 2)
                            .background(Color.blue.opacity(0.12), in: RoundedRectangle(cornerRadius: 4))
                            .fixedSize()
                            .accessibilityLabel("Original poster")
                    }
                    if let date = comment.displayDate {
                        Text(date, format: .relative(presentation: .numeric, unitsStyle: .narrow))
                            .font(style: .caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer()
                commentVoteButton(comment)
            }
            .font(style: .subheadline)
        }, rowContent: { comment, composer in
            VStack(alignment: .leading, spacing: 8.0) {
                let html = HTMLView(html: comment.comment, pageURL: resolvedStoryURL, allowsTextSelection: false)
                html
                    .accessibilityIdentifier("comment-body-\(comment.id)")
                ForEach(html.links, id: \.self) { link in
                    URLView(link: link, pageURL: resolvedStoryURL)
                        .environmentObject(urlToOpen)
                }
                if canInteract {
                    commentActions(comment, composer: composer)
                }
            }
        }, highlightedCommentID: highlightedCommentID, rootDepth: rootDepth,
            composerContent: canInteract ? { mode in makeCommentComposer(mode) } : nil,
            willPresentComposer: { commentDraft = nil },
            continuationContent: makeCommentThread,
            swipeActionEnabled: { action, comment in
                guard allowsAccountActions, lobstersSession.activeAction == nil, activeCommentActionID == nil else { return false }
                switch action {
                case .vote: return !lobstersSession.isAuthenticated || (canInteract && comment.can_vote == true)
                case .reply: return !lobstersSession.isAuthenticated || (canInteract && comment.can_reply == true)
                default: return false
                }
            }, performSwipeAction: { action, comment in
                if action == .vote { toggleCommentVote(comment) }
            })
        .padding(.bottom)
    }

    private func makeCommentThread(_ commentID: String) -> AnyView {
        AnyView(StoryCommentThreadView(story: story, commentID: commentID) { currentStory, thread, depth in
            commentHierarchy(currentStory, roots: [thread], rootDepth: depth)
        })
    }

    private var allowsAccountActions: Bool {
        !isLinkPreview && !story.showingPreviewContent
    }

    private var canVote: Bool {
        allowsAccountActions && storeModel.owned && lobstersSession.isAuthenticated
    }

    private func makeCommentComposer(_ mode: CommentComposerMode) -> CommentComposerView {
        CommentComposerView(mode: mode, storyID: resolvedStoryID, commentsURL: resolvedStoryURL,
            draft: $commentDraft,
            didSubmit: { try? await story.load() })
    }

    private var canInteract: Bool {
        canVote
    }

    private var canAddComment: Bool {
        canInteract && story.story?.can_comment == true
    }

    private func commentVoteButton(_ comment: Comment) -> some View {
        StoryCommentVoteButton(comment: comment, canVote: canVote,
            activeCommentActionID: $activeCommentActionID) {
                toggleCommentVote(comment)
            }
    }

    private func commentActions(_ comment: Comment, composer: Binding<CommentComposerMode?>) -> some View {
        StoryCommentActions(comment: comment, composer: composer, draft: $commentDraft,
            pendingDeletion: $commentPendingDeletion)
    }

    private func toggleStoryVote(currentState: Bool) {
        guard canVote, !isVoting else {
            return
        }

        let desiredState = !currentState
        setOptimisticStoryVote(desiredState)
        isVoting = true
        Task {
            defer {
                isVoting = false
            }
            do {
                try await lobstersSession.setStoryUpvoted(
                    desiredState,
                    shortID: resolvedStoryID,
                    commentsURL: resolvedStoryURL
                )
            } catch is CancellationError {
                setOptimisticStoryVote(currentState)
                return
            } catch {
                setOptimisticStoryVote(currentState)
                presentedError = error
            }
        }
    }

    private func toggleCommentVote(_ comment: Comment) {
        guard canVote, comment.can_vote == true, activeCommentActionID == nil else {
            return
        }
        let currentState = comment.user_upvoted == true
        let desiredState = !currentState
        setOptimisticCommentVote(comment.short_id, upvoted: desiredState)
        activeCommentActionID = comment.short_id
        Task {
            defer { activeCommentActionID = nil }
            do {
                try await lobstersSession.setCommentUpvoted(
                    desiredState,
                    commentID: comment.short_id,
                    storyID: resolvedStoryID,
                    commentsURL: resolvedStoryURL
                )
            } catch is CancellationError {
                setOptimisticCommentVote(comment.short_id, upvoted: currentState)
                return
            } catch {
                setOptimisticCommentVote(comment.short_id, upvoted: currentState)
                presentedError = error
            }
        }
    }

    private func setOptimisticStoryVote(_ upvoted: Bool) {
        guard var updatedStory = story.story,
              updatedStory.user_upvoted != upvoted else {
            return
        }
        if updatedStory.score_is_hidden != true {
            updatedStory.score += upvoted ? 1 : -1
        }
        updatedStory.user_upvoted = upvoted
        story.story = updatedStory
    }

    private func setOptimisticCommentVote(_ commentID: String, upvoted: Bool) {
        guard var updatedStory = story.story,
              let index = updatedStory.comments.firstIndex(where: {
                  $0.short_id == commentID
              }),
              updatedStory.comments[index].user_upvoted != upvoted else {
            return
        }
        if updatedStory.comments[index].score_is_hidden != true {
            updatedStory.comments[index].score += upvoted ? 1 : -1
        }
        updatedStory.comments[index].user_upvoted = upvoted
        story.story = updatedStory
    }

    private func loadStory(onlyIfEmpty: Bool = false) async {
        do {
            if onlyIfEmpty {
                try await story.loadIfEmpty()
            } else {
                try await story.load()
            }
        } catch is CancellationError {
            return
        } catch let error as URLError where error.code == .cancelled {
            return
        } catch {
            guard !Task.isCancelled else { return }
            if !isLinkPreview { presentedError = story.loadFailure ?? error }
            return
        }
        // Parsing can retain a readable story while marking its comments unavailable.
        if !isLinkPreview, !Task.isCancelled, let failure = story.loadFailure {
            presentedError = failure
        }
    }

    private func deleteComment(_ comment: Comment) {
        activeCommentActionID = comment.short_id
        commentPendingDeletion = nil
        Task {
            defer { activeCommentActionID = nil }
            do {
                try await lobstersSession.deleteComment(
                    commentID: comment.short_id,
                    storyID: resolvedStoryID,
                    commentsURL: resolvedStoryURL
                )
                try await story.load()
            } catch is CancellationError {
                return
            } catch {
                presentedError = error
            }
        }
    }
}

/// The navigation path retains this view, so observe the story and resolve the
/// subtree by ID each time its comments change instead of retaining a snapshot.
private struct StoryCommentThreadView<Content: View>: View {
    @ObservedObject var story: StoryFetcher
    let commentID: String
    let content: (Story, CommentStructure, Int) -> Content

    var body: some View {
        ScrollView {
            if let currentStory = story.story,
               let parent = currentStory.sorted_comments.lazy.compactMap({ $0.find(commentID) }).first {
                content(currentStory, parent.thread, parent.depth)
            } else {
                ContentUnavailableView("Comment unavailable", systemImage: "bubble.left",
                    description: Text("This comment could not be found in the discussion."))
            }
        }
        .clawSwipeActionsContainer()
        .navigationTitle("Thread")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// Controls in retained destinations read bindings and session changes directly.
private struct StoryCommentVoteButton: View {
    @EnvironmentObject private var lobstersSession: LobstersSession
    let comment: Comment
    let canVote: Bool
    @Binding var activeCommentActionID: String?
    let action: () -> Void

    var body: some View {
        if canVote && lobstersSession.isAuthenticated && comment.can_vote == true {
            Button(action: action) {
                if activeCommentActionID == comment.short_id {
                    ProgressView()
                } else {
                    Label(comment.displayedScore, systemImage: "arrow.up")
                        .foregroundStyle(comment.user_upvoted == true ? Color.accentColor : Color.gray)
                }
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("comment-vote-\(comment.short_id)")
            .disabled(activeCommentActionID != nil || lobstersSession.activeAction != nil)
            .accessibilityLabel(comment.user_upvoted == true ? "Remove comment upvote" : "Upvote comment")
        } else {
            Text("\(Image(systemName: "arrow.up")) \(comment.displayedScore)")
                .foregroundColor(.gray)
        }
    }
}

private struct StoryCommentActions: View {
    @EnvironmentObject private var lobstersSession: LobstersSession
    let comment: Comment
    @Binding var composer: CommentComposerMode?
    @Binding var draft: String?
    @Binding var pendingDeletion: Comment?

    var body: some View {
        HStack(spacing: 16) {
            if comment.can_reply == true {
                Button("Reply") {
                    draft = nil
                    composer = .reply(comment)
                }
            }
            if comment.can_edit == true {
                Button("Edit") {
                    draft = nil
                    composer = .edit(comment)
                }
            }
            if comment.can_delete == true {
                Button("Delete", role: .destructive) {
                    pendingDeletion = comment
                }
            }
        }
        .font(.caption)
        .disabled(lobstersSession.activeAction != nil)
    }
}
