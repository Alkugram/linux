import AlkuCalls
@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import TDClient
import XCTest

final class GroupCallScreenTests: XCTestCase {
    var account: Account!
    var server: ScriptedGroupServer!
    var engine: FakeGroupEngine!
    var controller: GroupCallController!
    var screen: GroupCallScreenLibrary!

    override func setUp() { connect() }

    func connect(_ server: ScriptedGroupServer = ScriptedGroupServer(ownId: 1000)) {
        account = Account(config: AccountConfig(directory: FileManager.default.temporaryDirectory.appendingPathComponent("group-\(UUID().uuidString)"),
                                                testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: FakeTDServer()))
        for update in Demo.updates() { account.store.apply(update) }
        let palette = Palette.builtIn("nightAccent")!
        self.server = server
        engine = FakeGroupEngine()
        controller = GroupCallController(engine: engine, cameras: FakeCallEngine(), ownId: 1000, send: { server.send($0, $1) })
        screen = GroupCallScreenLibrary(account: account, controller: controller, avatars: Avatars(account: account, palette: palette, scale: 1), strings: Strings(language: "en"),
                                        icons: AppTheme(palette: palette, scale: 1).icons, scale: 1)
        server.onUpdate = { [unowned controller] in controller!.handle($0) }
        controller.onChange = { [unowned screen] in screen!.update($0) }
    }
    func join() {
        controller.join(chatId: 3001, groupCallId: 5)
        engine.media?.emit(.network(connected: true))
    }
    func field(_ name: String) -> Value? { if case let .record(record) = screen.record() { return record[name] }; return nil }
    func list(_ name: String) -> [LoomRecord] { (field(name)?.asList ?? []).compactMap { if case let .record(r) = $0 { return r }; return nil } }

    func testDocumentsCompile() throws {
        _ = try Screens.compile("calls.groupcall", libraries: Screens.declarations(GroupCallScreenLibrary.names))
        _ = try Screens.compile("calls.groupsettings", libraries: Screens.declarations(["calls", "groupcall", "time", "ui"]))
        _ = try Screens.compile("calls.displayas", libraries: Screens.declarations(["calls", "dateSelector", "time", "ui"]))
        _ = try Screens.compile("calls.rtmpstart", libraries: Screens.declarations(["rtmp", "ui"]))
        _ = try Screens.compile("calls.joinconference", libraries: Screens.declarations(["calls", "ui"]))
        _ = try Screens.compile("calls.groupinvitelink", libraries: Screens.declarations(["groupCallInviteLink", "ui"]))
        _ = try Screens.compile("calls.joinvoicechat", libraries: Screens.declarations(["ui"]))
    }

    func testSoundsAndAnimationsAreThere() {
        for name in ["call_up", "call_down", "reconnecting", "voip_group_unmuted", "voip_group_recording_started"] { XCTAssertNotNil(GroupCallScreenLibrary.sound(name), name) }
        for name in ["voice_chat_mute", "voice_chat_unmute", "voice_chat_hand_off", "voice_chat_raise_hand_1", "voice_chat_raise_hand_7", "cameraon", "cameraoff", "group_call_minmax"] {
            XCTAssertNotNil(AuthAnimationLayer.path(name), name)
        }
    }

    // MARK: Tiles

    func testTiles() {
        let area = CGSize(width: 600, height: 400)
        XCTAssertEqual(GroupCallTiles.frames(1, wide: true, in: area), [CGRect(x: 0, y: 0, width: 600, height: 400)])
        let two = GroupCallTiles.frames(2, wide: false, in: area)
        XCTAssertEqual(two[0].maxX + GroupCallTiles.gap, two[1].minX)
        XCTAssertEqual(two[0].height, 400)
        for count in 2...12 {
            for wide in [true, false] {
                let tiles = GroupCallTiles.frames(count, wide: wide, in: area)
                XCTAssertEqual(tiles.count, count)
                for (i, a) in tiles.enumerated() {
                    XCTAssertLessThanOrEqual(a.maxX, area.width + 1, // the Mac's rounding
                                              "\(count) \(wide)")
                    for b in tiles[(i + 1)...] { XCTAssertFalse(a.intersects(b), "\(count) \(wide): \(a) \(b)") }
                }
            }
        }
        // A pinned one fills the area, the others wait outside.
        let pinned = GroupCallTiles.frames(4, wide: true, in: area, pinned: 2)
        XCTAssertEqual(pinned[2], CGRect(origin: .zero, size: area))
        for i in [0, 1, 3] { XCTAssertFalse(pinned[i].intersects(pinned[2])) }
        XCTAssertEqual(GroupCallTiles.frames(3, wide: true, in: .zero), [])
    }

    // MARK: The round button

    func testSpeakIcon() {
        let muted = GroupCallSpeakIcon()
        var open = muted
        open.isMuted = false
        XCTAssertEqual(muted.initial, .last("voice_chat_mute"))
        XCTAssertEqual(open.change(from: muted), .play("voice_chat_unmute"))
        XCTAssertEqual(muted.change(from: open), .play("voice_chat_mute"))
        XCTAssertNil(muted.change(from: muted))
        var locked = muted
        locked.raisesHand = true
        XCTAssertEqual(locked.change(from: muted), .play("voice_chat_hand_on_muted"))
        var planned = muted
        planned.scheduled = true
        XCTAssertEqual(planned.initial, .last("voice_chat_set_reminder"))
        XCTAssertEqual(muted.change(from: planned), .play("voice_chat_set_reminder_to_mute"))
        planned.canManage = true
        XCTAssertEqual(planned.initial, .first("voice_chat_start_chat_to_mute"))
    }

