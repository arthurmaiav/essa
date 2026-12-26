// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Stillroom",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "ReviewCore"),
        .executableTarget(name: "Stillroom", dependencies: ["ReviewCore"]),
        .testTarget(name: "ReviewCoreTests", dependencies: ["ReviewCore"])
    ]
)
