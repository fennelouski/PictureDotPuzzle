// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CirclesInbox",
    platforms: [.iOS(.v18), .macOS(.v15), .macCatalyst(.v18)],
    products: [.library(name: "CirclesInbox", targets: ["CirclesInbox"])],
    targets: [
        .target(name: "CirclesInbox"),
        .testTarget(name: "CirclesInboxTests", dependencies: ["CirclesInbox"]),
    ],
    swiftLanguageModes: [.v5]
)
