import AlkuCore
import Foundation
import TDClient

/// What Lockdown Mode asks at each place, in the Mac's words.
extension Lockdown {
    private static func l(_ key: String, _ value: String? = nil) -> String {
        let text = Strings.shared(key)
        guard let value else { return text }
        return text.replacingOccurrences(of: "%1$@", with: value).replacingOccurrences(of: "%@", with: value)
    }

    // MARK: Chats

    /// Opening a chat: own chat, contacts, groups and channels are free. `clicked`: a click on its row in the chat list; other ways
    /// (search, links, notifications) are asked about only under a rule stricter than its default, as on the Mac.
    public static func openChat(_ chat: Int64, clicked: Bool, _ store: Store, open: @escaping () -> Void) {
        guard isEnabled, let type = store.chats[chat]?.raw.object("type"), let user = type.int("user_id"), !isKnown(user, store) else { open(); return }
        let isBot = store.users[user]?.type == "userTypeBot", name = store.users[user]?.name ?? store.chats[chat]?.title ?? l("Lockdown.ChatConfirmation.ThisPerson")
        if isBot {
            authorize(.bots, .extended, Question(title: l("Lockdown.Confirm.OpenBotChatTitle"), text: l("Lockdown.Confirm.IsBot", name), action: l("Lockdown.ChatConfirmation.OpenChat"),
                                                 blocked: l("Lockdown.Blocked.Bots"))) { if $0 { open() } }
        } else {
            authorize(.nonContactChats, clicked && type.type != "chatTypeSecret" ? .baseline : .extended, Question(
                title: l("Lockdown.ChatConfirmation.OpenNonContactChatTitle"), text: l("Lockdown.ChatConfirmation.NonContactInfo", name),
                action: l("Lockdown.ChatConfirmation.OpenChat"), blocked: l("Lockdown.Blocked.NonContactChats"))) { if $0 { open() } }
        }
    }

    // MARK: Media

    /// A click on a picture that is held back.
    static func reveal(_ message: HistoryMessage, then: @escaping () -> Void) {
        authorize(.media, .baseline, Question(title: l("Lockdown.Confirm.ShowMediaTitle"), text: l("Lockdown.Confirm.ShowMediaInfo"), action: l("Lockdown.Confirm.ShowMedia"),
                                   blocked: l("Lockdown.Blocked.NonContactMedia"))) { shows in
            guard shows else { return }
            revealed.insert(key(message))
            then()
        }
    }

    // MARK: The web

    public static func openLink(_ url: String, open: @escaping () -> Void) {
        authorize(.links, .baseline, Question(title: l("InApp.Links.OpenLinkTitle"), text: url, action: l("Lockdown.Confirm.Open"), blocked: l("Lockdown.Blocked.Links"))) { if $0 { open() } }
    }

    @MainActor static func opensMiniApp(_ name: String, game: Bool) async -> Bool {
        await authorized(.miniApps, .baseline, Question(title: l(game ? "Lockdown.Confirm.OpenGameTitle" : "Lockdown.Confirm.OpenMiniAppTitle"), text: name,
                                             action: l(game ? "Lockdown.Confirm.OpenGame" : "Lockdown.Confirm.Open"), blocked: l("Lockdown.Blocked.MiniApps")))
    }

    // MARK: Files

    /// The Mac's list of extensions that may hold code, and archives (LockdownFileActions).
    static let riskyExtensions = Set("""
        sh bash zsh csh tcsh ksh fish command tool terminal svg html htm shtml xhtml xhtm mhtml webarchive app exe msi scr bat cmd com bin run out pkg mpkg dmg iso img \
        sparseimage xip docm xlsm pptm alias lnk fileloc inetloc webloc url desktop plist conf ini md scpt scptd applescript workflow action osax jar class py pyc pyz pyzw \
        pyw pl pm rb php lua tcl js jse mjs vbs vbe wsf ps1 psm1 mobileconfig prefpane saver kext plugin bundle framework dylib so qlgenerator mdimporter appex xpc zip rar \
        7z tar gz tgz bz2 tbz xz txz zst lz lzma cpio cpgz apk ipa deb rpm appimage \
        flatpak flatpakref flatpakrepo snap service theme elf ko
        """.split(separator: " ").map(String.init))
    private static let riskyTypes: Set<String> = [
        "text/html", "application/xhtml+xml", "image/svg+xml", "application/x-sh", "application/x-shellscript", "text/x-shellscript", "application/javascript", "text/javascript", "application/zip",
        "application/x-7z-compressed", "application/x-rar-compressed", "application/vnd.rar", "application/x-tar", "application/gzip", "application/x-executable", "application/x-desktop",
        "application/vnd.debian.binary-package", "application/x-rpm", "application/java-archive", "text/x-python", "application/x-msdownload", "application/vnd.android.package-archive",
    ]
    private static let pages: Set<String> = ["html", "htm", "xhtml", "shtml", "xhtm"]

