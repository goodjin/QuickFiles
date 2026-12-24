import XCTest
@testable import QuickFilesCore

final class BrowsingTests: FolderTestCase {
    func testListingHidesDotfilesAndSortsFoldersFirst() throws {
        try file("a/b10.txt"); try file("a/b2.txt", "longer"); try file("a/.hidden"); try folder("a/z")
        let a = root.appendingPathComponent("a")
        let visible = try DirectoryLister.items(in: a, showHidden: false)
        XCTAssertEqual(DirectoryLister.sorted(visible, by: SortOrder()).map(\.name), ["z", "b2.txt", "b10.txt"])
        XCTAssertEqual(DirectoryLister.sorted(visible, by: SortOrder(key: .size)).map(\.name), ["z", "b10.txt", "b2.txt"])
        XCTAssertEqual(DirectoryLister.sorted(visible, by: SortOrder(ascending: false)).map(\.name), ["z", "b10.txt", "b2.txt"])
        XCTAssertEqual(try DirectoryLister.items(in: a, showHidden: true).count, 4)
    }

    func testListingALinkedFolderKeepsTheLinkPath() throws {
        try file("real/f.txt")
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: root.appendingPathComponent("real"))
        XCTAssertTrue(FileItem(url: link).isFolder)
        XCTAssertEqual(try DirectoryLister.items(in: link, showHidden: false).map(\.url.path), [link.path + "/f.txt"])
    }

    func testHistory() {
        let a = URL(fileURLWithPath: "/a"), b = URL(fileURLWithPath: "/b"), c = URL(fileURLWithPath: "/c")
        var history = NavigationHistory(a)
        history.visit(b)
        history.visit(b)
        history.goBack()
        XCTAssertEqual(history.current, a)
        XCTAssertFalse(history.canGoBack)
        history.goForward()
        XCTAssertEqual(history.current, b)
        history.goBack()
        history.visit(c)
        XCTAssertFalse(history.canGoForward)
    }

    func testReplacingADeletedFolderDoesNotTrapGoingBack() {
        let a = URL(fileURLWithPath: "/a"), parent = URL(fileURLWithPath: "/p"), gone = URL(fileURLWithPath: "/p/gone")
        var history = NavigationHistory(a)
        history.visit(parent)
        history.visit(gone)
        history.visit(URL(fileURLWithPath: "/c"))
        history.goBack()
        history.replaceCurrent(with: parent)
        XCTAssertEqual(history.current, parent)
        history.goBack()
        XCTAssertEqual(history.current, a)
    }

    func testFolderStore() throws {
        let suite = "QuickFilesTests-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let a = try folder("a"), b = try folder("b")
        let store = FolderStore(defaults: defaults, initialFavorites: [a])
        store.addFavorite(b); store.addFavorite(b); store.removeFavorite(a)
        XCTAssertEqual(store.favorites.map(\.path), [b.path])
        XCTAssertEqual(FolderStore(defaults: defaults, initialFavorites: [a]).favorites.map(\.path), [b.path])
        store.noteVisit(a); store.noteVisit(b); store.noteVisit(a)
        XCTAssertEqual(store.recents.map(\.path), [a.path, b.path])
        try FileManager.default.removeItem(at: b)
        XCTAssertEqual(store.recents.map(\.path), [a.path])
    }

    func testJumpDestinations() throws {
        let a = try folder("a"), f = try file("a/f.txt")
        func go(_ text: String) -> PathJump.Destination? {
            PathJump.destination(for: text, relativeTo: a, home: root)
        }
        XCTAssertEqual(go("~/a"), .folder(a.standardizedFileURL))
        XCTAssertEqual(go("..").map(path), root.path)
        XCTAssertEqual(go("f.txt").map(path), f.path)
        XCTAssertEqual(go("'\(f.path)'").map(path), f.path)
        XCTAssertEqual(go(f.absoluteString).map(path), f.path)
        XCTAssertNil(go("missing"))
        XCTAssertNil(go("  "))
    }

    func testJumpSuggestions() throws {
        try folder("work/Documents"); try folder("work/docs-old"); try folder("work/my docs"); try folder("work/其他")
        try file("work/doc.txt")
        let work = root.appendingPathComponent("work")
        func suggest(_ text: String, known: [URL] = []) -> [String] {
            PathJump.suggestions(for: text, relativeTo: work, home: root, known: known).map(\.lastPathComponent)
        }
        XCTAssertEqual(suggest("doc"), ["docs-old", "Documents", "my docs"])
        XCTAssertEqual(suggest("dcm"), ["Documents"])
        XCTAssertEqual(suggest("~/work/其"), ["其他"])
        XCTAssertEqual(suggest("./").count, 4)
        XCTAssertEqual(suggest("proj", known: [URL(fileURLWithPath: "/x/Projects")]), ["Projects"])
    }

    func testHistorySkipsDeletedFolders() {
        let a = URL(fileURLWithPath: "/a"), b = URL(fileURLWithPath: "/a/b"), c = URL(fileURLWithPath: "/c")
        let exists: (URL) -> Bool = { $0 != b }
        var history = NavigationHistory(a)
        history.visit(b); history.visit(c)
        history.goBack(where: exists)
        XCTAssertEqual(history.current, a)
        XCTAssertFalse(history.canGoBack)
        history.goForward(where: exists)
        XCTAssertEqual(history.current, c)

        history = NavigationHistory(c)
        history.visit(a); history.visit(b)
        history.replaceCurrent(with: a)
        history.goBack(where: exists)
        XCTAssertEqual(history.current, c)
        history.goForward(where: exists)
        XCTAssertEqual(history.current, a)
        XCTAssertFalse(history.canGoForward)
    }

    func testTypedPathsUseNamesOnDisk() throws {
        let docs = try folder("My Docs"), home = FileSystem.withNamesOnDisk(root)
        func go(_ text: String) -> String? { PathJump.destination(for: text, relativeTo: home, home: home).map(path) }
        let expected = home.appendingPathComponent("My Docs").path
        XCTAssertEqual(go(docs.path.replacingOccurrences(of: " ", with: "\\ ")), expected)
        try XCTSkipUnless(FileSystem.isDirectory(home.appendingPathComponent("my docs")), "case-sensitive disk")
        XCTAssertEqual(go("~/my docs"), expected)
        try folder("My Docs/sub")
        let suggested = PathJump.suggestions(for: "~/my docs/s", relativeTo: home, home: home, known: [])
        XCTAssertEqual(suggested.map(\.path), [expected + "/sub"])
    }

    func testPinyin() throws {
        try folder("work/项目资料"); try folder("work/旅行"); try folder("work/2024年报"); try folder("work/xmas")
        func suggest(_ text: String) -> [String] {
            PathJump.suggestions(for: text, relativeTo: root.appendingPathComponent("work"), home: root, known: []).map(\.lastPathComponent)
        }
        XCTAssertEqual(suggest("xiangmu"), ["项目资料"])
        XCTAssertEqual(suggest("xm"), ["xmas", "项目资料"])
        XCTAssertEqual(suggest("ziliao"), ["项目资料"])
        XCTAssertEqual(suggest("lvx"), ["旅行"])
        XCTAssertEqual(suggest("nianbao"), ["2024年报"])
        XCTAssertTrue(Pinyin.hasPrefix("项目资料", "xiang"))
        XCTAssertTrue(Pinyin.hasPrefix("项目资料", "项"))
        XCTAssertFalse(Pinyin.hasPrefix("项目资料", "ziliao"))
    }

    func testUndoHistory() {
        var history = UndoHistory()
        let change = FileChange.created(URL(fileURLWithPath: "/a"))
        history.record("空", [])
        XCTAssertNil(history.undoTitle)
        history.record("新建", [change])
        let entry = history.takeUndo()!
        var result = OperationResult()
        result.changes = [change]
        history.finishedUndo(entry.title, result)
        XCTAssertEqual(history.redoTitle, "新建")
        history.record("移动", [change])
        XCTAssertNil(history.redoTitle)
    }

    private func path(_ destination: PathJump.Destination) -> String {
        switch destination {
        case .folder(let url), .file(let url): return url.path
        }
    }
}
