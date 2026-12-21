// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "FreeJump",
    defaultLocalization: "en",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "FreeJump", targets: ["FreeJumpApp"]),
        .executable(name: "FreeJumpMCP", targets: ["FreeJumpMCP"]),
        .executable(name: "FreeJumpFixture", targets: ["FreeJumpFixture"])
    ],
    targets: [
        .target(
            name: "FreeJumpCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .executableTarget(
            name: "FreeJumpApp",
            dependencies: ["FreeJumpCore"],
            resources: [.process("Resources")]
        ),
        .executableTarget(name: "FreeJumpMCP", dependencies: ["FreeJumpCore"]),
        .executableTarget(name: "FreeJumpFixture"),
        .testTarget(name: "FreeJumpCoreTests", dependencies: ["FreeJumpCore"])
    ]
)
