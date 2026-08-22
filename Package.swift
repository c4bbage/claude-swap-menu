// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "claude-swap-menu",
    platforms: [
        .macOS(.v13),
    ],
    targets: [
        .executableTarget(
            name: "claude-swap-menu",
            sources: [
                "AccountCredentials",
                "UsageService",
                "AppScheduler",
                "MenuUI",
                "App",
            ]
        ),
        .testTarget(
            name: "CoreTests",
            dependencies: ["claude-swap-menu"]
        ),
    ]
)
