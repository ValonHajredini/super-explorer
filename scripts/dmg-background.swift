import AppKit
// The disk image window's background picture (X11), from the artwork Codex drew (Resources/dmg/background-art.png; the prompt is
// Resources/dmg/background-prompt.txt — no words in the art, image models garble them): the art at 540 × 360 points × scale, with the
// caption drawn crisply in the system font. The window and the icon places are scripts/dmg-layout.swift's `Layout`.
//
//   swiftc -O scripts/dmg-background.swift -o /private/tmp/dmg-background
//   /private/tmp/dmg-background Resources/dmg/background-art.png /private/tmp/bg.png 1
//   /private/tmp/dmg-background Resources/dmg/background-art.png /private/tmp/bg@2x.png 2
//   tiffutil -cathidpicheck /private/tmp/bg.png /private/tmp/bg@2x.png -out Resources/dmg/background.tiff
let art = NSImage(contentsOfFile: CommandLine.arguments[1])!
let out = CommandLine.arguments[2]
let scale = CGFloat(Double(CommandLine.arguments[3])!)
let size = NSSize(width: 540 * scale, height: 360 * scale)
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width), pixelsHigh: Int(size.height), bitsPerSample: 8,
                           samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
NSGraphicsContext.saveGraphicsState()
NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
NSGraphicsContext.current?.imageInterpolation = .high
art.draw(in: NSRect(origin: .zero, size: size), from: .zero, operation: .copy, fraction: 1)
// the caption, centred, at y = 292 pt from the top (under the icon names, above the part a window's title bar can take)
let caption = "Drag Super Explorer to Applications to install it"
let style = NSMutableParagraphStyle(); style.alignment = .center
let attrs: [NSAttributedString.Key: Any] = [
    .font: NSFont.systemFont(ofSize: 13 * scale, weight: .medium),
    .foregroundColor: NSColor(srgbRed: 0x6E / 255, green: 0x6E / 255, blue: 0x73 / 255, alpha: 1),
    .paragraphStyle: style,
]
let height = 18 * scale
let fromTop = 292 * scale
caption.draw(in: NSRect(x: 0, y: size.height - fromTop - height / 2, width: size.width, height: height), withAttributes: attrs)
NSGraphicsContext.restoreGraphicsState()
try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: out))
print("wrote \(out) \(Int(size.width))x\(Int(size.height))")
