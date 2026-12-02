// swift-tools-version: 6.0
import PackageDescription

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
            name: "MobileAgentLifecycle"
        ),
        .testTarget(
            name: "MobileAgentLifecycleTests",
            dependencies: ["MobileAgentLifecycle"]
        )
    ]
)
