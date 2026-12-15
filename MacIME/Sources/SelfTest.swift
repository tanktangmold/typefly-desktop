import AppKit
import SwiftUI

/// 开发用：Typefly --render-stickers <目录>：画 4 种静态表情包和 6 种动图，看 Mac 上画得对不对
enum SelfTest {
    static func renderStickers(to dir: String) {
        let url = URL(fileURLWithPath: dir)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        let ideas = [StickerIdea(caption: "Thank you!", emoji: "🙏"), StickerIdea(caption: "ありがとう", emoji: "😊"),
                     StickerIdea(caption: "Good night", emoji: "🌙"), StickerIdea(caption: "加油!", emoji: "💪")]
        for (i, style) in StickerStyle.allCases.enumerated() {
            let img = StickerRenderer.render(ideas[i % ideas.count], style: style, colorIndex: i)
            try? img.pngData()?.write(to: url.appendingPathComponent("static-\(style.rawValue).png"))
        }
        for (i, motion) in StickerMotion.allCases.enumerated() {
            if let a = StickerRenderer.animated(ideas[i % ideas.count], motion: motion, colorIndex: i, photo: nil) {
                try? a.gif.write(to: url.appendingPathComponent("motion-\(i).gif"))
            }
        }
        print("rendered to \(dir)")
    }

    /// 开发用：Typefly --settings-shot <png>：画设置面板（TF_PAGE=languages/translate/voice/screenshot/ai/help 选页，TF_HEIGHT 加高看全），放在屏幕外面画，不弹到用户眼前
    @MainActor static func settingsShot(to path: String) {
        NSApplication.shared.setActivationPolicy(.accessory)
        let model = SettingsWindowController.shared.model
        let host = NSHostingView(rootView: MacSettingsView(m: model).background(Color(nsColor: .windowBackgroundColor)))
        // TF_HEIGHT：设置越来越长，截不全时加高（Form 超出高度的部分不画）
        let height = Double(ProcessInfo.processInfo.environment["TF_HEIGHT"] ?? "") ?? 680
        host.frame = NSRect(x: 0, y: 0, width: 760, height: height)
        let w = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        w.contentView = host
        w.setFrameOrigin(NSPoint(x: -6000, y: -6000))
        w.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
            host.layoutSubtreeIfNeeded()
            if let rep = host.bitmapImageRepForCachingDisplay(in: host.bounds) {
                host.cacheDisplay(in: host.bounds, to: rep)
                try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
            print("wrote \(path)")
            exit(0)
        }
    }

    /// 开发用：Typefly --settings-selftest <png>：真的弹出设置面板，看它能不能成为当前窗口（能打字）、截一张图、按 Esc 会不会收起
    @MainActor static func firstScroll(in view: NSView?) -> NSScrollView? {
        guard let view else { return nil }
        if let s = view as? NSScrollView, s.documentView?.frame.height ?? 0 > s.frame.height + 100 { return s }
        for v in view.subviews { if let s = firstScroll(in: v) { return s } }
        return nil
    }

    @MainActor static func settingsSelfTest(shot path: String) {
        NSApplication.shared.setActivationPolicy(.accessory)
        let c = SettingsWindowController.shared
        c.show()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            let panel = NSApp.windows.first { $0 is SettingsPanel }
            print("shown \(c.isShown) key \(panel?.isKeyWindow == true) frame \(panel.map { NSStringFromRect($0.frame) } ?? "-")")
            if let panel {
                // 开发用：TF_SCROLL=像素 先往下滚这么多再截（看下面几节）
                if let y = ProcessInfo.processInfo.environment["TF_SCROLL"].flatMap(Double.init),
                   let scroll = Self.firstScroll(in: panel.contentView) {
                    scroll.contentView.scroll(to: NSPoint(x: 0, y: y))
                    scroll.reflectScrolledClipView(scroll.contentView)
                    panel.display()
                    RunLoop.main.run(until: Date().addingTimeInterval(0.4))
                }
                let task = Process()
                task.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
                task.arguments = ["-x", "-o", "-l", String(panel.windowNumber), path]
                try? task.run()
                task.waitUntilExit()
                let esc = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime,
                                           windowNumber: panel.windowNumber, context: nil, characters: "\u{1b}",
                                           charactersIgnoringModifiers: "\u{1b}", isARepeat: false, keyCode: 53)!
                NSApp.postEvent(esc, atStart: false)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                print("after Esc shown \(c.isShown)")
                exit(0)
            }
        }
    }
}
