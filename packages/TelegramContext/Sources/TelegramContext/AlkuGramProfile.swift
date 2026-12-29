import AlkuGramBase
import Foundation
import SwiftSignalKit
import TelegramCore

public func alkuGramLarpUser(_ user: TelegramUser, accountPeerId: EnginePeer.Id, settings: AlkuGramSettings = AlkuGramSettingsStore.shared.current) -> TelegramUser {
    guard user.id == accountPeerId, settings.larpOfficialBadge || settings.larpBotBadgeFileId != 0 || settings.larpPhoneMode != 0 else { return user }
    let digits = settings.larpPhone.filter(\.isNumber)
    let phone = settings.larpPhoneMode == 1 ? nil : settings.larpPhoneMode == 2 ? (digits.isEmpty ? nil : digits) : user.phone
    return TelegramUser(
        id: user.id, accessHash: user.accessHash, firstName: user.firstName, lastName: user.lastName, username: user.username, phone: phone, photo: user.photo, botInfo: user.botInfo,
        restrictionInfo: user.restrictionInfo, flags: settings.larpOfficialBadge ? user.flags.union(.isVerified) : user.flags, emojiStatus: user.emojiStatus, usernames: user.usernames,
        storiesHidden: user.storiesHidden, nameColor: user.nameColor, backgroundEmojiId: user.backgroundEmojiId, profileColor: user.profileColor, profileBackgroundEmojiId: user.profileBackgroundEmojiId,
        subscriberCount: user.subscriberCount, verificationIconFileId: settings.larpBotBadgeFileId != 0 ? settings.larpBotBadgeFileId : user.verificationIconFileId, linkedCommunityId: user.linkedCommunityId
    )
}

public enum AlkuGramProfile {
    public static let peopleChanged = Notification.Name("AlkuGramPeopleChanged")
    public static var usesAlkuGram: (Int64) -> Bool = { _ in false }

    public static func changes(_ store: AlkuGramSettingsStore = .shared) -> Signal<Void, NoError> {
        Signal { subscriber in
            let people = NotificationCenter.default.addObserver(forName: peopleChanged, object: nil, queue: nil) { _ in subscriber.putNext(()) }
            let stop = store.observe { _ in subscriber.putNext(()) }
            return ActionDisposable {
                stop()
                NotificationCenter.default.removeObserver(people)
            }
        }
    }
}
