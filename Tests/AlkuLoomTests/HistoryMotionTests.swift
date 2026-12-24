@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import TDClient
import XCTest

/// Dice, message effects, inline bots and the state on stamps over pictures.
@MainActor
final class HistoryMotionTests: XCTestCase {
    var server: FakeTDServer!
    var account: Account!
    var history: ChatHistoryLibrary!
    let folder = FileManager.default.temporaryDirectory.appendingPathComponent("motion-\(UUID().uuidString)")

    override func setUp() async throws {
        server = FakeTDServer()
        account = Account(config: AccountConfig(directory: folder, testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: server))
        for update in Demo.updates() { account.store.apply(update) }
        let palette = try XCTUnwrap(Palette.builtIn("day"))
        history = ChatHistoryLibrary(account: account, palette: palette, avatars: Avatars(account: account, palette: palette, scale: 1), strings: Strings(language: "en"))
        history.show(3002)
    }

    func sticker(_ path: String) -> [String: Any] {
        ["@type": "sticker", "width": 512, "height": 512, "sticker": ["@type": "file", "id": abs(path.hashValue % 100_000) + 1, "local": ["@type": "localFile", "path": path, "is_downloading_completed": true] as [String: Any]] as [String: Any]]
    }
    func insert(_ id: Int64, ago: Int, outgoing: Bool = false, _ content: [String: Any], _ more: [String: Any] = [:]) {
        account.history.insert([TDObject("message", ["id": id, "chat_id": 3002, "date": Int(Date().timeIntervalSince1970) - ago, "is_outgoing": outgoing,
                                                    "sender_id": ["@type": "messageSenderUser", "user_id": outgoing ? 1000 : 2001] as [String: Any], "content": content].merging(more) { $1 })])
        history.show(3002)
    }
    func slots(_ id: Int64) -> [String] {
        history.rows(forMessage: id).flatMap { key -> [String] in
            guard case let .record(fields)? = history.presentations[key], case let .list(media)? = fields["media"] else { return [] }
            return media.compactMap { if case let .record(slot) = $0 { return slot["s"]?.asString } else { return nil } }
        }
    }
    func targets(_ id: Int64) -> [String] { history.rows(forMessage: id).flatMap { history.hits(row: $0) }.map(\.target) }

    func dice(_ value: Int) -> [String: Any] {
        ["@type": "messageDice", "emoji": "🎲", "value": value, "initial_state": ["@type": "diceStickersRegular", "sticker": sticker("/roll.tgs")] as [String: Any],
         "final_state": ["@type": "diceStickersRegular", "sticker": sticker("/four.tgs")] as [String: Any]]
    }

    func testDiceRollThenShowTheirValueOnce() {
        insert(900, ago: 0, dice(0))
        XCTAssertEqual(slots(900), ["anim:fit:/roll.tgs"])
        account.history.apply(TDObject("updateMessageContent", ["chat_id": 3002, "message_id": 900, "new_content": dice(4)]))
        history.show(3002)
        XCTAssertEqual(slots(900), ["anim:once:dice3002:900#0|/four.tgs"])
        XCTAssertFalse(AnimatedMediaLayer.played.contains("dice3002:900#0"))
        // An old one rests on its last frame from the start.
        insert(901, ago: 5000, dice(4))
        XCTAssertTrue(AnimatedMediaLayer.played.contains("dice3002:901#0"))
        XCTAssertTrue(targets(901).contains("dice:🎲"))
    }

    func testTheSlotMachineIsFiveAnimations() {
        var content = dice(64)
        content["emoji"] = "🎰"
        content["final_state"] = ["@type": "diceStickersSlotMachine"].merging(Dictionary(uniqueKeysWithValues: ["background", "lever", "left_reel", "center_reel", "right_reel"].map { ($0, sticker("/\($0).tgs") as Any) })) { a, _ in a } as [String: Any]
        insert(902, ago: 5000, content)
        XCTAssertEqual(slots(902).map { $0.components(separatedBy: "|/").last }, ["background.tgs", "lever.tgs", "left_reel.tgs", "center_reel.tgs", "right_reel.tgs"])
    }

    func testAnEffectIsAskedOnceAndPlays() async throws {
        server.on("getMessageEffect") { [unowned self] _ in
            TDObject("messageEffect", ["id": "77", "emoji": "🔥", "type": ["@type": "messageEffectTypeEmojiReaction", "effect_animation": self.sticker("/fire.tgs")] as [String: Any]])
        }
        let effects = MessageEffects(account: account, history: history)
        history.effects = effects
        insert(903, ago: 5000, ["@type": "messageText", "text": ["@type": "formattedText", "text": "Hurray"] as [String: Any]], ["effect_id": "77"])
        for _ in 0..<200 where !targets(903).contains("effect:3002:903") { try await Task.sleep(nanoseconds: 5_000_000); history.show(3002) }
        XCTAssertTrue(targets(903).contains("effect:3002:903"))
        XCTAssertEqual(server.requests("getMessageEffect").count, 1)
        XCTAssertEqual(TDSchema.shared?.problems(try XCTUnwrap(server.requests("getMessageEffect").last)) ?? [], [])
        XCTAssertEqual(effects.playing, []) // an old message's waits for a click
        effects.tap("effect:3002:903")
        for _ in 0..<200 where effects.playing.isEmpty { try await Task.sleep(nanoseconds: 5_000_000) }
        let playing = try XCTUnwrap(effects.playing.first)
        XCTAssertTrue(playing.slot.hasSuffix("|/fire.tgs") && playing.slot.hasPrefix("anim:onceflip:"))
        effects.tap("effect:3002:903") // not twice at once
        try await Task.sleep(nanoseconds: 20_000_000)
        XCTAssertEqual(effects.playing.count, 1)
        effects.finished(playing.id)
        XCTAssertEqual(effects.playing, [])
        withExtendedLifetime(effects) {}
    }

