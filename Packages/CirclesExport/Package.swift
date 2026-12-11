// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CirclesExport",
    platforms: [.iOS(.v18), .macOS(.v15), .macCatalyst(.v18)],
    products: [.library(name: "CirclesExport", targets: ["CirclesExport"])],
    dependencies: [
        .package(path: "../CirclesCore"),
        .package(path: "../CirclesRender"),
        .package(path: "../CirclesSound"),
    ],
    targets: [
        .target(name: "CirclesExport", dependencies: ["CirclesCore", "CirclesRender", "CirclesSound"]),
        .testTarget(name: "CirclesExportTests", dependencies: ["CirclesExport"]),
    ],
    swiftLanguageModes: [.v5]
)
