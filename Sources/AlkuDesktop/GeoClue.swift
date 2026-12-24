import AlkuCore
import Foundation

/// Where the computer is, from GeoClue (org.freedesktop.GeoClue2 on the system bus), which asks the desktop's agent whether
/// this app may know. Nothing is asked before `start`.
public final class GeoClue: LocationSource {
    static let name = "org.freedesktop.GeoClue2", client = name + ".Client", properties = "org.freedesktop.DBus.Properties"
    static let manager = "/org/freedesktop/GeoClue2/Manager"

    public var onPosition: ((UserPosition) -> Void)?
    public var onProblem: ((LocationProblem) -> Void)?
    private let connect: () -> DBusConnection?
    private var bus: DBusConnection?
    private var path: String?
    /// Answers to an older start are dropped.
    private var turn = 0

    /// `bus`: another bus than the system's, for tests.
    public init(bus: @escaping () -> DBusConnection? = { try? DBusConnection.system().get() }) { connect = bus }

    public func start() {
        turn += 1
        let mine = turn
        guard let bus = connect() else {
            DispatchQueue.main.async { [weak self] in if self?.turn == mine { self?.onProblem?(.absent) } }
            return
        }
        self.bus = bus
        call(bus, Self.manager, Self.name + ".Manager", "GetClient", [], mine) { [weak self] reply in
            guard let self, let path = reply[0]?.asString else { return }
            self.path = path
            // Before Start: the first place may come with its answer.
            bus.subscribe(sender: Self.name, path: path, interface: Self.client, signal: "LocationUpdated") { [weak self] _, arguments in
                guard let self, self.turn == mine, let place = arguments[1]?.asString, place != "/" else { return }
                self.read(bus, place, mine)
            }
            // DesktopId is what the agent knows the app by; 8: as exact as it can.
            let wanted: [(String, DBusValue)] = [("DesktopId", .string(AppIdentity.id)), ("RequestedAccuracyLevel", .uint32(8)), ("DistanceThreshold", .uint32(5))]
            func set(_ index: Int) {
                guard index < wanted.count else {
                    // The desktop may ask the user meanwhile.
                    self.call(bus, path, Self.client, "Start", [], mine, timeout: 120_000) { _ in }
                    return
                }
                self.call(bus, path, Self.properties, "Set", [.string(Self.client), .string(wanted[index].0), .variant(wanted[index].1)], mine) { _ in set(index + 1) }
            }
            set(0)
        }
    }

    public func stop() {
        turn += 1
        if let bus, let path { bus.call(Self.name, path: path, interface: Self.client, method: "Stop") }
        bus = nil
        path = nil
    }

    private func read(_ bus: DBusConnection, _ place: String, _ mine: Int) {
        call(bus, place, Self.properties, "GetAll", [.string(Self.name + ".Location")], mine) { [weak self] reply in
            guard case let .dict(fields)? = reply[0] else { return }
            func number(_ name: String) -> Double? { fields.first { $0.0 == name }?.1.asDouble }
            guard let latitude = number("Latitude"), let longitude = number("Longitude"), abs(latitude) <= 90, abs(longitude) <= 180 else { return }
            // -1: not known.
            let heading = number("Heading").flatMap { $0 >= 0 && $0 <= 360 ? ($0.rounded() == 0 ? 360 : Int($0.rounded())) : nil }
            self?.onPosition?(UserPosition(latitude: latitude, longitude: longitude, accuracy: max(0, number("Accuracy") ?? 0), heading: heading))
        }
    }

    private func call(_ bus: DBusConnection, _ path: String, _ interface: String, _ method: String, _ arguments: [DBusValue], _ mine: Int, timeout: Int32 = 20_000,
                      _ done: @escaping (DBusValue) -> Void) {
        bus.call(Self.name, path: path, interface: interface, method: method, arguments: .tuple(arguments), timeout: timeout) { [weak self] result in
            guard let self, self.turn == mine else { return }
            switch result {
            case let .success(reply): done(reply)
            case let .failure(error): self.onProblem?(Self.problem(error))
            }
        }
    }

    static func problem(_ error: DBusError) -> LocationProblem {
        // The service is known and cannot be started.
        if error.name?.contains(".Spawn.") == true { return .absent }
        switch error.name?.split(separator: ".").last {
        case "ServiceUnknown", "NameHasNoOwner", "UnknownMethod", "UnknownObject", "UnknownInterface": return .absent
        case "AccessDenied": return .denied
        case "NoReply", "Timeout", "TimedOut": return .unknown
        default: return .failed(error.message)
        }
    }
}
