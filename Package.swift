// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "AIUsage",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "AIUsage", targets: ["AIUsage"]),
        .executable(name: "UsageBridge", targets: ["UsageBridge"]),
        .executable(name: "UsageChecks", targets: ["UsageChecks"])
    ],
    dependencies: [
        // Codex compresses finished session logs with zstd. BSD license.
        .package(url: "https://github.com/facebook/zstd", exact: "1.5.7")
    ],
    targets: [
        .target(
            name: "UsageCore",
            dependencies: [.product(name: "libzstd", package: "zstd")],
            resources: [.copy("Resources/model-prices.json")]
        ),
        .executableTarget(name: "AIUsage", dependencies: ["UsageCore"], resources: [.process("Resources")]),
        .executableTarget(name: "UsageBridge", dependencies: ["UsageCore"]),
        .executableTarget(name: "UsageChecks", dependencies: ["UsageCore", .product(name: "libzstd", package: "zstd")], path: "Tests/UsageCoreTests")
    ],
    swiftLanguageModes: [.v5]
)
