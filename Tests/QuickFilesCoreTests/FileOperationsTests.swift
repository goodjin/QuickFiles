import XCTest
@testable import QuickFilesCore

final class FileOperationsTests: FolderTestCase {
    func testCreateNumbersNamesInsteadOfOverwriting() throws {
        let a = try folder("a")
        try file("a/新建文本.txt", "keep")
        XCTAssertEqual(try operations.createFile(named: "新建文本.txt", in: a).results[0].lastPathComponent, "新建文本 2.txt")
        XCTAssertEqual(try operations.createFolder(named: "新建文件夹", in: a).results[0].lastPathComponent, "新建文件夹")
        XCTAssertEqual(try operations.createFolder(named: "新建文件夹", in: a).results[0].lastPathComponent, "新建文件夹 2")
        XCTAssertEqual(text("a/新建文本.txt"), "keep")
    }

    func testRenameRefusesToOverwriteAndUndoes() throws {
        let one = try file("a/one", "1")
        try file("a/two", "2")
        XCTAssertThrowsError(try operations.rename(one, to: "two"))
        XCTAssertThrowsError(try operations.rename(one, to: "x/y"))
        XCTAssertEqual(text("a/two"), "2")

        let result = try operations.rename(one, to: "three")
        XCTAssertEqual(try names("a"), ["three", "two"])
        XCTAssertTrue(operations.revert(result.changes).failures.isEmpty)
        XCTAssertEqual(try names("a"), ["one", "two"])
    }

    func testRenameCanChangeOnlyTheCase() throws {
        let url = try file("a/readme.md")
        _ = try operations.rename(url, to: "README.md")
        XCTAssertEqual(try names("a"), ["README.md"])
    }

    func testRenameDoesNotMergeHardLinks() throws {
        let one = try file("a/one")
        try FileManager.default.linkItem(at: one, to: root.appendingPathComponent("a/two"))
        XCTAssertThrowsError(try operations.rename(one, to: "two"))
        XCTAssertEqual(try names("a"), ["one", "two"])
    }

    func testMoveUndoRedo() throws {
        let source = try file("a/f.txt", "f")
        let b = try folder("b")
        let moved = transfer([source], into: b, kind: .move, policy: .keepBoth)
        XCTAssertEqual(try names("a"), [])
        XCTAssertEqual(text("b/f.txt"), "f")

        let undone = operations.revert(moved.changes)
        XCTAssertEqual(text("a/f.txt"), "f")
        XCTAssertEqual(try names("b"), [])

        _ = operations.revert(undone.changes)
        XCTAssertEqual(text("b/f.txt"), "f")
    }

    func testCopyIntoSameFolderMakesNumberedDuplicates() throws {
        let source = try file("a/f.txt")
        let a = source.deletingLastPathComponent()
        let first = transfer([source], into: a, kind: .copy, policy: .replace)
        _ = transfer(first.results, into: a, kind: .copy, policy: .replace)
        XCTAssertEqual(try names("a"), ["f 副本 2.txt", "f 副本.txt", "f.txt"])
    }

    func testMoveIntoSameFolderDoesNothing() throws {
        let source = try file("a/f.txt")
        let result = transfer([source], into: source.deletingLastPathComponent(), kind: .move, policy: .replace)
        XCTAssertTrue(result.changes.isEmpty)
        XCTAssertEqual(try names("a"), ["f.txt"])
    }

    func testReplaceIsFullyUndoable() throws {
        let source = try file("a/f.txt", "new")
        try file("b/f.txt", "old")
        let b = root.appendingPathComponent("b")
        XCTAssertEqual(operations.conflicts([source], into: b, kind: .move), [source])

        let result = transfer([source], into: b, kind: .move, policy: .replace)
        XCTAssertEqual(text("b/f.txt"), "new")
        let undone = operations.revert(result.changes)
        XCTAssertTrue(undone.failures.isEmpty)
        XCTAssertEqual(text("a/f.txt"), "new")
        XCTAssertEqual(text("b/f.txt"), "old")

        XCTAssertTrue(operations.revert(undone.changes).failures.isEmpty)
        XCTAssertEqual(text("b/f.txt"), "new")
        XCTAssertNil(text("a/f.txt"))
    }

    func testKeepBothAndSkip() throws {
        let source = try file("a/f.txt", "new")
        try file("b/f.txt", "old")
        let b = root.appendingPathComponent("b")
        XCTAssertTrue(transfer([source], into: b, kind: .copy, policy: .skip).changes.isEmpty)
        _ = transfer([source], into: b, kind: .copy, policy: .keepBoth)
        XCTAssertEqual(text("b/f.txt"), "old")
        XCTAssertEqual(text("b/f 2.txt"), "new")
    }

