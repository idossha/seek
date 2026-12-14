// swift-tools-version: 5.10
import PackageDescription

// The engine. No AppKit anywhere in this package (docs/ARCHITECTURE.md §2);
// the AppKit shell is the sibling package in ../app.
let package = Package(
    name: "SeekCore",
    platforms: [.macOS(.v14)],
    products: [
        // Frozen value types and the SearchEngine protocol (§4, §14).
        .library(name: "SeekAPI", targets: ["SeekAPI"]),
        // Matcher, index, watcher, app catalog, frecency, config, Engine.
        .library(name: "SeekCore", targets: ["SeekCore"]),
        // Headless driver: query, index, bench, doctor (§9).
        .executable(name: "seek-cli", targets: ["seek-cli"]),
    ],
    targets: [
        .target(name: "SeekAPI"),
        .target(name: "SeekCore", dependencies: ["SeekAPI"]),
        .executableTarget(name: "seek-cli", dependencies: ["SeekCore"]),
        // Shared fixtures for every core test target (docs/TESTING.md): temp trees, the
        // fixed clock, seeded generators, the evaluation corpus. Not a product.
        .target(name: "SeekTestSupport", dependencies: ["SeekCore"], path: "Tests/SeekTestSupport"),
        // Split by cost (docs/TESTING.md "Layers"): the fast loop is SeekAPITests + SeekCoreTests
        // (pure unit, property, relevance, robustness); the rest walk disks, run FSEvents or
        // launch the built CLI.
        .testTarget(name: "SeekAPITests", dependencies: ["SeekAPI"]),
        .testTarget(name: "SeekCoreTests", dependencies: ["SeekCore", "SeekTestSupport"]),
        .testTarget(name: "SeekCoreIntegrationTests", dependencies: ["SeekCore", "SeekTestSupport"]),
        .testTarget(name: "SeekCLITests", dependencies: ["seek-cli", "SeekCore", "SeekTestSupport"]),
    ]
)
