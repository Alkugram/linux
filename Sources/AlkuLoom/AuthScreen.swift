import AlkuCore
import AlkuTheme
import Foundation
import LoomCore
import LoomPlatform
import LoomUI
import LoomUICore

/// The window's content until an account is signed in: the Mac's `auth.root.loom`, which shows each step's own
/// document through `Media("authStep:<step>")` (auth.phone, auth.code, …), with the dialogs `ui` asks for drawn by
/// `alkugram.auth.dialog.loom` over it. Wires `AuthFlow.Host` to the views: the steps' secret fields, focus and the
/// dialogs.
public final class AuthScreen: LoomCoreView {
    public let flow: AuthFlow
    public let root: LoomView
    public let dialog: LoomView
    private let makeView: (String) -> LoomView
    private var steps: [String: LoomView] = [:]
    private var embedded: [String: EmbeddedView] = [:]
    private var dialogPick: ((String?) -> Void)?
    /// The window's size changed (pages laid over the sign-in follow it).
    public var onLayout: (() -> Void)?

    static let documents = ["loading": "auth.loading", "token": "auth.qr", "phone": "auth.phone", "code": "auth.code",
                            "password": "auth.password", "email": "auth.email", "signup": "auth.signup"]

    /// `makeView` makes a view of a document compiled against the sign-in libraries (`AuthFlow.libraryNames`).
    public init(flow: AuthFlow, makeView: @escaping (String) -> LoomView) {
        self.flow = flow
        self.makeView = makeView
        root = makeView("auth.root")
        dialog = makeView("alkugram.auth.dialog")
        super.init(frame: .zero)
        root.media = { [weak self] element, _ in
            let name = element.style.image
            guard let self, name.hasPrefix("authStep:") else { return nil }
            let step = String(name.dropFirst("authStep:".count))
            guard let view = self.stepView(step) else { return nil }
            if let control = self.embedded[step] { return control }
            let control = EmbeddedView(view)
            self.embedded[step] = control
            return control
        }
        dialog.isHidden = true
        dialog.onEmit = { [weak self] name, args in
            guard let self else { return }
            let pick = self.dialogPick
            self.closeDialog()
            pick?(name == "pick" ? args.first?.text : nil)
            LoomTransaction.flush()
        }
        addSubview(root)
        addSubview(dialog)
        wireHost()
    }

    public required init?(coder: NSCoder) { nil }

    /// A step's view, made the first time the step shows.
    public func stepView(_ step: String) -> LoomView? {
        if let view = steps[step] { return view }
        guard let document = Self.documents[step] else { return nil }
        let view = makeView(document)
        view.hostedLayers = { element in AuthAnimationLayer.make(element.style.image) }
        let submit: [String: () -> Void] = [
            "authCode.code": { [weak flow] in flow?.submitCode() }, "authPassword.password": { [weak flow] in flow?.submitPassword() },
            "authEmail.code": { [weak flow] in flow?.submitRecovery() },
        ]
        for (name, action) in submit where Self.step(ofSecret: name) == step {
            view.secretField(name).onSubmit = { _ in action() }
        }
        steps[step] = view
        return view
    }

    /// The phone step's fields are plain text fields bound to the document's state (patches/auth.phone.patch): a
    /// secret field would show dots.
    static let boundFields = ["authPhone.code": "phoneCode", "authPhone.number": "phoneNumber"]

    static func step(ofSecret name: String) -> String {
        switch name.split(separator: ".").first {
        case "authPhone": return "phone"
        case "authCode": return "code"
        case "authPassword": return "password"
        case "authEmail": return "email"
        default: return ""
        }
    }

