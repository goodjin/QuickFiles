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

private extension FileChange {
    func movedItem(into folder: URL) -> Bool {
        if case .moved(_, let to) = self { return to.isInside(folder) }
        return false
    }
}

private extension URL {
    func isInside(_ folder: URL) -> Bool { path.hasPrefix(folder.path + "/") }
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
    /// Changes a revert left in place because it failed or was cancelled, worth trying again later.
    public var blocked: [FileChange] = []

    public init() {}
}

public enum FileOperationError: LocalizedError {
    case intoItself, wouldDestroySource, alreadyExists(String), missing, folderMissing(String), diskMissing(String), cancelled
    case changedWhileCopying, incompleteCopy, specialFile(String), noTrash, originalNotDeleted
    case originalNotDeletable, system(Int32, String)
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
        case .changedWhileCopying: return "移动期间内容被改动了，原项目留在原处，请再试一次。"
        case .incompleteCopy: return "目标磁盘上的内容不完整，原项目留在原处。"
        case .specialFile(let name): return "“\(name)”是系统专用的特殊文件，无法拷贝。"
        case .noTrash: return "这个磁盘没有废纸篓，为避免丢失文件，没有执行。"
        case .originalNotDeletable: return "原项目已锁定或所在位置不能修改，无法移走。可以改用拷贝。"
        case .originalNotDeleted: return "已经完整移到新位置，但原位置的旧文件没能全部删除。"
        case .system(let code, let name): return Self.describe(code, name)
        }
    }
}

