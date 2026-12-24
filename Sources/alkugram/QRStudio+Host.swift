import AlkuCore
import AlkuLoom
import Foundation

/// The QR studio (QRStudio): from a profile, a group's or a channel's page, an invite link and one's own code in Settings.
/// Command line, demo mode only (view `modal` for --pointer):
///   --qr me|<chat id>|<link>   opens it at once
private(set) var qrStudio: QRStudio?

func installQRStudio(_ app: AppContext) {
    let studio = QRStudio(account: app.account, emoji: customEmoji, icons: appTheme.icons, modals: app.modals, strings: app.strings, palette: app.palette)
    studio.scale = appTheme.scale
    studio.prepare = { panel in
        panel.icon = { appTheme.icons.image($0) }
        if app.demo != nil { panel.sets.isReady = { true } }
    }
    studio.onPremium = { app.settings.onPremium() }
    studio.onGiftShop = { _ = tabPages.onSettingsOpen?("gift") }
    studio.onCopyLink = { app.actions.copy($0) }
    studio.onCopyImage = { PictureClipboard.copy($0) }
    studio.onSaveImage = { path in
        guard let saved = try? MediaViewer.saveToDownloads(path, name: "qr-code.jpg") else { return false }
        print("alkugram: qr: saved \(saved)")
        app.modals.toast(app.strings("GalleryView.FastSave.Image1", fallback: "Saved to Downloads").replacingOccurrences(of: "[", with: "").replacingOccurrences(of: "]()", with: ""))
        return true
    }
    studio.onShareImage = { path, link in app.actions.sharePicture(path, width: 1080, height: 1920, caption: link) }
    appTheme.generated["qrStudio"] = { [weak studio] in studio?.image($0) }
    app.onTheme { studio.palette = $0 }
    qrStudio = studio

    let open = tabPages.onSettingsOpen
    tabPages.onSettingsOpen = { id in
        guard id == "headerQr", let me = app.account.store.myId else { return open?(id) ?? false }
        openQR(app, peer: me)
        return true
    }
    guard app.demo != nil, let what = app.option("--qr") else { return }
    app.after(1.5) {
        if what == "me" { openQR(app, peer: app.account.store.myId ?? 0) } else if let peer = Int64(what) { openQR(app, peer: peer) } else { openQR(app, link: what) }
    }
}

/// The code of a person, a group or a channel; `link` when the caller knows it already.
func openQR(_ app: AppContext, peer: Int64, link known: String? = nil) {
    let store = app.account.store, isMe = peer == store.myId
    var username = "", link = known ?? "", canEdit = isMe
    if let user = store.users[peer] {
        username = ((user.raw.object("usernames")?["active_usernames"] as? [Any])?.first as? String) ?? user.username ?? ""
        // A number reads as a link of its own; one's own number is not given away (it gets a link that ends).
        if username.isEmpty, link.isEmpty, !isMe, let phone = user.raw.string("phone_number"), !phone.isEmpty { link = "https://t.me/+" + phone }
    } else if let group = store.chats[peer]?.raw.object("type")?.int("supergroup_id") {
        username = ((store.supergroups[group]?.object("usernames")?["active_usernames"] as? [Any])?.first as? String) ?? ""
        canEdit = app.account.chatRights(peer)?.has("changeInfo") == true
        if username.isEmpty, link.isEmpty { link = "https://t.me/c/\(group)" }
    }
    if !username.isEmpty { link = "https://t.me/" + username }
    guard isMe || !link.isEmpty else { return }
    qrStudio?.open(.init(peer: peer, link: link, username: username, canEdit: canEdit))
}

/// A link's code (an invite link): its look is this computer's.
func openQR(_ app: AppContext, link: String) { qrStudio?.open(.init(peer: nil, link: link, canEdit: true)) }
