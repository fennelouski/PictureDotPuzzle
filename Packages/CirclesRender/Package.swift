// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CirclesRender",
    platforms: [.iOS(.v18), .macOS(.v15), .macCatalyst(.v18)],
    products: [.library(name: "CirclesRender", targets: ["CirclesRender"])],
    dependencies: [.package(path: "../CirclesCore")],
    targets: [
        .target(name: "CirclesRender", dependencies: ["CirclesCore"]),
        .testTarget(name: "CirclesRenderTests", dependencies: ["CirclesRender"]),
    ],
    swiftLanguageModes: [.v5]
)
