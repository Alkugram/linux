@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import TDClient
import XCTest

/// What is open over what, right of the chat list: the table of docs/profile-navigation.md.
final class PaneNavigationTests: XCTestCase {
    private let me: Int64 = 1000, chat: Int64 = 3001, person: Int64 = 2002, group: Int64 = 3002
    private func opened(_ steps: (inout PaneNavigation) -> Void) -> PaneNavigation { var state = PaneNavigation(); steps(&state); return state }

    func testTheHeaderOpensTheChatsProfileAndAMemberGoesOverIt() {
        var state = opened { $0.openChat(chat) }
        XCTAssertTrue(state.openProfile(chat))
        XCTAssertEqual(state.top, .profile(chat, fromChat: true))
        XCTAssertFalse(state.openProfile(chat), "the same profile shakes")
        XCTAssertTrue(state.openProfile(person))
        XCTAssertEqual(state.profiles, [.init(peer: chat, fromChat: true), .init(peer: person, fromChat: false)])
        state.back()
        XCTAssertEqual(state.top, .profile(chat, fromChat: true))
        state.back()
        XCTAssertEqual(state.pages, [.chat(chat)])
        state.back()
        XCTAssertNil(state.top)
        XCTAssertNil(state.back())
    }

    /// The user's report: another chat (or the same one) leaves the profile.
    func testAChatFromTheListClosesEverything() {
        for next in [chat, group] {
            var state = opened { $0.openChat(chat); _ = $0.openProfile(chat); _ = $0.openProfile(person) }
            state.openChat(next)
            XCTAssertEqual(state.pages, [.chat(next)])
        }
    }

    func testAChatOpenedFromAProfileLeadsBackToIt() {
        var state = opened { $0.openChat(chat); _ = $0.openProfile(chat); _ = $0.openProfile(person); $0.pushChat(group) }
        XCTAssertEqual(state.chat, group)
        _ = state.openProfile(group)
        XCTAssertEqual(state.top, .profile(group, fromChat: true))
        XCTAssertTrue(state.openProfile(person), "member, group in common, member: each is a page of its own")
        XCTAssertEqual(state.pages.count, 6)
        state.back(); state.back(); state.back()
        XCTAssertEqual(state.top, .profile(person, fromChat: false))
        XCTAssertEqual(state.chat, chat, "the first chat is under it again")
        state.pushChat(chat)
        state.pushChat(chat)
        XCTAssertEqual(state.pages.count, 4, "the chat on top is not opened twice")
    }

    func testSettingsLieOverTheProfileAndGiveItBack() {
        var state = opened { $0.openChat(chat); _ = $0.openProfile(chat); $0.openSettings() }
        XCTAssertFalse(state.isOverSettings)
        state.openSettings()
        XCTAssertEqual(state.pages.count, 3, "a section takes the place of the one before")
        state.leaveSettings()
        XCTAssertEqual(state.top, .profile(chat, fromChat: true))
    }

    func testOnesOwnProfileLiesOverTheSection() {
        var state = opened { $0.openChat(chat); $0.openSettings(); _ = $0.openProfile(me); $0.pushSettings(from: 1) }
        XCTAssertEqual(state.top, .settings(from: 1), "Edit")
        state.back()
        XCTAssertTrue(state.isOverSettings)
        var back = state
        back.back()
        XCTAssertEqual(back.top, .settings(from: 0))
        // Another tab of the window: the profile stays, and Back shows the section before the chat.
        state.leaveSettings()
        XCTAssertEqual(state.pages, [.chat(chat), .settings(from: 0), .profile(me, fromChat: false)])
        var left = state
        left.back()
        XCTAssertEqual(left.top, .settings(from: 0))
        left.back()
        XCTAssertEqual(left.pages, [.chat(chat)])
        // Settings again: over the profile that stayed.
        state.openSettings()
        XCTAssertEqual(state.pages, [.chat(chat), .profile(me, fromChat: false), .settings(from: 0)])
        state.openSettings()
        XCTAssertEqual(state.pages.count, 3, "another section takes its place")
        _ = state.openProfile(me)
        state.pushChat(group)
        _ = state.openProfile(group)
        XCTAssertFalse(state.isOverSettings, "a chat lies between")
    }

    func testADeletedChatClosesWhatShowsItAndLeavesTheStackElsewhere() {
        var state = opened { $0.openChat(chat); _ = $0.openProfile(chat) }
        state.remove(chat)
        XCTAssertEqual(state.pages, [])
        state = opened { $0.openChat(chat); _ = $0.openProfile(person); $0.pushChat(group) }
        state.remove(chat)
        XCTAssertEqual(state.pages, [.profile(person, fromChat: false), .chat(group)])
        state = opened { $0.openChat(chat); _ = $0.openProfile(person); $0.pushChat(group); _ = $0.openProfile(person) }
        var left = state
        left.remove(group)
        XCTAssertEqual(left.pages, [], "left from a member's profile over it")
        state.pushChat(me)
        state.remove(group)
        XCTAssertEqual(state.pages, [.chat(chat), .profile(person, fromChat: false), .chat(me)], "the same page is not there twice in a row")
    }

