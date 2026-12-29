import AlkuGramBase
import Foundation
import SwiftSignalKit
import TelegramCore
import XCTest
@testable import TelegramContext

final class AlkuGramProfileTests: XCTestCase {
    func testOnlyTheOwnersProfileIsChangedAndOnlyInPlace() {
        let user = makeTestUser(firstName: "A", flags: [.isPremium]).withUpdatedPhone("10000000001"), stranger = EnginePeer.Id(namespace: Namespaces.Peer.CloudUser, id: ._internalFromInt64Value(987))
        var settings = AlkuGramSettings()
        XCTAssertEqual(alkuGramLarpUser(user, accountPeerId: user.id, settings: settings), user)
        (settings.larpOfficialBadge, settings.larpPhoneMode, settings.larpPhone, settings.larpBotBadgeFileId) = (true, 2, "+7 (999) 1", 5)
        XCTAssertEqual(alkuGramLarpUser(user, accountPeerId: stranger, settings: settings), user)
        let changed = alkuGramLarpUser(user, accountPeerId: user.id, settings: settings)
        XCTAssertEqual(changed.phone, "79991")
        XCTAssertEqual(changed.flags, [.isPremium, .isVerified])
        XCTAssertEqual(changed.verificationIconFileId, 5)
        XCTAssertEqual(changed.firstName, "A")
        settings.larpPhone = ""
        XCTAssertNil(alkuGramLarpUser(user, accountPeerId: user.id, settings: settings).phone)
        (settings.larpPhone, settings.larpPhoneMode) = ("7", 1)
        XCTAssertNil(alkuGramLarpUser(user, accountPeerId: user.id, settings: settings).phone)
    }

    func testChangesOfTheSettingsAndOfThePeopleAreTold() throws {
        let suite = "AlkuGramProfileTests", defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = AlkuGramSettingsStore(defaults: defaults)
        var told = 0
        let disposable = AlkuGramProfile.changes(store).start(next: { told += 1 })
        let first = told
        XCTAssertGreaterThan(first, 0)
        store.update { $0.larpOfficialBadge = true }
        NotificationCenter.default.post(name: AlkuGramProfile.peopleChanged, object: nil)
        XCTAssertEqual(told, first + 2)
        disposable.dispose()
        store.update { $0.larpOfficialBadge = false }
        XCTAssertEqual(told, first + 2)
    }
}
