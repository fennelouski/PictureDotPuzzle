// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CirclesMedia",
    platforms: [.iOS(.v18), .macOS(.v15), .macCatalyst(.v18)],
    products: [.library(name: "CirclesMedia", targets: ["CirclesMedia"])],
    targets: [
        .target(name: "CirclesMedia"),
        .testTarget(name: "CirclesMediaTests", dependencies: ["CirclesMedia"]),
    ],
    swiftLanguageModes: [.v5]
)
