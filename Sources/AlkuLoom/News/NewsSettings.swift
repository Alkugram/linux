import AlkuCore
import Foundation
import LoomCore
import LoomUI
import TDClient

/// The Mac's Feed Settings (`news.settings.loom` and its pages) over what TDLib has: a chat folder for Added and the
/// topics are the server's; the hidden channels, the archive's exclusion, the translation and the view are this device's.
extension NewsScreen {
    var settingsState: Value {
        let state = local.state
        return .record(["excludeArchive": .bool(state.excludesArchive), "filterIds": .list(state.folder == 0 ? [] : [.int(Int(state.folder))]), "openAdded": .bool(false),
                        "translateTo": state.translateTo.map(Value.string) ?? .null, "doNotTranslate": .list(state.doNotTranslate.map(Value.string))])
    }

    var languages: [(code: String, title: String)] {
        let own = defaultLanguage
        let all = Language.all.map { (code: $0.code, title: strings($0.key, fallback: $0.name)) }.sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        return all.filter { $0.code == own } + all.filter { $0.code != own }
    }
    var defaultLanguage: String { Language.find(strings.language)?.code ?? "en" }

    /// TDLib's feed takes one folder: the one chosen last counts.
    func setFolders(_ ids: [Int64]) {
        let id = ids.last { $0 != local.state.folder } ?? ids.last ?? 0
        guard id != local.state.folder else { return }
        local.state.folder = id
        feed.setFolder(id)
        if loads, tab == 1 { feed.loadAdded() }
        settingsChanged()
    }

    func hiddenPage(_ query: String, _ offset: Int) -> (items: [NewsLocal.Channel], next: Int?, count: Int) {
        let limit = 50, all = local.state.hidden, found = query.isEmpty ? all : all.filter { $0.title.localizedCaseInsensitiveContains(query) }
        return (Array(found.dropFirst(offset).prefix(limit)), offset + limit < found.count ? offset + limit : nil, found.count)
    }

    private func settingsChanged() {
        setNeedsUpdate()
        for observer in settingsObservers.values { observer() }
    }

    public func installSettings(into libraries: LoomLibraries) {
        /// A source told again whenever the settings, the feed or the topics change.
        func source(_ name: String, _ value: @escaping (NewsScreen, [Value]) -> Value) {
            libraries.implementSource("newsSettings." + name) { [weak self] args, _, emit in
                guard let self else { return {} }
                self.nextObserver += 1
                let id = self.nextObserver
                var last: Value?
                let tell = { [weak self] in
                    guard let self else { return }
                    let now = value(self, args)
                    guard now != last else { return }
                    last = now
                    emit(now)
                }
                self.settingsObservers[id] = tell
                tell()
                return { [weak self] in self?.settingsObservers[id] = nil }
            }
        }
        func action(_ name: String, _ body: @escaping (NewsScreen, [Value]) -> Void) {
            libraries.implementAction("newsSettings." + name) { [weak self] args, call in
                if let self { body(self, args) }
                call.reply()
            }
        }
        source("state") { screen, _ in screen.settingsState }
        source("folders") { screen, _ in .list(screen.account.store.folders.map { .record(["id": .int(Int($0.id)), "title": .string($0.title)]) }) }
        source("view") { screen, _ in .int(screen.showsReader ? screen.local.state.readerMode : screen.local.state.mode) }
        source("interests") { screen, _ in
            let feed = screen.feed
            if feed.interestsFailed { return .record(["loaded": .bool(false), "failed": .bool(true), "categories": .list([])]) }
            guard feed.interestsLoaded else { return .null }
            return .record(["loaded": .bool(true), "failed": .bool(false), "categories": .list(feed.interests.map {
                .record(["id": .int($0.id), "title": .string($0.title), "emoji": .string($0.emoji), "selected": .bool(feed.selectedInterests.contains($0.id))])
            })])
        }
        source("hiddenChannels") { screen, args in
            guard case let .record(request)? = args.first else { return .null }
            let page = screen.hiddenPage(request["query"]?.asString ?? "", Int(request["offset"]?.asString ?? "") ?? 0)
            return .record(["attempt": request["attempt"] ?? .int(0), "failed": .bool(false), "count": .int(page.count), "nextOffset": page.next.map { .string("\($0)") } ?? .null, "items": .list(page.items.map { item in
                let chat = screen.account.store.chats[item.id]
                return .record(["peerId": .int(Int(item.id)), "title": .string(chat?.title ?? item.title), "avatar": .string(chat.map { screen.avatars.name(for: $0, size: 36) } ?? screen.avatars.name(letters: "?")),
                                "status": .string(screen.members(item.id))])
            })])
        }
        libraries.implement("newsSettings.languages") { [weak self] _ in .list((self?.languages ?? []).map { .record(["code": .string($0.code), "title": .string($0.title)]) }) }
        libraries.implement("newsSettings.defaultLanguage") { [weak self] _ in .string(self?.defaultLanguage ?? "en") }
        // The document passes whether the archive is excluded now: that is whether to include it.
        action("setArchive") { screen, args in
            screen.local.state.excludesArchive = args.first != .bool(true)
            screen.settingsChanged()
        }
        action("setFolders") { $0.setFolders(($1.first?.asList ?? []).compactMap(\.asInt).map(Int64.init)) }
        action("setTranslation") { screen, args in
            screen.local.state.translateTo = args.first?.asString.flatMap { $0.isEmpty ? nil : $0 }
            screen.local.state.doNotTranslate = (args.count > 1 ? args[1].asList ?? [] : []).compactMap(\.asString)
            screen.settingsChanged()
        }
        action("setInterests") { $0.setInterests(($1.first?.asList ?? []).compactMap(\.asInt)) }
        action("setView") { $0.setMode($1.first?.asInt ?? 0) }
        libraries.implementAction("newsSettings.setChannelHidden") { [weak self] args, call in
            if let self, let chat = args.first?.asInt {
                let hidden = args.last == .bool(true)
                self.setChannelHidden(Int64(chat), hidden)
                _ = (call.origin as? LoomView)?.handle("hiddenResult", [.int(chat), .bool(hidden), .null])
            }
            call.reply()
        }
    }

    private func members(_ chat: Int64) -> String {
        guard let id = account.store.chats[chat]?.raw.object("type")?.int("supergroup_id"), let count = account.store.supergroups[id]?.int("member_count"), count > 0 else { return "" }
        return strings.plural("Peer.Status.Subscribers", Int(count), separated: true)
    }
}
