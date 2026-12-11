// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CirclesPlatform",
    platforms: [.iOS(.v18), .macOS(.v15), .macCatalyst(.v18)],
    products: [
        .library(name: "CirclesPlatform", targets: ["CirclesPlatform"]),
    ],
    targets: [
        .target(name: "CirclesPlatform"),
        .testTarget(name: "CirclesPlatformTests", dependencies: ["CirclesPlatform"]),
    ],
    swiftLanguageModes: [.v5]
)