    private func wireHost() {
        flow.host.secretText = { [weak self] name in
            guard let view = self?.stepView(Self.step(ofSecret: name)) else { return "" }
            if let state = Self.boundFields[name] { return view.runtime.value(of: state)?.text ?? "" }
            return view.secretField(name).text
        }
        flow.host.setSecretText = { [weak self] name, text in
            guard let view = self?.stepView(Self.step(ofSecret: name)) else { return }
            if let state = Self.boundFields[name] { view.runtime.set(state, .string(text)); return }
            let field = view.secretField(name)
            if text.isEmpty { field.clear() } else { field.set(text) }
        }
        flow.host.maskPassword = { [weak self] in self?.steps["password"]?.runtime.set("revealed", .bool(false)) }
        flow.host.focus = { [weak self] id in
            guard let self else { return }
            for view in self.steps.values where view.window != nil {
                if view.focusField(id: id) { return }
            }
        }
        flow.host.alert = { [weak self] title, text, buttons, pick in
            self?.showDialog(["kind": .string("alert"), "title": .string(title), "text": .string(text),
                              "buttons": .list(buttons.map { .record(["id": .string($0.id), "title": .string($0.title), "red": .bool($0.red)]) })], pick: pick)
        }
        flow.host.menu = { [weak self] items, pick in
            self?.showDialog(["kind": .string("menu"), "items": .list(items.map { .record(["id": .string($0.id), "title": .string($0.title)]) })]) { id in
                if let id { pick(id) }
            }
        }
    }

    /// Shows the dialog document; `pick` gets the chosen button or item, nil when it was dismissed.
    public func showDialog(_ fields: [String: Value], pick: @escaping (String?) -> Void) {
        var record: [String: Value] = ["open": .bool(true), "kind": .string(""), "title": .string(""), "text": .string(""), "buttons": .list([]), "items": .list([])]
        for (key, value) in fields { record[key] = value }
        dialogPick = pick
        dialog.runtime.set("hovered", .string(""))
        dialog.runtime.set("d", .record(record))
        dialog.isHidden = false
        layoutViews()
    }

    public var isDialogOpen: Bool { !dialog.isHidden }

    public func closeDialog() {
        dialogPick = nil
        dialog.runtime.set("d", .record(["open": .bool(false), "kind": .string(""), "title": .string(""), "text": .string(""), "buttons": .list([]), "items": .list([])]))
        dialog.isHidden = true
    }

    /// Picks a dialog button or menu item (for the command line's checks).
    public func pickDialog(_ id: String?) {
        let pick = dialogPick
        closeDialog()
        pick?(id)
    }

    /// Drives the steps for screenshots and checks, one command every `interval` seconds:
    /// `phone:<+digits>` types and submits a number, `confirm` / `cancel` answer the open dialog, `pick:<id>` picks
    /// in it, `code:<digits>`, `password:<text>`, `recovery:<digits>` type into the step (a full code submits),
    /// `submit` presses Next, `forgot`, `qr`, `qrcancel`, `edit` (change the number), `countries` opens the country
    /// list, `country:<ISO>` picks one, `signup:<first>:<last>`, `wait`.
    public func run(script: String, interval: Double = 1.5, then done: (() -> Void)? = nil) {
        var commands = script.split(separator: ",").map(String.init)
        func next() {
            guard !commands.isEmpty else { done?(); return }
            let command = commands.removeFirst()
            perform(command)
            LoomTransaction.flush()
            DispatchQueue.main.asyncAfter(deadline: .now() + interval) { next() }
        }
        next()
    }

