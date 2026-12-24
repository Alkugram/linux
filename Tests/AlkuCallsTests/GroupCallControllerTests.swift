@testable import AlkuCalls
import AlkuCore
import Foundation
import TDClient
import XCTest

final class GroupCallControllerTests: XCTestCase {
    var server: ScriptedGroupServer!
    var engine: FakeGroupEngine!
    var controller: GroupCallController!
    var problems: [GroupCallController.Problem] = []
    var sounds: [GroupCallController.Sound] = []

    override func setUp() { connect(ScriptedGroupServer()) }

    override func tearDownWithError() throws {
        // Every request of every test fits TDLib's schema.
        let schema = try XCTUnwrap(TDSchema.shared, "no td_api.tl")
        for request in server.requests { XCTAssertEqual(schema.problems(request), [], request.type) }
    }

    func connect(_ server: ScriptedGroupServer) {
        self.server = server
        engine = FakeGroupEngine()
        problems = []; sounds = []
        controller = GroupCallController(engine: engine, cameras: FakeCallEngine(), ownId: 1, send: { server.send($0, $1) })
        server.onUpdate = { [unowned controller] in controller!.handle($0) }
        controller.onProblem = { [unowned self] in problems.append($0) }
        controller.onSound = { [unowned self] in sounds.append($0) }
    }
    func requests(_ type: String) -> [TDObject] { server.requests.filter { $0.type == type } }
    func wait(_ seconds: Double) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
    func join() {
        controller.join(chatId: -100, groupCallId: 5)
        engine.media?.emit(.network(connected: true))
    }

    func testTheMicrophoneIsOpenWhileTheKeyIsHeld() throws {
        controller.holdToTalk(true)
        XCTAssertFalse(controller.holdsToTalk, "no call")
        join()
        let media = try XCTUnwrap(engine.media)
        controller.holdToTalk(true)
        XCTAssertTrue(media.microphone)
        XCTAssertEqual(controller.state?.muted, false)
        controller.holdToTalk(true) // a repeat
        controller.holdToTalk(false)
        XCTAssertFalse(media.microphone)
        XCTAssertEqual(controller.state?.muted, true)
        XCTAssertEqual(requests("toggleGroupCallParticipantIsMuted").map { $0.bool("is_muted") }, [false, true])
        // Opened with the button, it stays open after the key.
        controller.toggleMute()
        controller.holdToTalk(true)
        controller.holdToTalk(false)
        XCTAssertTrue(media.microphone)
        // Muted with the button while the key is held: letting go changes nothing.
        controller.toggleMute()
        controller.holdToTalk(true)
        controller.toggleMute()
        controller.holdToTalk(false)
        XCTAssertFalse(media.microphone)
        XCTAssertFalse(controller.holdsToTalk)
    }

    func testNothingJoinsByItself() {
        // Everything TDLib may say about a call the user has not clicked.
        server.change([:])
        server.change(["is_joined": true, "need_rejoin": true])
        server.person(2)
        controller.handle(TDObject("updateChatVideoChat", ["chat_id": -100, "video_chat": ["@type": "videoChat", "group_call_id": 5, "has_participants": true] as [String: Any]]))
        XCTAssertNil(controller.state)
        XCTAssertNil(engine.media)
        XCTAssertEqual(server.requests.count, 0)
    }

