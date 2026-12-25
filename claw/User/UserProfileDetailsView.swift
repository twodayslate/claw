import SwiftUI

struct UserProfileDetailsView: View {
    let user: NewestUser
    @Environment(Settings.self) private var settings
    @EnvironmentObject private var urlToOpen: ObservableURL

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top, spacing: 16) {
                if let karma = user.karma { statistic("Karma", count: karma) }
                if let count = user.profile?.storyCount { statistic("Stories", count: count) }
                if let count = user.profile?.commentCount { statistic("Comments", count: count) }
            }
            .padding()
            Divider().padding(.leading)

            if let status = user.profile?.status, !status.isEmpty {
                UserProfileRow("Status") { Text(status) }
            }
            if let joined = joinedDate {
                UserProfileRow("Joined") {
                    Text(joined, format: .dateTime.month(.wide).day().year())
                    if let inviter = user.invited_by_user, !inviter.isEmpty {
                        SGNavigationLink(destination: UserView(inviter), presentation: .button, route: .user(inviter)) {
                            Text("Invited by \(inviter)")
                                .foregroundStyle(Color.accentColor)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            if let tag = user.profile?.mostCommonTag, !tag.isEmpty {
                UserProfileRow("Most common tag") {
                    SGNavigationLink(destination: TagStoryView(tags: [tag]), presentation: .inline, route: .tag(tag)) {
                        Text(tag).foregroundStyle(Color.accentColor)
                    }
                    .accessibilityIdentifier("profile-tag-\(tag)")
                }
            }
            if let hats = user.profile?.hats, !hats.isEmpty {
                UserProfileRow("Hats") {
                    ForEach(hats) { hat in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            if let url = hat.url {
                                Button { open(url) } label: {
                                    Label(hat.name, systemImage: "graduationcap")
                                        .foregroundStyle(Color.accentColor)
                                }
                                .buttonStyle(.plain)
                            } else {
                                Label(hat.name, systemImage: "graduationcap")
                            }
                            if hat.isDoffed {
                                Text("Doffed").font(style: .caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            if let homepage = user.homepage, let url = URL(string: homepage), url.scheme != nil {
                link("Homepage", value: homepage, url: url)
            }
            if let username = user.github_username, !username.isEmpty,
               let url = URL(string: "https://github.com/\(username)") {
                link("GitHub", value: username, url: url)
            }
            if let url = user.profile?.mastodonURL, let name = user.profile?.mastodonUsername {
                link("Mastodon", value: name, url: url)
            }
            if let username = user.twitter_username, !username.isEmpty,
               let url = URL(string: "https://twitter.com/\(username)") {
                link("Twitter", value: "@\(username)", url: url)
            }
            if let signatures = user.keybase_signatures, !signatures.isEmpty {
                UserProfileRow("Keybase") {
                    ForEach(signatures) { signature in
                        HStack {
                            if let url = URL(string: "https://keybase.io/\(signature.kb_username)") {
                                Button("@\(signature.kb_username)") { open(url) }
                            }
                            if let url = URL(string: "https://keybase.io/\(signature.kb_username)/sigchain#\(signature.sig_hash)") {
                                Button { open(url) } label: {
                                    Image(systemName: "checkmark.shield.fill")
                                }
                                .accessibilityLabel("View Keybase verification")
                            }
                        }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.accentColor)
                    }
                }
            }
            if !user.about.isEmpty {
                UserProfileRow("About") {
                    HTMLView(html: user.about, pageURL: APIConfiguration.shared.userPageURL(username: user.username))
                }
            }
        }
    }

    private var joinedDate: Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: user.created_at) ?? ISO8601DateFormatter().date(from: user.created_at)
    }

    private func statistic(_ title: LocalizedStringKey, count: Int) -> some View {
        VStack(spacing: 4) {
            Text(count, format: .number).font(style: .title2).bold()
            Text(title).font(style: .subheadline).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    private func link(_ title: LocalizedStringKey, value: String, url: URL) -> some View {
        UserProfileRow(title) {
            Button { open(url) } label: {
                Text(value)
                    .foregroundStyle(Color.accentColor)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
    }

    private func open(_ url: URL) {
        if settings.browser == .inAppSafari, ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            urlToOpen.url = url
        } else {
            UIApplication.shared.open(url)
        }
    }
}

private struct UserProfileRow<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: Content

    init(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 8) {
                Text(title).font(style: .subheadline).bold().foregroundStyle(.secondary)
                content
            }
            .padding()
            Divider().padding(.leading)
        }
    }
}

struct UserProfilePlaceholder: View {
    let avatarSize: CGFloat
    let avatarPadding: CGFloat

    private static let placeholderUser = NewestUser(
        username: "username",
        created_at: "2020-01-01T00:00:00.000Z",
        is_admin: false,
        about: "",
        is_moderator: false,
        karma: 100,
        avatar_url: "",
        invited_by_user: nil,
        github_username: nil,
        twitter_username: nil,
        keybase_signatures: nil,
        profile: UserProfileDetails(
            status: "Active",
            storyCount: 10,
            commentCount: 100,
            mostCommonTag: "programming"
        )
    )

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Image(systemName: "person.circle.fill")
                .resizable()
                .frame(width: avatarSize, height: avatarSize)
                .overlay(
                    Circle().stroke(
                        Color(UIColor.separator),
                        lineWidth: max(1, avatarSize * 0.03)
                    )
                )
                .clipShape(Circle())
                .shadow(radius: avatarSize * 0.05)
                .frame(maxWidth: .infinity)
                .padding(.vertical, avatarPadding)

            UserProfileDetailsView(user: Self.placeholderUser)
            // Native text lets SwiftUI redact the About placeholder too.
            UserProfileRow("About") {
                Text(verbatim: "Profile information will appear here.")
                    .font(style: .body)
            }
        }
        .redacted(reason: .placeholder)
        .allowsHitTesting(false)
        .accessibilityRepresentation {
            Text("Loading profile")
        }
    }
}
