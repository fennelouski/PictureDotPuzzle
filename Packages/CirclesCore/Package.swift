// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CirclesCore",
    platforms: [.iOS(.v18), .macOS(.v15), .macCatalyst(.v18)],
    products: [.library(name: "CirclesCore", targets: ["CirclesCore"])],
    targets: [
        .target(name: "CirclesCore"),
        .testTarget(name: "CirclesCoreTests", dependencies: ["CirclesCore"]),
    ],
    swiftLanguageModes: [.v5]
)
