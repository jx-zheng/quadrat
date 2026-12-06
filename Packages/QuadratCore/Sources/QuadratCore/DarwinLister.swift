import Foundation

#if os(macOS)
import Darwin

struct BulkItem {
    var nameOffset: Int32
    var nameLength: UInt16
    var allocBytes: UInt64
    var logicalBytes: UInt64
    var linkCount: UInt32
    var device: UInt64
    var fileID: UInt64
    var bits: UInt8

    static let directory: UInt8 = 1
    static let symlink: UInt8 = 2
    static let mount: UInt8 = 4
    static let denied: UInt8 = 8
}

struct BulkPage {
    var storage: [UInt8] = []
    var items: [BulkItem] = []
    var outcome: ListOutcome = .failed

    func forEach(_ body: (StreamedRecord) -> Void) {
        storage.withUnsafeBufferPointer { raw in
            guard let base = raw.baseAddress else { return }
            for item in items {
                let name = UnsafeBufferPointer(start: base + Int(item.nameOffset), count: Int(item.nameLength))
                body(StreamedRecord(
                    name: name,
                    allocBytes: item.allocBytes,
                    logicalBytes: item.logicalBytes,
                    linkCount: item.linkCount,
                    device: item.device,
                    fileID: item.fileID,
                    isDirectory: item.bits & BulkItem.directory != 0,
                    isSymlink: item.bits & BulkItem.symlink != 0,
                    isMountPoint: item.bits & BulkItem.mount != 0,
                    mayShareBlocks: false,
                    privateBytes: 0,
                    inaccessible: item.bits & BulkItem.denied != 0
                ))
            }
        }
    }
}

/// Parallel-friendly `getattrlistbulk` lister. One open directory fd per call; the caller
/// bounds how many calls run at once. Symlinks are not followed (`O_NOFOLLOW`, `FSOPT_NOFOLLOW`).
public final class BulkDirectoryListing: DirectoryListing, BulkListing {
    /// Listing page size. The volume-root scan uses 32 KB so eight workers do not
    /// keep 2 MB of buffers resident. Other scans keep the 256 KB page.
    public let pageBytes: Int

    public init(pageBytes: Int = 256 * 1024) {
        self.pageBytes = max(16 * 1024, pageBytes)
    }

    func read(path: String, rootDevice: UInt64) -> BulkPage {
        var page = BulkPage()
        let fd = path.withCString { open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW) }
        if fd < 0 {
            if errno == EACCES || errno == EPERM { page.outcome = .inaccessible }
            else { page.outcome = .failed }
            return page
        }
        defer { close(fd) }

        var attr = attrlist()
        memset(&attr, 0, MemoryLayout<attrlist>.size)
        attr.bitmapcount = u_short(truncatingIfNeeded: ATTR_BIT_MAP_COUNT)
        attr.commonattr = Self.group(ATTR_CMN_RETURNED_ATTRS)
            | Self.group(ATTR_CMN_NAME)
            | Self.group(ATTR_CMN_DEVID)
            | Self.group(ATTR_CMN_OBJTYPE)
            | Self.group(ATTR_CMN_FILEID)
            | Self.group(ATTR_CMN_FLAGS)
            | Self.group(ATTR_CMN_ERROR)
        attr.dirattr = Self.group(ATTR_DIR_MOUNTSTATUS)
        attr.fileattr = Self.group(ATTR_FILE_LINKCOUNT)
            | Self.group(ATTR_FILE_TOTALSIZE)
            | Self.group(ATTR_FILE_ALLOCSIZE)

