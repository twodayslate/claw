import SwiftUI

enum SwipeAction: String, CaseIterable, Identifiable {
    case none, vote, save, hide, shareLobsters, shareStory, shareCache, collapse, shareComment, reply

    var id: String { rawValue }
    var title: LocalizedStringKey {
        switch self {
        case .none: "None"
        case .vote: "Vote / Unvote"
        case .save: "Save / Unsave"
        case .hide: "Hide / Unhide"
        case .shareLobsters: "Share Lobsters URL"
        case .shareStory: "Share Story URL"
        case .shareCache: "Share Story Cache URL"
        case .collapse: "Expand / Collapse"
        case .shareComment: "Share Comment"
        case .reply: "Reply"
        }
    }
    var symbol: String {
        switch self {
        case .none: "minus"
        case .vote: "arrow.up"
        case .save: "bookmark"
        case .hide: "eye.slash"
        case .shareLobsters, .shareStory, .shareComment: "square.and.arrow.up"
        case .shareCache: "archivebox"
        case .collapse: "rectangle.compress.vertical"
        case .reply: "arrowshape.turn.up.left"
        }
    }
    var tint: Color {
        switch self {
        case .vote: .orange
        case .save: .blue
        case .hide: .red
        case .reply: .green
        default: .gray
        }
    }
}

enum SwipeScope: String {
    case stories, comments

    var actions: [SwipeAction] {
        switch self {
        case .stories: [.none, .vote, .hide, .save, .shareLobsters, .shareStory, .shareCache]
        case .comments: [.none, .vote, .collapse, .shareComment, .reply]
        }
    }
}

/// Independent preferences avoid a SwiftData schema migration for gesture settings.
struct SwipePreferences: DynamicProperty {
    @AppStorage var rightShort: SwipeAction
    @AppStorage var rightLong: SwipeAction
    @AppStorage var leftShort: SwipeAction
    @AppStorage var leftLong: SwipeAction

    init(scope: SwipeScope, store: UserDefaults? = nil) {
        let prefix = "swipe.\(scope.rawValue)."
        _rightShort = AppStorage(wrappedValue: .vote, prefix + "right.short", store: store)
        _rightLong = AppStorage(wrappedValue: scope == .stories ? .shareLobsters : .none, prefix + "right.long", store: store)
        _leftShort = AppStorage(wrappedValue: scope == .stories ? .save : .reply, prefix + "left.short", store: store)
        _leftLong = AppStorage(wrappedValue: scope == .stories ? .hide : .none, prefix + "left.long", store: store)
    }

    static func orderedActions(short: SwipeAction, long: SwipeAction) -> [SwipeAction] {
        // SwiftUI activates the first button on a full swipe.
        if long == .none { return short == .none ? [] : [short] }
        return short == .none || short == long ? [long] : [long, short]
    }
}
