import Foundation
import XCTest

/// A small mounted disk image, standing in for an external drive.
final class TestDisk {
    let url: URL
    private let image: URL

    init(format: String = "APFS", megabytes: Int = 40) throws {
        let base = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("QuickFilesDisk-\(UUID().uuidString)")
        image = base.appendingPathExtension("dmg")
        url = base
        try Self.hdiutil("create", "-size", "\(megabytes)m", "-fs", format, "-volname", "QFTest", image.path)
        try Self.hdiutil("attach", image.path, "-nobrowse", "-mountpoint", url.path)
    }

    deinit {
        try? Self.hdiutil("detach", "-force", url.path)
        try? FileManager.default.removeItem(at: image)
    }

    private static func hdiutil(_ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = arguments + ["-quiet"]
        process.standardOutput = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw XCTSkip("hdiutil \(arguments[0]) failed") }
    }
}
