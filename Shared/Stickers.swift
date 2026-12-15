import UIKit
import CryptoKit
import ImageIO
import UniformTypeIdentifiers

/// AI 表情包：用户用母语说心情或场景，键盘生成几张配着「对方语言」文字的表情包。
/// - 字和配的 emoji：交给用户选的 AI 服务（ChatGPT 订阅 / Claude / 其他）；iPhone 自带翻译就只翻译一句、按关键词配 emoji
/// - 图：在手机上用代码画（贴纸白边、3D 立体字、圆形徽章、漫画爆炸框），免费、不联网
/// - 用户填了 OpenAI 的 API Key 时，还能让 AI 真的画一张（gpt-image，费用走用户自己的 Key）

struct StickerIdea: Equatable {
    var caption: String
    var emoji: String
    /// AI 按这句话的语气挑的模版和颜色；没挑（iPhone 自带翻译）就轮流用
    var style: StickerStyle? = nil
    var color: Int? = nil
}

struct StickerSet: Equatable {
    var ideas: [StickerIdea]
    /// 英文的画面描述，给 AI 画图用
    var scene: String
}

// MARK: - 没有大模型时（iPhone 自带翻译）：按关键词配 emoji

enum StickerEmoji {
    private static let table: [(keys: [String], emoji: [String])] = [
        (["累", "困", "疲", "tired", "疲れ", "피곤"], ["😵‍💫", "🥱", "😮‍💨", "💤"]),
        (["开心", "高兴", "快乐", "棒", "happy", "嬉", "楽", "행복"], ["🥳", "😆", "🤩", "✨"]),
        (["谢", "感谢", "thank", "ありがと", "감사", "고마"], ["🙏", "🥰", "💐", "😊"]),
        (["晚安", "睡", "night", "おやすみ", "잘자"], ["😴", "🌙", "💤", "🛌"]),
        (["抱歉", "对不起", "sorry", "ごめん", "すみません", "미안"], ["🙇", "🥺", "😢", "🙏"]),
        (["加油", "努力", "fighting", "頑張", "화이팅"], ["💪", "🔥", "📣", "✊"]),
        (["哈哈", "笑", "lol", "haha", "笑", "ㅋㅋ"], ["🤣", "😂", "😹", "🙌"]),
        (["想你", "爱", "喜欢", "love", "好き", "사랑"], ["🥰", "💕", "😘", "🫶"]),
        (["饿", "吃", "hungry", "お腹", "배고"], ["🤤", "🍜", "🍣", "🍔"]),
        (["生气", "气死", "angry", "怒", "화나"], ["😤", "💢", "😡", "🙄"]),
        (["哭", "难过", "伤心", "sad", "悲し", "슬퍼"], ["😭", "🥲", "💧", "😢"]),
        (["好的", "收到", "ok", "了解", "알겠"], ["👌", "👍", "🫡", "✅"]),
        (["早", "morning", "おはよう", "좋은 아침"], ["☀️", "🌞", "☕", "😊"]),
        (["生日", "birthday", "誕生日", "생일"], ["🎂", "🎉", "🥳", "🎁"]),
        (["惊", "天哪", "wow", "びっくり", "대박"], ["😱", "🤯", "😳", "‼️"]),
    ]

    static func pick(for text: String) -> [String] {
        let lower = text.lowercased()
        for row in table where row.keys.contains(where: { lower.contains($0) }) { return row.emoji }
        return ["😊", "🥰", "😆", "👍"]
    }
}

// MARK: - 在手机上画表情包

enum StickerStyle: String, CaseIterable {
    case dieCut   // 贴纸：大 emoji + 白边 + 描边字
    case pop3D    // 3D 立体字
    case badge    // 圆形徽章
    case comic    // 漫画爆炸框
}

/// 动图表情：同一句话、同一张照片，在手机上逐帧画，拷贝出去是 GIF（LINE 里透明、会动）
enum StickerMotion: CaseIterable {
    case bounce, shake, heartbeat, flash, pop, burst
    /// 帧数和每帧时长（秒）
    var frames: [Double] {
        switch self {
        case .bounce: return Array(repeating: 0.06, count: 10)
        case .shake: return Array(repeating: 0.05, count: 8)
        case .heartbeat: return Array(repeating: 0.08, count: 12)
        case .flash: return Array(repeating: 0.12, count: 6)
        case .pop: return Array(repeating: 0.05, count: 9) + [0.9]
        case .burst: return Array(repeating: 0.1, count: 6)
        }
    }
}

enum StickerRenderer {
    /// 输出 480×480 透明底 PNG（聊天里看着清楚，又不占内存）
    static let pixels: CGFloat = 480
    private static let unit: CGFloat = 360   // 下面的坐标都按 360 画，再整体放大

    private struct Palette { let fill: UIColor; let dark: UIColor; let light: UIColor }
    /// 和 palettes 顺序一致，给 AI 挑颜色用
    static let colorNames = ["pink", "violet", "teal", "orange", "blue"]
    private static let palettes: [Palette] = [
        Palette(fill: UIColor(red: 1.00, green: 0.36, blue: 0.54, alpha: 1), dark: UIColor(red: 0.54, green: 0.11, blue: 0.26, alpha: 1), light: UIColor(red: 1.00, green: 0.88, blue: 0.92, alpha: 1)),
        Palette(fill: UIColor(red: 0.48, green: 0.36, blue: 1.00, alpha: 1), dark: UIColor(red: 0.18, green: 0.11, blue: 0.50, alpha: 1), light: UIColor(red: 0.91, green: 0.89, blue: 1.00, alpha: 1)),
        Palette(fill: UIColor(red: 0.09, green: 0.72, blue: 0.65, alpha: 1), dark: UIColor(red: 0.02, green: 0.32, blue: 0.29, alpha: 1), light: UIColor(red: 0.85, green: 0.97, blue: 0.94, alpha: 1)),
        Palette(fill: UIColor(red: 1.00, green: 0.55, blue: 0.12, alpha: 1), dark: UIColor(red: 0.48, green: 0.23, blue: 0.00, alpha: 1), light: UIColor(red: 1.00, green: 0.93, blue: 0.82, alpha: 1)),
        Palette(fill: UIColor(red: 0.24, green: 0.55, blue: 1.00, alpha: 1), dark: UIColor(red: 0.06, green: 0.24, blue: 0.52, alpha: 1), light: UIColor(red: 0.88, green: 0.93, blue: 1.00, alpha: 1)),
    ]

