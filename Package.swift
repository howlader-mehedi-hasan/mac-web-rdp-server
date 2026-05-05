// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "mac-web-rdp-server",
    platforms: [
        .macOS(.v13) // Required for ScreenCaptureKit and Swift Concurrency
    ],
    dependencies: [
        // Vapor for HTTP/WebSocket server
        .package(url: "https://github.com/vapor/vapor.git", from: "4.89.0"),
        // WebRTC pre-compiled framework for macOS/iOS
        .package(url: "https://github.com/stasel/WebRTC.git", from: "125.0.0")
    ],
    targets: [
        .executableTarget(
            name: "mac-web-rdp-server",
            dependencies: [
                .product(name: "Vapor", package: "vapor"),
                .product(name: "WebRTC", package: "WebRTC")
            ]
        )
    ]
)
