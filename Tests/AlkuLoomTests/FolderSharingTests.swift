@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import TDClient
import XCTest

/// Shared folders, colour tags and suggested folders of Settings ▸ Chat Folders.
final class FolderSharingTests: SecurityTestCase {
    var answers: DemoSettings!
    var service: ChatFolderService!
    var sharing: FolderSharing!
    var editor: FolderEditorLibrary!
    var copied: [String] = []

    override func setUp() async throws {
        try await super.setUp()
        answers = DemoSettings(server, account: account)
        answers.begin()
        account.onRawUpdate = { [unowned self] in settings.take($0) }
        service = ChatFolderService(account: account)
        service.loadsFromServer = false
        service.log = { _ in }
        sharing = FolderSharing(account: account, strings: .shared, modals: modals, service: service)
        sharing.onCopy = { [unowned self] in copied.append($0) }
        settings.folderService = service
        settings.folderSharing = sharing
        editor = FolderEditorLibrary(account: account, strings: .shared, service: service)
        editor.sharing = sharing
        editor.tagColors = { FolderTags.colors(Palette.builtIn("day")!).map(\.rgbHex) }
        editor.install(into: libraries)
    }

    /// A folder of two groups and a person.
    private func makeFolder() async throws -> Int64 {
        var rules = ChatFolderRules(title: "Work")
        rules.included = [3001, 4001, 2001]
        return try await service.save(rules, id: nil)
    }

    func testALinkIsMadeNamedAndDeleted() async throws {
        let id = try await makeFolder()
        editor.begin(id)
        await settle("links") { sharing.links[id] != nil }
        XCTAssertEqual(sharing.links[id], [])
        let error = await editor.createLink()
        XCTAssertEqual(error, "")
        let link = try XCTUnwrap(sharing.links[id]?.first)
        XCTAssertEqual(Set(link.chats), [3001, 4001], "people cannot be shared")
        XCTAssertTrue(service.isShared(id))
        XCTAssertEqual(modals.top?.document, "folder.sharelink")
        await settle("the chats") { !server.requests("getChatsForChatFolderInviteLink").isEmpty }
        await settle()

        // One chat fewer, another name.
        let view = try XCTUnwrap(modals.top?.view)
        view.handle("renamed", [.string("For friends")])
        view.handle("pick", [.string("4001")])
        try XCTUnwrap(modals.top).press()
        await settle("saved") { !server.requests("editChatFolderInviteLink").isEmpty && !modals.isOpen }
        XCTAssertEqual(sharing.links[id]?.first?.name, "For friends")
        XCTAssertEqual(sharing.links[id]?.first?.chats, [3001])

        // The folder's window of links.
        await sharing.share(id)
        XCTAssertEqual(modals.top?.document, "folder.sharing")
        let deleted = await sharing.delete(try XCTUnwrap(sharing.links[id]?.first), of: id)
        XCTAssertTrue(deleted)
        XCTAssertEqual(sharing.links[id], [])
    }

    func testARefusedLinkTellsWhy() async throws {
        let id = try await makeFolder()
        server.fail("createChatFolderInviteLink", "INVITES_TOO_MUCH")
        editor.begin(id)
        await settle("links") { sharing.links[id] != nil }
        let error = await editor.createLink()
        XCTAssertEqual(error, "", "the limit's notice says it")
        XCTAssertTrue(modals.isOpen)
        server.fail("deleteChatFolderInviteLink", "NETWORK")
        let link = try XCTUnwrap(FolderSharing.Link(TDObject("chatFolderInviteLink", ["invite_link": "https://t.me/addlist/x", "name": "", "chat_ids": [3001]])))
        let deleted = await sharing.delete(link, of: id)
        XCTAssertFalse(deleted)
    }

    func testDeletingAsksWhichChatsToLeave() async throws {
        let id = try await makeFolder()
        await sharing.remove(id)
        XCTAssertEqual(modals.top?.document, "folder.sharing")
        XCTAssertTrue(account.store.folders.contains { $0.id == id }, "nothing before the button")
        modals.top?.view.handle("removeConfirmed")
        await settle("deleted") { !account.store.folders.contains { $0.id == id } }
    }

    func testTagsAreShownOverTheChats() async throws {
        let id = try await makeFolder()
        editor.begin(id)
        await settle("loaded") { editor.draft.title == "Work" }
        editor.setColor(3)
        var saved = ""
        editor.save { saved = $0 }
        await settle("saved") { saved == "ok" }
        XCTAssertEqual(service.color(id), 3)
        let palette = try XCTUnwrap(Palette.builtIn("day")), chat = try XCTUnwrap(account.store.chats[3001])
        func tags(_ list: ChatListKind) -> [Value] { FolderTags.tags(chat, in: list, listWidth: 380, store: account.store, service: service, palette: palette)?.tags.asList ?? [] }
        XCTAssertEqual(tags(.main).count, 0, "off")
        settings.perform("folders.setTags", [.bool(true)])
        await settle("on") { service.showsTags }
        XCTAssertEqual(tags(.main).count, 1)
        guard case let .record(tag)? = tags(.main).first else { return XCTFail("no tag") }
        XCTAssertEqual(tag["text"]?.asString, "WORK")
        XCTAssertEqual(tag["color"]?.asString, palette["peerAvatarGreenBottom"].rgbHex)
        XCTAssertEqual(tags(.folder(id)).count, 0, "not in the folder itself")
    }

    func testASuggestedFolderIsAdded() async throws {
        _ = try page("settings.folders")
        await settle("suggestions") { settings.recommendedFolders.count == 2 }
        settings.perform("folders.addRecommended", [.int(1)])
        await settle("added") { account.store.folders.contains { $0.title == "Bots" } }
        await settle("read again") { settings.recommendedFolders.count == 1 }
    }
}
