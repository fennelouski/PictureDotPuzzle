// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CirclesCanvas",
    platforms: [.iOS(.v18), .macOS(.v15), .macCatalyst(.v18)],
    products: [.library(name: "CirclesCanvas", targets: ["CirclesCanvas"])],
    dependencies: [.package(path: "../CirclesCore"), .package(path: "../CirclesRender")],
    targets: [
        .target(name: "CirclesCanvas", dependencies: ["CirclesCore", "CirclesRender"]),
        .testTarget(name: "CirclesCanvasTests", dependencies: ["CirclesCanvas"]),
    ],
    swiftLanguageModes: [.v5]
)
