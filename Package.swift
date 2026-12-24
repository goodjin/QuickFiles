// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "QuickFiles",
    platforms: [.macOS(.v13)],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-cmark", exact: "0.7.1"),
    ],
    targets: [
        .target(name: "QuickFilesCore", dependencies: [
            .product(name: "cmark-gfm", package: "swift-cmark"),
            .product(name: "cmark-gfm-extensions", package: "swift-cmark"),
        ]),
        .executableTarget(name: "QuickFiles", dependencies: ["QuickFilesCore"]),
        .testTarget(name: "QuickFilesCoreTests", dependencies: ["QuickFilesCore"]),
        .testTarget(name: "QuickFilesTests", dependencies: ["QuickFiles", "QuickFilesCore"]),
    ]
)
