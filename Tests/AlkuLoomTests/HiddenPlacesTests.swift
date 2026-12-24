@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
@testable import TDClient
import XCTest

/// Where a hidden chat could still show in the window: search and its phrase, the switcher, every picker, the empty chat's
/// widget, downloads. (What TDLib's answers and updates say is tested in AlkuCoreTests/HiddenChatsTests.)
@MainActor
final class HiddenPlacesTests: XCTestCase {
    private var demo: DemoServer!, account: Account!, avatars: Avatars!, modals: ModalHost!, pickers: PeerPicker!, folder: URL!
    private let person: Int64 = 2001, group: Int64 = 3001

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("places-\(UUID().uuidString)/account")
        demo = DemoServer()
        demo.log = { _ in }
        account = Account(config: AccountConfig(directory: folder, testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: demo.server))
        demo.attach(account)
        for update in Demo.updates() { account.store.apply(update) }
        DemoSearch.install(demo, account: account)
        let strings = Strings.shared, palette = try XCTUnwrap(Palette.builtIn("day"))
        let theme = AppTheme(palette: palette, scale: 1).loomTheme
        avatars = Avatars(account: account, palette: palette, scale: 1)
        modals = ModalHost(strings: strings) { name, libraries in
            var context = LoomUIContext(theme: theme, localize: { strings($0) })
            context.libraries = libraries
            let view = LoomView(document: try Screens.compile(name, libraries: libraries), theme: theme, environment: AppEnvironment(strings: strings), frame: .zero, native: context, trust: .app)
            view.install(libraries: libraries)
            return view
        }
        modals.view.frame = CGRect(x: 0, y: 0, width: 1000, height: 800)
        pickers = PeerPicker(account: account, avatars: avatars, pane: ChatPaneLibrary(account: account, avatars: avatars, strings: strings), strings: strings, modals: modals)
        XCTAssertNotNil(account.store.chats[person])
        XCTAssertNotNil(account.store.chats[group])
        XCTAssertTrue(account.hidden.hide([person, group]))
    }

    override func tearDown() async throws { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }

    private func settle(_ done: () -> Bool) async { for _ in 0..<300 where !done() { try? await Task.sleep(nanoseconds: 10_000_000) } }
    private func text(_ value: Value) -> String { "\(value)" }

    // MARK: Search

    private func search() -> ChatSearch { ChatSearch(account: account, avatars: avatars, strings: Strings.shared) }

    func testSearchFindsNoHiddenChat() async {
        let search = search()
        search.activate()
        await settle { !self.demo.server.requests("getTopChats").isEmpty }
        try? await Task.sleep(nanoseconds: 200_000_000)
        for id in [person, group] { XCTAssertFalse(text(search.rows()).contains("c\(id)"), "recent and frequent") }
        search.search("a")
        await settle { !search.messages.isEmpty }
        try? await Task.sleep(nanoseconds: 300_000_000)
        for id in [person, group] { XCTAssertFalse(text(search.rows()).contains("c\(id)"), "found") }
        XCTAssertFalse(search.messages.contains { [self.person, self.group].contains($0.int("chat_id") ?? 0) })
    }

    /// The phrase reaches no request in any tab, and what is typed before it only once it is known not to be one.
    func testThePhraseIsNeverSent() async {
        let phrase = "correct horse battery"
        for tab in SearchTab.allCases where ![.thisChat, .myMessages, .publicPosts].contains(tab) {
            demo.server.reset()
            let search = search()
            var asked: [String] = []
            search.gate = { text, passes in
                if !text.isEmpty { asked.append(text) }
                passes(text != phrase)
            }
            search.activate()
            search.select(tab)
            for end in [8, 15, phrase.count] { search.search(String(phrase.prefix(end))) }
            await settle { asked.last == phrase }
            XCTAssertEqual(asked.last, phrase, "\(tab)")
            try? await Task.sleep(nanoseconds: 400_000_000)
            for request in demo.server.requests { XCTAssertFalse(request.json().contains("correct"), "\(tab): \(request.type)") }
            // Another text goes through as before.
            search.search("another text")
            if tab == .chats { await settle { !self.demo.server.requests("searchChatsOnServer").isEmpty }; XCTAssertFalse(demo.server.requests("searchChatsOnServer").isEmpty) }
        }
        XCTAssertFalse(text(search().rows()).contains("correct"), "nor among the recent")
    }

    func testTheQuickSwitcher() async throws {
        let switcher = QuickSwitcher(account: account, avatars: avatars, strings: Strings.shared)
        for id in [person, group, 2002] { switcher.note(id) }
        let items = text(.list(switcher.items(query: "", found: [person], top: [person, 2002])))
        XCTAssertTrue(items.contains("2002"))
        for id in [person, group] { XCTAssertFalse(items.contains("\(id)")) }
        XCTAssertFalse(text(.list(switcher.items(query: "a", found: [person, group], top: []))).contains("\(person)"))
        // A phrase typed there is not sent either.
        switcher.gate = { text, passes in passes(text != "correct horse battery") }
        let libraries = Screens.declarations(["quickSwitcher", "ui"])
        switcher.install(into: libraries)
        demo.server.reset()
        let modal = try XCTUnwrap(modals.open("quick.switcher", state: ["query": .string("correct horse battery")], libraries: ["quickSwitcher"], implement: switcher.install) { _ in })
        try await Task.sleep(nanoseconds: 700_000_000)
        for request in demo.server.requests { XCTAssertFalse(request.json().contains("correct"), request.type) }
        modal.finish(nil)
    }

    // MARK: Pickers

    /// Forwarding, sharing and every other choice of chats are one picker.
    func testNoPickerOffersAHiddenChat() async throws {
        demo.server.on("getContacts", TDObject("users", ["total_count": 2, "user_ids": [person, 2002]]))
        demo.server.on("searchContacts", TDObject("users", ["total_count": 2, "user_ids": [person, 2002]]))
        demo.server.on("searchChatsOnServer", TDObject("chats", ["total_count": 2, "chat_ids": [group, 2002]]))
        for source in [PeerPickerRequest.Source.chats, .contacts, .contactsAndChats, .peers([person, group, 2002])] {
            for query in ["", "a"] {
                var ended = false
                let modal = try XCTUnwrap(pickers.open(.init(source: source, limit: 10)) { _ in ended = true })
                let session = try XCTUnwrap(pickers.session)
                try await Task.sleep(nanoseconds: 100_000_000)
                session.search(query)
                try await Task.sleep(nanoseconds: 500_000_000)
                let ids = session.sections().flatMap(\.ids)
                XCTAssertFalse(ids.contains(person) || ids.contains(group), "\(source) \(query)")
                if query.isEmpty { XCTAssertTrue(ids.contains(2002), "\(source): \(ids)") }
                modal.finish(nil)
                await settle { ended }
            }
        }
    }

    // MARK: Elsewhere in the window

    func testTheEmptyChatsWidget() async {
        demo.server.on("getTopChats", TDObject("chats", ["total_count": 2, "chat_ids": [person, 2002]]))
        demo.server.on("getRecentlyOpenedChats", TDObject("chats", ["total_count": 2, "chat_ids": [group, 2002]]))
        for loads in [true, false] {
            let tips = EmptyTips(account: account, avatars: avatars)
            tips.loadsFromServer = loads
            tips.toggle()
            try? await Task.sleep(nanoseconds: 300_000_000)
            let shown = text(tips.data())
            XCTAssertTrue(shown.contains("2002"), shown)
            for id in [person, group] { XCTAssertFalse(shown.contains("\(id)")) }
        }
    }

    func testTheDownloadsPage() async throws {
        demo.installDownloads()
        let palette = try XCTUnwrap(Palette.builtIn("day"))
        func list() async -> [Int64] {
            let downloads = Downloads(account: account, history: ChatHistoryLibrary(account: account, palette: palette, avatars: avatars, strings: Strings.shared), strings: Strings.shared)
            downloads.load()
            await settle { downloads.isReady }
            return downloads.items.map(\.message.chatId)
        }
        let message = try XCTUnwrap(demo.demoMessages.first { $0.object("content")?.type == "messageDocument" && $0.int("chat_id") == group })
        let file = try XCTUnwrap(message.object("content").flatMap(HistoryMessage.file)?.int("id"))
        demo.server.on("searchFileDownloads", TDObject("foundFileDownloads", ["total_counts": ["@type": "downloadedFileCounts", "active_count": 1, "paused_count": 0, "completed_count": 0], "next_offset": "",
                                                                               "files": [["@type": "fileDownload", "file_id": file, "message": message.fields, "add_date": 1, "complete_date": 0, "is_paused": false]]]))
        let hidden = await list()
        XCTAssertEqual(hidden, [])
        XCTAssertTrue(account.hidden.unhide([group]))
        let shown = await list()
        XCTAssertEqual(shown, [group])
    }

    // MARK: The page and its words

    func testThePagesCompileAndTheirTextsAreHonest() throws {
        for (document, libraries) in [("hiddenchats.phrase", ["settings"]), ("widget.hiddenspace", ["widgetHiddenSpace"]), ("about.feature", ["aboutFeature", "ui"])] {
            XCTAssertNoThrow(try Screens.compile(document, libraries: Screens.declarations(libraries)), document)
        }
        for (language, words) in [("en", ["servers", "other devices", "only if you turned that on"]), ("ru", ["серверах", "устройствах", "только если Вы включили"])] {
            let strings = Strings(language: language)
            for word in words { XCTAssertTrue(strings("HiddenChats.About.Footer").contains(word), "\(language): \(word)") }
            for key in Strings.hiddenTexts.keys {
                let text = strings(key)
                XCTAssertNotEqual(text, key)
                for word in ["Mac", "⌘", "Finder", "Dock"] { XCTAssertFalse(text.contains(word), "\(language) \(key): \(text)") }
                if language == "ru" { XCTAssertNotNil(text.range(of: "[А-Яа-я]", options: .regularExpression), key) }
            }
        }
    }
}
