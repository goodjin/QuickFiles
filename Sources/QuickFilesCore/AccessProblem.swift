import Foundation

/// Why macOS refused to list a folder, which decides where the user can allow it.
public enum AccessProblem: Equatable {
    /// Desktop, Documents, Downloads and other disks have their own switches under Files and Folders.
    case filesAndFolders
    /// Other protected folders, such as Mail's, need Full Disk Access.
    case fullDiskAccess
    /// The folder's own permissions exclude this account. No privacy setting helps.
    case ownership

    public init?(_ error: Error, folder: URL, home: URL) {
        guard (error as? CocoaError)?.code == .fileReadNoPermission else { return nil }
        let cause = (error as NSError).userInfo[NSUnderlyingErrorKey] as? NSError
        if cause?.domain == NSPOSIXErrorDomain, cause?.code == Int(EACCES) {
            self = .ownership
            return
        }
        // macOS decides by the real location, not by a link that leads there.
        let folder = folder.resolvingSymlinksInPath(), home = home.resolvingSymlinksInPath()
        let switched = ["Desktop", "Documents", "Downloads"].map { home.appendingPathComponent($0) } + [URL(fileURLWithPath: "/Volumes")]
        self = switched.contains { FileSystem.isDescendant(folder, of: $0) } ? .filesAndFolders : .fullDiskAccess
    }
}