    func perform(_ command: String) {
        let parts = command.split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false).map(String.init)
        let argument = parts.count > 1 ? parts[1] : ""
        FileHandle.standardError.write(Data("alkugram: sign-in step \(parts[0])\n".utf8))
        switch parts[0] {
        case "phone":
            flow.host.setSecretText("authPhone.code", "")
            flow.host.setSecretText("authPhone.number", argument)
            flow.edited("number")
            flow.submitPhone()
        case "type":
            flow.host.setSecretText("authPhone.number", argument)
            flow.edited("number")
        case "confirm": pickDialog("ok")
        case "cancel": pickDialog(nil)
        case "pick": pickDialog(argument)
        case "code":
            flow.host.setSecretText("authCode.code", argument)
            flow.codeEdited()
        case "password":
            flow.host.setSecretText("authPassword.password", argument)
            flow.submitPassword()
        case "recovery":
            flow.host.setSecretText("authEmail.code", argument)
            flow.submitRecovery()
        case "submit":
            switch flow.step {
            case "phone": flow.submitPhone()
            case "code": flow.submitCode()
            case "password": flow.submitPassword()
            case "email": flow.submitRecovery()
            default: break
            }
        case "forgot": flow.forgotPassword()
        case "qr": flow.startQr()
        case "qrcancel": flow.cancelQr()
        case "edit": flow.changeNumber()
        case "countries": _ = stepView("phone")?.handle("showCountries")
        case "country": flow.selectCountry(argument)
        case "signup":
            guard let view = stepView("signup") else { return }
            view.runtime.set("first", .string(argument))
            view.runtime.set("last", .string(parts.count > 2 ? parts[2] : ""))
            _ = view.handle("submit")
        default: break
        }
    }

    public override func setFrameSize(_ newSize: CGSize) {
        super.setFrameSize(newSize)
        layoutViews()
    }

    private func layoutViews() {
        root.frame = bounds
        dialog.frame = bounds
        dialog.runtime.set("w", .double(Double(bounds.width)))
        dialog.runtime.set("h", .double(Double(bounds.height)))
        onLayout?()
    }

    // MARK: Pictures

    /// "authQr:<link>": the sign-in link's QR code as the Mac draws it in auth.qr (210 points, black on white, the
    /// corner squares rounded, the middle left empty for the airplane).
    public static func qrImage(_ link: String, side points: Double = 210, scale: Double = 2) -> LoomCGImage? {
        guard let code = QRCode.encode(link, correction: .medium) else { return nil }
        let side = Int(points * scale)
        let margin = 12 * scale
        let module = floor((Double(side) - 2 * margin) / Double(code.size))
        let origin = floor((Double(side) - module * Double(code.size)) / 2)
        let radius = 10 * scale
        // The middle cut-out: a square about a fifth of the code wide, whole modules.
        let cut = Int(ceil(Double(code.size) * 0.22)) | 1
        let cutStart = (code.size - cut) / 2
        func finder(_ mx: Int, _ my: Int) -> (Int, Int)? {
            for (fx, fy) in [(0, 0), (code.size - 7, 0), (0, code.size - 7)] where mx >= fx && mx < fx + 7 && my >= fy && my < fy + 7 {
                return (fx, fy)
            }
            return nil
        }
        func roundedRect(_ px: Double, _ py: Double, _ x: Double, _ y: Double, _ w: Double, _ h: Double, _ r: Double) -> Bool {
            guard px >= x, py >= y, px < x + w, py < y + h else { return false }
            let cx = min(max(px, x + r), x + w - r), cy = min(max(py, y + r), y + h - r)
            return (px - cx) * (px - cx) + (py - cy) * (py - cy) <= r * r
        }
        // Coverage of the dark ink at a point (pixel units).
        func dark(_ px: Double, _ py: Double) -> Bool {
            let mx = Int(floor((px - origin) / module)), my = Int(floor((py - origin) / module))
            guard mx >= 0, my >= 0, mx < code.size, my < code.size else { return false }
            if let (fx, fy) = finder(mx, my) {
                let x0 = origin + Double(fx) * module, y0 = origin + Double(fy) * module
                let outer = roundedRect(px, py, x0, y0, 7 * module, 7 * module, 2.2 * module)
                let hole = roundedRect(px, py, x0 + module, y0 + module, 5 * module, 5 * module, 1.5 * module)
                let eye = roundedRect(px, py, x0 + 2 * module, y0 + 2 * module, 3 * module, 3 * module, 1 * module)
                return (outer && !hole) || eye
            }
            if mx >= cutStart, mx < cutStart + cut, my >= cutStart, my < cutStart + cut { return false }
            return code[mx, my]
        }
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let samples = [0.25, 0.75]
        for y in 0..<side {
            for x in 0..<side {
                var inside = 0, ink = 0
                for sy in samples {
                    for sx in samples {
                        let px = Double(x) + sx, py = Double(y) + sy
                        if roundedRect(px, py, 0, 0, Double(side), Double(side), radius) {
                            inside += 1
                            if dark(px, py) { ink += 1 }
                        }
                    }
                }
                let alpha = Double(inside) / 4
                let white = Double(inside - ink) / 4
                let i = (y * side + x) * 4
                let v = UInt8((white * 255).rounded())
                pixels[i] = v; pixels[i + 1] = v; pixels[i + 2] = v
                pixels[i + 3] = UInt8((alpha * 255).rounded())
            }
        }
        return LoomCGImage.bgra(pixels, width: side, height: side)
    }

    /// "authPhoto:<path>": the sign-up photo's preview.
    public static func photoImage(_ path: String) -> LoomCGImage? {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        return ChatHistoryLibrary.decodePicture([UInt8](data))
    }
}

