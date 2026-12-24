import AlkuCore
import Foundation
import LoomCore
import LoomUI
import TDClient

/// Links to chat (business.links.loom, business.linkname.loom): short links that open a chat with the account and put a text
/// in the composer.
extension BusinessLibrary {
    /// A `businessChatLink`.
    public struct ChatLink: Equatable {
        public var link: String
        public var name: String
        public var text: FormattedText
        public var clicks: Int
        init?(_ object: TDObject) {
            guard object.type == "businessChatLink", let link = object.string("link"), !link.isEmpty else { return nil }
            self.link = link
            name = object.string("title") ?? ""
            text = FormattedText(object.object("text"))
            clicks = Int(object.int("view_count") ?? 0)
        }
    }

    func installLinks(_ libraries: LoomLibraries) {
        libraries.implementSource("businessLinks.list") { [weak self] _, _, emit in
            guard let self else { return {} }
            self.loadLinks()
            emit(self.linksRecord())
            return self.follow { [weak self] in if let self { emit(self.linksRecord()) } }
        }
        source(libraries, "businessLinks.me") { me, _ in
            let user = me.account.store.myId.flatMap { me.account.store.users[$0] }
            let prefix = (me.account.store.options["t_me_url"] as? String)?.nonEmpty ?? "https://t.me/"
            return .record(["ready": .bool(user != nil), "prefix": .string(prefix), "displayPrefix": .string(prefix.replacingOccurrences(of: "https://", with: "")),
                            "phone": .string(user?.raw.string("phone_number") ?? ""), "username": .string(user?.username ?? "")])
        }
        libraries.implementAction("businessLinks.create") { [weak self] args, call in
            let event = Self.text(args, 0)
            self?.account.client.send(TDObject("createBusinessChatLink", ["link_info": Self.info(FormattedText(), "")])) { [weak self] answer in
                guard let self else { return }
                if let link = ChatLink(answer) {
                    if !self.links.contains(where: { $0.link == link.link }) { self.links.append(link) }
                    self.setNeedsUpdate()
                    call.send(event, [.string(link.link), .string("created")])
                } else {
                    let limit = answer.string("message")?.contains("TOO_MUCH") == true
                    if !limit { self.modals.toast(self.strings("UnknownError", fallback: "An error occurred, please try again later.")) }
                    call.send(event, [.string(""), .string(limit ? "limit" : "failed")])
                }
                LoomTransaction.flush()
            }
            call.reply()
        }
        action(libraries, "businessLinks.open") { me, args, _ in
            me.open(link: Self.text(args, 0))
        }
        action(libraries, "businessLinks.rename") { me, args, _ in me.rename(link: Self.text(args, 0)) }
        action(libraries, "businessLinks.remove") { me, args, _ in
            guard let link = me.link(Self.text(args, 0)) else { return }
            me.links.removeAll { $0.link == link.link }
            me.setNeedsUpdate()
            // Kept after all: the list says so.
            me.change(TDObject("deleteBusinessChatLink", ["link": link.link])) { if $0 == nil { me.loadLinks() } }
        }
        action(libraries, "businessLinks.share") { me, args, _ in me.shareLink(Self.text(args, 0)) }
        action(libraries, "businessLinks.copy") { me, args, _ in me.copyText(Self.text(args, 0)) }
        replies.onLink = { [weak self] link, text in self?.save(link: link, FormattedText(text)) }
    }

    public func open(link url: String) {
        guard let link = link(url) else { return }
        openRoom(replies.room(link: link.link, title: link.name))
    }

    public func link(_ url: String) -> ChatLink? { links.first { $0.link == url } }

    private static func info(_ text: FormattedText, _ name: String) -> [String: Any] { ["@type": "inputBusinessChatLink", "text": text.td, "title": name] }

    private func linksRecord() -> Value {
        .record(["ready": .bool(linksLoaded), "limit": .int(option("business_chat_link_count_max", 5)), "items": .list(links.map { link in
            .record(["link": .string(link.link), "name": .string(link.name), "text": .string(link.text.text), "clicks": .int(link.clicks), "spans": .list(Self.spans(link.text))])
        })])
    }

    private static func spans(_ text: FormattedText) -> [Value] {
        CustomEmoji.previewSpans(text.text.replacingOccurrences(of: "\n", with: " "), TDObject("message", ["is_outgoing": true, "content": ["@type": "messageText", "text": text.td] as [String: Any]]))
    }

    public func loadLinks() {
        guard account.store.myId != nil else { return }
        account.client.send(TDObject("getBusinessChatLinks")) { [weak self] answer in
            guard let self, answer.type == "businessChatLinks" else { return }
            self.links = answer.objects("links").compactMap(ChatLink.init)
            self.linksLoaded = true
            self.setNeedsUpdate()
        }
    }

    private func edit(_ link: ChatLink, _ done: @escaping (Bool) -> Void) {
        change(TDObject("editBusinessChatLink", ["link": link.link, "link_info": Self.info(link.text, link.name)])) { [weak self] answer in
            guard let self else { return }
            if let answer, let index = self.links.firstIndex(where: { $0.link == link.link }) {
                self.links[index] = ChatLink(answer) ?? link
                self.setNeedsUpdate()
            }
            done(answer != nil)
        }
    }

    private func save(link url: String, _ text: FormattedText) {
        guard var link = link(url) else { return }
        guard link.text != text else { onLinkSaved(url, nil); return }
        link.text = text
        edit(link) { [weak self] saved in
            guard let self else { return }
            if saved { self.modals.toast(self.strings("Business.Links.Tooltip.Saved", fallback: "Preset message saved.")) }
            self.onLinkSaved(url, saved ? nil : text)
        }
    }

    public func rename(link url: String) {
        guard let link = link(url) else { return }
        modals.open("business.linkname", title: strings("Business.Links.Name.Title", fallback: "Link Name"), state: ["name": .string(link.name)]) { [weak self] value in
            // Another text may have been saved meanwhile.
            guard let self, let name = value?.asString, var link = self.link(url), link.name != name else { return }
            link.name = name
            self.edit(link) { [weak self] saved in if saved { self?.replies.rename(link: url, title: name) } }
        }
    }
}
