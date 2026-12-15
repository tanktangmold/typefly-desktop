import AppKit
import CoreImage.CIFilterBuiltins

/// 电脑版免费，付费在 iPhone 版（用户 12-15）：设置顶上的小卡片、菜单「iPhone 版…」都从这里打开 App Store。
/// 只是入口：不弹窗、不提醒，用户自己点才打开。
enum PhoneApp {
    /// ct=mac-ime：App Store Connect 里能看到有多少人是从 Mac 版点过去的
    static let url = URL(string: "https://apps.apple.com/app/apple-store/id6838579900?pt=129798777&ct=mac-ime&mt=8")!

    static func open() { NSWorkspace.shared.open(url) }

    /// 二维码：iPhone 相机对着扫就打开 App Store（白底黑码，深色模式也扫得出）
    static let qrCode: NSImage = {
        let f = CIFilter.qrCodeGenerator()
        f.message = Data(url.absoluteString.utf8)
        f.correctionLevel = "M"
        guard let ci = f.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)),
              let cg = CIContext().createCGImage(ci, from: ci.extent) else { return NSImage() }
        let size = NSSize(width: cg.width + 32, height: cg.height + 32)
        return NSImage(size: size, flipped: false) { r in
            NSColor.white.setFill(); r.fill()
            NSGraphicsContext.current?.cgContext.interpolationQuality = .none
            NSGraphicsContext.current?.cgContext.draw(cg, in: CGRect(x: 16, y: 16, width: cg.width, height: cg.height))
            return true
        }
    }()
}
