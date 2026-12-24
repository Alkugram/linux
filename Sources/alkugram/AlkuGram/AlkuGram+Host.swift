import AlkuCore
import AlkuLoom
import Foundation
import LoomUI

/// AlkuGram's own features: each has a file beside this one or in AlkuLoom/AlkuGram, and is switched in Settings ▸ AlkuGram.
func installAlkuGram(_ app: AppContext) {
    let set = app.option("--alku")
    if let set { AlkuGramDemo.set(set) }
    installEditHistory(app)
    // Demo shots of stories open them at once, unless the check is about the question.
    installAlkuGramPrivacy(app, stories: stories, asksInShots: shot == nil || set?.contains("askSpyStories") == true)
    installAlkuGramChats(app)
    installAlkuGramProfile(app)
    MainActor.assumeIsolated { installAlkuGramCloud(app) }
    AlkuGramDemo.install(app)
}

/// Edits and deletions: bots' are left out unless "Bot Edits and Deletions" is on; the message menu's Edit History.
private func installEditHistory(_ app: AppContext) {
    app.account.history.tracks = { [unowned account = app.account] in AlkuGramSwitch.trackBotMessages.isOn || !account.isBotMessage($0) }
    app.actions.onEditHistory = { [unowned app] message in
        Task { @MainActor in await app.modals.editHistory(message, palette: app.palette) { TextClipboard.copy(FormattedText($0)) } }
    }
}

/// The rating's card, and what LARP changes shown at once.
private func installAlkuGramProfile(_ app: AppContext) {
    profileColumn.onRating = { [unowned app] in profile.openRating(app.modals, icons: appTheme.icons); LoomTransaction.flush() }
    let settings = LocalSettings.shared, changed = settings.onChange
    settings.onChange = { key in
        changed?(key)
        if key.hasPrefix("alkugram.larp") || key == AlkuGramSwitch.showProfileIdRow.key { tabPages.setNeedsUpdate(); profile.refreshAlkuGram() }
    }
}
