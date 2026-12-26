import SwiftUI
import BetterSafariView

private struct UserAvatarSourcePreferenceKey: PreferenceKey {
    static var defaultValue: Anchor<CGRect>?

    static func reduce(
        value: inout Anchor<CGRect>?,
        nextValue: () -> Anchor<CGRect>?
    ) {
        value = nextValue() ?? value
    }
}

struct UserView: View {
    @State var user: NewestUser?
    @StateObject private var userFetcher: UserFetcher
    @StateObject private var stories: UserStoryFetcher
    @StateObject private var comments: UserCommentFetcher
    @State private var activity: UserActivity = .stories
    @State private var profileLoadFailed = false
    var username: String?
    @Environment(\.didReselect) var didReselect
    @Environment(\.dismiss) private var dismiss
    @State private var error: Error?
    @State private var avatarScrollOffset: CGFloat = 0
    @State private var avatarRestingFrame: CGRect?
    @State private var titleAvatarFrame: CGRect?
    
    @Environment(Settings.self) var settings
    @EnvironmentObject var urlToOpen: ObservableURL
    @EnvironmentObject private var session: LobstersSession

    private enum Layout {
        static let profileAvatarSize: CGFloat = 100
        static let profileAvatarPadding: CGFloat = 16
        static let titleAvatarSize: CGFloat = 28
        static let titleAvatarSpacing: CGFloat = 8
    }
    
    init(_ user: NewestUser) {
        self._userFetcher = StateObject(wrappedValue: UserFetcher(user.username))
        self._stories = StateObject(wrappedValue: UserStoryFetcher(username: user.username))
        self._comments = StateObject(wrappedValue: UserCommentFetcher(username: user.username))
        self.user = user
        self.username = user.username
    }
    
    init(_ username: String) {
        self.username = username
        self._userFetcher = StateObject(wrappedValue: UserFetcher(username))
        self._stories = StateObject(wrappedValue: UserStoryFetcher(username: username))
        self._comments = StateObject(wrappedValue: UserCommentFetcher(username: username))
    }
    
    var body: some View {
        ScrollViewReader { proxy in
            profile.onChange(of: activity) {
                if activity == .saved {
                    withAnimation { proxy.scrollTo("user-activity-picker", anchor: .top) }
                }
            }
        }
    }

