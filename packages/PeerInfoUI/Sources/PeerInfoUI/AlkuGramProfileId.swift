import AlkuGramBase
import Postbox
import TelegramContext
import TelegramCore

/// "123456789 · DC2 · ≈ Mar 2021": the data center comes from the profile photo; the month is Telegram's own (known for
/// people who aren't contacts) or an estimate from the ID.
enum AlkuGramProfileId {
    static func text(_ user: TelegramUser, cached: CachedUserData?) -> String {
        let id = user.id.id._internalGetInt64Value()
        let datacenter = (user.photo.first?.resource as? CloudPeerPhotoSizeMediaResource).map { "DC\($0.datacenterId)" }
        let month = cached?.peerStatusSettings?.registrationDate.flatMap(AlkuGramRegistrationEstimate.exactMonthString) ?? AlkuGramRegistrationEstimate.monthString(userId: id)
        return ["\(id)", datacenter, month, user.botInfo == nil && AlkuGramProfile.usesAlkuGram(id) ? "AlkuGram" : nil].compactMap { $0 }.joined(separator: " · ")
    }
}