    func testJoinsMutedAndTheMicrophoneOpensOnlyOnUnmute() throws {
        controller.join(chatId: -100, groupCallId: 5, inviteHash: "hash")
        let request = try XCTUnwrap(requests("joinVideoChat").first), parameters = try XCTUnwrap(request.object("join_parameters"))
        XCTAssertTrue(parameters.bool("is_muted"))
        XCTAssertFalse(parameters.bool("is_my_video_enabled"))
        XCTAssertEqual(parameters.int("audio_source_id"), 4_000_000_000 - 4_294_967_296)
        XCTAssertEqual(request.string("invite_hash"), "hash")
        XCTAssertEqual(controller.state?.phase, .connecting)
        let media = try XCTUnwrap(engine.media)
        XCTAssertEqual(media.response, "{\"transport\":{}}")
        controller.toggleMute()
        XCTAssertFalse(media.microphone, "not while connecting")
        media.emit(.network(connected: true))
        XCTAssertEqual(controller.state?.phase, .connected)
        XCTAssertEqual(controller.state?.muted, true)
        XCTAssertFalse(media.microphone)

        // The server says "unmuted": the microphone stays closed.
        server.person(1, ["is_muted_for_all_users": false])
        XCTAssertFalse(media.microphone)
        XCTAssertEqual(controller.state?.muted, true)

        controller.toggleMute()
        XCTAssertTrue(media.microphone)
        XCTAssertEqual(requests("toggleGroupCallParticipantIsMuted").last?.bool("is_muted"), false)
        controller.toggleMute()
        XCTAssertFalse(media.microphone)
        XCTAssertEqual(requests("toggleGroupCallParticipantIsMuted").last?.bool("is_muted"), true)
        XCTAssertEqual(sounds, [.joined, .unmuted])
    }

    func testAnAdministratorMutes() throws {
        join()
        controller.toggleMute()
        let media = try XCTUnwrap(engine.media)
        XCTAssertTrue(media.microphone)
        server.person(1, ["is_muted_for_all_users": true, "can_unmute_self": false])
        XCTAssertFalse(media.microphone)
        XCTAssertEqual(controller.state?.canUnmute, false)
        controller.toggleMute()
        XCTAssertFalse(media.microphone, "raises the hand instead")
        XCTAssertEqual(requests("toggleGroupCallParticipantIsHandRaised").last?.bool("is_hand_raised"), true)
        XCTAssertEqual(controller.state?.handRaised, true)
        // Allowed to speak again: still the user's click opens it.
        server.person(1, ["is_muted_for_all_users": true, "can_unmute_self": true, "is_hand_raised": false])
        XCTAssertFalse(media.microphone)
        controller.toggleMute()
        XCTAssertTrue(media.microphone)
    }

    func testSilentRunsRefuse() {
        controller.isAllowed = false
        controller.join(chatId: -100, groupCallId: 5)
        controller.create(chatId: -100)
        XCTAssertNil(controller.state)
        XCTAssertEqual(server.requests.count, 0)
        XCTAssertNil(engine.media)
    }

    func testPeople() throws {
        join()
        server.person(2, ["order": "9"])
        server.person(3, ["order": "7", "volume_level": 5000])
        server.person(-200, ["order": "8"])
        XCTAssertEqual(controller.state?.participants.map(\.peerId), [2, -200, 3, 1])
        XCTAssertEqual(engine.media?.volumes, [3: 0.5])
        server.person(2, ["order": ""])
        XCTAssertEqual(controller.state?.participants.map(\.peerId), [-200, 3, 1])

        controller.setMuted(3, true)
        XCTAssertEqual(engine.media?.volumes[3], 0, "muted for the user only")
        controller.setMuted(3, false)
        XCTAssertEqual(engine.media?.volumes[3], 0.5)
        controller.setVolume(3, 1.2, final: false)
        XCTAssertEqual(engine.media?.volumes[3], 1.2)
        XCTAssertEqual(requests("setGroupCallParticipantVolumeLevel").count, 0)
        controller.setVolume(3, 1.5, final: true)
        XCTAssertEqual(requests("setGroupCallParticipantVolumeLevel").first?.int("volume_level"), 15000)
        controller.setVolume(3, 0, final: true)
        XCTAssertEqual(controller.state?.participants.first { $0.peerId == 3 }?.isMutedForMe, true)
    }

