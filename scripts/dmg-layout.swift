// Writes the .DS_Store that gives the disk image its window: where the window sits, its size, the icon size, and where the app and
// the Applications link are, so the picture says "drag the app onto Applications". No Finder, no AppleScript, no third-party tool:
// Finder keeps this in a small binary file (a "buddy allocator" holding a B-tree) which this script writes by hand.
//
//   swiftc -O scripts/dmg-layout.swift -o <tool>
//   <tool> write <out .DS_Store> <app name> <applications link name> [<background picture>]
//   <tool> check <.DS_Store>            re-reads a file and prints what it holds (exit 1 when it is not what `write` makes)
//
// The background picture (X11) is a file ON THE MOUNTED DISK IMAGE (`<volume>/.background/background.tiff`): Finder finds it through
// a bookmark (`pBBk`, made here with `URL.bookmarkData`, so it names that volume and that file) and `icvp`'s `backgroundType` 2.
//
// The format (documented by Wim Lewis for Mac::Finder::DSStore, and by the Mozilla wiki "DS_Store File Format"):
//   header   00 00 00 01 'Bud1', root block offset, root block size, root block offset again, 16 unknown bytes (offsets count from byte 4)
//   root     u32 N offsets, u32 0, N × block address (offset | log2 size), zero padding up to a multiple of 256 entries,
//            u32 count of table-of-contents entries { u8 length, name, u32 block number }, then 32 free lists { u32 count, offsets }
//   DSDB     the B-tree header block: root node block, height, record count, node count, page size 0x1000
//   node     u32 P (0 for a leaf), u32 record count, records: u32 name length (UTF-16 units), UTF-16BE name, 4 byte property id,
//            4 byte type ('blob', 'long', 'type', 'bool', 'ustr'), the value
// The allocator is laid out the way Finder's own files and the `ds_store` library behind dmgbuild lay it out (checked against that
// library): block 0 is the root block, the header gives the root block's whole size (2048), the "unknown" header bytes are Finder's,
// and the free lists account for every byte of the 2 GB address space the blocks do not use. `check` verifies all of that.
import Foundation

struct Out {
    var data = Data()
    mutating func u8(_ v: UInt8) { data.append(v) }
    mutating func u32(_ v: UInt32) { data.append(contentsOf: [UInt8(v >> 24 & 0xff), UInt8(v >> 16 & 0xff), UInt8(v >> 8 & 0xff), UInt8(v & 0xff)]) }
    mutating func bytes(_ d: Data) { data.append(d) }
    mutating func ascii(_ s: String) { data.append(contentsOf: Array(s.utf8)) }
    mutating func utf16be(_ s: String) { for unit in s.utf16 { data.append(UInt8(unit >> 8)); data.append(UInt8(unit & 0xff)) } }
    mutating func pad(to size: Int) { if data.count < size { data.append(Data(repeating: 0, count: size - data.count)) } }
}

struct Record {
    var name: String
    var id: String    // 'Iloc', 'bwsp'…
    var type: String  // 'blob', 'long', 'type'
    var value: Data   // already encoded

    var encoded: Data {
        var o = Out()
        o.u32(UInt32(name.utf16.count))
        o.utf16be(name)
        o.ascii(id)
        o.ascii(type)
        o.bytes(value)
        return o.data
    }

    static func blob(_ name: String, _ id: String, _ payload: Data) -> Record {
        var o = Out()
        o.u32(UInt32(payload.count))
        o.bytes(payload)
        return Record(name: name, id: id, type: "blob", value: o.data)
    }
    static func long(_ name: String, _ id: String, _ v: UInt32) -> Record {
        var o = Out()
        o.u32(v)
        return Record(name: name, id: id, type: "long", value: o.data)
    }
    static func type(_ name: String, _ id: String, _ four: String) -> Record {
        var o = Out()
        o.ascii(four)
        return Record(name: name, id: id, type: "type", value: o.data)
    }
}

func plist(_ dict: [String: Any]) -> Data {
    (try? PropertyListSerialization.data(fromPropertyList: dict, format: .binary, options: 0)) ?? Data()
}

/// Where things go (points, in the window's own coordinates; the window has no toolbar, sidebar or status bar).
enum Layout {
    static let windowOrigin = (x: 200, y: 140)
    /// The frame, title bar included (32 pt): the content is 352 pt high, the picture 360 (X11) — the caption at 292 stays clear of a path
    /// bar, which Finder shows on every window when the user has turned it on, whatever this file says.
    static let windowSize = (w: 540, h: 384)
    static let iconSize = 128
    static let appCentre = (x: 150, y: 170)
    static let applicationsCentre = (x: 390, y: 170)
}

