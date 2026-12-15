import UIKit

/// 极简 SVG 渲染：只认 AI 用代码画表情包时会用到的元素。
/// 支持 svg(viewBox) / g / path / circle / ellipse / rect / polygon / polyline / line，
/// fill / stroke / stroke-width / opacity / 线帽线角 / fill-rule / transform / style 属性。
/// 渐变当成纯色（取各个 stop 的平均色）；text、image、滤镜、遮罩、裁剪一律跳过。
/// 键盘里没有 WebKit 的内存余量，所以自己用 Core Graphics 画。
final class SVGDrawing: NSObject, XMLParserDelegate {
    enum Paint { case none, color(UIColor), ref(String) }

    struct Style {
        var fill: Paint = .color(.black)
        var stroke: Paint = .none
        var strokeWidth: CGFloat = 1
        var fillOpacity: CGFloat = 1
        var strokeOpacity: CGFloat = 1
        var opacity: CGFloat = 1            // 不继承，但沿着组往下相乘
        var lineCap: CGLineCap = .butt
        var lineJoin: CGLineJoin = .miter
        var evenOdd = false
    }

    private struct Item {
        let path: CGPath
        let style: Style
        let transform: CGAffineTransform
    }

    private(set) var viewBox = CGRect(x: 0, y: 0, width: 512, height: 512)
    private var items: [Item] = []
    private var gradients: [String: UIColor] = [:]
    private var stack: [(style: Style, transform: CGAffineTransform)] = [(Style(), .identity)]
    private var skipDepth = 0
    private var defsDepth = 0          // <defs> 里的形状不直接画（只取里面的渐变）
    private var gradientID: String?
    private var gradientStops: [UIColor] = []

    static let maxItems = 600

    init?(svg: String) {
        super.init()
        guard let data = svg.data(using: .utf8) else { return nil }
        let parser = XMLParser(data: data)
        parser.delegate = self
        parser.shouldProcessNamespaces = false
        _ = parser.parse()
        guard !items.isEmpty else { return nil }
    }

    var isEmpty: Bool { items.isEmpty }

    // MARK: 画

    /// 按比例缩放到 rect 里居中
    func draw(in ctx: CGContext, rect: CGRect) {
        guard viewBox.width > 0, viewBox.height > 0 else { return }
        let s = min(rect.width / viewBox.width, rect.height / viewBox.height)
        ctx.saveGState()
        ctx.translateBy(x: rect.midX, y: rect.midY)
        ctx.scaleBy(x: s, y: s)
        ctx.translateBy(x: -viewBox.midX, y: -viewBox.midY)
        for item in items {
            ctx.saveGState()
            ctx.concatenate(item.transform)
            let st = item.style
            if let c = color(st.fill) {
                ctx.addPath(item.path)
                ctx.setFillColor(c.withAlphaComponent(c.cgColor.alpha * st.fillOpacity * st.opacity).cgColor)
                ctx.fillPath(using: st.evenOdd ? .evenOdd : .winding)
            }
            if let c = color(st.stroke), st.strokeWidth > 0 {
                ctx.addPath(item.path)
                ctx.setStrokeColor(c.withAlphaComponent(c.cgColor.alpha * st.strokeOpacity * st.opacity).cgColor)
                ctx.setLineWidth(st.strokeWidth)
                ctx.setLineCap(st.lineCap)
                ctx.setLineJoin(st.lineJoin)
                ctx.strokePath()
            }
            ctx.restoreGState()
        }
        ctx.restoreGState()
    }

    private func color(_ p: Paint) -> UIColor? {
        switch p {
        case .none: return nil
        case .color(let c): return c
        case .ref(let id): return gradients[id] ?? UIColor(white: 0.6, alpha: 1)
        }
    }

    // MARK: 解析

    private static let skipped: Set<String> = ["text", "image", "clipPath", "mask", "filter", "pattern", "symbol",
                                              "style", "script", "foreignObject", "title", "desc", "metadata", "marker"]

