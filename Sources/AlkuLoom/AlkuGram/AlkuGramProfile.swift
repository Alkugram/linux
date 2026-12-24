import AlkuCore
import Foundation
import LoomCore
import TDClient

// MARK: "ID · DC · registration"

enum ProfileId {
    /// The data center that keeps a file, from TDLib's id of it (`remoteFile.id`: base64url over its bytes with runs of
    /// zeros packed as 0 and their number; a 32-bit type, then the 32-bit data center).
    static func dataCenter(_ id: String?) -> Int? {
        guard var text = id?.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/"), !text.isEmpty else { return nil }
        text += String(repeating: "=", count: (4 - text.count % 4) % 4)
        guard let packed = Data(base64Encoded: text) else { return nil }
        var bytes: [UInt8] = [], zero = false
        for byte in packed {
            if zero { bytes += [UInt8](repeating: 0, count: Int(byte)); zero = false } else if byte == 0 { zero = true } else { bytes.append(byte) }
            if bytes.count >= 8 { break }
        }
        guard bytes.count >= 8, bytes[5] == 0, bytes[6] == 0, bytes[7] == 0, (1...5).contains(bytes[4]) else { return nil }
        return Int(bytes[4])
    }

    /// alkuGramUserIdText: the month is Telegram's own where it tells one (to people who are no contacts), else an estimate.
    static func text(_ user: Int64, raw: TDObject?, actionBar: TDObject?, russian: Bool) -> String {
        var text = "\(user)"
        if let center = dataCenter(raw?.object("profile_photo")?.object("small")?.object("remote")?.string("id")) { text += " · DC\(center)" }
        let info = actionBar?.object("account_info"), month = Int(info?.int("registration_month") ?? 0), year = Int(info?.int("registration_year") ?? 0)
        if (1...12).contains(month), year > 2000 {
            text += " · \((russian ? RegistrationEstimate.monthsRu : RegistrationEstimate.monthsEn)[month - 1]) \(year)"
        } else if let month = RegistrationEstimate.monthString(userId: user, russian: russian) { text += " · \(month)" }
        return text
    }
}

extension ProfileLibrary {
    /// One of AlkuGram's settings changed what the page shows.
    public func refreshAlkuGram() { publish() }
}

// MARK: Find by id

extension Account {
    /// alkuGramPeerById: whose id the search field holds. TDLib tells only of people it has met: it does not ask the
    /// server about an id it knows nothing of.
    @MainActor func person(byId query: String) async -> Int64? {
        let text = query.trimmingCharacters(in: .whitespaces)
        guard (5...19).contains(text.count), text.allSatisfy({ $0.isNumber && $0.isASCII }), let id = Int64(text), id > 0 else { return nil }
        if store.users[id] == nil {
            guard let user = try? await client.request(TDObject("getUser", ["user_id": id])), user.type == "user" else { return nil }
            store.apply(TDObject("updateUser", ["user": user.fields]))
        }
        return await privateChat(id)
    }
}

// MARK: LARP

/// AlkuGram's LARP: the check, a bot's verification badge and the phone number of one's own profile, as only this screen shows
/// them. Nothing of it is sent.
enum Larp {
    static let phoneKey = "alkugram.larpPhone", organizationKey = "alkugram.larpBotBadgeOrganization"
    static var isOn: Bool { AlkuGramSwitch.larpOfficialBadge.isOn || AlkuGramNumber.larpBotBadgeFileId.value != 0 || AlkuGramNumber.larpPhoneMode.value != 0 }

    static func shown(_ user: TDObject?, me: Int64?) -> TDObject? {
        guard isOn, var user, let me, user.int("id") == me else { return user }
        var marks = user.object("verification_status")?.fields ?? ["@type": "verificationStatus"]
        if AlkuGramSwitch.larpOfficialBadge.isOn { marks["is_verified"] = true }
        let badge = AlkuGramNumber.larpBotBadgeFileId.value
        if badge != 0 { marks["bot_verification_icon_custom_emoji_id"] = String(badge) }
        user.fields["verification_status"] = marks
        switch AlkuGramNumber.larpPhoneMode.value {
        case 1: user.fields["phone_number"] = ""
        case 2: user.fields["phone_number"] = (LocalSettings.shared.string(phoneKey) ?? "").filter(\.isNumber)
        default: break
        }
        return user
    }
}

extension SettingsLibrary {
    /// The rows of AlkuGram's pages whose choice asks for more; true: done here.
    func alkuAsks(_ id: String, _ value: Int) -> Bool {
        if id == "larpPhone", value == 2 {
            Task { @MainActor [weak self] in
                guard let self, let modals = self.modals else { return }
                let form = ModalForm(title: alkuL("Номер в профиле", "Number in Profile"),
                                     sections: [.init(footer: alkuL("Виден только вам, на этом устройстве.", "Only you see it, on this device."),
                                                      rows: [.text("phone", placeholder: "+7 999 123 45 67", value: self.settings.string(Larp.phoneKey) ?? "")])], ok: alkuL("Сохранить", "Save"))
                guard let values = await modals.form(form) else { return }
                let digits = values.text("phone").filter { $0.isNumber && $0.isASCII }
                self.settings.set(Larp.phoneKey, digits)
                self.settings.set(AlkuGramNumber.larpPhoneMode.key, digits.isEmpty ? 0 : 2)
                self.alkuGramChanged()
            }
            return true
        }
        if id == "larpBadge", value == 1 {
            chooseEmoji(title: alkuL("Значок верификации от бота", "Bot Verification Badge"),
                        sections: [("", TDObject("getRecentEmojiStatuses")), ("", TDObject("getThemedEmojiStatuses")), ("", TDObject("getDefaultEmojiStatuses"))], removes: false) { [weak self] pick in
                guard let self, let id = pick?.id, let emoji = Int(id) else { return }
                Task { @MainActor in
                    let before = self.settings.string(Larp.organizationKey) ?? ""
                    let form = ModalForm(title: alkuL("Организация", "Organization"), sections: [.init(footer: alkuL("Чьей проверкой подписан значок. Видно только вам.", "Who the badge says verified you. Only you see it."),
                                                      rows: [.text("name", value: before.isEmpty ? "AlkuGram" : before)])],
                                         ok: alkuL("Готово", "Done"))
                    if let values = await self.modals?.form(form) { self.settings.set(Larp.organizationKey, values.text("name").trimmingCharacters(in: .whitespacesAndNewlines)) }
                    self.settings.set(AlkuGramNumber.larpBotBadgeFileId.key, emoji)
                    self.alkuGramChanged()
                }
            }
            return true
        }
        return false
    }
}
