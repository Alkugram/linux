@testable import AlkuCore
@testable import AlkuLoom
import Foundation
import LoomCore
import LoomUI
import TDClient
import XCTest

final class PasscodePagesTests: SecurityTestCase {
    private var store: PasscodeStore!

    override func setUp() async throws {
        try await super.setUp()
        store = PasscodeStore(url: FileManager.default.temporaryDirectory.appendingPathComponent("lock-\(UUID().uuidString)/passcode.json"))
        settings.passcode = store
        store.onChange = { [unowned self] in settings.passcodeChanged() }
    }
    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: store.url.deletingLastPathComponent())
        try await super.tearDown()
    }

    private func form(_ mode: String) throws -> LoomView { try page("settings.passcode", ["mode": .string(mode), "interactive": .bool(true)]) }
    private func type(_ text: String, _ id: String, in view: LoomView) {
        view.secretField("passcode." + id).set(text)
        view.handle("input", [.string(id), .int(text.count)])
    }
    private func value(_ view: LoomView, _ name: String) -> String { view.runtime.value(of: name)?.text ?? "" }

    func testSetChangeAndTurnOff() async throws {
        let list = try page("settings.passcode_settings")
        XCTAssertFalse(text(list).contains(Strings.shared("Passcode.Autolock")))
        XCTAssertTrue(text(list).contains(Strings.shared("AlkuGram.Passcode.Text")))
        XCTAssertTrue(Strings(language: "en")("AlkuGram.Passcode.Text").contains("does not encrypt"), "the page says what the passcode is not")
        var view = try form("install")
        type("blue7Kite", "new", in: view)
        await settle("the strength") { value(view, "level") == "2" }
        type("blue", "again", in: view)
        view.handle("done")
        await settle("the mismatch") { !value(view, "repeatError").isEmpty }
        XCTAssertFalse(store.isSet)
        type("blue7Kite", "again", in: view)
        view.handle("done")
        await settle("set") { store.isSet }
        await settle("the page") { text(list).contains(Strings.shared("Passcode.Autolock")) }

        view = try form("change")
        type("wrong", "current", in: view); type("n3w", "new", in: view); type("n3w", "again", in: view)
        view.handle("done")
        await settle("refused") { !value(view, "currentError").isEmpty }
        type("blue7Kite", "current", in: view)
        view.handle("done")
        await settle("changed") { view.secretField("passcode.new").text.isEmpty }

        view = try form("disable")
        type("blue7Kite", "current", in: view)
        view.handle("done")
        await settle("the old one is refused") { !value(view, "currentError").isEmpty }
        XCTAssertTrue(store.isSet)
        type("n3w", "current", in: view)
        view.handle("done")
        await settle("off") { !store.isSet }
    }

    func testThePageSaysHowTheDatabaseIsKept() async throws {
        var state = ""
        settings.encryption = { state }
        let list = try page("settings.passcode_settings"), strings = Strings.shared
        XCTAssertFalse(text(list).contains(strings("AlkuGram.Encryption.Title")))
        for name in ["off", "unfinished", "working", "damaged", "keyring", "file", "passcode"] {
            state = name
            settings.passcodeChanged()
            await settle(name) { text(list).contains(strings("AlkuGram.Encryption.Text." + name)) }
            let isKept = ["keyring", "file", "passcode"].contains(name)
            XCTAssertEqual(text(list).contains(strings("AlkuGram.Encryption.On")), isKept, name)
            XCTAssertEqual(text(list).contains(strings("AlkuGram.Passcode.Text")), !isKept, "\(name): the passcode alone encrypts nothing")
            XCTAssertEqual(list.element(id: "encrypt") != nil, ["off", "unfinished"].contains(name), name)
        }
        for language in ["en", "ru"] {
            let strings = Strings(language: language)
            for key in ["Text.off", "Text.unfinished", "Text.working", "Text.damaged", "Text.keyring", "Text.file", "Text.passcode", "Confirm", "ConfirmText", "Failed", "NoSpace"] {
                XCTAssertNotEqual(strings("AlkuGram.Encryption." + key), "AlkuGram.Encryption." + key, language)
            }
        }
    }

    func testWhyTheDatabaseCannotBeOpened() async throws {
        let screen = try PasscodeLockScreen(store: store, strings: Strings(language: "en"), compile: makeView)
        screen.setFrameSize(CGSize(width: 800, height: 600))
        var retried = 0
        screen.onRetry = { retried += 1 }
        for reason in ["KeyringLocked", "KeyringAbsent", "Missing", "Damaged", "CannotWrite"] {
            screen.recovery = .init(reason: "AlkuGram.Key." + reason, canRetry: true, actions: ["switch", "reset", "quit"])
            await settle(reason) { screen.content.element(id: "recovery")?.style.text == Strings.shared("AlkuGram.Key." + reason) }
        }
        XCTAssertNil(screen.content.element(id: "passcode"), "nothing to type")
        XCTAssertNotNil(screen.content.element(id: "retry"))
        XCTAssertNotNil(screen.content.element(id: "action2"))
        screen.submit()
        XCTAssertEqual(retried, 0)
    }

    func testTheLockScreenOpensForTheRightPasscodeOnly() async throws {
        await withCheckedContinuation { done in store.set("n3w") { _ in done.resume() } }
        let screen = try PasscodeLockScreen(store: store, strings: Strings(language: "en"), compile: makeView)
        screen.setFrameSize(CGSize(width: 800, height: 600))
        screen.holds = 0
        var unlocked = 0, loggedOut = 0
        screen.onUnlock = { unlocked += 1 }
        screen.onLogOut = { loggedOut += 1 }
        let field = screen.content.secretField("coldStartLock.passcode")
        XCTAssertEqual(screen.content.element(id: "passcode")?.style.secure, true)
        func verifying() -> Bool { screen.content.element(id: "submit")?.style.disabled == true }
        screen.submit()
        XCTAssertFalse(verifying(), "nothing typed")
        field.set("nope")
        screen.submit()
        await settle("the check") { verifying() }
        await settle("the answer") { !verifying() }
        XCTAssertEqual(unlocked, 0)

        screen.content.handle("link", [.string("")])
        await settle("the question") { screen.modals.isOpen }
        field.set("n3w")
        screen.submit()
        screen.modals.top?.view.handle("pick", [.string("cancel")])
        await settle()
        XCTAssertEqual(unlocked + loggedOut, 0, "asks first")

        screen.submit()
        await settle("the unlock") { unlocked == 1 }
        XCTAssertEqual(field.text, "")
    }
}
