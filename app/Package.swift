// swift-tools-version: 5.10
import PackageDescription

// The AppKit shell. Depends on the engine package by path. The SeekShell library
// needs only the frozen SeekAPI product (docs/ARCHITECTURE.md §2), so tests drive
// it against a fixture; the Seek executable (main.swift alone) links SeekCore and
// hands the shell the real Engine.
let package = Package(
    name: "Seek",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(path: "../core")
    ],
    targets: [
        .target(
            name: "SeekShell",
            dependencies: [.product(name: "SeekAPI", package: "core")]
        ),
        .executableTarget(
            name: "Seek",
            dependencies: [
                "SeekShell", .product(name: "SeekAPI", package: "core"), .product(name: "SeekCore", package: "core"),
            ]
        ),
        // Shared offscreen-test helpers (render to files, read pixels); imports XCTest.
        .target(name: "SeekShellTestSupport", dependencies: ["SeekShell"], path: "Tests/SeekShellTestSupport"),
        .testTarget(
            name: "SeekShellTests",
            dependencies: ["SeekShell", "SeekShellTestSupport", .product(name: "SeekAPI", package: "core")]
        ),
    ]
)
