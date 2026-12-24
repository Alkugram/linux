import AlkuCore
import AlkuDesktop
import AlkuLoom
import Foundation

private(set) var oneCopy: OneCopy?
/// Links this start was given ("alkugram tg://resolve?domain=…").
private var startLinks: [String] = []

/// At the very start, before the account's folder is opened: with a copy running, this one passes its links on and ends.
/// A folder outside of the accounts' (`--dir`), the test servers, demo mode and shots stay apart; `--one-copy` makes demo mode take part.
func becomeTheOneCopy() {
    let given = CommandLine.arguments
    startLinks = given.indices.dropFirst().filter { OneCopy.isLink(given[$0]) && given[$0 - 1] != "--link" }.map { given[$0] }
    let accounts = AccountsDirectory.defaultRoot().standardizedFileURL.path
    let isUsers = !demo && URL(fileURLWithPath: directory).standardizedFileURL.path.hasPrefix(accounts + "/")
    guard shot == nil, flag("--one-copy") || isUsers, case let .success(bus) = DBusConnection.session() else { return }
    let copy = OneCopy(bus: bus)
    if copy.claim() { oneCopy = copy; return }
    // The start with the system, when the app is there already, changes nothing.
    if given.contains("--hidden"), startLinks.isEmpty { _exit(0) }
    guard copy.passOn(startLinks) else {
        // Two copies on one folder would lose the messages' database.
        fail("AlkuGram is running already, and does not answer")
    }
    print("alkugram: passed on to the running copy")
    fflush(stdout)
    _exit(0)
}

/// Links wait for the unlock and for the account to be signed in.
func installOneCopy(_ app: AppContext) {
    func open(_ links: [String], tries: Int = 600) {
        guard let link = links.last else { return }
        guard app.demo != nil || app.account.authState == .ready else {
            if tries > 0 { app.after(0.5) { open(links, tries: tries - 1) } }
            return
        }
        linkOpener?.open(link)
    }
    func take(_ links: [String]) {
        guard !links.isEmpty else { return }
        if let windowLock { windowLock.whenUnlocked { open(links) } } else { open(links) }
    }
    oneCopy?.onStart = { links, token in
        print("alkugram: another start\(links.isEmpty ? "" : " with a link")")
        bringForward(token)
        take(links)
    }
    let given = startLinks
    app.after(0.6) { take(given) }
}
