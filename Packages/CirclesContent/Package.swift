// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CirclesContent",
    platforms: [.iOS(.v18), .macOS(.v15), .macCatalyst(.v18)],
    products: [.library(name: "CirclesContent", targets: ["CirclesContent"])],
    targets: [
        .target(name: "CirclesContent"),
        .testTarget(name: "CirclesContentTests", dependencies: ["CirclesContent"]),
    ],
    swiftLanguageModes: [.v5]
)