    static func isRisky(name: String, type: String?) -> Bool {
        let name = name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return riskyExtensions.contains((name as NSString).pathExtension) || type.map { riskyTypes.contains($0.lowercased()) } == true
    }

    /// Messages with a document only: its name and type say what it is.
    static func isRisky(_ message: HistoryMessage) -> Bool {
        guard let document = message.content?.object("document") else { return false }
        return isRisky(name: message.fileName, type: document.string("mime_type"))
    }

    public static func download(_ message: HistoryMessage, start: @escaping () -> Void) {
        guard isRisky(message) else { start(); return }
        authorize(.riskyFiles, .baseline, Question(title: l("Lockdown.FileActions.DownloadRiskyFileTitle"), text: l("Lockdown.FileActions.DownloadRiskyFileInfo", message.fileName),
                                        action: l("Lockdown.FileActions.Download"), blocked: l("Lockdown.Blocked.RiskyFiles"))) { if $0 { start() } }
    }

    /// `open(false)`: only its folder may be shown. Of the risky files only web pages may be opened at all.
    static func openFile(_ message: HistoryMessage, open: @escaping (Bool) -> Void) {
        guard rule(.riskyFiles) != .allow, isRisky(message) else { open(true); return }
        guard rule(.riskyFiles) == .never || pages.contains((message.fileName.lowercased() as NSString).pathExtension) else { open(false); return }
        authorize(.riskyFiles, .baseline, Question(title: l("Lockdown.FileActions.OpenRiskyFileTitle"), text: message.fileName, action: l("Lockdown.FileActions.OpenFile"),
                                        blocked: l("Lockdown.Blocked.RiskyFiles"))) { if $0 { open(true) } }
    }

    static func export(_ message: HistoryMessage, save: @escaping () -> Void) {
        guard isRisky(message) else { save(); return }
        authorize(.riskyFiles, .extended, Question(title: l("Lockdown.FileActions.ExportRiskyFileTitle"), text: l("Lockdown.FileActions.ExportRiskyFileInfo", message.fileName),
                                                   action: l("Lockdown.FileActions.ExportFile"), blocked: l("Lockdown.Blocked.RiskyFiles"))) { if $0 { save() } }
    }

    // MARK: Deleting

    /// `TDClient.hold`: true when the request waits here for the user (or is refused).
    public static func holds(_ request: TDObject, _ account: Account, go: @escaping (Bool) -> Void) -> Bool {
        guard let scope = destroys(request), rule(.destructiveActions, scope) != .allow else { return false }
        // Giving up a message that never went out deletes nothing.
        if request.type == "deleteMessages", let chat = request.int("chat_id") {
            let ids = Set(request.ints("message_ids")), unsent = account.history.messages(chat).filter { ids.contains($0.id) && $0.delivery != .sent }
            if !ids.isEmpty, unsent.count == ids.count { return false }
        }
        let clears = request.type != "deleteMessages"
        authorize(.destructiveActions, scope, Question(
            title: clears ? alkuL("Удалить переписку?", "Delete Chat History?") : alkuL("Удалить сообщения?", "Delete Messages?"),
            text: request.int("chat_id").flatMap { account.store.chats[$0]?.title } ?? "",
            action: alkuL("Удалить", "Delete"), blocked: l("Lockdown.Blocked.DestructiveActions")), done: go)
        return true
    }
}
