import SwiftUI

struct StoryShareMenu<T: GenericStory>: View {
    let story: T
    var systemImage: String? = nil
    @EnvironmentObject private var observableSheet: ObservableActiveSheet

    var body: some View {
        if story.url.isEmpty {
            Button {
                share(story.short_id_url)
            } label: {
                Label("Share", systemImage: systemImage ?? "square.and.arrow.up")
            }
        } else {
            Menu {
                Button("Lobsters URL", systemImage: "book") {
                    share(story.short_id_url)
                }
                Button("Story URL", systemImage: "link") {
                    share(story.url)
                }
                Button("Story Cache URL", systemImage: "archivebox") {
                    share("https://archive.md/\(story.url)")
                }
            } label: {
                Label("Share", systemImage: systemImage ?? "square.and.arrow.up.on.square")
            }
        }
    }

    private func share(_ value: String) {
        guard let url = URL(string: value) else { return }
        observableSheet.sheet = .share(url)
    }
}
