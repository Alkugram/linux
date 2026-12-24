import AlkuDesktop
import Foundation

// A fake org.freedesktop.Notifications daemon for checking AlkuGram's notifications where no desktop runs (the build
// container): prints each call and, with --click SECONDS, clicks every notification that long after it came.
//
//   dbus-run-session -- sh -c 'alkugram-notify-fake --click 1 & alkugram --demo …'

// It is a fake keyring too: --secrets keeps AlkuGram's database keys (--secrets-file PATH across starts), --secrets-locked needs
// a prompt first, which --secrets-refuse says no to.

var arguments = Array(CommandLine.arguments.dropFirst())
let clicks = arguments.firstIndex(of: "--click").flatMap { $0 + 1 < arguments.count ? Double(arguments[$0 + 1]) : nil }
let seconds = arguments.firstIndex(of: "--for").flatMap { $0 + 1 < arguments.count ? Double(arguments[$0 + 1]) : nil } ?? 3600
guard case let .success(bus) = DBusConnection.session() else {
    FileHandle.standardError.write(Data("alkugram-notify-fake: no session bus\n".utf8))
    exit(1)
}
var keyring: FakeSecretService?
if arguments.contains("--secrets") {
    let file = arguments.firstIndex(of: "--secrets-file").flatMap { $0 + 1 < arguments.count ? URL(fileURLWithPath: arguments[$0 + 1]) : nil }
    let secrets = FakeSecretService(bus: bus, file: file)
    secrets.isLocked = arguments.contains("--secrets-locked")
    secrets.unlocks = !arguments.contains("--secrets-refuse")
    guard secrets.start() else { exit(1) }
    keyring = secrets
}
let server = FakeNotificationServer(bus: bus)
server.clicks = clicks
guard server.start() else {
    FileHandle.standardError.write(Data("alkugram-notify-fake: org.freedesktop.Notifications is taken\n".utf8))
    exit(1)
}
print("fake daemon: listening as org.freedesktop.Notifications (\(bus.uniqueName))")
fflush(stdout)
runGLibLoop(for: seconds)
