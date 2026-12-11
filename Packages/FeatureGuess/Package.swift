// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "FeatureGuess",
    platforms: [.iOS(.v18), .macOS(.v15), .macCatalyst(.v18)],
    products: [.library(name: "FeatureGuess", targets: ["FeatureGuess"])],
    dependencies: [
        .package(path: "../CirclesCore"),
        .package(path: "../CirclesCanvas"),
        .package(path: "../CirclesContent"),
        .package(path: "../CirclesModel"),
        .package(path: "../CirclesPlatform"),
        .package(path: "../CirclesSound"),
    ],
    targets: [
        .target(name: "FeatureGuess",
                dependencies: ["CirclesCore", "CirclesCanvas", "CirclesContent", "CirclesModel", "CirclesPlatform", "CirclesSound"]),
        .testTarget(name: "FeatureGuessTests", dependencies: ["FeatureGuess"]),
    ],
    swiftLanguageModes: [.v5]
)
