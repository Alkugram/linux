@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import TDClient
import XCTest

@MainActor
final class WinEffectsTests: XCTestCase {
    func testConfettiFallsOut() {
        var confetti = Confetti(CGSize(width: 1000, height: 800))
        XCTAssertEqual(confetti.pieces.count, 150)
        var steps = 0
        while confetti.step(1.0 / 60), steps < 1200 { steps += 1 }
        XCTAssertTrue((60..<1200).contains(steps), "\(steps) frames")
        XCTAssertTrue(confetti.pieces.allSatisfy { $0.y >= 830 })
    }

    private func library() throws -> (ChatHistoryLibrary, Account) {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("win-\(UUID().uuidString)")
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        let demo = DemoServer()
        demo.log = { _ in }
        let account = Account(config: AccountConfig(directory: folder, testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: demo.server))
        demo.attach(account)
        for update in Demo.updates() { account.store.apply(update) }
        let palette = try XCTUnwrap(Palette.builtIn("day"))
        let history = ChatHistoryLibrary(account: account, palette: palette, avatars: Avatars(account: account, palette: palette, scale: 1), strings: Strings(language: "en"))
        history.loadsFromServer = false
        history.width = 700
        // The first layout loads the fonts, for longer than a message counts as new.
        history.show(3001)
        account.history.insert([message(1, ["@type": "messageText", "text": ["@type": "formattedText", "text": "warm"] as [String: Any]], outgoing: true, ago: 200)])
        history.show(2001)
        AnimatedMediaLayer.marks = [:]
        return (history, account)
    }

    private func sticker(_ id: Int, premium: Bool = false) -> [String: Any] {
        // A file on the disk: the animation is there at once.
        var file: [String: Any] = ["@type": "file", "id": id, "size": 10]
        file["local"] = ["@type": "localFile", "path": "/tmp/none-\(id).tgs", "is_downloading_completed": true] as [String: Any]
        var type: [String: Any] = ["@type": "stickerFullTypeRegular"]
        if premium { type["premium_animation"] = file }
        return ["@type": "sticker", "id": id, "set_id": 1, "width": 512, "height": 512, "emoji": "🎯", "format": ["@type": "stickerFormatTgs"], "full_type": type, "sticker": file]
    }

    private func message(_ id: Int, _ content: [String: Any], outgoing: Bool, ago: Int = 0) -> TDObject {
        TDObject("message", ["id": id, "chat_id": 2001, "date": Int(Date().timeIntervalSince1970) - ago, "is_outgoing": outgoing,
                             "sender_id": ["@type": "messageSenderUser", "user_id": outgoing ? 1000 : 2001] as [String: Any], "content": content])
    }

    private func dice(_ frame: Int, slot: Bool = false) -> [String: Any] {
        var state: [String: Any] = ["@type": "diceStickersRegular", "sticker": sticker(1)]
        if slot {
            state = ["@type": "diceStickersSlotMachine"]
            for (index, name) in ["background", "lever", "left_reel", "center_reel", "right_reel"].enumerated() { state[name] = sticker(10 + index) }
        }
        return ["@type": "messageDice", "emoji": slot ? "🎰" : "🎯", "value": 6, "success_animation_frame_number": frame, "initial_state": state, "final_state": state]
    }

    func testOnlyAWinThrownNowHasConfetti() throws {
        // Other tests in this process may have shown dice of the same numbers.
        AnimatedMediaLayer.played = []
        AnimatedMediaLayer.marks = [:]
        let (history, account) = try library()
        account.history.insert([
            message(1, dice(62), outgoing: false, ago: 100), message(2, dice(0), outgoing: true), message(3, dice(62), outgoing: false),
            message(4, dice(110, slot: true), outgoing: false), message(5, dice(110, slot: true), outgoing: true),
        ])
        history.show(2001)
        XCTAssertEqual(AnimatedMediaLayer.marks, ["dice2001:3#0": 62, "dice2001:5#4": 110])
        AnimatedMediaLayer.marks = [:]
        history.show(2001)
        XCTAssertTrue(AnimatedMediaLayer.marks.isEmpty, "once for a message")
    }

    func testPremiumStickers() async throws {
        let (history, account) = try library()
        let effects = MessageEffects(account: account, history: history)
        history.effects = effects
        history.loadsFromServer = true // takes the files on the disk; nothing else is asked for them
        let content: [String: Any] = ["@type": "messageSticker", "is_premium": true, "sticker": sticker(5, premium: true)]
        account.history.insert([message(1, content, outgoing: false, ago: 100), message(2, content, outgoing: false), message(3, ["@type": "messageSticker", "is_premium": false, "sticker": sticker(6)], outgoing: true)])
        history.show(2001)
        for _ in 0..<40 where effects.playing.isEmpty { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertEqual(effects.playing.map(\.message), [2], "only the one that has just come")
        guard !effects.playing.isEmpty else { return }
        XCTAssertTrue(effects.playing[0].isSticker && effects.playing[0].mirrored)
        // The first click plays it again, the next one is for the set.
        let old = try XCTUnwrap(account.history.messages(2001).first { $0.id == 1 }), plain = try XCTUnwrap(account.history.messages(2001).first { $0.id == 3 })
        XCTAssertTrue(effects.tapSticker(old))
        XCTAssertFalse(effects.tapSticker(old))
        XCTAssertFalse(effects.tapSticker(plain))
        let row = try XCTUnwrap(history.rows(forMessage: 2).first), frame = try XCTUnwrap(history.pictureFrame(row: row))
        XCTAssertEqual(MessageEffects.frame(frame, mirrored: true, isSticker: true).width, frame.width * 1.5)
    }

    func testAStickersReplyStandsBesideIt() throws {
        let (history, account) = try library()
        func reply(_ id: Int, outgoing: Bool) -> TDObject {
            var still = sticker(6)
            still["format"] = ["@type": "stickerFormatWebp"]
            var fields = message(id, ["@type": "messageSticker", "is_premium": false, "sticker": still], outgoing: outgoing).fields
            fields["reply_to"] = ["@type": "messageReplyToMessage", "chat_id": 2001, "message_id": 1] as [String: Any]
            return TDObject(fields)
        }
        account.history.insert([reply(10, outgoing: false), reply(11, outgoing: true)])
        history.show(2001)
        for (id, incoming) in [(Int64(10), true), (11, false)] {
            let row = try XCTUnwrap(history.rows(forMessage: id).first), picture = try XCTUnwrap(history.pictureFrame(row: row))
            guard case let .record(fields)? = history.presentations[row], case let .record(plate)? = fields["reply"],
                  let x = plate["x"]?.asDouble, let w = plate["w"]?.asDouble else { XCTFail("no reply at \(id)"); continue }
            if incoming { XCTAssertEqual(CGFloat(x), picture.maxX + 6) } else { XCTAssertEqual(CGFloat(x + w), picture.minX - 6) }
            XCTAssertLessThanOrEqual(CGFloat(w), picture.width - 22)
            XCTAssertNotEqual(plate["outer"], .string("clear"))
        }
    }
}
