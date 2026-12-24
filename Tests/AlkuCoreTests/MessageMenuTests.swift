import AlkuCore
import TDClient
import XCTest

final class MessageMenuTests: XCTestCase {
    func message(outgoing: Bool = false, text: String = "Hello", edited: Bool = false, service: Bool = false) -> HistoryMessage {
        let content: [String: Any] = service ? ["@type": "messageChatJoinByLink"]
            : ["@type": "messageText", "text": ["@type": "formattedText", "text": text] as [String: Any]]
        let fields: [String: Any] = [
            "@type": "message", "id": 5, "chat_id": 1, "date": 100, "is_outgoing": outgoing, "edit_date": edited ? 200 : 0,
            "sender_id": ["@type": "messageSenderUser", "user_id": 7] as [String: Any], "content": content,
        ]
        return HistoryMessage(TDObject(fields))
    }

    func ids(_ items: [MenuItem]) -> [String] { items.map(\.id) }

    func testIncomingMessageInAPrivateChatHasTheMacsOrder() {
        let items = MessageMenu.items(for: message(), canSend: true, isPrivate: true, canPin: true)
        XCTAssertEqual(ids(items), ["reply", "-", "copy", "-", "pin", "forward", "select", "-", "delete"])
        XCTAssertTrue(items.last!.destructive)
    }

    func testOutgoingEditedMessageInAGroupOffersEditLinkTheEditTimeAndEditHistory() {
        var m = message(outgoing: true, edited: true)
        m.edits = ["Helo"]
        let items = MessageMenu.items(for: m, canSend: true, isPrivate: false, canPin: false, canLink: true, editedAt: "edited 10:00")
        XCTAssertEqual(ids(items), ["reply", "-", "copy", "link", "-", "edit", "forward", "select", "-", "delete", "-", "edited", "-", "history"])
        XCTAssertEqual(items.first { $0.id == "edited" }?.kind, .info)
    }

    func testNoReplyWhereTheUserCannotPostAndNoCopyForServiceMessages() {
        let channel = MessageMenu.items(for: message(), canSend: false, isPrivate: false, canPin: false)
        XCTAssertFalse(ids(channel).contains("reply"))
        XCTAssertTrue(ids(channel).contains("report"))
        let service = MessageMenu.items(for: message(service: true), canSend: true, isPrivate: true, canPin: false)
        XCTAssertFalse(ids(service).contains("copy"))
        XCTAssertFalse(ids(service).contains("reply"))
        XCTAssertNotEqual(service.first?.kind, .separator)
    }

    func testNoCopyTextForMediaWithoutACaption() {
        let fields: [String: Any] = ["@type": "message", "id": 6, "chat_id": 1, "date": 100, "is_outgoing": false,
                                     "content": ["@type": "messageVideo", "caption": ["@type": "formattedText", "text": ""] as [String: Any]] as [String: Any]]
        let video = HistoryMessage(TDObject(fields))
        XCTAssertEqual(MessageMenu.copyText(video), "")
        XCTAssertFalse(ids(MessageMenu.items(for: video, canSend: true, isPrivate: false, canPin: false)).contains("copy"))
        XCTAssertEqual(MessageMenu.copyText(message(text: "Hi")), "Hi")
    }

    func testEditHistoryTextListsTheCurrentTextFirst() {
        var m = message(text: "Third")
        m.edits = ["First", "Second"]
        XCTAssertEqual(MessageMenu.editHistoryText(m), "— Now —\nThird\n\n— Version 2 —\nSecond\n\n— Version 1 —\nFirst")
    }

    func testAnIncomingSupergroupMessageWithoutAdminRightsMatchesTheMacsMenu() {
        // TDLib's messageProperties for someone else's message in a supergroup where the user is not an admin.
        let properties: [String: Any] = ["can_be_replied": true, "can_get_link": true, "can_be_forwarded": true,
                                         "can_be_pinned": false, "can_be_deleted_only_for_self": false, "can_be_deleted_for_all_users": false]
        let m = message()
        let p = MessagePermissions(properties: properties, message: m, isPrivate: false, isPinned: false)
        let items = MessageMenu.items(for: m, permissions: p)
        XCTAssertEqual(ids(items), ["reply", "-", "copy", "link", "-", "forward", "select", "-", "report", "-", "count"])
        XCTAssertEqual(items.map(\.icon), ["menu_reply", "", "menu_copy", "menu_copy_link", "", "menu_forward", "menu_select_messages", "",
                                          "menu_report", "", "menu_apps"])
        XCTAssertEqual(items.first { $0.id == "reply" }?.shortcut, "R")
        XCTAssertEqual(items.first { $0.id == "copy" }?.shortcut, "C")
        XCTAssertEqual(items.first { $0.id == "forward" }?.submenu, true)
        XCTAssertEqual(items.last?.fallback, "Сколько символов")
    }

