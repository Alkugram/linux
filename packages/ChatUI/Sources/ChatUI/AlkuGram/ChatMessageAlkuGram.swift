import AlkuGramBase
import ChatCore
import ChatModeTypes
import Foundation
import LoomCore
import LoomUI
import PlatformServices
import Postbox
import SwiftSignalKit
import TelegramCore
import TelegramUtils

/// What AlkuGram adds to a message: marks beside its time, earlier versions of its text, and dimming of deleted ones.
enum ChatMessageAlkuGram {
    static func clock(_ date: Date, settings: AlkuGramSettings = AlkuGramSettingsStore.shared.current) -> String {
        (settings.showSecondsInTime ? clockWithSeconds : DateSelectorUtil.chatDateFormatter).string(from: date)
    }

    static func isDeleted(_ message: Message) -> Bool { message.attributes.contains { $0 is RetainedDeletedMessageAttribute } }

    static func dims(_ message: Message?, settings: AlkuGramSettings = AlkuGramSettingsStore.shared.current) -> Bool {
        settings.dimDeletedMessages && message.map(isDeleted) == true
    }

    static func stamp(_ stamp: String, message: Message, edited: Bool, settings: AlkuGramSettings = AlkuGramSettingsStore.shared.current) -> String {
        var result = editLabel(stamp, shown: edited, settings: settings)
        if settings.showMessageIds, message.id.namespace == Namespaces.Message.Cloud { result = "#\(message.id.id) · " + result }
        if settings.showDeletedMark, isDeleted(message) { result = "🗑 " + result }
        return result
    }

    static func editLabel(_ label: String, shown: Bool = true, settings: AlkuGramSettings = AlkuGramSettingsStore.shared.current) -> String {
        settings.showEditedMark && shown ? "✏️ " + label : label
    }

    /// Texts the message had before its edits, oldest first; none for a bot's message unless bots are followed too.
    static func previousTexts(_ message: Message, settings: AlkuGramSettings = AlkuGramSettingsStore.shared.current) -> [String] {
        guard settings.showEditHistory, let history = message.attributes.lazy.compactMap({ $0 as? EditHistoryMessageAttribute }).first else { return [] }
        let isBot = (message.author as? TelegramUser)?.botInfo != nil || (message.peers[message.id.peerId] as? TelegramUser)?.botInfo != nil
        return isBot && !settings.trackBotMessages ? [] : history.previousTexts
    }

    /// Smart mode: the last edit inside the text, removed words crossed out and new ones underlined.
    static func lastEdit(_ text: String, entities: [MessageTextEntity], previous: String) -> (text: String, entities: [MessageTextEntity])? {
        guard let diff = alkuGramWordDiff(old: previous, new: text) else { return nil }
        let result = NSMutableString(string: text)
        var marked = entities + diff.inserted.filter { $0.length > 0 && NSMaxRange($0) <= result.length }.map { MessageTextEntity(range: $0.location ..< NSMaxRange($0), type: .Underline) }
        // From the end, so earlier places stay valid.
        for removal in diff.removed.sorted(by: { $0.location > $1.location }) {
            let location = min(max(0, removal.location), result.length)
            let before = location > 0 && !isSpace(result, location - 1) ? " " : "", after = location < result.length && !isSpace(result, location) ? " " : ""
            let piece = before + removal.text + after, length = piece.utf16.count
            result.insert(piece, at: location)
            marked = marked.map { entity in
                let lower = entity.range.lowerBound >= location ? entity.range.lowerBound + length : entity.range.lowerBound
                let upper = entity.range.upperBound > location ? entity.range.upperBound + length : entity.range.upperBound
                return MessageTextEntity(range: lower ..< upper, type: entity.type)
            }
            let start = location + before.utf16.count
            marked.append(MessageTextEntity(range: start ..< start + removal.text.utf16.count, type: .Strikethrough))
        }
        return (result as String, marked.sorted { $0.range.lowerBound < $1.range.lowerBound })
    }

    /// The earlier versions crossed out below the text, newest first.
    static func versions(_ texts: [String], fontSize: CGFloat, gray: PlatformColor) -> ChatTextSpans {
        let font = LoomFont.normal(max(11, (fontSize * 0.88).rounded(.down)))
        return ChatTextSpans(segments: texts.suffix(EditHistoryMessageAttribute.maxStoredVersions).reversed().flatMap {
            [ChatTextSpans.Segment("\n", color: gray, font: font), .init($0, color: gray, font: font, strike: true)]
        }, color: gray, font: font)
    }

    /// Every version for the "Edit History" window, newest first.
    static func fullHistory(_ message: Message, _ previous: [String]) -> String {
        let versions = [message.text] + previous.reversed()
        return versions.enumerated().map { index, text in
            let label = index == 0 ? alkuL("Сейчас", "Now") : alkuL("Версия \(versions.count - index)", "Version \(versions.count - index)")
            return "— \(label) —\n\(text)"
        }.joined(separator: "\n\n")
    }

    /// The message an own forward came from. The server names none for forwards out of private chats and groups, so the engine keeps it when sending.
    static func forwardSource(_ message: Message, accountPeerId: PeerId) -> MessageId? {
        let isSaved = message.id.peerId == accountPeerId
        guard !message.flags.contains(.Incoming) || isSaved, message.id.namespace == Namespaces.Message.Cloud, message.forwardInfo != nil,
              !isSaved || !message.attributes.contains(where: { $0 is SourceReferenceMessageAttribute }) else { return nil }
        return message.alkuGramForwardSourceId
    }

    /// Views a post of an own or administered channel gained since midnight.
    static func viewsGain(_ message: Message, views: Int, settings: AlkuGramSettings = AlkuGramSettingsStore.shared.current, tracker: AlkuGramViewsTracker = .shared) -> Int? {
        guard views > 0, settings.showViewsGain, message.id.namespace == Namespaces.Message.Cloud,
              let channel = message.peers[message.id.peerId] as? TelegramChannel, case .broadcast = channel.info,
              channel.flags.contains(.isCreator) || channel.adminRights != nil else { return nil }
        return tracker.gain(peerId: message.id.peerId.id._internalGetInt64Value(), messageId: message.id.id, messageTimestamp: message.timestamp, views: views)
    }

    private static func isSpace(_ text: NSString, _ index: Int) -> Bool {
        UnicodeScalar(text.character(at: index)).map { CharacterSet.whitespacesAndNewlines.contains($0) } ?? false
    }

    private static let clockWithSeconds: DateFormatter = {
        let formatter = DateFormatter()
        formatter.setLocalizedDateFormatFromTemplate("jms")
        return formatter
    }()
}
