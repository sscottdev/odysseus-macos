// swift-tools-version: 6.2
import PackageDescription

// Native macOS app. Built as a plain executable; scripts/macos/build-app.sh
// wraps it in Odysseus.app with the bundled Python runtime.
let package = Package(
    name: "OdysseusMac",
    platforms: [.macOS(.v26)],
    dependencies: [.package(path: "../swift/OdysseusKit")],
    targets: [
        .executableTarget(name: "Odysseus", dependencies: ["OdysseusKit"]),
        .testTarget(name: "OdysseusTests", dependencies: ["Odysseus"]),
    ]
)
