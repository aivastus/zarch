// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "VirusMetal",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .executable(name: "VirusMetal", targets: ["VirusMetal"]),
    ],
    targets: [
        .executableTarget(
            name: "VirusMetal",
            path: "Sources/VirusMetal",
            swiftSettings: [
                .swiftLanguageMode(.v5),
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("GameController"),
                .linkedFramework("CoreHaptics"),
            ]
        ),
    ]
)