    private var profile: some View {
        let saved = session.savedStories(forProfile: username)
        // Signing out can remove the selected segment while the profile stays open.
        let selection: Binding<UserActivity> = activity == .saved && saved == nil ? .constant(.stories) : $activity
        return ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if let user = self.user {
                    HStack {
                        Spacer()
                        Color.clear
                            .frame(
                                width: Layout.profileAvatarSize,
                                height: Layout.profileAvatarSize
                            )
                            .onGeometryChange(for: CGRect.self) { geometry in
                                geometry.frame(in: .global)
                                    .offsetBy(dx: 0, dy: max(avatarScrollOffset, 0))
                            } action: { frame in
                                // The sheet may finish presenting after scrolling starts.
                                // Recover the resting frame instead of requiring a sample at the top.
                                avatarRestingFrame = frame
                            }
                            .anchorPreference(
                                key: UserAvatarSourcePreferenceKey.self,
                                value: .bounds
                            ) { $0 }
                            .accessibilityHidden(true)
                        Spacer()
                    }
                    .padding(.vertical, Layout.profileAvatarPadding)

                    UserProfileDetailsView(user: user)
                } else if profileLoadFailed {
                    VStack(spacing: 8) {
                        Text("Profile could not be loaded").foregroundStyle(.secondary)
                        Button("Try Again") { Task { await loadProfile() } }
                    }
                    .frame(maxWidth: .infinity).padding()
                } else {
                    UserProfilePlaceholder(
                        avatarSize: Layout.profileAvatarSize,
                        avatarPadding: Layout.profileAvatarPadding
                    )
                }

                Picker("Activity", selection: selection) {
                    Text("Stories").tag(UserActivity.stories)
                    Text("Comments").tag(UserActivity.comments)
                    if saved != nil {
                        Text("Saved").tag(UserActivity.saved)
                    }
                }
                .pickerStyle(.segmented)
                .padding()
                .accessibilityIdentifier("user-activity-picker")
                .id("user-activity-picker")

                UserActivityView(stories: stories, comments: comments, saved: saved,
                                 activity: selection.wrappedValue, error: $error)

            }
        }
        .clawSwipeActionsContainer()
        .onChange(of: saved?.username) {
            if activity == .saved { activity = .stories }
        }
        .accessibilityIdentifier("user-profile-scroll")
        .onScrollGeometryChange(for: CGFloat.self, of: { geometry in
            geometry.contentOffset.y + geometry.contentInsets.top
        }) { _, offset in
            avatarScrollOffset = offset
        }
        .navigationBarTitle(self.username ?? "")
        .navigationBarTitleDisplayMode(.inline)
        .modifier(UserProfileNavigationBar())
        .toolbar {
            if let username {
                ToolbarItem(placement: .topBarTrailing) {
                    UserProfileActionsMenu(username: username)
                }
            }
            // Keep one title view in place while the profile content loads.
            ToolbarItem(placement: .principal) {
                HStack(spacing: 0) {
                    Color.clear
                        .frame(
                            width: Layout.titleAvatarSize,
                            height: Layout.titleAvatarSize
                        )
                        .onGeometryChange(for: CGRect.self) { geometry in
                            geometry.frame(in: .global)
                        } action: { frame in
                            titleAvatarFrame = frame
                        }
                        .padding(.trailing, Layout.titleAvatarSpacing)
                        .frame(
                            width: (Layout.titleAvatarSize + Layout.titleAvatarSpacing)
                                * avatarTitleProgress,
                            alignment: .trailing
                        )
                        .accessibilityHidden(true)

                    Text(self.username ?? "")
                        .font(style: .headline)
                        .lineLimit(1)
                        .accessibilityIdentifier("user-profile-name")
                }
                // Match the title group to the avatar's absolute coordinates,
                // including when UIKit mirrors the surrounding navigation bar.
                .environment(\.layoutDirection, .leftToRight)
            }
        }
        .overlayPreferenceValue(UserAvatarSourcePreferenceKey.self) { sourceAnchor in
            if let user = self.user {
                UserAvatarPortal(
                    user: user,
                    sourceAnchor: sourceAnchor,
                    destinationFrame: titleAvatarFrame,
                    progress: avatarCollapseProgress,
                    horizontalProgress: avatarHorizontalProgress,
                    scrollOffset: avatarScrollOffset
                )
                .environment(\.layoutDirection, .leftToRight)
            }
        }
        .onReceive(didReselect) { _ in
            DispatchQueue.main.async {
                dismiss()
            }
        }
        .task {
            guard user?.profile == nil else { return }
            await loadProfile()
        }
        .task(id: activity) {
            do {
                switch activity {
                case .stories: try await stories.loadIfEmpty()
                case .comments: try await comments.loadIfEmpty()
                case .saved: try? await saved?.loadIfEmpty()
                }
            } catch is CancellationError {
                return
            } catch {
                self.error = error
            }
        }
        .refreshable {
            // The refresh control can disappear as the profile changes height.
            // Keep the requested activity refresh alive through that transition.
            await Task {
                do {
                    switch activity {
                    case .stories: try await stories.reload()
                    case .comments: try await comments.reload()
                    case .saved: try? await saved?.reload()
                    }
                } catch is CancellationError {
                    return
                } catch {
                    self.error = error
                }
                await loadProfile()
            }.value
        }
        .errorAlert(error: $error)
        // this is necessary until multiple sheets can be displayed at one time. See #22
        .safariView(item: $urlToOpen.url, content: { url in
            SafariView(
                url: url,
                configuration: SafariView.Configuration(
                    entersReaderIfAvailable: settings.readerModeEnabled,
                    barCollapsingEnabled: true
                )
            ).preferredControlAccentColor(settings.accentColor).dismissButtonStyle(.close)
        })
    }

    private func loadProfile() async {
        profileLoadFailed = false
        do {
            user = try await userFetcher.load()
        } catch is CancellationError {
            return
        } catch {
            profileLoadFailed = true
            self.error = error
        }
    }

    private var avatarCollapseProgress: CGFloat {
        guard let avatarRestingFrame, let titleAvatarFrame else {
            return 0
        }

        let collapseDistance = max(
            avatarRestingFrame.midY - titleAvatarFrame.midY,
            1
        )
        return min(max(avatarScrollOffset / collapseDistance, 0), 1)
    }

    private var avatarHorizontalProgress: CGFloat {
        // Make room beside the username before the avatar reaches the bar.
        min(avatarCollapseProgress * 3, 1)
    }

    private var avatarTitleProgress: CGFloat {
        guard let avatarRestingFrame, let titleAvatarFrame else {
            return 0
        }

        let verticalTravel = avatarRestingFrame.minY - titleAvatarFrame.minY
        let distanceIntoBar = verticalTravel * avatarCollapseProgress
            - Layout.profileAvatarPadding
        // Keep the username centered until the avatar crosses the header padding
        // into the bar, then make room before it reaches the other controls.
        return min(max(distanceIntoBar / (Layout.titleAvatarSize / 2), 0), 1)
    }
}