extension FileOperationError {
    private static func describe(_ code: Int32, _ name: String) -> String {
        switch code {
        case ENOSPC, EDQUOT: return "目标磁盘空间不足。"
        case EFBIG: return "“\(name)”太大，目标磁盘的格式不支持。"
        case EROFS: return "这个磁盘是只读的。"
        case EACCES, EPERM: return "“\(name)”已锁定，或者没有读写权限。"
        case ENOENT, ENOTDIR: return "找不到“\(name)”或目标文件夹，可能已被移走。"
        case EEXIST: return "目标磁盘上“\(name)”与另一个项目重名。"
        case EIO, ENXIO, ENODEV: return "读写“\(name)”时出错，磁盘可能已断开。"
        default: return "处理“\(name)”时出错：\(String(cString: strerror(code)))"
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
    public typealias Progress = (_ done: Int, _ total: Int, _ name: String, _ fraction: Double) -> Void

    private let trash: (URL) throws -> URL
    private let flush: (URL) throws -> Void

    public convenience init() {
        self.init(trash: { url in
            var result: NSURL?
            do {
                try FileManager.default.trashItem(at: url, resultingItemURL: &result)
            } catch CocoaError.featureUnsupported {
                throw FileOperationError.noTrash
            }
            return (result as URL?) ?? url
        })
    }

    init(trash: @escaping (URL) throws -> URL, flush: @escaping (URL) throws -> Void = FileCopier.flush) {
        self.trash = { url in try explainingPermissions(of: [url]) { try trash(url) } }
        self.flush = flush
    }

    // MARK: Creating and renaming

    public func createFolder(named name: String, in folder: URL) throws -> OperationResult {
        let url = FileNaming.available(name, in: folder, isFolder: true)
        try explainingPermissions(of: [url]) {
            try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
        }
        return .single(.created(url), result: url)
    }

    /// Puts `items` into a new folder beside them. No folder is left behind when none of them can be moved.
    public func createFolder(
        named name: String, containing items: [URL], in folder: URL, cancellation: CancellationFlag = CancellationFlag()
    ) throws -> OperationResult {
        var result = try createFolder(named: name, in: folder)
        guard let created = result.results.first else { return result }
        let moves = transfer(items, into: created, kind: .move, policy: .keepBoth, confirmed: [], cancellation: cancellation)
        result.changes += moves.changes
        result.failures = moves.failures
        if moves.changes.isEmpty, rmdir(created.path) == 0 {
            result.changes = []
            result.results = []
        }
        return result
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
        try renameWithoutOverwriting(url, to: target)
        return .single(.moved(from: url, to: target), result: target)
    }

    // MARK: Copying, moving and deleting

    /// Items in `folder` that a transfer would collide with.
    public func conflicts(_ sources: [URL], into folder: URL, kind: TransferKind) -> [URL] {
        sources.filter { source in
            let target = folder.appendingPathComponent(source.lastPathComponent)
            return FileSystem.exists(target) && !isAlreadyThere(source, target)
        }
    }

    /// Two hard links in different folders are the same file on disk, yet still two items to the user.
    private func isAlreadyThere(_ source: URL, _ target: URL) -> Bool {
        FileSystem.isSameItem(source, target) && FileSystem.isSameFolder(
            source.deletingLastPathComponent(), target.deletingLastPathComponent())
    }

    /// Only `confirmed` sources may replace or be skipped. Any other collision appeared after the
    /// user was asked, so both items are kept.
    public func transfer(
        _ sources: [URL],
        into folder: URL,
        kind: TransferKind,
        policy: ConflictPolicy,
        confirmed: [URL],
        cancellation: CancellationFlag = CancellationFlag(),
        progress: @escaping Progress = { _, _, _, _ in }
    ) -> OperationResult {
        var result = OperationResult()
        let confirmed = Set(confirmed)
        let sourceFolders = Set(sources.map { $0.deletingLastPathComponent().resolvingSymlinksInPath() })
        var placed: Set<FileSystem.Identity> = []
        for (index, source) in sources.enumerated() {
            if cancellation.isCancelled { break }
            let name = source.lastPathComponent
            progress(index, sources.count, name, 0)
            let copier = FileCopier(cancellation: cancellation) { progress(index, sources.count, name, $0) }
            var target = folder.appendingPathComponent(name)
            do {
                guard FileSystem.exists(source) else { throw FileOperationError.missing }
                let isFolder = FileSystem.isBrowsableFolder(source)
                var replaces = false
                if isAlreadyThere(source, target) {
                    if kind == .move { continue }
                    target = FileNaming.duplicate(name, in: folder, isFolder: isFolder)
                } else if FileSystem.isDescendant(folder.resolvingSymlinksInPath(), of: source) {
                    throw FileOperationError.intoItself
                } else if let existing = FileSystem.identity(target) {
                    // An item this same batch just put there is neither replaced nor a reason to skip.
                    switch confirmed.contains(source) && !placed.contains(existing) ? policy : .keepBoth {
                    case .skip:
                        continue
                    case .keepBoth:
                        target = FileNaming.available(name, in: folder, isFolder: isFolder)
                    case .replace:
                        if FileSystem.isRealDirectory(target),
                           sourceFolders.contains(where: { FileSystem.isDescendant($0, of: target) }) {
                            throw FileOperationError.wouldDestroySource
                        }
                        replaces = true
                    }
                }
                try place(source, at: target, kind: kind, replaces: replaces, copier: copier, changes: &result.changes)
                result.results.append(target)
                if let identity = FileSystem.identity(target) { placed.insert(identity) }
            } catch FileOperationError.cancelled {
                break
            } catch FileOperationError.originalNotDeleted {
                result.results.append(target)
                result.failures.append(FileFailure(url: source, message: FileOperationError.originalNotDeleted.localizedDescription))
            } catch {
                result.failures.append(FileFailure(url: source, message: error.localizedDescription))
            }
        }
        return result
    }

    private func place(
        _ source: URL, at target: URL, kind: TransferKind, replaces: Bool, copier: FileCopier, changes: inout [FileChange]
    ) throws {
        // The slow part comes first: whatever is being replaced stays put until the new item is ready.
        let needsCopy = kind == .copy || !FileSystem.isSameVolume(source, target.deletingLastPathComponent())
        if kind == .move, needsCopy { try checkCanBeRemoved(source) }
        let staged = needsCopy ? try copier.stage(source, for: target, verify: kind == .move) : nil

        var old: URL?, aside: URL?
        do {
            if replaces { old = try trash(target) }
            if let staged {
                try publish(staged.url, as: target)
                if kind == .move {
                    do {
                        // The original is about to be deleted, so the copy has to be safely stored first.
                        try flush(target)
                        aside = try setAside(source, unchangedSince: staged.original, copier: copier)
                    } catch {
                        try? FileCopier.remove(target)
                        throw error
                    }
                }
            } else {
                try renameWithoutOverwriting(source, to: target)
            }
        } catch {
            if let staged { try? FileCopier.remove(staged.url) }
            if let old {
                // Put the original back rather than leaving the user with neither file.
                do {
                    try renameWithoutOverwriting(old, to: target)
                } catch {
                    changes.append(.trashed(original: target, inTrash: old))
                }
            }
            throw error
        }
        if let old { changes.append(.trashed(original: target, inTrash: old)) }
        changes.append(kind == .move ? .moved(from: source, to: target) : .created(target))
        if let aside { try removeAside(aside, original: source) }
    }

    // MARK: Moving between disks

    /// Finds out before a long copy that the original could not be removed afterwards.
    private func checkCanBeRemoved(_ source: URL) throws {
        var info = stat()
        guard lstat(source.path, &info) == 0 else { throw FileOperationError.missing }
        guard info.st_flags & UInt32(UF_IMMUTABLE | UF_APPEND | SF_IMMUTABLE | SF_APPEND) == 0,
              access(source.deletingLastPathComponent().path, W_OK) == 0
        else { throw FileOperationError.originalNotDeletable }
    }

    /// Takes the original out of sight in one step, so it is never seen half deleted.
    /// Puts it back if it was written to after it was copied.
    private func setAside(_ source: URL, unchangedSince original: FileCopier.Snapshot, copier: FileCopier) throws -> URL {
        let aside = FileCopier.hiddenSibling(of: source)
        guard Darwin.rename(source.path, aside.path) == 0 else { throw FileOperationError.originalNotDeletable }
        do {
            guard try copier.snapshot(aside) == original else { throw FileOperationError.changedWhileCopying }
        } catch {
            putBack(aside, as: source)
            throw error
        }
        return aside
    }

    private func putBack(_ aside: URL, as original: URL) {
        if (try? renameWithoutOverwriting(aside, to: original)) != nil { return }
        // Something else took the name meanwhile. A numbered name still beats a hidden one.
        let free = FileNaming.available(original.lastPathComponent, in: original.deletingLastPathComponent(),
                                        isFolder: FileSystem.isBrowsableFolder(aside))
        try? renameWithoutOverwriting(aside, to: free)
    }

    private func removeAside(_ aside: URL, original: URL) throws {
        do {
            try FileCopier.remove(aside)
        } catch {
            putBack(aside, as: original)
            throw FileOperationError.originalNotDeleted
        }
    }

    /// Gives a finished hidden copy its real name. A locked item has to be unlocked for a moment.
    private func publish(_ staged: URL, as target: URL) throws {
        var info = stat()
        let locks = UInt32(UF_IMMUTABLE | UF_APPEND)
        let isLocked = lstat(staged.path, &info) == 0 && info.st_flags & locks != 0
        if isLocked { lchflags(staged.path, info.st_flags & ~locks) }
        try renameWithoutOverwriting(staged, to: target)
        if isLocked { lchflags(target.path, info.st_flags) }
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
    public func revert(
        _ changes: [FileChange],
        disks: [String: String] = [:],
        cancellation: CancellationFlag = CancellationFlag(),
        progress: @escaping Progress = { _, _, _, _ in }
    ) -> OperationResult {
        var result = OperationResult()
        /// Folders that could not be brought back, and whether another try may help.
        var unrestored: [(folder: URL, canRetry: Bool)] = []
        for (index, change) in changes.reversed().enumerated() {
            let name = change.primaryURL.lastPathComponent
            progress(index, changes.count, name, 0)
            let copier = FileCopier(cancellation: cancellation) { progress(index, changes.count, name, $0) }
            do {
                if cancellation.isCancelled { throw FileOperationError.cancelled }
                switch change {
                case .created(let url) where result.blocked.contains(where: { $0.movedItem(into: url) }):
                    // Something that belongs elsewhere is still inside, and would go to the Trash too.
                    result.blocked.insert(change, at: 0)
                case .moved(let from, _) where unrestored.contains(where: { from.isInside($0.folder) }):
                    // Any folder there now is a different one.
                    if unrestored.contains(where: { from.isInside($0.folder) && $0.canRetry }) { result.blocked.insert(change, at: 0) }
                case .created(let url):
                    try requireDisk(of: url, disks)
                    if FileSystem.isMissing(url) { throw FileOperationError.missing }
                    result.changes.append(.trashed(original: url, inTrash: try trash(url)))
                case .moved(let from, let to):
                    try move(to, to: from, disks: disks, copier: copier, changes: &result.changes)
                    result.results.append(from)
                case .trashed(let original, let inTrash):
                    var moves: [FileChange] = []
                    try move(inTrash, to: original, disks: disks, copier: copier, changes: &moves)
                    result.changes.append(.created(original))
                    result.results.append(original)
                }
            } catch FileOperationError.cancelled {
                result.blocked.insert(change, at: 0)
            } catch FileOperationError.originalNotDeleted {
                result.failures.append(FileFailure(
                    url: change.primaryURL, message: FileOperationError.originalNotDeleted.localizedDescription))
            } catch {
                let canRetry: Bool
                switch error {
                // Trying again cannot help, and would keep older changes from being undone.
                case FileOperationError.missing, FileOperationError.folderMissing: canRetry = false
                default: canRetry = true
                }
                if canRetry { result.blocked.insert(change, at: 0) }
                if case .trashed(let original, _) = change { unrestored.append((original, canRetry)) }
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

    /// Moves to an exact place, also across disks.
    private func move(
        _ source: URL, to target: URL, disks: [String: String], copier: FileCopier, changes: inout [FileChange]
    ) throws {
        try requireDisk(of: source, disks)
        // Comes before the other disk: without the item, reconnecting that disk would not help.
        if FileSystem.isMissing(source) { throw FileOperationError.missing }
        try requireDisk(of: target, disks)
        let folder = target.deletingLastPathComponent()
        if FileSystem.isMissing(folder) { throw FileOperationError.folderMissing(folder.lastPathComponent) }
        guard !FileSystem.exists(target) || FileSystem.isSameItem(source, target) else {
            throw FileOperationError.alreadyExists(target.lastPathComponent)
        }
        try explainingPermissions(of: [source, target]) {
            guard FileSystem.exists(source), FileSystem.exists(folder) else {
                throw FileOperationError.system(EACCES, source.lastPathComponent)
            }
        }
        guard FileSystem.isDirectory(folder) else { throw FileOperationError.system(ENOTDIR, target.lastPathComponent) }
        try place(source, at: target, kind: .move, replaces: false, copier: copier, changes: &changes)
    }

    private func renameWithoutOverwriting(_ source: URL, to target: URL) throws {
        if FileSystem.isMissing(source) { throw FileOperationError.missing }
        try explainingPermissions(of: [source, target]) { try Self.renameExclusively(source, to: target) }
    }

    private static func renameExclusively(_ source: URL, to target: URL) throws {
        if FileSystem.exists(target) {
            // "a" → "A" on a case-insensitive disk refers to one and the same file.
            guard FileSystem.isSameItem(source, target),
                  source.lastPathComponent.lowercased() == target.lastPathComponent.lowercased()
            else { throw FileOperationError.alreadyExists(target.lastPathComponent) }
            guard Darwin.rename(source.path, target.path) == 0 else {
                throw FileOperationError.system(errno, source.lastPathComponent)
            }
            return
        }
        if renamex_np(source.path, target.path, UInt32(RENAME_EXCL)) == 0 { return }
        switch errno {
        case EEXIST: throw FileOperationError.alreadyExists(target.lastPathComponent)
        case ENOTSUP, EINVAL: // Some network and foreign disk formats lack the exclusive variant.
            try reserveAndRename(source, to: target)
        default: throw FileOperationError.system(errno, source.lastPathComponent)
        }
    }

    /// Claims the name with an empty item first, which fails if anyone else has it, then replaces that item.
    static func reserveAndRename(_ source: URL, to target: URL) throws {
        let isFolder = FileSystem.isRealDirectory(source)
        if isFolder {
            guard mkdir(target.path, 0o700) == 0 else { throw reservationError(target) }
        } else {
            let file = open(target.path, O_CREAT | O_EXCL | O_WRONLY, 0o600)
            guard file >= 0 else { throw reservationError(target) }
            close(file)
        }
        var info = stat()
        if !isFolder, lstat(target.path, &info) != 0 || info.st_size != 0 {
            throw FileOperationError.alreadyExists(target.lastPathComponent)
        }
        guard Darwin.rename(source.path, target.path) == 0 else {
            let code = errno
            if isFolder {
                rmdir(target.path)
            } else if lstat(target.path, &info) == 0, info.st_size == 0 {
                unlink(target.path)
            }
            throw FileOperationError.system(code, source.lastPathComponent)
        }
    }

    private static func reservationError(_ target: URL) -> FileOperationError {
        errno == EEXIST ? .alreadyExists(target.lastPathComponent) : .system(errno, target.lastPathComponent)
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

/// Replaces the system's vague permission errors with what is actually in the way.
private func explainingPermissions<T>(of urls: [URL], _ body: () throws -> T) throws -> T {
    do {
        return try body()
    } catch {
        var isPermission = false
        if case FileOperationError.system(EACCES, _) = error { isPermission = true }
        if case FileOperationError.system(EPERM, _) = error { isPermission = true }
        let error = error as NSError
        isPermission = isPermission || error.domain == NSCocoaErrorDomain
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
