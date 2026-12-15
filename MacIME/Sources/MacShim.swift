import Foundation
import ImageIO

/// iPhone 版的 DeviceWording 用 UIDevice；Mac 输入法里「iPhone / 手机」都换成 Mac
enum DeviceWording {
    static let name: String? = "Mac"
    static var isMac: Bool { true }
    static func adapt(_ s: String) -> String {
        s.replacingOccurrences(of: "iPhone", with: "Mac").replacingOccurrences(of: "手机", with: "Mac")
    }
}

/// 调试日志：~/Library/Logs/Typefly-IME.log（环境里不用开关，文件不存在就不写）
enum DebugLog {
    static let url = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/Typefly-IME.log")
    static func write(_ s: String) {
        guard let h = try? FileHandle(forWritingTo: url) else { return }
        h.seekToEndOfFile()
        h.write(Data("\(Date()) \(s)\n".utf8))
        try? h.close()
    }
}

/// iPhone 版的 TextRecognizer 里有 iOS 才有的内存检查；表情包只用到它的缩图
enum TextRecognizer {
    static func downsample(_ data: Data, maxPixel: Int) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let opts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
    }
}
