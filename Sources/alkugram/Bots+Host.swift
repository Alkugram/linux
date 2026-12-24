import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient

/// What the documents' bot actions do. A view keeps the library functions it finds when it is made, so these are
/// declared before the composer's view and filled in by `installBots`.
nonisolated(unsafe) private var botActions: [String: ([Value]) -> Void] = [:]

func declareBotActions(_ libraries: LoomLibraries) {
    for name in ["chatKeyboard.press"] {
        libraries.implementAction(name) { args, call in
            call.reply()
            botActions[name]?(args)
        }
    }
}

/// Bots (docs/parity.md P5): the buttons under their messages. In demo mode the Weather Bot (2004) has one of each.
@MainActor
func installBots(_ app: AppContext, input: LoomView, attach: AttachHost) {
    let bots = BotActions(account: app.account, strings: app.strings, modals: app.modals, pickers: app.pickers)
    messageButtons = bots
    bots.active = app.demo != nil || shot == nil
    bots.log = { print("alkugram: \($0)") }
    bots.avatar = { app.avatars.name(forUser: app.account.store.users[$0], id: $0, size: $1) }
    bots.usernameError = { usernameError($0, app.strings) }
    bots.openLink = { openLink($0) }
    bots.openOutside = { openExternal($0) }
    bots.openProfile = { app.openProfile($0) }
    bots.copy = { app.actions.copy($0) }
    bots.setField = { text in
        app.pane.field.set(text)
        app.pane.field.focus()
    }
    bots.openChat = { chat, text in
        openChat(chat, over: true)
        // After the chat's own draft is back in the composer.
        app.after(0.2) {
            guard app.pane.chatId == chat else { return }
            bots.setField(text)
        }
    }

    installWebApps(app, bots: bots)
    app.after(0) { linkOpener?.createBot = { bot, name, username in Task { @MainActor in _ = await bots.createBot(manager: bot, name: name, username: username, viaLink: true) } } }

    let click = historyClicks.onClick
    historyClicks.onClick = { target, row in
        guard target.hasPrefix("markup:"), let chat = app.history.chatId else { click?(target, row); return }
        print("alkugram: click \(target)")
        Task { @MainActor in await bots.press(target, chat: chat); LoomTransaction.flush() }
    }
    // The bot's keyboard under the composer.
    let keyboard = BotKeyboard(account: app.account, pane: app.pane)
    bots.sendContent = { content, reply in app.pane.send([[content]]) { if let reply { $0.reply = reply } } }
    bots.openPlace = { attach.pickPlace(destination: "select", done: $0) }
    bots.openPoll = { attach.openPoll(isQuiz: $0) }
    var shown = Value.null
    func updateKeyboard() {
        keyboard.update()
        let record = keyboard.record(width: app.shell.chatFrame.width, scale: Double(scale), palette: app.palette)
        if record != shown { shown = record; input.runtime.set("kbd", record) }
    }
    app.onAccountChange { type in
        if ["updateChatReplyMarkup", "updateNewChat", "updateUser", "updateSupergroup", "updateChatPermissions", "updateChatBlockList", "updateNewMessage"].contains(type) { updateKeyboard() }
    }
    app.onChatLayout { updateKeyboard() }
    app.onTheme { _ in updateKeyboard() }
    let sized = app.shell.onChatSize
    app.shell.onChatSize = { size in sized?(size); updateKeyboard() }
    if let demo = app.demo {
        // --bot-menu-app <title>: the menu button opens a mini app.
        DemoBots.menuApp = app.option("--bot-menu-app")
        DemoBots.showsWidget = app.flag("--bot-widget")
        DemoBots.install(demo, account: app.account)
    }
    installSuggestionImages(app)
    let suggestions = try? BotSuggestions(app, input: input, bots: bots)
    botSuggestions = suggestions
    if let suggestions { installSuggestions(app, panel: suggestions) }
    let description = suggestions.flatMap { try? BotDescription(app, infos: $0.infos, input: input) }
    suggestions?.onInfo = { description?.update() }
    let emit = input.onEmit
    input.onEmit = { name, args in
        switch name == "composer" ? args.first?.asString : nil {
        case "keyboard": keyboard.toggle(); updateKeyboard()
        case "botmenu": suggestions?.pressMenu()
        default: emit?(name, args)
        }
    }
    botActions["chatKeyboard.press"] = { args in
        guard args.count == 3, let current = keyboard.current, args[2].asString == "\(current.chat):\(current.message)",
              let button = current.markup.button(Int(args[0].asDouble ?? -1), Int(args[1].asDouble ?? -1)) else { return }
        print("alkugram: bot keyboard \(args[0].text):\(args[1].text)")
        Task { @MainActor in
            let used = await bots.pressKey(button, message: current.message, chat: current.chat)
            if used, case .keyboard(_, _, oneTime: true) = current.markup.kind { keyboard.used(current.chat, current.message) }
            LoomTransaction.flush()
        }
    }
    let sent = app.pane.onSent
    app.pane.onSent = { options in
        sent?(options)
        if let chat = app.pane.writeChatId { keyboard.sent(options, chat: chat) }
    }
    let switched = app.pane.onSwitch
    app.pane.onSwitch = { chat in
        switched?(chat)
        // Once the pane shows the chat.
        app.after(0) { updateKeyboard(); suggestions?.update(); description?.update() }
    }
    app.after(0) {
        updateKeyboard()
        suggestions?.update()
        description?.update()
        linkOpener?.prepareStart = { chat, parameter in app.after(0) { if app.pane.chatId == chat { app.pane.prepareStart(chat, parameter: parameter) } } }
    }

    if let demo = app.demo {
        // --bot-keyboard <keys|one-time|persistent|reply>: what the Weather Bot asks the composer for.
        if let kind = app.option("--bot-keyboard") {
            app.after(0.5) {
                app.account.history.insert([DemoBots.message(DemoBots.keyboardMessage, "What would you like to know?", ago: 30)])
                app.account.store.apply(DemoBots.keyboard(kind == "reply" ? [] : DemoBots.keys, oneTime: kind == "one-time", persistent: kind == "persistent",
                                                          placeholder: kind == "reply" ? "Your city" : "Ask about the weather", force: kind == "reply"))
                updateKeyboard()
            }
        }
    }
}

/// The list over the composer, for the features that add to it.
weak var botSuggestions: BotSuggestions?

/// Payments+Host.swift gives it what pays an invoice.
var messageButtons: BotActions?
