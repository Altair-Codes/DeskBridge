// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "DeskBridgeCore",
    platforms: [.macOS(.v15)],
    products: [
        .library(name: "DeskBridgeCore", targets: ["DeskBridgeCore"])
    ],
    targets: [
        .target(name: "DeskBridgeCore", path: "DeskBridge/Core"),
        .testTarget(name: "DeskBridgeCoreTests", dependencies: ["DeskBridgeCore"], path: "DeskBridgeTests")
    ]
)
