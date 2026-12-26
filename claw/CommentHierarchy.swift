import SwiftUI

/// The visible discussion is a sequence of rows, not a tree of lazy containers.
/// Indentation is local to the page; discussion depth is retained for colors.
struct CommentThreadRow: Identifiable {
    let comment: Comment
    let continuation: CommentStructure?
    let indentLevel: Int
    let commentDepth: Int
    var continuesThread: Bool { continuation != nil }
    var id: String { comment.id }
}

struct CommentExpansionState {
    private(set) var collapsedIDs: Set<String> = []

    subscript(expanded id: String) -> Bool {
        get { !collapsedIDs.contains(id) }
        set {
            if newValue { collapsedIDs.remove(id) }
            else { collapsedIDs.insert(id) }
        }
    }
}

enum CommentThreadLayout {
    static func maximumIndentLevel(width: CGFloat, minimumReadingWidth: CGFloat = 280) -> Int {
        // Each reply adds 20 points leading and 4 trailing, plus 32 at the root.
        // Always expose at least one reply so continuation pages make progress.
        max(1, Int((width - 32 - minimumReadingWidth) / 24))
    }

    static func rows(
        for roots: [CommentStructure],
        rootDepth: Int = 0,
        maximumIndentLevel: Int,
        collapsedIDs: Set<String> = []
    ) -> [CommentThreadRow] {
        var result: [CommentThreadRow] = []
        func append(_ nodes: [CommentStructure], indentLevel: Int) {
            for node in nodes {
                let expanded = !collapsedIDs.contains(node.id)
                let continues = expanded && !node.children.isEmpty && indentLevel >= maximumIndentLevel
                result.append(CommentThreadRow(comment: node.comment, continuation: continues ? node : nil,
                    indentLevel: indentLevel, commentDepth: rootDepth + indentLevel))
                if expanded && !continues {
                    append(node.children, indentLevel: indentLevel + 1)
                }
            }
        }
        append(roots, indentLevel: 0)
        return result
    }
}

public struct HierarchyList<RowContent, HeaderContent>: View where RowContent: View, HeaderContent: View {
    let data: [CommentStructure]
    let header: (Comment) -> HeaderContent
    let rowContent: (Comment, Binding<CommentComposerMode?>) -> RowContent
    var highlightedCommentID: String? = nil
    var rootDepth: Int = 0
    var composerContent: ((CommentComposerMode) -> CommentComposerView)? = nil
    var willPresentComposer: () -> Void = {}
    var continuationContent: ((String) -> AnyView)? = nil
    var swipeActionEnabled: (SwipeAction, Comment) -> Bool = { _, _ in false }
    var performSwipeAction: (SwipeAction, Comment) -> Void = { _, _ in }
    @State private var commentComposer: CommentComposerMode?
    @State private var sharedComment: Comment?
    @State private var expansion = CommentExpansionState()
    @State private var maximumIndentLevel = 3
    @ScaledMetric(relativeTo: .body) private var minimumReadingWidth: CGFloat = 280

    public var body: some View {
        let rows = CommentThreadLayout.rows(for: data, rootDepth: rootDepth,
            maximumIndentLevel: maximumIndentLevel, collapsedIDs: expansion.collapsedIDs)
        LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(rows) { row in
                CommentThreadRowView(row: row, header: header, rowContent: rowContent,
                    highlighted: row.id == highlightedCommentID,
                    isExpanded: $expansion[expanded: row.id], sharedComment: $sharedComment,
                    commentComposer: $commentComposer, composerContent: composerContent,
                    willPresentComposer: willPresentComposer, continuationContent: continuationContent,
                    swipeActionEnabled: swipeActionEnabled, performSwipeAction: performSwipeAction)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onGeometryChange(for: Int.self) { geometry in
            CommentThreadLayout.maximumIndentLevel(width: geometry.size.width,
                minimumReadingWidth: minimumReadingWidth)
        } action: { limit in
            maximumIndentLevel = limit
        }
        .sheet(item: $sharedComment) { comment in
            ShareSheet(activityItems: [URL(string: comment.short_id_url)!])
        }
        .sheet(item: $commentComposer) { mode in
            composerContent?(mode)
        }
    }
}

private struct CommentThreadView<RowContent, HeaderContent>: View where RowContent: View, HeaderContent: View {
    let parent: CommentStructure
    let parentDepth: Int
    let header: (Comment) -> HeaderContent
    let rowContent: (Comment, Binding<CommentComposerMode?>) -> RowContent
    var composerContent: ((CommentComposerMode) -> CommentComposerView)? = nil
    var willPresentComposer: () -> Void = {}
    let swipeActionEnabled: (SwipeAction, Comment) -> Bool
    let performSwipeAction: (SwipeAction, Comment) -> Void

