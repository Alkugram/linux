@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import Foundation
import LoomCompiler
import LoomCore
import LoomPlatform
import LoomUI
import TDClient
import XCTest

/// What moves outside gifts and the profile's header: the chat's rows, the column, the pages, the dust (docs/motion.md).
@MainActor
final class MotionTests: XCTestCase {
    private func row(_ key: Int, _ kind: HistoryRowKind.Kind = .message, out: Bool = false, _ height: CGFloat = 40) -> HistoryPlan.Row {
        .init(key: key, height: height, kind: .init(kind: kind, outgoing: out))
    }
    private func plan(_ old: [HistoryPlan.Row], _ new: [HistoryPlan.Row], follows: Bool = true, visible: Set<Int>? = nil) -> HistoryPlan {
        .make(from: old, to: new, visible: visible ?? Set(old.map(\.key)), follows: follows, composer: 64, room: 600)
    }

    func testAMessageComesFromBelowByItsHeight() {
        let old = [row(1), row(2)]
        XCTAssertEqual(plan(old, old + [row(3, .message, 52)]).enter, [3: 52])
        // One's own comes from the composer: 48 points more at most.
        XCTAssertEqual(plan(old, old + [row(3, out: true, 52)]).enter, [3: 100])
        XCTAssertTrue(plan(old, old + [row(3)]).slides)
        // Never from further than the window is high.
        XCTAssertEqual(plan(old, old + [row(3, .message, 2000)]).enter, [3: 600])
    }

    func testAMessageFarBelowOnlyFadesIn() {
        let made = plan([row(1), row(2)], [row(1), row(2), row(3)], follows: false)
        XCTAssertEqual(made.enter, [:])
        XCTAssertEqual(made.fadeIn, [3])
    }

    func testOlderMessagesAndOtherChatsStandAtOnce() {
        XCTAssertTrue(plan([row(5), row(6)], [row(3), row(4), row(5), row(6)]).isEmpty)
        XCTAssertTrue(plan([row(5), row(6)], [row(7), row(8)]).isEmpty)
        XCTAssertTrue(plan([row(5), row(6)], [row(5), row(6)]).isEmpty)
    }

    func testAnotherChatsTextsDoNotFadeIn() {
        func row(_ key: Int) -> Value { .record(["k": .num(Double(key)), "h": .num(40), "ins": .num(0)]) }
        let rows = HistoryMotion.standing(.list([row(1), row(2), .record(["k": .num(3), "h": .num(8), "spacer": .bool(true)])]), known: [1], revision: 0).asList ?? []
        func mark(_ index: Int) -> Double? { if case let .record(row) = rows[index] { return row["ins"]?.asDouble }; return nil }
        XCTAssertEqual(rows.count, 3)
        XCTAssertEqual(mark(0), 0) // was shown before
        XCTAssertEqual(mark(1), 1)
        XCTAssertNil(mark(2))
    }

    func testDeletedRowsFadeAndTheOthersCloseUp() {
        let made = plan([row(1), row(2), row(3)], [row(1), row(3)])
        XCTAssertEqual(made.fadeOut, [2])
        XCTAssertTrue(made.slides)
        XCTAssertEqual(plan([row(1), row(2), row(3)], [row(1), row(3)], visible: [1, 3]).fadeOut, [])
    }

    func testAnotherHeightMovesWhatIsAround() {
        let made = plan([row(1), row(2)], [row(1), row(2, .message, 80)])
        XCTAssertEqual(made.reshaped, [2])
        XCTAssertTrue(made.slides)
        // The composer grows: a spacer's height.
        XCTAssertTrue(plan([row(1), row(9, .spacer, 64)], [row(1), row(9, .spacer, 112)]).slides)
    }

    func testTheCurveIsCoreAnimationsEaseOut() {
        XCTAssertEqual(Tween.easeOut(0), 0, accuracy: 0.001)
        XCTAssertEqual(Tween.easeOut(1), 1, accuracy: 0.001)
        XCTAssertEqual(Tween.easeOut(0.5), 0.6846, accuracy: 0.002)
    }

    // MARK: - Sent messages keep their row

