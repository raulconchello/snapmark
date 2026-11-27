// swift-tools-version: 6.1

import PackageDescription

let package = Package(
    name: "SnapMark",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "SnapMarkCore", targets: ["SnapMarkCore"]),
        .executable(name: "SnapMark", targets: ["SnapMark"]),
    ],
    targets: [
        .target(name: "SnapMarkCore"),
        .executableTarget(
            name: "SnapMark",
            dependencies: ["SnapMarkCore"],
            linkerSettings: [
                .linkedFramework("Carbon"),
                .linkedFramework("AppKit"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
        .testTarget(
            name: "SnapMarkCoreTests",
            dependencies: ["SnapMarkCore"]
        ),
    ]
)
