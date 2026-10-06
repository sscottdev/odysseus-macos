// swift-tools-version: 6.2
import PackageDescription

// Native macOS app. Built as a plain executable; scripts/macos/build-app.sh
// wraps it in Odysseus.app with the bundled Python runtime.
let package = Package(
    name: "OdysseusMac",
    platforms: [.macOS(.v26)],
    dependencies: [
        .package(path: "../swift/OdysseusKit"),
        // Updates. Pinned exactly: bump deliberately, with the release notes read.
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.0"),
    ],
    targets: [
        .executableTarget(name: "Odysseus", dependencies: [
            "OdysseusKit",
            .product(name: "Sparkle", package: "Sparkle"),
        ]),
        .testTarget(name: "OdysseusTests", dependencies: ["Odysseus"]),
    ]
)