    func testLevels() throws {
        join()
        server.person(2)
        let media = try XCTUnwrap(engine.media)
        var heard: [Int64: Float] = [:]
        controller.onLevels = { heard = $0 }
        media.emit(.levels([GroupCallLevel(source: 0, level: 0, voice: false), GroupCallLevel(source: 2, level: 0.6, voice: true)]))
        XCTAssertEqual(heard, [1: 0, 2: 0.6])
        XCTAssertEqual(controller.state?.participants.first { $0.peerId == 2 }?.isSpeaking, true)
        media.emit(.levels([GroupCallLevel(source: 2, level: 0, voice: false)]))
        XCTAssertEqual(controller.state?.participants.first { $0.peerId == 2 }?.isSpeaking, true, "a pause")
        wait(0.8)
        media.emit(.levels([]))
        XCTAssertEqual(controller.state?.participants.first { $0.peerId == 2 }?.isSpeaking, false)
    }

    func testUnknownPeople() throws {
        join()
        let media = try XCTUnwrap(engine.media)
        server.person(2)
        media.emit(.unknown(request: 1, sources: [2]))
        XCTAssertEqual(media.described[1], [2: 2])
        media.emit(.unknown(request: 2, sources: [3]))
        XCTAssertNil(media.described[2])
        server.person(3) // TDLib has found them
        XCTAssertEqual(media.described[2], [3: 3])
        media.emit(.unknown(request: 3, sources: [77]))
        wait(2.2)
        XCTAssertEqual(media.described[3], [77: 0], "heard without a name")
    }

    func testVideos() throws {
        join()
        let media = try XCTUnwrap(engine.media)
        server.person(2, ["video_info": ScriptedGroupServer.video("two", base: -5), "screen_sharing_video_info": ScriptedGroupServer.video("screen", base: 50), "screen_sharing_audio_source_id": 22])
        controller.show([GroupVideoWish(endpoint: "two", maximum: .medium), GroupVideoWish(endpoint: "screen", minimum: .full, maximum: .full)])
        XCTAssertEqual(media.videos.map(\.endpoint), ["two", "screen"])
        XCTAssertEqual(media.videos.map(\.audioSource), [2, 22])
        XCTAssertEqual(media.videos.first?.sources.first, .init(semantics: "SIM", ids: [4_294_967_291, 4_294_967_292, 4_294_967_293]))
        XCTAssertEqual(media.videos.last?.minimum, .full)
        XCTAssertNotNil(controller.frames("two"))
        XCTAssertNotNil(media.outputs["two"])
        server.person(2, ["video_info": NSNull()])
        XCTAssertEqual(media.videos.map(\.endpoint), ["screen"])
        XCTAssertNil(media.outputs["two"])

        controller.toggleCamera()
        XCTAssertNotNil(media.camera)
        XCTAssertEqual(requests("toggleGroupCallIsMyVideoEnabled").last?.bool("is_my_video_enabled"), true)
        controller.show([GroupVideoWish(endpoint: "own", maximum: .full)])
        XCTAssertEqual(media.videos, [], "the own camera is not asked for")
        XCTAssertTrue(controller.frames("own") === controller.camera?.frames)
        controller.toggleCamera()
        XCTAssertNil(media.camera)
        XCTAssertEqual(controller.state?.videoOn, false)
    }

    func testRejoin() throws {
        join()
        controller.toggleMute()
        let first = try XCTUnwrap(engine.media)
        server.change(["is_joined": false, "need_rejoin": true])
        let second = try XCTUnwrap(engine.media)
        XCTAssertFalse(first === second)
        XCTAssertTrue(first.stopped)
        XCTAssertEqual(requests("joinVideoChat").count, 2)
        XCTAssertEqual(requests("joinVideoChat").last?.object("join_parameters")?.bool("is_muted"), false)
        XCTAssertTrue(second.microphone, "the user had opened it")
        first.emit(.network(connected: true))
        XCTAssertEqual(controller.state?.phase, .connecting, "the old connection is not listened to")
    }

    func testRefusals() {
        server.refusals["joinVideoChat"] = ["GROUPCALL_SSRC_DUPLICATE_MUCH", "GROUPCALL_FORBIDDEN"]
        controller.join(chatId: -100, groupCallId: 5)
        XCTAssertEqual(engine.all.count, 2, "another audio source")
        XCTAssertEqual(controller.state?.end, .failed("GROUPCALL_FORBIDDEN"))
        XCTAssertTrue(engine.all.allSatisfy(\.stopped))
    }

