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
    dependencies: [
        // The terminal pane's emulator (TM1): escape sequences, scrollback, drawing and input methods — a VT emulator is not
        // worth writing. SwiftTerm 1.21.0 (MIT), vendored: see Vendor/SwiftTerm/Package.swift for why.
        .package(path: "Vendor/SwiftTerm")
    ],
    targets: [
        // Pure logic: Foundation only (no AppKit / SwiftUI). Models, sorting, formatting, paths, packages,
        // settings. Everything here is `Sendable` and unit-tested by `CoreTests`.
        // Optimised even in a debug build: it is pure data-crunching (listing, sorting, folding names) that a 100,000-file
        // folder runs through, and an unoptimised build of it is ~2× slower — the app a developer runs is a debug build.
        .target(name: "SuperExplorerCore", swiftSettings: [.unsafeFlags(["-O"], .when(configuration: .debug))]),

        // The app. Default actor isolation is `MainActor` (SE-0466): everything is main-actor unless a type
        // or function says `nonisolated` / `@concurrent` (FSEvents callbacks, the socket server, directory IO).
        .executableTarget(
            name: "SuperExplorer",
            dependencies: ["SuperExplorerCore", .product(name: "SwiftTerm", package: "SwiftTerm")],
            swiftSettings: [.defaultIsolation(MainActor.self)]
        ),

        // The e2e test client (spawns the app, talks to its in-process test driver over a Unix socket).
        // Knows nothing about the app module: the wire protocol is JSON lines (see CLAUDE.md).
        .target(name: "E2EKit"),

        .testTarget(name: "CoreTests", dependencies: ["SuperExplorerCore"]),
        .testTarget(name: "E2ETests", dependencies: ["E2EKit"]),
    ]
)
