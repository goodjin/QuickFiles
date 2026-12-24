import AppKit
import QuickFilesCore

/// Runs file operations off the main thread, one at a time, and owns the undo history.
final class OperationRunner {
    static let shared = OperationRunner()
    static let didChange = Notification.Name("OperationRunnerDidChange")

    typealias Work = (FileOperations, CancellationFlag) -> OperationResult

    private let queue = DispatchQueue(label: "QuickFiles.operations", qos: .userInitiated)
    private let operations = FileOperations()
    private var history = UndoHistory()
    private var cancellation = CancellationFlag()
    private var idleHandlers: [() -> Void] = []

    private(set) var isBusy = false
    /// What is running right now, e.g. "正在拷贝 2/10：照片".
    private(set) var status: String?

    var undoTitle: String? { isBusy ? nil : history.undoTitle }
    var redoTitle: String? { isBusy ? nil : history.redoTitle }

    func cancel() {
        guard isBusy else { return }
        cancellation.cancel()
        update("正在取消…")
    }

    /// Calls `handler` once nothing is running any more.
    func whenIdle(_ handler: @escaping () -> Void) { isBusy ? idleHandlers.append(handler) : handler() }

    // MARK: Actions

    func perform(
        _ title: String, status: String, in window: NSWindow?,
        work: @escaping (FileOperations) throws -> OperationResult,
        completion: @escaping (OperationResult) -> Void = { _ in }
    ) {
        run(status, window, work: { operations, _ in
            do {
                return try work(operations)
            } catch {
                var result = OperationResult()
                result.failures = [FileFailure(url: URL(fileURLWithPath: "/"), message: error.localizedDescription)]
                return result
            }
        }, completion: { [self] result in
            history.record(title, result.changes)
            completion(result)
        })
    }

    func transfer(
        _ sources: [URL], into folder: URL, kind: TransferKind, in window: NSWindow?,
        completion: @escaping (OperationResult) -> Void = { _ in }
    ) {
        guard !sources.isEmpty else { return }
        guard !isBusy else { return showBusy(in: window) }
        let verb = kind == .copy ? "拷贝" : "移动"
        let title = sources.count == 1 ? "\(verb)“\(sources[0].lastPathComponent)”" : "\(verb) \(sources.count) 项"
        let conflicts = operations.conflicts(sources, into: folder, kind: kind)
        let hasFolder = conflicts.contains { FileSystem.isDirectory(folder.appendingPathComponent($0.lastPathComponent)) }
        askAboutConflicts(conflicts, hasFolder: hasFolder, in: window) { [self] policy in
            run("正在\(verb)…", window, work: { [self] operations, cancellation in
                operations.transfer(sources, into: folder, kind: kind, policy: policy, confirmed: conflicts,
                                    cancellation: cancellation, progress: progress("正在\(verb)", cancellation))
            }, completion: { [self] result in
                history.record(title, result.changes)
                completion(result)
            })
        }
    }

    func undo(in window: NSWindow?, completion: @escaping (OperationResult) -> Void) {
        guard !isBusy, let entry = history.takeUndo() else { return NSSound.beep() }
        run("正在撤销\(entry.title)…", window, work: { [self] operations, cancellation in
            operations.revert(entry.changes, cancellation: cancellation, progress: progress("正在撤销", cancellation))
        },
            completion: { [self] result in
                history.finishedUndo(entry.title, result)
                completion(result)
            })
    }

    func redo(in window: NSWindow?, completion: @escaping (OperationResult) -> Void) {
        guard !isBusy, let entry = history.takeRedo() else { return NSSound.beep() }
        run("正在重做\(entry.title)…", window, work: { [self] operations, cancellation in
            operations.revert(entry.changes, cancellation: cancellation, progress: progress("正在重做", cancellation))
        },
            completion: { [self] result in
                history.finishedRedo(entry.title, result)
                completion(result)
            })
    }

    // MARK: Running