    func testLeavingAndEnding() {
        join()
        controller.toggleMute()
        controller.leave()
        XCTAssertNil(controller.state)
        XCTAssertEqual(engine.media?.stopped, true)
        XCTAssertEqual(requests("leaveGroupCall").count, 1)
        XCTAssertEqual(requests("endGroupCall").count, 0)

        connect(ScriptedGroupServer(canManage: true))
        join()
        controller.leave(endForAll: true)
        XCTAssertEqual(requests("endGroupCall").count, 1)

        connect(ScriptedGroupServer())
        join()
        server.change(["is_active": false])
        XCTAssertEqual(controller.state?.end, .finished)
        XCTAssertEqual(engine.media?.stopped, true)
    }

    func testAnotherCallAsks() {
        join()
        var asked: (() -> Void)?
        controller.onReplace = { current, next, proceed in
            XCTAssertEqual([current, next], [-100, -101])
            asked = proceed
        }
        controller.join(chatId: -101, groupCallId: 6)
        XCTAssertEqual(engine.all.count, 1)
        XCTAssertEqual(controller.state?.chatId, -100)
        asked?()
        XCTAssertEqual(controller.state?.chatId, -101)
        XCTAssertEqual(requests("leaveGroupCall").count, 1)
    }

    func testCreateScheduleAndStart() throws {
        let start = Date(timeIntervalSince1970: 2_000_000_000)
        controller.create(chatId: -100, title: "Plan", start: start, joinAs: -100)
        XCTAssertEqual(requests("setVideoChatDefaultParticipant").count, 1)
        XCTAssertEqual(requests("createVideoChat").first?.int("start_date"), 2_000_000_000)
        XCTAssertEqual(controller.state?.phase, .scheduled)
        XCTAssertEqual(controller.state?.info.scheduled, start)
        XCTAssertNil(engine.media, "nothing runs before the start")
        controller.toggleReminder()
        XCTAssertEqual(requests("toggleVideoChatEnabledStartNotification").first?.bool("enabled_start_notification"), true)
        controller.startScheduled()
        XCTAssertEqual(requests("joinVideoChat").count, 1)
        XCTAssertEqual(GroupParticipant.peer(requests("joinVideoChat").first?.object("participant_id")), -100)
        XCTAssertEqual(engine.media?.microphone, false)
    }

    func testStream() throws {
        connect(ScriptedGroupServer(stream: true))
        var playing: [Int64?] = []
        controller.onStream = { playing.append($0) }
        controller.join(chatId: -100, groupCallId: 5)
        XCTAssertEqual(controller.state?.phase, .connected)
        XCTAssertEqual(playing, [5])
        XCTAssertNil(controller.media)
        controller.toggleMute()
        XCTAssertEqual(controller.state?.muted, true, "nobody speaks in a stream")
        controller.leave()
        XCTAssertEqual(playing, [5, nil])
    }

    func testSettingsMessagesAndLinks() {
        connect(ScriptedGroupServer(canManage: true))
        join()
        controller.setTitle("New"); controller.setMutesNew(true); controller.setMessagesAllowed(false)
        controller.startRecording(title: "R", video: true, portrait: false)
        XCTAssertEqual(controller.state?.info.title, "New")
        XCTAssertEqual(controller.state?.info.recordsVideo, true)
        controller.stopRecording(); controller.revokeLinks(); controller.invite([7, 8])
        controller.messageLife = 0.1
        controller.sendMessage("  hi ")
        controller.sendMessage("   ")
        XCTAssertEqual(controller.state?.messages.map(\.text), ["hi"])
        wait(0.2)
        XCTAssertEqual(controller.state?.messages.count, 0)
        var links: [String?] = []
        controller.link(speaker: false) { links.append($0) }
        controller.link(speaker: true) { links.append($0) }
        XCTAssertEqual(links, ["https://t.me/example?videochat", "https://t.me/example?videochat=speaker"])
        controller.setJoinAs(-100)
        XCTAssertEqual(requests("joinVideoChat").count, 2)
        XCTAssertEqual(controller.state?.muted, true)
        XCTAssertEqual(problems, [])
    }

