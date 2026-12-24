import CGio
import Foundation

/// What plays, for the desktop's player controls and the keyboard's media keys: org.mpris.MediaPlayer2 on the session
/// bus, as MPNowPlayingInfoCenter and MPRemoteCommandCenter are for the Mac (AudioPlayerController). The name is taken
/// while there is a track and given back with it, so that the desktop shows no empty player.
public final class MediaControls {
    public struct Track: Equatable {
        public var id: String
        public var title: String
        public var artist: String
        /// Seconds; 0 when not known.
        public var duration: Double
        /// A picture on the disk.
        public var art: String?
        public init(id: String, title: String, artist: String, duration: Double, art: String? = nil) {
            self.id = id
            self.title = title
            self.artist = artist
            self.duration = duration
            self.art = art
        }
    }

    public struct State: Equatable {
        public var track: Track?
        public var isPlaying = false
        public var rate = 1.0, volume = 1.0
        public var canNext = false, canPrevious = false
        public init(track: Track? = nil, isPlaying: Bool = false, rate: Double = 1, volume: Double = 1, canNext: Bool = false, canPrevious: Bool = false) {
            self.track = track
            self.isPlaying = isPlaying
            self.rate = rate
            self.volume = volume
            self.canNext = canNext
            self.canPrevious = canPrevious
        }
    }

    public enum Command: Equatable {
        case play, pause, playPause, stop, next, previous, raise
        /// Seconds from the start.
        case seek(Double)
        case rate(Double), volume(Double)
    }

    public static let name = "org.mpris.MediaPlayer2.alkugram"
    static let path = "/org/mpris/MediaPlayer2", root = "org.mpris.MediaPlayer2", player = "org.mpris.MediaPlayer2.Player"
    static let rates = (0.2, 2.5)
    static let xml = """
    <node>
      <interface name="org.mpris.MediaPlayer2">
        <method name="Raise"/><method name="Quit"/>
        <property name="CanQuit" type="b" access="read"/><property name="CanRaise" type="b" access="read"/><property name="HasTrackList" type="b" access="read"/>
        <property name="Identity" type="s" access="read"/><property name="DesktopEntry" type="s" access="read"/>
        <property name="SupportedUriSchemes" type="as" access="read"/><property name="SupportedMimeTypes" type="as" access="read"/>
      </interface>
      <interface name="org.mpris.MediaPlayer2.Player">
        <method name="Next"/><method name="Previous"/><method name="Pause"/><method name="PlayPause"/><method name="Stop"/><method name="Play"/>
        <method name="Seek"><arg name="Offset" type="x" direction="in"/></method>
        <method name="SetPosition"><arg name="TrackId" type="o" direction="in"/><arg name="Position" type="x" direction="in"/></method>
        <method name="OpenUri"><arg name="Uri" type="s" direction="in"/></method>
        <signal name="Seeked"><arg name="Position" type="x"/></signal>
        <property name="PlaybackStatus" type="s" access="read"/><property name="Rate" type="d" access="readwrite"/>
        <property name="Metadata" type="a{sv}" access="read"/><property name="Volume" type="d" access="readwrite"/>
        <property name="Position" type="x" access="read"><annotation name="org.freedesktop.DBus.Property.EmitsChangedSignal" value="false"/></property>
        <property name="MinimumRate" type="d" access="read"/><property name="MaximumRate" type="d" access="read"/>
        <property name="CanGoNext" type="b" access="read"/><property name="CanGoPrevious" type="b" access="read"/><property name="CanPlay" type="b" access="read"/>
        <property name="CanPause" type="b" access="read"/><property name="CanSeek" type="b" access="read"/>
        <property name="CanControl" type="b" access="read"><annotation name="org.freedesktop.DBus.Property.EmitsChangedSignal" value="false"/></property>
      </interface>
    </node>
    """

