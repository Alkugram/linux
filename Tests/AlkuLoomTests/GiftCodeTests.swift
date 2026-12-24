@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCore
import LoomUI
@testable import TDClient
import XCTest

/// Premium gift codes: looking changes nothing, using one is asked about.
@MainActor
final class GiftCodeTests: AdminTestCase {
    private func library() throws -> StarsLibrary {
        let palette = try XCTUnwrap(Palette.builtIn("day")), emoji = CustomEmoji(account: account, palette: palette)
        DemoServer.installGiftCodes(server)
        return StarsLibrary(account: account, strings: .shared, modals: modals, avatars: admin.avatars, emoji: emoji, art: GiftArt(emoji: emoji, icons: IconStore(palette: palette, scale: 1), scale: 1), palette: { palette })
    }

    func testUsingACodeIsAsked() async throws {
        let stars = try library()
        stars.openGiftCode("DEMOgift")
        await wait("the code") { modals.isOpen }
        let view = try XCTUnwrap(modals.stack.last?.view)
        XCTAssertEqual(Self.months(view), .int(6))
        view.handle("primary")
        await wait("the question") { modals.stack.last?.view !== view }
        await answer(false, nothingSent: ["applyPremiumGiftCode"])
        stars.openGiftCode("DEMOgift")
        await wait("again") { modals.isOpen }
        modals.stack.last?.view.handle("primary")
        await wait("asked") { modals.stack.last?.view.runtime.value(of: "data") == nil }
        await answer(true, nothingSent: ["applyPremiumGiftCode"])
        await wait("used") { server.requests("applyPremiumGiftCode").count == 1 }
        XCTAssertEqual(try last("applyPremiumGiftCode").string("code"), "DEMOgift")
    }

    private static func months(_ view: LoomView) -> Value? {
        guard case let .record(record)? = view.runtime.value(of: "data") else { return nil }
        return record["months"]
    }

    func testOddCodes() async throws {
        let stars = try library()
        for code in ["", "a/b", "x?y=1", "код", String(repeating: "a", count: 65)] { XCTAssertFalse(StarsLibrary.isGiftCode(code), code) }
        stars.openGiftCode("../x")
        await pause()
        XCTAssertEqual(server.requests("checkPremiumGiftCode").count, 0)
        XCTAssertEqual(LinkAction(TDObject("internalLinkTypePremiumGiftCode", ["code": "abc"]), url: ""), .paid(.giftCode("abc")))
        XCTAssertEqual(StarsLibrary.months(TDObject("x", ["month_count": 0, "day_count": 90])), 3)
        XCTAssertEqual(StarsLibrary.months(TDObject("x", ["month_count": 12, "day_count": 365])), 12)
    }
}
