@testable import AlkuLoom
import AlkuTheme
import CAlkuOrbit
import Foundation
import LoomUICore
import TDClient
import XCTest

/// The gifts round a profile's photo. The first three are the Mac's own (TextAndLabelRowTests).
final class GiftOrbitTests: XCTestCase {
    func testMouseHeldGiftGrowsInPlaceAndFollowsThePointer() throws {
        let orbit = ProfileOrbit(ids: ["gift"], keepsHeldGiftCentered: true)
        orbit.bounds = CGRect(x: 0, y: 0, width: 1000, height: 800)
        orbit.center = CGPoint(x: 500, y: 400)
        orbit.cruise = 0
        let interval = 1.0 / 60.0
        var time = 0.0
        func tick(_ count: Int) throws -> ProfileOrbitMoment {
            var moments: [ProfileOrbitMoment] = []
            for _ in 0 ..< count {
                time += interval
                moments = orbit.step(dt: interval, now: time, pulse: .silence)
            }
            return try XCTUnwrap(moments.first)
        }
        let initial = try tick(1)
        orbit.bounds.origin.x = initial.position.x - 5
        XCTAssertEqual(orbit.drag(translation: .zero, from: initial.position, now: time), .grabbed("gift"))
        let held = try tick(38)
        XCTAssertTrue(held.held)
        XCTAssertGreaterThan(held.radius, initial.radius * 2)
        XCTAssertEqual(held.position.x, initial.position.x, accuracy: 0.01)
        XCTAssertEqual(held.position.y, initial.position.y, accuracy: 0.01)

        let offset = CGSize(width: 72, height: -30)
        _ = orbit.drag(translation: offset, from: initial.position, now: time)
        let dragged = try tick(50)
        XCTAssertEqual(dragged.position.x, initial.position.x + offset.width, accuracy: 0.2)
        XCTAssertEqual(dragged.position.y, initial.position.y + offset.height, accuracy: 0.2)
        XCTAssertEqual(orbit.release(translation: offset, velocity: CGSize(width: 450, height: -160), now: time), .released("gift"))
        let flying = try tick(2)
        XCTAssertFalse(flying.held)
        XCTAssertGreaterThan(hypot(flying.position.x - dragged.position.x, flying.position.y - dragged.position.y), 1)

        XCTAssertEqual(orbit.drag(translation: .zero, from: flying.position, now: time), .grabbed("gift"))
        let grabbedAgain = try tick(2)
        XCTAssertEqual(grabbedAgain.position.x, flying.position.x, accuracy: 0.01)
        XCTAssertEqual(grabbedAgain.position.y, flying.position.y, accuracy: 0.01)
        XCTAssertEqual(orbit.release(translation: .zero, velocity: .zero, now: time), .tapped("gift"))
    }

    func testMouseHeldGiftLandsBeforeResumingItsOrbit() throws {
        for reduceMotion in [false, true] {
            let orbit = ProfileOrbit(ids: ["gift"], keepsHeldGiftCentered: true)
            orbit.center = CGPoint(x: 400, y: 300)
            orbit.bounds = CGRect(x: 0, y: 0, width: 800, height: 600)
            orbit.reduceMotion = reduceMotion
            orbit.setAngles(["gift": 3.7])
            let satellite = try XCTUnwrap(orbit.satellites.first)
            let frame = 1.0 / 60.0
            var time = 0.0
            let pulse = ProfileOrbitPulse(on: 1, energy: 1)
            func tick() throws -> ProfileOrbitMoment {
                time += frame
                return try XCTUnwrap(orbit.step(dt: frame, now: time, pulse: pulse).first)
            }

            let initial = try tick()
            XCTAssertLessThan(initial.z, 0)
            XCTAssertEqual(orbit.drag(translation: .zero, from: initial.position, now: time), .grabbed("gift"))
            var held = initial
            for _ in 0 ..< 42 {
                held = try tick()
            }
            let releaseAngle = satellite.angle
            XCTAssertGreaterThan(held.radius, initial.radius * 2)
            XCTAssertEqual(orbit.release(translation: .zero, velocity: CGSize(width: 25, height: 25), now: time), .released("gift"))
            XCTAssertTrue(satellite.landing)
            var landing = held
            var lowestY = held.position.y
            for _ in 0 ..< 75 {
                guard satellite.landing else { break }
                landing = try tick()
                lowestY = max(lowestY, landing.position.y)
                XCTAssertEqual(satellite.angle, releaseAngle, accuracy: 0.0001)
                XCTAssertEqual(landing.position.x, held.position.x, accuracy: 0.01)
            }
            XCTAssertFalse(satellite.landing)
            XCTAssertFalse(landing.held)
            XCTAssertLessThan(landing.radius, held.radius * 0.6)
            XCTAssertEqual(landing.position.y, held.position.y, accuracy: 3)
            if reduceMotion {
                XCTAssertEqual(lowestY, held.position.y, accuracy: 0.01)
            } else {
                XCTAssertGreaterThan(lowestY - held.position.y, 8)
                XCTAssertLessThan(lowestY - held.position.y, 18)
                XCTAssertGreaterThan(lowestY - landing.position.y, 5)
            }
            for _ in 0 ..< 60 {
                _ = try tick()
            }
            XCTAssertGreaterThan(satellite.angle - releaseAngle, 0.05)
        }
    }

