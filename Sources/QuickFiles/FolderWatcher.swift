import Foundation

/// Reports when entries of one folder are added, removed or renamed.
final class FolderWatcher {
    private let source: DispatchSourceFileSystemObject

    init?(_ folder: URL, onChange: @escaping () -> Void) {
        let descriptor = open(folder.path, O_EVTONLY)
        guard descriptor >= 0 else { return nil }
        source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor, eventMask: [.write, .delete, .rename, .revoke], queue: .main
        )
        var isScheduled = false
        source.setEventHandler {
            guard !isScheduled else { return }
            isScheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                isScheduled = false
                onChange()
            }
        }
        source.setCancelHandler { close(descriptor) }
        source.resume()
    }

    deinit { source.cancel() }
}
