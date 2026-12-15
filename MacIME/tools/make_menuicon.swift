import AppKit
// 菜单栏输入法图标：圆角框里一个「自」（模板图，系统按深浅色自动上色）
func rep(_ px: Int) -> NSBitmapImageRep {
    let r = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: px, pixelsHigh: px, bitsPerSample: 8, samplesPerPixel: 4,
                             hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
    r.size = NSSize(width: 16, height: 16)
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: r)
    let box = NSRect(x: 1, y: 1, width: 14, height: 14)
    NSColor.black.setFill()
    NSBezierPath(roundedRect: box, xRadius: 3.5, yRadius: 3.5).fill()
    NSGraphicsContext.current?.compositingOperation = .destinationOut
    let s = NSAttributedString(string: "自", attributes: [.font: NSFont.systemFont(ofSize: 11.5, weight: .bold), .foregroundColor: NSColor.black])
    let sz = s.size()
    s.draw(at: NSPoint(x: (16 - sz.width) / 2, y: (16 - sz.height) / 2 + 0.3))
    NSGraphicsContext.restoreGraphicsState()
    return r
}
let img = NSImage(size: NSSize(width: 16, height: 16))
img.addRepresentation(rep(16)); img.addRepresentation(rep(32))
try! img.tiffRepresentation!.write(to: URL(fileURLWithPath: CommandLine.arguments[1]))
