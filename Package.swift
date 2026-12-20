// swift-tools-version: 5.10
import PackageDescription
let package = Package(
    name: "FreeJump",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "FreeJump", targets: ["FreeJumpApp"]),
        .executable(name: "FreeJumpFixture", targets: ["FreeJumpFixture"])
    ],
    targets: [
        .target(name: "FreeJumpCore"),
        .executableTarget(name: "FreeJumpApp", dependencies: ["FreeJumpCore"]),
        .executableTarget(name: "FreeJumpFixture"),
        .testTarget(name: "FreeJumpCoreTests", dependencies: ["FreeJumpCore"])
    ]
)
