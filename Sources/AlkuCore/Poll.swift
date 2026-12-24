import Foundation
import TDClient

/// A poll or quiz of a message (TDLib's `poll`).
public struct Poll {
    public struct Option {
        /// The option's place in the poll, which is what setPollAnswer and getPollVoters take.
        public var index: Int
        public var text: TDObject?
        public var votes: Int
        public var percent: Int
        public var chosen: Bool
        public var sending: Bool
        public var voters: [Int64]
        public var string: String { text?.string("text") ?? "" }
    }

    public let raw: TDObject
    /// In the order they are shown.
    public let options: [Option]
    public let isQuiz: Bool
    public let correct: Set<Int>
    /// The quiz's explanation, known once it is answered.
    public let explanation: TDObject?

    public init(_ raw: TDObject) {
        self.raw = raw
        let type = raw.object("type")
        isQuiz = type?.type == "pollTypeQuiz"
        correct = Set(type?.ints("correct_option_ids").map(Int.init) ?? [])
        explanation = type?.object("explanation").flatMap { ($0.string("text") ?? "").isEmpty ? nil : $0 }
        let list = raw.objects("options").enumerated().map { index, option in
            Option(index: index, text: option.object("text"), votes: Int(option.int("voter_count") ?? 0), percent: Int(option.int("vote_percentage") ?? 0),
                   chosen: option.bool("is_chosen"), sending: option.bool("is_being_chosen"),
                   voters: option.objects("recent_voter_ids").compactMap(Poll.sender))
        }
        let order = raw.ints("option_order").map(Int.init)
        options = Set(order) == Set(list.indices) && order.count == list.count ? order.map { list[$0] } : list
    }

    public var question: TDObject? { raw.object("question") }
    public var total: Int { Int(raw.int("total_voter_count") ?? 0) }
    public var isClosed: Bool { raw.bool("is_closed") }
    public var isAnonymous: Bool { raw.bool("is_anonymous") }
    public var isMultiple: Bool { raw.bool("allows_multiple_answers") }
    public var isSending: Bool { options.contains(where: \.sending) }
    public var hasVoted: Bool { options.contains(where: \.chosen) }
    public var canRetract: Bool { hasVoted && !isClosed && !isQuiz && raw.bool("allows_revoting") }
    public var voters: [Int64] { raw.objects("recent_voter_ids").compactMap(Poll.sender) }
    /// The author chose to keep the results until the poll ends.
    public var hidesResults: Bool { hasVoted && !isClosed && !raw.bool("can_see_results") }
    public var showsResults: Bool { (hasVoted || isClosed) && !hidesResults }
    public var canListVoters: Bool { raw.bool("can_get_voters") && total > 0 }
    /// When a timed poll closes; 0 for others.
    public var closeDate: Int { Int(raw.int("close_date") ?? 0) }
    /// Why the user may not vote (`pollVoteRestrictionReason…`).
    public var restriction: TDObject? { raw.object("vote_restriction_reason") }

    /// A MessageSender's id (a user's, or a chat's).
    public static func sender(_ value: TDObject) -> Int64? { value.int("user_id") ?? value.int("chat_id") }
}

extension HistoryMessage {
    public var poll: Poll? {
        guard contentType == "messagePoll" else { return nil }
        return content?.object("poll").map(Poll.init)
    }
}
