// swift-tools-version: 6.0
import PackageDescription

// Root manifest so the package can be added by URL with Swift Package Manager.
// The sources live in ios/; ios/Package.swift is kept for local development there.

let package = Package(
    name: "MobileAgentLifecycle",
    platforms: [
        .iOS(.v17),
        .macOS(.v14)
    ],
    products: [
        .library(
            name: "MobileAgentLifecycle",
            targets: ["MobileAgentLifecycle"]
        )
    ],
    targets: [
        .target(
            name: "MobileAgentLifecycle",
            path: "ios/Sources/MobileAgentLifecycle"
        ),
        .testTarget(
            name: "MobileAgentLifecycleTests",
            dependencies: ["MobileAgentLifecycle"],
            path: "ios/Tests/MobileAgentLifecycleTests"
        )
    ]
)
