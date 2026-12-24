@testable import AlkuLoom
import XCTest

final class ProfileModelTests: XCTestCase {
    func ids(_ actions: [ProfileModel.Action]) -> [String] { actions.map(\.id) }

    func testActionRowFollowsTheMacsLayout() {
        // Three buttons: 42-point gaps when they fit, columns at most 74 wide.
        let three = ProfileModel.actionRow(bandWidth: 380, count: 3)
        XCTAssertEqual(three.column, 74)
        XCTAssertEqual(three.gap, 22)
        XCTAssertEqual(three.width, 74 * 3 + 22 * 2)
        // Five in a narrow band: the gap shrinks to what is left.
        let five = ProfileModel.actionRow(bandWidth: 320, count: 5)
        XCTAssertEqual(five.column + five.gap, 54 + (320 - 32 - 5 * 54) / 4, accuracy: 0.001)
        XCTAssertEqual(ProfileModel.buttonsThatFit(bandWidth: 380), 5)
        XCTAssertEqual(ProfileModel.buttonsThatFit(bandWidth: 200), 3)
        XCTAssertEqual(ProfileModel.buttonsThatFit(bandWidth: 2000), 5)
    }

    func testUserButtons() {
        var peer = ProfileModel.Peer(kind: .user)
        peer.canCall = true
        peer.canVideo = true
        let wide = ProfileModel.actions(peer, fit: 5)
        XCTAssertEqual(ids(wide.shown), ["message", "call", "video", "mute", "more"])
        XCTAssertEqual(ids(wide.more), ["report", "secretChat"])
        // Open from the chat: no Message, and Search instead.
        peer.fromChat = true
        peer.isContact = true
        peer.muted = true
        let chat = ProfileModel.actions(peer, fit: 5)
        XCTAssertEqual(ids(chat.shown), ["call", "video", "unmute", "search", "more"])
        XCTAssertEqual(ids(chat.more), ["secretChat", "block"])
        // Too many for the band: the last go into More, before what is always there.
        peer.fromChat = false
        peer.isContact = false
        let narrow = ProfileModel.actions(peer, fit: 3)
        XCTAssertEqual(ids(narrow.shown), ["message", "call", "more"])
        XCTAssertEqual(ids(narrow.more), ["video", "unmute", "report", "secretChat"])
    }

    func testBotButtons() {
        var bot = ProfileModel.Peer(kind: .bot)
        bot.isPublic = true
        XCTAssertEqual(ids(ProfileModel.actions(bot, fit: 5).shown), ["message", "mute", "block", "more"])
        XCTAssertEqual(ids(ProfileModel.actions(bot, fit: 5).more), ["share", "report"])
        bot.isBlocked = true
        XCTAssertEqual(ids(ProfileModel.actions(bot, fit: 5).shown), ["message", "mute", "more"])
        XCTAssertEqual(ids(ProfileModel.actions(bot, fit: 5).more), ["unblock", "share", "report"])
    }

    func testGroupAndChannelButtons() {
        var group = ProfileModel.Peer(kind: .group)
        XCTAssertEqual(ids(ProfileModel.actions(group, fit: 5).shown), ["mute", "search", "leave", "more"])
        XCTAssertEqual(ids(ProfileModel.actions(group, fit: 5).more), ["report"])
        // An administrator leaves from More, where that comes last.
        group.isAdmin = true
        group.canVideoChat = true
        let admin = ProfileModel.actions(group, fit: 5)
        XCTAssertEqual(ids(admin.shown), ["videoChat", "mute", "search", "more"])
        XCTAssertEqual(ids(admin.more), ["report", "leave"])
        XCTAssertTrue(admin.more.last!.destructive)
        var channel = ProfileModel.Peer(kind: .channel)
        channel.isMember = false
        XCTAssertEqual(ids(ProfileModel.actions(channel, fit: 5).shown), ["mute", "search", "more"])
        XCTAssertEqual(ids(ProfileModel.actions(channel, fit: 5).more), ["join", "boosts", "report"])
        channel.isMember = true
        channel.hasDiscussion = true
        XCTAssertEqual(ids(ProfileModel.actions(channel, fit: 5).shown), ["mute", "discussion", "search", "leave", "more"])
    }

    func testSavedMessagesHasNoButtons() {
        var peer = ProfileModel.Peer(kind: .saved)
        peer.isSelf = true
        XCTAssertEqual(ProfileModel.actions(peer, fit: 5).shown, [])
    }

    func testTabsAndContent() {
        XCTAssertEqual(ProfileModel.tabs.map(\.id), ["media", "files", "links", "music", "voice", "gifs"])
        XCTAssertEqual(ProfileModel.tabs.first?.filter, "searchMessagesFilterPhotoAndVideo")
        XCTAssertEqual(ProfileModel.tab(forContent: "messageVideo", hasLink: false), "media")
        XCTAssertEqual(ProfileModel.tab(forContent: "messageVoiceNote", hasLink: false), "voice")
        XCTAssertEqual(ProfileModel.tab(forContent: "messageText", hasLink: true), "links")
        XCTAssertNil(ProfileModel.tab(forContent: "messageText", hasLink: false))
    }

    func testGrid() {
        let grid = ProfileModel.grid(width: 380)
        XCTAssertEqual(grid.columns, 4)
        XCTAssertEqual(grid.tile, 94)
        XCTAssertEqual(ProfileModel.grid(width: 200).columns, 3)
    }

    func testTexts() {
        XCTAssertEqual(ProfileModel.duration(47), "0:47")
        XCTAssertEqual(ProfileModel.duration(3725), "1:02:05")
        XCTAssertEqual(ProfileModel.size(512), "512 B")
        XCTAssertEqual(ProfileModel.size(1_468_006), "1.4 MB")
    }

    func testRegistrationEstimate() {
        // An anchor gives its own month; past the last anchor the month is "at least".
        XCTAssertEqual(RegistrationEstimate.monthString(userId: 805158066, russian: false), "≈ Jul 2019")
        XCTAssertEqual(RegistrationEstimate.monthString(userId: 9_999_999_999, russian: true)?.hasPrefix("≥ "), true)
        XCTAssertNil(RegistrationEstimate.monthString(userId: 0, russian: false))
        XCTAssertEqual(ProfileId.text(805158066, raw: nil, actionBar: nil, russian: false), "805158066 · ≈ Jul 2019")
    }
}