func records(app: String, applications: String, background: Data? = nil) -> [Record] {
    func iloc(_ x: Int, _ y: Int) -> Data {
        var o = Out()
        o.u32(UInt32(x)); o.u32(UInt32(y)); o.u32(0xFFFF_FFFF); o.u32(0xFFFF_0000)
        return o.data
    }
    let window = plist([
        "WindowBounds": "{{\(Layout.windowOrigin.x), \(Layout.windowOrigin.y)}, {\(Layout.windowSize.w), \(Layout.windowSize.h)}}",
        "ContainerShowSidebar": false, "ShowSidebar": false, "ShowToolbar": false, "ShowStatusBar": false, "ShowPathbar": false,
        "ShowTabView": false, "SidebarWidth": 0,
    ])
    let icons = plist([
        "viewOptionsVersion": 1, "arrangeBy": "none", "iconSize": Double(Layout.iconSize), "textSize": 13.0, "labelOnBottom": true,
        "showIconPreview": true, "showItemInfo": false, "gridSpacing": 100.0, "gridOffsetX": 0.0, "gridOffsetY": 0.0,
        // Finder's own icvp always has the colour, and without it Finder threw the whole record away (icon size 48 instead of 128,
        // no picture: read back with AppleScript from a real Finder window on the disk)
        "backgroundColorRed": 1.0, "backgroundColorGreen": 1.0, "backgroundColorBlue": 1.0,
        "backgroundType": background == nil ? 0 : 2,   // 2 = a picture (the `pBBk` bookmark below)
        "scrollPositionX": 0.0, "scrollPositionY": 0.0,
    ])
    var list: [Record] = [
        .blob(".", "bwsp", window), .blob(".", "icvp", icons), .long(".", "vSrn", 1), .type(".", "vstl", "icnv"),
        .blob(app, "Iloc", iloc(Layout.appCentre.x, Layout.appCentre.y)),
        .blob(applications, "Iloc", iloc(Layout.applicationsCentre.x, Layout.applicationsCentre.y)),
    ]
    if let background { list.append(.blob(".", "pBBk", background)) }
    return list
}

/// Finder sorts a folder's records by name without regard to case, then by property id.
func sorted(_ list: [Record]) -> [Record] {
    list.sorted { a, b in
        let (x, y) = (a.name.lowercased(), b.name.lowercased())
        return x != y ? x < y : a.id.lowercased() < b.id.lowercased()
    }
}

/// The buddy allocator's free lists: every block of the 2^31 address space that holds none of `used` (offset, log2 size), split
/// the way a buddy allocator splits — the list for size 2^n holds the offsets of the free blocks of that size.
func freeLists(used: [(offset: Int, log2: Int)]) -> [[UInt32]] {
    var lists = Array(repeating: [UInt32](), count: 32)
    func walk(_ offset: Int, _ log2: Int) {
        let size = 1 << log2
        let inside = used.filter { $0.offset >= offset && $0.offset < offset + size }
        if inside.isEmpty { lists[log2].append(UInt32(offset)); return }
        if inside.contains(where: { $0.offset == offset && $0.log2 == log2 }) { return }
        walk(offset, log2 - 1)
        walk(offset + size / 2, log2 - 1)
    }
    walk(0, 31)
    return lists
}

/// Finder's 16 header bytes after the three root-block words (meaning unknown; the `ds_store` library copies the same ones).
let finderHeaderTail: [UInt8] = [0x00, 0x00, 0x10, 0x0c, 0x00, 0x00, 0x00, 0x87, 0x00, 0x00, 0x20, 0x0b, 0x00, 0x00, 0x00, 0x00]

