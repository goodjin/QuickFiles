import XCTest
@testable import QuickFilesCore

final class FileOperationsTests: FolderTestCase {
    /// Transfers with every collision confirmed, as when the user answers the dialog.
    private func transfer(
        _ sources: [URL], into folder: URL, kind: TransferKind, policy: ConflictPolicy,
        cancellation: CancellationFlag = CancellationFlag(), progress: FileOperations.Progress = { _, _, _ in }
    ) -> OperationResult {
        operations.transfer(sources, into: folder, kind: kind, policy: policy, confirmed: sources,
                            cancellation: cancellation, progress: progress)
    }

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
        history.finishedUndo(entry.title, operations.revert(entry.changes))
        XCTAssertEqual(history.undoTitle, "删除")
        XCTAssertNil(history.redoTitle)

        try FileManager.default.removeItem(at: url)
        entry = history.takeUndo()!
        history.finishedUndo(entry.title, operations.revert(entry.changes))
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
        let result = transfer([source], into: b, kind: .copy, policy: .replace, cancellation: flag) { _, _, _ in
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
}
