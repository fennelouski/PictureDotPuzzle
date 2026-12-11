// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FeatureHome",
    platforms: [.iOS(.v18), .macOS(.v15), .macCatalyst(.v18)],
    products: [.library(name: "FeatureHome", targets: ["FeatureHome"])],
    dependencies: [
        .package(path: "../CirclesCore"),
        .package(path: "../CirclesContent"),
        .package(path: "../CirclesModel"),
        .package(path: "../CirclesPlatform"),
    ],
    targets: [
        .target(name: "FeatureHome", dependencies: ["CirclesCore", "CirclesContent", "CirclesModel", "CirclesPlatform"]),
        .testTarget(name: "FeatureHomeTests", dependencies: ["FeatureHome"]),
    ],
    swiftLanguageModes: [.v5]
)
