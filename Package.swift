// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "QuickFiles",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "QuickFilesCore"),
        .executableTarget(name: "QuickFiles", dependencies: ["QuickFilesCore"]),
        .testTarget(name: "QuickFilesCoreTests", dependencies: ["QuickFilesCore"]),
        .testTarget(name: "QuickFilesTests", dependencies: ["QuickFiles", "QuickFilesCore"]),
    ]
)
