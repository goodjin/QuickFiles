import Foundation

/// Copies one file or folder so that the destination name only ever holds a complete copy.
struct FileCopier {
    let cancellation: CancellationFlag
    var progress: (Double) -> Void = { _ in }

    /// A finished copy, and what the original looked like when it was made.
    struct Staged {
        let url: URL
        let original: Snapshot
    }

    /// Copies `source` under a hidden name next to `target` and returns that hidden copy.
    /// On failure or cancellation nothing is left behind.
    func stage(_ source: URL, for target: URL, verify: Bool) throws -> Staged {
        let before = try snapshot(source)
        let staged = Self.hiddenSibling(of: target)
        do {
            try copy(source, to: staged, totalBytes: before.values.reduce(0) { $0 + $1.size })
            if verify {
                guard try snapshot(source) == before else { throw FileOperationError.changedWhileCopying }
                for (path, entry) in before where entry.isRegular {
                    guard Self.status(staged, path)?.st_size == entry.size else { throw FileOperationError.incompleteCopy }
                }
            }
            if cancellation.isCancelled { throw FileOperationError.cancelled }
            return Staged(url: staged, original: before)
        } catch {
            try? Self.remove(staged)
            throw error
        }
    }

    /// Makes sure `url` and its name are on the disk and not just in memory.
    static func flush(_ url: URL) throws {
        let folder = url.deletingLastPathComponent().path
        let code = sync_volume_np(folder, SYNC_VOLUME_FULLSYNC | SYNC_VOLUME_WAIT)
        if code == 0 { return }
        // Some network and foreign disks cannot flush as a whole, so each item is flushed instead.
        guard [ENOTSUP, ENOTTY, EINVAL, ENOSYS, EPERM, EACCES].contains(code) else {
            throw FileOperationError.system(code, url.lastPathComponent)
        }
        try flushEachItem(url)
    }

    static func flushEachItem(_ url: URL) throws {
        try flushOne(url.path)
        if FileSystem.isRealDirectory(url) {
            for case let path as String in FileManager.default.enumerator(atPath: url.path) ?? .init() {
                try flushOne(url.path + "/" + path)
            }
        }
        try flushOne(url.deletingLastPathComponent().path)
    }

    private static func flushOne(_ path: String) throws {
        let name = (path as NSString).lastPathComponent
        var info = stat()
        guard lstat(path, &info) == 0 else { throw FileOperationError.system(errno, name) }
        let isFolder = info.st_mode & S_IFMT == S_IFDIR
        guard isFolder || info.st_mode & S_IFMT == S_IFREG else { return }
        let file = open(path, O_RDONLY | O_NOFOLLOW)
        guard file >= 0 else { throw FileOperationError.system(errno, name) }
        defer { close(file) }
        if fcntl(file, F_FULLFSYNC) == 0 || fsync(file) == 0 { return }
        // Not every disk format can flush a folder.
        if isFolder, [ENOTSUP, ENOTTY, EINVAL].contains(errno) { return }
        throw FileOperationError.system(errno, name)
    }

