import Foundation

/// One reversible step on disk.
public enum FileChange: Equatable {
    case created(URL)
    case moved(from: URL, to: URL)
    case trashed(original: URL, inTrash: URL)

    var urls: [URL] {
        switch self {
        case .created(let url): return [url]
        case .moved(let from, let to): return [from, to]
        case .trashed(let original, let inTrash): return [original, inTrash]
        }
    }
}

public enum ConflictPolicy {
    case replace, keepBoth, skip
}

public enum TransferKind {
    case copy, move
}

public struct FileFailure: Error {
    public let url: URL
    public let message: String

    public init(url: URL, message: String) {
        self.url = url
        self.message = message
    }
}

public struct OperationResult {
    public var changes: [FileChange] = []
    /// Where the affected items ended up, for selecting them afterwards.
    public var results: [URL] = []
    public var failures: [FileFailure] = []
    /// Changes a revert could not reverse but could once the taken name or missing permission is sorted out.
    public var blocked: [FileChange] = []

    public init() {}
}

public enum FileOperationError: LocalizedError {
    case intoItself, wouldDestroySource, alreadyExists(String), missing, folderMissing(String), diskMissing(String), cancelled
    case locked(String), folderNotWritable(String), notPermitted(String)

    public var errorDescription: String? {
        switch self {
        case .intoItself: return "不能把文件夹放进它自己里面。"
        case .wouldDestroySource: return "要替换的文件夹里包含正在操作的项目。"
        case .alreadyExists(let name): return "“\(name)”已存在。"
        case .missing: return "项目已不存在。"
        case .folderMissing(let name): return "文件夹“\(name)”已不存在。"
        case .diskMissing(let name): return "原来的磁盘“\(name)”没有连接。"
        case .cancelled: return "已取消。"
        case .locked(let name): return "“\(name)”已锁定。请先在访达的“显示简介”里取消锁定。"
        case .folderNotWritable(let name): return "你没有权限更改文件夹“\(name)”里的内容。"
        case .notPermitted(let name): return "你没有权限更改“\(name)”。"
        }
    }
}

/// Lets another thread stop an operation that is already running.
public final class CancellationFlag {
    private let lock = NSLock()
    private var value = false

    public init() {}

    public var isCancelled: Bool {
        lock.lock(); defer { lock.unlock() }
        return value
    }

    public func cancel() {
        lock.lock(); defer { lock.unlock() }
        value = true
    }
}

public final class FileOperations {
    public typealias Progress = (_ done: Int, _ total: Int, _ name: String) -> Void

    private let trash: (URL) throws -> URL

    public convenience init() {
        self.init(trash: { url in
            var result: NSURL?
            try FileManager.default.trashItem(at: url, resultingItemURL: &result)
            return (result as URL?) ?? url
        })
    }

    init(trash: @escaping (URL) throws -> URL) {
        self.trash = { url in try explainingPermissions(of: [url]) { try trash(url) } }
    }

    // MARK: Creating and renaming

    public func createFolder(named name: String, in folder: URL) throws -> OperationResult {
        let url = FileNaming.available(name, in: folder, isFolder: true)
        try explainingPermissions(of: [url]) {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        }
        return .single(.created(url), result: url)
    }

    public func createFile(named name: String, in folder: URL) throws -> OperationResult {
        let url = FileNaming.available(name, in: folder, isFolder: false)
        try explainingPermissions(of: [url]) {
            try Data().write(to: url, options: .withoutOverwriting)
        }
        return .single(.created(url), result: url)
    }

    public func rename(_ url: URL, to name: String) throws -> OperationResult {
        try FileNaming.validate(name)
        let target = url.deletingLastPathComponent().appendingPathComponent(name)
        try moveWithoutOverwriting(url, to: target)
        return .single(.moved(from: url, to: target), result: target)
    }

    // MARK: Copying, moving and deleting

    /// Items in `folder` that a transfer would collide with.
    public func conflicts(_ sources: [URL], into folder: URL, kind: TransferKind) -> [URL] {
        sources.filter { source in
            let target = folder.appendingPathComponent(source.lastPathComponent)
            return FileSystem.exists(target) && !FileSystem.isSameItem(source, target)
        }
    }