    func testSameNamedSourcesInOneBatchBothSurviveReplace() throws {
        let one = try file("a/f.txt", "1"), two = try file("b/f.txt", "2")
        let c = try folder("c")
        _ = transfer([one, two], into: c, kind: .move, policy: .replace)
        XCTAssertEqual(text("c/f.txt"), "1")
        XCTAssertEqual(text("c/f 2.txt"), "2")
    }

    func testSourcesDifferingOnlyInCaseBothSurviveReplace() throws {
        let one = try file("a/f.txt", "1"), two = try file("b/F.txt", "2")
        let c = try folder("c")
        try file("c/f.txt", "old")
        _ = transfer([one, two], into: c, kind: .move, policy: .replace)
        XCTAssertEqual(Set(try names("c").compactMap { text("c/\($0)") }), ["1", "2"])
    }

    func testCollisionNobodyConfirmedIsNeverReplaced() throws {
        let source = try file("a/f.txt", "new")
        try file("b/f.txt", "appeared later")
        _ = operations.transfer([source], into: root.appendingPathComponent("b"), kind: .move, policy: .replace, confirmed: [])
        XCTAssertEqual(text("b/f.txt"), "appeared later")
        XCTAssertEqual(text("b/f 2.txt"), "new")
    }

    func testBlockedUndoCanBeRetried() throws {
        let url = try file("a/f.txt", "old")
        var history = UndoHistory()
        history.record("删除", operations.moveToTrash([url]).changes)
        try file("a/f.txt", "in the way")

        var entry = history.takeUndo()!
        history.finishedUndo(entry, operations.revert(entry.changes))
        XCTAssertEqual(history.undoTitle, "删除")
        XCTAssertNil(history.redoTitle)

        try FileManager.default.removeItem(at: url)
        entry = history.takeUndo()!
        history.finishedUndo(entry, operations.revert(entry.changes))
        XCTAssertEqual(text("a/f.txt"), "old")
        XCTAssertNil(history.undoTitle)
    }

    func testFolderCannotGoIntoItself() throws {
        let a = try folder("a"), inner = try folder("a/inner")
        for kind in [TransferKind.copy, .move] {
            XCTAssertEqual(transfer([a], into: inner, kind: kind, policy: .replace).failures.count, 1)
            XCTAssertEqual(transfer([a], into: a, kind: kind, policy: .replace).failures.count, 1)
        }
        XCTAssertEqual(try names("a/inner"), [])
    }

    func testReplacingAFolderThatContainsTheSourceIsRefused() throws {
        let source = try folder("x/x")
        try file("x/x/f.txt", "f")
        let result = transfer([source], into: root, kind: .move, policy: .replace)
        XCTAssertEqual(result.failures.count, 1)
        XCTAssertEqual(text("x/x/f.txt"), "f")
    }

