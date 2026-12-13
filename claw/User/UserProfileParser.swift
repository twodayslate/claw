import Foundation
import SwiftSoup

enum UserProfileParserError: LocalizedError {
    case missingProfile
    case invalidComments

    var errorDescription: String? {
        switch self {
        case .missingProfile: return "The Lobsters page did not contain a user profile."
        case .invalidComments: return "This user's recent comments could not be read."
        }
    }
}

enum UserProfileParser {
    static func parse(_ html: String, pageURL: URL) throws -> UserProfileDetails {
        let document = try SwiftSoup.parse(html, pageURL.absoluteString)
        guard let grid = try document.select(".profile dl").first() else {
            throw UserProfileParserError.missingProfile
        }
        var fields: [String: Element] = [:]
        for label in try grid.select("dt").array() {
            if let value = try label.nextElementSibling(), value.tagName() == "dd" {
                fields[try label.text().trimmingCharacters(in: CharacterSet(charactersIn: ":"))] = value
            }
        }
        func count(_ label: String) throws -> Int? {
            guard let link = try fields[label]?.select("a").first() else { return nil }
            return Int(try link.text().filter(\.isNumber))
        }
        let hats = try fields["Hats"]?.select("li").array().enumerated().compactMap { index, item -> UserHat? in
            guard let crown = try item.select(".hat .crown").first() else { return nil }
            let name = try crown.text()
            guard !name.isEmpty else { return nil }
            let href = try crown.select("a[href]").first()?.attr("href")
            return UserHat(id: "\(name)-\(index)", name: name, url: webURL(href, relativeTo: pageURL),
                           isDoffed: try item.text().contains("doffed"))
        } ?? []
        let mastodon = try fields["Mastodon"]?.select("a[href]").first()
        return UserProfileDetails(
            status: try fields["Status"]?.text(),
            storyCount: try count("Stories Submitted"),
            commentCount: try count("Comments Posted"),
            mostCommonTag: try fields["Stories Submitted"]?.select("a.tag").first()?.text(),
            hats: hats,
            mastodonURL: webURL(try mastodon?.attr("href"), relativeTo: pageURL),
            mastodonUsername: try mastodon?.text(),
            homepage: try fields["Homepage"]?.select("a[href]").first()?.attr("href")
        )
    }

    static func webURL(_ value: String?, relativeTo base: URL) -> URL? {
        guard let value, !value.isEmpty,
              let url = URL(string: value, relativeTo: base)?.absoluteURL,
              ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }
}
