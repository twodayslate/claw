import UIKit

#if DEBUG
enum UITestLaunchConfiguration {
    static func seedInitialTab(
        arguments: [String] = ProcessInfo.processInfo.arguments,
        defaults: UserDefaults = .standard
    ) {
        guard arguments.contains("--claw-ui-testing") else { return }
        let key = "contentViewSelection"
        var launchDefaults = defaults.volatileDomain(forName: UserDefaults.argumentDomain)
        guard let initialTab = launchDefaults[key] as? String,
              TabSelection(rawValue: initialTab) != nil else { return }

        // A launch argument outranks persisted defaults for the entire process.
        // Consume this initial value so an AppStorage refresh cannot undo a
        // later tab selection while a discussion or profile is open.
        launchDefaults.removeValue(forKey: key)
        defaults.setVolatileDomain(launchDefaults, forName: UserDefaults.argumentDomain)
        defaults.set(initialTab, forKey: key)
    }
}
#endif

final class ClawAppDelegate: NSObject, UIApplicationDelegate {
    override init() {
        super.init()
        #if DEBUG
        UITestLaunchConfiguration.seedInitialTab()
        #endif
    }

    func application(
        _ application: UIApplication,
        configurationForConnecting connectingSceneSession: UISceneSession,
        options: UIScene.ConnectionOptions
    ) -> UISceneConfiguration {
        let configuration = UISceneConfiguration(
            name: nil,
            sessionRole: connectingSceneSession.role
        )
        if connectingSceneSession.role == .windowApplication {
            configuration.delegateClass = ClawSceneDelegate.self
        }
        return configuration
    }
}

@MainActor
final class ClawSceneDelegate: NSObject, UIWindowSceneDelegate, ObservableObject {
    @Published private(set) var pendingURL: URL?
    private weak var firstLinkPreview: UIViewController?

    func presentLinkPreview(_ preview: UIViewController, from source: UIViewController) {
        // Nested previews share the outermost presenter's dismissal boundary.
        if firstLinkPreview?.presentingViewController == nil {
            firstLinkPreview = preview
        }
        preview.modalPresentationStyle = .fullScreen
        source.present(preview, animated: false)
    }

    func scene(
        _ scene: UIScene,
        willConnectTo session: UISceneSession,
        options connectionOptions: UIScene.ConnectionOptions
    ) {
        receive(connectionOptions.urlContexts)
    }

    func scene(
        _ scene: UIScene,
        openURLContexts URLContexts: Set<UIOpenURLContext>
    ) {
        receive(URLContexts)
    }

    func consume(_ url: URL) {
        guard pendingURL == url else {
            return
        }
        pendingURL = nil
    }

    private func receive(_ contexts: Set<UIOpenURLContext>) {
        guard let url = contexts.first?.url else { return }
        guard let presenter = firstLinkPreview?.presentingViewController else {
            pendingURL = url
            return
        }
        firstLinkPreview = nil
        presenter.dismiss(animated: false) { [weak self] in
            self?.pendingURL = url
        }
    }
}
