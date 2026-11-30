// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "ReportesVideo",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "ReportesVideo",
            path: "Sources/ReportesVideo",
            swiftSettings: [.swiftLanguageMode(.v5)]
        ),
        .testTarget(
            name: "ReportesVideoTests",
            dependencies: ["ReportesVideo"],
            path: "Tests/ReportesVideoTests",
            swiftSettings: [.swiftLanguageMode(.v5)]
        )
    ]
)
