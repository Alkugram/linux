@testable import AlkuCore
@testable import AlkuLoom
import AlkuTheme
import CAlkuMedia
import Foundation
import TDClient
import XCTest

/// What is laid on a story's canvas: its areas for TDLib, the picture that is posted, drafts and the pickers' answers.
@MainActor
final class StoryElementTests: SecurityTestCase {
    private var editors: PhotoEditors!
    private var folder: URL!
    private var drafts: StoryDrafts!
    private var source: StoryElementSource!
    private var photo: String { folder.appendingPathComponent("photo.jpg").path }
    private var sticker: String { folder.appendingPathComponent("sticker.png").path }

    override func setUp() async throws {
        try await super.setUp()
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("elements-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        editors = PhotoEditors(modals: modals, strings: Strings.shared, scale: 1, settings: LocalSettings(url: folder.appendingPathComponent("settings.json")))
        drafts = StoryDrafts(directory: folder.appendingPathComponent("drafts"))
        for (path, side) in [(photo, (90, 160)), (sticker, (64, 64))] {
            let written = try XCTUnwrap(OutgoingFile.write(.init(pixels: .init(repeating: 90, count: side.0 * side.1 * 4), width: side.0, height: side.1, turned: false), quality: 90))
            try FileManager.default.moveItem(atPath: written, toPath: path)
        }
        source = StoryElementSource(account: account, customEmoji: CustomEmoji(account: account, palette: try XCTUnwrap(Palette.builtIn("day"))), strings: Strings.shared)
    }
    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
        try await super.tearDown()
    }

