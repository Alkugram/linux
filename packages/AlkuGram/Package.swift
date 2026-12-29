// swift-tools-version:5.9
import PackageDescription

// What AlkuGram adds to Telegram. AlkuGramBase needs neither the engine nor a platform's frameworks, only where settings are saved.
let package = Package(
    name: "AlkuGram",
    platforms: [.macOS(.v10_13)],
    products: [
        .library(name: "AlkuGramBase", targets: ["AlkuGramBase"]),
        .library(name: "AlkuGramServices", targets: ["AlkuGramServices"]),
        .library(name: "AlkuGramPocketPy", targets: ["AlkuGramPocketPy"]),
    ],
    dependencies: [
        .package(name: "BoundedInflate", path: "../BoundedInflate"),
        .package(name: "PlatformServices", path: "../PlatformServices"),
        .package(name: "TelegramRust", path: "../TelegramRust"),
    ],
    targets: [
        // pocketpy v2.2.0 (MIT), the release amalgamation, plus AlkuGram's bridge (alkupy.c), as on iOS: runs exteraGram-style
        // `.plugin` files. No `os` module; a watchdog stops a plugin that loops forever.
        .target(name: "AlkuGramPocketPy", exclude: ["LICENSE"], cSettings: [
            .define("PK_ENABLE_OS", to: "0"), .define("PK_ENABLE_WATCHDOG", to: "1"), .define("NDEBUG", to: "1"), .unsafeFlags(["-std=gnu11", "-w"]),
        ], linkerSettings: [.linkedLibrary("m", .when(platforms: [.linux]))]),
        .target(name: "AlkuGramBase", dependencies: ["AlkuGramPocketPy", .product(name: "PlatformServices", package: "PlatformServices")]),
        .target(name: "AlkuGramServices", dependencies: ["AlkuGramBase", .product(name: "BoundedInflate", package: "BoundedInflate"), .product(name: "ContentDigest", package: "BoundedInflate"), .product(name: "PlatformServices", package: "PlatformServices"), .product(name: "TelegramRust", package: "TelegramRust")]),
        .testTarget(name: "AlkuGramBaseTests", dependencies: ["AlkuGramBase"]),
        .testTarget(name: "AlkuGramServicesTests", dependencies: ["AlkuGramBase", "AlkuGramServices", .product(name: "ContentDigest", package: "BoundedInflate"), .product(name: "PlatformServices", package: "PlatformServices")], resources: [.copy("hidden-mac.json")]),
    ]
)
