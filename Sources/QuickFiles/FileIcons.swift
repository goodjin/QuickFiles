import AppKit
import QuickFilesCore

/// Icons for file lists. Files of one type share an image, so scrolling does not look each one up.
enum FileIcons {
    private static var shared: [String: NSImage] = [:]

    static func icon(for item: FileItem) -> NSImage {
        // "Always open with" gives a single file the icon of another app.
        guard let group = item.iconGroup,
              getxattr(item.url.path, "com.apple.LaunchServices.OpenWith", nil, 0, 0, XATTR_NOFOLLOW) < 0
        else { return item.url.icon(size: 16) }
        if let icon = shared[group] { return icon }
        let icon = item.url.icon(size: 16)
        shared[group] = icon
        return icon
    }

    /// Installing or removing an app can change the icons of its file types.
    static func reset() { shared = [:] }
}
