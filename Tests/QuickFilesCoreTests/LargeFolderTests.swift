import XCTest
@testable import QuickFilesCore

final class LargeFolderTests: FolderTestCase {
    /// The fast listing must report exactly what reading each file on its own reports.
    func testFastListingMatchesReadingEachFile() throws {
        let manager = FileManager.default
        let a = try folder("a")
        for name in ["photo.PNG", "note.txt", "README", "plain", "archive.tar.gz", ".hidden", ".txt", "文件.pdf", "a:b.txt"] {
            try file("a/\(name)", name)
        }
        try folder("a/sub"); try folder("a/Tool.app"); try folder("a/dotted.folder"); try folder("a/.config")
        try file("a/run", "#!/bin/sh")
        try manager.setAttributes([.posixPermissions: 0o755], ofItemAtPath: a.appendingPathComponent("run").path)
        try manager.setAttributes([.modificationDate: Date(timeIntervalSince1970: 1.5)], ofItemAtPath: a.appendingPathComponent("plain").path)
        XCTAssertEqual(chflags(try file("a/flagged.txt").path, UInt32(UF_HIDDEN)), 0)
        for (link, target) in [("toFolder", "sub"), ("toFile", "note.txt"), ("broken", "missing")] {
            try manager.createSymbolicLink(atPath: a.appendingPathComponent(link).path, withDestinationPath: target)
        }

        for showHidden in [true, false] {
            let fast = try XCTUnwrap(BulkListing.items(in: a, showHidden: showHidden)).sorted { $0.name < $1.name }
            let slow = try manager.contentsOfDirectory(atPath: a.path)
                .map { FileItem(url: a.appendingPathComponent($0)) }
                .filter { showHidden || !$0.isHidden }
                .sorted { $0.name < $1.name }
            XCTAssertEqual(fast.map(\.name), slow.map(\.name))
            for (x, y) in zip(fast, slow) {
                XCTAssertEqual(x.url.path, y.url.path)
                XCTAssertEqual([x.isFolder, x.isHidden], [y.isFolder, y.isHidden], x.name)
                XCTAssertEqual(x.size, y.size, x.name)
                XCTAssertEqual(x.kind, y.kind, x.name)
                XCTAssertEqual(x.modified?.timeIntervalSince1970 ?? 0, y.modified?.timeIntervalSince1970 ?? 0, accuracy: 0.001, x.name)
            }
        }
    }

    func testListingAMissingFolderFails() {
        XCTAssertThrowsError(try DirectoryLister.items(in: root.appendingPathComponent("missing"), showHidden: true))
    }

    func testOnlyFilesThatLookAlikeShareAnIcon() throws {
        for name in ["a/1.txt", "a/2.txt", "a/3.pdf", "a/custom.txt"] { try file(name) }
        try folder("a/sub"); try folder("a/Tool.app")
        var finderInfo = [UInt8](repeating: 0, count: 32)
        finderInfo[8] = 0x04 // has a custom icon
        XCTAssertEqual(setxattr(root.appendingPathComponent("a/custom.txt").path, "com.apple.FinderInfo", finderInfo, 32, 0, 0), 0)
        let items = try DirectoryLister.items(in: root.appendingPathComponent("a"), showHidden: false)
        let groups = Dictionary(uniqueKeysWithValues: items.map { ($0.name, $0.iconGroup) })
        XCTAssertNotNil(groups["1.txt"]!)
        XCTAssertEqual(groups["1.txt"]!, groups["2.txt"]!)
        XCTAssertNotEqual(groups["1.txt"]!, groups["3.pdf"]!)
        for name in ["custom.txt", "sub", "Tool.app"] { XCTAssertNil(groups[name]!, name) }
    }

    func testSortingManyItemsMatchesStandardOrder() {
        let stems = ["file", "File", "文件", "重庆", "é", "e", "ａ", "a b", "a-b", "_x", "ß", "😀", ""]
        let kinds = ["文本", "PDF", "image"]
        let items: [FileItem] = (0..<6000).map { i in
            let isFolder = i % 10 == 0
            let name = stems[i * 7 % stems.count] + String(i * 7919 % 6000)
            let modified: Date? = i % 9 == 0 ? nil : Date(timeIntervalSince1970: Double(i % 40))
            return FileItem(
                folder: root, name: name, isFolder: isFolder, isHidden: false,
                size: isFolder ? nil : Int64(i % 50), modified: modified, kind: kinds[i % 3], iconGroup: nil
            )
        }
        func compare(_ a: FileItem, _ b: FileItem, _ key: SortKey) -> ComparisonResult {
            switch key {
            case .name: return a.name.localizedStandardCompare(b.name)
            case .modified: return (a.modified ?? .distantPast).compare(b.modified ?? .distantPast)
            case .size: return NSNumber(value: a.size ?? -1).compare(NSNumber(value: b.size ?? -1))
            case .kind: return a.kind.localizedStandardCompare(b.kind)
            }
        }
        for key in [SortKey.name, .modified, .size, .kind] {
            for ascending in [true, false] {
                let expected = items.sorted { a, b in
                    if a.isFolder != b.isFolder { return a.isFolder }
                    let result = compare(a, b, key)
                    if result == .orderedSame { return a.name.localizedStandardCompare(b.name) == .orderedAscending }
                    return (result == .orderedAscending) == ascending
                }
                let sorted = DirectoryLister.sorted(items, by: SortOrder(key: key, ascending: ascending))
                XCTAssertEqual(sorted.map(\.name), expected.map(\.name), "\(key) \(ascending)")
            }
        }
    }

    func testSimplifiedChineseSortsTheSameInEveryRegion() {
        let names = ["重庆", "阿", "中", "测试", "文件10", "文件9", "a", "A", "あ", "é", "1"].map { $0 as CFString }
        let us = Locale(identifier: "zh-Hans_US"), fast = NameComparator(collationOrder: nil, languages: ["zh-Hans-US"])
        for a in names {
            for b in names {
                let expected = (a as String).compare(
                    b as String, options: [.caseInsensitive, .numeric, .widthInsensitive, .forcedOrdering], range: nil, locale: us
                )
                XCTAssertEqual(fast.compare(a, b), expected, "\(a) \(b)")
            }
        }
    }

    func testNamesFollowTheFirstLanguageOrTheChosenOrder() {
        func sorted(_ order: String?, _ languages: [String]) -> [String] {
            let names = NameComparator(collationOrder: order, languages: languages)
            return ["icons", "目标", "阿"].sorted { names.compare($0 as CFString, $1 as CFString) == .orderedAscending }
        }
        XCTAssertEqual(sorted(nil, ["en-US", "zh-Hans-US"]), ["icons", "目标", "阿"])
        XCTAssertEqual(sorted(nil, ["zh-Hans-US", "en-US"]), ["阿", "目标", "icons"])
        XCTAssertEqual(sorted("zh-Hans", ["en-US"]), ["阿", "目标", "icons"])
    }
}
