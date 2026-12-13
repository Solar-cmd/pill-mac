// swift-tools-version:6.0
import PackageDescription

let package = Package(
    name: "Pill",
    platforms: [.macOS(.v15)],
    targets: [
        .executableTarget(
            name: "Pill",
            path: "Sources/Pill",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
