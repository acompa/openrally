// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "OpenRallyCore",
    platforms: [
        .iOS(.v18),
        .watchOS(.v11),
        .macOS(.v15),
    ],
    products: [
        .library(
            name: "OpenRallyCore",
            targets: ["OpenRallyCore"]
        ),
    ],
    targets: [
        .target(
            name: "OpenRallyCore",
            linkerSettings: [
                .linkedFramework("Accelerate"),
                .linkedFramework("CoreGraphics"),
            ]
        ),
        .testTarget(
            name: "OpenRallyCoreTests",
            dependencies: ["OpenRallyCore"]
        ),
    ]
)
