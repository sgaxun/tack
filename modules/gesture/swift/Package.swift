// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Gesture",
    platforms: [.macOS(.v14)],
    products: [.library(name: "Gesture", type: .dynamic, targets: ["Gesture"])],
    dependencies: [],
    targets: [
        .target(name: "Gesture"),
        .testTarget(name: "GestureTests", dependencies: ["Gesture"]),
    ],
    swiftLanguageModes: [.v5]
)
