// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "SpokenBugCapture",
    platforms: [.macOS("26.0")],
    targets: [
        .target(name: "Core", path: "Sources/Core"),
        .executableTarget(name: "SpokenBugCapture", dependencies: ["Core"], path: "Sources/App"),
        .executableTarget(name: "sbc-relay", path: "Sources/Relay"),
        .testTarget(name: "CoreTests", dependencies: ["Core"], path: "Tests/CoreTests"),
    ],
    swiftLanguageModes: [.v5]
)
