@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
import TDClient
import XCTest

/// Edit Profile and its pages over DemoSettings: every change is a request TDLib knows, and the page shows what came back.
@MainActor
final class ProfilePagesTests: SecurityTestCase {
    var profile: DemoSettings!

    override func setUp() async throws {
        try await super.setUp()
        profile = DemoSettings(server, account: account)
        profile.uploadStep = 0.01
        profile.begin(premium: true)
        account.onRawUpdate = { [unowned self] update in settings.take(update) }
    }

    func state(_ name: String) -> LoomRecord? {
        let value = name == "editAccountInfo.state" ? settings.profileData() : settings.colorData()
        if case let .record(record) = value { return record }
        return nil
    }

    func testNameAndBioAreSaved() async throws {
        let view = try page("settings.editAccountInfo")
        await settle("the profile") { text(view).contains("17.09.1991") }
        view.runtime.set("firstName", .string("Tux"))
        view.runtime.set("about", .string("On ice"))
        XCTAssertTrue(view.handle("done"))
        await settle("the bio") { !server.requests("setBio").isEmpty }
        XCTAssertEqual(server.requests("setName").first?.string("first_name"), "Tux")
        XCTAssertEqual(server.requests("setName").first?.string("last_name"), "Linux")
        XCTAssertEqual(server.requests("setBio").first?.string("bio"), "On ice")
        await settle("the new name") { state("editAccountInfo.state")?["firstName"]?.text == "Tux" }
    }

    func testFailedNameIsNotKept() async throws {
        server.fail("setName", "FLOOD_WAIT_5")
        let view = try page("settings.editAccountInfo")
        await settle("the profile") { text(view).contains("17.09.1991") }
        view.runtime.set("firstName", .string("Tux"))
        view.handle("done")
        await settle("the request") { !server.requests("setName").isEmpty }
        XCTAssertEqual(account.store.users[account.store.myId!]?.firstName, "Alku")
        XCTAssertTrue(server.requests("setBio").isEmpty)
    }

    func testBirthdayCalendar() async throws {
        let dates = BirthdayCalendar(language: "en", now: Date(timeIntervalSince1970: 1_766_000_000))
        let date = dates.date(year: 1991, month: 9, day: 17)
        XCTAssertEqual(dates.birthdate(date).year, 1991)
        XCTAssertEqual(dates.birthdate(date).day, 17)
        XCTAssertEqual(dates.birthdate(dates.date(year: BirthdayCalendar.noYear, month: 2, day: 3)).year, 0)
        let view = try page("settings.editAccountInfo")
        await settle("the profile") { text(view).contains("17.09.1991") }
        view.handle("open", [.string("birthday")])
        let calendar = try XCTUnwrap(modals.top)
        XCTAssertTrue(text(calendar.view).contains("1991"), text(calendar.view))
        calendar.view.handle("pickDay", [BirthdayCalendar.seconds(dates.date(year: 1991, month: 9, day: 20))])
        await settle("the birthday") { text(view).contains("20.09.1991") }
        XCTAssertEqual(server.requests("setBirthdate").first?.object("birthdate")?.int("day"), 20)
        view.handle("open", [.string("birthday_remove")])
        await settle("no birthday") { !text(view).contains("20.09.1991") }
        XCTAssertTrue(server.requests("setBirthdate").last?["birthdate"] is NSNull)
    }

    func testPrivacyPagesOfThePhotoAndTheBirthday() async throws {
        profile.editFull { $0["birthdate"] = nil }
        _ = try page("settings.privacy")
        await settle("the rules") { settings.server["privacy.birthday"] != nil && settings.server["privacy.profilePhoto"] != nil }
        settings.openPrivacy("birthday")
        await settle("the rule") { settings.selectivePrivacyData() != .null }
        let birthday = try page("settings.privacy.selective")
        await settle("the link") { birthday.element(id: "birthday") != nil }
        birthday.handle("link", [.string("")])
        let calendar = try XCTUnwrap(modals.top)
        calendar.view.handle("pickDay", [BirthdayCalendar.seconds(BirthdayCalendar(language: "en").date(year: 1991, month: 9, day: 20))])
        await settle("the birthday") { !server.requests("setBirthdate").isEmpty && birthday.element(id: "birthday") == nil }

        settings.openPrivacy("profilePhoto")
        let photo = try page("settings.privacy.selective")
        let palette = try XCTUnwrap(Palette.builtIn("day"))
        settings.avatarConstructor = AvatarConstructor(account: account, emoji: CustomEmoji(account: account, palette: palette), modals: modals, strings: Strings.shared, palette: palette)
        photo.handle("photo", [.string("customize")])
        let constructor = try XCTUnwrap(modals.top)
        XCTAssertEqual(constructor.document, "avatar.constructor")
        await settle("the constructor") { if case let .record(data)? = constructor.view.runtime.value(of: "data") { return data["ready"] == .bool(true) }; return false }
        constructor.view.runtime.set("item", .string("m"))
        constructor.view.runtime.set("monogram", .string("TX"))
        XCTAssertTrue(constructor.view.handle("primary"))
        await settle("the public photo") { !server.requests("setProfilePhoto").isEmpty }
        let request = try XCTUnwrap(server.requests("setProfilePhoto").first)
        XCTAssertTrue(request.bool("is_public"))
        XCTAssertEqual(request.object("photo")?.type, "inputChatPhotoStatic")
        XCTAssertTrue(FileManager.default.fileExists(atPath: request.object("photo")?.object("photo")?.string("path") ?? ""))
    }

