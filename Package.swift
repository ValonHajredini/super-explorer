// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SuperExplorer",
    platforms: [.macOS(.v26)],
    products: [
        .executable(name: "SuperExplorer", targets: ["SuperExplorer"]),
        .library(name: "SuperExplorerCore", targets: ["SuperExplorerCore"]),
        .library(name: "E2EKit", targets: ["E2EKit"]),
    ],
    targets: [
        // Pure logic: Foundation only (no AppKit / SwiftUI). Models, sorting, formatting, paths, packages,
        // settings. Everything here is `Sendable` and unit-tested by `CoreTests`.
        .target(name: "SuperExplorerCore"),

        // The app. Default actor isolation is `MainActor` (SE-0466): everything is main-actor unless a type
        // or function says `nonisolated` / `@concurrent` (FSEvents callbacks, the socket server, directory IO).
        .executableTarget(
            name: "SuperExplorer",
            dependencies: ["SuperExplorerCore"],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),

        // The e2e test client (spawns the app, talks to its in-process test driver over a Unix socket).
        // Knows nothing about the app module: the wire protocol is JSON lines (see CLAUDE.md).
        .target(name: "E2EKit"),

        .testTarget(name: "CoreTests", dependencies: ["SuperExplorerCore"]),
        .testTarget(name: "E2ETests", dependencies: ["E2EKit"]),
    ]
)