    func testClosingTheProfilesLeavesTheChat() {
        var state = opened { $0.openChat(chat); _ = $0.openProfile(chat); _ = $0.openProfile(person) }
        state.closeProfiles()
        XCTAssertEqual(state.pages, [.chat(chat)])
    }
}

/// A profile under another one is kept as it was left.
@MainActor
final class ProfileStackTests: XCTestCase {
    private var server: FakeTDServer!, account: Account!, demo: DemoProfiles!, profile: ProfileLibrary!

    override func setUp() async throws {
        server = FakeTDServer()
        account = Account(config: AccountConfig(directory: FileManager.default.temporaryDirectory.appendingPathComponent("stack-\(UUID().uuidString)"),
                                                testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: server))
        for update in Demo.updates() { account.store.apply(update) }
        demo = DemoProfiles(account: account, server: server)
        let palette = try XCTUnwrap(Palette.builtIn("day")), avatars = Avatars(account: account, palette: palette, scale: 1)
        profile = ProfileLibrary(account: account, avatars: avatars, strings: .shared, history: ChatHistoryLibrary(account: account, palette: palette, avatars: avatars, strings: .shared), palette: { palette })
    }

    private func loaded(_ what: String) async {
        for _ in 0..<300 where profile.isLoading || profile.tab.isEmpty { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertFalse(profile.isLoading, what)
    }

    func testBackGivesTheTabAndWhatWasLoaded() async throws {
        profile.show(3001, fromChat: true)
        await loaded("the group")
        let tabs = profile.availableTabs.map(\.id)
        XCTAssertEqual(tabs.first, "members")
        profile.select(tab: "media")
        for _ in 0..<200 where profile.items["media"]?.loaded != true { try? await Task.sleep(nanoseconds: 10_000_000) }
        profile.expanded = ["about"]
        let media = try XCTUnwrap(profile.items["media"]?.list.map(\.id)), members = profile.members.map(\.id)
        XCTAssertFalse(media.isEmpty)
        profile.push(2002, fromChat: false)
        XCTAssertNotEqual(profile.tab, "media", "another profile starts at its own first tab")
        await loaded("the member")
        profile.push(2001, fromChat: false)
        await loaded("the next one")
        profile.back()
        XCTAssertEqual(profile.current?.peer, 2002)
        XCTAssertFalse(profile.isLoading)
        let asked = server.requests("searchChatMessages").count
        profile.back()
        XCTAssertFalse(profile.isLoading, "it is there at once")
        XCTAssertEqual(profile.tab, "media")
        XCTAssertEqual(profile.items["media"]?.list.map(\.id), media)
        XCTAssertEqual(profile.members.map(\.id), members)
        XCTAssertEqual(profile.expanded, ["about"])
        XCTAssertEqual(profile.availableTabs.map(\.id), tabs)
        try await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(server.requests("searchChatMessages").count, asked)
    }

    func testAProfileLeftWhileItLoadedIsReadAgain() async {
        profile.show(3001, fromChat: true)
        profile.push(2002, fromChat: false)
        await loaded("the member")
        profile.back()
        await loaded("the group")
        XCTAssertEqual(profile.tab, "members")
    }

    func testThreeAtOnceAndBackToTheFirst() async {
        let entries = [3001, 2002, 2001].map { ProfileLibrary.Entry(peer: $0, fromChat: false) }
        profile.show(entries)
        await loaded("the third")
        profile.show([entries[0]])
        await loaded("the first")
        XCTAssertEqual(profile.stack, [entries[0]])
        profile.show(entries[1].peer, fromChat: false)
        await loaded("another")
        XCTAssertEqual(profile.stack.count, 1)
        profile.close()
        XCTAssertFalse(profile.isOpen)
    }

    /// PeerMediaTabs.swift: posts, gifts, members, the shared media, groups in common.
    func testTheTabsOrderIsTheMacs() async {
        profile.show(2001, fromChat: true)
        await loaded("a person")
        let order = ["stories", "gifts", "members", "media", "files", "links", "music", "voice", "gifs", "common", "similar", "similarBots"]
        for id in [2001, 3001, 4001] as [Int64] {
            profile.show(id, fromChat: true)
            await loaded("\(id)")
            let tabs = profile.availableTabs.map(\.id)
            XCTAssertEqual(tabs, order.filter(tabs.contains), "\(id)")
            XCTAssertEqual(profile.tab, tabs.first)
        }
    }

    func testEscapeEndsTheSearchFirst() async {
        profile.show(3001, fromChat: true)
        await loaded("the group")
        XCTAssertFalse(profile.endSearch())
        profile.setSearching(true)
        XCTAssertTrue(profile.endSearch())
        XCTAssertFalse(profile.searching)
    }
}
