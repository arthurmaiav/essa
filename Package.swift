// swift-tools-version: 5.10
import PackageDescription

let package = Package(
    name: "Essa",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "ReviewCore"),
        .executableTarget(name: "Essa", dependencies: ["ReviewCore"]),
        .testTarget(name: "EssaTests", dependencies: ["Essa", "ReviewCore"]),
        .testTarget(name: "ReviewCoreTests", dependencies: ["ReviewCore"])
    ]
)
