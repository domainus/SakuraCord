// swift-tools-version: 6.4
import PackageDescription

// What the iPhone and iPad app is built on besides its own sources, which project.yml
// compiles: Xcode always optimises a package module as one unit on one core, and the
// app is far too large for that. Sources/AppKit implements the AppKit surface the app
// uses on top of UIKit, as a module named AppKitShim so that dependencies'
// `canImport(AppKit)` stays false.
let package = Package(
    name: "SakuraCordPad",
    platforms: [.iOS(.v27)],
    products: [
        .library(name: "AppKitShim", targets: ["AppKitShim"]),
        .library(name: "SakuraCordBroadcast", targets: ["SakuraCordBroadcast"])
    ],
    dependencies: [
        .package(path: "../Packages/MediaPipeline")
    ],
    targets: [
        .target(
            name: "AppKitShim",
            path: "Sources/AppKit",
            swiftSettings: [.enableUpcomingFeature("StrictConcurrency"), .defaultIsolation(MainActor.self)]
        ),
        .target(
            name: "SakuraCordBroadcast",
            dependencies: ["MediaPipeline"],
            path: "Sources/SakuraCordBroadcast",
            swiftSettings: [.interoperabilityMode(.Cxx)],
            // iPadOS instantiates SampleHandler by name, so no symbol pulls it from the archive.
            linkerSettings: [.unsafeFlags(["-Xlinker", "-ObjC"])]
        )
    ]
)