    func testSharedGiftOrbitSpinsGrabsThrowsAndSeparatesTaps() throws {
        let orbit = ProfileOrbit(ids: ["gift"])
        orbit.center = CGPoint(x: 210, y: 140)
        orbit.bounds = CGRect(x: 0, y: 0, width: 420, height: 260)
        let pulse = ProfileOrbitPulse()
        var time = 0.0
        func tick(_ frames: Int) -> ProfileOrbitMoment? {
            var moment: ProfileOrbitMoment?
            for _ in 0 ..< frames {
                time += 1.0 / 60.0
                moment = orbit.step(dt: 1.0 / 60.0, now: time, pulse: pulse).first
            }
            return moment
        }
        let initial = try XCTUnwrap(tick(1))
        let spinning = try XCTUnwrap(tick(30))
        XCTAssertGreaterThan(hypot(spinning.position.x - initial.position.x, spinning.position.y - initial.position.y), 10)
        XCTAssertEqual(orbit.hitTest(spinning.position), "gift")
        XCTAssertEqual(orbit.drag(translation: .zero, from: spinning.position, now: time), .grabbed("gift"))
        XCTAssertEqual(orbit.release(translation: .zero, velocity: .zero, now: time), .tapped("gift"))

        let home = try XCTUnwrap(tick(30))
        XCTAssertEqual(orbit.drag(translation: .zero, from: home.position, now: time), .grabbed("gift"))
        let movement = CGSize(width: 135, height: 100)
        _ = orbit.drag(translation: movement, from: home.position, now: time)
        let held = try XCTUnwrap(tick(20))
        XCTAssertTrue(held.held)
        XCTAssertGreaterThan(held.radius, home.radius)
        XCTAssertGreaterThan(held.z, 0)
        XCTAssertGreaterThan(hypot(held.position.x - home.position.x, held.position.y - home.position.y), 20)
        XCTAssertEqual(orbit.release(translation: movement, velocity: CGSize(width: 440, height: 100), now: time), .released("gift"))
        let released = try XCTUnwrap(tick(16))
        XCTAssertFalse(released.held)
        XCTAssertGreaterThan(hypot(held.position.x - released.position.x, held.position.y - released.position.y), 10)

        let blank = CGPoint(x: 10, y: 12)
        XCTAssertEqual(orbit.drag(translation: .zero, from: blank, now: time), .spinStarted)
        let angle = try XCTUnwrap(orbit.satellites.first).angle
        _ = orbit.drag(translation: CGSize(width: 75, height: 0), from: blank, now: time)
        XCTAssertGreaterThan(abs(try XCTUnwrap(orbit.satellites.first).angle - angle), 0.4)
        orbit.cancelTouch()
        XCTAssertFalse(orbit.hasTouch)
    }

    /// ProfileGiftMusicTests.testThrowVelocityUsesReleasePointAndExpiresAfterHoldingStill
    func testThrowVelocity() {
        var drag = ProfileGiftDrag(at: .zero, time: 1)
        _ = drag.record(CGPoint(x: 10, y: 0), at: 1.02)
        let fast = drag.record(CGPoint(x: 40, y: 20), at: 1.05)
        XCTAssertEqual(fast.width, 800, accuracy: 0.1)
        XCTAssertEqual(fast.height, 400, accuracy: 0.1)
        _ = drag.record(CGPoint(x: 40, y: 20), at: 1.3)
        let still = drag.record(CGPoint(x: 40, y: 20), at: 1.35)
        XCTAssertEqual(still.width, 0, accuracy: 0.001)
    }