func buildStore(_ list: [Record]) -> Data {
    // buddy offsets count from file byte 4; the header takes the first 32 of them
    let header = (offset: 0x0, log2: 5)
    let dsdb = (offset: 0x20, log2: 5)  // block 1: the B-tree header, 20 bytes in a 32 byte block
    let root = (offset: 0x800, log2: 11)  // block 0: the root block (block list, table of contents, free lists)
    let leaf = (offset: 0x1000, log2: 12)  // block 2: the one leaf node, one page

    var node = Out()
    node.u32(0)
    node.u32(UInt32(list.count))
    for r in sorted(list) { node.bytes(r.encoded) }
    precondition(node.data.count <= 1 << leaf.log2, "the records do not fit one page")
    node.pad(to: 1 << leaf.log2)

    var tree = Out()
    tree.u32(2)  // root node: block 2
    tree.u32(0)  // height: the root is a leaf
    tree.u32(UInt32(list.count))
    tree.u32(1)  // nodes
    tree.u32(0x1000)
    tree.pad(to: 1 << dsdb.log2)

    let addresses: [UInt32] = [root, dsdb, leaf].map { UInt32($0.offset | $0.log2) }
    var info = Out()
    info.u32(UInt32(addresses.count))
    info.u32(0)
    for a in addresses { info.u32(a) }
    for _ in 0..<(256 - addresses.count) { info.u32(0) }
    info.u32(1)  // table of contents: "DSDB" → block 1
    info.u8(4); info.ascii("DSDB"); info.u32(1)
    for free in freeLists(used: [header, dsdb, root, leaf]) {
        info.u32(UInt32(free.count))
        for offset in free { info.u32(offset) }
    }
    precondition(info.data.count <= 1 << root.log2, "the root block does not fit its block")
    info.pad(to: 1 << root.log2)

    var file = Out()
    file.u32(1)
    file.ascii("Bud1")
    file.u32(UInt32(root.offset)); file.u32(UInt32(1 << root.log2)); file.u32(UInt32(root.offset))
    file.bytes(Data(finderHeaderTail))
    file.pad(to: dsdb.offset + 4)
    file.bytes(tree.data)
    file.pad(to: root.offset + 4)
    file.bytes(info.data)
    file.pad(to: leaf.offset + 4)
    file.bytes(node.data)
    return file.data
}

// MARK: reading back

struct In {
    let data: Data
    var at = 0
    init(_ d: Data, at: Int = 0) { data = d; self.at = at }
    mutating func u32() -> UInt32 {
        defer { at += 4 }
        guard at + 4 <= data.count else { return 0 }
        return data[at..<at + 4].reduce(0) { $0 << 8 | UInt32($1) }
    }
    mutating func u8() -> UInt8 { defer { at += 1 }; return at < data.count ? data[at] : 0 }
    mutating func take(_ n: Int) -> Data { defer { at += n }; return at + n <= data.count ? data[at..<at + n] : Data() }
}

