import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI

/// Recent Actions in the chat's own pane, as the Mac pushes them over the chat: the header says "All Actions" and has the
/// way back, search and an explanation (⋯); the bar under the messages opens the filters. Nothing here is marked read.
final class EventLogHost {
    private let app: AppContext
    private let admin: Admin
    private var strings: Strings { app.strings }

    init(_ app: AppContext, _ admin: Admin) {
        self.app = app
        self.admin = admin
        admin.onLog = { [weak self] in self?.open($0) }
        app.pane.onFilters = { [weak self] in self?.pickFilter() }
        app.pane.onLogSearch = { [weak self] in self?.search() }
        let more = app.pane.onMore
        app.pane.onMore = { [weak self] in
            guard let self, self.app.pane.place == .log else { more?(); return }
            self.app.modals.info(title: self.strings("Channel.EventLog.Alert.Header"), text: self.strings("Channel.EventLog.Alert.Info"))
        }
        let click = historyClicks.onClick
        historyClicks.onClick = { target, row in
            if target.hasPrefix("log:"), let event = Int64(target.dropFirst(4)) { app.history.log?.toggle(event); LoomTransaction.flush(); return }
            click?(target, row)
        }
    }

    func open(_ chat: Int64) {
        let pane = app.pane
        if pane.chatId != chat { app.openChat(chat) } else if app.history.thread != nil { topics.leave() }
        guard pane.chatId == chat else { return }
        let log = ChatEventLog(account: app.account, strings: strings, chat: chat)
        log.onChange = { [weak self, weak log] in
            guard let self, let log, self.app.history.log === log else { return }
            self.app.history.setNeedsUpdate()
        }
        log.onError = { [weak self] error in self?.admin.fail(error) }
        app.history.log = log
        app.history.showThread(.log(chat))
        pane.setPlace(.log)
        setTitle(log)
        LoomTransaction.flush()
        show(log) { await log.show() }
    }

    /// Loads, and stands at the newest event.
    private func show(_ log: ChatEventLog, _ load: @escaping @MainActor () async -> Void) {
        Task { @MainActor in
            await load()
            self.app.after(0.1) {
                guard self.app.history.log === log, self.app.pane.place == .log, let key = self.app.history.bottomRowKey else { return }
                scrollHistory(toRow: key, offset: self.app.shell.chatFrame.height - self.app.history.bottomInset)
            }
        }
    }

    private func setTitle(_ log: ChatEventLog) {
        app.pane.setThread((strings(log.filter == ChatEventLog.Filter() ? "Channel.EventLogs.TitleFull" : "Channel.EventLogs.TitleSelected"), log.query.isEmpty ? "" : "«\(log.query)»"))
    }

    private func pickFilter() {
        guard let log = app.history.log, app.pane.place == .log else { return }
        admin.openFilter(log.chat, log.filter) { [weak self] filter in
            guard let self, self.app.history.log === log, self.app.pane.place == .log else { return }
            self.show(log) { await log.show(filter: filter); self.setTitle(log) }
        }
    }

    private func search() {
        guard let log = app.history.log else { return }
        Task { @MainActor in
            guard let query = await self.app.modals.input(title: self.strings("Search", fallback: "Search"), value: log.query, limit: 64, allowsEmpty: true), query != log.query,
                  self.app.history.log === log, self.app.pane.place == .log else { return }
            self.show(log) { await log.show(query: query); self.setTitle(log) }
        }
    }
}
