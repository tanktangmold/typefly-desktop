// Mac 输入法用的「UIKit」：只实现 iPhone 版表情包代码（Shared/Stickers.swift、SVGDrawing.swift、MyPhotos.swift）
// 用到的那几个类型，底层是 AppKit + Core Graphics。这样那几份源文件不用改就能在 Mac 上编译，
// iPhone 版改了表情包，Mac 版重新编译就跟上。
// 坐标和 UIKit 一样：左上角是原点，y 向下。

@_exported import AppKit
@_exported import CoreGraphics
@_exported import Foundation

public typealias UIColor = NSColor
public typealias UIFont = NSFont

// MARK: - 当前绘图上下文（UIGraphicsImageRenderer 里设置）

private var contextStack: [CGContext] = []

public func UIGraphicsGetCurrentContext() -> CGContext? {
    contextStack.last ?? NSGraphicsContext.current?.cgContext
}

// MARK: - UIImage

public final class UIImage: NSObject {
    public let cgImage: CGImage?
    public let scale: CGFloat
    public private(set) var images: [UIImage]?
    public private(set) var duration: TimeInterval = 0

    public init(cgImage: CGImage, scale: CGFloat = 1, orientation: Int = 0) {
        self.cgImage = cgImage
        self.scale = scale
    }

    public convenience init?(data: Data) {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        self.init(cgImage: cg)
    }

    public convenience init?(contentsOfFile path: String) {
        guard let data = FileManager.default.contents(atPath: path) else { return nil }
        self.init(data: data)
    }

    public var size: CGSize {
        guard let cg = cgImage else { return .zero }
        return CGSize(width: CGFloat(cg.width) / scale, height: CGFloat(cg.height) / scale)
    }

    public static func animatedImage(with images: [UIImage], duration: TimeInterval) -> UIImage? {
        guard let first = images.first, let cg = first.cgImage else { return nil }
        let out = UIImage(cgImage: cg, scale: first.scale)
        out.images = images
        out.duration = duration
        return out
    }

    /// 画进当前上下文（上下文是左上角原点，CGImage 要再翻一次才是正的）
    public func draw(in rect: CGRect) {
        guard let ctx = UIGraphicsGetCurrentContext(), let cg = cgImage else { return }
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(cg, in: CGRect(origin: .zero, size: rect.size))
        ctx.restoreGState()
    }

    public func draw(at point: CGPoint) { draw(in: CGRect(origin: point, size: size)) }

    public func pngData() -> Data? {
        guard let cg = cgImage else { return nil }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, cg, nil)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    /// 给 AppKit 显示用
    public var nsImage: NSImage {
        guard let cg = cgImage else { return NSImage() }
        return NSImage(cgImage: cg, size: size)
    }
}

// MARK: - UIGraphicsImageRenderer

public final class UIGraphicsImageRendererFormat: NSObject {
    public var scale: CGFloat = 1
    public var opaque = false
    public enum Range { case automatic, standard, extended, unspecified }
    public var preferredRange: Range = .automatic
    public static func `default`() -> UIGraphicsImageRendererFormat { UIGraphicsImageRendererFormat() }
    public override init() {}
}

public final class UIGraphicsImageRendererContext {
    public let cgContext: CGContext
    public let format: UIGraphicsImageRendererFormat
    init(_ c: CGContext, _ f: UIGraphicsImageRendererFormat) { cgContext = c; format = f }
    public func fill(_ rect: CGRect) { cgContext.fill(rect) }
}

public final class UIGraphicsImageRenderer {
    let size: CGSize
    let format: UIGraphicsImageRendererFormat

    public init(size: CGSize, format: UIGraphicsImageRendererFormat = .default()) {
        self.size = size
        self.format = format
    }

    public convenience init(bounds: CGRect, format: UIGraphicsImageRendererFormat = .default()) {
        self.init(size: bounds.size, format: format)
    }

    public func image(actions: (UIGraphicsImageRendererContext) -> Void) -> UIImage {
        let w = max(1, Int((size.width * format.scale).rounded()))
        let h = max(1, Int((size.height * format.scale).rounded()))
        let info = format.opaque ? CGImageAlphaInfo.noneSkipLast.rawValue : CGImageAlphaInfo.premultipliedLast.rawValue
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: info) else {
            return UIImage(cgImage: CGImage(width: 1, height: 1, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 4,
                                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: info),
                                            provider: CGDataProvider(data: Data(count: 4) as CFData)!, decode: nil,
                                            shouldInterpolate: false, intent: .defaultIntent)!)
        }
        // 和 UIKit 一样：左上角原点，单位是点
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: format.scale, y: -format.scale)
        ctx.interpolationQuality = .high
        let previous = NSGraphicsContext.current
        NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
        contextStack.append(ctx)
        actions(UIGraphicsImageRendererContext(ctx, format))
        contextStack.removeLast()
        NSGraphicsContext.current = previous
        return UIImage(cgImage: ctx.makeImage()!, scale: format.scale)
    }

    public func pngData(actions: (UIGraphicsImageRendererContext) -> Void) -> Data {
        image(actions: actions).pngData() ?? Data()
    }
}

// MARK: - UIBezierPath

