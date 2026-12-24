import XCTest
@testable import QuickFilesCore

/// Copying and moving when something goes wrong halfway, and between disks.
final class TransferSafetyTests: FolderTestCase {
    private func contents(_ url: URL) throws -> [String] {
        try FileManager.default.subpathsOfDirectory(atPath: url.path).filter { !$0.hasPrefix(".") }.sorted()
    }

    private func lock(_ url: URL, _ locked: Bool = true) throws {
        try FileManager.default.setAttributes([.immutable: locked], ofItemAtPath: url.path)
    }

    private func bigFile(_ path: String, megabytes: Int) throws -> URL {
        let url = try file(path)
        try Data((0..<1_000_000).map { UInt8(truncatingIfNeeded: $0 &* 31) }).write(to: url)
        let handle = try FileHandle(forWritingTo: url)
        let block = Data(repeating: 7, count: 1_000_000)
        for index in 0..<megabytes { try handle.seek(toOffset: UInt64(index) * 1_000_000); try handle.write(contentsOf: block) }
        try handle.close()
        return url
    }

    // MARK: Between disks

    func testMoveToAnotherDiskAndBack() throws {
        for format in ["APFS", "ExFAT", "MS-DOS"] {
            let disk = try TestDisk(format: format)
            try file("a/资料/一.txt", "1"); try file("a/资料/sub/2.txt", "2")
            let source = root.appendingPathComponent("a/资料")
            let moved = transfer([source], into: disk.url, kind: .move, policy: .keepBoth)
            XCTAssertTrue(moved.failures.isEmpty, "\(format) \(moved.failures)")
            XCTAssertEqual(try names("a"), [], format)
            XCTAssertEqual(try String(contentsOf: disk.url.appendingPathComponent("资料/sub/2.txt"), encoding: .utf8), "2")

            let undone = operations.revert(moved.changes)
            XCTAssertTrue(undone.failures.isEmpty, "\(format) \(undone.failures)")
            XCTAssertEqual(text("a/资料/一.txt"), "1")
            XCTAssertEqual(try contents(disk.url), [], format)
            try FileManager.default.removeItem(at: source)
        }
    }

    func testMovingAFolderWithALockedFileToAnotherDiskNeverSplitsIt() throws {
        let disk = try TestDisk()
        try file("a/dir/1.txt"); let locked = try file("a/dir/2.txt"); try file("a/dir/sub/3.txt")
        try lock(locked)
        let result = transfer([root.appendingPathComponent("a/dir")], into: disk.url, kind: .move, policy: .keepBoth)
        XCTAssertTrue(result.failures.isEmpty, "\(result.failures)")
        XCTAssertEqual(try names("a"), [])
        XCTAssertEqual(try contents(disk.url), ["dir", "dir/1.txt", "dir/2.txt", "dir/sub", "dir/sub/3.txt"])
        XCTAssertTrue(operations.revert(result.changes).failures.isEmpty)
        XCTAssertEqual(try contents(root.appendingPathComponent("a")), ["dir", "dir/1.txt", "dir/2.txt", "dir/sub", "dir/sub/3.txt"])
        try lock(locked, false)
    }

    func testAnOriginalThatCannotBeRemovedLeavesBothSidesAsTheyWere() throws {
        let disk = try TestDisk()
        try "old".write(to: disk.url.appendingPathComponent("f.txt"), atomically: true, encoding: .utf8)
        let source = try file("a/f.txt", "new")
        try lock(source)
        for policy in [ConflictPolicy.keepBoth, .replace] {
            let result = transfer([source], into: disk.url, kind: .move, policy: policy)
            XCTAssertEqual(result.failures.count, 1)
            XCTAssertTrue(result.changes.isEmpty)
        }
        try lock(source, false)
        XCTAssertEqual(text("a/f.txt"), "new")
        XCTAssertEqual(try contents(disk.url), ["f.txt"])
        XCTAssertEqual(try String(contentsOf: disk.url.appendingPathComponent("f.txt"), encoding: .utf8), "old")
    }

