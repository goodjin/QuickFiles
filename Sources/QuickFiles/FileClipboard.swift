import AppKit

/// Files on the system clipboard, shared with Finder and other apps.
enum FileClipboard {
    static let didChange = Notification.Name("FileClipboardDidChange")

    /// The clipboard's change count right after our own cut. Kept in memory, because a marker on the
    /// clipboard itself could be written by any app and would make a plain paste move files.
    private static var cutChangeCount: Int?
    private static var pasteboard: NSPasteboard { .general }

    static func write(_ urls: [URL], cut: Bool) {
        pasteboard.clearContents()
        pasteboard.writeObjects(urls as [NSURL])
        cutChangeCount = cut ? pasteboard.changeCount : nil
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    static var hasFiles: Bool {
        pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
    }

    static var urls: [URL] { urls(on: pasteboard) }

    static var changeCount: Int { pasteboard.changeCount }

    static var isCut: Bool { cutChangeCount == pasteboard.changeCount }

    static func clear() {
        pasteboard.clearContents()
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    static func urls(on pasteboard: NSPasteboard) -> [URL] {
        let objects = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        // Finder hands out file-reference URLs; `standardizedFileURL` turns them into plain paths.
        return (objects as? [URL] ?? []).map { URL(fileURLWithPath: $0.path) }
    }
}
