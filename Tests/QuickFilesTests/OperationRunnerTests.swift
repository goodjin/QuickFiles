import XCTest
@testable import QuickFiles
@testable import QuickFilesCore

final class OperationRunnerTests: XCTestCase {
    private let runner = OperationRunner()

    private func perform(_ title: String, then done: @escaping () -> Void = {}) {
        runner.perform(title, status: title, in: nil, work: { _, _ in
            let url = URL(fileURLWithPath: "/\(title)")
            return .single(.created(url), result: url)
        }, completion: { _ in done() })
    }

    private func order(answering confirmed: Bool) -> [String] {
        var finished: [String] = [], answer: ((Bool) -> Void)?
        let created = expectation(description: "created")
        runner.ask({ answer = $0 }, then: { self.perform("改名") { finished.append("改名") } })
        perform("新建") { finished.append("新建"); created.fulfill() }
        XCTAssertNil(runner.undoTitle)
        answer?(confirmed)
        wait(for: [created], timeout: 5)
        return finished
    }

    func testActionsWaitBehindAnOpenQuestion() {
        XCTAssertEqual(order(answering: true), ["改名", "新建"])
        XCTAssertEqual(runner.undoTitle, "新建")
    }

    func testActionsContinueWhenTheAnswerIsNo() {
        XCTAssertEqual(order(answering: false), ["新建"])
    }

    func testCancellingDropsWaitingActions() {
        var finished: [String] = []
        let idle = expectation(description: "idle")
        perform("撤销") { finished.append("撤销") }
        perform("删除") { finished.append("删除") }
        runner.cancel()
        runner.whenIdle { idle.fulfill() }
        wait(for: [idle], timeout: 5)
        XCTAssertEqual(finished, ["撤销"])
        XCTAssertFalse(runner.isBusy)
    }

    func testCancellingReachesTheRunningAction() {
        let started = expectation(description: "started"), idle = expectation(description: "idle")
        let cancelled = DispatchSemaphore(value: 0)
        var wasCancelled = false
        runner.perform("新建", status: "新建", in: nil, work: { _, flag in
            started.fulfill()
            _ = cancelled.wait(timeout: .now() + 5)
            wasCancelled = flag.isCancelled
            return OperationResult()
        })
        wait(for: [started], timeout: 5)
        runner.cancel()
        cancelled.signal()
        runner.whenIdle { idle.fulfill() }
        wait(for: [idle], timeout: 5)
        XCTAssertTrue(wasCancelled)
    }
}
