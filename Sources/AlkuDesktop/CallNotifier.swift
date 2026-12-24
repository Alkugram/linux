import Foundation

/// The desktop notification of an incoming call: it stays until the call is answered or ends, with Accept and Decline.
public final class CallNotifier {
    public enum Answer { case open, accept, decline }
    public var onAnswer: ((Answer) -> Void)?
    public var log: (String) -> Void = { FileHandle.standardError.write(Data("alkugram: \($0)\n".utf8)) }

    private let bus: DBusConnection
    private var id: UInt32?
    /// Grows with every show and hide, so that a late answer to Notify for a call that is over is closed at once.
    /// As DesktopNotifier's.
    public var onActivationToken: ((String) -> Void)?
    private var serial = 0
    private static let path = "/org/freedesktop/Notifications", name = "org.freedesktop.Notifications"

    public init(bus: DBusConnection) {
        self.bus = bus
        bus.subscribe(sender: nil, path: Self.path, interface: Self.name, signal: nil) { [weak self] member, args in
            guard let self, let id = args[0]?.asUInt32, id == self.id else { return }
            if member == "NotificationClosed" { self.id = nil }
            if member == "ActivationToken", let token = args[1]?.asString { self.onActivationToken?(token) }
            guard member == "ActionInvoked", case let .string(action)? = args[1] else { return }
            self.onAnswer?(["accept": .accept, "decline": .decline][action] ?? .open)
        }
    }

    /// Notify's arguments: urgent, never expiring, in the call category the desktops ring for.
    static func arguments(title: String, body: String, accept: String, decline: String, image: String?) -> DBusValue {
        var hints: [(String, DBusValue)] = [("desktop-entry", .string(DesktopNotifier.desktopEntry)), ("category", .string("call.incoming")),
                                            ("urgency", .byte(2)), ("suppress-sound", .bool(true))]
        if let image { hints.append(("image-path", .string(image))) }
        return .tuple([.string(DesktopNotifier.appName), .uint32(0), .string(DesktopNotifier.desktopEntry), .string(title), .string(body),
                       .strings(["default", "Open", "accept", accept, "decline", decline]), .dict(hints), .int32(0)])
    }

    public func show(title: String, body: String, accept: String, decline: String, image: String?) {
        hide()
        let serial = serial
        bus.call(Self.name, path: Self.path, interface: Self.name, method: "Notify",
                 arguments: Self.arguments(title: title, body: body, accept: accept, decline: decline, image: image)) { [weak self] result in
            guard let self else { return }
            switch result {
            case let .success(reply):
                guard let id = reply[0]?.asUInt32 else { return }
                if self.serial == serial { self.id = id } else { self.close(id) }
            case let .failure(error):
                self.log("call notification: \(error)")
            }
        }
    }

    public func hide() {
        serial += 1
        if let id { close(id) }
        id = nil
    }

    private func close(_ id: UInt32) {
        bus.call(Self.name, path: Self.path, interface: Self.name, method: "CloseNotification", arguments: .tuple([.uint32(id)]))
    }
}
