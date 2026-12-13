// swift-tools-version:6.0
//
// SwiftTerm 1.21.0 (MIT), vendored for the terminal pane (TM1). Why, what differs from upstream and how to go back: VENDORED.md.

import PackageDescription

let package = Package(
    name: "SwiftTerm",
    platforms: [.macOS(.v11)],
    products: [.library(name: "SwiftTerm", targets: ["SwiftTerm"])],
    targets: [.target(name: "SwiftTerm", exclude: ["Apple/Metal/Shaders.metal"])],
    swiftLanguageModes: [.v5]
)
