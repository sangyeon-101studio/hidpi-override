// swift-tools-version: 6.0

import PackageDescription

let package = Package(
    name: "HiDPIOverrideApp",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "HiDPICore", targets: ["HiDPICore"]),
        .executable(name: "HiDPIOverride", targets: ["HiDPIOverrideApp"])
    ],
    targets: [
        .target(
            name: "HiDPICore",
            linkerSettings: [
                .linkedFramework("CoreGraphics"),
                .linkedFramework("Foundation")
            ]
        ),
        .executableTarget(
            name: "HiDPIOverrideApp",
            dependencies: ["HiDPICore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("CoreGraphics")
            ]
        ),
        .testTarget(
            name: "HiDPICoreTests",
            dependencies: ["HiDPICore"]
        )
    ]
)