    func testFullDiskKeepsTheOriginalAndTheItemToReplace() throws {
        let disk = try TestDisk(megabytes: 20)
        try "old".write(to: disk.url.appendingPathComponent("big"), atomically: true, encoding: .utf8)
        let source = try bigFile("a/big", megabytes: 40)
        for kind in [TransferKind.copy, .move] {
            let result = transfer([source], into: disk.url, kind: kind, policy: .replace)
            XCTAssertEqual(result.failures.map(\.message), ["目标磁盘空间不足。"])
            XCTAssertTrue(result.changes.isEmpty)
        }
        XCTAssertTrue(FileSystem.exists(source))
        XCTAssertEqual(try contents(disk.url), ["big"])
        XCTAssertEqual(try String(contentsOf: disk.url.appendingPathComponent("big"), encoding: .utf8), "old")
        XCTAssertEqual(try names("a"), ["big"])
        XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: disk.url.path).contains { $0.hasPrefix(".quickfiles") })
    }

    func testOneBigFileCanBeCancelledHalfway() throws {
        let disk = try TestDisk(megabytes: 200)
        let source = try bigFile("a/big", megabytes: 100)
        for kind in [TransferKind.copy, .move] {
            let flag = CancellationFlag()
            var fractions: [Double] = []
            let result = transfer([source], into: disk.url, kind: kind, policy: .keepBoth, cancellation: flag) { _, _, _, fraction in
                fractions.append(fraction)
                if fraction > 0.2 { flag.cancel() }
            }
            XCTAssertLessThan(try XCTUnwrap(fractions.last), 0.9)
            XCTAssertTrue(result.changes.isEmpty && result.failures.isEmpty)
            XCTAssertTrue(FileSystem.exists(source))
            XCTAssertFalse(try FileManager.default.contentsOfDirectory(atPath: disk.url.path).contains { $0.contains("big") || $0.hasPrefix(".quickfiles") })
        }
    }

    func testAFileThatChangesDuringAMoveIsNotDeleted() throws {
        let disk = try TestDisk(megabytes: 100)
        let source = try bigFile("a/log", megabytes: 20)
        var wrote = false
        let result = transfer([source], into: disk.url, kind: .move, policy: .keepBoth) { _, _, _, fraction in
            guard fraction > 0, !wrote, let handle = try? FileHandle(forWritingTo: source) else { return }
            wrote = true
            _ = try? handle.seekToEnd()
            try? handle.write(contentsOf: Data("more".utf8))
        }
        XCTAssertTrue(wrote)
        XCTAssertEqual(result.failures.count, 1)
        XCTAssertTrue(FileSystem.exists(source))
        XCTAssertEqual(try contents(disk.url), [])
    }

    func testAWriteWhileTheCopyIsBeingStoredKeepsTheOriginal() throws {
        let disk = try TestDisk()
        let old = disk.url.appendingPathComponent("log")
        try "old".write(to: old, atomically: true, encoding: .utf8)
        let source = try file("a/log", "1")
        let bin = disk.url.appendingPathComponent("bin")
        let operations = FileOperations(trash: { try FileManager.default.moveItem(at: $0, to: bin); return bin }, flush: { _ in
            let handle = try FileHandle(forWritingTo: source)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data("2".utf8))
            try handle.close()
        })
        let result = operations.transfer([source], into: disk.url, kind: .move, policy: .replace, confirmed: [source])
        XCTAssertEqual(result.failures.count, 1)
        XCTAssertTrue(result.changes.isEmpty)
        XCTAssertEqual(text("a/log"), "12")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path + "/a"), ["log"])
        XCTAssertEqual(try contents(disk.url), ["log"])
        XCTAssertEqual(try String(contentsOf: old, encoding: .utf8), "old")
    }

    func testAFailedFlushKeepsTheOriginal() throws {
        let disk = try TestDisk()
        let source = try file("a/f.txt", "1")
        let operations = FileOperations(trash: { $0 }, flush: { _ in throw FileOperationError.system(EIO, "f.txt") })
        let result = operations.transfer([source], into: disk.url, kind: .move, policy: .keepBoth, confirmed: [])
        XCTAssertEqual(result.failures.count, 1)
        XCTAssertTrue(result.changes.isEmpty)
        XCTAssertEqual(text("a/f.txt"), "1")
        XCTAssertEqual(try contents(disk.url), [])
        XCTAssertThrowsError(try FileCopier.flush(disk.url.appendingPathComponent("gone/f.txt")))
    }

    func testRenamingWithoutTheExclusiveVariantNeverOverwrites() throws {
        for format in ["APFS", "ExFAT", "MS-DOS"] {
            let disk = try TestDisk(format: format)
            let manager = FileManager.default
            func at(_ name: String) -> URL { disk.url.appendingPathComponent(name) }
            try "1".write(to: at("one"), atomically: false, encoding: .utf8)
            try "2".write(to: at("two"), atomically: false, encoding: .utf8)
            try manager.createDirectory(at: at("dir/sub"), withIntermediateDirectories: true)
            try manager.createDirectory(at: at("empty"), withIntermediateDirectories: true)

            XCTAssertNoThrow(try FileCopier.flush(at("dir")), format)
            XCTAssertNoThrow(try FileCopier.flushEachItem(at("dir")), format)

            XCTAssertThrowsError(try FileOperations.reserveAndRename(at("one"), to: at("two")), format)
            XCTAssertThrowsError(try FileOperations.reserveAndRename(at("dir"), to: at("empty")), format)
            XCTAssertThrowsError(try FileOperations.reserveAndRename(at("gone"), to: at("new")), format)
            XCTAssertEqual(try contents(disk.url), ["dir", "dir/sub", "empty", "one", "two"], format)
            XCTAssertEqual(try String(contentsOf: at("two"), encoding: .utf8), "2", format)

            try FileOperations.reserveAndRename(at("one"), to: at("three"))
            try FileOperations.reserveAndRename(at("dir"), to: at("folder"))
            XCTAssertEqual(try contents(disk.url), ["empty", "folder", "folder/sub", "three", "two"], format)
            XCTAssertEqual(try String(contentsOf: at("three"), encoding: .utf8), "1", format)
        }
    }

    // MARK: Fidelity

    func testCopiesKeepLinksDatesAttributesAndLocks() throws {
        let original = try file("a/dir/f.txt", "f")
        let date = Date(timeIntervalSince1970: 1_000_000_000)
        setxattr(original.path, "com.example.tag", "red", 3, 0, 0)
        let link = root.appendingPathComponent("a/dir/link")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "f.txt")
        try FileManager.default.setAttributes([.modificationDate: date, .creationDate: date, .posixPermissions: 0o500], ofItemAtPath: original.path)
        try lock(original)
        let disk = try TestDisk()
        for target in [try folder("b"), disk.url] {
            // Both as part of a folder and on its own.
            let result = transfer([root.appendingPathComponent("a/dir"), original, link], into: target, kind: .copy, policy: .keepBoth)
            XCTAssertTrue(result.failures.isEmpty, "\(result.failures)")
            for copy in [target.appendingPathComponent("dir/f.txt"), target.appendingPathComponent("f.txt")] {
                let attributes = try FileManager.default.attributesOfItem(atPath: copy.path)
                XCTAssertEqual(attributes[.modificationDate] as? Date, date)
                XCTAssertEqual(attributes[.creationDate] as? Date, date)
                XCTAssertEqual(attributes[.posixPermissions] as? Int, 0o500)
                XCTAssertEqual(attributes[.immutable] as? Bool, true)
                XCTAssertEqual(getxattr(copy.path, "com.example.tag", nil, 0, 0, 0), 3)
                try lock(copy, false)
            }
            XCTAssertEqual(try FileManager.default.destinationOfSymbolicLink(atPath: target.appendingPathComponent("link").path), "f.txt")
        }
        try lock(original, false)
    }

    func testReadOnlyAndLockedFoldersCanBeMoved() throws {
        try file("a/dir/sub/f.txt")
        let sub = root.appendingPathComponent("a/dir/sub")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: sub.path)
        try file("a/dir/locked/g.txt")
        try lock(root.appendingPathComponent("a/dir/locked"))
        let disk = try TestDisk()
        let result = transfer([root.appendingPathComponent("a/dir")], into: disk.url, kind: .move, policy: .keepBoth)
        XCTAssertTrue(result.failures.isEmpty, "\(result.failures)")
        XCTAssertEqual(try names("a"), [])
        XCTAssertEqual(try contents(disk.url), ["dir", "dir/locked", "dir/locked/g.txt", "dir/sub", "dir/sub/f.txt"])
        let manager = FileManager.default
        XCTAssertEqual(try manager.attributesOfItem(atPath: disk.url.path + "/dir/sub")[.posixPermissions] as? Int, 0o555)
        XCTAssertEqual(try manager.attributesOfItem(atPath: disk.url.path + "/dir/locked")[.immutable] as? Bool, true)
    }

    // MARK: Name conflicts

    func testSkipOnlySkipsWhatWasThereBefore() throws {
        let one = try file("a/f.txt", "1"), two = try file("b/f.txt", "2")
        _ = transfer([one, two], into: try folder("c"), kind: .move, policy: .skip)
        XCTAssertEqual(try names("c"), ["f 2.txt", "f.txt"])
    }

    func testHardLinksInAnotherFolderAreAConflict() throws {
        let one = try file("a/f.txt")
        let b = try folder("b")
        try FileManager.default.linkItem(at: one, to: b.appendingPathComponent("f.txt"))
        XCTAssertEqual(operations.conflicts([one], into: b, kind: .move), [one])
        XCTAssertEqual(transfer([one], into: b, kind: .move, policy: .keepBoth).changes.count, 1)
        XCTAssertEqual(try names("a"), [])
        XCTAssertEqual(try names("b"), ["f 2.txt", "f.txt"])
    }

    func testPastingThroughALinkToTheSameFolderIsNotAConflict() throws {
        let one = try file("a/f.txt")
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root.appendingPathComponent("a"))
        XCTAssertEqual(operations.conflicts([one], into: link, kind: .move), [])
        XCTAssertTrue(transfer([one], into: link, kind: .move, policy: .replace).changes.isEmpty)
        XCTAssertEqual(try names("a"), ["f.txt"])
    }

    func testReplacingAFolderThatIsBeingBrowsedThroughALinkIsRefused() throws {
        // b/dir holds the source, which was picked through the link to that same folder.
        try file("b/dir/dir/f.txt", "f"); try file("b/dir/other.txt", "other")
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root.appendingPathComponent("b/dir"))
        let source = link.appendingPathComponent("dir")
        for kind in [TransferKind.copy, .move] {
            let result = transfer([source], into: root.appendingPathComponent("b"), kind: kind, policy: .replace)
            XCTAssertEqual(result.failures.count, 1)
            XCTAssertTrue(result.changes.isEmpty)
        }
        XCTAssertEqual(text("b/dir/dir/f.txt"), "f")
        XCTAssertEqual(text("b/dir/other.txt"), "other")
    }

    func testAFolderCannotGoIntoItselfThroughALink() throws {
        try file("a/dir/f.txt")
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root.appendingPathComponent("a/dir"))
        let result = transfer([root.appendingPathComponent("a/dir")], into: link, kind: .copy, policy: .keepBoth)
        XCTAssertEqual(result.failures.count, 1)
        XCTAssertEqual(try names("a/dir"), ["f.txt"])
    }

    // MARK: Undo

    func testAnUndoThatFailedCanBeTriedAgain() throws {
        let one = try file("a/f.txt", "1")
        let moved = transfer([one], into: try folder("b"), kind: .move, policy: .keepBoth)
        try file("a/f.txt", "other")
        var history = UndoHistory()
        history.record("移动", moved.changes)
        var entry = try XCTUnwrap(history.takeUndo())
        history.finishedUndo(entry, operations.revert(entry.changes))
        XCTAssertEqual(text("a/f.txt"), "other")
        XCTAssertEqual(history.undoTitle, "移动")
        XCTAssertNil(history.redoTitle)

        try FileManager.default.removeItem(at: one)
        entry = try XCTUnwrap(history.takeUndo())
        history.finishedUndo(entry, operations.revert(entry.changes))
        XCTAssertEqual(text("a/f.txt"), "1")
        XCTAssertNil(history.undoTitle)
    }

    func testUndoCanBeCancelledAndFinishedLater() throws {
        let sources = try (0..<10).map { try file("a/\($0)", "\($0)") }
        let moved = transfer(sources, into: try folder("b"), kind: .move, policy: .keepBoth)
        let flag = CancellationFlag()
        let undone = operations.revert(moved.changes, cancellation: flag) { done, _, _, _ in if done == 4 { flag.cancel() } }
        XCTAssertEqual(undone.changes.count + undone.blocked.count, 10)
        XCTAssertFalse(undone.blocked.isEmpty)
        XCTAssertTrue(operations.revert(undone.blocked).failures.isEmpty)
        XCTAssertEqual(try names("a").count, 10)
        XCTAssertEqual(try names("b"), [])
    }
}