    /// Without a cruise (reduced motion) everything comes to rest, and then no frame is needed.
    func testComesToRest() {
        let orbit = ProfileOrbit(ids: [], keepsHeldGiftCentered: true)
        orbit.center = .zero
        orbit.reduceMotion = true
        orbit.cruise = 0
        XCTAssertFalse(orbit.isMoving)
        orbit.setIds(["a", "b", "c"])
        XCTAssertTrue(orbit.isMoving)
        for i in 0..<600 { _ = orbit.step(dt: 1.0 / 60, now: Double(i) / 60, pulse: .silence) }
        XCTAssertFalse(orbit.isMoving)
        orbit.cruise = 0.35
        XCTAssertTrue(orbit.isMoving)
        orbit.setIds([])
        for i in 0..<120 { _ = orbit.step(dt: 1.0 / 60, now: 10 + Double(i) / 60, pulse: .silence) }
        XCTAssertFalse(orbit.isMoving)
    }

    /// A drop's picture: clear in the middle, coloured at the rim, nothing outside; held, it is thicker.
    func testGlass() throws {
        let orbit = ProfileOrbit(ids: ["gift"])
        orbit.center = .zero
        var moment = try XCTUnwrap(orbit.step(dt: 1.0 / 60, now: 1, pulse: .silence).first)
        let half = GiftGlass.halfSide(radius: 30, pull: .zero), side = Int(half * 2)
        XCTAssertEqual(half, 64)
        func alphas(_ moment: ProfileOrbitMoment) -> (Int) -> (Int, [UInt8]) {
            var drop = GiftGlass.parameters(radius: 30, halfSide: half, scale: 1, time: 1, moment: moment, pull: .zero, tint: RGBA(0.52, 0.91, 0.66))
            var body = [UInt8](repeating: 0, count: side * side * 4), front = body
            ao_drop_render(&drop, [], 0, nil, Int32(side), Int32(side), &body, &front)
            for i in stride(from: 0, to: body.count, by: 4) {
                for c in 0..<3 { XCTAssertLessThanOrEqual(body[i + c], body[i + 3]); XCTAssertLessThanOrEqual(front[i + c], front[i + 3]) }
            }
            return { x in let at = (Int(half) * side + Int(half) + x) * 4; return (Int(body[at + 3]), Array(body[at..<at + 4])) }
        }
        let rest = alphas(moment)
        XCTAssertGreaterThan(rest(26).0, rest(0).0 + 40)
        XCTAssertGreaterThan(rest(26).1[1], rest(26).1[2])
        XCTAssertEqual(rest(62).0, 0)
        moment.grow = 1
        XCTAssertGreaterThan(alphas(moment)(20).0, rest(20).0)
    }

    /// The light falls on the photo's edge towards the drop, in its colour.
    func testRimLight() {
        let side = 134
        var out = [UInt8](repeating: 0, count: side * side * 4)
        ao_rim_render(60, 1, Int32(side), [67 + 85, 67, 25, 1, 0, 0, 1], 7, &out)
        func red(_ x: Int) -> UInt8 { out[(67 * side + x) * 4 + 2] }
        XCTAssertGreaterThan(red(67 + 59), 200)
        XCTAssertLessThan(red(67 - 60), 3)
        XCTAssertEqual(out[(67 * side + 67 + 59) * 4], 0)
    }

    /// A gift near the top stays under it.
    func testTopClearance() {
        XCTAssertEqual(GiftOrbit.displayed(CGPoint(x: 5, y: 100), top: 0, height: 600, clearance: 40).y, 100)
        XCTAssertEqual(GiftOrbit.displayed(CGPoint(x: 5, y: 10), top: 0, height: 600, clearance: 40).y, 40)
        XCTAssertEqual(GiftOrbit.displayed(CGPoint(x: 5, y: 40), top: 0, height: 600, clearance: 40).y, 42)
    }

