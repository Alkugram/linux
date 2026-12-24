import Foundation

/// Where the computer is.
public struct UserPosition: Equatable, Sendable {
    public var latitude: Double, longitude: Double
    /// Meters.
    public var accuracy: Double
    /// Degrees from the north, 1 to 360, when it moves.
    public var heading: Int?
    public init(latitude: Double, longitude: Double, accuracy: Double = 0, heading: Int? = nil) {
        self.latitude = latitude; self.longitude = longitude; self.accuracy = accuracy; self.heading = heading
    }

    public var td: [String: Any] { ["@type": "location", "latitude": latitude, "longitude": longitude, "horizontal_accuracy": min(1500, max(0, accuracy))] }

    /// Meters between two places.
    public func distance(to other: UserPosition) -> Double {
        let r = Double.pi / 180, a = latitude * r, b = other.latitude * r
        let h = pow(sin((b - a) / 2), 2) + cos(a) * cos(b) * pow(sin((other.longitude - longitude) * r / 2), 2)
        return 12_742_000 * asin(min(1, h.squareRoot()))
    }
}

public enum LocationProblem: Error, Equatable {
    /// The computer has no location service (GeoClue, or a system bus to reach it).
    case absent
    /// The desktop or the user does not let the app know.
    case denied
    /// The service runs and does not find the place.
    case unknown
    case failed(String)
}

/// Who knows where the computer is (GeoClue in AlkuDesktop). It asks the desktop when it is started, not before.
public protocol LocationSource: AnyObject {
    var onPosition: ((UserPosition) -> Void)? { get set }
    var onProblem: ((LocationProblem) -> Void)? { get set }
    func start()
    func stop()
}

/// A place that is given, for demo mode and tests.
public final class ScriptedLocation: LocationSource {
    public var onPosition: ((UserPosition) -> Void)?
    public var onProblem: ((LocationProblem) -> Void)?
    public var problem: LocationProblem?
    /// The places in turn, one at the start and one with each `step`.
    public var path: [UserPosition]
    /// Seconds between them; nil: only `step` moves.
    public var pace: Double?
    public private(set) var isRunning = false
    public private(set) var starts = 0
    private var at = 0

    public init(_ path: [UserPosition] = []) { self.path = path }

    public func start() {
        isRunning = true
        starts += 1
        at = 0
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isRunning else { return }
            if let problem = self.problem { self.onProblem?(problem) } else { self.tell() }
        }
    }

    public func stop() { isRunning = false }

    public func step() {
        guard isRunning, !path.isEmpty else { return }
        at = (at + 1) % path.count
        tell()
    }

    private func tell() {
        guard path.indices.contains(at) else { return }
        onPosition?(path[at])
        guard let pace else { return }
        let start = starts
        DispatchQueue.main.asyncAfter(deadline: .now() + pace) { [weak self] in if let self, self.starts == start { self.step() } }
    }
}

/// The location service shared by those who need it: it runs while somebody watches. Used on the main thread.
public final class UserLocation {
    public final class Watch {
        fileprivate let tell: (Result<UserPosition, LocationProblem>) -> Void
        fileprivate weak var owner: UserLocation?
        fileprivate init(_ owner: UserLocation, _ tell: @escaping (Result<UserPosition, LocationProblem>) -> Void) { self.owner = owner; self.tell = tell }
        public func cancel() { owner?.cancel(self) }
        deinit { let owner = owner; if let owner { DispatchQueue.main.async { owner.settle() } } }
    }

    private struct Box { weak var watch: Watch? }
    private var watches: [Box] = []
    private let source: LocationSource
    public private(set) var last: UserPosition?
    private var isRunning = false
    private var turn = 0
    /// How long the desktop's own question and the first position may take.
    public var patience = 60.0

    public init(_ source: LocationSource) {
        self.source = source
        source.onPosition = { [weak self] in self?.tell(.success($0)) }
        source.onProblem = { [weak self] problem in
            guard let self else { return }
            self.end()
            let watching = self.watches
            self.watches = []
            for box in watching { box.watch?.tell(.failure(problem)) }
        }
    }

    /// Starts the service for the first watcher. A problem ends the watch; keep the result, letting it go ends it too.
    public func watch(_ tell: @escaping (Result<UserPosition, LocationProblem>) -> Void) -> Watch {
        let watch = Watch(self, tell)
        watches.append(Box(watch: watch))
        if isRunning {
            if let last { DispatchQueue.main.async { [weak watch] in watch?.tell(.success(last)) } }
        } else {
            isRunning = true
            last = nil
            turn += 1
            let mine = turn
            source.start()
            DispatchQueue.main.asyncAfter(deadline: .now() + patience) { [weak self] in
                if let self, self.isRunning, self.turn == mine, self.last == nil { self.source.onProblem?(.unknown) }
            }
        }
        return watch
    }

    private func tell(_ result: Result<UserPosition, LocationProblem>) {
        guard isRunning else { return }
        if case let .success(position) = result { last = position }
        for box in watches { box.watch?.tell(result) }
    }

    private func cancel(_ watch: Watch) {
        watches.removeAll { $0.watch === watch }
        settle()
    }

    private func settle() {
        watches.removeAll { $0.watch == nil }
        if watches.isEmpty, isRunning { end() }
    }

    private func end() { isRunning = false; source.stop() }
}
