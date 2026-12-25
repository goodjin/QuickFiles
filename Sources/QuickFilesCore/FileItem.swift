import Foundation

public struct FileItem: Equatable {
    /// Built on demand: a URL for every file would slow down opening and leaving large folders.
    public var url: URL { exactURL ?? folder.appendingPathComponent(name, isDirectory: isFolder) }
    private let folder: URL
    private let exactURL: URL?
    public let name: String
    /// True for folders the user can browse into. Packages such as `.app` count as files.
    public let isFolder: Bool
    public let isHidden: Bool
    public let size: Int64?
    public let modified: Date?
    public let kind: String
    /// Files with the same value look the same, so they can share one icon. Nil when the file needs its own.
    public let iconGroup: String?

    static let resourceKeys: Set<URLResourceKey> = [
        .isDirectoryKey, .isPackageKey, .isHiddenKey, .fileSizeKey,
        .contentModificationDateKey, .localizedTypeDescriptionKey, .isSymbolicLinkKey,
    ]

    public init(url: URL) { self.init(url: url, listedAs: url) }

    /// `listedURL` is the same item as returned by a directory listing, which already carries its details.
    init(url: URL, listedAs listedURL: URL) {
        let values = try? listedURL.resourceValues(forKeys: Self.resourceKeys)
        folder = url
        exactURL = url
        name = url.lastPathComponent
        if values?.isSymbolicLink == true {
            isFolder = FileSystem.isBrowsableFolder(url.resolvingSymlinksInPath())
        } else {
            isFolder = values?.isDirectory == true && values?.isPackage != true
        }
        isHidden = values?.isHidden ?? name.hasPrefix(".")
        size = values?.isDirectory == true ? nil : values?.fileSize.map(Int64.init)
        modified = values?.contentModificationDate
        kind = values?.localizedTypeDescription ?? ""
        iconGroup = nil
    }

    init(folder: URL, name: String, isFolder: Bool, isHidden: Bool, size: Int64?, modified: Date?, kind: String, iconGroup: String?) {
        self.folder = folder
        exactURL = nil
        self.name = name
        self.isFolder = isFolder
        self.isHidden = isHidden
        self.size = size
        self.modified = modified
        self.kind = kind
        self.iconGroup = iconGroup
    }

    public static func == (a: FileItem, b: FileItem) -> Bool {
        a.name == b.name && a.url == b.url && a.isFolder == b.isFolder && a.isHidden == b.isHidden
            && a.size == b.size && a.modified == b.modified && a.kind == b.kind
    }
}

public enum SortKey: String, Codable {
    case name, modified, size, kind
}

public struct SortOrder: Codable, Equatable {
    public var key: SortKey
    public var ascending: Bool

    public init(key: SortKey = .name, ascending: Bool = true) {
        self.key = key
        self.ascending = ascending
    }
}

public enum DirectoryLister {
    public static func items(in folder: URL, showHidden: Bool) throws -> [FileItem] {
        if let items = BulkListing.items(in: folder, showHidden: showHidden) { return items }
        // Resolve links so that /tmp and other linked folders list their target's contents,
        // then rebuild each URL on the path the user asked for.
        return try FileManager.default
            .contentsOfDirectory(
                at: folder.resolvingSymlinksInPath(),
                includingPropertiesForKeys: Array(FileItem.resourceKeys)
            )
            .map {
                let url = folder.appendingPathComponent($0.lastPathComponent, isDirectory: $0.hasDirectoryPath)
                return FileItem(url: url, listedAs: $0)
            }
            .filter { showHidden || !$0.isHidden }
    }

    /// Folders always come first; ties fall back to the name.
    public static func sorted(_ items: [FileItem], by order: SortOrder) -> [FileItem] {
        let keys = items.indices.map { SortableItem(items[$0], index: $0, key: order.key) }
        let names = NameComparator()
        return keys.sortedInParallel { a, b in
            if a.isFolder != b.isFolder { return a.isFolder }
            let result = a.compare(b, key: order.key, names)
            if result == .orderedSame { return names.compare(a.name, b.name) == .orderedAscending }
            return (result == .orderedAscending) == order.ascending
        }.map { items[$0.index] }
    }

    /// Only what sorting needs. Comparing a Swift string would convert it again every time.
    private struct SortableItem {
        let index: Int
        let isFolder: Bool
        let name: CFString
        var number = 0.0
        var kind = "" as CFString

        init(_ item: FileItem, index: Int, key: SortKey) {
            self.index = index
            isFolder = item.isFolder
            name = Self.copy(item.name)
            switch key {
            case .name: break
            case .modified: number = (item.modified ?? .distantPast).timeIntervalSinceReferenceDate
            case .size: number = Double(item.size ?? -1)
            case .kind: kind = Self.copy(item.kind)
            }
        }

        private static func copy(_ string: String) -> CFString {
            CFStringCreateMutableCopy(nil, 0, string as CFString)
        }

        func compare(_ other: SortableItem, key: SortKey, _ names: NameComparator) -> ComparisonResult {
            switch key {
            case .name: return names.compare(name, other.name)
            case .modified, .size:
                return number == other.number ? .orderedSame : number < other.number ? .orderedAscending : .orderedDescending
            case .kind: return names.compare(kind, other.kind)
            }
        }
    }
}

