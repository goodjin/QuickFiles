import XCTest
@testable import QuickFilesCore

final class PreviewTests: FolderTestCase {
    private func write(_ name: String, _ data: Data) throws -> URL {
        let url = root.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    private func text(_ preview: FilePreview) -> String? {
        if case .text(let text) = preview.content { return text } else { return nil }
    }

    // MARK: Choosing a preview

    func testFormatsWithTwoViewsSwitchBetweenSourceAndRendered() throws {
        for (name, content) in [("a.html", "<b>x</b>"), ("a.md", "# x"), ("a.svg", "<svg/>"), ("a.CSV", "a,b\n1,2"), ("a.json", "{}")] {
            let url = try file(name, content)
            XCTAssertEqual(text(FilePreview.load(url, showsSource: true)), content)
            switch (FilePreview.load(url, showsSource: false).content, PreviewFormat(url: url)!) {
            case (.web(let shown), let format): XCTAssertEqual(shown, format)
            case (.table, .csv), (.json, .json): break
            default: XCTFail("\(name) was not rendered")
            }
        }
    }

    func testOtherFilesAreTextOrLeftToTheSystem() throws {
        XCTAssertEqual(text(FilePreview.load(try file("Makefile", "all:\n\techo"), showsSource: false)), "all:\n\techo")
        // The system takes .ts for a video format.
        XCTAssertEqual(text(FilePreview.load(try file("index.ts", "let a = 1"), showsSource: false)), "let a = 1")
        for url in [try write("a.bin", Data([1, 0, 2])), try file("a.rtf", "{\\rtf1 x}"), try file("a.pdf", "%PDF-1.4"), try folder("d")] {
            guard case .quickLook = FilePreview.load(url, showsSource: false).content else { return XCTFail(url.path) }
        }
    }

    func testUnreadableEmptyAndSpecialFilesShowAMessage() throws {
        let pipe = root.appendingPathComponent("pipe.txt")
        XCTAssertEqual(mkfifo(pipe.path, 0o600), 0)
        let locked = try file("locked.html", "x")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: locked.path)
        guard case .message("没有读取这个文件的权限") = FilePreview.load(locked, showsSource: false).content else { return XCTFail() }
        for url in [pipe, locked, try file("empty.csv", ""), root.appendingPathComponent("missing")] {
            guard case .message = FilePreview.load(url, showsSource: false).content else { return XCTFail(url.path) }
        }
    }

    func testLargeTextIsCutAndSaysSo() throws {
        // Lines of 7 bytes, so the limit falls inside a character.
        let lines = FilePreview.maxTextSize / 7
        let preview = FilePreview.load(try file("big.txt", String(repeating: "汉汉\n", count: lines + 10)), showsSource: false)
        XCTAssertEqual(text(preview)?.count, lines * 3)
        XCTAssertNotNil(preview.notice)
    }

    func testHugeLinesAreCutEarlier() throws {
        let limit = FilePreview.maxLongLineTextSize
        let minified = FilePreview.load(try file("a.js", String(repeating: "a", count: limit * 2)), showsSource: false)
        XCTAssertEqual(text(minified)?.count, limit)
        XCTAssertNotNil(minified.notice)
        let normal = FilePreview.load(try file("b.js", String(repeating: "abc\n", count: limit)), showsSource: false)
        XCTAssertEqual(text(normal)?.count, limit * 4)
        XCTAssertNil(normal.notice)
    }

    func testLongJSONListsAreSplitIntoRanges() throws {
        let list = "[" + (0..<2500).map(String.init).joined(separator: ",") + "]"
        let groups = try JSONNode.parse(list)[0].groupedChildren
        XCTAssertEqual(groups.map(\.key), ["0 – 999", "1000 – 1999", "2000 – 2499"])
        XCTAssertEqual(groups.map(\.groupedChildren.count), [1000, 1000, 500])
        XCTAssertEqual(try JSONNode.parse("[1,2]")[0].groupedChildren.map(\.key), [nil, nil])
    }