    func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                qualifiedName: String?, attributes a: [String: String] = [:]) {
        let el = name.components(separatedBy: ":").last ?? name
        if skipDepth > 0 || Self.skipped.contains(el) { skipDepth += 1; return }

        if el == "defs" { defsDepth += 1 }
        if el == "linearGradient" || el == "radialGradient" {
            gradientID = a["id"]
            gradientStops = []
        }
        if el == "stop" {
            var attrs = a
            Self.mergeStyleAttribute(&attrs)
            if let c = Self.parseColor(attrs["stop-color"] ?? "black") {
                let o = attrs["stop-opacity"].flatMap { Double($0) }.map { CGFloat($0) } ?? 1
                gradientStops.append(c.withAlphaComponent(c.cgColor.alpha * o))
            }
        }

        let parent = stack.last!
        var style = parent.style
        style.opacity = parent.style.opacity
        var attrs = a
        Self.mergeStyleAttribute(&attrs)
        apply(attrs, to: &style)
        let own = attrs["transform"].map(Self.parseTransform) ?? .identity
        let transform = own.concatenating(parent.transform)
        stack.append((style, transform))

        if el == "svg" {
            if let vb = attrs["viewBox"] {
                let n = Self.numbers(vb)
                if n.count == 4, n[2] > 0, n[3] > 0 { viewBox = CGRect(x: n[0], y: n[1], width: n[2], height: n[3]) }
            } else if let w = attrs["width"].flatMap(Self.length), let h = attrs["height"].flatMap(Self.length), w > 0, h > 0 {
                viewBox = CGRect(x: 0, y: 0, width: w, height: h)
            }
            return
        }
        guard defsDepth == 0, items.count < Self.maxItems, let path = shape(el, attrs) else { return }
        items.append(Item(path: path, style: style, transform: transform))
    }

    func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let el = name.components(separatedBy: ":").last ?? name
        if skipDepth > 0 { skipDepth -= 1; return }
        if el == "defs" { defsDepth = max(0, defsDepth - 1) }
        if (el == "linearGradient" || el == "radialGradient"), let id = gradientID {
            if let avg = Self.average(gradientStops) { gradients[id] = avg }
            gradientID = nil
        }
        if stack.count > 1 { stack.removeLast() }
    }

    private func apply(_ a: [String: String], to s: inout Style) {
        if let v = a["fill"] { s.fill = Self.parsePaint(v) ?? s.fill }
        if let v = a["stroke"] { s.stroke = Self.parsePaint(v) ?? s.stroke }
        if let v = a["stroke-width"].flatMap(Self.length) { s.strokeWidth = v }
        if let v = a["fill-opacity"].flatMap(Double.init) { s.fillOpacity = CGFloat(v) }
        if let v = a["stroke-opacity"].flatMap(Double.init) { s.strokeOpacity = CGFloat(v) }
        if let v = a["opacity"].flatMap(Double.init) { s.opacity *= CGFloat(v) }
        if let v = a["fill-rule"] { s.evenOdd = v == "evenodd" }
        switch a["stroke-linecap"] {
        case "round": s.lineCap = .round
        case "square": s.lineCap = .square
        case "butt": s.lineCap = .butt
        default: break
        }
        switch a["stroke-linejoin"] {
        case "round": s.lineJoin = .round
        case "bevel": s.lineJoin = .bevel
        case "miter": s.lineJoin = .miter
        default: break
        }
    }

    private func shape(_ el: String, _ a: [String: String]) -> CGPath? {
        func n(_ k: String) -> CGFloat { a[k].flatMap(Self.length) ?? 0 }
        let p = CGMutablePath()
        switch el {
        case "path":
            guard let d = a["d"] else { return nil }
            SVGPathParser.build(d, into: p)
        case "circle":
            let r = n("r"); guard r > 0 else { return nil }
            p.addEllipse(in: CGRect(x: n("cx") - r, y: n("cy") - r, width: r * 2, height: r * 2))
        case "ellipse":
            let rx = n("rx"), ry = n("ry"); guard rx > 0, ry > 0 else { return nil }
            p.addEllipse(in: CGRect(x: n("cx") - rx, y: n("cy") - ry, width: rx * 2, height: ry * 2))
        case "rect":
            let w = n("width"), h = n("height"); guard w > 0, h > 0 else { return nil }
            var rx = a["rx"] != nil ? n("rx") : n("ry")
            var ry = a["ry"] != nil ? n("ry") : rx
            rx = min(rx, w / 2); ry = min(ry, h / 2)
            let r = CGRect(x: n("x"), y: n("y"), width: w, height: h)
            if rx > 0 || ry > 0 { p.addRoundedRect(in: r, cornerWidth: rx, cornerHeight: ry) } else { p.addRect(r) }
        case "line":
            p.move(to: CGPoint(x: n("x1"), y: n("y1")))
            p.addLine(to: CGPoint(x: n("x2"), y: n("y2")))
        case "polygon", "polyline":
            let v = Self.numbers(a["points"] ?? "")
            guard v.count >= 4 else { return nil }
            p.move(to: CGPoint(x: v[0], y: v[1]))
            var i = 2
            while i + 1 < v.count { p.addLine(to: CGPoint(x: v[i], y: v[i + 1])); i += 2 }
            if el == "polygon" { p.closeSubpath() }
        default:
            return nil
        }
        return p.isEmpty ? nil : p
    }

    // MARK: 小工具

    /// style="fill:#fff;stroke:#000" 合并进属性（style 优先）
    private static func mergeStyleAttribute(_ a: inout [String: String]) {
        guard let s = a["style"] else { return }
        for decl in s.split(separator: ";") {
            let kv = decl.split(separator: ":", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
            if kv.count == 2 { a[kv[0]] = kv[1] }
        }
    }

    static func length(_ s: String) -> CGFloat? {
        let t = s.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "px", with: "")
        guard !t.hasSuffix("%") else { return nil }
        return Double(t).map { CGFloat($0) }
    }

    static func numbers(_ s: String) -> [CGFloat] {
        var out: [CGFloat] = []
        var scanner = SVGPathParser.NumberScanner(Array(s.utf8))
        while let v = scanner.next() { out.append(v) }
        return out
    }

    private static func parsePaint(_ v: String) -> Paint? {
        let t = v.trimmingCharacters(in: .whitespaces)
        if t == "none" || t == "transparent" { return Paint.none }
        if t.hasPrefix("url(") {
            let id = t.dropFirst(4).prefix { $0 != ")" }.trimmingCharacters(in: CharacterSet(charactersIn: "#'\" "))
            return .ref(id)
        }
        return parseColor(t).map { .color($0) }
    }

    private static let named: [String: UInt32] = [
        "black": 0x000000, "white": 0xFFFFFF, "red": 0xFF0000, "green": 0x008000, "blue": 0x0000FF, "yellow": 0xFFFF00,
        "orange": 0xFFA500, "pink": 0xFFC0CB, "purple": 0x800080, "brown": 0xA52A2A, "gray": 0x808080, "grey": 0x808080,
        "gold": 0xFFD700, "cyan": 0x00FFFF, "magenta": 0xFF00FF, "navy": 0x000080, "teal": 0x008080, "lime": 0x00FF00,
        "maroon": 0x800000, "olive": 0x808000, "silver": 0xC0C0C0, "skyblue": 0x87CEEB, "hotpink": 0xFF69B4,
        "salmon": 0xFA8072, "coral": 0xFF7F50, "tomato": 0xFF6347, "wheat": 0xF5DEB3, "beige": 0xF5F5DC,
        "ivory": 0xFFFFF0, "lightblue": 0xADD8E6, "lightgreen": 0x90EE90, "lightpink": 0xFFB6C1, "darkblue": 0x00008B,
        "darkgreen": 0x006400, "darkred": 0x8B0000, "crimson": 0xDC143C, "violet": 0xEE82EE, "indigo": 0x4B0082,
        "tan": 0xD2B48C, "chocolate": 0xD2691E, "peachpuff": 0xFFDAB9, "lavender": 0xE6E6FA, "khaki": 0xF0E68C,
        "lightgray": 0xD3D3D3, "lightgrey": 0xD3D3D3, "darkgray": 0xA9A9A9, "darkgrey": 0xA9A9A9, "orangered": 0xFF4500,
        "deeppink": 0xFF1493, "deepskyblue": 0x00BFFF, "dodgerblue": 0x1E90FF, "royalblue": 0x4169E1,
        "limegreen": 0x32CD32, "forestgreen": 0x228B22, "sienna": 0xA0522D, "saddlebrown": 0x8B4513,
        "lightyellow": 0xFFFFE0, "mintcream": 0xF5FFFA, "aqua": 0x00FFFF, "fuchsia": 0xFF00FF,
    ]

    static func parseColor(_ v: String) -> UIColor? {
        let t = v.trimmingCharacters(in: .whitespaces).lowercased()
        func rgb(_ x: UInt32, _ a: CGFloat = 1) -> UIColor {
            UIColor(red: CGFloat((x >> 16) & 0xFF) / 255, green: CGFloat((x >> 8) & 0xFF) / 255,
                    blue: CGFloat(x & 0xFF) / 255, alpha: a)
        }
        if t.hasPrefix("#") {
            var hex = String(t.dropFirst())
            if hex.count == 3 || hex.count == 4 { hex = hex.map { "\($0)\($0)" }.joined() }
            guard let x = UInt64(hex, radix: 16) else { return nil }
            if hex.count == 8 { return rgb(UInt32(x >> 8), CGFloat(x & 0xFF) / 255) }
            return hex.count == 6 ? rgb(UInt32(x)) : nil
        }
        if t.hasPrefix("rgb") {
            let inner = t.drop { $0 != "(" }.dropFirst().prefix { $0 != ")" }
            let parts = inner.split(whereSeparator: { $0 == "," || $0 == " " || $0 == "/" }).map(String.init)
            guard parts.count >= 3 else { return nil }
            func ch(_ s: String) -> CGFloat {
                s.hasSuffix("%") ? CGFloat(Double(s.dropLast()) ?? 0) / 100 : CGFloat(Double(s) ?? 0) / 255
            }
            let alpha = parts.count > 3 ? CGFloat(Double(parts[3].replacingOccurrences(of: "%", with: "")) ?? 1) : 1
            return UIColor(red: ch(parts[0]), green: ch(parts[1]), blue: ch(parts[2]), alpha: min(alpha, 1))
        }
        if t == "currentcolor" { return .black }
        return named[t].map { rgb($0) }
    }

    private static func average(_ cs: [UIColor]) -> UIColor? {
        guard !cs.isEmpty else { return nil }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        for c in cs {
            var cr: CGFloat = 0, cg: CGFloat = 0, cb: CGFloat = 0, ca: CGFloat = 0
            c.getRed(&cr, green: &cg, blue: &cb, alpha: &ca)
            r += cr; g += cg; b += cb; a += ca
        }
        let n = CGFloat(cs.count)
        return UIColor(red: r / n, green: g / n, blue: b / n, alpha: a / n)
    }

    /// transform="translate(10 20) rotate(15 50 50) scale(2) matrix(...) skewX(10)"
    static func parseTransform(_ s: String) -> CGAffineTransform {
        var total = CGAffineTransform.identity
        var rest = Substring(s)
        while let open = rest.firstIndex(of: "("), let close = rest[open...].firstIndex(of: ")") {
            let name = rest[..<open].trimmingCharacters(in: CharacterSet(charactersIn: " ,\n\t"))
            let v = numbers(String(rest[rest.index(after: open)..<close]))
            var t = CGAffineTransform.identity
            switch name {
            case "translate": t = CGAffineTransform(translationX: v.first ?? 0, y: v.count > 1 ? v[1] : 0)
            case "scale": t = CGAffineTransform(scaleX: v.first ?? 1, y: v.count > 1 ? v[1] : (v.first ?? 1))
            case "rotate":
                let a = (v.first ?? 0) * .pi / 180
                if v.count >= 3 {
                    t = CGAffineTransform(translationX: -v[1], y: -v[2])
                        .concatenating(CGAffineTransform(rotationAngle: a))
                        .concatenating(CGAffineTransform(translationX: v[1], y: v[2]))
                } else { t = CGAffineTransform(rotationAngle: a) }
            case "matrix" where v.count == 6: t = CGAffineTransform(a: v[0], b: v[1], c: v[2], d: v[3], tx: v[4], ty: v[5])
            case "skewX": t = CGAffineTransform(a: 1, b: 0, c: tan((v.first ?? 0) * .pi / 180), d: 1, tx: 0, ty: 0)
            case "skewY": t = CGAffineTransform(a: 1, b: tan((v.first ?? 0) * .pi / 180), c: 0, d: 1, tx: 0, ty: 0)
            default: break
            }
            // 列表从左到右是外到内：点先经过右边的变换
            total = t.concatenating(total)
            rest = rest[rest.index(after: close)...]
        }
        return total
    }
}

