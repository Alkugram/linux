import AlkuCore
import Foundation
import TDClient

/// Where in (or behind) the open chat the composer writes. The place and the open chat change in one step, and the
/// topic every send carries is taken from the place alone (`sendDefaults` cannot hold another), so a message never goes
/// to a topic that is no longer shown, nor a comment to the channel itself.
extension ChatPaneLibrary {
    public enum Place: Equatable {
        /// A post's comments: a thread of the channel's discussion group.
        case comments(chat: Int64, thread: Int64)
        /// A topic of the open chat: a reply thread, a forum topic, a person's messages to the channel, or a chat's
        /// messages in Saved Messages.
        case topic(SendOptions.Topic)
        /// The open chat's scheduled messages: whatever is sent asks for a date.
        case scheduled
        /// Recent Actions: nothing to write; the bar opens their filters.
        case log

        /// What the shown messages belong to (reading, typing, drafts, search); nil: the whole chat.
        public var topic: SendOptions.Topic? {
            switch self {
            case .comments(_, let thread): return .thread(thread)
            case .topic(let topic): return topic
            case .scheduled, .log: return nil
            }
        }

        /// What messages are sent with. TDLib takes no Saved Messages topic: everything written there is a note of
        /// the user's own.
        public var sendTopic: SendOptions.Topic? {
            if case .savedMessages? = topic { return nil }
            return topic
        }
    }

    /// The chat messages go to: the open one, or the discussion group while its comments are shown.
    public var writeChatId: Int64? {
        if case let .comments(chat, _)? = home { return chat }
        return chatId
    }

    /// Where messages go: the place, or the one whose scheduled messages are shown.
    var home: Place? { place == .scheduled ? scheduledIn : place }
    /// The topic whose scheduled messages are shown, or would be; nil: the whole chat's. A Saved Messages topic has none
    /// of its own.
    public var scheduledTopic: SendOptions.Topic? { home?.sendTopic }

    /// Where the composer writes now. A form or picker that sends later keeps this and compares it before sending: the
    /// chat alone does not tell one topic from another.
    public struct Destination: Equatable {
        public var chat: Int64?
        public var place: Place?
        var scheduledIn: Place?
    }

    public var destination: Destination { Destination(chat: writeChatId, place: place, scheduledIn: scheduledIn) }

    /// Shows another place's composer (nil: the open chat's). A reply or an edit belongs to the place left behind.
    public func setPlace(_ place: Place?) {
        let home = place == .scheduled ? self.home : nil
        guard place != self.place else { return }
        onWillSwitch?()
        editing = nil
        editMedia = nil
        link.reset()
        replyTo = nil
        replyChat = nil
        replyQuote = nil
        self.place = place
        scheduledIn = home
        sendDefaults = SendOptions()
        publishReply()
        loadState()
        onPlace?(place)
        update()
        onLayout?()
    }

    /// `sendDefaults` with the topic the place says.
    func placed(_ options: SendOptions) -> SendOptions {
        var options = options
        options.topic = home?.sendTopic
        return options
    }
}
