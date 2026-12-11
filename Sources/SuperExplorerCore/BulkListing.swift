import Darwin
import Foundation

/// Reads a folder with `getattrlistbulk(2)`: the kernel hands back thousands of entries — name, type, dates, flags, size — per
/// system call, so a folder of 100,000 files costs ~0.4 s instead of one `stat`-like question per file.
/// (`FileManager.contentsOfDirectory(includingPropertiesForKeys:)` uses the same call underneath but then builds a `URL` per
/// entry and answers every `resourceValues` through them, which doubles the time.)
///
/// Returns `nil` for anything unusual — the folder cannot be opened, it is not on an APFS / HFS+ volume (`isTrustedVolume`), a read
/// fails half way, an entry could not be read or has a name that is not UTF-8 — and the caller lists with `FileManager`, which
/// also produces the proper error for the UI.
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
        /// The Finder flags (`FileInfo.finderFlags` / `FolderInfo.finderFlags`): `kHasBundle`, `kIsAlias`…
        var finderFlags: UInt16
        /// Data length of a regular file.
        var size: Int64?
    }

    static let regular: UInt32 = 1
    static let directory: UInt32 = 2
    static let symlink: UInt32 = 5
    /// `UF_HIDDEN`: Finder's "hidden" flag (chflags hidden).
    static let hiddenFlag: UInt32 = 0x8000
    /// Finder flag `kHasBundle`: a folder the Finder treats as a package whatever its name.
    static let bundleFinderFlag: UInt16 = 0x2000
    /// Finder flag `kIsAlias`: a Finder alias file (its Kind is "Alias" whatever its extension).
    static let aliasFinderFlag: UInt16 = 0x8000

    static func read(_ directory: String) -> [Raw]? {
        var fd = open(directory, O_RDONLY | O_DIRECTORY | O_CLOEXEC)
        while fd < 0, errno == EINTR { fd = open(directory, O_RDONLY | O_DIRECTORY | O_CLOEXEC) }
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        guard isTrustedVolume(fd) else { return nil }

        var request = attrlist()
        request.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        request.commonattr =
            attrgroup_t(ATTR_CMN_RETURNED_ATTRS) | attrgroup_t(ATTR_CMN_ERROR) | attrgroup_t(ATTR_CMN_NAME)
            | attrgroup_t(ATTR_CMN_OBJTYPE) | attrgroup_t(ATTR_CMN_CRTIME) | attrgroup_t(ATTR_CMN_MODTIME)
            | attrgroup_t(ATTR_CMN_ACCTIME) | attrgroup_t(ATTR_CMN_FNDRINFO) | attrgroup_t(ATTR_CMN_FLAGS)
            | attrgroup_t(ATTR_CMN_ADDEDTIME)
        request.fileattr = attrgroup_t(ATTR_FILE_DATALENGTH)

        let bufferSize = 512 * 1024
        let buffer = UnsafeMutableRawPointer.allocate(byteCount: bufferSize, alignment: 8)
        defer { buffer.deallocate() }

        // a folder that changes while it is read may hand an entry back twice (the man page says so); its modification time before
        // and after tells whether that could have happened, so the usual read pays nothing for the check
        let stampBefore = modificationStamp(fd)
        var out: [Raw] = []
        out.reserveCapacity(256)
        while true {
            let count = getattrlistbulk(fd, &request, buffer, bufferSize, 0)
            if count < 0 {
                if errno == EINTR { continue }  // a signal arrived: nothing was consumed, ask again
                return nil
            }
            if count == 0 {
                let stampAfter = modificationStamp(fd)
                if stampBefore == nil || stampAfter == nil || stampBefore! != stampAfter! { return withoutRepeats(out) }
                return out
            }
            var record = UnsafeRawPointer(buffer)
            let end = UnsafeRawPointer(buffer) + bufferSize
            for _ in 0..<Int(count) {
                // never trust a length: a record that would run past the buffer means "do not understand this volume" → FileManager
                guard end - record >= minimumRecord else { return nil }
                let length = Int(record.loadUnaligned(as: UInt32.self))
                guard length >= minimumRecord, length <= end - record, let raw = parse(record, length: length) else { return nil }
                out.append(raw)
                record += length
            }
        }
    }

    private static func modificationStamp(_ fd: Int32) -> (Int, Int)? {
        var info = stat()
        guard fstat(fd, &info) == 0 else { return nil }
        return (info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec)
    }

    /// Every name once (the first time it came), in the order read: a row per file, and no two entries with one URL.
    static func withoutRepeats(_ raws: [Raw]) -> [Raw] {
        var seen = Set<String>(minimumCapacity: raws.count)
        return raws.filter { seen.insert($0.name).inserted }
    }

    /// Only APFS and HFS+ are read in bulk — the volumes this reader was compared with `FileManager` on, field for field
    /// (`BulkListingTests`). Anything else (exFAT, FAT, SMB, NFS, WebDAV…) is left to `FileManager`: the kernel answers the call
    /// there too, but not with the same list — a volume without native extended attributes keeps them in AppleDouble files
    /// (`._name`, one per file), which `FileManager` and Finder never list and the raw call returns as ordinary files
    /// (measured on exFAT: 6,024 names for 3,012 files).
    private static func isTrustedVolume(_ fd: Int32) -> Bool {
        var info = statfs()
        guard fstatfs(fd, &info) == 0 else { return false }
        let type = withUnsafeBytes(of: &info.f_fstypename) { raw in
            String(decoding: raw.prefix { $0 != 0 }, as: UTF8.self)
        }
        return type == "apfs" || type == "hfs"
    }

    /// `u32 length` + the returned-attributes set + the name's reference: what every record has.
    private static let minimumRecord = 4 + MemoryLayout<attribute_set_t>.size + MemoryLayout<attrreference_t>.size

    /// One record: `u32 length`, the set of attributes that follow, then those attributes in the order of their bits — except
    /// `ATTR_CMN_ERROR`, which comes first (see the man page). `nil` = a record this reader will not vouch for (an entry the
    /// kernel could not read, a name that is not UTF-8, a record shorter than what its bits say it holds): the caller lists with
    /// `FileManager` instead, which answers such a folder the way it always did.
    private static func parse(_ record: UnsafeRawPointer, length: Int) -> Raw? {
        let recordEnd = record + length
        var p = record + 4
        let returned = p.loadUnaligned(as: attribute_set_t.self)
        p += MemoryLayout<attribute_set_t>.size

        var raw = Raw(
            name: "", objectType: 0, created: nil, modified: nil, accessed: nil, added: nil, flags: 0, finderFlags: 0, size: nil)
        let common = returned.commonattr
        // the fixed-size part follows from the bits: check once that the record holds it, then read without a check per field
        func has(_ bit: Int32) -> Bool { common & attrgroup_t(bit) != 0 }
        var fixed = MemoryLayout<attrreference_t>.size
        if has(ATTR_CMN_ERROR) { fixed += 4 }
        if has(ATTR_CMN_OBJTYPE) { fixed += 4 }
        for bit in [ATTR_CMN_CRTIME, ATTR_CMN_MODTIME, ATTR_CMN_ACCTIME, ATTR_CMN_ADDEDTIME] where has(bit) {
            fixed += MemoryLayout<timespec>.size
        }
        if has(ATTR_CMN_FNDRINFO) { fixed += 32 }
        if has(ATTR_CMN_FLAGS) { fixed += 4 }
        if returned.fileattr & attrgroup_t(ATTR_FILE_DATALENGTH) != 0 { fixed += 8 }
        guard recordEnd - p >= fixed else { return nil }

        func date(_ at: inout UnsafeRawPointer) -> Date {
            let t = at.loadUnaligned(as: timespec.self)
            at += MemoryLayout<timespec>.size
            return Date(timeIntervalSince1970: TimeInterval(t.tv_sec) + TimeInterval(t.tv_nsec) / 1_000_000_000)
        }

        if common & attrgroup_t(ATTR_CMN_ERROR) != 0 {
            guard p.loadUnaligned(as: UInt32.self) == 0 else { return nil }
            p += 4
        }
        guard common & attrgroup_t(ATTR_CMN_NAME) != 0 else { return nil }
        let reference = p.loadUnaligned(as: attrreference_t.self)
        // `attr_length` counts the terminating NUL
        let nameStart = p + Int(reference.attr_dataoffset)
        let nameBytes = Int(reference.attr_length) - 1
        guard reference.attr_dataoffset > 0, nameBytes > 0, nameStart + nameBytes < recordEnd,
            let name = String(validating: UnsafeRawBufferPointer(start: nameStart, count: nameBytes), as: UTF8.self)
        else { return nil }
        raw.name = name
        p += MemoryLayout<attrreference_t>.size

        if common & attrgroup_t(ATTR_CMN_OBJTYPE) != 0 {
            raw.objectType = p.loadUnaligned(as: UInt32.self)
            p += 4
        }
        if common & attrgroup_t(ATTR_CMN_CRTIME) != 0 { raw.created = date(&p) }
        if common & attrgroup_t(ATTR_CMN_MODTIME) != 0 { raw.modified = date(&p) }
        if common & attrgroup_t(ATTR_CMN_ACCTIME) != 0 { raw.accessed = date(&p) }
        if common & attrgroup_t(ATTR_CMN_FNDRINFO) != 0 {
            // FileInfo / FolderInfo: the 16-bit Finder flags sit at offset 8 of the 32 bytes, big-endian, for files and folders alike
            raw.finderFlags = UInt16(bigEndian: (p + 8).loadUnaligned(as: UInt16.self))
            p += 32
        }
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
