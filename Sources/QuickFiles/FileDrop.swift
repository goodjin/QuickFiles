import AppKit
import QuickFilesCore

/// What dropping dragged files on a folder does, the same everywhere files can be dropped.
enum FileDrop {
    /// Like Finder: move within a disk, copy between disks. Holding Option leaves only `.copy` allowed.
    static func kind(of info: NSDraggingInfo, into target: URL) -> TransferKind? {
        let sources = FileClipboard.urls(on: info.draggingPasteboard)
        guard !sources.isEmpty, !sources.contains(where: { FileSystem.isDescendant(target, of: $0) }) else { return nil }
        guard info.draggingSourceOperationMask.contains(.move),
              sources.allSatisfy({ FileSystem.isSameVolume($0, target) }) else { return .copy }
        let alreadyThere = sources.allSatisfy { FileSystem.isSameItem($0.deletingLastPathComponent(), target) }
        return alreadyThere ? nil : .move
    }
}

extension TransferKind {
    var dragOperation: NSDragOperation { self == .copy ? .copy : .move }
}
