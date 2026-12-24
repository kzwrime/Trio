// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Trio",
    platforms: [.macOS(.v14)],
    targets: [
        .target(
            name: "CSystem",
            linkerSettings: [.linkedFramework("ApplicationServices")]
        ),
        .target(name: "TrioCore"),
        .executableTarget(
            name: "Trio",
            dependencies: ["TrioCore", "CSystem"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
        .testTarget(name: "TrioCoreTests", dependencies: ["TrioCore"]),
    ],
    swiftLanguageModes: [.v5]
)