    func testViaBotPutsItsNameInTheComposer() {
        insert(904, ago: 100, ["@type": "messageText", "text": ["@type": "formattedText", "text": "Look"] as [String: Any]], ["via_bot_user_id": 2004])
        XCTAssertTrue(targets(904).contains("command:@weather_bot"), "\(targets(904))")
        insert(905, ago: 90, ["@type": "messageText", "text": ["@type": "formattedText", "text": "Again"] as [String: Any]], ["via_bot_user_id": 2004])
        XCTAssertFalse(targets(905).contains("command:@weather_bot")) // goes on the same series
    }

    func testAPictureThatFailedAsksToResend() {
        let photo: [String: Any] = ["@type": "messagePhoto", "photo": ["@type": "photo", "sizes": [["@type": "photoSize", "type": "x", "width": 800, "height": 600,
            "photo": ["@type": "file", "id": 7, "local": ["@type": "localFile", "path": "", "is_downloading_completed": false] as [String: Any]] as [String: Any]] as [String: Any]]] as [String: Any],
            "caption": ["@type": "formattedText", "text": ""] as [String: Any]]
        insert(906, ago: 60, outgoing: true, photo, ["sending_state": ["@type": "messageSendingStateFailed", "error": ["@type": "error", "code": 400, "message": "x"] as [String: Any]] as [String: Any]])
        XCTAssertEqual(targets(906).first, "failed:3002:906")
        insert(907, ago: 50, outgoing: true, photo)
        XCTAssertFalse(targets(907).contains { $0.hasPrefix("failed:") })
    }

    /// Settings ▸ Stickers and Emoji ▸ Loop: off, a sticker plays to its end each time it comes on screen and rests there.
    func testStickersStopAtTheirEndWithoutLoop() async throws {
        let path = try XCTUnwrap(AuthAnimationLayer.path("group_call_minmax"))
        func layer(_ loops: Bool, _ kind: String) -> AnimatedMediaLayer {
            let layer = AnimatedMediaLayer(allowed: { _ in true })
            layer.loops = { loops }
            layer.show("anim:\(kind):" + path, size: CGSize(width: 24, height: 24), scale: 1)
            layer.setPlayable(true)
            return layer
        }
        let once = layer(false, "sticker"), looping = layer(true, "sticker"), dice = layer(false, "fit")
        XCTAssertTrue(once.isMoving)
        for _ in 0..<1000 where once.isMoving { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertFalse(once.isMoving)
        XCTAssertNotNil(once.layer.contents)
        XCTAssertTrue(looping.isMoving)
        XCTAssertTrue(dice.isMoving, "a rolling die never stops by itself")
        once.setPlayable(false)
        once.setPlayable(true)
        XCTAssertTrue(once.isMoving, "it is on screen again")
        for layer in [once, looping, dice] { layer.setPlayable(false) }
        XCTAssertFalse(looping.isMoving)
    }

    func testMirroredFramesSwapTheirColumns() {
        XCTAssertEqual(AnimatedMediaLayer.mirrored([1, 1, 1, 1, 2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4], width: 2, height: 2), [2, 2, 2, 2, 1, 1, 1, 1, 4, 4, 4, 4, 3, 3, 3, 3])
    }

    func testACallCardCallsThePersonBack() throws {
        let strings = Strings(language: "en")
        let cards = HistoryCards(account: account, history: history, strings: strings, modals: ModalHost(strings: strings) { _, _ in throw CocoaError(.featureUnsupported) },
                                 viewer: MediaViewer(account: account, avatars: Avatars(account: account, palette: history.palette, scale: 1), strings: strings))
        var called: [String] = [], explained = 0
        cards.onCallBack = { called.append("\($0) \($1)") }
        cards.onCall = { _ in explained += 1 }
        let call: [String: Any] = ["@type": "messageCall", "is_video": true, "duration": 5, "discard_reason": ["@type": "callDiscardReasonHungUp"] as [String: Any]]
        account.history.insert([TDObject("message", ["id": 990, "chat_id": 2001, "date": 1_700_000_000, "is_outgoing": false, "sender_id": ["@type": "messageSenderUser", "user_id": 2001] as [String: Any], "content": call])])
        insert(991, ago: 30, call)
        XCTAssertTrue(targets(991).contains("call:3002:991"))
        XCTAssertTrue(cards.tap("call:2001:990"))
        XCTAssertEqual(called, ["2001 true"])
        XCTAssertTrue(cards.tap("call:3002:991")) // a group's cannot be called
        XCTAssertEqual(explained, 1)
        XCTAssertEqual(called.count, 1)
    }

    func testAlbumsAndTheirClicks() {
        func photo(_ id: Int) -> [String: Any] {
            ["@type": "messagePhoto", "photo": ["@type": "photo", "sizes": [["@type": "photoSize", "type": "x", "width": 800, "height": 600,
             "photo": ["@type": "file", "id": id, "local": ["@type": "localFile", "path": "", "is_downloading_completed": false] as [String: Any]] as [String: Any]] as [String: Any]]] as [String: Any],
             "caption": ["@type": "formattedText", "text": ""] as [String: Any]]
        }
        for id in 910...912 as ClosedRange<Int64> { insert(id, ago: 40, photo(Int(id)), ["media_album_id": "55"]) }
        XCTAssertEqual(history.rows(forMessage: 912), history.rows(forMessage: 910))
        XCTAssertEqual(Set(targets(910).filter { $0.hasPrefix("media:") }), ["media:3002:910", "media:3002:911", "media:3002:912"])
    }
}
