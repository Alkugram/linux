// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "LoomLinux",
    products: [
        .library(name: "LoomLinux", targets: ["LoomLinux"]),
        .library(name: "LoomLinuxGtk", targets: ["LoomLinuxGtk"]),
    ],
    targets: [
        .systemLibrary(name: "CPango", pkgConfig: "pangocairo", providers: [.apt(["libpango1.0-dev", "libcairo2-dev"])]),
        .systemLibrary(name: "CPixbuf", pkgConfig: "gdk-pixbuf-2.0", providers: [.apt(["libgdk-pixbuf-2.0-dev"])]),
        .systemLibrary(name: "CGtk", pkgConfig: "gtk4", providers: [.apt(["libgtk-4-dev"])]),
        .target(name: "LoomLinux", dependencies: ["CPango", "CPixbuf"]),
        .target(name: "LoomLinuxGtk", dependencies: ["LoomLinux", "CGtk", "CPango"]),
    ]
)
