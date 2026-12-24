import Foundation
import LoomCompiler
import LoomCore
import LoomUI

/// Compiles the Mac documents copied into `Mac/Loom` with the Mac's host prelude and library declarations.
public enum Screens {
    /// Where the documents are, for the tests.
    static var resources: Bundle? { Bundle.module }
    /// A document from `Mac/Loom` (the Mac's, copied unchanged) or `Linux` (AlkuGram for Linux's own).
    public static func source(_ name: String) -> String? {
        for folder in ["Mac/Loom", "Linux"] {
            if let url = Bundle.module.url(forResource: name, withExtension: "loom", subdirectory: folder) {
                return try? String(contentsOf: url, encoding: .utf8)
            }
        }
        return nil
    }

    static let prelude: String = expand(source("prelude") ?? "")

    /// The prelude in the skin this run wears (Skin.swift), if it wears one.
    static let skinned: SkinPrelude? = Skin.current.map { skin in
        let dressed = SkinPrelude(prelude, skin: skin)
        for problem in dressed.problems { FileHandle.standardError.write(Data("alkugram: skin \(skin.id): \(problem)\n".utf8)) }
        return dressed
    }

    /// What to try for a screen, the plain Mac design last: a skin that does not fit one screen must not cost the screen.
    static func attempts(_ name: String, skin: Skin?, dressed: SkinPrelude?) -> [(text: String?, prelude: String)] {
        guard let skin, let dressed else { return [(nil, prelude)] }
        guard skin.isBundled || !SkinPrelude.isGuarded(name) else { return [(nil, dressed.sizesOnly), (nil, prelude)] }
        return (skin.screens[name].map { [($0, dressed.text)] } ?? []) + [(nil, dressed.text), (nil, dressed.sizesOnly), (nil, prelude)]
    }

    /// `LoomTelegramPrelude.expand` (Prelude.swift): fills the prelude's two placeholders.
    static func expand(_ text: String) -> String {
        let trimmed = text.hasSuffix("\n") ? String(text.dropLast()) : text
        let alphas = (0...32).map { i -> Double in
            let t = Double(i) / 32
            return 0.6 * (1 - t * t * t * (t * (t * 6 - 15) + 10))
        }
        let colors = "[" + ([0.6, 0.6] + alphas).map { "color(.background, opacity: \($0))" }.joined(separator: ", ") + "]"
        let solid = 0.4
        let ramp = (0...32).map { i -> Double in solid + (1 - solid) * Double(i) / 32 }
        let stops = "[" + ([0, solid] + ramp).map { "\($0)" }.joined(separator: ", ") + "]"
        return trimmed.replacingOccurrences(of: "{{barFadeColors}}", with: colors).replacingOccurrences(of: "{{barFadeStops}}", with: stops)
    }

    /// The Loom plugins the documents rely on; without its plugin a document draws but does not respond. Of Loom's four
    /// (tab groups, audio, 2D physics, 3D scenes) only the tab groups are used (main.tabbar.loom's `meta tabGroup`):
    /// the selection pill, clicks and drags. PluginTests fails when a document starts to need another one.
    public static func installPlugins() {
        LoomTabGroup.install()
    }

    /// The libraries a document compiles against: Loom's standard ones plus the Mac catalog entries it names.
    public static func declarations(_ names: [String], own: [LoomLibrary] = []) -> LoomLibraries {
        let standard = LoomLibraries.standard
        let extra = names.compactMap { name -> LoomLibrary? in
            // A library Loom already declares (ui, motion, …) keeps Loom's declaration and implementation.
            guard let library = MacCatalog.libraries[name], standard.functions(named: name).isEmpty,
                  library.functions.allSatisfy({ standard.function($0.name) == nil }) else { return nil }
            return library
        }
        return standard.merged(with: LoomLibraries(extra + own))
    }

    /// Told of every compiled document (ButtonSweep.swift names what it finds by them).
    nonisolated(unsafe) public static var onCompile: ((String, Document) -> Void)?

    public static func compile(_ name: String, libraries: LoomLibraries) throws -> Document {
        let document = try compiled(name, libraries: libraries)
        onCompile?(name, document)
        return document
    }

    private static func compiled(_ name: String, libraries: LoomLibraries) throws -> Document {
        guard let text = source(name) else { throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: name]) }
        let attempts = attempts(name, skin: Skin.current, dressed: skinned)
        for attempt in attempts.dropLast() {
            do { return try compiled(name, text: attempt.text ?? text, prelude: attempt.prelude, libraries: libraries) } catch {
                FileHandle.standardError.write(Data("alkugram: skin \(Skin.current?.id ?? ""): \(name): \(error)\n".utf8))
            }
        }
        return try compiled(name, text: text, prelude: prelude, libraries: libraries)
    }

    static func compiled(_ name: String, text: String, prelude: String, libraries: LoomLibraries) throws -> Document {
        try LoomCompiler.compile(text, prelude: prelude, libraries: libraries, trust: .app, modules: { path, _ in
            let file = (path as NSString).lastPathComponent
            let base = file.hasSuffix(".loom") ? String(file.dropLast(5)) : file
            guard let text = source(base) else { throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: path]) }
            return LoomModuleSource(id: base, text: text)
        }, sourceID: name, warnings: { warning in
            if ProcessInfo.processInfo.environment["ALKUGRAM_DEBUG_LOOM"] != nil {
                FileHandle.standardError.write(Data("\(name): \(warning)\n".utf8))
            }
        })
    }
}
