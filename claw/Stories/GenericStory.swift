//
//  GenericUser.swift
//  claw
//
//  Created by Zachary Gorak on 9/14/20.
//

import Foundation

private let storyTimestampFormatter: DateFormatter = {
    let formatter = DateFormatter()
    formatter.locale = Locale(identifier: "en_US_POSIX")
    formatter.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSSSZ"
    return formatter
}()

struct StorySwipeState: Equatable {
    var upvoted: Bool? = nil
    var saved: Bool? = nil
    var hidden: Bool? = nil
    // Optimistic mutations and cached copies retain their original request time.
    var requestStartedAt: Date? = nil
}

/// Lists show a count on a headline and only “merged” on a secondary submission.
/// Neither identifies the other submissions, which can change independently.
enum TopicMembership: Codable, Hashable, Sendable {
    case standalone
    case merged(count: Int?)

    var isMerged: Bool { self != .standalone }

    init(marker: String?, formCount: Int = 1) {
        if let marker {
            let count = marker.split(whereSeparator: \.isWhitespace).first.flatMap { Int($0) }
            self = .merged(count: count.flatMap { $0 > 1 ? $0 : nil })
        } else {
            self = formCount > 1 ? .merged(count: formCount) : .standalone
        }
    }
}

protocol GenericStory: Codable, Hashable, Identifiable {
    var swipeState: StorySwipeState { get }
    var membership: TopicMembership? { get }
    var id: String { get }
    var short_id: String { get }
    var short_id_url: String { get }
    var created_at: String { get }
    var title: String { get }
    var url: String { get }
    var score: Int { get }
    var score_is_hidden: Bool? { get }
    var score_is_unavailable: Bool? { get }
    var flags: Int { get }
    var comment_count: Int { get }
    var comment_count_is_unavailable: Bool? { get }
    var description: String { get }
    var comments_url: String { get }
    var submitter_user: String { get }
    var tags: [String] { get }
    var user_is_author: Bool { get }
}

extension GenericStory {
    var isMerged: Bool? { membership?.isMerged }

    var id: String {
        return short_id
    }

    var displayedScore: String {
        score_is_unavailable == true ? "—" : (score_is_hidden == true ? "~" : String(score))
    }
    
    var submittedAt: Date? {
        storyTimestampFormatter.date(from: created_at)
    }

    var submitterPage: StoryListPage? {
        guard !submitter_user.isEmpty, !submitter_user.contains("/") else { return nil }
        return .submitted(submitter_user, 1)
    }

    var time_ago: String {
        if let date = submittedAt {
            let minutes = abs(date.timeIntervalSinceNow/60)
            if minutes < 60 {
                if minutes == 1 {
                    return "1 minute ago"
                }
                return "\(Int(minutes)) minutes ago"
            }
            let hours = Int(minutes/60)
            if hours < 24 {
                if hours == 1 {
                    return "1 hour ago"
                }
                return "\(hours) hours ago"
            }
            let days = Int(hours/24)
            if days == 1 {
                return "1 day ago"
            }
            return "\(days) days ago"
        }
        
        return ""
    }
}
