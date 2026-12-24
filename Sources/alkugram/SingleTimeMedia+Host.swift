import AlkuCore
import AlkuLoom
import Foundation
import TDClient

/// One-time voice and video messages open in a viewer of their own.
func installSingleTimeMedia(_ app: AppContext, voice: VoicePlayback) {
    let once = SingleTimeMedia(account: app.account, history: app.history, modals: app.modals, palette: { appTheme.palette })
    if app.demo != nil {
        once.demoFile = { message in PlayerTrack(chatId: message.chatId, messageId: message.id, content: message.content ?? TDObject("messageVoiceNote"), name: "", strings: app.strings).flatMap { voice.demoFile?($0) } }
    }
    once.onDust = { app.dust(app.shell.convert($0, from: app.modals.view), $1) }
    once.layers = { mediaPlayback.hostedLayer($0) }
    let sound = mediaPlayback.sound
    mediaPlayback.sound = { once.sound(of: $0) ?? sound($0) }
    once.onSound = { mediaPlayback.soundChanged() }
    voice.onOnce = { once.open($0) }
    let raw = app.account.onRawUpdate
    app.account.onRawUpdate = { raw?($0); once.handle($0) }
    app.onSilence { if once.isOpen { app.modals.top?.finish(nil) } }
}