    /// `policy` applies to the `confirmed` sources, the ones the user was asked about. Collisions that
    /// turn up later keep both files.
    public func transfer(
        _ sources: [URL],
        into folder: URL,
        kind: TransferKind,
        policy: ConflictPolicy,
        confirmed: [URL],
        cancellation: CancellationFlag = CancellationFlag(),
        progress: Progress = { _, _, _ in }
    ) -> OperationResult {
        var result = OperationResult()
        for (index, source) in sources.enumerated() {
            if cancellation.isCancelled { break }
            progress(index, sources.count, source.lastPathComponent)
            do {
                try transferOne(source, into: folder, kind: kind,
                                policy: confirmed.contains(source) ? policy : .keepBoth,
                                cancellation: cancellation, result: &result)
            } catch FileOperationError.cancelled {
                break
            } catch {
                result.failures.append(FileFailure(url: source, message: error.localizedDescription))
            }
        }
        return result
    }

    private func transferOne(
        _ source: URL, into folder: URL, kind: TransferKind, policy: ConflictPolicy,
        cancellation: CancellationFlag, result: inout OperationResult
    ) throws {
        guard FileSystem.exists(source) else { throw FileOperationError.missing }
        let isFolder = FileSystem.isBrowsableFolder(source)
        var target = folder.appendingPathComponent(source.lastPathComponent)

        if FileSystem.isSameItem(source, target) {
            if kind == .move { return }
            target = FileNaming.duplicate(source.lastPathComponent, in: folder, isFolder: isFolder)
        } else if FileSystem.isDescendant(folder, of: source) {
            throw FileOperationError.intoItself
        } else if FileSystem.exists(target) {
            // An item this same batch just put there must never be replaced by a later one.
            let isOurs = result.results.contains { FileSystem.isSameItem($0, target) }
            let effective = isOurs && policy == .replace ? .keepBoth : policy
            switch effective {
            case .skip:
                return
            case .keepBoth:
                target = FileNaming.available(source.lastPathComponent, in: folder, isFolder: isFolder)
            case .replace:
                if FileSystem.isDescendant(source, of: target) { throw FileOperationError.wouldDestroySource }
                let old = try trash(target)
                do {
                    let change = try place(source, at: target, kind: kind, cancellation: cancellation)
                    result.changes += [.trashed(original: target, inTrash: old), change]
                    result.results.append(target)
                } catch {
                    // Put the original back rather than leaving the user with neither file.
                    do {
                        try moveWithoutOverwriting(old, to: target)
                    } catch {
                        result.changes.append(.trashed(original: target, inTrash: old))
                    }
                    throw error
                }
                return
            }
        }
        result.changes.append(try place(source, at: target, kind: kind, cancellation: cancellation))
        result.results.append(target)
    }

    private func place(
        _ source: URL, at target: URL, kind: TransferKind, cancellation: CancellationFlag
    ) throws -> FileChange {
        switch kind {
        case .move:
            try moveWithoutOverwriting(source, to: target)
            return .moved(from: source, to: target)
        case .copy:
            try copy(source, to: target, cancellation: cancellation)
            return .created(target)
        }
    }

    private func copy(_ source: URL, to target: URL, cancellation: CancellationFlag) throws {
        guard !FileSystem.exists(target) else {
            throw FileOperationError.alreadyExists(target.lastPathComponent)
        }
        let delegate = CopyDelegate(cancellation: cancellation)
        let manager = FileManager()
        manager.delegate = delegate
        do {
            try manager.copyItem(at: source, to: target)
        } catch {
            // `target` did not exist before this call, so whatever is there is our own partial copy.
            if !delegate.lostRace { try? FileManager.default.removeItem(at: target) }
            throw error
        }
        if cancellation.isCancelled, delegate.didSkip {
            try? FileManager.default.removeItem(at: target)
            throw FileOperationError.cancelled
        }
    }

    public func moveToTrash(_ urls: [URL]) -> OperationResult {
        var result = OperationResult()
        for url in urls {
            do {
                result.changes.append(.trashed(original: url, inTrash: try trash(url)))
            } catch {
                result.failures.append(FileFailure(url: url, message: error.localizedDescription))
            }
        }
        return result
    }

    // MARK: Undo