    func testNoLibrary() {
        controller = GroupCallController(engine: nil, engineProblem: "none", ownId: 1, send: { [unowned self] in server.send($0, $1) })
        controller.onProblem = { [unowned self] in problems.append($0) }
        controller.join(chatId: -100, groupCallId: 5)
        XCTAssertEqual(problems, [.noEngine("none")])
        XCTAssertEqual(requests("joinVideoChat").count, 0)
    }

    // MARK: Conference calls

    func testAConferenceCallIsJoinedMutedAndEncrypted() throws {
        var asked: [TDObject] = []
        controller.answer = { request in asked.append(request); return TDObject("data", ["data": Data("sealed".utf8).base64EncodedString()]) }
        controller.join(.link("https://t.me/call/example"))
        let request = try XCTUnwrap(requests("joinGroupCall").first), media = try XCTUnwrap(engine.media), crypt = try XCTUnwrap(media.config.crypt)
        XCTAssertEqual(request.object("join_parameters")?.bool("is_muted"), true)
        XCTAssertFalse(media.microphone)
        let state = try XCTUnwrap(controller.state)
        XCTAssertTrue(state.isConference)
        // What TDLib said before its answer is not lost.
        XCTAssertEqual(state.info.id, 5)
        XCTAssertEqual(state.emojis.count, 4)
        XCTAssertEqual(state.participants.map(\.peerId), [1])
        XCTAssertEqual(crypt(GroupCallFrame(data: Data([1, 2, 3]), encrypts: true, prefix: 1)), Data("sealed".utf8))
        XCTAssertNil(crypt(GroupCallFrame(data: Data([1]), encrypts: false)), "from nobody known")
        XCTAssertNotNil(crypt(GroupCallFrame(data: Data([1]), encrypts: false, userId: 7)))
        XCTAssertEqual(asked.map(\.type), ["encryptGroupCallData", "decryptGroupCallData"])
        XCTAssertEqual(asked[0].int("unencrypted_prefix_size"), 1)
        let schema = try XCTUnwrap(TDSchema.shared)
        for request in asked { XCTAssertEqual(schema.problems(request), []) }
        // Refused by TDLib: dropped, never sent as it is.
        controller.answer = nil
        controller.leave()
        XCTAssertEqual(requests("leaveGroupCall").count, 1)
    }

    func testAFrameThatTDLibRefusesIsDropped() {
        let cipher = ConferenceCipher { _ in TDObject("error", ["code": 400, "message": "no"]) }
        XCTAssertNil(cipher.crypt(GroupCallFrame(data: Data([1]), encrypts: true)))
        cipher.groupCallId = 5
        XCTAssertNil(cipher.crypt(GroupCallFrame(data: Data([1]), encrypts: true)))
    }

    func testANewConferenceCallsPeopleAndIsJoinedAgainByItsLink() throws {
        controller.answer = { _ in nil }
        controller.join(.new) { [unowned self] in controller.invite([7, 8]) }
        XCTAssertEqual(requests("createGroupCall").count, 1)
        XCTAssertEqual(requests("inviteGroupCallParticipant").compactMap { $0.int("user_id") }, [7, 8])
        XCTAssertEqual(controller.state?.info.isOwned, true)
        controller.ban(7)
        XCTAssertEqual(requests("banGroupCallParticipants").count, 1)
        server.change(["need_rejoin": true])
        let again = try XCTUnwrap(requests("joinGroupCall").first?.object("input_group_call"))
        XCTAssertEqual(again.string("link"), "https://t.me/call/example")
        XCTAssertEqual(requests("createGroupCall").count, 1)
    }

    func testWithoutEncryptionNothingIsJoined() {
        controller.join(.link("https://t.me/call/example"))
        XCTAssertNil(controller.state)
        XCTAssertEqual(server.requests.count, 0)
        XCTAssertEqual(problems.count, 1)
    }
}
