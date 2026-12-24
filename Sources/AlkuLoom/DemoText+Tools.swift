import AlkuCore
import TDClient

extension Demo {
    /// Demo mode's link previews while typing: those of the messages in the demo's chats.
    static func installLinkPreviews(on server: FakeTDServer) {
        let known = cardsMessages(now: 0).compactMap { $0.object("content")?.object("link_preview") }
        server.on("getLinkPreview") { request in
            let links = ComposerLink.links(FormattedText(request.object("text")))
            for link in links {
                if let found = known.first(where: { $0.string("url")?.hasSuffix(link) == true || $0.string("display_url") == link }) {
                    var fields = found.fields
                    fields["has_large_media"] = true
                    return TDObject(fields)
                }
            }
            return TDObject("error", ["code": 404, "message": "Web page not found"])
        }
    }
}