    /// photo：用户自己的照片（已抠好的透明底），有就代替 emoji
    static func render(_ idea: StickerIdea, style: StickerStyle, colorIndex: Int, photo: UIImage? = nil) -> UIImage {
        let p = palettes[abs(colorIndex) % palettes.count]
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: CGSize(width: pixels, height: pixels), format: format).image { r in
            let ctx = r.cgContext
            ctx.scaleBy(x: pixels / unit, y: pixels / unit)
            switch style {
            case .dieCut: dieCut(idea, p, photo, ctx)
            case .pop3D: pop3D(idea, p, photo, ctx)
            case .badge: badge(idea, p, photo, ctx)
            case .comic: comic(idea, p, photo, ctx)
            }
        }
    }

    /// AI 用代码画的图（SVG）+ 白色贴纸描边 + 对方语言的字
    /// photo：用户自己的照片（已抠好）。AI 只画了四周的氛围，照片放在中间，盖在画上
    static func render(sketch: SVGDrawing, caption text: String, colorIndex: Int, photo: UIImage? = nil) -> UIImage {
        let p = palettes[abs(colorIndex) % palettes.count]
        // 先把 SVG 画成一张透明底的小图，才能用「白色阴影」一圈圈描出贴纸白边
        let artFormat = UIGraphicsImageRendererFormat()
        artFormat.scale = 1
        artFormat.opaque = false
        let artSide: CGFloat = 400
        let art = UIGraphicsImageRenderer(size: CGSize(width: artSide, height: artSide), format: artFormat).image { r in
            sketch.draw(in: r.cgContext, rect: CGRect(x: 0, y: 0, width: artSide, height: artSide))
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: CGSize(width: pixels, height: pixels), format: format).image { r in
            let ctx = r.cgContext
            ctx.scaleBy(x: pixels / unit, y: pixels / unit)
            // 有照片时 AI 画的是四周的氛围：铺满整张贴纸，照片盖在中间
            let artRect = photo == nil ? CGRect(x: 60, y: 4, width: 240, height: 240)
                                       : CGRect(x: 20, y: -6, width: 320, height: 320)
            withSoftShadow(ctx) {
                let k = pixels / unit
                for i in 0..<16 {
                    let a = CGFloat(i) / 16 * .pi * 2
                    ctx.saveGState()
                    ctx.setShadow(offset: CGSize(width: cos(a) * 7 * k, height: sin(a) * 7 * k), blur: 0,
                                  color: UIColor.white.cgColor)
                    art.draw(in: artRect)
                    ctx.restoreGState()
                }
                art.draw(in: artRect)
            }
            if let photo {
                // 和 SVG 里留给照片的区域对齐（512 坐标的 x 136–376、y 90–400 → artRect 里中心约 (180, 147)）
                withSoftShadow(ctx) {
                    figure("", photo, size: 118, center: CGPoint(x: 180, y: 147), outline: 6, ctx: ctx)
                }
            }
            if !text.isEmpty {
                withSoftShadow(ctx) {
                    caption(text, in: CGRect(x: 14, y: 240, width: 332, height: 112), maxSize: 58,
                            fill: p.fill, layers: [(.white, 34), (p.dark, 10)], rotate: -0.05, ctx: ctx)
                }
            }
        }
    }

    // MARK: 动图

    struct Animated { let preview: UIImage; let gif: Data }

    /// 逐帧画好，GIF 用 320 像素（聊天里够看、文件小），键盘里预览用 160 像素
    static func animated(_ idea: StickerIdea, motion: StickerMotion, colorIndex: Int, photo: UIImage?) -> Animated? {
        let delays = motion.frames
        var gifFrames: [CGImage] = []
        var previews: [UIImage] = []
        for i in delays.indices {
            autoreleasepool {
                let t = CGFloat(i) / CGFloat(delays.count)
                guard let cg = motionFrame(idea, motion, t: t, index: i, colorIndex: colorIndex, photo: photo).cgImage,
                      let big = downscale(cg, to: 320), let small = downscale(cg, to: 160) else { return }
                gifFrames.append(big)
                previews.append(UIImage(cgImage: small))
            }
        }
        guard !gifFrames.isEmpty, let gif = StickerGIF.encode(gifFrames, delays: delays),
              let preview = UIImage.animatedImage(with: previews, duration: delays.reduce(0, +)) else { return nil }
        return Animated(preview: preview, gif: gif)
    }

    private static func downscale(_ cg: CGImage, to side: Int) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
        return ctx.makeImage()
    }

    /// 一帧。六种动图各有自己的版式，不只是同一张图换个动作
    private static func motionFrame(_ idea: StickerIdea, _ m: StickerMotion, t: CGFloat, index i: Int,
                                    colorIndex: Int, photo: UIImage?) -> UIImage {
        let p = palettes[abs(colorIndex) % palettes.count]
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: CGSize(width: pixels, height: pixels), format: format).image { r in
            let ctx = r.cgContext
            ctx.scaleBy(x: pixels / unit, y: pixels / unit)
            switch m {
            case .bounce: bounceFrame(idea, p, photo, t: t, ctx)
            case .shake: shakeFrame(idea, p, photo, t: t, i: i, ctx)
            case .heartbeat: heartbeatFrame(idea, p, photo, t: t, i: i, ctx)
            case .flash: neonFrame(idea, p, photo, i: i, ctx)
            case .pop: bubbleFrame(idea, p, photo, i: i, ctx)
            case .burst: raysFrame(idea, p, photo, i: i, ctx)
            }
        }
    }

    /// 跳跳：字在顶部彩条里，人在下面蹦，落地压扁，地上影子跟着变大变小
    private static func bounceFrame(_ idea: StickerIdea, _ p: Palette, _ photo: UIImage?, t: CGFloat, _ ctx: CGContext) {
        let h = abs(sin(t * .pi * 2))
        let sw = 150 - h * 70
        ctx.setFillColor(UIColor.black.withAlphaComponent(0.2 - h * 0.1).cgColor)
        ctx.fillEllipse(in: CGRect(x: 180 - sw / 2, y: 330, width: sw, height: 18))
        let ground = h < 0.2
        let c = CGPoint(x: 180, y: 236 - h * 52 + (ground ? 6 : 0))
        withSoftShadow(ctx) {
            ctx.saveGState()
            ctx.translateBy(x: c.x, y: c.y)
            ctx.scaleBy(x: ground ? 1.1 : 0.96, y: ground ? 0.9 : 1.04)
            figure(idea.emoji, photo, size: 130, center: .zero, outline: 8, ctx: ctx)
            ctx.restoreGState()
        }
        let pill = UIBezierPath(roundedRect: CGRect(x: 22, y: 16, width: 316, height: 78), cornerRadius: 39)
        rotated(ctx, center: CGPoint(x: 180, y: 55), angle: -0.04) {
            withSoftShadow(ctx) { stickerShape(pill, fill: p.fill, ctx: ctx) }
            caption(idea.caption, in: CGRect(x: 40, y: 22, width: 280, height: 66), maxSize: 46, fill: .white,
                    layers: [(p.dark, 14)], rotate: 0, ctx: ctx)
        }
    }

    /// 抖抖：黄黑大字占上半张，整段字乱抖；小人缩在右下角左右摇，旁边有抖动线
    private static func shakeFrame(_ idea: StickerIdea, _ p: Palette, _ photo: UIImage?, t: CGFloat, i: Int, _ ctx: CGContext) {
        let jx: [CGFloat] = [0, -7, 6, -5, 7, -6, 4, -3]
        let jy: [CGFloat] = [0, 4, -3, 5, -4, 2, -5, 3]
        let c = CGPoint(x: 258, y: 262)
        rotated(ctx, center: c, angle: sin(t * .pi * 4) * 0.2) {
            withSoftShadow(ctx) { figure(idea.emoji, photo, size: 100, center: c, outline: 7, ctx: ctx) }
        }
        ctx.saveGState()
        ctx.setStrokeColor(UIColor.black.cgColor)
        ctx.setLineWidth(6)
        ctx.setLineCap(.round)
        let d = sin(t * .pi * 8) * 4
        for (x, dir) in [(CGFloat(176), CGFloat(-1)), (340, 1)] {
            for k in 0..<3 {
                let y = 236 + CGFloat(k) * 28
                ctx.move(to: CGPoint(x: x + d, y: y))
                ctx.addLine(to: CGPoint(x: x + d + dir * 16, y: y - 8 + CGFloat(k) * 8))
            }
        }
        ctx.strokePath()
        ctx.restoreGState()
        let rect = CGRect(x: 10, y: 14, width: 316, height: 186).offsetBy(dx: jx[i % 8], dy: jy[i % 8])
        let yellow = UIColor(red: 1, green: 0.86, blue: 0.16, alpha: 1)
        caption(idea.caption, in: rect.offsetBy(dx: 7, dy: 7), maxSize: 86, fill: p.fill, layers: [(p.fill, 24)],
                rotate: -0.1, ctx: ctx)
        caption(idea.caption, in: rect, maxSize: 86, fill: yellow, layers: [(.white, 30), (.black, 20)],
                rotate: -0.1, ctx: ctx)
    }

    /// 心跳：照片装进一颗大爱心里，「扑通、扑通」跳两下再停一会儿，小爱心往上飘
    private static func heartbeatFrame(_ idea: StickerIdea, _ p: Palette, _ photo: UIImage?, t: CGFloat, i: Int, _ ctx: CGContext) {
        let beat: [CGFloat] = [1, 1.1, 1.02, 1.07, 1, 1, 1, 1, 1, 1, 1, 1]
        let c = CGPoint(x: 180, y: 148)
        ctx.saveGState()
        ctx.translateBy(x: c.x, y: c.y)
        ctx.scaleBy(x: beat[i % beat.count], y: beat[i % beat.count])
        ctx.translateBy(x: -c.x, y: -c.y)
        let outer = heartPath(center: c, size: 250)
        withSoftShadow(ctx) {
            ctx.setLineJoin(.round)
            ctx.addPath(outer.cgPath)
            ctx.setStrokeColor(UIColor.white.cgColor)
            ctx.setLineWidth(18)
            ctx.strokePath()
            ctx.addPath(outer.cgPath)
            ctx.setFillColor(p.fill.cgColor)
            ctx.fillPath()
        }
        let inner = heartPath(center: CGPoint(x: c.x, y: c.y + 2), size: 222)
        ctx.saveGState()
        ctx.addPath(inner.cgPath)
        ctx.clip()
        if let photo {
            let box = inner.bounds
            let k = max(box.width / photo.size.width, box.height / photo.size.height)
            let w = photo.size.width * k, h = photo.size.height * k
            photo.draw(in: CGRect(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h))
        } else {
            ctx.setFillColor(p.light.cgColor)
            ctx.fill(inner.bounds)
            emoji(idea.emoji, size: 120, center: CGPoint(x: c.x, y: c.y + 6), outline: 0, ctx: ctx)
        }
        ctx.restoreGState()
        ctx.addPath(outer.cgPath)
        ctx.setStrokeColor(p.dark.cgColor)
        ctx.setLineWidth(4)
        ctx.strokePath()
        ctx.restoreGState()
        for (k, x) in [CGFloat(34), 330, 300].enumerated() {
            let phase = (t + CGFloat(k) / 3).truncatingRemainder(dividingBy: 1)
            ctx.saveGState()
            ctx.setAlpha(1 - phase * 0.8)
            heart(center: CGPoint(x: x + sin(phase * .pi * 2) * 6, y: 250 - phase * 200),
                  size: 24 + CGFloat(k) * 5, fill: p.fill, ctx: ctx)
            ctx.restoreGState()
        }
        withSoftShadow(ctx) {
            caption(idea.caption, in: CGRect(x: 16, y: 262, width: 328, height: 92), maxSize: 54, fill: .white,
                    layers: [(.white, 30), (p.fill, 16)], rotate: 0, ctx: ctx)
        }
    }

    /// 闪字：深色霓虹灯牌，灯管颜色每帧换、偶尔闪暗一下；人从灯牌上面探出头
    private static func neonFrame(_ idea: StickerIdea, _ p: Palette, _ photo: UIImage?, i: Int, _ ctx: CGContext) {
        let neons = [UIColor(red: 1, green: 0.3, blue: 0.75, alpha: 1), UIColor(red: 0.3, green: 0.95, blue: 1, alpha: 1),
                     UIColor(red: 1, green: 0.9, blue: 0.25, alpha: 1), UIColor(red: 0.45, green: 1, blue: 0.45, alpha: 1)]
        let neon = neons[i % neons.count]
        let dim = i % 3 == 2
        let k = pixels / unit
        let board = CGRect(x: 16, y: 128, width: 328, height: 200)
        withSoftShadow(ctx) {
            ctx.setFillColor(UIColor.white.cgColor)
            ctx.addPath(UIBezierPath(roundedRect: board.insetBy(dx: -8, dy: -8), cornerRadius: 40).cgPath)
            ctx.fillPath()
            ctx.setFillColor(UIColor(red: 0.1, green: 0.07, blue: 0.2, alpha: 1).cgColor)
            ctx.addPath(UIBezierPath(roundedRect: board, cornerRadius: 34).cgPath)
            ctx.fillPath()
        }
        ctx.saveGState()
        if !dim { ctx.setShadow(offset: .zero, blur: 12 * k, color: neon.cgColor) }
        ctx.setStrokeColor(neon.withAlphaComponent(dim ? 0.4 : 1).cgColor)
        ctx.setLineWidth(5)
        ctx.addPath(UIBezierPath(roundedRect: board.insetBy(dx: 14, dy: 14), cornerRadius: 22).cgPath)
        ctx.strokePath()
        ctx.restoreGState()
        withSoftShadow(ctx) { figure(idea.emoji, photo, size: 116, center: CGPoint(x: 180, y: 88), outline: 8, ctx: ctx) }
        ctx.saveGState()
        if !dim { ctx.setShadow(offset: .zero, blur: 16 * k, color: neon.cgColor) }
        caption(idea.caption, in: CGRect(x: 44, y: 184, width: 272, height: 124), maxSize: 58,
                fill: dim ? neon.withAlphaComponent(0.45) : .white, layers: [(neon.withAlphaComponent(dim ? 0.45 : 1), 12)],
                rotate: 0, ctx: ctx)
        ctx.restoreGState()
        if !dim {
            for (n, c) in [CGPoint(x: 40, y: 120), CGPoint(x: 324, y: 336)].enumerated() where (n + i) % 2 == 0 {
                sparkle(center: c, size: 22, ctx: ctx)
            }
        }
    }

    /// 弹出：人在左下角，对话气泡从右上「啵」地弹出来
    private static func bubbleFrame(_ idea: StickerIdea, _ p: Palette, _ photo: UIImage?, i: Int, _ ctx: CGContext) {
        let scales: [CGFloat] = [0.2, 0.5, 0.85, 1.08, 1.1, 1.04, 0.97, 1.01, 1, 1]
        let s = scales[min(i, scales.count - 1)]
        let fc = CGPoint(x: 96, y: 262)
        rotated(ctx, center: fc, angle: -0.08) {
            withSoftShadow(ctx) { figure(idea.emoji, photo, size: 118, center: fc, outline: 8, ctx: ctx) }
        }
        let anchor = CGPoint(x: 150, y: 214)
        let box = CGRect(x: 122, y: 30, width: 212, height: 152)
        let bubble = UIBezierPath(roundedRect: box, cornerRadius: 44)
        let tail = UIBezierPath()
        tail.move(to: CGPoint(x: 166, y: 172))
        tail.addLine(to: anchor)
        tail.addLine(to: CGPoint(x: 206, y: 176))
        tail.close()
        bubble.append(tail)
        ctx.saveGState()
        ctx.translateBy(x: anchor.x, y: anchor.y)
        ctx.scaleBy(x: s, y: s)
        ctx.translateBy(x: -anchor.x, y: -anchor.y)
        withSoftShadow(ctx) {
            ctx.setLineJoin(.round)
            ctx.addPath(bubble.cgPath)
            ctx.setFillColor(UIColor.white.cgColor)
            ctx.setStrokeColor(p.fill.cgColor)
            ctx.setLineWidth(6)
            ctx.drawPath(using: .fillStroke)
        }
        caption(idea.caption, in: box.insetBy(dx: 18, dy: 16), maxSize: 54, fill: p.fill, layers: [(p.dark, 8)],
                rotate: 0, ctx: ctx)
        ctx.restoreGState()
        if s > 1.03 {
            ctx.saveGState()
            ctx.setStrokeColor(p.dark.cgColor)
            ctx.setLineWidth(5)
            ctx.setLineCap(.round)
            for (a, b) in [(CGPoint(x: 112, y: 30), CGPoint(x: 96, y: 18)), (CGPoint(x: 106, y: 70), CGPoint(x: 86, y: 68)),
                           (CGPoint(x: 330, y: 200), CGPoint(x: 342, y: 214))] {
                ctx.move(to: a)
                ctx.addLine(to: b)
            }
            ctx.strokePath()
            ctx.restoreGState()
        }
    }

    /// 转转：身后一圈光芒一直转、颜色跟着换，字在底部的绸带上
    private static func raysFrame(_ idea: StickerIdea, _ p: Palette, _ photo: UIImage?, i: Int, _ ctx: CGContext) {
        let c = CGPoint(x: 180, y: 146)
        let r: CGFloat = 140
        let base = palettes.firstIndex { $0.fill == p.fill } ?? 0
        let other = palettes[(base + 2) % palettes.count]
        let rayColor = i % 6 < 3 ? p.fill : other.fill
        withSoftShadow(ctx) {
            ctx.setFillColor(UIColor.white.cgColor)
            ctx.fillEllipse(in: CGRect(x: c.x - r - 9, y: c.y - r - 9, width: (r + 9) * 2, height: (r + 9) * 2))
        }
        ctx.saveGState()
        ctx.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
        ctx.clip()
        ctx.setFillColor(p.light.cgColor)
        ctx.fill(CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2))
        let n = 12
        let turn = CGFloat(i) * (.pi * 2 / CGFloat(n)) / 6
        ctx.setFillColor(rayColor.cgColor)
        for k in 0..<n {
            let a0 = CGFloat(k) / CGFloat(n) * .pi * 2 + turn
            let a1 = a0 + .pi / CGFloat(n)
            ctx.move(to: c)
            ctx.addLine(to: CGPoint(x: c.x + cos(a0) * r * 1.5, y: c.y + sin(a0) * r * 1.5))
            ctx.addLine(to: CGPoint(x: c.x + cos(a1) * r * 1.5, y: c.y + sin(a1) * r * 1.5))
            ctx.closePath()
        }
        ctx.fillPath()
        ctx.restoreGState()
        withSoftShadow(ctx) { figure(idea.emoji, photo, size: 122, center: CGPoint(x: c.x, y: c.y - 6), outline: 8, ctx: ctx) }
        // 绸带：两头剪成燕尾
        let band = UIBezierPath()
        band.move(to: CGPoint(x: 6, y: 262))
        band.addLine(to: CGPoint(x: 354, y: 262))
        band.addLine(to: CGPoint(x: 336, y: 300))
        band.addLine(to: CGPoint(x: 354, y: 338))
        band.addLine(to: CGPoint(x: 6, y: 338))
        band.addLine(to: CGPoint(x: 24, y: 300))
        band.close()
        rotated(ctx, center: CGPoint(x: 180, y: 300), angle: -0.05) {
            withSoftShadow(ctx) { stickerShape(band, fill: p.dark, ctx: ctx) }
            caption(idea.caption, in: CGRect(x: 36, y: 266, width: 288, height: 68), maxSize: 48, fill: .white,
                    layers: [(p.fill, 12)], rotate: 0, ctx: ctx)
        }
    }

    private static func heartPath(center c: CGPoint, size s: CGFloat) -> UIBezierPath {
        let path = UIBezierPath()
        path.move(to: CGPoint(x: c.x, y: c.y + s * 0.45))
        path.addCurve(to: CGPoint(x: c.x - s * 0.5, y: c.y - s * 0.1),
                      controlPoint1: CGPoint(x: c.x - s * 0.2, y: c.y + s * 0.25), controlPoint2: CGPoint(x: c.x - s * 0.5, y: c.y + s * 0.15))
        path.addArc(withCenter: CGPoint(x: c.x - s * 0.25, y: c.y - s * 0.15), radius: s * 0.26, startAngle: .pi, endAngle: 0, clockwise: true)
        path.addArc(withCenter: CGPoint(x: c.x + s * 0.25, y: c.y - s * 0.15), radius: s * 0.26, startAngle: .pi, endAngle: 0, clockwise: true)
        path.addCurve(to: CGPoint(x: c.x, y: c.y + s * 0.45),
                      controlPoint1: CGPoint(x: c.x + s * 0.5, y: c.y + s * 0.15), controlPoint2: CGPoint(x: c.x + s * 0.2, y: c.y + s * 0.25))
        path.close()
        return path
    }

    /// 爱心：白色粗边 + 深色细边 + 填充
    private static func heart(center c: CGPoint, size s: CGFloat, fill: UIColor, ctx: CGContext) {
        stickerShape(heartPath(center: c, size: s), fill: fill, ctx: ctx)
    }

    /// 四角星
    private static func sparkle(center c: CGPoint, size s: CGFloat, ctx: CGContext) {
        let path = UIBezierPath()
        let r = s, w = s * 0.28
        path.move(to: CGPoint(x: c.x, y: c.y - r))
        path.addQuadCurve(to: CGPoint(x: c.x + r, y: c.y), controlPoint: CGPoint(x: c.x + w, y: c.y - w))
        path.addQuadCurve(to: CGPoint(x: c.x, y: c.y + r), controlPoint: CGPoint(x: c.x + w, y: c.y + w))
        path.addQuadCurve(to: CGPoint(x: c.x - r, y: c.y), controlPoint: CGPoint(x: c.x - w, y: c.y + w))
        path.addQuadCurve(to: CGPoint(x: c.x, y: c.y - r), controlPoint: CGPoint(x: c.x - w, y: c.y - w))
        path.close()
        stickerShape(path, fill: UIColor(red: 1, green: 0.83, blue: 0.2, alpha: 1), ctx: ctx)
    }

    private static func stickerShape(_ path: UIBezierPath, fill: UIColor, ctx: CGContext) {
        ctx.saveGState()
        ctx.setLineJoin(.round)
        ctx.addPath(path.cgPath)
        ctx.setStrokeColor(UIColor.white.cgColor)
        ctx.setLineWidth(10)
        ctx.strokePath()
        ctx.addPath(path.cgPath)
        ctx.setFillColor(fill.cgColor)
        ctx.setStrokeColor(UIColor(white: 0.17, alpha: 1).cgColor)
        ctx.setLineWidth(3.5)
        ctx.drawPath(using: .fillStroke)
        ctx.restoreGState()
    }

    // MARK: 四种样式

    private static func dieCut(_ idea: StickerIdea, _ p: Palette, _ photo: UIImage?, _ ctx: CGContext) {
        withSoftShadow(ctx) {
            figure(idea.emoji, photo, size: 170, center: CGPoint(x: 180, y: 128), outline: 9, ctx: ctx)
        }
        withSoftShadow(ctx) {
            caption(idea.caption, in: CGRect(x: 16, y: 226, width: 328, height: 120), maxSize: 60,
                    fill: p.fill, layers: [(.white, 34), (p.dark, 10)], rotate: -0.06, ctx: ctx)
        }
    }

    private static func pop3D(_ idea: StickerIdea, _ p: Palette, _ photo: UIImage?, _ ctx: CGContext) {
        withSoftShadow(ctx) {
            rotated(ctx, center: CGPoint(x: 180, y: 112), angle: 0.12) {
                figure(idea.emoji, photo, size: 150, center: CGPoint(x: 180, y: 112), outline: 7, ctx: ctx)
            }
        }
        // 立体字：先一层层画深色「厚度」，再在最上面画亮色正面
        let rect = CGRect(x: 14, y: 200, width: 320, height: 140)
        for i in stride(from: 12, through: 1, by: -1) {
            let d = CGFloat(i) * 0.9
            caption(idea.caption, in: rect.offsetBy(dx: d, dy: d), maxSize: 64,
                    fill: p.dark, layers: [(p.dark, 22)], rotate: 0, ctx: ctx)
        }
        caption(idea.caption, in: rect, maxSize: 64, fill: p.fill, layers: [(.white, 9)], rotate: 0, ctx: ctx)
        // 高光
        ctx.saveGState()
        ctx.setAlpha(0.35)
        caption(idea.caption, in: rect.offsetBy(dx: -1.5, dy: -2), maxSize: 64, fill: .white, layers: [], rotate: 0,
                ctx: ctx, clipTopHalf: true)
        ctx.restoreGState()
    }

    private static func badge(_ idea: StickerIdea, _ p: Palette, _ photo: UIImage?, _ ctx: CGContext) {
        let circle = CGRect(x: 40, y: 18, width: 280, height: 280)
        withSoftShadow(ctx) {
            ctx.setFillColor(UIColor.white.cgColor)
            ctx.fillEllipse(in: circle.insetBy(dx: -10, dy: -10))
            ctx.setFillColor(p.light.cgColor)
            ctx.fillEllipse(in: circle)
            ctx.setStrokeColor(p.fill.cgColor)
            ctx.setLineWidth(6)
            ctx.strokeEllipse(in: circle.insetBy(dx: 10, dy: 10))
        }
        figure(idea.emoji, photo, size: 150, center: CGPoint(x: 180, y: 140), outline: 0, ctx: ctx)
        withSoftShadow(ctx) {
            caption(idea.caption, in: CGRect(x: 10, y: 236, width: 340, height: 110), maxSize: 54,
                    fill: .white, layers: [(p.dark, 30), (p.fill, 16)], rotate: 0, ctx: ctx)
        }
    }

    private static func comic(_ idea: StickerIdea, _ p: Palette, _ photo: UIImage?, _ ctx: CGContext) {
        // 爆炸框
        let c = CGPoint(x: 180, y: 180)
        let path = UIBezierPath()
        let spikes = 14
        for i in 0..<(spikes * 2) {
            let a = CGFloat(i) / CGFloat(spikes * 2) * .pi * 2 - .pi / 2
            let r: CGFloat = i % 2 == 0 ? 172 : 128
            let pt = CGPoint(x: c.x + cos(a) * r, y: c.y + sin(a) * r * 0.9)
            i == 0 ? path.move(to: pt) : path.addLine(to: pt)
        }
        path.close()
        withSoftShadow(ctx) {
            ctx.addPath(path.cgPath)
            ctx.setFillColor(UIColor(red: 1, green: 0.88, blue: 0.2, alpha: 1).cgColor)
            ctx.setStrokeColor(UIColor.black.cgColor)
            ctx.setLineWidth(6)
            ctx.setLineJoin(.round)
            ctx.drawPath(using: .fillStroke)
        }
        rotated(ctx, center: CGPoint(x: 270, y: 78), angle: 0.25) {
            figure(idea.emoji, photo, size: 96, center: CGPoint(x: 270, y: 78), outline: 6, ctx: ctx)
        }
        let rect = CGRect(x: 40, y: 120, width: 280, height: 150)
        caption(idea.caption, in: rect.offsetBy(dx: 6, dy: 6), maxSize: 66, fill: .black, layers: [(.black, 26)],
                rotate: -0.08, ctx: ctx)
        caption(idea.caption, in: rect, maxSize: 66, fill: p.fill, layers: [(.black, 26), (.white, 8)],
                rotate: -0.08, ctx: ctx)
    }

    // MARK: 画图工具

    private static func withSoftShadow(_ ctx: CGContext, _ draw: () -> Void) {
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 0, height: 3), blur: 6, color: UIColor.black.withAlphaComponent(0.28).cgColor)
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        draw()
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    private static func rotated(_ ctx: CGContext, center: CGPoint, angle: CGFloat, _ draw: () -> Void) {
        ctx.saveGState()
        ctx.translateBy(x: center.x, y: center.y)
        ctx.rotate(by: angle)
        ctx.translateBy(x: -center.x, y: -center.y)
        draw()
        ctx.restoreGState()
    }

    /// 有照片画照片（白边 + 稍大一点），没有就画 emoji
    private static func figure(_ e: String, _ photo: UIImage?, size: CGFloat, center: CGPoint, outline: CGFloat,
                               ctx: CGContext) {
        guard let photo else { return emoji(e, size: size, center: center, outline: outline, ctx: ctx) }
        let box = size * 1.35
        let k0 = min(box / photo.size.width, box / photo.size.height)
        let w = photo.size.width * k0, h = photo.size.height * k0
        let rect = CGRect(x: center.x - w / 2, y: center.y - h / 2, width: w, height: h)
        let line = max(outline, 5) * 1.1
        let k = pixels / unit
        for i in 0..<16 {
            let a = CGFloat(i) / 16 * .pi * 2
            ctx.saveGState()
            ctx.setShadow(offset: CGSize(width: cos(a) * line * k, height: sin(a) * line * k), blur: 0,
                          color: UIColor.white.cgColor)
            photo.draw(in: rect)
            ctx.restoreGState()
        }
        photo.draw(in: rect)
    }

    /// emoji 本身是彩色字；白边用「白色、不模糊的阴影」从一圈方向各画一次，拼成贴纸的白色描边
    private static func emoji(_ e: String, size: CGFloat, center: CGPoint, outline: CGFloat, ctx: CGContext) {
        let s = NSAttributedString(string: e, attributes: [.font: UIFont.systemFont(ofSize: size)])
        let b = s.size()
        let origin = CGPoint(x: center.x - b.width / 2, y: center.y - b.height / 2)
        if outline > 0 {
            for i in 0..<16 {
                let a = CGFloat(i) / 16 * .pi * 2
                ctx.saveGState()
                // 阴影偏移不受 CTM 缩放影响，按放大倍数换算
                let k = pixels / unit
                ctx.setShadow(offset: CGSize(width: cos(a) * outline * k, height: sin(a) * outline * k), blur: 0,
                              color: UIColor.white.cgColor)
                s.draw(at: origin)
                ctx.restoreGState()
            }
        }
        s.draw(at: origin)
    }

    private static func font(_ size: CGFloat) -> UIFont {
        let base = UIFont.systemFont(ofSize: size, weight: .black)
        // flatMap：Mac 输入法里 UIFont 是 NSFont，它的这个 init 可能返回 nil
        return base.fontDescriptor.withDesign(.rounded).flatMap { UIFont(descriptor: $0, size: size) } ?? base
    }

    /// 字号从 maxSize 往下缩，直到整段（最多换几行）放进 rect；长的英文单词不会被拆开
    private static func fittedFont(_ text: String, in rect: CGRect, maxSize: CGFloat) -> UIFont {
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        var size = maxSize
        while size > 18 {
            let f = font(size)
            let attrs: [NSAttributedString.Key: Any] = [.font: f, .paragraphStyle: para]
            let longestWord = text.split(whereSeparator: { $0 == " " || $0 == "\n" })
                .map { (String($0) as NSString).size(withAttributes: [.font: f]).width }.max() ?? 0
            let h = (text as NSString).boundingRect(with: CGSize(width: rect.width, height: .greatestFiniteMagnitude),
                                                     options: .usesLineFragmentOrigin, attributes: attrs, context: nil).height
            if h <= rect.height && longestWord <= rect.width { return f }
            size -= 2
        }
        return font(18)
    }

    /// layers：从下往上的描边（颜色、描边宽度占字号的百分比），最后画填充色
    private static func caption(_ text: String, in rect: CGRect, maxSize: CGFloat, fill: UIColor,
                                layers: [(UIColor, CGFloat)], rotate: CGFloat, ctx: CGContext, clipTopHalf: Bool = false) {
        let f = fittedFont(text, in: rect, maxSize: maxSize)
        let para = NSMutableParagraphStyle()
        para.alignment = .center
        para.lineSpacing = -f.pointSize * 0.12
        let base: [NSAttributedString.Key: Any] = [.font: f, .paragraphStyle: para]
        let h = (text as NSString).boundingRect(with: CGSize(width: rect.width, height: .greatestFiniteMagnitude),
                                                 options: .usesLineFragmentOrigin, attributes: base, context: nil).height
        let box = CGRect(x: rect.minX, y: rect.midY - h / 2, width: rect.width, height: h)
        rotated(ctx, center: CGPoint(x: box.midX, y: box.midY), angle: rotate) {
            if clipTopHalf { ctx.clip(to: CGRect(x: box.minX, y: box.minY, width: box.width, height: box.height * 0.45)) }
            for (color, width) in layers {
                var a = base
                a[.strokeColor] = color
                a[.strokeWidth] = width
                (text as NSString).draw(with: box, options: .usesLineFragmentOrigin, attributes: a, context: nil)
            }
            var a = base
            a[.foregroundColor] = fill
            (text as NSString).draw(with: box, options: .usesLineFragmentOrigin, attributes: a, context: nil)
        }
    }
}