/// Orders like `localizedStandardCompare`, which looks up the locale behind a lock on every call and so does not run in parallel.
struct NameComparator {
    private let locale: CFLocale

    /// `Locale.current` would not do: it follows the languages the app is translated into, the system's order does not.
    init(
        collationOrder: String? = UserDefaults.standard.string(forKey: "AppleCollationOrder"),
        languages: [String] = Locale.preferredLanguages
    ) {
        let order = collationOrder ?? languages.first ?? Locale.current.identifier
        // Comparing in zh-Hans_US and other unusual regions makes all threads contend for the locale, ten times slower.
        // Simplified Chinese sorts the same in every region.
        let isSimplifiedChinese = order.hasPrefix("zh-Hans") && !order.contains("@")
        locale = Locale(identifier: isSimplifiedChinese ? "zh-Hans_CN" : order) as CFLocale
    }

    func compare(_ a: CFString, _ b: CFString) -> ComparisonResult {
        let options: CFStringCompareFlags = [
            .compareCaseInsensitive, .compareNumerically, .compareLocalized, .compareWidthInsensitive, .compareForcedOrdering,
        ]
        let range = CFRange(location: 0, length: CFStringGetLength(a))
        return ComparisonResult(rawValue: CFStringCompareWithOptionsAndLocale(a, b, range, options, locale).rawValue)!
    }
}

public enum FileSystem {
    /// Unlike `fileExists`, this also reports broken symbolic links.
    public static func exists(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0
    }

    /// Not the opposite of `exists`: an item inside a folder without access is neither.
    static func isMissing(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) != 0 && [ENOENT, ENOTDIR].contains(errno)
    }

    /// The name of the external disk `url` is on.
    static func diskName(of url: URL) -> String? {
        let parts = url.pathComponents
        return parts.count > 2 && parts[1] == "Volumes" ? parts[2] : nil
    }

    /// Tells apart disks with the same name. Some, such as network shares, have no identifier.
    static func diskIdentifier(_ name: String) -> String? {
        try? URL(fileURLWithPath: "/Volumes/\(name)").resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString
    }

    static func isLocked(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_flags & UInt32(UF_IMMUTABLE | SF_IMMUTABLE) != 0
    }

    public static func isDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    public static func isBrowsableFolder(_ url: URL) -> Bool {
        let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isPackageKey])
        return values?.isDirectory == true && values?.isPackage != true
    }

    /// A directory itself, not a link to one. Includes packages.
    static func isRealDirectory(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
    }

    struct Identity: Hashable {
        let device: dev_t
        let inode: ino_t
    }

    static func identity(_ url: URL) -> Identity? {
        var info = stat()
        return lstat(url.path, &info) == 0 ? Identity(device: info.st_dev, inode: info.st_ino) : nil
    }

    /// Like `isSameItem`, but a link to a folder counts as that folder.
    static func isSameFolder(_ a: URL, _ b: URL) -> Bool {
        var infoA = stat(), infoB = stat()
        guard stat(a.path, &infoA) == 0, stat(b.path, &infoB) == 0 else { return false }
        return infoA.st_dev == infoB.st_dev && infoA.st_ino == infoB.st_ino
    }

    public static func isSameItem(_ a: URL, _ b: URL) -> Bool {
        var infoA = stat(), infoB = stat()
        guard lstat(a.path, &infoA) == 0, lstat(b.path, &infoB) == 0 else { return false }
        return infoA.st_dev == infoB.st_dev && infoA.st_ino == infoB.st_ino
    }

    public static func isSameVolume(_ a: URL, _ b: URL) -> Bool {
        var infoA = stat(), infoB = stat()
        guard lstat(a.path, &infoA) == 0, stat(b.path, &infoB) == 0 else { return false }
        return infoA.st_dev == infoB.st_dev
    }

    /// Whether `url` is `ancestor` itself or lives anywhere below it.
    public static func isDescendant(_ url: URL, of ancestor: URL) -> Bool {
        // Only the parent is resolved, so a link to a folder is not mistaken for the folder.
        let child = canonicalPath(url), parent = canonicalPath(ancestor)
        if child == parent || isSameItem(url, ancestor) { return true }
        var current = URL(fileURLWithPath: child)
        while current.path != "/" {
            current.deleteLastPathComponent()
            if current.path == parent || isSameItem(current, ancestor) { return true }
        }
        return false
    }

    /// Spells the path the way the disk does, so `/users/ME` and `/Users/me` count as one folder.
    public static func withNamesOnDisk(_ url: URL) -> URL {
        var result = URL(fileURLWithPath: "/")
        for component in url.pathComponents.dropFirst() {
            result.appendPathComponent(component)
            // A mounted disk may be named differently from its folder, so only the case is taken over.
            guard let name = (try? result.resourceValues(forKeys: [.nameKey]))?.name,
                  name != component, name.caseInsensitiveCompare(component) == .orderedSame else { continue }
            result = result.deletingLastPathComponent().appendingPathComponent(name)
        }
        return result
    }

    public static func nearestExistingFolder(_ url: URL) -> URL {
        var current = url
        while !isDirectory(current), current.path != "/" {
            current = current.deletingLastPathComponent()
        }
        return current
    }

    private static func canonicalPath(_ url: URL) -> String {
        guard url.path != "/" else { return "/" }
        return url.deletingLastPathComponent().resolvingSymlinksInPath()
            .appendingPathComponent(url.lastPathComponent).path
    }
}