        var buffer = [UInt8](repeating: 0, count: pageBytes)
        let options: UInt64 = 0
        var yielded = 0
        page.items.reserveCapacity(256)
        while true {
            let count: Int32 = buffer.withUnsafeMutableBytes { raw in
                guard let base = raw.baseAddress else { return -1 }
                return getattrlistbulk(fd, &attr, base, raw.count, options)
            }
            if count == 0 { break }
            if count < 0 {
                if errno == ENOTSUP || errno == ENOTTY || errno == EINVAL {
                    page.outcome = yielded == 0 ? .unsupported : .entries([])
                    return page
                }
                if errno == EACCES || errno == EPERM {
                    page.outcome = .inaccessible
                    return page
                }
                page.outcome = .failed
                return page
            }
            if !Self.collect(buffer: buffer, count: Int(count), rootDevice: rootDevice, storage: &page.storage, into: &page.items) {
                page.outcome = yielded == 0 ? .unsupported : .entries([])
                return page
            }
            yielded += Int(count)
        }
        if yielded == 0 {
            page.outcome = .unsupported
            return page
        }
        page.outcome = .entries([])
        return page
    }

    public func list(path: String, rootDevice: UInt64) -> ListOutcome {
        var entries: [ListedEntry] = []
        let outcome = enumerateStream(path: path, rootDevice: rootDevice) { entries.append($0.materialized()) }
        if case .entries = outcome {
            return .entries(entries)
        }
        return outcome
    }

    public func enumerate(path: String, rootDevice: UInt64, _ body: (ListedEntry) -> Void) -> ListOutcome {
        enumerateStream(path: path, rootDevice: rootDevice) { body($0.materialized()) }
    }

    @inline(__always)
    public func enumerateStream(path: String, rootDevice: UInt64, _ body: (StreamedRecord) -> Void) -> ListOutcome {
        let fd = path.withCString { open($0, O_RDONLY | O_DIRECTORY | O_NOFOLLOW) }
        if fd < 0 {
            if errno == EACCES || errno == EPERM { return .inaccessible }
            if errno == ELOOP || errno == ENOTDIR { return .failed }
            return .failed
        }
        defer { close(fd) }

        var attr = attrlist()
        memset(&attr, 0, MemoryLayout<attrlist>.size)
        attr.bitmapcount = u_short(truncatingIfNeeded: ATTR_BIT_MAP_COUNT)
        attr.commonattr = Self.group(ATTR_CMN_RETURNED_ATTRS)
            | Self.group(ATTR_CMN_NAME)
            | Self.group(ATTR_CMN_DEVID)
            | Self.group(ATTR_CMN_OBJTYPE)
            | Self.group(ATTR_CMN_FILEID)
            | Self.group(ATTR_CMN_FLAGS)
            | Self.group(ATTR_CMN_ERROR)
        attr.dirattr = Self.group(ATTR_DIR_MOUNTSTATUS)
        attr.fileattr = Self.group(ATTR_FILE_LINKCOUNT)
            | Self.group(ATTR_FILE_TOTALSIZE)
            | Self.group(ATTR_FILE_ALLOCSIZE)

        var buffer = [UInt8](repeating: 0, count: pageBytes)
        // Match the getattrlistbulk(2) sample: options 0. O_NOFOLLOW on the directory fd
        // already stops the walk from following the directory itself.
        let options: UInt64 = 0
        var yielded = 0

        while true {
            let count: Int32 = buffer.withUnsafeMutableBytes { raw in
                guard let base = raw.baseAddress else { return -1 }
                return getattrlistbulk(fd, &attr, base, raw.count, options)
            }
            if count == 0 { break }
            if count < 0 {
                if errno == ENOTSUP || errno == ENOTTY || errno == EINVAL { return .unsupported }
                if errno == EACCES || errno == EPERM { return .inaccessible }
                return .failed
            }
            if !Self.parse(buffer: buffer, count: Int(count), rootDevice: rootDevice, body: body) {
                return yielded == 0 ? .unsupported : .entries([])
            }
            yielded += Int(count)
        }
        // A non-empty directory that comes back with nothing means the bulk call
        // did not iterate. Callers fall back to the POSIX lister.
        if yielded == 0 { return .unsupported }
        return .entries([])
    }

    /// Targeted probe for APFS clones. Failures are ignored; tiles keep allocated size.
    public static func cloneProbe(path: String) -> (shares: Bool, privateBytes: UInt64)? {
        var attr = attrlist()
        memset(&attr, 0, MemoryLayout<attrlist>.size)
        attr.bitmapcount = u_short(truncatingIfNeeded: ATTR_BIT_MAP_COUNT)
        attr.commonattr = Self.group(ATTR_CMNEXT_PRIVATESIZE) | Self.group(ATTR_CMNEXT_EXT_FLAGS)
        var buffer = [UInt8](repeating: 0, count: 64)
        let rc: Int32 = buffer.withUnsafeMutableBytes { raw in
            guard let base = raw.baseAddress else { return -1 }
            return path.withCString { cPath in
                getattrlist(
                    cPath,
                    &attr,
                    base,
                    raw.count,
                    UInt32(truncatingIfNeeded: FSOPT_NOFOLLOW) | UInt32(truncatingIfNeeded: FSOPT_ATTR_CMN_EXTENDED)
                )
            }
        }
        if rc != 0 { return nil }
        // FSOPT_ATTR_CMN_EXTENDED: common bits are the extended group.
        // PRIVATESIZE (0x8) precedes EXT_FLAGS (0x200). Both are 4-byte aligned.
        guard buffer.count >= 16 else { return nil }
        let length = Self.readU32(buffer, 0)
        guard length >= 16 else { return nil }
        let privateSize = Self.readU64(buffer, 4)
        let extFlags = Self.readU32(buffer, 12)
        let shares = (extFlags & 0x80) != 0 // EF_MAY_SHARE_BLOCKS
        return (shares, privateSize)
    }

    @inline(__always)
    private static func collect(
        buffer: [UInt8],
        count: Int,
        rootDevice: UInt64,
        storage: inout [UInt8],
        into items: inout [BulkItem]
    ) -> Bool {
        buffer.withUnsafeBufferPointer { raw in
            guard let base = raw.baseAddress else { return false }
            return collect(base: base, count: count, length: raw.count, rootDevice: rootDevice, storage: &storage, into: &items)
        }
    }

    private static func collect(
        base: UnsafePointer<UInt8>,
        count: Int,
        length bufferCount: Int,
        rootDevice: UInt64,
        storage: inout [UInt8],
        into items: inout [BulkItem]
    ) -> Bool {
        var cursor = 0
        let errorBit = group(ATTR_CMN_ERROR)
        let nameBit = group(ATTR_CMN_NAME)
        let devBit = group(ATTR_CMN_DEVID)
        let typeBit = group(ATTR_CMN_OBJTYPE)
        let flagsBit = group(ATTR_CMN_FLAGS)
        let fileBit = group(ATTR_CMN_FILEID)
        let mountBit = group(ATTR_DIR_MOUNTSTATUS)
        let linkBit = group(ATTR_FILE_LINKCOUNT)
        let totalBit = group(ATTR_FILE_TOTALSIZE)
        let allocBit = group(ATTR_FILE_ALLOCSIZE)
        let point = UInt32(truncatingIfNeeded: DIR_MNTSTATUS_MNTPOINT)
        for _ in 0..<count {
            if cursor + 4 > bufferCount { return false }
            let recordLength = Int(readU32(base, cursor))
            if recordLength < 24 || cursor + recordLength > bufferCount { return false }
            let record = cursor
            var field = cursor + 4
            let common = readU32(base, field)
            let dir = readU32(base, field + 8)
            let file = readU32(base, field + 12)
            field += 20
            let end = record + recordLength
            let error = (common & errorBit) != 0 ? take32(base, &field, end) : 0
            var nameStart = 0
            var nameCount = 0
            if (common & nameBit) != 0, field + 8 <= end {
                let nameRef = field
                let nameDelta = Int(readI32(base, field))
                let nameLength = Int(readU32(base, field + 4))
                field += 8
                let start = nameRef + nameDelta
                if start >= record, start + max(0, nameLength) <= end, nameLength > 0 {
                    nameStart = start
                    var trimmed = nameLength
                    while trimmed > 0 && base[start + trimmed - 1] == 0 { trimmed -= 1 }
                    nameCount = trimmed
                }
            }
            let devid = (common & devBit) != 0 ? take32(base, &field, end) : 0
            let objType = (common & typeBit) != 0 ? take32(base, &field, end) : 0
            if (common & flagsBit) != 0 { _ = take32(base, &field, end) }
            let fileID = (common & fileBit) != 0 ? take64(base, &field, end) : 0
            let mountStatus = (dir & mountBit) != 0 ? take32(base, &field, end) : 0
            let linkCount = (file & linkBit) != 0 ? take32(base, &field, end) : 1
            let totalSize = (file & totalBit) != 0 ? take64(base, &field, end) : 0
            let allocSize = (file & allocBit) != 0 ? take64(base, &field, end) : 0
            if nameCount == 0 || (nameCount == 1 && base[nameStart] == 46) || (nameCount == 2 && base[nameStart] == 46 && base[nameStart + 1] == 46) {
                cursor += recordLength
                continue
            }
            let offset = storage.count
            storage.append(contentsOf: UnsafeBufferPointer(start: base + nameStart, count: nameCount))
            var bits: UInt8 = 0
            let isDir = objType == VDIR.rawValue
            if isDir { bits |= BulkItem.directory }
            if objType == VLNK.rawValue { bits |= BulkItem.symlink }
            let device = UInt64(devid)
            if isDir && ((mountStatus & point) != 0 || (rootDevice != 0 && device != rootDevice && devid != 0)) {
                bits |= BulkItem.mount
            }
            if error == UInt32(EACCES) || error == UInt32(EPERM) { bits |= BulkItem.denied }
            items.append(BulkItem(
                nameOffset: Int32(offset),
                nameLength: UInt16(min(nameCount, Int(UInt16.max))),
                allocBytes: allocSize,
                logicalBytes: totalSize,
                linkCount: linkCount == 0 ? 1 : linkCount,
                device: device,
                fileID: fileID,
                bits: bits
            ))
            cursor += recordLength
        }
        return true
    }

    @inline(__always)
    private static func parse(buffer: [UInt8], count: Int, rootDevice: UInt64, body: (StreamedRecord) -> Void) -> Bool {
        buffer.withUnsafeBufferPointer { raw in
            guard let base = raw.baseAddress else { return false }
            return parse(base: base, count: count, length: raw.count, rootDevice: rootDevice, body: body)
        }
    }

    private static func parse(
        base: UnsafePointer<UInt8>,
        count: Int,
        length bufferCount: Int,
        rootDevice: UInt64,
        body: (StreamedRecord) -> Void
    ) -> Bool {
        var cursor = 0
        let errorBit = group(ATTR_CMN_ERROR)
        let nameBit = group(ATTR_CMN_NAME)
        let devBit = group(ATTR_CMN_DEVID)
        let typeBit = group(ATTR_CMN_OBJTYPE)
        let flagsBit = group(ATTR_CMN_FLAGS)
        let fileBit = group(ATTR_CMN_FILEID)
        let mountBit = group(ATTR_DIR_MOUNTSTATUS)
        let linkBit = group(ATTR_FILE_LINKCOUNT)
        let totalBit = group(ATTR_FILE_TOTALSIZE)
        let allocBit = group(ATTR_FILE_ALLOCSIZE)
        for _ in 0..<count {
            if cursor + 4 > bufferCount { return false }
            let recordLength = Int(readU32(base, cursor))
            if recordLength < 24 || cursor + recordLength > bufferCount { return false }
            let record = cursor
            var field = cursor + 4
            // attribute_set_t is five attrgroup_t values. ATTR_CMN_ERROR, when present,
            // is packed immediately after it, ahead of the other common attributes.
            let common = readU32(base, field)
            let dir = readU32(base, field + 8)
            let file = readU32(base, field + 12)
            field += 20
            func take32() -> UInt32 {
                let value = field + 4 <= record + recordLength ? readU32(base, field) : 0
                field += 4
                return value
            }
            func take64() -> UInt64 {
                let value = field + 8 <= record + recordLength ? readU64(base, field) : 0
                field += 8
                return value
            }
            let error = (common & errorBit) != 0 ? take32() : 0
            var nameStart = 0
            var nameCount = 0
            if (common & nameBit) != 0, field + 8 <= record + recordLength {
                let nameRef = field
                let nameDelta = Int(readI32(base, field))
                let nameLength = Int(readU32(base, field + 4))
                field += 8
                let start = nameRef + nameDelta
                let end = start + max(0, nameLength)
                if start >= record, end <= record + recordLength, nameLength > 0 {
                    nameStart = start
                    var trimmed = nameLength
                    while trimmed > 0 && base[start + trimmed - 1] == 0 { trimmed -= 1 }
                    nameCount = trimmed
                }
            }
            let devid = (common & devBit) != 0 ? take32() : 0
            let objType = (common & typeBit) != 0 ? take32() : 0
            if (common & flagsBit) != 0 { _ = take32() }
            let fileID = (common & fileBit) != 0 ? take64() : 0
            let mountStatus = (dir & mountBit) != 0 ? take32() : 0
            let linkCount = (file & linkBit) != 0 ? take32() : 1
            let totalSize = (file & totalBit) != 0 ? take64() : 0
            let allocSize = (file & allocBit) != 0 ? take64() : 0
            if nameCount > 0 {
                let isDir = objType == VDIR.rawValue
                let isLink = objType == VLNK.rawValue
                let device = UInt64(devid)
                let point = UInt32(truncatingIfNeeded: DIR_MNTSTATUS_MNTPOINT)
                let mount = isDir && ((mountStatus & point) != 0 || (rootDevice != 0 && device != rootDevice && devid != 0))
                let denied = error == UInt32(EACCES) || error == UInt32(EPERM)
                let name = UnsafeBufferPointer(start: base + nameStart, count: nameCount)
                let record = StreamedRecord(
                    name: name,
                    allocBytes: allocSize,
                    logicalBytes: totalSize,
                    linkCount: linkCount == 0 ? 1 : linkCount,
                    device: device,
                    fileID: fileID,
                    isDirectory: isDir,
                    isSymlink: isLink,
                    isMountPoint: mount,
                    mayShareBlocks: false,
                    privateBytes: 0,
                    inaccessible: denied
                )
                if !record.isDotOrEmpty {
                    body(record)
                }
            }
            cursor += recordLength
        }
        return true
    }

    /// Darwin imports some `ATTR_*` constants as `Int32` and others as `UInt32`.
    private static func group<T: BinaryInteger>(_ value: T) -> attrgroup_t {
        attrgroup_t(truncatingIfNeeded: value)
    }

    @inline(__always)
    private static func take32(_ base: UnsafePointer<UInt8>, _ field: inout Int, _ end: Int) -> UInt32 {
        let value = field + 4 <= end ? readU32(base, field) : 0
        field += 4
        return value
    }

    @inline(__always)
    private static func take64(_ base: UnsafePointer<UInt8>, _ field: inout Int, _ end: Int) -> UInt64 {
        let value = field + 8 <= end ? readU64(base, field) : 0
        field += 8
        return value
    }

    @inline(__always)
    private static func readU32(_ base: UnsafePointer<UInt8>, _ offset: Int) -> UInt32 {
        UnsafeRawPointer(base + offset).loadUnaligned(as: UInt32.self)
    }

    private static func readI32(_ base: UnsafePointer<UInt8>, _ offset: Int) -> Int32 {
        Int32(bitPattern: readU32(base, offset))
    }

    private static func readU64(_ base: UnsafePointer<UInt8>, _ offset: Int) -> UInt64 {
        UnsafeRawPointer(base + offset).loadUnaligned(as: UInt64.self)
    }

    private static func readU32(_ buffer: [UInt8], _ offset: Int) -> UInt32 {
        var value: UInt32 = 0
        withUnsafeMutableBytes(of: &value) { dest in
            dest.copyBytes(from: buffer[offset..<(offset + 4)])
        }
        return value
    }

    private static func readI32(_ buffer: [UInt8], _ offset: Int) -> Int32 {
        Int32(bitPattern: readU32(buffer, offset))
    }

    private static func readU64(_ buffer: [UInt8], _ offset: Int) -> UInt64 {
        var value: UInt64 = 0
        withUnsafeMutableBytes(of: &value) { dest in
            dest.copyBytes(from: buffer[offset..<(offset + 8)])
        }
        return value
    }
}

public enum CloneProbe {
    public static func apply(store: inout NodeStore, rootPath: String) {
        guard store.rootID != 0 else { return }
        func walk(_ id: UInt32, _ path: String) {
            let flags = store.flags(id)
            if flags.contains(.directory) {
                store.forEachChild(id) { child in
                    let childPath = path == "/" ? "/" + store.name(of: child) : path + "/" + store.name(of: child)
                    walk(child, childPath)
                }
                return
            }
            let size = store.bytes(id, .allocated)
            if size < (1 << 20) || flags.contains(.foldedAggregate) || flags.contains(.hardLinkDuplicate) {
                return
            }
            guard let probe = BulkDirectoryListing.cloneProbe(path: path), probe.shares else { return }
            store.insertFlags(.mayShareBlocks, on: id)
            // A clone's allocated size counts shared blocks. Store the unique size in the
            // node itself and do not keep a side table; that table was the root-scan RSS bump.
            if probe.privateBytes < size {
                store.setAllocatedBytes(id, probe.privateBytes)
            }
        }
        walk(store.rootID, rootPath)
        store.recomputeAll()
    }
}
#else
public enum CloneProbe {
    public static func apply(store: inout NodeStore, rootPath: String) {}
}
#endif