// MARK: - path 的 d 属性

enum SVGPathParser {
    struct NumberScanner {
        let b: [UInt8]
        var i = 0
        init(_ b: [UInt8]) { self.b = b }

        mutating func skipSeparators() {
            while i < b.count, b[i] == 32 || b[i] == 44 || b[i] == 9 || b[i] == 10 || b[i] == 13 { i += 1 }
        }

        /// 读一个数：支持 "-1.5e-3"、".5.5"（两个数）、"10-5"（两个数）
        mutating func next() -> CGFloat? {
            skipSeparators()
            guard i < b.count else { return nil }
            let start = i
            if b[i] == 43 || b[i] == 45 { i += 1 }
            var digits = false, dot = false
            while i < b.count {
                let c = b[i]
                if c >= 48 && c <= 57 { digits = true; i += 1 }
                else if c == 46 && !dot { dot = true; i += 1 }
                else { break }
            }
            if digits, i < b.count, b[i] == 101 || b[i] == 69 {
                var j = i + 1
                if j < b.count, b[j] == 43 || b[j] == 45 { j += 1 }
                if j < b.count, b[j] >= 48 && b[j] <= 57 {
                    i = j
                    while i < b.count, b[i] >= 48 && b[i] <= 57 { i += 1 }
                }
            }
            guard digits, let s = String(bytes: b[start..<i], encoding: .ascii), let v = Double(s) else {
                i = start
                return nil
            }
            return CGFloat(v)
        }

