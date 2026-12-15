//
//  URLView.swift
//  claw
//
//  Created by Zachary Gorak on 9/13/20.
//

import SwiftUI
import SwiftData
import SimpleCommon
import SafariServices

struct URLView: View {
    var link: HTMLLink
    var pageURL: URL? = nil
    @Environment(Settings.self) private var settings
    @Environment(\.openURL) private var openURL
    @EnvironmentObject var urlToOpen: ObservableURL
    @EnvironmentObject var observableSheet: ObservableActiveSheet
    
    @AppStorage(LinkPeekPreference.defaultsKey) private var linkPeekEnabled = true
    @GestureState private var touching = false

    var body: some View {
        if !linkPeekEnabled, let url = resolvedURL {
            // Let SwiftUI lift the visible card, not the transparent preview interaction.
            card.contextMenu {
                ShareLink("Share Link", item: url)
                if LobstersLink(url: url) != nil {
                    Button("Open in Browser", systemImage: "safari") {
                        openInBrowser(url)
                    }
                }
            }
        } else {
            card
        }
    }

    private func openInBrowser(_ url: URL) {
        if settings.browser == .inAppSafari {
            urlToOpen.url = url
        } else {
            UIApplication.shared.open(url)
        }
    }

    private var card: some View {
        Button {
            guard let url = fixedUpUrl else {
                observableSheet.sheet = .error(URLError(.badURL))
                return
            }
            openURL(url)
        } label: {
            VStack(alignment: .leading) {
                if link.text != link.url {
                    Text("\(link.text)")
                        .font(style: .footnote)
                        .bold()
                        .foregroundColor(Color.primary)
                }
                Text("\(fixedUpUrl?.absoluteString ?? link.url)")
                    .font(style: .caption)
                    .foregroundColor(Color.primary)
            }
            .padding()
            .contentShape(Rectangle())
            .overlay {
                if linkPeekEnabled, let url = resolvedURL {
                    LinkMenu(url: url, settings: settings, openURL: openURL) {
                        openInBrowser(url)
                    }
                    .accessibilityHidden(true)
                }
            }
        }
        .buttonStyle(LinkCardButtonStyle(touching: touching))
        // Track touch-down while UIKit decides whether to present a preview.
        .simultaneousGesture(LongPressGesture().updating($touching) { down, state, _ in
            state = down
        })
        .accessibilityIdentifier("link-card-\(link.url)")
    }

    private var resolvedURL: URL? {
        guard let url = fixedUpUrl else { return nil }
        return URL(string: url.relativeString,
                   relativeTo: pageURL ?? APIConfiguration.shared.baseURL)?.absoluteURL
    }

    var fixedUpUrl: URL? {
        guard let url = URL(string: link.url) else {
            return nil
        }
        if url.scheme != nil || link.url.hasPrefix("/") || link.url.hasPrefix("#") {
            return url
        }

        var comps = URLComponents(url: url, resolvingAgainstBaseURL: true)
        comps?.scheme = "https"
        return comps?.url
    }
}

private struct LinkCardButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let touching: Bool

    func makeBody(configuration: Configuration) -> some View {
        let pressed = touching || configuration.isPressed
        let shape = RoundedRectangle(cornerRadius: 8)
        configuration.label
            .background(Color.primary.opacity(pressed ? 0.12 : 0))
            .background(.thinMaterial)
            .overlay(shape.stroke(Color(uiColor: .opaqueSeparator), lineWidth: 2))
            .clipShape(shape)
            .scaleEffect(pressed && !reduceMotion ? 0.97 : 1)
            .animation(.easeOut(duration: 0.12), value: pressed)
    }
}

extension EnvironmentValues {
    @Entry var isLinkPreview = false
}

@Observable
private final class PreviewState {
    var isPreview = true
}

private struct NativeLinkPreview: View {
    let link: LobstersLink
    let state: PreviewState
    @Environment(Settings.self) private var settings
    @EnvironmentObject private var session: LobstersSession
    @StateObject private var sheet = ObservableActiveSheet()
    @StateObject private var browser = ObservableURL()

