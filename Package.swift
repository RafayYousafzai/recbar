// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "RecBar",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .library(name: "RecBarCore", targets: ["RecBarCore"]),
        .executable(name: "RecBar", targets: ["RecBar"])
    ],
    targets: [
        .target(
            name: "RecBarCore",
            path: "Sources/RecBarCore",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("Carbon"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .executableTarget(
            name: "RecBar",
            dependencies: ["RecBarCore"],
            path: "Sources/RecBar"
        ),
        .testTarget(
            name: "RecBarCoreTests",
            dependencies: ["RecBarCore"],
            path: "Tests/RecBarCoreTests"
        )
    ]
)
