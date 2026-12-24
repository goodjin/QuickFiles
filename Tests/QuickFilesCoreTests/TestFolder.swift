import XCTest
@testable import QuickFilesCore

class FolderTestCase: XCTestCase {
    var root: URL!
    var trashFolder: URL!
    var operations: FileOperations!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath()
            .appendingPathComponent("QuickFilesTests-\(UUID().uuidString)")
        trashFolder = root.appendingPathComponent(".trash")
        try FileManager.default.createDirectory(at: trashFolder, withIntermediateDirectories: true)
        operations = FileOperations(trash: { [trashFolder] url in
            let target = trashFolder!.appendingPathComponent(UUID().uuidString)
            try FileManager.default.moveItem(at: url, to: target)
            return target
        })
    }

    override func tearDownWithError() throws {
        try FileCopier.remove(root)
    }

    /// Transfers with every collision confirmed, as when the user answers the dialog.
    func transfer(
        _ sources: [URL], into folder: URL, kind: TransferKind, policy: ConflictPolicy,
        cancellation: CancellationFlag = CancellationFlag(), progress: @escaping FileOperations.Progress = { _, _, _, _ in }
    ) -> OperationResult {
        operations.transfer(sources, into: folder, kind: kind, policy: policy, confirmed: sources,
                            cancellation: cancellation, progress: progress)
    }

    @discardableResult
    func folder(_ path: String) throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @discardableResult
    func file(_ path: String, _ text: String = "x") throws -> URL {
        let url = root.appendingPathComponent(path)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
        return url
    }

    func text(_ path: String) -> String? {
        try? String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    func names(_ path: String) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent(path).path).sorted()
    }
}