    func testBrokenJSONFallsBackToItsSource() throws {
        let preview = FilePreview.load(try file("a.json", "{\n\"a\": 1,\n}"), showsSource: false)
        XCTAssertEqual(text(preview), "{\n\"a\": 1,\n}")
        XCTAssertEqual(preview.notice, "第 3 行的 JSON 格式有误，已显示源码")
    }

    // MARK: Encodings

    func testDecodesChineseEncodings() {
        for encoding in [String.Encoding.utf8, .gb18030] {
            XCTAssertEqual(TextDecoder.decode("姓名,城市".data(using: encoding)!), "姓名,城市")
        }
        XCTAssertEqual(TextDecoder.decode(Data([0xFF, 0xFE]) + "姓名".data(using: .utf16LittleEndian)!), "姓名")
        XCTAssertEqual(TextDecoder.decode(Data([0xEF, 0xBB, 0xBF]) + Data("a".utf8)), "a")
        XCTAssertEqual(TextDecoder.decode(Data("a汉".utf8.dropLast()), isTruncated: true), "a")
        XCTAssertEqual(TextDecoder.decode("a汉字汉字".data(using: .gb18030)!.dropLast(), isTruncated: true), "a汉字汉")
    }

    // MARK: CSV

    func testCSVQuotesLineEndingsAndUnevenRows() {
        let table = DelimitedText("name,note\r\n\"Li, Lei\",\"said \"\"hi\"\"\nthere\"\r\n\r\nx\r\na,,c,")
        XCTAssertEqual(table.header, ["name", "note"])
        XCTAssertEqual(table.rows, [["Li, Lei", "said \"hi\"\nthere"], ["x"], ["a", "", "c", ""]])
        XCTAssertEqual(table.columnCount, 4)
        XCTAssertEqual(DelimitedText("a\rb").rows, [["b"]])
        XCTAssertEqual(DelimitedText("a,b\n\"open, 1").rows, [["open, 1"]])
        XCTAssertEqual(DelimitedText("").columnCount, 0)
        let blanks = DelimitedText("\"\"\r\na\r\n\r\n\"\"\r\n")
        XCTAssertEqual(blanks.header, [""])
        XCTAssertEqual(blanks.rows, [["a"], [""]])
    }

    func testCSVSeparatorIsGuessed() {
        XCTAssertEqual(DelimitedText("a;b;\"1,2,3\"\n").header, ["a", "b", "1,2,3"])
        XCTAssertEqual(DelimitedText("a\tb").header, ["a", "b"])
        XCTAssertEqual(DelimitedText("a,b\tc", separator: UInt8(ascii: "\t")).header, ["a,b", "c"])
    }

    func testCopiedCSVRowsKeepTheirCells() {
        let table = DelimitedText("h\nplain,5\" pipe,\"a\tb\"\n\"one\r\ntwo\",\"\"\"x\"\"\"\nlast")
        XCTAssertEqual(table.copyText(of: [0, 1]), "plain\t5\" pipe\t\"a\tb\"\n\"one\r\ntwo\"\t\"\"\"x\"\"\"")
    }

    func testCSVLimits() {
        let cut = DelimitedText("h\n1\n2\n3", maxRows: 2)
        XCTAssertEqual(cut.rows, [["1"], ["2"]])
        XCTAssertTrue(cut.isCut)
        XCTAssertFalse(DelimitedText("h\n1\n2", maxRows: 2).isCut)
        XCTAssertFalse(DelimitedText("h\n1\n2\n\n", maxRows: 2).isCut)
        XCTAssertEqual(DelimitedText("h\n10\n2", isTruncated: true).rows, [["10"]])
    }

