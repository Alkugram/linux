import AlkuCore
import AlkuLoom
import Foundation
import LoomUI

/// The avatar constructor (AvatarConstructor): the account's photo in Settings, its public photo, a group's and a channel's.
/// Command line, demo mode only (view `modal` for --pointer):
///   --avatar me|<chat id>   opens it at once; what it makes is not sent, its file's name is printed
///   --video-photo <file>    the same for a video cut to a video photo
func installAvatarConstructor(_ app: AppContext) {
    let constructor = AvatarConstructor(account: app.account, emoji: customEmoji, modals: app.modals, strings: app.strings, palette: app.palette)
    constructor.scale = appTheme.scale
    constructor.onPremium = { app.settings.onPremium() }
    constructor.prepare = { panel in
        panel.icon = { appTheme.icons.image($0) }
        if app.demo != nil { panel.sets.isReady = { true } }
    }
    appTheme.generated["avatarPattern"] = { [weak constructor] in constructor?.image($0) }
    app.onTheme { constructor.palette = $0 }
    app.settings.avatarConstructor = constructor
    guard app.demo != nil else { return }
    func tell(_ photo: PhotoFile?) { print("alkugram: photo: \(photo.map { "\($0.isVideo ? "video" : "picture") \($0.path) still \($0.still)" } ?? "none")") }
    if let whose = app.option("--avatar") {
        app.after(1.5) { constructor.open(Int64(whose).map { .chat($0) } ?? .me) { tell($0) } }
    }
    if let path = app.option("--video-photo") { app.after(1) { app.settings.photoEditors?.photo(path) { tell($0) } } }
}