/// The refresh drop's and the other bundled animations, for a view of the app's own.
public enum AuthAnimationLayerSource {
    public static func make(_ element: Element) -> LoomHostedLayer? { AuthAnimationLayer.make(element.style.image) }
}

/// The sign-in steps' animations (`Media("lottie:<name>[:once]")`, `auth:qr-matrix`, `auth:qr-airplane`): the
/// Mac's .tgs files, played by rlottie at the slot's size, looping or once.
final class AuthAnimationLayer: LoomHostedLayer {
    let layer = LoomCALayer()
    private let path: String
    private let once: Bool
    /// The first picture only (`:still`).
    private var isStill = false
    /// These frames only, again and again.
    private var range: ClosedRange<Int>?
    private var isGray = false
    /// Whether `.color` paints it whole (`:tint`, and `:once` with a colour: LoomLottieMedia, LoomOnceLottieMedia).
    private var isTinted = false
    private var tint: LoomCGColor?
    private var source: FrameSource?
    private var size = CGSize.zero
    private var scale: CGFloat = 2
    private var playable = false
    private var started: CFTimeInterval = 0
    private var shown = -1
    private let queue = DispatchQueue(label: "alkugram.auth.animation", qos: .utility)
    private var busy = false

    static func path(_ name: String) -> String? {
        Bundle.module.url(forResource: name, withExtension: "tgs", subdirectory: "Mac/Animations")?.path
    }

    static func make(_ image: String) -> AuthAnimationLayer? {
        switch image {
        case "auth:qr-matrix": return path("qrcode_matrix").map { AuthAnimationLayer(path: $0, once: false) }
        case "lockdownConfirm:warning": return path("LockdownWarning").map { AuthAnimationLayer(path: $0, once: true) }
        case "auth:qr-airplane": return path("login_airplane").map { AuthAnimationLayer(path: $0, once: false) }
        // The feed's refresh drop (NewsRefreshDropMedia): it rests on a late frame and pops over and over while posts load.
        case "news-drop:rest", "news-drop:pop":
            guard let path = path("news_drop") else { return nil }
            let layer = AuthAnimationLayer(path: path, once: false)
            layer.isTinted = true
            layer.range = image.hasSuffix("pop") ? 0...53 : 179...179
            return layer
        default:
            guard image.hasPrefix("lottie:") else { return nil }
            let parts = image.dropFirst("lottie:".count).split(separator: ":")
            guard let name = parts.first, let path = path(String(name)) else { return nil }
            let layer = AuthAnimationLayer(path: path, once: parts.dropFirst().contains("once"))
            // `:menu`: a menu's icon, which moves while the pointer is on it (`:menu:hot`).
            let isMenu = parts.dropFirst().contains("menu")
            layer.isStill = parts.dropFirst().contains("still") || (isMenu && !parts.contains("hot"))
            layer.isTinted = isMenu || parts.dropFirst().contains("tint") || parts.dropFirst().contains("once")
            // lottie:<name>:recolor:<rgb>:<paths>: the Mac recolours those paths to the background behind; its files are in
            // that colour already except in the monochrome themes, where the background is the colour's grey.
            if let i = parts.firstIndex(of: "recolor"), i + 1 < parts.endIndex, let rgb = Int(parts[i + 1]) {
                layer.isGray = rgb >> 16 == rgb >> 8 & 0xff && rgb >> 8 & 0xff == rgb & 0xff
            }
            return layer
        }
    }

