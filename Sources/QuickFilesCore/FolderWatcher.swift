import CoreServices
import Foundation

/// Reports when entries of one folder are added, removed, renamed or modified.
public final class FolderWatcher {
    private let folder: URL
    private let onChange: () -> Void
    private let queue = DispatchQueue(label: "QuickFiles.watcher", qos: .utility)
    private let lock = NSLock()
    private var source: DispatchSourceFileSystemObject?
    private var stream: FSEventStreamRef?
    private var isScheduled = false

    /// `onChange` is called on the main queue.
    public init(_ folder: URL, onChange: @escaping () -> Void) {
        self.folder = folder
        self.onChange = onChange
    }

    /// Opening the folder waits while macOS asks the user for access, so call this off the main thread.
    /// Does nothing when already watching.
    public func start() {
        lock.lock()
        defer { lock.unlock() }
        guard source == nil else { return }
        let descriptor = open(folder.path, O_EVTONLY)
        guard descriptor >= 0 else { return }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .delete, .rename, .revoke], queue: queue
        )
        source.setEventHandler { [weak self] in self?.schedule() }
        source.setCancelHandler { close(descriptor) }
        source.resume()
        self.source = source
        startStream(descriptor)
    }

    deinit {
        source?.cancel()
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
    }

    private func schedule() {
        guard !isScheduled else { return }
        isScheduled = true
        queue.asyncAfter(deadline: .now() + 0.15) { [weak self] in
            guard let self else { return }
            isScheduled = false
            DispatchQueue.main.async { [weak self] in self?.onChange() }
        }
    }

    // MARK: File contents

    /// The folder itself does not change when a file in it grows, so that needs file system events.
    private func startStream(_ descriptor: Int32) {
        var buffer = [CChar](repeating: 0, count: Int(MAXPATHLEN))
        guard fcntl(descriptor, F_GETPATH, &buffer) == 0 else { return }
        let path = String(cString: buffer)
        let listener = Listener(prefix: path == "/" ? "/" : path + "/") { [weak self] in self?.schedule() }
        var context = FSEventStreamContext(
            version: 0, info: Unmanaged.passUnretained(listener).toOpaque(),
            retain: { info in info.map { UnsafeRawPointer(Unmanaged<Listener>.fromOpaque($0).retain().toOpaque()) } },
            release: { info in info.map { Unmanaged<Listener>.fromOpaque($0).release() } },
            copyDescription: nil
        )
        let callback: FSEventStreamCallback = { _, info, count, paths, flags, _ in
            guard let info else { return }
            let paths = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            Unmanaged<Listener>.fromOpaque(info).takeUnretainedValue()
                .receive(paths, flags: Array(UnsafeBufferPointer(start: flags, count: count)))
        }
        guard let stream = FSEventStreamCreate(
            nil, callback, &context, [path] as CFArray, FSEventStreamEventId(kFSEventStreamEventIdSinceNow), 0.3,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagUseCFTypes)
        ) else { return }
        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
        self.stream = stream
    }

    final class Listener {
        let prefix: String
        let onChange: () -> Void

        init(prefix: String, onChange: @escaping () -> Void) {
            self.prefix = prefix
            self.onChange = onChange
        }

        /// Events arrive for the whole tree; only the folder's own entries matter.
        func receive(_ paths: [String], flags: [FSEventStreamEventFlags]) {
            // Events were dropped, so what changed is unknown.
            let mustRescan = FSEventStreamEventFlags(kFSEventStreamEventFlagMustScanSubDirs)
            if flags.contains(where: { $0 & mustRescan != 0 }) { return onChange() }
            let isOwnEntry = { [prefix] (path: String) in
                path.hasPrefix(prefix) && !path.utf8.dropFirst(prefix.utf8.count).contains(UInt8(ascii: "/"))
            }
            if paths.contains(where: isOwnEntry) { onChange() }
        }
    }
}