    private func until(_ line: UInt = #line, _ done: () -> Bool) async {
        for _ in 0..<400 where !done() { try? await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertTrue(done(), "never happened", line: line)
    }
    private func open(_ path: String, _ draft: StoryDrafts.Draft? = nil) async -> StoryComposer {
        let composer = StoryComposer(path: path, editors: editors, strings: Strings.shared, captionView: nil, drafts: drafts, draft: draft)
        composer.open()
        await until { composer.isReady }
        return composer
    }

    private static let every: [StoryElement.Content] = [
        .link(url: "https://telegram.org/", title: ""), .place(latitude: 59.9, longitude: 30.3, title: "Square"), .reaction(key: "🔥", nil), .reaction(key: "custom:77", nil),
        .weather(temperature: -3.4, emoji: "❄️"), .message(chat: -100, message: 1 << 20, title: "Channel", text: "One\ntwo"), .gift(name: "Loom-1", title: "Loom", detail: "#1", color: 0x336699, nil),
    ]

    func testAreasFollowTheSchemaAndComeBackAsTheyWere() throws {
        var story = StoryDraft(media: .init(photo: "/tmp/a.jpg"), caption: "", period: 24)
        for (at, content) in Self.every.enumerated() {
            var element = StoryElement(id: at, content)
            element.center = CGPoint(x: 0.25, y: 0.5)
            element.scale = 2
            element.rotation = .pi / 6
            element.look = .black
            element.mirrored = true
            story.areas.append(try XCTUnwrap(element.area))
        }
        story.stickers = [5]
        XCTAssertEqual(TDSchema.shared?.problems(story.request), [])
        let reaction = TDObject(story.areas[2]), place = try XCTUnwrap(reaction.object("position"))
        XCTAssertEqual(place.double("x_percentage") ?? 0, 25, accuracy: 0.001)
        XCTAssertEqual(place.double("width_percentage") ?? 0, 50, accuracy: 0.001)
        XCTAssertEqual(place.double("rotation_angle") ?? 0, 30, accuracy: 0.001)
        XCTAssertEqual(reaction.object("type")?.bool("is_dark"), true)
        XCTAssertEqual(reaction.object("type")?.bool("is_flipped"), true)
        XCTAssertEqual(TDObject(story.areas[4]).object("type")?.int("background_color"), Int64(Int32(bitPattern: 0xFF000000)))
        XCTAssertNil(StoryElement(id: 0, .emoji("🏔")).area)

        // As the viewer reads them.
        func read(_ at: Int) -> StoryArea.Kind? {
            var area = story.areas[at]
            area["type"] = TDObject(area["type"] as? [String: Any] ?? [:]).fields.merging(["@type": ((area["type"] as? [String: Any])?["@type"] as? String ?? "").replacingOccurrences(of: "inputStory", with: "story")]) { $1 }
            return StoryArea(TDObject(area))?.kind
        }
        XCTAssertEqual(read(3), .reaction(emoji: "custom:77", count: 0, dark: true, flipped: true))
        XCTAssertEqual(read(6), .gift("Loom-1"))
        XCTAssertEqual(read(0), .link("https://telegram.org/"))
    }

    func testTheViewersOwnAreNotInThePostedPicture() async {
        let composer = await open(photo)
        func same(_ posting: Bool) -> Bool {
            let with = composer.composed(270, 480, posting: posting)?()?.pixels
            composer.change { $0.story?.elements.removeAll() }
            return with == composer.composed(270, 480, posting: posting)?()?.pixels
        }
        composer.add(.reaction(key: "🔥", nil))
        composer.add(.weather(temperature: 4, emoji: "⛅"))
        XCTAssertTrue(same(true))
        composer.add(.reaction(key: "🔥", nil))
        XCTAssertFalse(same(false), "saved with them")
        composer.add(.link(url: "https://telegram.org/", title: ""))
        XCTAssertFalse(same(true))
        composer.modal?.finish(nil)
    }

    func testTheMenuChangesAndAPostedStoryCarriesThem() async throws {
        let composer = await open(photo)
        composer.add(.sticker(.init(path: sticker, file: 12)))
        composer.add(.reaction(key: "👍", nil))
        XCTAssertNotEqual(composer.elements[0].center, composer.elements[1].center)
        let id = try XCTUnwrap(composer.selected)
        composer.edit(id, "look")
        XCTAssertEqual(composer.elements.last?.look, .black)
        composer.edit(id, "look")
        XCTAssertEqual(composer.elements.last?.look, .white, "a reaction has two looks")
        composer.edit(composer.elements[0].id, "forward")
        XCTAssertEqual(composer.elements.map(\.kind), [.reaction, .picture])
        composer.edit(id, "copy")
        XCTAssertEqual(composer.elements.count, 3)
        composer.press("delete")
        XCTAssertEqual(composer.elements.count, 2)
        XCTAssertNil(composer.selected)
        composer.edit(id, "flip")
        var sent: StoryDraft?
        composer.onNext = { sent = $0 }
        composer.press("next")
        await until { sent != nil }
        let request = try XCTUnwrap(sent?.request)
        XCTAssertEqual(TDSchema.shared?.problems(request), [])
        XCTAssertEqual(request.object("content")?.ints("added_sticker_file_ids"), [12])
        XCTAssertEqual(request.object("areas")?.objects("areas").count, 1)
        composer.modal?.finish(nil)
    }

    func testADraftKeepsTheElementsAndTheirFiles() async throws {
        let composer = await open(photo)
        composer.add(.sticker(.init(path: sticker, file: 12)))
        composer.add(.place(latitude: 1, longitude: 2, title: "Here"))
        composer.onLeave = { $0(.save) }
        composer.press("close")
        await until { !self.drafts.list().isEmpty }
        try FileManager.default.removeItem(atPath: sticker)
        let saved = try XCTUnwrap(drafts.list().first), again = await open(drafts.path(saved), saved)
        XCTAssertEqual(again.elements.map(\.kind), [.picture, .place])
        let kept = try XCTUnwrap(again.elements.first?.sticker)
        XCTAssertTrue(FileManager.default.fileExists(atPath: kept.path))
        XCTAssertNil(kept.file, "TDLib's ids are of another run")
        again.modal?.finish(nil)
        drafts.remove(saved.id)
        XCTAssertFalse(FileManager.default.fileExists(atPath: kept.path))
    }

    func testAnOlderDraftHasNoElements() throws {
        var fields = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(StoryPlace(try XCTUnwrap(PhotoPicture(pixels: .init(repeating: 90, count: 9 * 16 * 4), width: 9, height: 16))))) as? [String: Any])
        fields["elements"] = nil
        XCTAssertEqual(try JSONDecoder().decode(StoryPlace.self, from: JSONSerialization.data(withJSONObject: fields)).elements, [])
    }

    func testLimits() {
        account.store.apply(TDObject("updateOption", ["name": "story_link_area_count_max", "value": ["@type": "optionValueInteger", "value": "2"]]))
        account.store.apply(TDObject("updateOption", ["name": "story_suggested_reaction_area_count_max", "value": ["@type": "optionValueInteger", "value": "1"]]))
        func full(_ content: StoryElement.Content, _ count: Int) -> Bool { source.refusal(content, among: (0..<count).map { StoryElement(id: $0, content) }) != nil }
        for (content, limit) in [(Self.every[0], 2), (Self.every[1], 10), (Self.every[2], 1), (Self.every[4], 1), (Self.every[5], 1), (Self.every[6], 1)] {
            XCTAssertFalse(full(content, limit - 1))
            XCTAssertTrue(full(content, limit))
        }
        XCTAssertFalse(full(.emoji("🏔"), 50))
    }

    func testAddresses() {
        XCTAssertEqual(StoryElement.url(" telegram.org "), "https://telegram.org")
        XCTAssertEqual(StoryElement.url("http://example.org/a?b=1"), "http://example.org/a?b=1")
        for bad in ["", "two words.org", "javascript://alert.x", "file:///etc/passwd", "https://user:pass@example.org", "nothing"] { XCTAssertEqual(StoryElement.url(bad), "", bad) }
    }

    func testLinksToPostsAndGifts() async {
        server.on("getMessageLinkInfo", TDObject("messageLinkInfo", ["message": ["@type": "message", "id": 9, "chat_id": 4001, "content": ["@type": "messageText", "text": ["@type": "formattedText", "text": "Hi"]]]]))
        server.on("getMessageProperties", TDObject("messageProperties", ["can_be_shared_in_story": true]))
        server.on("getUpgradedGift", TDObject("upgradedGift", ["name": "Loom-1", "title": "Loom", "number": 1]))
        guard case .message(4001, 9, _, "Hi") = await source.link("https://t.me/alkugram/42", title: "") else { return XCTFail("a post") }
        guard case .gift("Loom-1", "Loom", "#1", _, nil) = await source.link("https://t.me/nft/Loom-1", title: "") else { return XCTFail("a gift") }
        server.on("getMessageProperties", TDObject("messageProperties", ["can_be_shared_in_story": false]))
        guard case .link = await source.link("https://t.me/alkugram/42", title: "") else { return XCTFail("a post that may not be shown is a link") }
        let asked = server.requests.count
        guard case .link = await source.link("https://example.org/a/1", title: "") else { return XCTFail("a link") }
        XCTAssertEqual(server.requests.count, asked)
        for request in server.requests where ["getMessageLinkInfo", "getMessageProperties", "getUpgradedGift"].contains(request.type) { XCTAssertEqual(TDSchema.shared?.problems(request), []) }
    }

    func testACollageBecomesOnePicture() async throws {
        let page = StoryCollage(editors: editors, strings: Strings.shared)
        var made: String?
        page.open { made = $0 }
        page.choose(StoryCollageLayout(rows: [1, 2]))
        let red = folder.appendingPathComponent("red.jpg").path, blue = folder.appendingPathComponent("blue.jpg").path
        for (path, pixel) in [(red, [0, 0, 250, 255] as [UInt8]), (blue, [250, 0, 0, 255])] {
            let written = try XCTUnwrap(OutgoingFile.write(.init(pixels: Array((0..<(80 * 40)).map { _ in pixel }.joined()), width: 80, height: 40, turned: false), quality: 95))
            try FileManager.default.moveItem(atPath: written, toPath: path)
        }
        page.put([red, blue])
        await until { page.tiles[0] != nil && page.tiles[1] != nil }
        page.modal?.press()
        XCTAssertNil(made, "a tile is empty")
        page.put([red, blue], at: 2)
        await until { page.isFull }
        page.swap(0, 1)
        page.modal?.press()
        XCTAssertNotNil(made)
        let picture = try XCTUnwrap(made.flatMap { OutgoingFile.editable($0) })
        XCTAssertEqual([picture.width, picture.height], [1080, 1920])
        func isRed(_ x: Int, _ y: Int) -> Bool { let i = (y * picture.width + x) * 4; return picture.pixels[i + 2] > 180 && picture.pixels[i] < 70 }
        XCTAssertFalse(isRed(540, 300))
        XCTAssertTrue(isRed(200, 1500))
        XCTAssertTrue(isRed(900, 1500))
        try made.map { try FileManager.default.removeItem(atPath: $0) }
    }

    func testAPhotoStaysOverItsTile() throws {
        var tile = try XCTUnwrap(PhotoPicture(pixels: .init(repeating: 90, count: 200 * 100 * 4), width: 200, height: 100).flatMap(StoryCollageTile.init))
        let box = CGRect(x: 10, y: 20, width: 50, height: 50)
        XCTAssertEqual(tile.frame(in: box), CGRect(x: -15, y: 20, width: 100, height: 50))
        tile.move(500, 500, box.size)
        XCTAssertEqual(tile.frame(in: box), CGRect(x: 10, y: 20, width: 100, height: 50))
        tile.zoom(by: 10, box.size)
        tile.move(-900, -900, box.size)
        XCTAssertEqual(tile.frame(in: box).maxX, box.maxX, accuracy: 0.001)
        XCTAssertEqual(tile.frame(in: box).height, 200, accuracy: 0.001)
        for layout in StoryCollageLayout.all {
            let frames = layout.frames(in: StoryPlace.photo)
            XCTAssertEqual(frames.count, layout.count)
            XCTAssertEqual(frames.reduce(0) { $0 + $1.width * $1.height }, 1080 * 1920, accuracy: 1)
        }
    }

    /// Eight seconds, silent until the fourth.
    private func song() throws -> String {
        func bytes(_ v: Int, _ n: Int) -> Data { Data((0..<n).map { UInt8(truncatingIfNeeded: v >> (8 * $0)) }) }
        let path = folder.appendingPathComponent("song.wav").path, size = 8000 * 8
        var data = Data("RIFF".utf8) + bytes(36 + size, 4) + Data("WAVEfmt ".utf8) + bytes(16, 4) + bytes(1, 2) + bytes(1, 2)
        data += bytes(8000, 4) + bytes(8000, 4) + bytes(1, 2) + bytes(8, 2) + Data("data".utf8) + bytes(size, 4)
        data += Data((0..<size).map { $0 < size / 2 ? 128 : UInt8(128 + 100 * sin(Double($0) * 440 * 2 * .pi / 8000)) })
        try data.write(to: URL(fileURLWithPath: path))
        return path
    }

    /// How loud each second of a file is, 0 to 1.
    private func seconds(_ path: String) throws -> [Double] {
        let sound = try XCTUnwrap(am_sound_create())
        defer { am_sound_free(sound) }
        var samples: UnsafePointer<Int16>?
        let count = Int(am_sound_decode(sound, path, &samples))
        guard count > 0, let samples else { return [] }
        return stride(from: 0, to: count, by: 48000).map { from in
            let part = (from..<min(count, from + 48000)).map { abs(Double(samples[$0 * 2])) }
            return part.reduce(0, +) / Double(part.count) / 32768
        }
    }

    func testAStorysMusicIsKeptAndGoesWithARepost() throws {
        let audio: [String: Any] = ["@type": "audio", "duration": 42, "title": "", "performer": "Weavers", "file_name": "loom.mp3", "audio": ["@type": "file", "id": 77]]
        let item = try XCTUnwrap(StoryItem(TDObject("story", ["id": 1, "poster_chat_id": 5, "music": audio, "content": ["@type": "storyContentPhoto", "photo": ["@type": "photo", "sizes": [Any]()]]])))
        let music = try XCTUnwrap(item.music)
        XCTAssertEqual(music.title, "loom.mp3")
        for request in [StoryActions.keep(music, toProfile: false, me: 1000), StoryActions.keep(music, toProfile: true, me: 1000), item.repost(path: photo).request] {
            XCTAssertEqual(TDSchema.shared?.problems(request), [])
        }
        XCTAssertEqual(item.repost(path: photo).request.object("music")?.object("audio")?.int("id"), 77)
        XCTAssertNil(StoryDraft(media: .init(photo: photo), caption: "", period: 24).request.object("music"))
    }

    func testMusicMakesAVideoOfAPhoto() async throws {
        let composer = await open(photo)
        var music = try XCTUnwrap(StoryMusic(path: song(), length: 15))
        XCTAssertEqual(music.length, 8, accuracy: 0.05)
        XCTAssertEqual(music.title, "song")
        (music.start, music.end) = (3, 6)
        composer.setMusic(music)
        var sent: StoryDraft?
        composer.onNext = { sent = $0 }
        composer.press("next")
        await until { sent != nil }
        let story = try XCTUnwrap(sent)
        XCTAssertTrue(story.media.wait())
        XCTAssertEqual(TDSchema.shared?.problems(story.request), [])
        XCTAssertEqual(story.request.object("content")?.type, "inputStoryContentVideo")
        XCTAssertEqual(story.request.object("content")?.double("duration") ?? 0, 3, accuracy: 0.001)
        XCTAssertEqual(story.request.object("content")?.bool("is_animation"), false)
        let film = try XCTUnwrap(VideoFilm(path: story.media.path))
        XCTAssertEqual(film.size, StoryPlace.video)
        XCTAssertEqual(film.duration, 3, accuracy: 0.15)
        XCTAssertNotNil(film.still(at: 2.5, limit: 400))
        let loud = try seconds(story.media.path)
        XCTAssertLessThan(loud[0], 0.02)
        XCTAssertGreaterThan(loud[1], 0.1)
        XCTAssertGreaterThan(loud[2], 0.1)
        composer.modal?.finish(nil)
    }

    func testMusicTakesThePlaceOfAVideosSound() async throws {
        let clip = folder.appendingPathComponent("clip.mp4").path
        try VideoEditorTests.write(clip)
        let composer = await open(clip)
        composer.change { $0.start = 0.5; $0.end = 2.5; $0.muted = true }
        XCTAssertEqual(composer.musicLimit, 2, accuracy: 0.001)
        var music = try XCTUnwrap(StoryMusic(path: song(), length: composer.musicLimit))
        (music.start, music.end) = (4, 6)
        composer.setMusic(music)
        var sent: StoryDraft?
        composer.onNext = { sent = $0 }
        composer.press("next")
        await until { sent != nil }
        XCTAssertEqual(sent?.media.wait(), true)
        XCTAssertEqual(sent?.request.object("content")?.bool("is_animation"), false)
        let loud = try seconds(XCTUnwrap(sent?.media.path))
        XCTAssertGreaterThan(loud[0], 0.1)
        XCTAssertGreaterThan(loud[1], 0.1)
        composer.modal?.finish(nil)
    }

    /// The video hums, the song's first half is silent: what is heard shows whose sound it is.
    func testMusicIsMixedWithAVideosSound() async throws {
        let clip = folder.appendingPathComponent("clip.mp4").path
        try VideoEditorTests.write(clip)
        let composer = await open(clip)
        composer.change { $0.start = 0.5; $0.end = 2.5 }
        func loud(from start: Double, _ set: (inout StoryMusic) -> Void = { _ in }) async throws -> Double {
            var music = try XCTUnwrap(StoryMusic(path: song(), length: 2)), sent: StoryDraft?
            (music.start, music.end) = (start, start + 2)
            set(&music)
            composer.setMusic(music)
            composer.onNext = { sent = $0 }
            composer.press("next")
            await until { sent != nil }
            XCTAssertEqual(sent?.media.wait(), true)
            return try seconds(XCTUnwrap(sent?.media.path))[1]
        }
        let own = try await loud(from: 0), quietOwn = try await loud(from: 0) { $0.ownVolume = 0.5 }, none = try await loud(from: 0) { $0.ownVolume = 0 }
        XCTAssertGreaterThan(own, 0.1)
        XCTAssertEqual(quietOwn, own / 2, accuracy: 0.02)
        XCTAssertLessThan(none, 0.01)
        let loudSong = try await loud(from: 5) { $0.ownVolume = 0 }, half = try await loud(from: 5) { $0.ownVolume = 0; $0.volume = 0.5 }, both = try await loud(from: 5) { $0.volume = 0.25 }
        XCTAssertEqual(half, loudSong / 2, accuracy: 0.03)
        XCTAssertGreaterThan(both, half * 0.6)
        composer.press("mute")
        let muted = try await loud(from: 0)
        XCTAssertLessThan(muted, 0.01)
        composer.modal?.finish(nil)
    }

    func testTheMusicsLoudnessIsKept() throws {
        var music = try XCTUnwrap(StoryMusic(path: song(), length: 5))
        let plain = try JSONEncoder().encode(music)
        XCTAssertFalse(String(decoding: plain, as: UTF8.self).contains("oudness"))
        XCTAssertEqual(try JSONDecoder().decode(StoryMusic.self, from: plain).ownVolume, 1)
        (music.volume, music.ownVolume) = (3, -1)
        let kept = try JSONDecoder().decode(StoryMusic.self, from: JSONEncoder().encode(music))
        XCTAssertEqual([kept.volume, kept.ownVolume], [1.5, 0])
    }

    func testTheMusicsPartAndItsDraft() async throws {
        let composer = await open(photo), path = try song()
        composer.editMusic(try XCTUnwrap(StoryMusic(path: path, length: 15)))
        let page = StoryMusicPage(try XCTUnwrap(StoryMusic(path: path, length: 5)), limit: 5, editors: editors, strings: Strings.shared)
        XCTAssertEqual(page.music.length, 5, accuracy: 0.01)
        page.trim(0, 7, true)
        XCTAssertEqual([page.music.start, page.music.end], [2, 7])
        page.trim(1, 7, false)
        XCTAssertEqual([page.music.start, page.music.end], [1, 6])
        composer.setMusic(page.music)
        modals.top?.finish(nil)
        composer.onLeave = { $0(.save) }
        composer.press("close")
        await until { !self.drafts.list().isEmpty }
        try FileManager.default.removeItem(atPath: path)
        let saved = try XCTUnwrap(drafts.list().first), again = await open(drafts.path(saved), saved)
        XCTAssertEqual(again.music?.start, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: again.music?.path ?? ""))
        XCTAssertNil(StoryMusic(path: photo, length: 5))
        again.modal?.finish(nil)
    }

    func testWeather() async throws {
        let place = PickedPlace(latitude: 59.9, longitude: 30.3)
        server.on("getCurrentWeather", TDObject("currentWeather", ["temperature": 4.6, "emoji": "⛅"]))
        let now = await source.weather(place)
        XCTAssertEqual(now, .weather(temperature: 4.6, emoji: "⛅"))
        XCTAssertEqual(TDSchema.shared?.problems(try XCTUnwrap(server.requests("getCurrentWeather").first)), [])
        server.fail("getCurrentWeather", "NO")
        let none = await source.weather(place)
        XCTAssertNil(none)
    }
}