    func testFailedReplacePutsTheOriginalBack() throws {
        let source = try file("a/f.txt", "new")
        try file("b/f.txt", "old")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: source.path)
        let result = transfer([source], into: root.appendingPathComponent("b"), kind: .copy, policy: .replace)
        XCTAssertEqual(result.failures.count, 1)
        XCTAssertTrue(result.changes.isEmpty)
        XCTAssertEqual(text("b/f.txt"), "old")
    }

    func testCancelledCopyLeavesNothingBehind() throws {
        let source = try folder("a")
        for index in 0..<20 { try file("a/\(index)") }
        let b = try folder("b")
        let flag = CancellationFlag()
        let result = transfer([source], into: b, kind: .copy, policy: .replace, cancellation: flag) { _, _, _, _ in
            flag.cancel()
        }
        XCTAssertTrue(result.changes.isEmpty)
        XCTAssertEqual(try names("b"), [])
    }

    func testUndoOfTrashRefusesToOverwrite() throws {
        let url = try file("a/f.txt", "old")
        let trashed = operations.moveToTrash([url])
        try file("a/f.txt", "new")
        XCTAssertEqual(operations.revert(trashed.changes).failures.count, 1)
        XCTAssertEqual(text("a/f.txt"), "new")
    }

    func testBrokenLinksCanBeMoved() throws {
        let link = try folder("a").appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(atPath: link.path, withDestinationPath: "/nowhere")
        let b = try folder("b")
        XCTAssertTrue(transfer([link], into: b, kind: .move, policy: .replace).failures.isEmpty)
        XCTAssertEqual(try names("b"), ["link"])
    }

    func testNameLengthCountsCharactersLikeTheDiskDoes() throws {
        let url = try file("a/f.txt")
        let longest = String(repeating: "文", count: 255)
        XCTAssertNoThrow(try operations.rename(url, to: longest))
        XCTAssertEqual(try names("a"), [longest])
        XCTAssertThrowsError(try FileNaming.validate(longest + "文"))
    }

    func testPastedLineBreaksBecomeSpaces() {
        XCTAssertEqual(FileNaming.singleLine("第一行\r\n  第二行\n"), "第一行 第二行")
        XCTAssertEqual(FileNaming.singleLine(" a  b "), " a  b ")
        XCTAssertEqual(FileNaming.singleLine("\n"), "")
    }

    func testPartlyBlockedUndoKeepsOnlyTheBlockedPart() throws {
        let one = try file("a/1.txt", "one"), two = try file("a/2.txt", "two")
        var history = UndoHistory()
        history.record("删除 2 项", operations.moveToTrash([one, two]).changes)
        let blocker = try file("a/1.txt", "blocker")

        var entry = try XCTUnwrap(history.takeUndo())
        history.finishedUndo(entry, operations.revert(entry.changes))
        XCTAssertEqual(text("a/1.txt"), "blocker")
        XCTAssertEqual(text("a/2.txt"), "two")

        try FileManager.default.removeItem(at: blocker)
        entry = try XCTUnwrap(history.takeUndo())
        history.finishedUndo(entry, operations.revert(entry.changes))
        XCTAssertEqual(text("a/1.txt"), "one")
        XCTAssertNil(history.undoTitle)

        while let entry = history.takeRedo() { history.finishedRedo(entry, operations.revert(entry.changes)) }
        XCTAssertEqual(try names("a"), [])
    }

    func testUndoBlockedByPermissionsCanBeRetried() throws {
        let trashed = try file("a/f.txt", "kept"), a = trashed.deletingLastPathComponent()
        let renamed = try operations.rename(file("b/old.txt"), to: "new.txt")
        var history = UndoHistory()
        history.record("重命名", renamed.changes)
        history.record("删除", operations.moveToTrash([trashed]).changes)
        func undo() throws -> OperationResult {
            let entry = try XCTUnwrap(history.takeUndo())
            let result = operations.revert(entry.changes)
            history.finishedUndo(entry, result)
            return result
        }
        func set(_ key: FileAttributeKey, _ value: Any, _ url: URL) throws {
            try FileManager.default.setAttributes([key: value], ofItemAtPath: url.path)
        }
        defer {
            try? set(.posixPermissions, 0o755, a)
            try? set(.immutable, false, renamed.results[0])
        }

        try set(.posixPermissions, 0o555, a)
        XCTAssertEqual(try undo().failures.first?.message, FileOperationError.folderNotWritable("a").errorDescription)
        XCTAssertEqual(history.undoTitle, "删除")
        try set(.posixPermissions, 0o755, a)
        XCTAssertTrue(try undo().failures.isEmpty)
        XCTAssertEqual(text("a/f.txt"), "kept")

        try set(.immutable, true, renamed.results[0])
        XCTAssertEqual(try undo().failures.first?.message, FileOperationError.locked("new.txt").errorDescription)
        XCTAssertEqual(history.undoTitle, "重命名")
        try set(.immutable, false, renamed.results[0])
        XCTAssertTrue(try undo().failures.isEmpty)
        XCTAssertEqual(try names("b"), ["old.txt"])
    }

    func testUndoInsideInaccessibleFolderCanBeRetried() throws {
        let a = try folder("a")
        let created = try operations.createFile(named: "new.txt", in: a)
        let renamed = try operations.rename(file("a/old.txt"), to: "renamed.txt")
        let trashed = operations.moveToTrash([try file("a/f.txt", "kept")])
        let changes = created.changes + renamed.changes + trashed.changes
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: a.path) }

        for mode in [0o000, 0o666] {
            try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: a.path)
            let result = operations.revert(changes)
            XCTAssertEqual(result.failures.map(\.message),
                           Array(repeating: FileOperationError.folderNotWritable("a").errorDescription, count: 3))
            XCTAssertEqual(result.blocked, changes)
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: a.path)
        XCTAssertTrue(operations.revert(changes).failures.isEmpty)
        XCTAssertEqual(try names("a"), ["f.txt", "old.txt"])
    }

    func testVanishedFolderDoesNotBlockOlderUndo() throws {
        let renamed = try operations.rename(file("b/old.txt"), to: "new.txt")
        let trashed = try file("a/f.txt")
        var history = UndoHistory()
        history.record("重命名", renamed.changes)
        history.record("删除", operations.moveToTrash([trashed]).changes)
        try FileManager.default.removeItem(at: trashed.deletingLastPathComponent())

        let entry = try XCTUnwrap(history.takeUndo())
        let result = operations.revert(entry.changes)
        history.finishedUndo(entry, result)
        XCTAssertEqual(result.failures.first?.message, FileOperationError.folderMissing("a").errorDescription)
        XCTAssertEqual(history.undoTitle, "重命名")
    }

    func testUndoOnDisconnectedDiskCanBeRetried() throws {
        let here = try file("a/f.txt"), disk = "QuickFiles-\(UUID().uuidString)"
        let there = URL(fileURLWithPath: "/Volumes/\(disk)/folder/f.txt")
        let changes: [FileChange] = [.moved(from: there, to: here), .moved(from: here, to: there), .created(there)]
        let result = operations.revert(changes)
        XCTAssertEqual(result.failures.map(\.message),
                       Array(repeating: FileOperationError.diskMissing(disk).errorDescription, count: 3))
        XCTAssertEqual(result.blocked, changes)
        XCTAssertEqual(try names("a"), ["f.txt"])
    }

    func testDeletedItemDoesNotWaitForDisk() {
        let gone = root.appendingPathComponent("gone.txt")
        let there = URL(fileURLWithPath: "/Volumes/QuickFiles-\(UUID().uuidString)/gone.txt")
        let result = operations.revert([.moved(from: there, to: gone)])
        XCTAssertEqual(result.failures.count, 1)
        XCTAssertEqual(result.blocked, [])
    }

    func testUndoLeavesAnotherDiskWithTheSameNameAlone() throws {
        // The startup disk is also listed in /Volumes, which makes it usable as an "external" one.
        let disk = try XCTUnwrap(FileManager.default.contentsOfDirectory(atPath: "/Volumes").first {
            URL(fileURLWithPath: "/Volumes/\($0)").resolvingSymlinksInPath().path == "/"
        })
        let made = try file("a/f.txt")
        let onDisk = URL(fileURLWithPath: "/Volumes/\(disk)\(made.path)")
        var history = UndoHistory()
        history.record("新建", [.created(onDisk)])
        let entry = try XCTUnwrap(history.takeUndo())
        XCTAssertNotNil(entry.disks[disk])

        let result = operations.revert(entry.changes, disks: [disk: "another disk"])
        XCTAssertEqual(result.blocked, entry.changes)
        XCTAssertEqual(try names("a"), ["f.txt"])

        history.finishedUndo(entry, result)
        let retry = try XCTUnwrap(history.takeUndo())
        XCTAssertEqual(retry.disks, entry.disks)
        XCTAssertTrue(operations.revert(retry.changes, disks: retry.disks).failures.isEmpty)
        XCTAssertEqual(try names("a"), [])
    }

    func testUndoOfVanishedItemIsNotKept() throws {
        let created = try operations.createFile(named: "f.txt", in: folder("a"))
        try FileManager.default.removeItem(at: created.results[0])
        let result = operations.revert(created.changes)
        XCTAssertEqual(result.failures.count, 1)
        XCTAssertTrue(result.blocked.isEmpty)
    }

    func testPermissionErrorsNameTheObstacle() throws {
        let inside = try file("a/f.txt"), a = inside.deletingLastPathComponent()
        let locked = try file("b/l.txt")
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: a.path)
        try FileManager.default.setAttributes([.immutable: true], ofItemAtPath: locked.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: a.path)
            try? FileManager.default.setAttributes([.immutable: false], ofItemAtPath: locked.path)
        }
        let folderMessage = FileOperationError.folderNotWritable("a").errorDescription
        let lockedMessage = FileOperationError.locked("l.txt").errorDescription
        func message(_ body: () throws -> OperationResult) -> String? {
            do { return try body().failures.first?.message } catch { return error.localizedDescription }
        }
        XCTAssertEqual(message { try operations.createFile(named: "n.txt", in: a) }, folderMessage)
        XCTAssertEqual(message { try operations.createFolder(named: "n", in: a) }, folderMessage)
        XCTAssertEqual(message { try operations.rename(inside, to: "g.txt") }, folderMessage)
        XCTAssertEqual(message { try operations.rename(inside, to: "F.txt") }, folderMessage)
        XCTAssertEqual(message { operations.moveToTrash([inside]) }, folderMessage)
        XCTAssertEqual(message { try operations.rename(locked, to: "g.txt") }, lockedMessage)
        XCTAssertEqual(message { operations.moveToTrash([locked]) }, lockedMessage)
        XCTAssertEqual(try names("a"), ["f.txt"])
    }

    func testNewFolderTakesSelectionAndUndoesAsOneStep() throws {
        let items = [try file("a.txt", "a"), try folder("b"), try folder("未命名文件夹")]
        let made = try operations.createFolder(named: "未命名文件夹", containing: items, in: root)
        XCTAssertEqual(made.results.map(\.lastPathComponent), ["未命名文件夹 2"])
        XCTAssertEqual(try names("未命名文件夹 2"), ["a.txt", "b", "未命名文件夹"])

        let undone = operations.revert(made.changes)
        XCTAssertTrue(undone.failures.isEmpty)
        XCTAssertEqual(try names("").filter { !$0.hasPrefix(".") }, ["a.txt", "b", "未命名文件夹"])

        XCTAssertTrue(operations.revert(undone.changes).failures.isEmpty)
        XCTAssertEqual(try names("未命名文件夹 2"), ["a.txt", "b", "未命名文件夹"])
    }

    func testNewFolderIsNotLeftEmptyWhenNothingCouldBeMoved() throws {
        let made = try operations.createFolder(named: "新", containing: [root.appendingPathComponent("gone")], in: root)
        XCTAssertEqual(made.failures.count, 1)
        XCTAssertTrue(made.changes.isEmpty)
        XCTAssertFalse(FileSystem.exists(root.appendingPathComponent("新")))
    }

    func testNewFileNameKeepsTypedExtension() {
        for (typed, name) in [
            "notes.md.txt": "notes.md", "main.rs.txt": "main.rs", "data.json.txt": "data.json", "notes.txt": "notes.txt",
            "v1.2.txt": "v1.2.txt", "2024.计划.txt": "2024.计划.txt", "notes.md": "notes.md", "Makefile": "Makefile",
        ] {
            XCTAssertEqual(FileNaming.newFileName(typed), name)
        }
    }

    func testUndoKeepsNewFolderWhileAFileCannotGoBack() throws {
        let items = [try file("a.txt", "a"), try file("b.txt", "b")]
        let made = try operations.createFolder(named: "新", containing: items, in: root)
        try file("a.txt", "other")

        let undone = operations.revert(made.changes)
        XCTAssertEqual(undone.failures.count, 1)
        XCTAssertEqual(try names("新"), ["a.txt"])
        XCTAssertEqual(text("a.txt"), "other")
        XCTAssertEqual(text("b.txt"), "b")

        // Once the name is free, undoing again finishes the job.
        try FileManager.default.removeItem(at: root.appendingPathComponent("a.txt"))
        XCTAssertTrue(operations.revert(undone.blocked).failures.isEmpty)
        XCTAssertEqual(text("a.txt"), "a")
        XCTAssertFalse(FileSystem.exists(root.appendingPathComponent("新")))
    }

    func testRedoDoesNotFillAnotherFolderWithTheSameName() throws {
        let made = try operations.createFolder(named: "新", containing: [try file("a.txt", "a")], in: root)
        let undone = operations.revert(made.changes)
        let other = try folder("新")

        let redone = operations.revert(undone.changes)
        XCTAssertEqual(redone.failures.count, 1)
        XCTAssertTrue(redone.changes.isEmpty)
        XCTAssertEqual(try names("新"), [])
        XCTAssertEqual(text("a.txt"), "a")

        try FileManager.default.removeItem(at: other)
        XCTAssertTrue(operations.revert(redone.blocked).failures.isEmpty)
        XCTAssertEqual(try names("新"), ["a.txt"])
    }

    func testRedoWithoutTheTrashedFolderLeavesFilesAlone() throws {
        let made = try operations.createFolder(named: "新", containing: [try file("a.txt", "a")], in: root)
        let undone = operations.revert(made.changes)
        try FileCopier.remove(trashFolder)
        try folder(".trash")
        try folder("新")

        let redone = operations.revert(undone.changes)
        XCTAssertEqual(redone.failures.count, 1)
        XCTAssertTrue(redone.blocked.isEmpty)
        XCTAssertEqual(try names("新"), [])
        XCTAssertEqual(text("a.txt"), "a")
    }

    func testCancelledNewFolderLeavesSelectionInPlace() throws {
        let items = [try file("a.txt"), try file("b.txt")], flag = CancellationFlag()
        flag.cancel()
        let made = try operations.createFolder(named: "新", containing: items, in: root, cancellation: flag)
        XCTAssertTrue(made.changes.isEmpty)
        XCTAssertTrue(items.allSatisfy(FileSystem.exists))
        XCTAssertFalse(FileSystem.exists(root.appendingPathComponent("新")))
    }
}
