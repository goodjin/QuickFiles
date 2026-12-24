import XCTest
@testable import QuickFilesCore

final class SessionTests: XCTestCase {
    private let suite = "SessionTests"
    private var defaults: UserDefaults!

    override func setUp() {
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
    }

    override func tearDown() { defaults.removePersistentDomain(forName: suite) }

    func testRestoresEverythingSaved() {
        let session = Session(
            panes: [
                .init(tabs: ["/a", "/b"], activeTab: 1, sort: SortOrder(key: .modified, ascending: false)),
                .init(tabs: ["/c"], activeTab: 0, sort: SortOrder()),
            ],
            activePane: 1, split: 0.3
        )
        session.save(to: defaults)
        XCTAssertEqual(Session.load(from: defaults), session)
    }

    func testReadsSessionSavedBeforeSplitAndSort() {
        let old = #"{"activePane":0,"panes":[{"tabs":["/a","/b"],"activeTab":1}]}"#
        defaults.set(Data(old.utf8), forKey: "session")
        XCTAssertEqual(Session.load(from: defaults), Session(panes: [.init(tabs: ["/a", "/b"], activeTab: 1)], activePane: 0))
    }

    func testFallsBackToHomeWithoutUsableSession() {
        let home = Session(folder: FileManager.default.homeDirectoryForCurrentUser)
        XCTAssertEqual(Session.load(from: defaults), home)
        Session(panes: [.init(tabs: [], activeTab: 0)], activePane: 0).save(to: defaults)
        XCTAssertEqual(Session.load(from: defaults), home)
    }
}