        /// 弧线的 large-arc / sweep 标志可以不带分隔符写在一起（"0 01 ..."）
        mutating func flag() -> Bool? {
            skipSeparators()
            guard i < b.count, b[i] == 48 || b[i] == 49 else { return nil }
            defer { i += 1 }
            return b[i] == 49
        }

        mutating func command() -> UInt8? {
            skipSeparators()
            guard i < b.count else { return nil }
            let c = b[i]
            if (c >= 65 && c <= 90) || (c >= 97 && c <= 122), c != 101, c != 69 { i += 1; return c }
            return nil
        }

        var atEnd: Bool { mutating get { skipSeparators(); return i >= b.count } }
    }

    static func build(_ d: String, into p: CGMutablePath) {
        var s = NumberScanner(Array(d.utf8))
        var cur = CGPoint.zero, start = CGPoint.zero
        var lastCtrl: CGPoint?        // 上一段三次曲线的第二控制点（S 用）
        var lastQuad: CGPoint?        // 上一段二次曲线的控制点（T 用）
        var cmd: UInt8 = 0
        var guardCount = 0
        while !s.atEnd, guardCount < 20000 {
            guardCount += 1
            if let c = s.command() { cmd = c }
            else if cmd == 0 { return }
            let rel = cmd >= 97
            func pt() -> CGPoint? {
                guard let x = s.next(), let y = s.next() else { return nil }
                return rel ? CGPoint(x: cur.x + x, y: cur.y + y) : CGPoint(x: x, y: y)
            }
            var ctrl: CGPoint? = nil, quad: CGPoint? = nil
            switch cmd | 0x20 {   // 转成小写判断
            case 109: // m
                guard let q = pt() else { return }
                p.move(to: q); cur = q; start = q
                cmd = rel ? 108 : 76   // 后面跟的坐标当 L
            case 108: // l
                guard let q = pt() else { return }
                if p.isEmpty { p.move(to: cur) }
                p.addLine(to: q); cur = q
            case 104: // h
                guard let x = s.next() else { return }
                cur = CGPoint(x: rel ? cur.x + x : x, y: cur.y); p.addLine(to: cur)
            case 118: // v
                guard let y = s.next() else { return }
                cur = CGPoint(x: cur.x, y: rel ? cur.y + y : y); p.addLine(to: cur)
            case 99: // c
                guard let c1 = pt(), let c2 = pt(), let q = pt() else { return }
                p.addCurve(to: q, control1: c1, control2: c2); cur = q; ctrl = c2
            case 115: // s
                guard let c2 = pt(), let q = pt() else { return }
                let c1 = lastCtrl.map { CGPoint(x: 2 * cur.x - $0.x, y: 2 * cur.y - $0.y) } ?? cur
                p.addCurve(to: q, control1: c1, control2: c2); cur = q; ctrl = c2
            case 113: // q
                guard let c1 = pt(), let q = pt() else { return }
                p.addQuadCurve(to: q, control: c1); cur = q; quad = c1
            case 116: // t
                guard let q = pt() else { return }
                let c1 = lastQuad.map { CGPoint(x: 2 * cur.x - $0.x, y: 2 * cur.y - $0.y) } ?? cur
                p.addQuadCurve(to: q, control: c1); cur = q; quad = c1
            case 97: // a
                guard let rx = s.next(), let ry = s.next(), let rot = s.next(),
                      let large = s.flag(), let sweep = s.flag(), let q = pt() else { return }
                arc(p, from: cur, to: q, rx: rx, ry: ry, rotation: rot, large: large, sweep: sweep)
                cur = q
            case 122: // z
                p.closeSubpath(); cur = start
            default:
                return
            }
            lastCtrl = ctrl
            lastQuad = quad
        }
    }

