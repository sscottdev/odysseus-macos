// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "OdysseusKit",
    platforms: [.macOS(.v26), .iOS(.v26)],
    products: [
        .library(name: "OdysseusKit", targets: ["OdysseusKit"]),
    ],
    targets: [
        .target(name: "OdysseusKit"),
        .testTarget(name: "OdysseusKitTests", dependencies: ["OdysseusKit"]),
    ]
)
