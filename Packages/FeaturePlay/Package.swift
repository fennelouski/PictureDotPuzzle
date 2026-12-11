// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FeaturePlay",
    platforms: [.iOS(.v18), .macOS(.v15), .macCatalyst(.v18)],
    products: [.library(name: "FeaturePlay", targets: ["FeaturePlay"])],
    dependencies: [
        .package(path: "../CirclesCore"),
        .package(path: "../CirclesRender"),
        .package(path: "../CirclesCanvas"),
        .package(path: "../CirclesMedia"),
        .package(path: "../CirclesModel"),
        .package(path: "../CirclesPlatform"),
        .package(path: "../CirclesSound"),
    ],
    targets: [
        .target(name: "FeaturePlay", dependencies: [
            "CirclesCore", "CirclesRender", "CirclesCanvas", "CirclesMedia", "CirclesModel", "CirclesPlatform", "CirclesSound",
        ]),
    ],
    swiftLanguageModes: [.v5]
)
