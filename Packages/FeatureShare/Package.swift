// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FeatureShare",
    platforms: [.iOS(.v18), .macOS(.v15), .macCatalyst(.v18)],
    products: [.library(name: "FeatureShare", targets: ["FeatureShare"])],
    dependencies: [
        .package(path: "../CirclesCore"),
        .package(path: "../CirclesExport"),
        .package(path: "../CirclesModel"),
        .package(path: "../CirclesPlatform"),
    ],
    targets: [
        .target(name: "FeatureShare", dependencies: ["CirclesCore", "CirclesExport", "CirclesModel", "CirclesPlatform"]),
    ],
    swiftLanguageModes: [.v5]
)
