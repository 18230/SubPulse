// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SubPulse",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "SubPulse", targets: ["SubPulse"])
    ],
    targets: [
        .executableTarget(
            name: "SubPulse",
            path: "Sources/SubPulse",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreAudio"),
                .linkedFramework("AudioToolbox"),
                .linkedFramework("UniformTypeIdentifiers")
            ]
        )
    ]
)
