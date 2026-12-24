import AlkuCore
import Foundation
import LoomCore
import TDClient

/// The Calls tab's list: all calls and the missed ones, each asked for page by page (searchCallMessages).
struct CallPages {
    var messages: [TDObject] = []
    /// Where the next page starts; nil once everything is here.
    var next: String? = ""
    var loading = false
    /// The first page came.
    var ready = false

    static func key(_ message: TDObject) -> String { "\(message.int("chat_id") ?? 0)_\(message.int("id") ?? 0)" }
    static func isMissed(_ message: TDObject) -> Bool {
        if message.object("content")?.bool("was_missed") == true { return !message.bool("is_outgoing") }
        let reason = message.object("content")?.object("discard_reason")?.type
        return !message.bool("is_outgoing") && (reason == "callDiscardReasonMissed" || reason == "callDiscardReasonDeclined")
    }
}

extension TabPagesLibrary {
    static let callPageSize = 50

    /// The first page of the shown list, once.
    func loadCalls() {
        if !shownCalls.ready { loadMoreCalls() }
    }

    /// The next page of the shown list, if there is one.
    public func loadMoreCalls() {
        let missed = missedCallsOnly
        guard let offset = shownCalls.next, !shownCalls.loading, !loadsFromServer || account.authState == .ready else { return }
        callPages[missed, default: CallPages()].loading = true
        Task { @MainActor in
            let result = try? await self.account.client.request(TDObject("searchCallMessages", ["offset": offset, "limit": Self.callPageSize, "only_missed": missed]))
            var pages = self.callPages[missed] ?? CallPages()
            pages.loading = false
            if let result {
                // What came by update meanwhile stays on top.
                let known = Set(pages.messages.map(CallPages.key))
                pages.messages += result.objects("messages").filter { !known.contains(CallPages.key($0)) }
                let next = result.string("next_offset") ?? ""
                pages.next = next.isEmpty || next == offset ? nil : next
                pages.ready = true
            }
            self.callPages[missed] = pages
            self.setNeedsUpdate()
            // Calls of one day with one person share a row: a page may not fill the list.
            if result != nil, missed == self.missedCallsOnly {
                _ = self.callsData()
                self.callsScrolled(bottom: self.callsBottom)
            }
        }
    }

    var shownCalls: CallPages { callPages[missedCallsOnly] ?? CallPages() }

    /// The list was scrolled: `bottom` is how far down its visible part reaches.
    public func callsScrolled(bottom: Double) {
        callsBottom = bottom
        if bottom > callsHeight - 400 { loadMoreCalls() }
    }

    /// Keeps the lists current: a finished call is a new message; deleted messages leave.
    public func handleCallUpdate(_ update: TDObject) {
        switch update.type {
        case "updateNewMessage":
            guard let message = update.object("message"), ["messageCall", "messageGroupCall"].contains(message.object("content")?.type) else { return }
            for missed in callPages.keys where !missed || CallPages.isMissed(message) {
                callPages[missed]?.messages.removeAll { CallPages.key($0) == CallPages.key(message) }
                callPages[missed]?.messages.insert(message, at: 0)
            }
        case "updateDeleteMessages":
            guard update.bool("is_permanent"), let chat = update.int("chat_id") else { return }
            removeCalls(Set(update.ids("message_ids").map { "\(chat)_\($0)" }))
        default:
            return
        }
        setNeedsUpdate()
    }

    /// Every call of the history, after the user confirmed it.
    func deleteAllCalls(revoke: Bool) {
        Task { @MainActor in
            do {
                _ = try await self.account.client.request(TDObject("deleteAllCallMessages", ["revoke": revoke]))
                self.callPages = [false: CallPages(), true: CallPages()].mapValues { var pages = $0; pages.ready = true; pages.next = nil; return pages }
                self.setNeedsUpdate()
            } catch { self.onCallsError?((error as? TDError)?.message ?? "\(error)") }
        }
    }

    func removeCalls(_ keys: Set<String>) {
        for missed in callPages.keys { callPages[missed]?.messages.removeAll { keys.contains(CallPages.key($0)) } }
    }
}