    /// Reverses `changes`. The returned changes can themselves be reverted, which is how redo works.
    /// `disks` identifies the external disks they were made on, by name.
    public func revert(_ changes: [FileChange], disks: [String: String] = [:]) -> OperationResult {
        var result = OperationResult()
        for change in changes.reversed() {
            do {
                try change.urls.forEach { try requireDisk(of: $0, disks) }
                switch change {
                case .created(let url):
                    if FileSystem.isMissing(url) { throw FileOperationError.missing }
                    result.changes.append(.trashed(original: url, inTrash: try trash(url)))
                case .moved(let from, let to):
                    try moveWithoutOverwriting(to, to: from)
                    result.changes.append(.moved(from: to, to: from))
                    result.results.append(from)
                case .trashed(let original, let inTrash):
                    try moveWithoutOverwriting(inTrash, to: original)
                    result.changes.append(.created(original))
                    result.results.append(original)
                }
            } catch {
                switch error {
                // Trying again cannot help, and would keep older changes from being undone.
                case FileOperationError.missing, FileOperationError.folderMissing: break
                default: result.blocked.insert(change, at: 0)
                }
                result.failures.append(FileFailure(url: change.primaryURL, message: error.localizedDescription))
            }
        }
        return result
    }

    /// Another disk with the same name does not count.
    private func requireDisk(of url: URL, _ disks: [String: String]) throws {
        guard let name = FileSystem.diskName(of: url) else { return }
        if FileSystem.isMissing(URL(fileURLWithPath: "/Volumes/\(name)"))
            || disks[name] != nil && disks[name] != FileSystem.diskIdentifier(name) {
            throw FileOperationError.diskMissing(name)
        }
    }

    private func moveWithoutOverwriting(_ source: URL, to target: URL) throws {
        if FileSystem.isMissing(source) { throw FileOperationError.missing }
        let folder = target.deletingLastPathComponent()
        if FileSystem.isMissing(folder) { throw FileOperationError.folderMissing(folder.lastPathComponent) }
        if FileSystem.exists(target) {
            // "a" → "A" on a case-insensitive disk refers to one and the same file.
            guard FileSystem.isSameItem(source, target),
                  source.lastPathComponent.lowercased() == target.lastPathComponent.lowercased()
            else { throw FileOperationError.alreadyExists(target.lastPathComponent) }
            try explainingPermissions(of: [source]) {
                guard Darwin.rename(source.path, target.path) == 0 else {
                    throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
                }
            }
            return
        }
        try explainingPermissions(of: [source, target]) { try FileManager.default.moveItem(at: source, to: target) }
    }
}

/// Replaces the system's vague permission errors with what is actually in the way.
private func explainingPermissions<T>(of urls: [URL], _ body: () throws -> T) throws -> T {
    do {
        return try body()
    } catch {
        let error = error as NSError
        let isPermission = error.domain == NSCocoaErrorDomain
            && [NSFileWriteNoPermissionError, NSFileReadNoPermissionError].contains(error.code)
            || error.domain == NSPOSIXErrorDomain && [Int(EPERM), Int(EACCES)].contains(error.code)
        guard isPermission else { throw error }
        for url in urls {
            let folder = url.deletingLastPathComponent()
            for item in [url, folder] where FileSystem.isLocked(item) {
                throw FileOperationError.locked(item.lastPathComponent)
            }
            if access(folder.path, W_OK | X_OK) != 0 { throw FileOperationError.folderNotWritable(folder.lastPathComponent) }
        }
        throw FileOperationError.notPermitted(urls[0].lastPathComponent)
    }
}

private final class CopyDelegate: NSObject, FileManagerDelegate {
    let cancellation: CancellationFlag
    private(set) var didSkip = false
    private(set) var lostRace = false

    init(cancellation: CancellationFlag) {
        self.cancellation = cancellation
    }

    func fileManager(_ fileManager: FileManager, shouldCopyItemAt srcURL: URL, to dstURL: URL) -> Bool {
        if cancellation.isCancelled {
            didSkip = true
            return false
        }
        return true
    }

    func fileManager(_ fileManager: FileManager, shouldProceedAfterError error: Error,
                     copyingItemAt srcURL: URL, to dstURL: URL) -> Bool {
        if (error as? CocoaError)?.code == .fileWriteFileExists { lostRace = true }
        return false
    }
}

extension FileChange {
    var primaryURL: URL {
        switch self {
        case .created(let url): return url
        case .moved(_, let to): return to
        case .trashed(let original, _): return original
        }
    }
}

extension OperationResult {
    static func single(_ change: FileChange, result url: URL) -> OperationResult {
        var result = OperationResult()
        result.changes = [change]
        result.results = [url]
        return result
    }
}
