// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "Puls",
    platforms: [
        .macOS(.v14),
    ],
    products: [
        .library(name: "PulsCore", targets: ["PulsCore"]),
        .executable(name: "Puls", targets: ["Puls"]),
    ],
    targets: [
        .target(
            name: "CPulsDarwin",
            path: "Sources/CPulsDarwin",
            publicHeadersPath: "include",
            linkerSettings: [
                .linkedFramework("CoreAudio"),
                .linkedFramework("IOKit"),
            ]
        ),
        .target(
            name: "PulsCore",
            path: "Sources/PulsCore"
        ),
        .executableTarget(
            name: "Puls",
            dependencies: ["PulsCore", "CPulsDarwin"],
            path: "Sources/Puls",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("UserNotifications"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
        .testTarget(
            name: "PulsCoreTests",
            dependencies: ["PulsCore"],
            path: "Tests/PulsCoreTests"
        ),
    ]
)
