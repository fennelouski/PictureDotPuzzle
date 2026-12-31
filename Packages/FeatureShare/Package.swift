// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FeatureShare",
    platforms: [.iOS(.v18), .macOS(.v15), .macCatalyst(.v18)],
    products: [.library(name: "FeatureShare", targets: ["FeatureShare"])],
    dependencies: [
        .package(path: "../CirclesCore"),
        .package(path: "../CirclesExport"),
        .package(path: "../CirclesMedia"),
        .package(path: "../CirclesModel"),
        .package(path: "../CirclesPlatform"),
    ],
    targets: [
        .target(name: "FeatureShare", dependencies: ["CirclesCore", "CirclesExport", "CirclesModel", "CirclesPlatform"]),
        .testTarget(name: "FeatureShareTests", dependencies: [
            "FeatureShare", "CirclesCore", "CirclesExport", "CirclesMedia", "CirclesModel",
        ]),
    ],
    swiftLanguageModes: [.v5]
)