func check(_ data: Data) -> [String]? {
    var problems: [String] = []
    var h = In(data)
    guard h.u32() == 1, String(decoding: h.take(4), as: UTF8.self) == "Bud1" else { return nil }
    let rootOffset = Int(h.u32()), rootSize = Int(h.u32()), again = Int(h.u32())
    if rootOffset != again { problems.append("root block offsets differ") }
    guard rootOffset + 4 + rootSize <= data.count else { return ["the root block lies outside the file"] }
    var r = In(data, at: rootOffset + 4)
    let count = Int(r.u32())
    _ = r.u32()
    var addresses: [UInt32] = []
    for _ in 0..<count { addresses.append(r.u32()) }
    r.at += ((256 - count % 256) % 256) * 4
    var toc: [String: Int] = [:]
    for _ in 0..<Int(r.u32()) {
        let n = Int(r.u8())
        let name = String(decoding: r.take(n), as: UTF8.self)
        toc[name] = Int(r.u32())
    }
    // the allocator itself: block 0 is the root block and the header gives its whole size; every block sits on a multiple of its
    // size; the header, the blocks and the free lists cover the 2^31 address space exactly once (what a buddy allocator guarantees)
    var spans: [(offset: Int, size: Int)] = [(0, 32)]
    for a in addresses where a != 0 { spans.append((Int(a & ~0x1f), 1 << Int(a & 0x1f))) }
    if let first = addresses.first, Int(first & ~0x1f) != rootOffset || 1 << Int(first & 0x1f) != rootSize {
        problems.append("block 0 is not the root block the header names (offset \(rootOffset), size \(rootSize))")
    }
    for log2 in 0..<32 {
        for _ in 0..<Int(r.u32()) { spans.append((Int(r.u32()), 1 << log2)) }
    }
    if spans.contains(where: { $0.offset % $0.size != 0 }) { problems.append("a block does not sit on a multiple of its size") }
    var next = 0
    for span in spans.sorted(by: { $0.offset < $1.offset }) {
        if span.offset != next { problems.append("the blocks and free lists leave a gap or overlap at \(next)"); break }
        next = span.offset + span.size
    }
    if next != 1 << 31, !problems.contains(where: { $0.hasPrefix("the blocks") }) {
        problems.append("the blocks and free lists cover \(next) bytes, not 2^31")
    }
    guard let dsdbBlock = toc["DSDB"], dsdbBlock < addresses.count else { return ["no DSDB in the table of contents"] }
    func block(_ n: Int) -> In? {
        guard n < addresses.count, addresses[n] != 0 else { return nil }
        let offset = Int(addresses[n] & ~0x1f), size = 1 << Int(addresses[n] & 0x1f)
        guard offset + 4 + size <= data.count else { return nil }
        return In(data, at: offset + 4)
    }
    guard var d = block(dsdbBlock) else { return ["the DSDB block is not in the file"] }
    let rootNode = Int(d.u32()), height = Int(d.u32()), total = Int(d.u32())
    _ = d.u32()
    let pageSize = d.u32()
    if pageSize != 0x1000 { problems.append("page size \(pageSize)") }
    if height != 0 { problems.append("this checker reads single-page stores only") }
    guard var n = block(rootNode) else { return ["the root node is not in the file"] }
    let children = n.u32()
    let records = Int(n.u32())
    if children != 0 { problems.append("the root node is not a leaf") }
    if records != total { problems.append("the header says \(total) records, the leaf holds \(records)") }
    var lines: [String] = []
    for _ in 0..<records {
        let len = Int(n.u32())
        let raw = n.take(len * 2)
        let display = String(data: raw, encoding: .utf16BigEndian) ?? "?"
        let id = String(decoding: n.take(4), as: UTF8.self), type = String(decoding: n.take(4), as: UTF8.self)
        switch type {
        case "blob":
            let size = Int(n.u32())
            let payload = n.take(size)
            if id == "bwsp", let p = try? PropertyListSerialization.propertyList(from: payload, format: nil) as? [String: Any] {
                lines.append("\(display) \(id) \(type) WindowBounds=\(p["WindowBounds"] ?? "?")")
            } else if id == "icvp", let p = try? PropertyListSerialization.propertyList(from: payload, format: nil) as? [String: Any] {
                lines.append("\(display) \(id) \(type) backgroundType=\(p["backgroundType"] ?? "?") iconSize=\(p["iconSize"] ?? "?")")
            } else if id == "pBBk" {
                // a bookmark: what it points at, as the system resolves it (without mounting anything)
                var stale = false
                let target = (try? URL(resolvingBookmarkData: Data(payload), options: [.withoutUI, .withoutMounting], bookmarkDataIsStale: &stale))?.path
                lines.append("\(display) \(id) \(type) background=\(target ?? "unresolved") (\(size) bytes)")
            } else if id == "Iloc" {
                var l = In(Data(payload))  // a slice keeps its old indices; Data(…) starts again at 0
                lines.append("\(display) \(id) \(type) at (\(l.u32()), \(l.u32()))")
            } else {
                lines.append("\(display) \(id) \(type) \(size) bytes")
            }
        case "long", "shor": lines.append("\(display) \(id) \(type) \(n.u32())")
        case "type": lines.append("\(display) \(id) \(type) \(String(decoding: n.take(4), as: UTF8.self))")
        case "bool": lines.append("\(display) \(id) \(type) \(n.u8())")
        default: problems.append("unknown value type '\(type)' for \(display) \(id)"); return problems
        }
    }
    return problems.isEmpty ? lines : problems.map { "PROBLEM: \($0)" } + lines
}

// MARK: command line

let args = CommandLine.arguments
switch args.dropFirst().first {
case "write" where args.count == 5 || args.count == 6:
    var background: Data?
    if args.count == 6 {
        // the picture must already be on the mounted volume: the bookmark names that volume and that file
        do { background = try URL(fileURLWithPath: args[5]).bookmarkData(options: [], includingResourceValuesForKeys: nil, relativeTo: nil) } catch {
            FileHandle.standardError.write(Data("cannot make a bookmark to \(args[5]): \(error)\n".utf8)); exit(1)
        }
    }
    let data = buildStore(records(app: args[3], applications: args[4], background: background))
    do { try data.write(to: URL(fileURLWithPath: args[2])) } catch { FileHandle.standardError.write(Data("cannot write \(args[2]): \(error)\n".utf8)); exit(1) }
    guard let lines = check(data), !lines.contains(where: { $0.hasPrefix("PROBLEM") }) else {
        FileHandle.standardError.write(Data("the file just written does not read back\n".utf8)); exit(1)
    }
case "check" where args.count == 3:
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: args[2])), let lines = check(data) else {
        FileHandle.standardError.write(Data("\(args[2]): not a DS_Store file\n".utf8)); exit(1)
    }
    lines.forEach { print($0) }
    exit(lines.contains(where: { $0.hasPrefix("PROBLEM") }) ? 1 : 0)
default:
    FileHandle.standardError.write(Data("usage: dmg-layout write <out> <app name> <applications name> [<background>] | check <.DS_Store>\n".utf8)); exit(2)
}
