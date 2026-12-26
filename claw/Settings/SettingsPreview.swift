import SwiftUI

/// Settings samples never navigate, fetch content, or change account state.
struct SettingsPreviewCard<Content: View, CardShape: InsettableShape>: View {
    let content: Content
    let shape: CardShape

    init(shape: CardShape = RoundedRectangle(cornerRadius: 16), @ViewBuilder content: () -> Content) {
        self.shape = shape
        self.content = content()
    }

    var body: some View {
        content
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .systemBackground))
            .clipShape(shape)
            .overlay {
                shape
                    .strokeBorder(Color(uiColor: .separator), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
    }
}

struct SettingsPreviewTitle: View {
    var body: some View {
        Text("Preview")
            .font(style: .footnote)
            .foregroundStyle(.secondary)
    }
}

enum SettingsPreviewSamples {
    static let stories: [NewestStory] = {
        let titles = ["A story worth sharing", "Small details make a better reader", "Something new to discover"]
        return titles.enumerated().map { index, title in
            var story = NewestStory.placeholder
            story.short_id = "settings-preview-\(index)"
            story.short_id_url = "https://example.com/stories/\(index)"
            story.title = title
            story.url = "https://example.com"
            story.submitter_user = "lobster"
            story.score = 42
            return story
        }
    }()
}

struct SettingsStoryPreviewRow: View {
    let story: NewestStory
    let identifier: String
    var isPlaceholder = true
    @Environment(Settings.self) private var settings

    var body: some View {
        StoryCell(story: story)
            .padding(.horizontal)
            .padding(.vertical, settings.layout > .compact ? 8 : 4)
            .redacted(reason: isPlaceholder ? .placeholder : [])
            .disabled(isPlaceholder)
            .allowsHitTesting(false)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(Text(verbatim: story.title))
            .accessibilityIdentifier(identifier)
    }
}

struct SettingsCommentPreviewRow: View {
    let indentLevel: Int
    let commentDepth: Int
    let identifier: String

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                HStack {
                    Text("lobster")
                        .accessibilityIdentifier(identifier)
                    Spacer()
                    Text("\(Image(systemName: "arrow.up")) 3")
                }
                .foregroundStyle(.gray)
                .redacted(reason: .placeholder)
                Image(systemName: "chevron.down")
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
            }
            .font(style: .body)
            .padding(.leading)
            .padding(.vertical)
            Text("There’s always something interesting in the comments.")
                .font(style: .body)
                .redacted(reason: .placeholder)
                .padding([.leading, .bottom])
                .accessibilityIdentifier("\(identifier)-body")
            Divider().padding(.leading)
        }
        .padding(.leading, CGFloat(indentLevel) * 20)
        .padding(.trailing, 16 + CGFloat(indentLevel) * 4)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(uiColor: .systemBackground))
        .overlay(alignment: .leading) {
            CommentIndentGuides(indentLevel: indentLevel, rootDepth: commentDepth - indentLevel)
        }
    }
}

struct SettingsCommentColorPreview: View {
    @Environment(Settings.self) private var settings

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(0..<8) { depth in
                    SettingsCommentPreviewRow(indentLevel: min(depth, 2), commentDepth: depth,
                        identifier: "color-preview-comment-\(depth)")
                }
            }
        }
        .scrollIndicators(.hidden)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Comment color preview")
        .accessibilityValue(settings.commentColorScheme.name)
        .accessibilityIdentifier("comment-color-preview")
    }
}
