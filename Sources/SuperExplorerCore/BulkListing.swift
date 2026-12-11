import Darwin
import Foundation

/// Reads a folder with `getattrlistbulk(2)`: the kernel hands back thousands of entries — name, type, dates, flags, size — per
/// system call, so a folder of 100,000 files costs ~0.4 s instead of one `stat`-like question per file.
/// (`FileManager.contentsOfDirectory(includingPropertiesForKeys:)` uses the same call underneath but then builds a `URL` per
/// entry and answers every `resourceValues` through them, which doubles the time.)
///
/// Returns `nil` for anything unusual — the folder cannot be opened, the file system does not support the call (some network and
/// FAT volumes), a read fails half way — and the caller lists with `FileManager`, which also produces the proper error for the UI.
enum BulkListing {
    struct Raw {
        var name: String
        /// `fsobj_type_t`: 1 regular file, 2 directory, 5 symbolic link…
        var objectType: UInt32
        var created: Date?
        var modified: Date?
        var accessed: Date?
        var added: Date?
        var flags: UInt32
        /// Data length of a regular file.
        var size: Int64?
    }

    static let regular: UInt32 = 1
    static let directory: UInt32 = 2
    static let symlink: UInt32 = 5
    /// `UF_HIDDEN`: Finder's "hidden" flag (chflags hidden).
    static let hiddenFlag: UInt32 = 0x8000

    static func read(_ directory: String) -> [Raw]? {
        let fd = open(directory, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        guard fd >= 0 else { return nil }
        defer { close(fd) }

        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.commonattr =
            attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_NAME) | attrgroup_t(ATTR_CMN_OBJTYPE)
            | attrgroup_t(ATTR_CMN_CRTIME) | attrgroup_t(ATTR_CMN_MODTIME) | attrgroup_t(ATTR_CMN_ACCTIME)
            | attrgroup_t(ATTR_CMN_FLAGS) | attrgroup_t(ATTR_CMN_ADDEDTIME)
        request.fileattr = attrgroup_t(ATTR_FILE_DATALENGTH)

        let bufferSize = 512 * 1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 8)
        defer { buffer.deallocate() }

        var out: [Raw] = []
        out.reserveCapacity(256)
        while true {
            let count = getattrlistbulk(fd, &request, buffer, bufferSize, 0)
            if count < 0 { return nil }
            if count == 0 { return out }
            var record = UnsafeRawPointer(buffer)
            for _ in 0..<Int(count) {
                let length = Int(record.loadUnaligned(as: UInt32.self))
                guard length >= 24, let raw = parse(record) else { return nil }
                out.append(raw)
                record += length
            }
        }
    }

    /// One record: `u32 length`, the set of attributes that follow, then those attributes in the order of their bits.
    private static func parse(_ record: UnsafeRawPointer) -> Raw? {
        var p = record + 4
        let returned = p.loadUnaligned(as: attribute_set_t.self)
        p += MemoryLayout<attribute_set_t>.size

        var raw = Raw(name: "", objectType: 0, created: nil, modified: nil, accessed: nil, added: nil, flags: 0, size: nil)
        let common = returned.commonattr

        func date(_ at: inout UnsafeRawPointer) -> Date {
            let t = at.loadUnaligned(as: timespec.self)
            at += MemoryLayout<timespec>.size
            return Date(timeIntervalSince1970: TimeInterval(t.tv_sec) + TimeInterval(t.tv_nsec) / 1_000_000_000)
        }

        guard common & attrgroup_t(ATTR_CMN_NAME) != 0 else { return nil }
        let reference = p.loadUnaligned(as: attrreference_t.self)
        let namePointer = (p + Int(reference.attr_dataoffset)).assumingMemoryBound(to: CChar.self)
        raw.name = String(cString: namePointer)
        p += MemoryLayout<attrreference_t>.size

        if common & attrgroup_t(ATTR_CMN_OBJTYPE) != 0 {
            raw.objectType = p.loadUnaligned(as: UInt32.self)
            p += 4
        }
        if common & attrgroup_t(ATTR_CMN_CRTIME) != 0 { raw.created = date(&p) }
        if common & attrgroup_t(ATTR_CMN_MODTIME) != 0 { raw.modified = date(&p) }
        if common & attrgroup_t(ATTR_CMN_ACCTIME) != 0 { raw.accessed = date(&p) }
        if common & attrgroup_t(ATTR_CMN_FLAGS) != 0 {
            raw.flags = p.loadUnaligned(as: UInt32.self)
            p += 4
        }
        if common & attrgroup_t(ATTR_CMN_ADDEDTIME) != 0 { raw.added = date(&p) }
        if returned.fileattr & attrgroup_t(ATTR_FILE_DATALENGTH) != 0 {
            raw.size = p.loadUnaligned(as: Int64.self)
            p += 8
        }
        return raw
    }
}