    init(path: String, once: Bool) {
        self.path = path
        self.once = once
        layer.contentsGravity = .resizeAspect
    }

    deinit { MediaClock.shared.remove(self) }

    var playsMedia: Bool { true }

    func update(_ element: Element, size: CGSize, scale: CGFloat, space: LoomCGColorSpace, theme: LoomTheme) {
        let tint = isTinted ? element.style.foreground.map { theme.color($0, default: "text") } : nil
        let changed = size != self.size || scale != self.scale || tint != self.tint
        self.tint = tint
        self.size = size
        self.scale = scale
        layer.contentsScale = scale
        if changed, shown >= 0 { render(shown) }
    }

    func setPlayable(_ playable: Bool) {
        guard playable != self.playable else { return }
        self.playable = playable
        if playable {
            started = MediaClock.now()
            shown = -1
            MediaClock.shared.add(self) { [weak self] now in self?.tick(now) }
        } else {
            MediaClock.shared.remove(self)
        }
    }

    private func tick(_ now: CFTimeInterval) {
        guard !busy, size.width > 0 else { return }
        if source == nil { source = FrameSource(path: path) }
        guard let source, source.frames > 0 else { MediaClock.shared.remove(self); return }
        var frame = Int((now - started) * source.fps)
        if let range { frame = min(range.lowerBound + frame % range.count, source.frames - 1) }
        else if isStill {
            frame = 0
            MediaClock.shared.remove(self)
        } else if once, frame >= source.frames - 1 {
            frame = source.frames - 1
            MediaClock.shared.remove(self)
        }
        frame %= source.frames
        guard frame != shown else { return }
        render(frame)
    }

    private static func color(_ tint: LoomCGColor) -> RGBA? {
        guard let c = tint.components, c.count >= 3 else { return nil }
        return RGBA(Double(c[0]), Double(c[1]), Double(c[2]), Double(tint.alpha))
    }

    private func render(_ frame: Int) {
        guard let source, size.width > 0 else { return }
        busy = true
        let (w, h) = source.pixelSize(for: size, scale: scale, fill: false)
        let isGray = isGray, tint = tint.flatMap(Self.color)
        queue.async { [weak self] in
            var pixels = source.render(frame: frame, width: w, height: h)
            if isGray {
                for i in stride(from: 0, to: pixels.count - 3, by: 4) {
                    let light = UInt8((Int(pixels[i]) * 18 + Int(pixels[i + 1]) * 183 + Int(pixels[i + 2]) * 55) >> 8)
                    (pixels[i], pixels[i + 1], pixels[i + 2]) = (light, light, light)
                }
            }
            if let tint { pixels = StickerPixels.repaint(pixels, tint) }
            let image = LoomCGImage.bgra(pixels, width: w, height: h)
            DispatchQueue.main.async {
                guard let self else { return }
                self.busy = false
                self.shown = frame
                LoomCATransaction.begin()
                LoomCATransaction.setDisableActions(true)
                self.layer.contents = image
                LoomCATransaction.commit()
            }
        }
    }
}
