// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ThumbBar",
    platforms: [.macOS(.v14)],
    targets: [
        // Тонкая C-обёртка над приватным MultitouchSupport.framework (загружается через dlopen).
        .target(name: "MTBridge", path: "Sources/MTBridge"),
        .executableTarget(
            name: "ThumbBar",
            dependencies: ["MTBridge"],
            path: "Sources/ThumbBar",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("SwiftUI"),
            ]
        ),
        .testTarget(name: "ThumbBarTests", dependencies: ["ThumbBar"]),
    ]
)