    // MARK: What the document shows

    func testStates() {
        XCTAssertEqual(field("ready"), .bool(false))
        controller.join(chatId: 3001, groupCallId: 5)
        XCTAssertEqual(field("networkState")?.text, "connecting")
        XCTAssertEqual(field("blobState")?.text, "connecting")
        engine.media?.emit(.network(connected: true))
        XCTAssertEqual(field("networkState")?.text, "connected")
        XCTAssertEqual(field("isMuted"), .bool(true))
        XCTAssertEqual(field("blobState")?.text, "muted")
        controller.toggleMute()
        XCTAssertEqual(field("blobState")?.text, "unmuted")
        XCTAssertEqual(field("title")?.text, account.store.chats[3001]?.title)
        XCTAssertEqual(field("canShareScreen"), .bool(false))
    }

    func testLockedAndHand() {
        connect(ScriptedGroupServer(ownId: 1000))
        server.call["mute_new_participants"] = true
        join()
        XCTAssertEqual(field("cantUnmute"), .bool(true))
        XCTAssertEqual(field("blobState")?.text, "disabled")
        XCTAssertEqual(field("raisedHand"), .bool(false))
        controller.toggleMute()
        XCTAssertEqual(field("raisedHand"), .bool(true))
        XCTAssertEqual(field("isMuted"), .bool(true))
    }

    func testMembersTellWhatTheyDo() {
        join()
        server.person(2001, ["bio": "Bio"])
        server.person(2002, ["is_speaking": true, "volume_level": 15000])
        server.person(2003, ["is_muted_for_all_users": true, "is_hand_raised": true])
        server.person(2004, ["is_muted_for_current_user": true])
        let members = Dictionary(uniqueKeysWithValues: list("members").map { ($0["key"]?.text ?? "", $0) })
        XCTAssertEqual(members.count, 5)
        XCTAssertEqual(members["2001"]?["statusText"]?.text, "Bio")
        XCTAssertEqual(members["2002"]?["statusColor"]?.text, "green")
        XCTAssertEqual(members["2002"]?["volumeText"]?.text, "150%")
        XCTAssertEqual(members["2002"]?["buttonIcon"]?.text, "gc.smallSpeaking")
        XCTAssertEqual(members["2003"]?["buttonIcon"]?.text, "gc.smallRaisedHand")
        XCTAssertEqual(members["2004"]?["statusColor"]?.text, "red")
    }

    func testVideosAreAskedForBySizeAndPinning() {
        join()
        screen.size = CGSize(width: 1000, height: 700)
        for i in 0..<3 { server.person(2001 + Int64(i), ["video_info": ScriptedGroupServer.video("cam\(i)", base: Int64(100 + i * 20))]) }
        XCTAssertEqual(list("videoTiles").count, 3)
        XCTAssertEqual(Set(engine.media!.videos.map(\.endpoint)), ["cam0", "cam1", "cam2"])
        screen.pin("cam1")
        // Asked for as the document draws it.
        _ = screen.record()
        let quality = Dictionary(uniqueKeysWithValues: engine.media!.videos.map { ($0.endpoint, $0.maximum) })
        XCTAssertEqual(quality, ["cam0": .thumbnail, "cam1": .full, "cam2": .thumbnail])
        XCTAssertEqual(field("hasVerticalPeers"), .bool(true))
        XCTAssertEqual(list("members").filter { $0["isVertical"] == .bool(true) }.count, 2)
        // A shared screen comes to the front by itself, unless the user took it from there.
        screen.pin(nil)
        server.person(2004, ["screen_sharing_video_info": ScriptedGroupServer.video("desk", base: 400)])
        _ = screen.record()
        XCTAssertTrue(screen.isPinned("desk"))
        screen.pin(nil)
        server.change(["participant_count": 9])
        _ = screen.record()
        XCTAssertFalse(screen.isPinned("desk"))
        server.person(2004, ["screen_sharing_video_info": NSNull()])
        XCTAssertEqual(list("videoTiles").count, 3)
    }

    func testOwnPictureIsNotAskedFor() {
        join()
        controller.toggleCamera()
        XCTAssertEqual(list("videoTiles").count, 1)
        XCTAssertEqual(list("videoTiles").first?["name"], .null)
        XCTAssertEqual(engine.media?.videos.count, 0)
    }

    func testPlannedAndStream() {
        connect(ScriptedGroupServer(ownId: 1000, scheduled: Date().addingTimeInterval(4000)))
        controller.join(chatId: 3001, groupCallId: 5)
        XCTAssertEqual(field("isScheduled"), .bool(true))
        XCTAssertTrue(field("scheduleTimerText")!.text.hasPrefix("01:06:"), field("scheduleTimerText")!.text)
        XCTAssertNil(engine.media)
        connect(ScriptedGroupServer(ownId: 1000, stream: true))
        controller.join(chatId: 3001, groupCallId: 5)
        XCTAssertEqual(field("noStream"), .bool(true))
        XCTAssertEqual(list("videoTiles").count, 0)
        screen.setStream(CallFrames())
        XCTAssertEqual(field("noStream"), .bool(false))
        XCTAssertEqual(list("videoTiles").count, 1)
        XCTAssertEqual(list("members").count, 0)
    }

    func testCountdown() {
        XCTAssertEqual(screen.countdown(65), "01:05")
        XCTAssertEqual(screen.countdown(3725), "01:02:05")
        XCTAssertEqual(screen.countdown(-5), "00:05")
        XCTAssertEqual(screen.countdown(3 * 86400), "3 days")
    }
}
