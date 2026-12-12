// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "LockKeeper",
    platforms: [
        // SettingsView uses NSHostingView.sizingOptions (macOS 13+).
        .macOS(.v13)
    ],
    targets: [
        .executableTarget(name: "LockKeeper", path: "Sources"),
        .testTarget(name: "LockKeeperTests",
                    dependencies: ["LockKeeper"],
                    path: "Tests/LockKeeperTests"),
    ]
)
