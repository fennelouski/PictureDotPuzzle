// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CirclesModel",
    platforms: [.iOS(.v18), .macOS(.v15), .macCatalyst(.v18)],
    products: [.library(name: "CirclesModel", targets: ["CirclesModel"])],
    dependencies: [
        .package(path: "../CirclesCore"),
        .package(path: "../CirclesMedia"),
        .package(path: "../CirclesContent"),
        .package(path: "../CirclesInbox"),
    ],
    targets: [
        .target(name: "CirclesModel", dependencies: ["CirclesCore", "CirclesMedia", "CirclesContent", "CirclesInbox"]),
        .testTarget(name: "CirclesModelTests", dependencies: ["CirclesModel", "CirclesInbox"]),
    ],
    swiftLanguageModes: [.v5]
)
