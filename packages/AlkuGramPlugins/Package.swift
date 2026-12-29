// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "AlkuGramPlugins",
    platforms: [.macOS(.v10_13)],
    products: [
        .library(name: "AlkuGramPlugins", targets: ["AlkuGramPlugins"]),
        .library(name: "AlkuPluginKit", targets: ["AlkuPluginKit"]),
        .library(name: "AlkuGramMCP", targets: ["AlkuGramMCP"]),
        .executable(name: "alkugram-plugin-host", targets: ["alkugram-plugin-host"]),
    ],
    dependencies: [
        .package(name: "AlkuGram", path: "../AlkuGram"),
        .package(name: "BoundedInflate", path: "../BoundedInflate"),
        .package(name: "Loom", path: "../Loom"),
        .package(name: "LoomTelegramAPI", path: "../LoomTelegramAPI"),
        .package(name: "PlatformServices", path: "../PlatformServices"),
    ],
    targets: [
        .target(name: "AlkuPluginKit"),
        .target(name: "CAlkuPlugins", linkerSettings: [.linkedLibrary("dl")]),
        .target(name: "CAlkuFetch", linkerSettings: [.linkedLibrary("dl")]),
        .executableTarget(name: "alkugram-plugin-host", dependencies: [
            "AlkuPluginKit", "CAlkuPlugins", .product(name: "AlkuGramBase", package: "AlkuGram"), .product(name: "AlkuGramPocketPy", package: "AlkuGram"), .product(name: "ContentDigest", package: "BoundedInflate"),
        ]),
        .target(name: "AlkuGramPlugins", dependencies: ["AlkuPluginKit", "CAlkuFetch", .product(name: "ContentDigest", package: "BoundedInflate"), .product(name: "PlatformServices", package: "PlatformServices")]),
        .target(name: "AlkuGramMCP", dependencies: [.product(name: "AlkuGramBase", package: "AlkuGram"), .product(name: "LoomCore", package: "Loom"), .product(name: "LoomTelegramAPI", package: "LoomTelegramAPI")]),
        .testTarget(name: "AlkuGramPluginsTests", dependencies: ["AlkuGramPlugins", "AlkuPluginKit", "alkugram-plugin-host"]),
        .testTarget(name: "AlkuGramMCPTests", dependencies: ["AlkuGramMCP", .product(name: "LoomCore", package: "Loom"), .product(name: "LoomTelegramAPI", package: "LoomTelegramAPI")]),
    ]
)