    var body: some View {
        SimplePanel {
            switch link {
            case .story(let id, let url), .comment(let id, let url):
                StoryView(id, commentsURL: url)
            case .user(let username):
                UserView(username)
            }
        }
        .modifier(LinkPresentation(settings: settings, lobstersSession: session,
                                   observableSheet: sheet, urlToOpen: browser))
        .environment(\.isLinkPreview, state.isPreview)
    }
}

// SwiftUI's contextMenu preview has no commit callback. UIKit can expand the
// loaded controller in place when the user taps the preview.
private struct LinkMenu: UIViewControllerRepresentable {
    let url: URL
    let settings: Settings
    let openURL: OpenURLAction
    let openInBrowser: () -> Void
    @Environment(\.modelContext) private var modelContext
    @EnvironmentObject private var sceneDelegate: ClawSceneDelegate
    @EnvironmentObject private var store: StoreKitModel
    @EnvironmentObject private var session: LobstersSession

    func makeUIViewController(context: Context) -> Controller {
        Controller()
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.menu = self
    }

    private func preview(state: PreviewState) -> UIViewController? {
        if let link = LobstersLink(url: url) {
            return UIHostingController(rootView: NativeLinkPreview(link: link, state: state)
                .environment(settings)
                .environmentObject(sceneDelegate)
                .environmentObject(store)
                .environmentObject(session)
                .modelContainer(modelContext.container))
        }
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil else {
            return nil
        }
        let configuration = SFSafariViewController.Configuration()
        configuration.entersReaderIfAvailable = settings.readerModeEnabled
        let safari = SFSafariViewController(url: url, configuration: configuration)
        safari.dismissButtonStyle = .close
        return safari
    }

    final class Controller: UIViewController, UIContextMenuInteractionDelegate {
        var menu: LinkMenu?
        private var previewState = PreviewState()

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .clear
            view.addInteraction(UIContextMenuInteraction(delegate: self))
        }

        func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                    configurationForMenuAtLocation location: CGPoint) -> UIContextMenuConfiguration? {
            guard let menu else { return nil }
            let state = PreviewState()
            previewState = state
            return UIContextMenuConfiguration(previewProvider: {
                menu.preview(state: state)
            }) { [weak self] _ in
                var actions = [UIAction(title: String(localized: "Share Link"),
                                        image: UIImage(systemName: "square.and.arrow.up")) { [weak self] _ in
                    guard let self else { return }
                    let share = UIActivityViewController(activityItems: [menu.url], applicationActivities: nil)
                    share.popoverPresentationController?.sourceView = view
                    share.popoverPresentationController?.sourceRect = view.bounds
                    present(share, animated: true)
                }]
                if LobstersLink(url: menu.url) != nil {
                    actions.append(UIAction(title: String(localized: "Open in Browser"),
                                            image: UIImage(systemName: "safari")) { _ in
                        menu.openInBrowser()
                    })
                }
                return UIMenu(children: actions)
            }
        }

        func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                    willPerformPreviewActionForMenuWith configuration: UIContextMenuConfiguration,
                                    animator: UIContextMenuInteractionCommitAnimating) {
            guard let preview = animator.previewViewController, let menu else { return }
            if preview is SFSafariViewController, menu.settings.browser != .inAppSafari {
                animator.addCompletion { menu.openURL(menu.url) }
                return
            }
            animator.preferredCommitStyle = .pop
            animator.addCompletion { [weak self, previewState] in
                previewState.isPreview = false
                guard let self else { return }
                menu.sceneDelegate.presentLinkPreview(preview, from: self)
            }
        }
    }
}

struct URLView_Previews: PreviewProvider {
    static var previews: some View {
        Group {
            URLView(link: HTMLLink(text: "zac.gorak.us", url: "https://zac.gorak.us"))
                .padding()
            URLView(link: HTMLLink(text: "zac.gorak.us", url: "//zac.gorak.us"))
                .padding()
            URLView(link: HTMLLink(text: "https://zac.gorak.us", url: "https://zac.gorak.us"))
                .padding()
            Group {
                URLView(link: HTMLLink(text: "zac.gorak.us", url: "https://zac.gorak.us"))
                    .padding()
            }
            .background(Color(UIColor.systemBackground))
            .environment(\.colorScheme, .dark)
        }
        .previewLayout(.sizeThatFits)
        .modelContainer(PersistenceControllerV2.preview.container)
        .environment(SettingsV2())
        .environmentObject(ObservableURL())
    }
}
