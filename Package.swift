// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "GaiaSDK",
    platforms: [.iOS("18.6"), .macOS(.v14)],
    products: [
        .library(name: "GaiaSDK", targets: ["GaiaSDK"]),
        .library(name: "GaiaCodeReview", targets: ["GaiaCodeReview"])
    ],
    targets: [
        .target(name: "GaiaSDK"),
        .target(name: "GaiaCodeReview", dependencies: ["GaiaSDK"]),
        .testTarget(name: "GaiaSDKTests", dependencies: ["GaiaSDK"]),
        .testTarget(name: "GaiaCodeReviewTests", dependencies: ["GaiaCodeReview", "GaiaSDK"])
    ]
)
