//
//  LobstersAvatarLoader.swift
//  claw
//

import UIKit

@MainActor
final class LobstersAvatarLoader {
    private struct CacheKey: Hashable {
        let origin: String
        let username: String
    }

    struct Avatar {
        let url: URL
        let image: UIImage
    }

    private let pageLoader: LobstersPageLoader
    private var cache = [CacheKey: Avatar]()
    private var pending = [CacheKey: Task<Avatar?, Error>]()
    private var missing = Set<CacheKey>()

    init(pageLoader: LobstersPageLoader = .shared) {
        self.pageLoader = pageLoader
    }

    func avatar(for username: String) async throws -> Avatar? {
        let profileURL = APIConfiguration.shared.userPageURL(username: username)
        let key = CacheKey(
            origin: Self.origin(of: profileURL),
            username: username
        )
        if let cached = cache[key] {
            return cached
        }
        if missing.contains(key) { return nil }
        if let task = pending[key] { return try await task.value }
        let task = Task { try await fetchAvatar(profileURL: profileURL) }
        pending[key] = task
        defer { pending[key] = nil }
        let avatar = try await task.value
        if let avatar { cache[key] = avatar } else { missing.insert(key) }
        return avatar
    }

    private func fetchAvatar(profileURL: URL) async throws -> Avatar? {
        let page = try await pageLoader.load(profileURL)
        guard let avatarURL = try await Task.detached(priority: .utility, operation: {
            try LobstersHTMLParser.avatarURL(from: page.html, pageURL: profileURL)
        }).value else {
            return nil
        }

        let data = try await pageLoader.data(from: avatarURL)
        guard let image = UIImage(data: data) else {
            return nil
        }
        let avatar = Avatar(url: avatarURL, image: makeTabBarAvatar(from: image))
        return avatar
    }

    private static func origin(of url: URL) -> String {
        var components = URLComponents()
        components.scheme = url.scheme?.lowercased()
        components.host = url.host?.lowercased()
        components.port = url.port
        return components.string ?? url.absoluteString
    }

    private func makeTabBarAvatar(from image: UIImage) -> UIImage {
        let size = CGSize(width: 27, height: 27)
        let bounds = CGRect(origin: .zero, size: size)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { _ in
            UIBezierPath(ovalIn: bounds).addClip()
            image.draw(in: bounds)

            // Tab items extract the image, so draw the border into the bitmap.
            let border = UIBezierPath(ovalIn: bounds.insetBy(dx: 0.5, dy: 0.5))
            border.lineWidth = 1
            UIColor(white: 0.5, alpha: 0.6).setStroke()
            border.stroke()
        }.withRenderingMode(.alwaysOriginal)
    }
}