    /// 120 clicks a minute are found from the samples as the player hands them over, and the gifts move to them.
    func testLiveBeat() throws {
        let rate = 48_000.0, extractor = try XCTUnwrap(AudioFeatureExtractor(sampleRate: rate)), live = ProfileMusicLiveAnalysis(framesPerSecond: rate / 512)
        XCTAssertNil(live.sample(at: 1))
        var samples = [Int16](repeating: 0, count: Int(rate) * 14)
        for beat in 0..<28 {
            for i in 0..<4_000 {
                let t = Double(i) / rate
                samples[Int(Double(beat) * 0.5 * rate) + i] = Int16(20_000 * exp(-t * 40) * sin(2 * .pi * 90 * t))
            }
        }
        for start in stride(from: 0, to: samples.count, by: 1_152) {
            samples[start..<min(start + 1_152, samples.count)].withUnsafeBufferPointer { live.append(extractor.append($0)) }
        }
        XCTAssertEqual(try XCTUnwrap(live.tempo), 120, accuracy: 1.5)
        let on = try XCTUnwrap(live.sample(at: 12.12)), off = try XCTUnwrap(live.sample(at: 12.45))
        XCTAssertGreaterThan(on.beat, off.beat)
        // A seek starts over.
        extractor.reset(at: 100)
        samples[0..<6_000].withUnsafeBufferPointer { live.append(extractor.append($0)) }
        XCTAssertNil(live.sample(at: 12))
    }

    /// The lights go up with the music and down after it.
    func testClub() {
        let music = ProfileGiftMusic()
        var pulse = ProfileMusicPulse(), now = 0.0
        pulse.beat = 1; pulse.bass = 1; pulse.energy = 1
        for _ in 0..<90 { now += 1.0 / 60; _ = music.step(playing: true, music: pulse, dt: 1.0 / 60, now: now) }
        XCTAssertGreaterThan(music.club, 0.95)
        XCTAssertGreaterThan(music.lightingPulse.beat, 0.8)
        for _ in 0..<120 { now += 1.0 / 60; _ = music.step(playing: false, music: nil, dt: 1.0 / 60, now: now) }
        XCTAssertEqual(music.club, 0)
        XCTAssertEqual(music.step(playing: false, music: nil, dt: 1.0 / 60, now: now), .silence)
    }
}

