import Foundation

/// Reports when one file is written to, replaced or removed.
final class FileWatcher {
    private let source: DispatchSourceFileSystemObject

    init?(_ url: URL, onChange: @escaping () -> Void) {
        let descriptor = open(url.path, O_EVTONLY | O_NONBLOCK)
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
