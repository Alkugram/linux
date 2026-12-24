// swift-tools-version: 6.0
import PackageDescription

// Bots' widgets run in a sandbox of Telegram's that names no licence yet, so it is left out of a build unless asked for with
// ALKUGRAM_WIDGETS=1, and its files are not in this repository (scripts/sync-mac-widgets.sh).
let widgets = Context.environment["ALKUGRAM_WIDGETS"] == "1"
let widgetSettings: [SwiftSetting] = widgets ? [.define("BOT_WIDGETS")] : []

// Linux only. TDLib's JSON client is built into /build/tdlib/<arch> by scripts/linux/build-tdlib.sh,
// which also writes the tdjson.pc pkg-config file that CTDLib uses.
let package = Package(
    name: "AlkuGram",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "alkugram-cli", targets: ["alkugram-cli"]),
        .executable(name: "alkugram", targets: ["alkugram"]),
        .executable(name: "alkugram-plugin-host", targets: ["alkugram-plugin-host"]),
        .executable(name: "alkugram-notify-fake", targets: ["alkugram-notify-fake"]),
    ],
    dependencies: [
        .package(path: "third-party/Loom-linux"),
        .package(path: "third-party/LoomLinux"),
    ],
    targets: [
        .systemLibrary(name: "CTDLib", pkgConfig: "tdjson"),
        .target(name: "TDClient", dependencies: ["CTDLib"]),
        // libcrypto (TDLib already needs it) for the local passcode's scrypt.
        .systemLibrary(name: "CCrypto", pkgConfig: "libcrypto"),
        .target(name: "AlkuCore", dependencies: ["TDClient", "CCrypto"]),
        .target(name: "AlkuTheme", resources: [.copy("Palettes")]),
        // Formulas' glyphs (Formulas/MathFont.swift); Pango already needs the library.
        .systemLibrary(name: "CFreeType", pkgConfig: "freetype2"),
        // The media decoders (FFmpeg, rlottie, PulseAudio; scripts/linux/Dockerfile installs them).
        .target(name: "CAlkuMedia", linkerSettings: [
            .linkedLibrary("avformat"), .linkedLibrary("avcodec"), .linkedLibrary("avutil"), .linkedLibrary("swscale"),
            .linkedLibrary("swresample"), .linkedLibrary("rlottie"), .linkedLibrary("pulse-simple"), .linkedLibrary("pulse"),
            .linkedLibrary("z"),
        ]),
        // The profile header's glass drops and the music they move to (docs/design.md, Profiles): drawn by the CPU, so optimised
        // in debug builds too.
        .target(name: "CAlkuOrbit", cSettings: [.unsafeFlags(["-O2", "-ffp-contract=fast", "-fno-math-errno"])], linkerSettings: [.linkedLibrary("m")]),
        // Calls (branch mac5-calls): CAlkuCalls opens libalkucalls.so (scripts/linux/build-calls.sh) at run time.
        .target(name: "CAlkuCalls", linkerSettings: [.linkedLibrary("dl")]),
        // Mini apps (docs/bots.md): opens WebKitGTK at run time; GTK 4's headers come from the image.
        .systemLibrary(name: "CGtkFlags", pkgConfig: "gtk4"),
        .target(name: "CAlkuWeb", dependencies: ["CGtkFlags"], linkerSettings: [.linkedLibrary("dl")]),
        // A small window above the others (VideoPip+Host.swift): X11's part of it, looked up at run time.
        .target(name: "CAlkuDesktop", dependencies: ["CGtkFlags"], linkerSettings: [.linkedLibrary("dl")]),
        // Plugins (docs/plugins.md): each runs in alkugram-plugin-host, which opens JavaScriptCore at run time or runs pocketpy
        // (MIT, the Mac's copy: scripts/sync-mac-plugins.sh) and locks itself in.
        .target(name: "AlkuPluginKit"),
        .target(name: "CAlkuPlugins", linkerSettings: [.linkedLibrary("dl")]),
        .target(name: "CAlkuPocketPy", exclude: ["LICENSE", "SOURCES"], cSettings: [
            .define("PK_ENABLE_OS", to: "0"), .define("PK_ENABLE_WATCHDOG", to: "1"), .define("NDEBUG", to: "1"), .unsafeFlags(["-std=gnu11", "-w"]),
        ], linkerSettings: [.linkedLibrary("m")]),
        .executableTarget(name: "alkugram-plugin-host", dependencies: ["AlkuPluginKit", "CAlkuPlugins", "CAlkuPocketPy", "CCrypto"]),
        .target(name: "CAlkuFetch", linkerSettings: [.linkedLibrary("dl")]), // their requests: the system's libcurl, at run time
        // AlkuGram's own service (docs/alkugram-service.md): Argon2id, raw deflate, the crash handler.
        .target(name: "CAlkuCloud", exclude: ["argon2/LICENSE", "argon2/SOURCES"], cSettings: [.define("ARGON2_NO_THREADS"), .headerSearchPath("argon2")],
                linkerSettings: [.linkedLibrary("z")]),
        .target(name: "AlkuPlugins", dependencies: ["AlkuPluginKit", "AlkuCore", "TDClient", "CAlkuFetch", "CCrypto"]),
        // MCP for AI tools (docs/mcp.md): the stdio server, the socket between it and the running app, the tools.
        .target(name: "AlkuMCP", dependencies: ["AlkuLoom", "AlkuCore", "TDClient"]),
        .target(name: "AlkuCalls", dependencies: ["AlkuCore", "TDClient", "CAlkuCalls"]),
        .target(name: "AlkuLoom", dependencies: [
            "AlkuCore", "AlkuTheme", "AlkuCalls", "TDClient", "CAlkuMedia", "CAlkuOrbit", "CAlkuFetch", "CAlkuCloud", "CCrypto", "CFreeType",
            .product(name: "LoomCore", package: "Loom-linux"),
            .product(name: "LoomCompiler", package: "Loom-linux"),
            .product(name: "LoomUI", package: "Loom-linux"),
            .product(name: "LoomPlatform", package: "Loom-linux"),
            .product(name: "LoomLinux", package: "LoomLinux"),
        ] + (widgets ? ["CWidgetSandbox"] : []),
           resources: [.copy("Mac"), .copy("Icons"), .copy("Linux"), .copy("Math"), .copy("Skins")] + (widgets ? [.copy("WidgetBundles")] : []), swiftSettings: widgetSettings),
        // Desktop integration (branch mac4-desktop): notifications and the launcher badge over D-Bus (GIO's GDBus,
        // part of GLib, which GTK already needs).
        .systemLibrary(name: "CGio", pkgConfig: "gio-2.0"),
        .target(name: "AlkuDesktop", dependencies: ["AlkuCore", "TDClient", "CGio"]),
        .executableTarget(name: "alkugram-notify-fake", dependencies: ["AlkuDesktop"]),
        .executableTarget(name: "alkugram", dependencies: [
            "AlkuLoom", "AlkuCore", "AlkuTheme", "AlkuCalls", "TDClient", "AlkuDesktop", "CAlkuWeb", "CAlkuDesktop", "AlkuPlugins", "AlkuPluginKit", "AlkuMCP",
            .product(name: "LoomCore", package: "Loom-linux"),
            .product(name: "LoomUI", package: "Loom-linux"),
            .product(name: "LoomUILinux", package: "Loom-linux"),
            .product(name: "LoomPlatform", package: "Loom-linux"),
            .product(name: "LoomLinuxGtk", package: "LoomLinux"), // the clipboard, for Copy Text
        ]),
        .executableTarget(name: "alkugram-cli", dependencies: ["AlkuCore", "AlkuDesktop", "TDClient"]),
        .testTarget(name: "AlkuCoreTests", dependencies: ["AlkuCore", "TDClient"]),
        .testTarget(name: "AlkuCallsTests", dependencies: ["AlkuCalls", "TDClient"]),
        .testTarget(name: "AlkuPluginsTests", dependencies: ["AlkuPlugins", "AlkuPluginKit", "AlkuCore", "TDClient", "alkugram-plugin-host"]),
        .testTarget(name: "AlkuMCPTests", dependencies: ["AlkuMCP", "AlkuLoom", "AlkuCore", "TDClient"]),
        .testTarget(name: "AlkuThemeTests", dependencies: ["AlkuTheme"]),
        .testTarget(name: "AlkuLoomTests", dependencies: ["AlkuLoom", "AlkuCalls", "AlkuTheme", "TDClient", "CAlkuCloud", "CAlkuOrbit"], swiftSettings: widgetSettings),
        .testTarget(name: "AlkuDesktopTests", dependencies: ["AlkuDesktop", "AlkuCore", "TDClient"]),
    ],
    swiftLanguageModes: [.v5]
)

// Bots' widgets (docs/widgets.md): the Mac's sandbox and the QuickJS (MIT) it runs a widget's script in (scripts/sync-mac-widgets.sh).
if widgets {
    package.targets.append(.target(name: "CWidgetSandbox", exclude: ["SOURCES", "THIRD_PARTY_NOTICES.md", "quickjs/LICENSE"], cSettings: [
        .define("QUICKJS_NG_BUILD"), .define("_GNU_SOURCE"), .headerSearchPath("quickjs"), .headerSearchPath("shim"),
        .unsafeFlags(["-std=gnu11", "-O2", "-fno-strict-aliasing", "-w"]),
    ], cxxSettings: [
        .headerSearchPath("core"), .headerSearchPath("quickjs"), .headerSearchPath("shim"), .unsafeFlags(["-std=c++20", "-O2", "-w"]),
    ], linkerSettings: [.linkedLibrary("m"), .linkedLibrary("pthread")]))
}