/// The photo opened to the page's width: PeerInfoProfileHeader's avatar gesture.
final class PhotoPullTests: XCTestCase {
    func testPullOpensOnceAndGrowsOnTheWay() {
        var pull = PhotoPull()
        XCTAssertEqual(pull.began(at: 0, down: false, expanded: false, toggling: false), .none)
        XCTAssertEqual(pull.changed(to: -6, at: 10, expanded: false, toggling: false, canExpand: true), .pull)
        XCTAssertEqual(pull.scale, 1.075, accuracy: 0.0001)
        XCTAssertEqual(pull.changed(to: -12, at: 10.1, expanded: false, toggling: false, canExpand: true), .expand)
        XCTAssertEqual(pull.scale, 1)
        // The same fingers close it only after 30 points.
        XCTAssertEqual(pull.changed(to: 0, at: 10.5, expanded: true, toggling: false, canExpand: true), .none)
        XCTAssertEqual(pull.changed(to: 29, at: 10.6, expanded: true, toggling: false, canExpand: true), .none)
        XCTAssertEqual(pull.changed(to: 31, at: 10.7, expanded: true, toggling: false, canExpand: true), .collapse)
        XCTAssertEqual(pull.changed(to: -12, at: 10.8, expanded: false, toggling: false, canExpand: true), .none)
    }
    func testShortPullSpringsBackAndNoPhotoGivesNoPull() {
        var pull = PhotoPull()
        _ = pull.began(at: 0, down: false, expanded: false, toggling: false)
        XCTAssertEqual(pull.changed(to: -11, at: 1, expanded: false, toggling: false, canExpand: false), .none)
        _ = pull.changed(to: -11, at: 1, expanded: false, toggling: false, canExpand: true)
        XCTAssertEqual(pull.ended(), .pull)
        XCTAssertEqual(pull.scale, 1)
        XCTAssertEqual(pull.ended(), .none)
    }
    func testFlingToTheTopDoesNotOpen() {
        var pull = PhotoPull()
        _ = pull.began(at: 300, down: false, expanded: false, toggling: false)
        XCTAssertEqual(pull.changed(to: 40, at: 1, expanded: false, toggling: false, canExpand: true), .none)
        XCTAssertEqual(pull.changed(to: -13, at: 1.1, expanded: false, toggling: false, canExpand: true), .none)
        XCTAssertEqual(pull.changed(to: -13, at: 1.3, expanded: false, toggling: false, canExpand: true), .none)
        _ = pull.ended()
        _ = pull.began(at: 0, down: false, expanded: false, toggling: false)
        XCTAssertEqual(pull.changed(to: 0, at: 2, expanded: false, toggling: false, canExpand: true), .none)
        XCTAssertEqual(pull.changed(to: -13, at: 2.1, expanded: false, toggling: false, canExpand: true), .expand)
    }
    func testClosing() {
        var pull = PhotoPull()
        XCTAssertEqual(pull.began(at: 0, down: true, expanded: true, toggling: false), .collapse)
        XCTAssertEqual(pull.began(at: 0, down: true, expanded: true, toggling: true), .none)
        XCTAssertEqual(pull.changed(to: 5, at: 1, expanded: true, toggling: false, canExpand: true), .collapse)
        XCTAssertEqual(PhotoPull.notch(down: true, offset: 0, expanded: true, canExpand: true), .collapse)
        XCTAssertEqual(PhotoPull.notch(down: false, offset: 0, expanded: false, canExpand: true), .expand)
        XCTAssertEqual(PhotoPull.notch(down: false, offset: 1, expanded: false, canExpand: true), .none)
        XCTAssertEqual(PhotoPull.notch(down: false, offset: 0, expanded: false, canExpand: false), .none)
    }
    func testPictureFadesAtTheBottom() {
        let w = 40, h = 40, photo = [UInt8](repeating: 200, count: w * h * 4).enumerated().map { $0.offset % 4 == 3 ? 255 : $0.element }
        let tall = Int(ao_photo_blur_height(Int32(h)))
        XCTAssertEqual(tall, 46)
        var blur = [UInt8](repeating: 0, count: w * 2 * tall * 4)
        ao_photo_blur(photo, Int32(w), Int32(h), &blur)
        XCTAssertEqual(blur[3], 255)
        XCTAssertEqual(Double(blur[0]), 200, accuracy: 1)
        XCTAssertLessThan(blur[(tall - 1) * w * 2 * 4 + 3], 40)
        var sharp = photo
        ao_photo_fade(&sharp, Int32(w), Int32(h))
        XCTAssertEqual(sharp[3], 255)
        XCTAssertEqual(sharp[(h - 1) * w * 4 + 3], 0)
    }
}

/// The tab's count that takes the status' place in the bar (the Mac's ProfileSubtitleTransition).
final class ProfileSubtitleTests: XCTestCase {
    func testChangesInTheMiddleAndHoldsForFourPoints() {
        var move = ProfileSubtitleTransition()
        move.update(distanceToPin: 100, at: 0, animated: true)
        XCTAssertEqual(move.frame(at: 0, sameText: false), .init(showsPane: false, opacity: 1, offsetY: 0))
        move.update(distanceToPin: 0, at: 1, animated: true)
        XCTAssertTrue(move.isAnimating(at: 1.1))
        XCTAssertFalse(move.frame(at: 1.06, sameText: false).showsPane)
        XCTAssertEqual(move.frame(at: 1.12, sameText: false).opacity, 0, accuracy: 0.01)
        XCTAssertTrue(move.frame(at: 1.2, sameText: false).showsPane)
        XCTAssertEqual(move.frame(at: 1.3, sameText: false), .init(showsPane: true, opacity: 1, offsetY: 0))
        move.update(distanceToPin: 3, at: 2, animated: true)
        XCTAssertTrue(move.frame(at: 3, sameText: false).showsPane)
        move.update(distanceToPin: 4, at: 4, animated: true)
        XCTAssertFalse(move.frame(at: 5, sameText: false).showsPane)
        // The same words neither fade nor move.
        move.update(distanceToPin: 0, at: 6, animated: true)
        XCTAssertEqual(move.frame(at: 6.05, sameText: true).opacity, 1)
        move.update(distanceToPin: nil, at: 6.1, animated: true)
        XCTAssertFalse(move.isAnimating(at: 6.1))
    }
}