    /// A media key or a control of the desktop, on the main thread.
    public var onCommand: ((Command) -> Void)?
    /// Seconds from the start.
    public var position: () -> Double = { 0 }
    public private(set) var state = State()
    /// The name on the bus while there is a track.
    public private(set) var busName: String?
    private let bus: DBusConnection
    private let identity: String, desktopEntry: String
    private var registrations: [guint] = []
    private var node: UnsafeMutablePointer<GDBusNodeInfo>?
    /// Where the track was at some moment, to notice a jump.
    private var mark: (position: Double, at: Date)?

    private static var vtable = GDBusInterfaceVTable(method_call: { _, _, _, _, method, parameters, invocation, data in
        guard let data, let method, let parameters else { return }
        Unmanaged<MediaControls>.fromOpaque(data).takeUnretainedValue().call(String(cString: method), DBusValue(parameters))
        g_dbus_method_invocation_return_value(invocation, DBusValue.tuple([]).makeVariant())
    }, get_property: { _, _, _, _, name, _, data in
        guard let data, let name else { return nil }
        return Unmanaged<MediaControls>.fromOpaque(data).takeUnretainedValue().property(String(cString: name))?.makeVariant()
    }, set_property: { _, _, _, _, name, value, _, data in
        guard let data, let name, let value else { return 0 }
        Unmanaged<MediaControls>.fromOpaque(data).takeUnretainedValue().set(String(cString: name), DBusValue(value))
        return 1
    }, padding: (nil, nil, nil, nil, nil, nil, nil, nil))

    public init(bus: DBusConnection, identity: String = AppIdentity.name, desktopEntry: String = AppIdentity.id) {
        self.bus = bus
        self.identity = identity
        self.desktopEntry = desktopEntry
    }

    deinit { leave(); if let node { g_dbus_node_info_unref(node) } }

    // MARK: - What plays

    public func update(_ new: State) {
        let old = state, now = position()
        state = new
        guard let track = new.track else {
            if busName != nil { leave() }
            mark = nil
            return
        }
        if busName == nil { appear() }
        guard busName != nil else { return }
        let changed = changes(from: old, to: new)
        if !changed.isEmpty {
            bus.emit(path: Self.path, interface: "org.freedesktop.DBus.Properties", signal: "PropertiesChanged",
                     arguments: .tuple([.string(Self.player), .dict(changed.map { ($0, property($0)!) }), .strings([])]))
        }
        if let mark, old.track?.id == track.id {
            let expected = mark.position + (old.isPlaying ? Date().timeIntervalSince(mark.at) * old.rate : 0)
            if abs(expected - now) > 1 { bus.emit(path: Self.path, interface: Self.player, signal: "Seeked", arguments: .tuple([.int64(Self.micro(now))])) }
        }
        mark = (now, Date())
    }

    func changes(from old: State, to new: State) -> [String] {
        var names: [String] = []
        if old.track != new.track { names += ["Metadata"] }
        if (old.track != nil, old.isPlaying) != (new.track != nil, new.isPlaying) { names += ["PlaybackStatus"] }
        if old.rate != new.rate { names += ["Rate"] }
        if old.volume != new.volume { names += ["Volume"] }
        if old.canNext != new.canNext { names += ["CanGoNext"] }
        if old.canPrevious != new.canPrevious { names += ["CanGoPrevious"] }
        if (old.track == nil) != (new.track == nil) { names += ["CanPlay", "CanPause", "CanSeek"] }
        return names
    }

    private func appear() {
        var error: UnsafeMutablePointer<GError>?
        if node == nil { node = g_dbus_node_info_new_for_xml(Self.xml, &error) }
        guard let interfaces = node?.pointee.interfaces else { report(DBusError(error)); return }
        for index in 0 ..< 2 {
            let id = g_dbus_connection_register_object(bus.connection, Self.path, interfaces[index], &Self.vtable, Unmanaged.passUnretained(self).toOpaque(), nil, &error)
            guard id != 0 else { report(DBusError(error)); leave(); return }
            registrations.append(id)
        }
        // A second copy of the app takes a name of its own, as the specification asks.
        for name in [Self.name, Self.name + ".instance\(ProcessInfo.processInfo.processIdentifier)"] where bus.requestName(name) {
            busName = name
            return
        }
        leave()
    }

