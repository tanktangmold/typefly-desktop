import UIKit
import Vision
import CoreImage

/// 表情包用的「我的照片」：在 App 里挑照片，在手机上把人（或宠物）抠出来，存成透明底 PNG。
/// 键盘做表情包时用它代替 emoji，配上对方语言的字。照片只存在这台手机的 App Group 里，不上传。
enum MyPhotos {
    static let limit = 12
    /// 聊天表情不需要高清：抠好的图最长边 400 像素，键盘里读也省内存
    static let side = 400
    private static let selectedKey = "stickerPhotoName"

    private static var folder: URL? {
        let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppGroup.id)
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        guard let dir = base?.appendingPathComponent("MyPhotos", isDirectory: true) else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 新的在前
    static func files() -> [URL] {
        guard let dir = folder,
              let urls = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        else { return [] }
        return urls.filter { $0.pathExtension == "png" }.sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    static func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
        if selected?.lastPathComponent == url.lastPathComponent { selected = nil }
    }

    /// 键盘里选中的那张（记住，下次打开键盘还是它）
    static var selected: URL? {
        get {
            guard let name = AppGroup.defaults.string(forKey: selectedKey) else { return nil }
            return files().first { $0.lastPathComponent == name }
        }
        set { AppGroup.defaults.set(newValue?.lastPathComponent, forKey: selectedKey) }
    }

    static func image(_ url: URL, maxPixel: Int = side) -> UIImage? {
        guard let data = try? Data(contentsOf: url), let cg = TextRecognizer.downsample(data, maxPixel: maxPixel) else { return nil }
        return UIImage(cgImage: cg)
    }

    enum AddError: Error { case unreadable }

    /// 抠图并保存；返回是否真的抠出了主体（没抠出来就裁成圆角方形）
    @discardableResult
    static func add(_ data: Data) throws -> Bool {
        guard let source = TextRecognizer.downsample(data, maxPixel: 1200) else { throw AddError.unreadable }
        let cut = cutOut(source)
        let final = fit(cut ?? roundedSquare(source))
        guard let png = final.pngData(), let dir = folder else { throw AddError.unreadable }
        let url = dir.appendingPathComponent("\(Int(Date().timeIntervalSince1970 * 1000)).png")
        try png.write(to: url)
        for old in files().dropFirst(limit) { remove(old) }
        selected = url
        return cut != nil
    }

    /// iOS 17 起系统自带的「抠主体」（和照片 App 长按抠图同一个能力），全在手机上完成
    private static func cutOut(_ image: CGImage) -> CGImage? {
        let handler = VNImageRequestHandler(cgImage: image)
        let request = VNGenerateForegroundInstanceMaskRequest()
        do {
            try handler.perform([request])
            guard let obs = request.results?.first, !obs.allInstances.isEmpty else { return nil }
            let buffer = try obs.generateMaskedImage(ofInstances: obs.allInstances, from: handler, croppedToInstancesExtent: true)
            let ci = CIImage(cvPixelBuffer: buffer)
            return CIContext().createCGImage(ci, from: ci.extent)
        } catch {
            return nil
        }
    }

    /// 没抠出来：取中间的正方形，裁成圆角
    private static func roundedSquare(_ image: CGImage) -> CGImage {
        let s = min(image.width, image.height)
        let crop = CGRect(x: (image.width - s) / 2, y: (image.height - s) / 2, width: s, height: s)
        let square = image.cropping(to: crop) ?? image
        let size = CGSize(width: s, height: s)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        let out = UIGraphicsImageRenderer(size: size, format: format).image { _ in
            UIBezierPath(roundedRect: CGRect(origin: .zero, size: size), cornerRadius: CGFloat(s) * 0.2).addClip()
            UIImage(cgImage: square).draw(in: CGRect(origin: .zero, size: size))
        }
        return out.cgImage ?? square
    }

    private static func fit(_ image: CGImage) -> UIImage {
        let w = CGFloat(image.width), h = CGFloat(image.height)
        let k = min(1, CGFloat(side) / max(w, h))
        let size = CGSize(width: (w * k).rounded(), height: (h * k).rounded())
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: size, format: format).image { _ in
            UIImage(cgImage: image).draw(in: CGRect(origin: .zero, size: size))
        }
    }
}