// MARK: - AI 画图（用户自己的 OpenAI API Key）

enum StickerAI {
    static var openAIPreset: ProviderPreset? { ProviderPreset.find("openai") }
    static var openAIKey: String {
        guard let p = openAIPreset else { return "" }
        return SettingsStore.shared.key(for: p)
    }
    static var canDraw: Bool { !openAIKey.isEmpty }

    static func draw(scene: String, caption: String) async throws -> UIImage {
        guard canDraw else { throw TranslateError.notConfigured }
        guard SettingsStore.shared.aiConsent else { throw TranslateError.needsConsent }
        var req = URLRequest(url: URL(string: "https://api.openai.com/v1/images/generations")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 120
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue("Bearer \(openAIKey)", forHTTPHeaderField: "authorization")
        let prompt = """
        A single chat sticker in a cute, bold cartoon style, with a thick white die-cut outline, on a transparent background. \
        It expresses: \(scene). Include the text "\(caption)" in big, playful hand-lettering as part of the sticker. \
        No other text, no frame, no watermark.
        """
        let body: [String: Any] = [
            "model": "gpt-image-1",
            "prompt": prompt,
            "size": "1024x1024",
            "quality": "low",
            "background": "transparent",
            "n": 1,
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await URLSession.shared.data(for: req)
        let status = (resp as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard (200..<300).contains(status) else {
            let msg = ((json?["error"] as? [String: Any])?["message"] as? String) ?? "HTTP \(status)"
            throw TranslateError.http(status, msg)
        }
        guard let b64 = ((json?["data"] as? [[String: Any]])?.first?["b64_json"] as? String),
              let png = Data(base64Encoded: b64),
              // 键盘内存小：1024 的图缩到 512 再用
              let cg = TextRecognizer.downsample(png, maxPixel: 512)
        else { throw TranslateError.badResponse }
        return UIImage(cgImage: cg)
    }
}

// MARK: - 最近做过的表情包（再用不花钱）

enum StickerStore {
    static let limit = 24

    private static var folder: URL? {
        let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: AppGroup.id)
            ?? FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
        guard let dir = base?.appendingPathComponent("Stickers", isDirectory: true) else { return nil }
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    /// 同一张贴纸多点几次只留一份（挪到最前面）
    /// gif：动图表情存成 .gif（再拷贝还是动图）
    static func save(_ png: Data, gif: Bool = false) {
        guard let dir = folder else { return }
        let tag = SHA256.hash(data: png).prefix(8).map { String(format: "%02x", $0) }.joined()
        let url = dir.appendingPathComponent("\(Int(Date().timeIntervalSince1970 * 1000))-\(tag).\(gif ? "gif" : "png")")
        let same = files().filter { $0.deletingPathExtension().lastPathComponent.hasSuffix("-\(tag)") }
        // 旧版存的文件名里没有指纹：内容一样的也删掉
        for old in files() where !old.lastPathComponent.contains("-") {
            if (try? Data(contentsOf: old)) == png { try? FileManager.default.removeItem(at: old) }
        }
        if let first = same.first {
            try? FileManager.default.moveItem(at: first, to: url)
            for extra in same.dropFirst() { try? FileManager.default.removeItem(at: extra) }
        } else {
            try? png.write(to: url)
        }
        let all = files()
        for old in all.dropFirst(limit) { try? FileManager.default.removeItem(at: old) }
    }

    /// 新的在前
    static func files() -> [URL] {
        guard let dir = folder,
              let urls = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
        else { return [] }
        return urls.filter { $0.pathExtension == "png" || $0.pathExtension == "gif" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    static func remove(_ url: URL) { try? FileManager.default.removeItem(at: url) }
}

/// LINE 把粘贴的 PNG 当照片发，会垫白底；动图 GIF（2 帧以上）在 LINE 里透明显示（实测）。
/// 1 帧的 GIF 不行（白底封面加播放键）。GIF 的透明只有全透明 / 不透明两档，半透明的边按一半切开。
enum StickerGIF {
    /// 静态贴纸：两帧一样的「动图」
    static func data(fromPNG png: Data) -> Data? {
        guard let src = CGImageSourceCreateWithData(png as CFData, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        return encode([cg, cg], delays: [1, 1])
    }

    static func encode(_ frames: [CGImage], delays: [Double]) -> Data? {
        let out = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(out, UTType.gif.identifier as CFString, frames.count, nil) else { return nil }
        CGImageDestinationSetProperties(dest, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]] as CFDictionary)
        for (i, f) in frames.enumerated() {
            guard let hard = hardAlpha(f) else { return nil }
            let delay = i < delays.count ? delays[i] : 0.1
            CGImageDestinationAddImage(dest, hard, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: delay]] as CFDictionary)
        }
        guard CGImageDestinationFinalize(dest) else { return nil }
        return out as Data
    }

    /// GIF 只认全透明 / 不透明：半透明的边按一半切开，颜色先去掉预乘，免得边上发灰
    private static func hardAlpha(_ cg: CGImage) -> CGImage? {
        let w = cg.width, h = cg.height
        var px = [UInt8](repeating: 0, count: w * h * 4)
        return px.withUnsafeMutableBytes { buf in
            guard let ctx = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            let p = buf.bindMemory(to: UInt8.self)
            for i in stride(from: 0, to: p.count, by: 4) {
                let a = Int(p[i + 3])
                if a < 128 { p[i] = 0; p[i + 1] = 0; p[i + 2] = 0; p[i + 3] = 0; continue }
                if a < 255 { for k in 0..<3 { p[i + k] = UInt8(min(255, Int(p[i + k]) * 255 / a)) } }
                p[i + 3] = 255
            }
            return ctx.makeImage()
        }
    }
}
