// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "AIPulse",
    platforms: [
        .macOS(.v14)
    ],
    targets: [
        .target(
            name: "AIPulseCore",
            path: "Sources/AIPulseCore"
        ),
        .executableTarget(
            name: "AIPulse",
            dependencies: ["AIPulseCore"],
            swiftSettings: [
                .unsafeFlags(["-parse-as-library"])
            ]
        ),
        .testTarget(
            name: "AIPulseCoreTests",
            dependencies: ["AIPulseCore"],
            path: "Tests/AIPulseCoreTests",
            resources: [.copy("Fixtures")]
        ),
    ]
)