    private func report(_ error: DBusError) { FileHandle.standardError.write(Data("alkugram: media controls: \(error)\n".utf8)) }

    private func leave() {
        for id in registrations { g_dbus_connection_unregister_object(bus.connection, id) }
        registrations = []
        if let busName { bus.releaseName(busName) }
        busName = nil
    }

    // MARK: - The interfaces

    static func micro(_ seconds: Double) -> Int64 { Int64((max(0, seconds) * 1_000_000).rounded()) }

    /// An object path for a track's id ("-100123:45").
    static func trackPath(_ id: String) -> String {
        "/org/alkugram/track/" + id.map { $0 == "-" ? "m" : $0.isASCII && ($0.isLetter || $0.isNumber) ? String($0) : "_" }.joined()
    }

    func property(_ name: String) -> DBusValue? {
        switch name {
        case "CanQuit", "HasTrackList": return .bool(false)
        case "CanRaise", "CanControl": return .bool(true)
        case "Identity": return .string(identity)
        case "DesktopEntry": return .string(desktopEntry)
        case "SupportedUriSchemes", "SupportedMimeTypes": return .strings([])
        case "PlaybackStatus": return .string(state.track == nil ? "Stopped" : state.isPlaying ? "Playing" : "Paused")
        case "Rate": return .double(state.rate)
        case "MinimumRate": return .double(Self.rates.0)
        case "MaximumRate": return .double(Self.rates.1)
        case "Volume": return .double(state.volume)
        case "Position": return .int64(Self.micro(state.track == nil ? 0 : position()))
        case "CanGoNext": return .bool(state.canNext)
        case "CanGoPrevious": return .bool(state.canPrevious)
        case "CanPlay", "CanPause": return .bool(state.track != nil)
        case "CanSeek": return .bool((state.track?.duration ?? 0) > 0)
        case "Metadata":
            guard let track = state.track else { return .dict([("mpris:trackid", .objectPath("/org/mpris/MediaPlayer2/TrackList/NoTrack"))]) }
            var fields: [(String, DBusValue)] = [("mpris:trackid", .objectPath(Self.trackPath(track.id))), ("xesam:title", .string(track.title)), ("xesam:artist", .strings([track.artist]))]
            if track.duration > 0 { fields.append(("mpris:length", .int64(Self.micro(track.duration)))) }
            if let art = track.art { fields.append(("mpris:artUrl", .string(URL(fileURLWithPath: art).absoluteString))) }
            return .dict(fields)
        default: return nil
        }
    }

    func call(_ method: String, _ arguments: DBusValue) {
        switch method {
        case "Raise": onCommand?(.raise)
        case "Next": if state.canNext { onCommand?(.next) }
        case "Previous": if state.canPrevious { onCommand?(.previous) }
        case "Pause": if state.isPlaying { onCommand?(.pause) }
        case "Play": if state.track != nil, !state.isPlaying { onCommand?(.play) }
        case "PlayPause": if state.track != nil { onCommand?(.playPause) }
        case "Stop": onCommand?(.stop)
        case "Seek":
            guard let track = state.track, track.duration > 0, let offset = arguments[0]?.asDouble else { return }
            let target = position() + offset / 1_000_000
            // Past the end it is the next track, as the specification says.
            if target > track.duration { if state.canNext { onCommand?(.next) } } else { onCommand?(.seek(max(0, target))) }
        case "SetPosition":
            guard let track = state.track, arguments[0]?.asString == Self.trackPath(track.id), let target = arguments[1]?.asDouble.map({ $0 / 1_000_000 }),
                  target >= 0, target <= track.duration else { return }
            onCommand?(.seek(target))
        default: break
        }
    }

    func set(_ name: String, _ value: DBusValue) {
        guard let number = value.asDouble else { return }
        switch name {
        // A rate of 0 is a pause.
        case "Rate": onCommand?(number == 0 ? .pause : .rate(min(Self.rates.1, max(Self.rates.0, number))))
        case "Volume": onCommand?(.volume(min(1, max(0, number))))
        default: break
        }
    }
}
