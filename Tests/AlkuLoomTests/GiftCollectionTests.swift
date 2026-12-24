@testable import AlkuCore
@testable import AlkuLoom
import Foundation
import LoomCore
import LoomUI
@testable import TDClient
import XCTest

/// Collections of gifts: the tab's buttons send one free request each, and only for a profile one arranges.
final class GiftCollectionTests: PaymentTestCase {
    private var libraries: LoomLibraries!
    private var gifts: ProfileGifts!
    private var owner: Int64 = 0
    private static let family = ["createGiftCollection", "setGiftCollectionName", "deleteGiftCollection", "addGiftCollectionGifts", "removeGiftCollectionGifts", "reorderGiftCollections"]

    override func setUp() async throws {
        try await super.setUp()
        stars.actions = StarActions(desk: desk)
        owner = account.store.myId ?? 0
        let shelves = DemoGiftCollections(server)
        server.on("getReceivedGifts") { request in
            let all: [[String: Any]] = (0..<5).map { ["@type": "receivedGift", "received_gift_id": "gift\($0)", "date": 100 + $0, "is_saved": true, "gift": ["@type": "sentGiftRegular", "gift": DemoServer.gift($0)] as [String: Any]] }
            let list = shelves.gifts(all, in: Int(request.int("collection_id") ?? 0))
            return TDObject("receivedGifts", ["total_count": list.count, "gifts": list, "are_notifications_enabled": false, "next_offset": ""])
        }
        gifts = ProfileGifts(stars: stars, owner: { [unowned self] in owner }, width: { 400 })
        gifts.show()
        await wait("the tab") { gifts.page.gifts.count == 5 && gifts.collections.count == 2 }
    }

    /// The tab's document with its libraries, as the profile shows it.
    private func tab() throws -> LoomView {
        let made = try XCTUnwrap(stars.modals.open("stars.peer_gifts", libraries: ["peerMediaGifts"], implement: { [unowned self] in gifts.install($0) }) { _ in })
        return made.view
    }
    private var changes: [TDObject] { server.requests.filter { Self.family.contains($0.type) } }
    private func names() -> [String] { gifts.collections.compactMap { $0.string("name") } }

    func testMadeWithAGiftAndRenamed() async throws {
        let view = try tab()
        view.handle("giftMenu", [.string("\(DemoServer.gift(1)["id"] ?? "")_101_1")])
        view.handle("collectionTap", [.string("add"), .int(2_147_483_647)])
        await wait("the question") { stars.modals.top?.document == "stories.media.albumname" }
        stars.modals.top?.view.runtime.set("name", .string("Birthday"))
        stars.modals.top?.view.handle("primary")
        await wait("made") { names() == ["Shuttles", "From friends", "Birthday"] }
        XCTAssertEqual(gifts.selected, 3, "the new one is shown")
        view.handle("collectionMenu", [.string("collection"), .int(3)])
        view.handle("collectionMenuPicked", [.string("rename")])
        await wait("the question") { stars.modals.top?.document == "stories.media.albumname" }
        XCTAssertEqual(stars.modals.top?.view.runtime.value(of: "name"), .string("Birthday"))
        stars.modals.top?.view.runtime.set("name", .string("Best"))
        stars.modals.top?.view.handle("primary")
        await wait("renamed") { names().last == "Best" }
        XCTAssertEqual(changes.map(\.type), ["createGiftCollection", "setGiftCollectionName"])
    }

    func testFilledOrderedAndDeleted() async throws {
        let view = try tab()
        view.handle("collectionTap", [.string("collection"), .int(1)])
        await wait("the collection") { gifts.page.gifts.count == 2 }
        view.handle("moveCollection", [.int(1), .int(2)])
        await wait("ordered") { changes.count == 1 }
        XCTAssertEqual(names(), ["From friends", "Shuttles"])
        GiftPicker(stars: stars, owner: owner, collection: 1, limit: 500).open { _, _ in }
        await wait("the picker") { stars.modals.top?.document == "stars.select_gifts" }
        _ = stars.modals.key(53)
        view.handle("collectionMenu", [.string("collection"), .int(1)])
        view.handle("collectionMenuPicked", [.string("addGifts")])
        await wait("the picker") { stars.modals.top?.document == "stars.select_gifts" && stars.modals.top?.view.runtime.value(of: "data") != nil }
        await pause()
        let picker = try XCTUnwrap(stars.modals.top?.view)
        picker.handle("gift", [.string("gift4")]) // in
        picker.handle("gift", [.string("gift0")]) // out
        picker.handle("primary")
        await wait("filled") { changes.count == 3 }
        XCTAssertEqual(changes[1].fields["received_gift_ids"] as? [String], ["gift0"])
        XCTAssertEqual(changes[2].fields["received_gift_ids"] as? [String], ["gift4"])
        view.handle("collectionMenu", [.string("collection"), .int(1)])
        view.handle("collectionMenuPicked", [.string("delete")])
        await pause()
        XCTAssertEqual(changes.count, 3, "asked for first")
        view.handle("deleteCollectionConfirmed")
        await wait("deleted") { names() == ["From friends"] }
        XCTAssertEqual(gifts.selected, 0)
        for sent in changes { XCTAssertEqual(sent.object("owner_id")?.int("user_id"), owner) }
    }

    func testSomebodyElsesStay() async throws {
        owner = 2001
        gifts.show()
        await wait("the tab") { gifts.page.gifts.count == 5 && gifts.collections.count == 2 }
        XCTAssertFalse(gifts.manages)
        let view = try tab()
        view.handle("collectionTap", [.string("add"), .int(0)])
        view.handle("deleteCollectionConfirmed")
        await pause()
        XCTAssertEqual(changes.count, 0)
        XCTAssertNotEqual(stars.modals.top?.document, "stories.media.albumname")
    }
}