    func testWideCSVSaysThatColumnsAreMissing() throws {
        let limit = FilePreview.maxTableColumns
        for (count, notice) in [(limit, nil), (limit + 1, "文件较大，只显示前 \(limit) 列")] {
            let url = try file("\(count).csv", String(repeating: "x,", count: count - 1) + "x")
            XCTAssertEqual(FilePreview.load(url, showsSource: false).notice, notice)
        }
    }

    // MARK: JSON

    func testJSONKeepsKeyOrderAndNumbersAsWritten() throws {
        let root = try JSONNode.parse(#"{"z": 1.10, "a": 12345678901234567890, "s": "汉\n\ud83d\ude00\"", "l": [true, null, {}]}"#)[0]
        XCTAssertEqual(root.children.map(\.key), ["z", "a", "s", "l"])
        guard case .number("1.10") = root.children[0].value, case .number("12345678901234567890") = root.children[1].value,
              case .string("汉\n😀\"") = root.children[2].value, case .bool(true) = root.children[3].children[0].value
        else { return XCTFail() }
        XCTAssertEqual(root.children[3].children.count, 3)
    }

    func testJSONRejectsWhatIsNotJSON() {
        for text in ["", "{", "[1,]", "{\"a\" 1}", "01", "1.", "tru", "\"a", "\"\\x\"", "\"\\u12g4\"", "1 2",
                     String(repeating: "[", count: 100_000)] {
            XCTAssertThrowsError(try JSONNode.parse(text), text.prefix(20).description)
        }
    }

    func testJSONLines() throws {
        XCTAssertEqual(try JSONNode.parse("{\"a\":1}\n{\"a\":2}\n", allowsMany: true).count, 2)
    }

    func testJSONLinesNeedOneValuePerLine() {
        for text in ["01", "{} {}", "1\n2 3"] { XCTAssertThrowsError(try JSONNode.parse(text, allowsMany: true), text) }
    }

    // MARK: Pages

    private func html(_ url: URL, _ format: PreviewFormat) throws -> String {
        String(decoding: try PreviewPage.response(to: PreviewPage.address(of: url, as: format)).data, as: UTF8.self)
    }

    func testMarkdownPage() throws {
        let page = try html(file("a.md", "---\r\ntitle: <x>\r\n---\r\n# 标题\n\n| a | b |\n|---|---|\n| 1 | 2 |\n\n- [x] ok\n\n~~no~~"), .markdown)
        for part in ["title: &lt;x&gt;</code>", "<h1>标题</h1>", "<td>1</td>", "checkbox", "<del>no</del>"] {
            XCTAssertTrue(page.contains(part), part)
        }
        XCTAssertTrue(MarkdownRenderer.html(from: "---\nno end").contains("<hr />"))
    }

    func testAddressesRoundTripUnusualNames() throws {
        let url = try file("a b/100% #1?汉.html", "<p>x</p>")
        XCTAssertEqual(PreviewPage.file(at: PreviewPage.address(of: url, as: .html))?.path, url.path)
        XCTAssertEqual(try html(url, .html), "<p>x</p>")
        XCTAssertNil(PreviewPage.file(at: URL(string: "https://local/etc/hosts")!))
    }

    func testHTMLInAnOlderEncoding() throws {
        let plain = try write("a.html", "<p>汉字</p>".data(using: .gb18030)!)
        XCTAssertEqual(try html(plain, .html), "<p>汉字</p>")
        let named = try write("b.html", "<meta charset=big5><p>".data(using: .ascii)! + Data([0xA4, 0xA4]))
        XCTAssertEqual(try PreviewPage.response(to: PreviewPage.address(of: named, as: .html)).contentType, "text/html")
    }

    func testPagesNeverReadPipesOrFolders() throws {
        let pipe = root.appendingPathComponent("pipe.png")
        XCTAssertEqual(mkfifo(pipe.path, 0o600), 0)
        XCTAssertThrowsError(try PreviewPage.response(to: PreviewPage.address(of: pipe)))
        XCTAssertThrowsError(try PreviewPage.response(to: PreviewPage.address(of: root)))
    }
}