    func testAMessageTheServerTakesStaysTheRowItWas() throws {
        let server = FakeTDServer(), folder = FileManager.default.temporaryDirectory.appendingPathComponent("sent-\(UUID().uuidString)")
        let account = Account(config: AccountConfig(directory: folder, testDC: true, credentials: .tdlibSampleForTestDC), client: TDClient(fake: server))
        for update in Demo.updates() { account.store.apply(update) }
        let palette = try XCTUnwrap(Palette.builtIn("day"))
        let history = ChatHistoryLibrary(account: account, palette: palette, avatars: Avatars(account: account, palette: palette, scale: 1), strings: Strings(language: "en"))
        func message(_ id: Int64, pending: Bool) -> TDObject {
            var fields: [String: Any] = ["id": id, "chat_id": 3002, "date": Int(Date().timeIntervalSince1970), "is_outgoing": true,
                                         "sender_id": ["@type": "messageSenderUser", "user_id": 1000] as [String: Any],
                                         "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": "On its way"] as [String: Any]] as [String: Any]]
            if pending { fields["sending_state"] = ["@type": "messageSendingStatePending"] as [String: Any] }
            return TDObject("message", fields)
        }
        history.loadsFromServer = false
        account.history.insert([message(7001, pending: true)])
        history.show(3002)
        let before = history.rows(forMessage: 7001)
        XCTAssertFalse(before.isEmpty)
        account.history.apply(TDObject("updateMessageSendSucceeded", ["message": message(9001, pending: false).fields.merging(["@type": "message"]) { $1 }, "old_message_id": 7001]))
        history.show(3002)
        XCTAssertEqual(history.rows(forMessage: 9001), before)
        XCTAssertEqual(before.last.flatMap { history.rowKinds[$0] }, HistoryRowKind(kind: .message, outgoing: true))
    }

    // MARK: - Dust

    func testTheDustIsLetGoFromTheLeft() {
        XCTAssertEqual(DustCloud.freedom(0, phase: 0), 0.0, accuracy: 0.001)
        XCTAssertGreaterThan(DustCloud.freedom(0, phase: 0.35), DustCloud.freedom(1, phase: 0.35))
        for x: Float in [0, 0.5, 1] { XCTAssertEqual(DustCloud.freedom(x, phase: 0.8), x >= 1 ? 1 : 1, accuracy: 0.001) }
    }

    func testThePictureFallsApartAndIsGone() throws {
        let side = 20
        let cloud = try XCTUnwrap(DustCloud(pixels: [UInt8](repeating: 255, count: side * side * 4), width: side, height: side, scale: 1))
        XCTAssertEqual(cloud.count, 400)
        let first = cloud.draw()
        XCTAssertEqual(first.pixels.filter { $0 == 255 }.count, 1600) // whole, in its place
        for _ in 0..<10 { cloud.step(1 / 60) }
        XCTAssertGreaterThan(cloud.draw().pixels.enumerated().filter { $0.offset % 4 == 3 && $0.element > 0 }.count, 0)
        for _ in 0..<120 { cloud.step(1 / 60) }
        XCTAssertTrue(cloud.isOver)
    }

    func testNothingFallsFromAnEmptyPicture() {
        XCTAssertNil(DustCloud(pixels: [UInt8](repeating: 0, count: 400), width: 10, height: 10, scale: 1))
    }

    // MARK: - When things may move

    func testAScreenMovesOnlyOnceItStands() async throws {
        let view = LoomView(document: try LoomCompiler.compile("Text(\"a\")"), frame: .zero)
        Motion.adopt(view, duration: 0.2)
        XCTAssertEqual(view.structuralAnimation, 0)
        try await Task.sleep(nanoseconds: 700_000_000)
        XCTAssertEqual(view.structuralAnimation, Motion.allowed ? 0.2 : 0)
        // While the window changes its size nothing follows late.
        Motion.hold()
        XCTAssertEqual(view.structuralAnimation, 0)
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(view.structuralAnimation, Motion.allowed ? 0.2 : 0)
    }

    // A sweep follows the fingers up to about 190 points, then slower; 100 answer the message.
    func testSweepIsDamped() {
        XCTAssertEqual(SwipeReply.damped(-60, width: 800), 60)
        XCTAssertEqual(SwipeReply.damped(-150, width: 800), 150)
        let far = SwipeReply.damped(-600, width: 800)
        XCTAssertEqual(far, 300 * log2(601) * log2(300) / 100, accuracy: 0.01)
        XCTAssertLessThan(far, 240)
    }

    func testSweepsArrowSpreadsAndRests() {
        let start = SwipeReply.spread(at: 0), rest = SwipeReply.spread(at: SwipeReply.success)
        XCTAssertEqual(start.ring?.outer ?? 0, 17.5, accuracy: 0.01)
        XCTAssertEqual(start.scale ?? 0, 1, accuracy: 0.001)
        XCTAssertEqual(SwipeReply.spread(at: 0.2).scale ?? 0, 1.1, accuracy: 0.001)
        XCTAssertNil(rest.ring)
        XCTAssertNil(rest.scale)
        XCTAssertEqual(rest.fill.outer, 16.5, accuracy: 0.001)
        XCTAssertEqual(rest.fill.inner, 0, accuracy: 0.001)
    }

    // The reaction starts where it was picked, dips away from its chip and ends in it.
    func testReactionsWayIsAParabola() {
        let from = CGPoint(x: 100, y: 300), up = CGPoint(x: 300, y: 100)
        let path = ReactionLanding.path(from: from, to: up)
        XCTAssertEqual(path.first, from)
        XCTAssertEqual(path.last, up)
        XCTAssertEqual(path[5].x, 200, accuracy: 0.001)
        XCTAssertEqual(path[5].y, 350, accuracy: 0.001)
        XCTAssertEqual(ReactionLanding.path(from: from, to: CGPoint(x: 300, y: 500))[5].y, 250, accuracy: 0.001)
        XCTAssertEqual(ReactionLanding.path(from: from, to: CGPoint(x: 102, y: 302))[5], CGPoint(x: 101, y: 301))
    }

    func testReactionsEffectStandsRoundItsIcon() {
        let icon = CGRect(x: 100, y: 200, width: 20, height: 20)
        XCTAssertEqual(MessageEffects.reactionFrame(icon, big: false, center: false, room: 800), CGRect(x: 70, y: 170, width: 80, height: 80))
        XCTAssertEqual(MessageEffects.reactionFrame(icon, big: false, center: true, room: 800), CGRect(x: 90, y: 190, width: 40, height: 40))
        XCTAssertEqual(MessageEffects.reactionFrame(icon, big: true, center: false, room: 800).midX, 110 + 96, accuracy: 0.001)
        XCTAssertEqual(MessageEffects.reactionFrame(icon, big: true, center: false, room: 200).midX, 110 - 96, accuracy: 0.001)
    }

    // The strip starts as a drop at the pointer, its cells come from there outwards, and it ends as the bar.
    func testTheReactionStripGrowsFromThePointer() {
        let bar = CGRect(x: 10, y: 5, width: 300, height: 40)
        var strip = StripAppearance(from: CGPoint(x: 100, y: 80), bar: bar, height: 60, cells: [30, 110, 250])
        let first = strip.frame(at: 0)
        XCTAssertEqual(first.capsule, CGRect(x: 95, y: 71, width: 10, height: 10))
        XCTAssertEqual(first.cells.map(\.opacity), [0, 0, 0])
        for step in 1...12 { _ = strip.frame(at: Double(step) / 60) }
        let middle = strip.frame(at: 0.2)
        XCTAssertGreaterThan(middle.cells[1].opacity, middle.cells[2].opacity)
        for step in 13...66 { _ = strip.frame(at: Double(step) / 60) }
        let last = strip.frame(at: 1.1)
        XCTAssertEqual(last.capsule.minX, bar.minX, accuracy: 0.1)
        XCTAssertEqual(last.capsule.width, bar.width, accuracy: 0.2)
        XCTAssertEqual(last.cells.map(\.scale), [1, 1, 1])
    }

    // MARK: - A theme's change

    func testTheOldLookIsBlownAwayFromOneSide() throws {
        let (w, h) = (120, 80)
        let look = try XCTUnwrap(ThemeDissolve(pixels: [UInt8](repeating: 255, count: w * h * 4), width: w, height: h, scale: 1, mirrored: true, seed: 7))
        XCTAssertEqual(look.draw(at: 0).filter { $0 == 255 }.count, w * h * 4)
        let half = look.draw(at: 0.25)
        func sight(_ columns: Range<Int>) -> Int { (0..<h).reduce(0) { sum, y in sum + columns.reduce(0) { $0 + Int(half[(y * w + $1) * 4 + 3]) } } }
        XCTAssertLessThan(sight(0..<40) * 2, sight(80..<120)) // the left went first
        XCTAssertEqual(look.draw(at: ThemeDissolve.duration).filter { $0 != 0 }.count, 0)
    }

    // MARK: - Spoilers

    // A speck stays near its place from picture to picture, comes and goes, and stays inside the words.
    func testSpoilerDustMoves() {
        let words = SpoilerSpecks(isText: true, size: CGSize(width: 104, height: 20))
        XCTAssertEqual(words.count, 560)
        let (a, b) = (words.speck(5, at: 100.2), words.speck(5, at: 100.21))
        if a.alpha > 0, b.alpha > 0 { XCTAssertLessThan(hypot(a.x - b.x, a.y - b.y), 120) }
        XCTAssertNotEqual(words.draw(at: 1, color: (1, 1, 1, 1), scale: 1).pixels, words.draw(at: 1.1, color: (1, 1, 1, 1), scale: 1).pixels)
        XCTAssertEqual(SpoilerSpecks.glow(0.5), 1)
        XCTAssertEqual(SpoilerSpecks.glow(1), -1)
        // About a sixth of a picture's place at most is dust: what is under it stays seen.
        let picture = SpoilerSpecks(isText: false, size: CGSize(width: 200, height: 100)).draw(at: 3, color: (1, 1, 1, 1), scale: 1).pixels
        let lit = stride(from: 3, to: picture.count, by: 4).filter { picture[$0] > 30 }.count
        XCTAssertTrue((400..<6000).contains(lit), "\(lit)")
    }

    /// While a timer is due at every turn of the loop (an animation whose frames take longer than its interval), what is
    /// sent to the main queue still gets its turn.
    func testTheMainQueueHasItsTurnWhileFramesAreDrawn() {
        var ticks = 0, answered = 0
        let timers = (0..<2).map { _ in Timer(timeInterval: 0.005, repeats: true) { _ in ticks += 1; Thread.sleep(forTimeInterval: 0.001) } }
        timers.forEach { RunLoop.main.add($0, forMode: .common) }
        defer { timers.forEach { $0.invalidate() } }
        for turn in 1...10 {
            DispatchQueue.main.async { answered += 1 }
            Thread.sleep(forTimeInterval: 0.02) // the frame
            MainTurns.look()
            XCTAssertEqual(answered, turn)
        }
        XCTAssertGreaterThan(ticks, 0)
    }

    // A row of the history is a choice of documents: it has no place of its own, what is drawn in it has. With an empty
    // rectangle no row was found to move, to swipe or to fly to.
    func testARowStandsWhereWhatIsDrawnInItStands() throws {
        let view = LoomView(document: try LoomCompiler.compile("""
        state rows = [1, 2]
        ScrollView {
            List(spacing: 0) {
                for row in rows key (row) {
                    let odd = row == 1
                    if odd { Rectangle().frame(height: 30).fillWidth() } else { ZStack { Rectangle().frame(width: 20, height: 10) }.frame(height: 50).fillWidth() }
                }
            }
        }.fillWidth().fillHeight()
        """), frame: CGRect(x: 0, y: 0, width: 200, height: 300), trust: .app)
        view.updateNow()
        let rows = try XCTUnwrap(view.runtime.lazyForEaches.first).children
        // A row's parts do not fade in one by one while they are pictured.
        let layer = LoomCALayer(), part = LoomCALayer()
        layer.addSublayer(part)
        for one in [layer, part] { one.add(LoomCABasicAnimation(keyPath: "opacity"), forKey: "appear") }
        part.add(LoomCABasicAnimation(keyPath: "position"), forKey: "position")
        HistoryMotion.settle(layer)
        XCTAssertEqual([layer.animationKeys() ?? [], part.animationKeys() ?? []], [[], ["position"]])
        XCTAssertEqual(rows.map { HistoryMotion.place(of: $0, view) }, [CGRect(x: 0, y: 0, width: 200, height: 30), CGRect(x: 0, y: 30, width: 200, height: 50)])
    }

    // MARK: - A window nobody sees

    func testPicturesWaitWhileNoWindowIsSeen() {
        let clock = MediaClock(), picture = NSObject(), sound = NSObject()
        var seen = 0, heard = 0, hidden = true
        clock.isUnseen = { hidden }
        clock.add(picture, quiet: true) { _ in seen += 1 }
        clock.add(sound) { _ in heard += 1 }
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.2))
        XCTAssertEqual(seen, 0)
        XCTAssertGreaterThan(heard, 2)
        hidden = false
        RunLoop.main.run(until: Date(timeIntervalSinceNow: 0.7))
        XCTAssertGreaterThan(seen, 2)
        clock.remove(picture); clock.remove(sound)
        XCTAssertFalse(clock.isRunning)
    }

    // The desktop's "reduce animation" stops what the user's own switch would let move.
    func testTheDesktopsReducedAnimationsCount() {
        let settings = LocalSettings(url: FileManager.default.temporaryDirectory.appendingPathComponent("motion-\(UUID().uuidString).json")), before = (PowerSaving.desktopReducesMotion, PlatformAccessibilitySettings.reduceMotion)
        defer { (PowerSaving.desktopReducesMotion, PlatformAccessibilitySettings.reduceMotion) = before }
        PowerSaving.desktopReducesMotion = false
        PowerSaving.apply(settings)
        XCTAssertTrue(Motion.allowed)
        PowerSaving.desktopReducesMotion = true
        PowerSaving.apply(settings)
        XCTAssertFalse(Motion.allowed)
    }
}
