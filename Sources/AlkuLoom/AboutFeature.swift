import LoomCore

/// The window that explains a feature (about.feature.loom, the Mac's AboutFeatureModalController).
public struct AboutFeature {
    public struct Fact {
        public var icon: String, title: String, text: String
        /// `icon`: a name in Icons/icons.json, 24 points.
        public init(icon: String, title: String, text: String) { self.icon = icon; self.title = title; self.text = text }
    }
    public var sticker: String?
    public var title: String, text: String, facts: [Fact], footer: String
    /// A switch over the button; its text and whether it starts on.
    public var toggle: (title: String, isOn: Bool)?

    public init(sticker: String? = nil, title: String, text: String, facts: [Fact], footer: String, toggle: (title: String, isOn: Bool)? = nil) {
        self.sticker = sticker
        self.title = title
        self.text = text
        self.facts = facts
        self.footer = footer
        self.toggle = toggle
    }

    var record: Value {
        .record([
            "header": .null, "sticker": sticker.map { .string($0) } ?? .null, "headerTint": .null, "title": .string(title), "description": .string(text), "footer": .string(footer),
            "features": .list(facts.map { .record(["icon": .record(["name": .string($0.icon), "width": .int(24), "height": .int(24)]), "title": .string($0.title), "text": .string($0.text)]) }),
            "toggle": toggle.map { .record(["title": .string($0.title), "text": .string(""), "isOn": .bool($0.isOn), "icon": .null]) } ?? .null, "buttonImage": .null,
        ])
    }
}

extension ModalHost {
    /// Opens it; `accepted` runs when the button was pressed, with the switch's state.
    @discardableResult
    public func open(_ about: AboutFeature, button: String, accepted: ((Bool) -> Void)? = nil) -> Modal? {
        open("about.feature", title: "", button: button, state: ["about": about.record], libraries: ["aboutFeature"], implement: { libraries in
            libraries.implementAction("aboutFeature.link") { _, call in call.reply() }
            libraries.implementAction("aboutFeature.accept") { _, call in call.reply() }
            libraries.implementAction("aboutFeature.confirm") { args, call in
                call.reply()
                accepted?(args.first?.isTruthy == true)
            }
        }) { _ in }
    }
}
