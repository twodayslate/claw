//
//  NewestStory.swift
//  claw
//
//  Created by Zachary Gorak on 9/14/20.
//

import Foundation

// Keep the actual page even when pagination drops duplicate or malformed rows.
// Only list routes can be used for an authenticated bookmark lookup.
enum StoryListPage: Codable, Hashable, Sendable {
    case hottest(Int)
    case newest(Int)
    case tag([String], Int)
    case saved(Int)
    case hidden(Int)
    case submitted(String, Int)

    /// A retained row may have crossed either page boundary since the list loaded.
    var nearby: [Self] {
        func pages(_ number: Int, _ make: (Int) -> Self) -> [Self] {
            var result = [self, make(number + 1)]
            if number > 1 { result.append(make(number - 1)) }
            return result
        }
        switch self {
        case .hottest(let number): return pages(number, Self.hottest)
        case .tag(let tags, let number): return pages(number) { .tag(tags, $0) }
        case .saved(let number): return pages(number, Self.saved)
        case .submitted(let author, let number): return pages(number) { .submitted(author, $0) }
        case .newest, .hidden: return []
        }
    }

    var url: URL {
        let api = APIConfiguration.shared
        switch self {
        case .hottest(let page): return api.hottestWebpageURL(page: page)
        case .newest(let page): return api.newestWebpageURL(page: page)
        case .tag(let tags, let page): return api.tagStoryWebpageURL(tags: tags, page: page)
        case .saved(let page): return api.savedWebpageURL(page: page)
        case .hidden(let page): return api.hiddenWebpageURL(page: page)
        case .submitted(let username, let page):
            return api.userStoriesURL(username: username, page: page).deletingPathExtension()
        }
    }
}

struct NewestStory: GenericStory, Codable, Identifiable, Hashable {
    var short_id: String
    var short_id_url: String
    var created_at: String
    var title: String
    @EmptyIfNull var url: String
    var score: Int
    var score_is_hidden: Bool? = nil
    var score_is_unavailable: Bool? = nil
    var flags: Int
    var comment_count: Int
    var comment_count_is_unavailable: Bool? = nil
    @EmptyIfNull var description: String
    var comments_url: String
    var submitter_user: String
    var user_is_author: Bool
    var tags: [String]
    var user_upvoted: Bool? = nil
    var user_saved: Bool? = nil
    var user_hidden: Bool? = nil
    var swipeStateRequestStartedAt: Date? = nil
    var listPage: StoryListPage? = nil
    var membership: TopicMembership? = nil

    var swipeState: StorySwipeState {
        StorySwipeState(upvoted: user_upvoted, saved: user_saved, hidden: user_hidden,
                        requestStartedAt: swipeStateRequestStartedAt)
    }
    
    static var placeholder: NewestStory {
        return NewestStory(
            short_id: "bmqi6l",
            short_id_url: "https://lobste.rs/s/bmqi6l",
            created_at: "2020-09-17T08:35:19.000-05:00",
            title: "Story title",
            url: "https://lobste.rs",
            score: 6,
            flags: 0,
            comment_count: 9,
            description: "Description",
            comments_url: "",
            submitter_user: "usrnm",
            user_is_author: false,
            tags: ["programming", "ios"]
        )
    }
}

// Lobsters sends null for text-post URLs and link posts without descriptions.
// Keep the empty strings used by HTML feeds and the widget cache.
@propertyWrapper
struct EmptyIfNull: Codable, Hashable {
    var wrappedValue: String

    init(wrappedValue: String) {
        self.wrappedValue = wrappedValue
    }

    init(from decoder: Decoder) throws {
        let value = try decoder.singleValueContainer()
        wrappedValue = value.decodeNil() ? "" : try value.decode(String.self)
    }

    func encode(to encoder: Encoder) throws {
        try wrappedValue.encode(to: encoder)
    }
}
