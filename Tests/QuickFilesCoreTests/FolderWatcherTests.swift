import CoreServices
import XCTest
@testable import QuickFilesCore

final class FolderWatcherTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("QuickFilesWatch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("sub"), withIntermediateDirectories: true)
        try Data("1".utf8).write(to: root.appendingPathComponent("a.txt"))
        // Let the events of this setup pass before anything watches.
        Thread.sleep(forTimeInterval: 1)
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(at: root) }

    private func changes(expected: Bool = true, _ change: () throws -> Void) throws {
        let changed = expectation(description: "change reported")
        changed.assertForOverFulfill = false
        changed.isInverted = !expected
        let watcher = FolderWatcher(root) { changed.fulfill() }
        watcher.start()
        try change()
        wait(for: [changed], timeout: expected ? 10 : 2)
        withExtendedLifetime(watcher) {}
    }

    private func append(to name: String) throws {
        let handle = try FileHandle(forWritingTo: root.appendingPathComponent(name))
        try handle.seekToEnd()
        try handle.write(contentsOf: Data("more".utf8))
        try handle.close()
    }

    func testReportsNewFile() throws {
        try changes { try Data().write(to: root.appendingPathComponent("新的.txt")) }
    }

    func testReportsFileGrowingInPlace() throws {
        try changes { try append(to: "a.txt") }
    }

    func testIgnoresChangesDeeperDown() throws {
        try Data().write(to: root.appendingPathComponent("sub/b.txt"))
        Thread.sleep(forTimeInterval: 1)
        try changes(expected: false) { try append(to: "sub/b.txt") }
    }

    func testRefreshesWhenEventsWereDropped() {
        var changes = 0
        let listener = FolderWatcher.Listener(prefix: "/folder/") { changes += 1 }
        listener.receive(["/folder", "/folder/sub/b.txt"], flags: [0, 0])
        XCTAssertEqual(changes, 0)
        listener.receive(["/folder"], flags: [FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs)])
        XCTAssertEqual(changes, 1)
    }
}

final class AccessProblemTests: XCTestCase {
    private let home = URL(fileURLWithPath: "/Users/someone")

    private func problem(_ path: String, _ code: Int32 = EPERM) -> AccessProblem? {
        let cause = NSError(domain: NSPOSIXErrorDomain, code: Int(code))
        return AccessProblem(CocoaError(.fileReadNoPermission, userInfo: [NSUnderlyingErrorKey: cause]),
                             folder: URL(fileURLWithPath: path), home: home)
    }

    func testPointsToTheSettingThatHelps() {
        XCTAssertEqual(problem("/Users/someone/Desktop"), .filesAndFolders)
        XCTAssertEqual(problem("/Users/someone/Documents/工作"), .filesAndFolders)
        XCTAssertEqual(problem("/Volumes/USB"), .filesAndFolders)
        XCTAssertEqual(problem("/Users/someone/Library/Mail"), .fullDiskAccess)
        XCTAssertEqual(problem("/Users/someone/Desktop/locked", EACCES), .ownership)
        XCTAssertNil(AccessProblem(CocoaError(.fileReadNoSuchFile), folder: home, home: home))
    }

    func testFollowsLinkToProtectedFolder() throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let desktop = base.appendingPathComponent("home/Desktop"), link = base.appendingPathComponent("链接")
        try FileManager.default.createDirectory(at: desktop, withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: desktop)
        let error = CocoaError(.fileReadNoPermission)
        XCTAssertEqual(AccessProblem(error, folder: link, home: base.appendingPathComponent("home")), .filesAndFolders)
    }

    func testFolderClosedByItsOwnPermissions() throws {
        let locked = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: locked, withIntermediateDirectories: false, attributes: [.posixPermissions: 0])
        defer { try? FileManager.default.removeItem(at: locked) }
        XCTAssertThrowsError(try DirectoryLister.items(in: locked, showHidden: false)) {
            XCTAssertEqual(AccessProblem($0, folder: locked, home: home), .ownership)
        }
    }
}
