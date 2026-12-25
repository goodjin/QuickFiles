import Foundation

/// Reads a folder's entries together with their details in a few system calls, instead of several per file.
enum BulkListing {
    private struct Entry {
        var name = ""
        var type: fsobj_type_t = 0
        var modified: Date?
        var finderInfo: (type: UInt32, flags: UInt16) = (0, 0)
        var permissions: UInt32 = 0
        var flags: UInt32 = 0
        var isMountPoint = false
        var size: Int64?
    }

    /// What decides the kind of a plain file or folder.
    private struct KindKey: Hashable {
        let isDirectory: Bool
        let isExecutable: Bool
        let finderType: UInt32
        let suffix: Substring
        let isSuffixWholeName: Bool
    }

    private struct Kind {
        let name: String
        let iconGroup: String?
    }

    /// Returns nil when the folder cannot be read this way.
    static func items(in folder: URL, showHidden: Bool) -> [FileItem]? {
        let descriptor = open(folder.resolvingSymlinksInPath().path, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }

        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(bitPattern: ATTR_CMN_ERROR | ATTR_CMN_NAME
            | ATTR_CMN_OBJTYPE | ATTR_CMN_MODTIME | ATTR_CMN_FNDRINFO | ATTR_CMN_ACCESSMASK | ATTR_CMN_FLAGS)
        request.dirattr = attrgroup_t(ATTR_DIR_MOUNTSTATUS)
        request.fileattr = attrgroup_t(ATTR_FILE_DATALENGTH)

        let capacity = 256 * 1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: capacity, alignment: 16)
        defer { buffer.deallocate() }
        var items: [FileItem] = []
        var kinds: [KindKey: Kind] = [:]
        while true {
            let count = getattrlistbulk(descriptor, &request, buffer, capacity, 0)
            guard count >= 0 else { return nil }
            if count == 0 { return items }
            var position = UnsafeRawPointer(buffer)
            for _ in 0..<count {
                guard let entry = parse(position) else { return nil }
                position += Int(position.loadUnaligned(as: UInt32.self))
                let item = item(entry, in: folder, kinds: &kinds)
                if showHidden || !item.isHidden { items.append(item) }
            }
        }
    }

    /// Returns nil when the system could not read the entry's details.
    private static func parse(_ start: UnsafeRawPointer) -> Entry? {
        var field = start + MemoryLayout<UInt32>.size
        func next<T>(_ type: T.Type) -> T {
            defer { field += MemoryLayout<T>.size }
            return field.loadUnaligned(as: type)
        }
        var entry = Entry()
        let returned = next(attribute_set_t.self)
        func has(_ attribute: Int32) -> Bool { returned.commonattr & attrgroup_t(bitPattern: attribute) != 0 }

        // Fields follow in this fixed order; those not returned take no space.
        if has(ATTR_CMN_ERROR), next(UInt32.self) != 0 { return nil }
        guard has(ATTR_CMN_NAME) else { return nil }
        let nameStart = field
        let name = next(attrreference_t.self)
        entry.name = String(cString: (nameStart + Int(name.attr_dataoffset)).assumingMemoryBound(to: CChar.self))
        guard has(ATTR_CMN_OBJTYPE) else { return nil }
        entry.type = next(fsobj_type_t.self)
        if has(ATTR_CMN_MODTIME) {
            let time = next(timespec.self)
            entry.modified = Date(timeIntervalSinceReferenceDate:
                Double(time.tv_sec) - Date.timeIntervalBetween1970AndReferenceDate + Double(time.tv_nsec) / 1e9)
        }
        if has(ATTR_CMN_FNDRINFO) {
            entry.finderInfo = (
                UInt32(bigEndian: field.loadUnaligned(as: UInt32.self)),
                UInt16(bigEndian: field.loadUnaligned(fromByteOffset: 8, as: UInt16.self))
            )
            field += 32
        }
        if has(ATTR_CMN_ACCESSMASK) { entry.permissions = next(UInt32.self) }
        if has(ATTR_CMN_FLAGS) { entry.flags = next(UInt32.self) }
        if returned.dirattr & attrgroup_t(ATTR_DIR_MOUNTSTATUS) != 0 { entry.isMountPoint = next(UInt32.self) != 0 }
        if returned.fileattr & attrgroup_t(ATTR_FILE_DATALENGTH) != 0 { entry.size = next(off_t.self) }
        return entry
    }

    private static func item(_ entry: Entry, in folder: URL, kinds: inout [KindKey: Kind]) -> FileItem {
        let isDirectory = entry.type == VDIR.rawValue
        let dot = entry.name.utf8.lastIndex(of: UInt8(ascii: "."))
        // Aliases, bundles and items hidden by Finder are marked in the Finder flags.
        let specialFlags: UInt16 = 0x8000 | 0x4000 | 0x2000
        let isPlain = (isDirectory || entry.type == VREG.rawValue) && entry.finderInfo.flags & specialFlags == 0
            && !entry.isMountPoint && entry.flags & UInt32(SF_FIRMLINK) == 0 && !(isDirectory && dot != nil)
        guard isPlain else {
            return FileItem(url: folder.appendingPathComponent(entry.name, isDirectory: isDirectory))
        }

        let key = KindKey(
            isDirectory: isDirectory, isExecutable: !isDirectory && entry.permissions & 0o111 != 0,
            finderType: isDirectory ? 0 : entry.finderInfo.type,
            suffix: dot.map { entry.name[$0...] } ?? (isDirectory || !isWord(entry.name) ? "" : entry.name[...]),
            isSuffixWholeName: dot == entry.name.startIndex
        )
        let kind: Kind
        if let known = kinds[key] {
            kind = known
        } else {
            let example = FileItem(url: folder.appendingPathComponent(entry.name, isDirectory: isDirectory))
            // Folders such as Downloads have icons of their own.
            kind = Kind(name: example.kind, iconGroup: isDirectory ? nil
                : "\(key.isExecutable) \(key.finderType) \(key.isSuffixWholeName) \(key.suffix)")
            kinds[key] = kind
        }
        let hasCustomIcon = entry.finderInfo.flags & 0x0400 != 0
        return FileItem(
            folder: folder, name: entry.name, isFolder: isDirectory,
            isHidden: entry.name.hasPrefix(".") || entry.flags & UInt32(UF_HIDDEN) != 0,
            size: isDirectory ? nil : entry.size, modified: entry.modified, kind: kind.name,
            iconGroup: hasCustomIcon ? nil : kind.iconGroup
        )
    }

    /// Some names without an extension, such as README, have a kind of their own.
    private static func isWord(_ name: String) -> Bool {
        name.utf8.allSatisfy { UInt8(ascii: "a")...UInt8(ascii: "z") ~= $0 | 0x20 || $0 == UInt8(ascii: "_") }
    }
}
