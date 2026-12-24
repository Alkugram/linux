import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomUI
import TDClient

/// "Set Photo" of a contact's profile, the rows of the Mac's edit page (UserInfoEntries): a photo only this account sees,
/// a photo suggested to the contact, and going back to the contact's own. `--contact-photo <file>` answers the file dialog
/// (demo mode only).
extension PeersHost {
    func contactPhoto(_ user: Int64) {
        guard let person = app.account.store.users[user] else { return }
        let name = person.firstName.isEmpty ? person.name : person.firstName
        func text(_ key: String) -> String { strings(key).replacingOccurrences(of: "%@", with: name).replacingOccurrences(of: "%1$@", with: name) }
        var items = [MenuItem("set", "", text("UserInfo.SetPhoto"), icon: "menu_camera"), MenuItem("suggest", "", text("UserInfo.SuggestPhoto"), icon: "menu_share")]
        if profile.fullInfo?.object("personal_photo") != nil { items.append(MenuItem("reset", "UserInfo.ResetPhoto", "Reset to Original Photo", destructive: true, icon: "menu_delete")) }
        app.showMenu(items, at: PointerScript.last ?? profileMenuPoint()) { [weak self] picked in
            guard let self else { return }
            if picked == "reset" {
                Task { @MainActor in
                    guard await self.app.modals.confirm(text: text("UserInfo.ResetPhoto.Confirm"), ok: self.strings("UserInfo.ResetPhoto.Confirm.OK")) else { return }
                    await self.sendPhoto("setUserPersonalProfilePhoto", user, nil, done: nil)
                }
                return
            }
            let use: ([String]) -> Void = { paths in
                guard let path = paths.first else { return }
                self.app.settings.photoEditors?.square(path) { file in
                    guard let file else { return }
                    let sets = picked == "set", key = sets ? "UserInfo.SetPhoto" : "UserInfo.Suggest"
                    Task { @MainActor in
                        defer { try? FileManager.default.removeItem(atPath: file) }
                        guard await self.app.modals.confirm(title: self.strings(key + ".Title"), text: text(key + ".Confirm"), ok: self.strings(key + ".Confirm.OK")) else { return }
                        await self.sendPhoto(sets ? "setUserPersonalProfilePhoto" : "suggestUserProfilePhoto", user, file, done: text(key + ".Tooltip"))
                    }
                }
            }
            if self.app.demo != nil, let path = self.app.option("--contact-photo") { use([path]); return }
            FileChooser.open(title: self.strings("UserInfo.SetPhoto.Title"), media: true, use)
        }
    }

    @MainActor
    private func sendPhoto(_ request: String, _ user: Int64, _ path: String?, done: String?) async {
        var fields: [String: Any] = ["user_id": user]
        do {
            if let path {
                // Answered once the picture is uploaded.
                fields["photo"] = ["@type": "inputChatPhotoStatic", "photo": ["@type": "inputFileLocal", "path": path] as [String: Any]] as [String: Any]
            }
            _ = try await app.account.client.request(TDObject(request, fields))
            profile.reloadInfo()
            if let done { app.modals.toast(done) }
        } catch { app.modals.toast(peerError(error, strings)) }
        LoomTransaction.flush()
    }
}