private struct UserProfileNavigationBar: ViewModifier {
    func body(content: Content) -> some View {
        if #available(iOS 27.0, *) {
            // The avatar animates into the title, so its destination must stay
            // visible when Duo presents the other controls in a vertical bar.
            content.toolbarMinimizationBehavior(.never, for: .navigationBar)
        } else {
            content
        }
    }
}

private struct UserProfileActionsMenu: View {
    let username: String
    @EnvironmentObject private var session: LobstersSession
    @State private var signOutError: String?

    var body: some View {
        Menu {
            ShareLink(item: APIConfiguration.shared.userPageURL(username: username)) {
                Label("Share Profile", systemImage: "square.and.arrow.up")
            }
            .accessibilityIdentifier("user-profile-share")
            if session.username?.caseInsensitiveCompare(username) == .orderedSame {
                Divider()
                Button("Sign Out", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) {
                    Task {
                        await session.signOut()
                        signOutError = session.errorMessage
                        session.errorMessage = nil
                    }
                }
                .disabled(session.activeAction != nil)
                .accessibilityIdentifier("user-profile-sign-out")
            }
        } label: {
            Label("Profile Actions", systemImage: "ellipsis")
        }
        .labelStyle(.iconOnly)
        .tint(.primary)
        .accessibilityIdentifier("user-profile-actions")
        .alert("Lobsters Error", isPresented: Binding(
            get: { signOutError != nil },
            set: { if !$0 { signOutError = nil } }
        )) {
            Button("OK", role: .cancel) { signOutError = nil }
        } message: {
            Text(signOutError ?? "")
        }
    }
}

private struct UserAvatarPortal: View {
    let user: NewestUser
    let sourceAnchor: Anchor<CGRect>?
    let destinationFrame: CGRect?
    let progress: CGFloat
    let horizontalProgress: CGFloat
    let scrollOffset: CGFloat

    var body: some View {
        GeometryReader { geometry in
            if let frame = avatarFrame(in: geometry) {
                UserAvatarLoader(user: user, size: frame.width)
                    .position(x: frame.midX, y: frame.midY)
                    .accessibilityIdentifier("user-profile-avatar")
            }
        }
        .allowsHitTesting(false)
    }

    private func avatarFrame(in geometry: GeometryProxy) -> CGRect? {
        // Interpolate from the header's resting position. The anchor already
        // moves with scrolling, so using it directly moves the avatar twice.
        let source = sourceAnchor.map {
            geometry[$0].offsetBy(dx: 0, dy: max(scrollOffset, 0))
        }
        let destination = destinationFrame.map { frame in
            let globalFrame = geometry.frame(in: .global)
            return frame.offsetBy(
                dx: -globalFrame.minX,
                dy: -globalFrame.minY
            )
        }

        if let source, let destination {
            return interpolatedFrame(
                from: source,
                to: destination,
                progress: progress
            )
        }

        // LazyVStack eventually removes the source marker. Once collapsed,
        // the toolbar destination must keep the shared avatar alive by itself.
        return source ?? destination
    }

    private func interpolatedFrame(
        from source: CGRect,
        to destination: CGRect,
        progress: CGFloat
    ) -> CGRect {
        let progress = min(max(progress, 0), 1)
        let width = source.width + ((destination.width - source.width) * progress)
        let height = source.height + ((destination.height - source.height) * progress)
        // Align the edge nearest the username early. Interpolating centers lets
        // the still-large avatar cover the text as it enters the navigation bar.
        let trailingEdge = source.maxX
            + ((destination.maxX - source.maxX) * horizontalProgress)
        let x = trailingEdge - width

        return CGRect(
            x: x,
            y: source.midY + ((destination.midY - source.midY) * progress) - height / 2,
            width: width,
            height: height
        )
    }
}

struct UserView_Previews: PreviewProvider {
    static var previews: some View {
        Group {
            UserView(.placeholder)
        }
        .previewLayout(.sizeThatFits)
        .modelContainer(PersistenceControllerV2.preview.container)
        .environment(SettingsV2())
        .environmentObject(ObservableURL())
        .environmentObject(LobstersSession())
    }
}