    var body: some View {
        ScrollView {
            HierarchyList(data: [parent], header: header, rowContent: rowContent,
                rootDepth: parentDepth, composerContent: composerContent,
                willPresentComposer: willPresentComposer,
                swipeActionEnabled: swipeActionEnabled, performSwipeAction: performSwipeAction)
                .padding(.bottom)
        }
        .clawSwipeActionsContainer()
        .navigationTitle("Thread")
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct CommentThreadRowView<RowContent, HeaderContent>: View where RowContent: View, HeaderContent: View {
    let row: CommentThreadRow
    let header: (Comment) -> HeaderContent
    let rowContent: (Comment, Binding<CommentComposerMode?>) -> RowContent
    let highlighted: Bool
    @Binding var isExpanded: Bool
    @Binding var sharedComment: Comment?
    @Binding var commentComposer: CommentComposerMode?
    var composerContent: ((CommentComposerMode) -> CommentComposerView)?
    var willPresentComposer: () -> Void
    var continuationContent: ((String) -> AnyView)?
    let swipeActionEnabled: (SwipeAction, Comment) -> Bool
    let performSwipeAction: (SwipeAction, Comment) -> Void
    @Environment(Settings.self) private var settings

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if highlighted {
                Text("Linked comment")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding([.top, .leading])
            }
            HStack {
                header(row.comment).padding(.leading)
                Button(action: toggleExpanded) {
                    Image(systemName: "chevron.down")
                        .rotationEffect(isExpanded ? .zero : .degrees(-90))
                        .frame(minWidth: 32, minHeight: 44)
                }
                .accessibilityLabel(isExpanded ? Text("Collapse comment") : Text("Expand comment"))
                .accessibilityIdentifier("toggle-comment-\(row.id)")
            }
            .padding(.vertical, 2)
            if isExpanded {
                rowContent(row.comment, $commentComposer)
                    .padding([.leading, .bottom])
                if let parent = row.continuation {
                    SGNavigationLink(
                        destination: continuationContent?(parent.id) ?? AnyView(
                            CommentThreadView(parent: parent, parentDepth: row.commentDepth,
                                header: header, rowContent: rowContent, composerContent: composerContent,
                                willPresentComposer: willPresentComposer,
                                swipeActionEnabled: swipeActionEnabled, performSwipeAction: performSwipeAction)
                        ),
                        presentation: .button
                    ) {
                        ThreadContinuationLabel(commentCount: parent.descendantCount)
                    }
                    .buttonStyle(.bordered)
                    .buttonBorderShape(.roundedRectangle(radius: 12))
                    .tint(continuationColor)
                    .padding([.leading, .bottom])
                    .accessibilityHint("Opens the replies with less indentation")
                    .accessibilityIdentifier("continue-thread-\(row.id)")
                }
            }
            Divider().padding(.leading)
        }
        .padding(.leading, CGFloat(row.indentLevel) * 20)
        .padding(.trailing, 16 + CGFloat(row.indentLevel) * 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .systemBackground))
        .overlay(alignment: .leading) {
            CommentIndentGuides(indentLevel: row.indentLevel,
                rootDepth: row.commentDepth - row.indentLevel)
        }
        .contentShape(Rectangle())
        .contextMenu {
            if composerContent != nil, row.comment.can_reply == true {
                Button {
                    willPresentComposer()
                    commentComposer = .reply(row.comment)
                } label: {
                    Label("Reply", systemImage: "arrowshape.turn.up.left")
                }
            }
            Button {
                sharedComment = row.comment
            } label: {
                Label("Share", systemImage: "square.and.arrow.up")
            }
            Button(action: toggleExpanded) {
                Label(isExpanded ? "Collapse" : "Expand",
                    systemImage: isExpanded ? "rectangle.compress.vertical" : "rectangle.expand.vertical")
            }
        }
        .commentSwipeActions(row.comment, isExpanded: $isExpanded, sharedComment: $sharedComment,
            isEnabled: swipeActionEnabled, perform: { action, comment in
                if action == .reply {
                    willPresentComposer()
                    commentComposer = .reply(comment)
                } else {
                    performSwipeAction(action, comment)
                }
            })
        .onTapGesture(perform: toggleExpanded)
    }

    private func toggleExpanded() {
        withAnimation { isExpanded.toggle() }
    }

    private var continuationColor: Color {
        let colors = settings.commentColorScheme.colors
        // The next reply adds a guide at this comment's absolute depth.
        return colors.isEmpty ? .accentColor : colors[row.commentDepth % colors.count]
    }
}

private struct ThreadContinuationLabel: View {
    let commentCount: Int

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Continue thread")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.primary)
                Text("^[\(commentCount) more comment](inflect: true)",
                     comment: "Thread navigation subtitle. The number counts all hidden replies, excluding the visible parent comment.")
                    .font(.footnote)
                    .foregroundStyle(Color.secondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
            Image(systemName: "chevron.forward")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(Color.secondary)
                .accessibilityHidden(true)
        }
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .multilineTextAlignment(.leading)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Each row draws its ancestors' guides without measuring or wrapping descendants.
struct CommentIndentGuides: View {
    let indentLevel: Int
    let rootDepth: Int
    @Environment(Settings.self) private var settings

    var body: some View {
        let colors = settings.commentColorScheme.colors
        ZStack(alignment: .leading) {
            ForEach(0..<indentLevel, id: \.self) { level in
                Rectangle()
                    .fill(colors.isEmpty ? Color.accentColor : colors[(rootDepth + level) % colors.count])
                    .frame(width: 3)
                    .padding(.leading, 16 + CGFloat(level) * 20)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
