import SwiftUI

import SimpleCommon

struct TagView: View {
    let tag: String

    private var tint: Color {
        switch tag {
        case "ask", "show", "announce", "interview":
            .red
        case "video", "audio", "pdf", "slides", "transcript":
            .blue
        case "meta":
            .gray
        default:
            .yellow
        }
    }

    var body: some View {
        SGNavigationLink(
            destination: TagStoryView(tags: [tag]),
            presentation: .button,
            route: .tag(tag)
        ) {
            Text(tag)
                .font(style: .footnote)
                .foregroundStyle(Color(uiColor: .label).opacity(0.9))
                .lineLimit(1)
        }
        .buttonStyle(.bordered)
        .buttonBorderShape(.roundedRectangle(radius: 8))
        .controlSize(.small)
        .tint(tint)
        .fixedSize(horizontal: true, vertical: false)
    }
}

// TODO: generate tag list
// /tags.json
// /t/<tag>.json

struct TagList: View {
    let storyID: String
    let tags: [String]
    
    @State private var scrollViewSize: CGSize = .zero
    @State private var contentSize: CGSize = .zero
    
    private let scrollPadding = 3.0
    
    var body: some View {
        ScrollView(shouldScroll ? .horizontal : [], showsIndicators: false) {
            HStack(spacing: 2) {
                ForEach(tags, id: \.self) { tag in
                    TagView(tag: tag)
                        .accessibilityIdentifier("story-tag-\(storyID)-\(tag)")
                }
            }
            .readSize($contentSize)
            .padding(.horizontal, shouldScroll ? scrollPadding : 0)
        }
        .readSize($scrollViewSize)
        .frame(height: contentSize.height)
        .mask {
            if shouldScroll {
                GeometryReader { reader in
                    let gradientSize = scrollPadding / max(10, reader.size.width)
                    LinearGradient(
                        stops: [
                            .init(color: .black.opacity(0.0), location: 0.0),
                            .init(color: .black, location: gradientSize),
                            .init(color: .black, location: 1.0 - gradientSize),
                            .init(color: .black.opacity(0.0), location: 1.0),
                        ],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                }
            } else {
                Color.black
            }
        }
    }
    
    private var shouldScroll: Bool {
        scrollViewSize.width <= contentSize.width
    }
}

/// See https://stackoverflow.com/a/69781817
struct SizeReaderModifier: ViewModifier  {
    @Binding var size: CGSize
    
    func body(content: Content) -> some View {
        content.background(
            GeometryReader { geometry -> Color in
                DispatchQueue.main.async {
                    size = geometry.size
                }
                return Color.clear
            }
        )
    }
}

extension View {
    func readSize(_ size: Binding<CGSize>) -> some View {
        self.modifier(SizeReaderModifier(size: size))
    }
}

struct TagView_Previews: PreviewProvider {
    static var previews: some View {
        Group {
            TagView(tag: "ios")
                .padding()
            TagList(storyID: "preview", tags: ["programming", "philosophy", "video", "ask", "meta"])
                .frame(width: 200, alignment: .leading)
                .padding()
            ZStack {
                TagList(storyID: "preview", tags: ["show", "ios", "video", "ask", "meta"])
            }
            .padding()
            .background(Color(UIColor.systemBackground))
            .environment(\.colorScheme, .dark)
        }
        .previewLayout(.sizeThatFits)
        .modelContainer(PersistenceControllerV2.preview.container)
        .environment(SettingsV2())
    }
}
