// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "CirclesCamera",
    platforms: [.iOS(.v18), .macOS(.v15), .macCatalyst(.v18)],
    products: [
        .library(name: "CirclesCamera", targets: ["CirclesCamera"]),
    ],
    targets: [
        .target(name: "CirclesCamera"),
        .testTarget(name: "CirclesCameraTests", dependencies: ["CirclesCamera"]),
    ],
    swiftLanguageModes: [.v5]
)
