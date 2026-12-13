import Foundation
import Combine

@MainActor
final class UserFetcher: ObservableObject {
    let username: String
    private let pageLoader: LobstersPageLoader

    init(_ username: String, pageLoader: LobstersPageLoader = .shared) {
        self.username = username
        self.pageLoader = pageLoader
    }
    
    func load() async throws -> NewestUser {
        let url = APIConfiguration.shared.userURL(username: self.username)

        let data = try await pageLoader.data(from: url)
        var user = try JSONDecoder().decode(NewestUser.self, from: data)
        let pageURL = APIConfiguration.shared.userPageURL(username: username)
        let page = try await pageLoader.load(pageURL)
        user.profile = try await Task.detached(priority: .userInitiated) {
            try UserProfileParser.parse(page.html, pageURL: pageURL)
        }.value
        user.homepage = user.profile?.homepage ?? user.homepage
        return user
    }
}
