// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SuperExplorer",
    platforms: [.macOS(.v15)],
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
            swiftSettings: [.defaultIsolation(MainActor.self)],
            // minos 15.0 (the app runs on macOS 15) but sdk 26.0: SwiftPM would stamp the deployment target as the SDK version too, and a
            // binary linked against an old SDK runs on macOS 26+ in compatibility mode — no Liquid Glass. 26.0 is exactly what the app
            // was stamped (and tested) with before macOS 15 support; a higher number switches macOS 27's AppKit/SwiftUI to behaviours
            // nothing here was built for (NSBrowser selection, SwiftUI accessibility recursion). The linker takes the last -platform_version.
            linkerSettings: [.unsafeFlags(["-Xlinker", "-platform_version", "-Xlinker", "macos", "-Xlinker", "15.0", "-Xlinker", "26.0"])]
        ),

        // NB3b: "Super Drop", the login item inside the app that keeps this computer reachable while Super Explorer is closed (a menu bar icon,
        // notifications, the same identity and the same receiving code as the app). It links Core only; the app embeds it in
        // Contents/Library/LoginItems/ (make app). Same default isolation and the same SDK stamp as the app.
        .executableTarget(
            name: "SuperDropHelper",
            dependencies: ["SuperExplorerCore"],
            swiftSettings: [.defaultIsolation(MainActor.self)],
            linkerSettings: [.unsafeFlags(["-Xlinker", "-platform_version", "-Xlinker", "macos", "-Xlinker", "15.0", "-Xlinker", "26.0"])]
        ),

        // The e2e test client (spawns the app, talks to its in-process test driver over a Unix socket).
        // Knows nothing about the app module: the wire protocol is JSON lines (see CLAUDE.md).
        .target(name: "E2EKit"),

        .testTarget(name: "CoreTests", dependencies: ["SuperExplorerCore"]),
        .testTarget(name: "E2ETests", dependencies: ["E2EKit"]),
    ]
)
