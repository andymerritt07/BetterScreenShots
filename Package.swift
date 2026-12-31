// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "BetterScreenShots",
    platforms: [.macOS(.v26)],
    targets: [
        // Pure image logic: no windows, no app state. Safe to call from any thread.
        .target(name: "ShotCore"),
        .executableTarget(
            name: "BetterScreenShots",
            dependencies: ["ShotCore"],
            swiftSettings: [
                .defaultIsolation(MainActor.self),
                .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
                .enableUpcomingFeature("InferIsolatedConformances"),
            ]
        ),
        .testTarget(name: "ShotCoreTests", dependencies: ["ShotCore"]),
    ]
)