    func testPropertiesDecideEditPinAndDelete() {
        let m = message(outgoing: true)
        let p = MessagePermissions(properties: ["can_be_edited": true, "can_be_pinned": true, "can_be_deleted_for_all_users": true],
                                   message: m, isPrivate: false, isPinned: true)
        let items = MessageMenu.items(for: m, permissions: p, characterCount: false)
        XCTAssertEqual(ids(items), ["copy", "-", "edit", "unpin", "select", "-", "delete"])
        XCTAssertEqual(items.first { $0.id == "edit" }?.shortcut, "E")
        XCTAssertEqual(items.last?.icon, "menu_delete")
    }

    func testCharacterCountAndShortcutText() {
        XCTAssertEqual(MessageMenu.characterCountText(message(text: "Привет, мир")), "11 символов, 2 слов")
        XCTAssertEqual(MessageMenu.shortcutText("r"), "Ctrl+R")
        XCTAssertEqual(MessageMenu.shortcutText("R", linux: false), "⌘R")
        XCTAssertEqual(MessageMenu.shortcutText(""), "")
    }

    func testChatMenu() {
        XCTAssertEqual(ids(MessageMenu.chatItems(muted: false, isPrivate: true, isChannel: false, isGroup: false)), ["info", "mute", "-", "clear", "delete"])
        XCTAssertEqual(ids(MessageMenu.chatItems(muted: true, isPrivate: false, isChannel: true, isGroup: false)), ["info", "unmute", "-", "clear", "leave"])
    }

    func testTheRestOfTheMenuStandsWhereTheMacPutsIt() {
        var p = MessagePermissions.guess(message(), canSend: true, isPrivate: false, canPin: false, canLink: true, canDeleteOthers: true)
        p.canSave = true
        var more = MessageExtras()
        more.canTranslate = true
        more.canCopyMedia = true
        more.albumPhotos = [5, 6]
        more.gifSaved = false
        more.stickerSet = 9
        more.stickerFavorite = true
        more.sound = .add
        more.emojiSets = [1]
        more.readers = MessageReaders()
        let items = MessageMenu.items(for: message(), permissions: p, characterCount: false, extras: more)
        XCTAssertEqual(ids(items), ["reply", "-", "translate", "copy", "link", "savePhotos", "gif.save", "stickerSet", "sticker.unfavorite", "sound.add", "copyMedia", "save", "-",
                                    "forward", "select", "-", "readers", "-", "report", "delete", "-", "emojiSets"])
        p.isProtected = true
        XCTAssertFalse(ids(MessageMenu.items(for: message(), permissions: p)).contains("copy"))
    }

    func testReadersPutThoseWhoReactedFirst() {
        var readers = MessageReaders()
        readers.take(viewers: TDObject("messageViewers", ["viewers": [["@type": "messageViewer", "user_id": 1, "view_date": 5], ["@type": "messageViewer", "user_id": 2, "view_date": 6]]]),
                     reactions: TDObject("addedReactions", ["total_count": 1, "reactions": [
                        ["@type": "addedReaction", "type": ["@type": "reactionTypeEmoji", "emoji": "🔥"], "sender_id": ["@type": "messageSenderUser", "user_id": 2], "date": 7] as [String: Any]]]))
        XCTAssertEqual(readers.people.map(\.id), [2, 1])
        XCTAssertEqual(readers.people.first?.reaction, "🔥")
        var date = MessageReaders()
        XCTAssertTrue(date.take(readDate: TDObject("messageReadDateRead", ["read_date": 9])))
        XCTAssertEqual(date.readDate, 9)
        XCTAssertFalse(date.take(readDate: TDObject("messageReadDateTooOld")))
        XCTAssertFalse(date.take(readDate: TDObject("messageReadDateUserPrivacyRestricted")))
        XCTAssertTrue(date.take(readDate: TDObject("messageReadDateMyPrivacyRestricted")))
    }
}
