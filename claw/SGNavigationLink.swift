// https://stackoverflow.com/a/57869749/193772
import SwiftUI

// Note: chevron appears in lists
struct SGNavigationLink<Content, Destination>: View where Destination: View, Content: View {
    enum Presentation {
        case row
        case inline
        case button
    }

    private let destination: Destination
    private let presentation: Presentation
    private let route: StoryLinkDestination?
    private let content: () -> Content

    @State private var isLinkActive = false
    @Environment(\.storyDetailPush) private var storyDetailPush
    @Environment(\.storyTagNavigation) private var storyTagNavigation
    @Environment(\.userProfileNavigation) private var userProfileNavigation
    @Environment(\.profileSheetNavigation) private var profileSheetNavigation

    init(
        destination: Destination,
        presentation: Presentation = .row,
        route: StoryLinkDestination? = nil,
        @ViewBuilder content: @escaping () -> Content
    ) {
        self.destination = destination
        self.presentation = presentation
        self.route = route
        self.content = content
    }

    var body: some View {
        switch presentation {
        case .button:
            Button(action: activate, label: content)
                .background { hiddenLink.buttonStyle(.plain) }
        case .row, .inline:
            ZStack(alignment: .leading) {
                if presentation == .row {
                    // Expand the link across the cell and show the list chevron.
                    NavigationLink(destination: destination, isActive: $isLinkActive) {
                        Color.clear
                    }
                } else {
                    hiddenLink
                }
                content()
            }
            .onTapGesture(perform: activate)
        }
    }

    private var hiddenLink: some View {
        NavigationLink(destination: destination, isActive: $isLinkActive) {
            EmptyView()
        }
        .hidden()
    }

    private func activate() {
        if let route {
            if case .user(let username) = route {
                if let userProfileNavigation {
                    userProfileNavigation.open(username)
                    return
                }
            } else if let profileSheetNavigation {
                profileSheetNavigation.open(route)
                return
            }
            if case .tag(let tag) = route, let storyTagNavigation {
                storyTagNavigation.open(tag)
                return
            }
        }
        if let storyDetailPush {
            storyDetailPush(AnyView(destination))
        } else {
            isLinkActive = true
        }
    }
}

struct SGNavigationLink_Previews: PreviewProvider {
    static var previews: some View {
        Group {
            NavigationView {
                List {
                    SGNavigationLink(destination: Text("Hello World")) {
                        Text("Button with Chevron")
                    }
                }
            }
            NavigationView {
                List {
                    SGNavigationLink(destination: Text("Hello World"), presentation: .inline) {
                        Text("Button without Chevron")
                    }
                }
            }
        }
        .previewLayout(.sizeThatFits)
    }
}
