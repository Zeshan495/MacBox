// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MacBox",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(
            name: "MacBox",
            path: "Sources/MacBox"
        ),
        .testTarget(
            name: "MacBoxTests",
            dependencies: ["MacBox"],
            path: "Tests/MacBoxTests"
        )
    ]
)