    /// Deletes something for good, including locked and read-only items inside it.
    static func remove(_ url: URL) throws {
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            guard FileSystem.exists(url) else { return }
            unlock(url.path)
            // The enumerator reads a folder only after returning it, so each one is unlocked in time.
            for case let path as String in FileManager.default.enumerator(atPath: url.path) ?? .init() {
                unlock(url.path + "/" + path)
            }
            try FileManager.default.removeItem(at: url)
        }
    }

    static func hiddenSibling(of url: URL) -> URL {
        url.deletingLastPathComponent().appendingPathComponent(".quickfiles-\(UUID().uuidString)")
    }

    private static func unlock(_ path: String) {
        var info = stat()
        guard lstat(path, &info) == 0 else { return }
        if info.st_flags & UInt32(UF_IMMUTABLE | UF_APPEND) != 0 {
            lchflags(path, info.st_flags & ~UInt32(UF_IMMUTABLE | UF_APPEND))
        }
        if info.st_mode & S_IFMT == S_IFDIR { chmod(path, info.st_mode | S_IRWXU) }
    }

    // MARK: Comparing

    typealias Snapshot = [String: Entry]

    struct Entry: Equatable {
        let isRegular: Bool
        let size: Int64
        let seconds: Int
        let nanoseconds: Int
    }

    /// Everything in `root` by relative path. Folder dates are left out because browsing can change them.
    func snapshot(_ root: URL) throws -> Snapshot {
        var entries: Snapshot = [:]
        func add(_ path: String) throws {
            if cancellation.isCancelled { throw FileOperationError.cancelled }
            guard let info = Self.status(root, path) else { return }
            switch info.st_mode & S_IFMT {
            case S_IFREG:
                entries[path] = Entry(isRegular: true, size: info.st_size, seconds: info.st_mtimespec.tv_sec,
                                      nanoseconds: info.st_mtimespec.tv_nsec)
            case S_IFDIR, S_IFLNK:
                entries[path] = Entry(isRegular: false, size: 0, seconds: 0, nanoseconds: 0)
            default:
                throw FileOperationError.specialFile((path as NSString).lastPathComponent)
            }
        }
        try add("")
        guard FileSystem.isRealDirectory(root) else { return entries }
        for case let path as String in FileManager.default.enumerator(atPath: root.path) ?? .init() { try add(path) }
        return entries
    }

    private static func status(_ root: URL, _ path: String) -> stat? {
        var info = stat()
        return lstat(path.isEmpty ? root.path : root.path + "/" + path, &info) == 0 ? info : nil
    }

    // MARK: Copying

    private final class Context {
        let cancellation: CancellationFlag
        let progress: (Double) -> Void
        let totalBytes: Int64
        var finishedBytes: Int64 = 0
        var failure: (path: String, code: Int32)?

        init(_ copier: FileCopier, totalBytes: Int64) {
            cancellation = copier.cancellation
            progress = copier.progress
            self.totalBytes = totalBytes
        }

        func report(_ currentBytes: Int64) {
            if totalBytes > 0 { progress(min(1, Double(finishedBytes + currentBytes) / Double(totalBytes))) }
        }
    }

    private func copy(_ source: URL, to target: URL, totalBytes: Int64) throws {
        let context = Context(self, totalBytes: totalBytes)
        let state = copyfile_state_alloc()
        defer { copyfile_state_free(state) }
        let callback: copyfile_callback_t = { what, stage, state, source, target, pointer in
            let context = Unmanaged<Context>.fromOpaque(pointer!).takeUnretainedValue()
            if stage == COPYFILE_ERR {
                if context.failure == nil { context.failure = (source.map { String(cString: $0) } ?? "", errno) }
                return COPYFILE_QUIT
            }
            if context.cancellation.isCancelled { return COPYFILE_QUIT }
            if what == COPYFILE_COPY_DATA, stage == COPYFILE_PROGRESS {
                var copied: off_t = 0
                copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied)
                context.report(copied)
            } else if what == COPYFILE_RECURSE_DIR, stage == COPYFILE_FINISH, let target {
                // Read-only and locked folders have to accept their contents first. copyfile restores
                // the original permissions once the folder is complete.
                FileCopier.unlock(String(cString: target))
            } else if what == COPYFILE_RECURSE_FILE, stage == COPYFILE_FINISH, let source {
                var info = stat()
                if lstat(source, &info) == 0, info.st_mode & S_IFMT == S_IFREG { context.finishedBytes += info.st_size }
                context.report(0)
            }
            return COPYFILE_CONTINUE
        }
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self))
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(context).toOpaque())

        let flags = COPYFILE_ALL | COPYFILE_RECURSIVE | COPYFILE_CLONE | COPYFILE_EXCL | COPYFILE_NOFOLLOW | COPYFILE_DATA_SPARSE
        errno = 0
        let status = withExtendedLifetime(context) { copyfile(source.path, target.path, state, copyfile_flags_t(flags)) }
        let code = errno
        if cancellation.isCancelled { throw FileOperationError.cancelled }
        if let failure = context.failure {
            throw FileOperationError.system(failure.code, (failure.path as NSString).lastPathComponent)
        }
        if status != 0 { throw FileOperationError.system(code, source.lastPathComponent) }
    }
}
