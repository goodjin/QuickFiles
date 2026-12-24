import AppKit

/// Files on the system clipboard, shared with Finder and other apps.
enum FileClipboard {
    static let didChange = Notification.Name("FileClipboardDidChange")

    private static let cutMarker = NSPasteboard.PasteboardType("com.goodjin.quickfiles.cut")
    private static var pasteboard: NSPasteboard { .general }

    static func write(_ urls: [URL], cut: Bool) {
        pasteboard.clearContents()
        pasteboard.writeObjects(urls as [NSURL])
        if cut {
            pasteboard.addTypes([cutMarker], owner: nil)
            pasteboard.setString("1", forType: cutMarker)
        }
        NotificationCenter.default.post(name: didChange, object: nil)
    }

    static var hasFiles: Bool {
        pasteboard.canReadObject(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
    }

    static var urls: [URL] { urls(on: pasteboard) }

    /// The marker vanishes as soon as anything else is copied, so it always describes the current files.
    static var isCut: Bool { pasteboard.types?.contains(cutMarker) == true }

    /// Changes whenever any app puts something new on the clipboard.
    static var changeCount: Int { pasteboard.changeCount }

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
