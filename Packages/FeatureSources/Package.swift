// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FeatureSources",
    platforms: [.iOS(.v18), .macOS(.v15), .macCatalyst(.v18)],
    products: [.library(name: "FeatureSources", targets: ["FeatureSources"])],
    dependencies: [
        .package(path: "../CirclesCore"),
        .package(path: "../CirclesRender"),
        .package(path: "../CirclesCanvas"),
        .package(path: "../CirclesCamera"),
        .package(path: "../CirclesContent"),
        .package(path: "../CirclesMedia"),
        .package(path: "../CirclesModel"),
        .package(path: "../CirclesPlatform"),
    ],
    targets: [
        .target(name: "FeatureSources", dependencies: [
            "CirclesCore", "CirclesRender", "CirclesCanvas", "CirclesCamera",
            "CirclesContent", "CirclesMedia", "CirclesModel", "CirclesPlatform",
        ]),
    ],
    swiftLanguageModes: [.v5]
)
