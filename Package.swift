// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "GaiaSDK",
    platforms: [.iOS("18.6"), .macOS(.v14)],
    products: [.library(name: "GaiaSDK", targets: ["GaiaSDK"])],
    targets: [
        .target(name: "GaiaSDK"),
        .testTarget(name: "GaiaSDKTests", dependencies: ["GaiaSDK"])
    ]
)