    private func run(
        _ status: String, _ window: NSWindow?, work: @escaping Work,
        completion: @escaping (OperationResult) -> Void
    ) {
        guard !isBusy else {
            return showBusy(in: window)
        }
        isBusy = true
        let flag = CancellationFlag()
        cancellation = flag
        update(status)
        queue.async { [self] in
            let result = work(operations, flag)
            DispatchQueue.main.async { [self] in
                isBusy = false
                update(nil)
                completion(result)
                report(result.failures, in: window)
                let handlers = idleHandlers
                idleHandlers = []
                handlers.forEach { $0() }
            }
        }
    }

    /// Turns progress into status text, a few times a second at most.
    private func progress(_ verb: String, _ flag: CancellationFlag) -> FileOperations.Progress {
        var last = Date.distantPast
        return { [self] done, total, name, fraction in
            guard Date().timeIntervalSince(last) > 0.1 else { return }
            last = Date()
            let count = total == 1 ? "" : " \(done + 1)/\(total)"
            let percent = fraction > 0 ? "（\(Int(fraction * 100))%）" : ""
            DispatchQueue.main.async { [self] in
                guard flag === cancellation, !flag.isCancelled else { return }
                update("\(verb)\(count)：\(name)\(percent)")
            }
        }
    }

    private func showBusy(in window: NSWindow?) {
        showAlert("请等当前的文件操作完成。", "一次只能进行一个文件操作。", in: window)
    }

    private func update(_ text: String?) {
        // A late progress message must not outlive its operation.
        status = isBusy ? text : nil
        NotificationCenter.default.post(name: Self.didChange, object: self)
    }

    // MARK: Alerts

    private func askAboutConflicts(_ conflicts: [URL], hasFolder: Bool, in window: NSWindow?, then proceed: @escaping (ConflictPolicy) -> Void) {
        guard !conflicts.isEmpty else { return proceed(.keepBoth) }
        let alert = NSAlert()
        alert.messageText = conflicts.count == 1
            ? "这里已经有“\(conflicts[0].lastPathComponent)”。"
            : "这里已经有 \(conflicts.count) 个同名项目。"
        alert.informativeText = "选择“替换”时，原有项目会移到废纸篓，可以撤销。"
            + (hasFolder ? "文件夹会整个替换，不会合并里面的内容。" : "")
        alert.addButton(withTitle: "保留两者")
        alert.addButton(withTitle: "替换")
        alert.addButton(withTitle: "跳过")
        alert.addButton(withTitle: "取消").keyEquivalent = "\u{1b}"
        let policies: [ConflictPolicy] = [.keepBoth, .replace, .skip]
        present(alert, in: window) { response in
            let index = response.rawValue - NSApplication.ModalResponse.alertFirstButtonReturn.rawValue
            if policies.indices.contains(index) { proceed(policies[index]) }
        }
    }

    private func report(_ failures: [FileFailure], in window: NSWindow?) {
        guard let first = failures.first else { return }
        if failures.count == 1 {
            let name = first.url.path == "/" ? "操作" : "“\(first.url.lastPathComponent)”"
            return showAlert("\(name)没有完成。", first.message, in: window)
        }
        let lines = failures.prefix(5).map { "\($0.url.lastPathComponent)：\($0.message)" }
        showAlert("有 \(failures.count) 项没有完成。", lines.joined(separator: "\n"), in: window)
    }

    func showAlert(_ title: String, _ text: String, in window: NSWindow?) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = title
        alert.informativeText = text
        alert.addButton(withTitle: "好")
        present(alert, in: window) { _ in }
    }

    private func present(_ alert: NSAlert, in window: NSWindow?, then handler: @escaping (NSApplication.ModalResponse) -> Void) {
        guard let window, window.isVisible, window.attachedSheet == nil else { return handler(alert.runModal()) }
        // Let the sheet go away first, so follow-up work can move focus back into the window.
        alert.beginSheetModal(for: window) { response in DispatchQueue.main.async { handler(response) } }
    }
}