    /// SVG 弧线（端点参数）→ 几段三次贝塞尔
    static func arc(_ p: CGMutablePath, from p0: CGPoint, to p1: CGPoint, rx rx0: CGFloat, ry ry0: CGFloat,
                    rotation: CGFloat, large: Bool, sweep: Bool) {
        if p0 == p1 { return }
        var rx = abs(rx0), ry = abs(ry0)
        if rx == 0 || ry == 0 { p.addLine(to: p1); return }
        let phi = rotation * .pi / 180
        let cosP = cos(phi), sinP = sin(phi)
        let dx = (p0.x - p1.x) / 2, dy = (p0.y - p1.y) / 2
        let x1 = cosP * dx + sinP * dy
        let y1 = -sinP * dx + cosP * dy
        let lambda = (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry)
        if lambda > 1 { rx *= sqrt(lambda); ry *= sqrt(lambda) }
        let num = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1
        let den = rx * rx * y1 * y1 + ry * ry * x1 * x1
        var coef = den == 0 ? 0 : sqrt(max(0, num / den))
        if large == sweep { coef = -coef }
        let cxp = coef * rx * y1 / ry
        let cyp = -coef * ry * x1 / rx
        let cx = cosP * cxp - sinP * cyp + (p0.x + p1.x) / 2
        let cy = sinP * cxp + cosP * cyp + (p0.y + p1.y) / 2
        func angle(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat {
            let a = atan2(ux * vy - uy * vx, ux * vx + uy * vy)
            return a
        }
        let theta1 = angle(1, 0, (x1 - cxp) / rx, (y1 - cyp) / ry)
        var dTheta = angle((x1 - cxp) / rx, (y1 - cyp) / ry, (-x1 - cxp) / rx, (-y1 - cyp) / ry)
        if !sweep && dTheta > 0 { dTheta -= 2 * .pi }
        if sweep && dTheta < 0 { dTheta += 2 * .pi }
        let segments = max(1, Int(ceil(abs(dTheta) / (.pi / 2))))
        let delta = dTheta / CGFloat(segments)
        let t = 4 / 3 * tan(delta / 4)
        var th = theta1
        func point(_ a: CGFloat) -> CGPoint {
            let x = rx * cos(a), y = ry * sin(a)
            return CGPoint(x: cosP * x - sinP * y + cx, y: sinP * x + cosP * y + cy)
        }
        func deriv(_ a: CGFloat) -> CGPoint {
            let x = -rx * sin(a), y = ry * cos(a)
            return CGPoint(x: cosP * x - sinP * y, y: sinP * x + cosP * y)
        }
        for _ in 0..<segments {
            let a0 = th, a1 = th + delta
            let s0 = point(a0), e = point(a1)
            let d0 = deriv(a0), d1 = deriv(a1)
            p.addCurve(to: e,
                       control1: CGPoint(x: s0.x + t * d0.x, y: s0.y + t * d0.y),
                       control2: CGPoint(x: e.x - t * d1.x, y: e.y - t * d1.y))
            th = a1
        }
    }
}
