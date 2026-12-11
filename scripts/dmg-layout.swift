// Writes the .DS_Store that gives the disk image its window: where the window sits, its size, the icon size, and where the app and
// the Applications link are, so the picture says "drag the app onto Applications". No Finder, no AppleScript, no third-party tool:
// Finder keeps this in a small binary file (a "buddy allocator" holding a B-tree) which this script writes by hand.
//
//   swiftc -O scripts/dmg-layout.swift -o <tool>
//   <tool> write <out .DS_Store> <app name> <applications link name>
//   <tool> check <.DS_Store>            re-reads a file and prints what it holds (exit 1 when it is not what `write` makes)
//
// The format (documented by Wim Lewis for Mac::Finder::DSStore, and by the Mozilla wiki "DS_Store File Format"):
//   header   00 00 00 01 'Bud1', root block offset, root block size, root block offset again, 16 unknown bytes (offsets count from byte 4)
//   root     u32 N offsets, u32 0, N × block address (offset | log2 size), zero padding up to a multiple of 256 entries,
//            u32 count of table-of-contents entries { u8 length, name, u32 block number }, then 32 free lists { u32 count, offsets }
//   DSDB     the B-tree header block: root node block, height, record count, node count, page size 0x1000
//   node     u32 P (0 for a leaf), u32 record count, records: u32 name length (UTF-16 units), UTF-16BE name, 4 byte property id,
//            4 byte type ('blob', 'long', 'type', 'bool', 'ustr'), the value
// Finder reads the file back from a read-only disk image and never writes it, so the free lists are empty.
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
    static let windowSize = (w: 540, h: 360)
    static let iconSize = 128
    static let appCentre = (x: 150, y: 170)
    static let applicationsCentre = (x: 390, y: 170)
}

func records(app: String, applications: String) -> [Record] {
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
        "showIconPreview": true, "showItemInfo": false, "gridSpacing": 100.0, "gridOffsetX": 0.0, "gridOffsetY": 0.0, "backgroundType": 0,
        "scrollPositionX": 0.0, "scrollPositionY": 0.0,
    ])
    return [
        .blob(".", "bwsp", window), .blob(".", "icvp", icons), .long(".", "vSrn", 1), .type(".", "vstl", "icnv"),
        .blob(app, "Iloc", iloc(Layout.appCentre.x, Layout.appCentre.y)),
        .blob(applications, "Iloc", iloc(Layout.applicationsCentre.x, Layout.applicationsCentre.y)),
    ]
}

/// Finder sorts a folder's records by name without regard to case, then by property id.
func sorted(_ list: [Record]) -> [Record] {
    list.sorted { a, b in
        let (x, y) = (a.name.lowercased(), b.name.lowercased())
        return x != y ? x < y : a.id.lowercased() < b.id.lowercased()
    }
}

func buildStore(_ list: [Record]) -> Data {
    // buddy offsets count from file byte 4; the header takes the first 32 of them
    let dsdbOffset = 0x20, dsdbLog2 = 5  // block 1: the B-tree header, 20 bytes in a 32 byte block
    let leafOffset = 0x1000, leafLog2 = 12  // block 2: the one leaf node, one page
    let rootOffset = 0x2000

    var leaf = Out()
    leaf.u32(0)
    leaf.u32(UInt32(list.count))
    for r in sorted(list) { leaf.bytes(r.encoded) }
    precondition(leaf.data.count <= 1 << leafLog2, "the records do not fit one page")
    leaf.pad(to: 1 << leafLog2)

    var dsdb = Out()
    dsdb.u32(2)  // root node: block 2
    dsdb.u32(0)  // height: the root is a leaf
    dsdb.u32(UInt32(list.count))
    dsdb.u32(1)  // nodes
    dsdb.u32(0x1000)
    dsdb.pad(to: 1 << dsdbLog2)

    let addresses: [UInt32] = [0, UInt32(dsdbOffset | dsdbLog2), UInt32(leafOffset | leafLog2)]
    var root = Out()
    root.u32(UInt32(addresses.count))
    root.u32(0)
    for a in addresses { root.u32(a) }
    for _ in 0..<(256 - addresses.count) { root.u32(0) }
    root.u32(1)  // table of contents: "DSDB" → block 1
    root.u8(4); root.ascii("DSDB"); root.u32(1)
    for _ in 0..<32 { root.u32(0) }  // free lists, all empty

    var file = Out()
    file.u32(1)
    file.ascii("Bud1")
    file.u32(UInt32(rootOffset)); file.u32(UInt32(root.data.count)); file.u32(UInt32(rootOffset))
    file.bytes(Data(repeating: 0, count: 16))
    file.pad(to: dsdbOffset + 4)
    file.bytes(dsdb.data)
    file.pad(to: leafOffset + 4)
    file.bytes(leaf.data)
    file.pad(to: rootOffset + 4)
    file.bytes(root.data)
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
case "write" where args.count == 5:
    let data = buildStore(records(app: args[3], applications: args[4]))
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
    FileHandle.standardError.write(Data("usage: dmg-layout write <out> <app name> <applications name> | check <.DS_Store>\n".utf8)); exit(2)
}
