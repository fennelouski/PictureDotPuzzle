// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CirclesSound",
    platforms: [.iOS(.v18), .macOS(.v15), .macCatalyst(.v18)],
    products: [.library(name: "CirclesSound", targets: ["CirclesSound"])],
    targets: [
        .target(name: "CirclesSound"),
        .testTarget(name: "CirclesSoundTests", dependencies: ["CirclesSound"]),
    ],
    swiftLanguageModes: [.v5]
)
