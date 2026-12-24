import AlkuCore
import AlkuLoom
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore
import TDClient

/// A bot's description and picture in its empty chat, over the Start button. Command line, demo mode: `--bot-start`
/// empties the Weather Bot's chat.
@MainActor
final class BotDescription {
    let app: AppContext
    let infos: BotInfos
    let input: LoomView
    let view: LoomView
    private let picture = PictureLayer()
    private var shown = Value.null
    private var size = CGSize.zero
    private var asked: Int64?
    /// The texts whose links TDLib has found.
    private var links: [String: [TDObject]] = [:]

    init(_ app: AppContext, infos: BotInfos, input: LoomView) throws {
        self.app = app
        self.infos = infos
        self.input = input
        view = try app.makeView("alkugram.chat.botinfo", libraries: Screens.declarations(["ui"]))
        view.passesThroughUnpainted = true
        view.hostedLayers = { [picture] element in element.style.image == "botInfo:picture" ? picture : nil }
        view.onEmit = { name, args in if name == "link", let url = args.first?.asString { openLink(url) } }
        app.addOverlay(view, ofChat: true)
        PointerScript.views["botinfo"] = { [view] in [view] }
        app.onChatLayout { [weak self] in MainActor.assumeIsolated { self?.update() } }
        app.onTheme { [weak self] _ in MainActor.assumeIsolated { self?.shown = .null; self?.update() } }
        app.onAccountChange { [weak self] type in
            if ["updateNewMessage", "updateChatLastMessage", "updateDeleteMessages", "updateNewChat"].contains(type) { MainActor.assumeIsolated { self?.update() } }
        }
        let sized = app.shell.onChatSize
        app.shell.onChatSize = { [weak self] size in sized?(size); MainActor.assumeIsolated { self?.update() } }
        let covered = app.shell.onCovered
        app.shell.onCovered = { [weak self] in covered?(); MainActor.assumeIsolated { self?.update() } }
    }

    func update() {
        var record: [String: Value] = ["open": .bool(false), "x": .double(0), "y": .double(0), "w": .double(320), "h": .double(200),
                                       "iw": .double(0), "ih": .double(0), "tw": .double(250), "spans": .list([])]
        if !app.shell.chatIsCovered, let chat = app.pane.chatId, app.pane.isEmptyBotChat, let info = infos.info(chat) {
            let pane = app.shell.chatFrame, top = app.shell.headerHeight
            let text = BotDescriptionText.text(info, user: app.account.store.chats[chat]?.userId.flatMap { app.account.store.users[$0]?.raw }, strings: app.strings)
            load(info)
            record["open"] = .bool(true)
            record["x"] = .double(Double(pane.minX))
            record["y"] = .double(Double(top))
            record["w"] = .double(Double(pane.width))
            record["h"] = .double(max(40, Double(pane.height - top - 60)))
            record["tw"] = .double(min(Double(pane.width) - 80, size.height > 0 ? 280 : 250))
            record["iw"] = .double(Double(size.width))
            record["ih"] = .double(Double(size.height))
            record["spans"] = .list(BotDescriptionText.spans(text, links[text] ?? []))
            findLinks(text)
        }
        let value = Value.record(LoomRecord(record))
        guard value != shown else { return }
        shown = value
        let c = app.palette["background"]
        view.runtime.set("tint", .list([.double(c.r), .double(c.g), .double(c.b), .double(1)]))
        view.runtime.set("p", value)
        LoomTransaction.flush()
    }

    private func findLinks(_ text: String) {
        guard links[text] == nil else { return }
        links[text] = []
        app.account.client.send(TDObject("getTextEntities", ["text": text])) { [weak self] result in
            MainActor.assumeIsolated {
                let found = result.objects("entities")
                guard let self, !found.isEmpty else { return }
                self.links[text] = found
                self.update()
            }
        }
    }

    /// The photo, or the first frame of the animation.
    private func load(_ info: TDObject) {
        guard let (file, wide, high) = BotDescriptionText.picture(info), let id = file.int("id"), wide > 0 else {
            asked = nil
            size = .zero
            picture.layer.contents = nil
            return
        }
        size = CGSize(width: 300, height: min(300, (300 * high / wide).rounded()))
        guard asked != id else { return }
        asked = id
        picture.layer.contents = nil
        app.account.client.send(TDObject("downloadFile", ["file_id": id, "priority": 16, "offset": 0, "limit": 0, "synchronous": true])) { [weak self] file in
            MainActor.assumeIsolated {
                guard let self, self.asked == id, let local = file.object("local"), local.bool("is_downloading_completed"), let path = local.string("path") else { return }
                self.picture.layer.contents = MapPictures.image(at: path)
            }
        }
    }

    private final class PictureLayer: LoomHostedLayer {
        let layer = LoomCALayer()
        func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomCGColorSpace, theme: LoomTheme) {
            layer.contentsScale = scale
            layer.contentsGravity = .resizeAspectFill
            layer.masksToBounds = true
        }
    }
}
