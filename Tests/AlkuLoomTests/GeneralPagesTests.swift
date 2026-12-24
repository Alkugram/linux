@testable import AlkuLoom
@testable import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import TDClient
import XCTest

final class GeneralPagesTests: SecurityTestCase {
    private func state(_ value: Value) -> LoomRecord { if case let .record(record) = value { return record } else { return [:] } }

    func testTheTrayAndTheStartWithTheSystem() throws {
        let view = try page("settings.general")
        func shown(_ key: String) -> Bool { state(settings.generalData())["trayInfo"]?.asString == "AlkuGram.Linux.Tray." + key }
        XCTAssertTrue(shown("On"))
        settings.system.hasTray = false
        XCTAssertTrue(shown("None"), "a desktop without a tray is told so")
        settings.system.hasTray = true
        settings.perform("generalSettings.toggle", [.string("statusBar")])
        XCTAssertTrue(shown("Off"))
        // Without a startup entry to write there is no row; the hidden start needs the start.
        var on = false
        XCTAssertNil(view.element(id: "autostart"))
        settings.system.autostart = { on }
        settings.system.setAutostart = { on = $0 }
        XCTAssertNotNil(try page("settings.general").element(id: "autostart"))
        XCTAssertNil(try page("settings.general").element(id: "startHidden"))
        settings.perform("generalSettings.toggle", [.string("autostart")])
        XCTAssertTrue(on)
        XCTAssertNotNil(try page("settings.general").element(id: "startHidden"))
        settings.setNotifications(false)
        XCTAssertFalse(settings.settings.bool("notifications.enabled"))
    }

    func testEverySwitchOfThePageIsKept() throws {
        let view = try page("settings.general")
        XCTAssertNotNil(view.element(id: "contactsTab"))
        for gone in ["spellWhileTyping", "autostart", "previewChats", "rtf"] { XCTAssertNil(view.element(id: gone), gone) }
        var told: [String] = []
        settings.onGeneral = { told.append($0) }
        for (name, key) in SettingsLibrary.generalKeys {
            let before = settings.settings.bool(key)
            settings.perform("generalSettings.toggle", [.string(name)])
            XCTAssertEqual(settings.settings.bool(key), !before, name)
            XCTAssertEqual(state(settings.generalData())[name]?.isTruthy, !before, name)
        }
        XCTAssertEqual(told.count, SettingsLibrary.generalKeys.count)
        settings.perform("generalSettings.setForceTouch", [.string("forward")])
        settings.perform("generalSettings.setForceTouch", [.string("explode")])
        settings.perform("generalSettings.setSending", [.string("cmdEnter")])
        XCTAssertEqual(state(settings.generalData())["forceTouch"]?.asInt, 2)
        XCTAssertEqual(state(settings.generalData())["sending"]?.asString, "cmdEnter")
        settings.perform("generalSettings.open", [.string("liteMode")])
        settings.perform("generalSettings.open", [.string("shortcuts")])
        XCTAssertEqual(pushed.map(\.document), ["settings.litemode", "settings.shortcuts"])
        _ = try page("settings.shortcuts")
    }

    func testPowerSavingStopsWhatItSays() throws {
        let own = settings.settings
        defer { PowerSaving.battery = nil; PowerSaving.apply() }
        XCTAssertTrue(PowerSaving.keys.allSatisfy { PowerSaving.allows($0, own) })
        _ = try page("settings.litemode")
        settings.perform("liteMode.toggleKey", [.string("gif")])
        XCTAssertFalse(own.bool("data.autoplayGifs"), "one switch with Data and Storage")
        XCTAssertFalse(PowerSaving.allows("gif", own))
        settings.perform("liteMode.toggleKey", [.string("animations")])
        settings.perform("liteMode.toggleKey", [.string("blur")])
        XCTAssertTrue(PlatformAccessibilitySettings.reduceMotion)
        XCTAssertFalse(MacGlass.blurs)
        settings.perform("liteMode.toggleKey", [.string("animations")])
        settings.perform("liteMode.toggleKey", [.string("blur")])
        XCTAssertFalse(PlatformAccessibilitySettings.reduceMotion)

        settings.perform("liteMode.setLowBattery", [.double(20)])
        XCTAssertFalse(PowerSaving.isOn(own), "no battery")
        PowerSaving.battery = 21
        XCTAssertFalse(PowerSaving.isOn(own))
        PowerSaving.battery = 20
        XCTAssertTrue(PowerSaving.isOn(own))
        XCTAssertFalse(PowerSaving.allows("stickers", own))
        settings.perform("liteMode.setLowBattery", [.double(100)])
        XCTAssertFalse(PowerSaving.isOn(own), "100 is never")
        settings.perform("liteMode.toggle")
        XCTAssertTrue(PowerSaving.isOn(own))
        XCTAssertFalse(PowerSaving.allows("video", own))
    }

    func testSmileysBecomeEmoji() {
        XCTAssertEqual(EmojiReplacements.apply(FormattedText("hi :)")).text, "hi 🙂")
        XCTAssertEqual(EmojiReplacements.apply(FormattedText("<3 a:)b\n:D")).text.contains("a:)b"), true, "only alone")
        XCTAssertEqual(EmojiReplacements.apply(FormattedText("https://a.b/:)")).text, "https://a.b/:)")
        let bold = TDObject("textEntity", ["offset": 3, "length": 2, "type": ["@type": "textEntityTypeBold"]])
        let moved = EmojiReplacements.apply(FormattedText(":) ab", entities: [bold]))
        XCTAssertEqual(moved.entities.first?.int("offset"), Int64("🙂".utf16.count + 1))
        let code = TDObject("textEntity", ["offset": 0, "length": 2, "type": ["@type": "textEntityTypeCode"]])
        XCTAssertEqual(EmojiReplacements.apply(FormattedText(":) :)", entities: [code])).text, ":) 🙂")
    }

    func testReplyStepsThroughMessages() throws {
        let pane = ChatPaneLibrary(account: account, avatars: Avatars(account: account, palette: try XCTUnwrap(Palette.builtIn("day")), scale: 1), strings: Strings.shared)
        for message in Demo.messages() { account.history.insert([message]) }
        pane.show(2001)
        let last = try XCTUnwrap(pane.stepReply(older: true))
        let before = try XCTUnwrap(pane.stepReply(older: true))
        XCTAssertLessThan(before, last)
        XCTAssertEqual(pane.stepReply(older: false), last)
        XCTAssertNil(pane.stepReply(older: false), "past the newest the reply ends")
        XCTAssertNil(pane.replyTo)
        XCTAssertNil(pane.stepReply(older: false))
    }
}
