import XCTest
@testable import QuickFilesCore

final class FileCategoryTests: XCTestCase {
    func testCategoriesByExtension() {
        let expected: [String: FileCategory] = [
            "swift": .code, "ts": .code, "json": .code, "sh": .code, "png": .image, "heic": .image,
            "mp4": .media, "mp3": .media, "zip": .archive, "dmg": .archive, "pdf": .document,
            "md": .document, "txt": .document, "app": .app, "": .other, "nosuchtype": .other,
        ]
        for (name, category) in expected {
            XCTAssertEqual(FileCategory.category(forExtension: name), category, name)
        }
    }

    func testFolderWinsOverExtension() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).png")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        XCTAssertEqual(FileCategory(FileItem(url: folder)), .folder)
    }
}
