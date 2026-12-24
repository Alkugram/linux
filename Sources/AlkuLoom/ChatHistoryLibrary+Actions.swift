import AlkuCore
import Foundation

/// What the open chat's actions need from the history rows (kept apart from ChatHistoryLibrary.swift): which message
/// a row key draws, and the row key of a message.
extension ChatHistoryLibrary {
    /// The message drawn by the row `key` (the `row.k` the history document emits), if it is a message row.
    public func messageId(forRow key: Int) -> Int64? {
        rowMessages[key]
    }

    /// The row key of a message, once it has been drawn.
    public func rowKey(forMessage id: Int64) -> Int? { keys["m\(albums[id]?.first ?? id)"] }

    /// The key of the spacer under the last message, for scrolling to the bottom.
    public var bottomRowKey: Int? { keys["bottom"] }
}

extension ChatHistoryLibrary {
    /// The message of every drawn row by key, for the selection's checks.
    public var messageRows: [Int: Int64] { rowMessages }
}
