import AppKit

// Gives a file its own Finder icon (X12: the .dmg shows the app's icon instead of the generic disk-image document).
//
//   swiftc -O scripts/file-icon.swift -o <tool>
//   <tool> set <icon.icns> <file>     the icon, as Finder's custom icon of the file
//   <tool> check <file>               exit 0 when the file has a custom icon
//
// macOS keeps a custom icon in the file's extended attributes (com.apple.ResourceFork + the custom-icon flag in com.apple.FinderInfo):
// the file's data — and so the disk image's own signature — is untouched. It travels with a Finder copy, AirDrop or a disk; a plain
// web download drops extended attributes and with them the icon.
let args = CommandLine.arguments
switch args.dropFirst().first {
case "set" where args.count == 4:
    guard let icon = NSImage(contentsOfFile: args[2]) else {
        FileHandle.standardError.write(Data("file-icon: cannot read the icon \(args[2])\n".utf8)); exit(1)
    }
    guard NSWorkspace.shared.setIcon(icon, forFile: args[3], options: []) else {
        FileHandle.standardError.write(Data("file-icon: could not set the icon of \(args[3])\n".utf8)); exit(1)
    }
case "check" where args.count == 3:
    // the custom-icon flag (0x0400) in bytes 8–9 of com.apple.FinderInfo, and the icon itself in the resource fork
    var info = [UInt8](repeating: 0, count: 32)
    let read = getxattr(args[2], "com.apple.FinderInfo", &info, info.count, 0, 0)
    let flagged = read >= 10 && (UInt16(info[8]) << 8 | UInt16(info[9])) & 0x0400 != 0
    let fork = getxattr(args[2], "com.apple.ResourceFork", nil, 0, 0, 0)
    exit(flagged && fork > 0 ? 0 : 1)
default:
    FileHandle.standardError.write(Data("usage: file-icon set <icon.icns> <file> | check <file>\n".utf8)); exit(2)
}