    func testUsernames() async throws {
        XCTAssertEqual(SettingsLibrary.usernameProblem("_abcde"), "underscoreStart")
        XCTAssertEqual(SettingsLibrary.usernameProblem("abcde_"), "underscoreEnd")
        XCTAssertEqual(SettingsLibrary.usernameProblem("1abcde"), "digitStart")
        XCTAssertEqual(SettingsLibrary.usernameProblem("пингвин"), "invalidCharacters")
        XCTAssertEqual(SettingsLibrary.usernameProblem("abcd"), "tooShort")
        XCTAssertNil(SettingsLibrary.usernameProblem("abc_de1"))
        let view = try page("settings.username")
        await settle("the names") { text(view).contains("penguin") }
        view.runtime.set("name", .string("tuxedo"))
        view.handle("input", [.string("name"), .string("tuxedo")])
        await settle("the check") { server.requests("checkChatUsername").last?.string("username") == "tuxedo" }
        XCTAssertEqual(server.requests("checkChatUsername").last?.int("chat_id"), account.store.myId)
        await settle("an answer") { if case let .record(c)? = view.runtime.value(of: "check") { return c["kind"]?.text == "availability" }; return false }
        view.handle("done")
        await settle("the name") { settings.usernameItems().contains { $0.name == "tuxedo" && $0.editable } }
    }

    func testColours() async throws {
        settings.openColors()
        let view = try page("settings.selectcolor", pushed.last?.state ?? [:])
        XCTAssertEqual(state("selectColor.state")?["changed"]?.isTruthy, false)
        settings.editDraft { $0.name = 12; $0.profile = 10 }
        XCTAssertEqual(state("selectColor.state")?["changed"]?.isTruthy, true)
        view.handle("done")
        await settle("the profile colour") { !server.requests("setProfileAccentColor").isEmpty }
        XCTAssertEqual(server.requests("setAccentColor").first?.int("accent_color_id"), 12)
        XCTAssertEqual(server.requests("setProfileAccentColor").first?.int("profile_accent_color_id"), 10)
        await settle("both in the swatch") { settings.nameColorImage().width == 42 }
    }

    func testPhotoIsUploadedThenSet() async throws {
        profile.uploadStep = 0.1 // long enough to be seen on a busy computer
        let picture = SettingsLibrary.square((bgra: [UInt8](repeating: 128, count: 400 * 300 * 4), width: 400, height: 300), x: 50, y: 0, size: 300)
        let path = try XCTUnwrap(picture)
        let jpeg = try XCTUnwrap(FileManager.default.contents(atPath: path))
        XCTAssertEqual([UInt8](jpeg.prefix(2)), [0xff, 0xd8])
        settings.uploadPhoto(PhotoFile(path: path))
        await settle("progress") { (state("editAccountInfo.state")?["uploadProgress"]?.asDouble ?? 0) > 0 }
        await settle("the photo") { !server.requests("setProfilePhoto").isEmpty && settings.photoUpload == nil }
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        XCTAssertEqual(server.requests("setProfilePhoto").count, 1)
    }

    func testPhotoIsCropped() async throws {
        let path = try XCTUnwrap(SettingsLibrary.square((bgra: [UInt8](repeating: 128, count: 400 * 300 * 4), width: 400, height: 300), x: 0, y: 0, size: 300))
        defer { try? FileManager.default.removeItem(atPath: path) }
        let editors = PhotoEditors(modals: modals, strings: Strings.shared, scale: 1, settings: LocalSettings(url: FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)))
        settings.photoEditors = editors
        settings.cropPhoto(path)
        await settle("the editor") { modals.top?.document == "avatar.editimage" }
        XCTAssertEqual(editors.editor?.edit.aspect, .square)
        modals.top?.view.handle("done")
        await settle("the photo") { !server.requests("setProfilePhoto").isEmpty }
        await settle("the end") { settings.photoUpload == nil }
    }

    func testCancelledPhotoIsNotSet() async throws {
        profile.uploadStep = 0.2
        let path = try XCTUnwrap(SettingsLibrary.square((bgra: [UInt8](repeating: 128, count: 200 * 200 * 4), width: 200, height: 200), x: 0, y: 0, size: 200))
        settings.uploadPhoto(PhotoFile(path: path))
        await settle("the file") { settings.photoUpload?.file != 0 }
        settings.cancelPhoto()
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertEqual(server.requests("cancelPreliminaryUploadFile").count, 1)
        XCTAssertTrue(server.requests("setProfilePhoto").isEmpty)
    }

    func testStatusAndPersonalChannel() async throws {
        settings.openEmojiStatus()
        let window = try XCTUnwrap(modals.top)
        await settle("the emoji") { window.view.runtime.value(of: "ready")?.isTruthy == true }
        window.view.handle("pick", [.string("5100000000000000010")])
        await settle("the status") { !server.requests("setEmojiStatus").isEmpty }
        XCTAssertEqual(server.requests("setEmojiStatus").first?.object("emoji_status")?.int("expiration_date"), 0)

        settings.readProfile()
        settings.openPersonalChannel()
        let channels = account.store.chats.values.filter { $0.raw.object("type")?.bool("is_channel") == true }.map(\.id)
        let channel = try XCTUnwrap(channels.first)
        settings.setPersonalChannel(channel)
        await settle("the channel") { state("editAccountInfo.state")?["channel"]?.isNull == false }
        await settle("the request") { server.requests("setPersonalChat").first?.int("chat_id") == channel }
    }
}