public final class UIBezierPath: NSObject {
    public private(set) var path = CGMutablePath()
    public var lineWidth: CGFloat = 1
    public var lineJoinStyle: CGLineJoin = .miter
    public var lineCapStyle: CGLineCap = .butt
    public var usesEvenOddFillRule = false

    public override init() {}

    public convenience init(rect: CGRect) {
        self.init()
        path.addRect(rect)
    }

    public convenience init(ovalIn rect: CGRect) {
        self.init()
        path.addEllipse(in: rect)
    }

    public convenience init(roundedRect rect: CGRect, cornerRadius: CGFloat) {
        self.init()
        let r = min(cornerRadius, rect.width / 2, rect.height / 2)
        path.addRoundedRect(in: rect, cornerWidth: r, cornerHeight: r)
    }

    public convenience init(cgPath: CGPath) {
        self.init()
        path.addPath(cgPath)
    }

    public convenience init(arcCenter center: CGPoint, radius: CGFloat, startAngle: CGFloat, endAngle: CGFloat, clockwise: Bool) {
        self.init()
        addArc(withCenter: center, radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: clockwise)
    }

    public var cgPath: CGPath { path.copy()! }
    public var bounds: CGRect { path.boundingBoxOfPath }
    public var currentPoint: CGPoint { path.currentPoint }
    public var isEmpty: Bool { path.isEmpty }

    public func move(to p: CGPoint) { path.move(to: p) }
    public func addLine(to p: CGPoint) { path.addLine(to: p) }
    public func addQuadCurve(to p: CGPoint, controlPoint c: CGPoint) { path.addQuadCurve(to: p, control: c) }
    public func addCurve(to p: CGPoint, controlPoint1 c1: CGPoint, controlPoint2 c2: CGPoint) {
        path.addCurve(to: p, control1: c1, control2: c2)
    }
    /// UIKit 的 clockwise 是在 y 向下的坐标里说的，和 Core Graphics 的参数意思相反
    public func addArc(withCenter c: CGPoint, radius: CGFloat, startAngle: CGFloat, endAngle: CGFloat, clockwise: Bool) {
        path.addArc(center: c, radius: radius, startAngle: startAngle, endAngle: endAngle, clockwise: !clockwise)
    }
    public func close() { path.closeSubpath() }
    public func append(_ other: UIBezierPath) { path.addPath(other.path) }
    public func apply(_ t: CGAffineTransform) {
        var t = t
        if let p = path.mutableCopy(using: &t) { path = p }
    }

    public func fill() {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.addPath(path)
        ctx.fillPath(using: usesEvenOddFillRule ? .evenOdd : .winding)
    }

    public func fill(with mode: CGBlendMode, alpha: CGFloat) {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.saveGState()
        ctx.setBlendMode(mode)
        ctx.setAlpha(alpha)
        fill()
        ctx.restoreGState()
    }

    public func stroke() {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.saveGState()
        ctx.setLineWidth(lineWidth)
        ctx.setLineJoin(lineJoinStyle)
        ctx.setLineCap(lineCapStyle)
        ctx.addPath(path)
        ctx.strokePath()
        ctx.restoreGState()
    }

    public func addClip() {
        guard let ctx = UIGraphicsGetCurrentContext() else { return }
        ctx.addPath(path)
        ctx.clip(using: usesEvenOddFillRule ? .evenOdd : .winding)
    }

    public func contains(_ p: CGPoint) -> Bool { path.contains(p) }
}

// MARK: - 颜色

public extension NSColor {
    /// UIKit 的 getRed 对任何颜色都能用；AppKit 要先转成 RGB
    @discardableResult
    func uiGetRed(_ r: inout CGFloat, _ g: inout CGFloat, _ b: inout CGFloat, _ a: inout CGFloat) -> Bool {
        guard let c = usingColorSpace(.sRGB) else { return false }
        c.getRed(&r, green: &g, blue: &b, alpha: &a)
        return true
    }
}

// MARK: - 图片方向、剪贴板（TextRecognizer 用）

public extension UIImage {
    enum Orientation: Int { case up, down, left, right, upMirrored, downMirrored, leftMirrored, rightMirrored }
    var imageOrientation: Orientation { .up }
}

public final class UIPasteboard {
    public static let general = UIPasteboard()
    private var pb: NSPasteboard { .general }
    public var types: [String] { pb.types?.map(\.rawValue) ?? [] }
    public var hasImages: Bool { pb.canReadItem(withDataConformingToTypes: ["public.image"]) }
    public var changeCount: Int { pb.changeCount }
    public var string: String? {
        get { pb.string(forType: .string) }
        set { pb.clearContents(); if let newValue { pb.setString(newValue, forType: .string) } }
    }
    public func data(forPasteboardType type: String) -> Data? { pb.data(forType: NSPasteboard.PasteboardType(type)) }
    public func setData(_ data: Data, forPasteboardType type: String) {
        pb.clearContents()
        pb.setData(data, forType: NSPasteboard.PasteboardType(type))
    }
    public func setItems(_ items: [[String: Any]]) {
        pb.clearContents()
        for item in items {
            let pi = NSPasteboardItem()
            for (type, value) in item {
                if let d = value as? Data { pi.setData(d, forType: NSPasteboard.PasteboardType(type)) }
                else if let s = value as? String { pi.setString(s, forType: NSPasteboard.PasteboardType(type)) }
            }
            pb.writeObjects([pi])
        }
    }
}
