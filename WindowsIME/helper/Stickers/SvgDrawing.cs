using System.Drawing.Drawing2D;
using System.Globalization;
using System.Xml;

namespace Typefly;

/// 极简 SVG 渲染（和 Shared/SVGDrawing.swift 一致）：只认 AI 用代码画表情包时会用到的元素。
/// 支持 svg(viewBox) / g / path / circle / ellipse / rect / polygon / polyline / line，
/// fill / stroke / stroke-width / opacity / 线帽线角 / fill-rule / transform / style 属性。
/// 渐变当成纯色（取各个 stop 的平均色）；text、image、滤镜、遮罩、裁剪一律跳过。用 GDI+ 的 GraphicsPath 画。
internal sealed class SvgDrawing
{
    private enum PaintKind { None, Color, Ref }

    private readonly record struct Paint(PaintKind Kind, Color Color = default, string Ref = "")
    {
        public static readonly Paint NoPaint = new(PaintKind.None);
    }

    private record struct Style
    {
        public Paint Fill;
        public Paint Stroke;
        public float StrokeWidth;
        public float FillOpacity;
        public float StrokeOpacity;
        public float Opacity;          // 不继承，但沿着组往下相乘
        public LineCap LineCap;
        public LineJoin LineJoin;
        public bool EvenOdd;

        public static Style Default => new()
        {
            Fill = new Paint(PaintKind.Color, Color.Black), Stroke = Paint.NoPaint, StrokeWidth = 1,
            FillOpacity = 1, StrokeOpacity = 1, Opacity = 1, LineCap = LineCap.Flat, LineJoin = LineJoin.Miter,
        };
    }

    /// 仿射变换，和 CGAffineTransform 一样：x' = a·x + c·y + tx，y' = b·x + d·y + ty
    private readonly record struct Affine(float A, float B, float C, float D, float Tx, float Ty)
    {
        public static readonly Affine Identity = new(1, 0, 0, 1, 0, 0);
        /// 先 this 再 o（CGAffineTransform.concatenating）
        public Affine Then(Affine o) => new(
            A * o.A + B * o.C, A * o.B + B * o.D,
            C * o.A + D * o.C, C * o.B + D * o.D,
            Tx * o.A + Ty * o.C + o.Tx, Tx * o.B + Ty * o.D + o.Ty);
        public Matrix ToMatrix() => new(A, B, C, D, Tx, Ty);
    }

    private sealed record Item(GraphicsPath Path, Style Style, Affine Transform);

    public const int MaxItems = 600;

    private RectangleF viewBox = new(0, 0, 512, 512);
    private readonly List<Item> items = new();
    private readonly Dictionary<string, Color> gradients = new();
    private readonly List<(Style Style, Affine Transform)> stack = new() { (Style.Default, Affine.Identity) };
    private int skipDepth;
    private int defsDepth;
    private string? gradientID;
    private readonly List<Color> gradientStops = new();

    public bool IsEmpty => items.Count == 0;

    /// 解析失败或一个形状都没有：null
    public static SvgDrawing? Parse(string svg)
    {
        var d = new SvgDrawing();
        try
        {
            var settings = new XmlReaderSettings
            {
                DtdProcessing = DtdProcessing.Ignore, XmlResolver = null, IgnoreComments = true,
                IgnoreProcessingInstructions = true, MaxCharactersInDocument = 2_000_000,
            };
            using var reader = XmlReader.Create(new StringReader(svg), settings);
            while (reader.Read())
            {
                if (reader.NodeType == XmlNodeType.Element)
                {
                    var name = reader.LocalName;
                    var attrs = new Dictionary<string, string>();
                    if (reader.HasAttributes)
                    {
                        while (reader.MoveToNextAttribute()) attrs[reader.LocalName] = reader.Value;
                        reader.MoveToElement();
                    }
                    bool empty = reader.IsEmptyElement;
                    d.Start(name, attrs);
                    if (empty) d.End(name);
                }
                else if (reader.NodeType == XmlNodeType.EndElement) d.End(reader.LocalName);
            }
        }
        catch (XmlException) { }   // AI 写坏了的 SVG：已经读到的形状照画（和 Mac 的 XMLParser 一样）
        return d.items.Count == 0 ? null : d;
    }

    // MARK: 画

    /// 按比例缩放到 rect 里居中
    public void Draw(Graphics g, RectangleF rect)
    {
        if (viewBox.Width <= 0 || viewBox.Height <= 0) return;
        float s = Math.Min(rect.Width / viewBox.Width, rect.Height / viewBox.Height);
        var outer = g.Save();
        g.TranslateTransform(rect.X + rect.Width / 2, rect.Y + rect.Height / 2);
        g.ScaleTransform(s, s);
        g.TranslateTransform(-(viewBox.X + viewBox.Width / 2), -(viewBox.Y + viewBox.Height / 2));
        foreach (var item in items)
        {
            var state = g.Save();
            try
            {
                using (var m = item.Transform.ToMatrix()) g.MultiplyTransform(m);
                var st = item.Style;
                if (PaintColor(st.Fill) is { } fc)
                {
                    item.Path.FillMode = st.EvenOdd ? FillMode.Alternate : FillMode.Winding;
                    using var b = new SolidBrush(WithAlpha(fc, st.FillOpacity * st.Opacity));
                    g.FillPath(b, item.Path);
                }
                if (PaintColor(st.Stroke) is { } sc && st.StrokeWidth > 0)
                {
                    using var pen = new Pen(WithAlpha(sc, st.StrokeOpacity * st.Opacity), st.StrokeWidth)
                    {
                        StartCap = st.LineCap, EndCap = st.LineCap, LineJoin = st.LineJoin,
                    };
                    g.DrawPath(pen, item.Path);
                }
            }
            catch (Exception) { }   // 变换不可逆之类：跳过这一个形状
            g.Restore(state);
        }
        g.Restore(outer);
    }

    private static Color WithAlpha(Color c, float k) => Color.FromArgb((int)Math.Round(Math.Clamp(c.A * k, 0, 255)), c);

    private Color? PaintColor(Paint p) => p.Kind switch
    {
        PaintKind.None => null,
        PaintKind.Color => p.Color,
        _ => gradients.TryGetValue(p.Ref, out var c) ? c : Color.FromArgb(153, 153, 153),
    };

    // MARK: 解析

    private static readonly HashSet<string> Skipped = new()
    {
        "text", "image", "clipPath", "mask", "filter", "pattern", "symbol",
        "style", "script", "foreignObject", "title", "desc", "metadata", "marker",
    };

    private void Start(string el, Dictionary<string, string> a)
    {
        if (skipDepth > 0 || Skipped.Contains(el)) { skipDepth++; return; }

        if (el == "defs") defsDepth++;
        if (el is "linearGradient" or "radialGradient")
        {
            gradientID = a.GetValueOrDefault("id");
            gradientStops.Clear();
        }
        if (el == "stop")
        {
            var sa = new Dictionary<string, string>(a);
            MergeStyleAttribute(sa);
            if (ParseColor(sa.GetValueOrDefault("stop-color") ?? "black") is { } c)
            {
                float o = sa.TryGetValue("stop-opacity", out var so) && TryFloat(so, out var ov) ? ov : 1;
                gradientStops.Add(WithAlpha(c, o));
            }
        }

        var parent = stack[^1];
        var style = parent.Style;
        var attrs = new Dictionary<string, string>(a);
        MergeStyleAttribute(attrs);
        Apply(attrs, ref style);
        var own = attrs.TryGetValue("transform", out var tr) ? ParseTransform(tr) : Affine.Identity;
        var transform = own.Then(parent.Transform);
        stack.Add((style, transform));

        if (el == "svg")
        {
            if (attrs.TryGetValue("viewBox", out var vb))
            {
                var n = Numbers(vb);
                if (n.Count == 4 && n[2] > 0 && n[3] > 0) viewBox = new RectangleF(n[0], n[1], n[2], n[3]);
            }
            else if (attrs.TryGetValue("width", out var ws) && Length(ws) is { } w && attrs.TryGetValue("height", out var hs)
                     && Length(hs) is { } h && w > 0 && h > 0)
                viewBox = new RectangleF(0, 0, w, h);
            return;
        }
        if (defsDepth != 0 || items.Count >= MaxItems) return;
        var path = Shape(el, attrs);
        if (path != null) items.Add(new Item(path, style, transform));
    }

    private void End(string el)
    {
        if (skipDepth > 0) { skipDepth--; return; }
        if (el == "defs") defsDepth = Math.Max(0, defsDepth - 1);
        if (el is "linearGradient" or "radialGradient" && gradientID != null)
        {
            if (Average(gradientStops) is { } avg) gradients[gradientID] = avg;
            gradientID = null;
        }
        if (stack.Count > 1) stack.RemoveAt(stack.Count - 1);
    }

    private static void Apply(Dictionary<string, string> a, ref Style s)
    {
        if (a.TryGetValue("fill", out var v) && ParsePaint(v) is { } fp) s.Fill = fp;
        if (a.TryGetValue("stroke", out v) && ParsePaint(v) is { } sp) s.Stroke = sp;
        if (a.TryGetValue("stroke-width", out v) && Length(v) is { } sw) s.StrokeWidth = sw;
        if (a.TryGetValue("fill-opacity", out v) && TryFloat(v, out var fo)) s.FillOpacity = fo;
        if (a.TryGetValue("stroke-opacity", out v) && TryFloat(v, out var so)) s.StrokeOpacity = so;
        if (a.TryGetValue("opacity", out v) && TryFloat(v, out var op)) s.Opacity *= op;
        if (a.TryGetValue("fill-rule", out v)) s.EvenOdd = v.Trim() == "evenodd";
        switch (a.GetValueOrDefault("stroke-linecap")?.Trim())
        {
            case "round": s.LineCap = LineCap.Round; break;
            case "square": s.LineCap = LineCap.Square; break;
            case "butt": s.LineCap = LineCap.Flat; break;
        }
        switch (a.GetValueOrDefault("stroke-linejoin")?.Trim())
        {
            case "round": s.LineJoin = LineJoin.Round; break;
            case "bevel": s.LineJoin = LineJoin.Bevel; break;
            case "miter": s.LineJoin = LineJoin.Miter; break;
        }
    }

    private static GraphicsPath? Shape(string el, Dictionary<string, string> a)
    {
        float N(string k) => a.TryGetValue(k, out var v) && Length(v) is { } x ? x : 0;
        var p = new GraphicsPath(FillMode.Winding);
        switch (el)
        {
            case "path":
                if (!a.TryGetValue("d", out var d)) { p.Dispose(); return null; }
                PathParser.Build(d, p);
                break;
            case "circle":
            {
                float r = N("r");
                if (r <= 0) { p.Dispose(); return null; }
                p.AddEllipse(N("cx") - r, N("cy") - r, r * 2, r * 2);
                break;
            }
            case "ellipse":
            {
                float rx = N("rx"), ry = N("ry");
                if (rx <= 0 || ry <= 0) { p.Dispose(); return null; }
                p.AddEllipse(N("cx") - rx, N("cy") - ry, rx * 2, ry * 2);
                break;
            }
            case "rect":
            {
                float w = N("width"), h = N("height");
                if (w <= 0 || h <= 0) { p.Dispose(); return null; }
                float rx = a.ContainsKey("rx") ? N("rx") : N("ry");
                float ry = a.ContainsKey("ry") ? N("ry") : rx;
                rx = Math.Min(rx, w / 2); ry = Math.Min(ry, h / 2);
                var r = new RectangleF(N("x"), N("y"), w, h);
                if (rx > 0 && ry > 0)
                {
                    float dx = rx * 2, dy = ry * 2;
                    p.AddArc(r.Left, r.Top, dx, dy, 180, 90);
                    p.AddArc(r.Right - dx, r.Top, dx, dy, 270, 90);
                    p.AddArc(r.Right - dx, r.Bottom - dy, dx, dy, 0, 90);
                    p.AddArc(r.Left, r.Bottom - dy, dx, dy, 90, 90);
                    p.CloseFigure();
                }
                else p.AddRectangle(r);
                break;
            }
            case "line":
                p.AddLine(N("x1"), N("y1"), N("x2"), N("y2"));
                break;
            case "polygon":
            case "polyline":
            {
                var v = Numbers(a.GetValueOrDefault("points") ?? "");
                if (v.Count < 4) { p.Dispose(); return null; }
                var pts = new List<PointF>();
                for (int i = 0; i + 1 < v.Count; i += 2) pts.Add(new PointF(v[i], v[i + 1]));
                p.AddLines(pts.ToArray());
                if (el == "polygon") p.CloseFigure();
                break;
            }
            default:
                p.Dispose();
                return null;
        }
        if (p.PointCount == 0) { p.Dispose(); return null; }
        return p;
    }

    // MARK: 小工具

    /// style="fill:#fff;stroke:#000" 合并进属性（style 优先）
    private static void MergeStyleAttribute(Dictionary<string, string> a)
    {
        if (!a.TryGetValue("style", out var s)) return;
        foreach (var decl in s.Split(';'))
        {
            var kv = decl.Split(':', 2);
            if (kv.Length == 2) a[kv[0].Trim()] = kv[1].Trim();
        }
    }

    private static bool TryFloat(string s, out float v) =>
        float.TryParse(s.Trim(), NumberStyles.Float, CultureInfo.InvariantCulture, out v);

    public static float? Length(string s)
    {
        var t = s.Trim().Replace("px", "");
        if (t.EndsWith('%')) return null;
        return TryFloat(t, out var v) ? v : null;
    }

    public static List<float> Numbers(string s)
    {
        var outp = new List<float>();
        var sc = new NumberScanner(s);
        while (sc.Next() is { } v) outp.Add(v);
        return outp;
    }

    private static Paint? ParsePaint(string v)
    {
        var t = v.Trim();
        if (t is "none" or "transparent") return Paint.NoPaint;
        if (t.StartsWith("url(", StringComparison.Ordinal))
        {
            var inner = t[4..];
            int close = inner.IndexOf(')');
            if (close >= 0) inner = inner[..close];
            return new Paint(PaintKind.Ref, Ref: inner.Trim('#', '\'', '"', ' '));
        }
        return ParseColor(t) is { } c ? new Paint(PaintKind.Color, c) : null;
    }

    private static readonly Dictionary<string, int> Named = new()
    {
        ["black"] = 0x000000, ["white"] = 0xFFFFFF, ["red"] = 0xFF0000, ["green"] = 0x008000, ["blue"] = 0x0000FF, ["yellow"] = 0xFFFF00,
        ["orange"] = 0xFFA500, ["pink"] = 0xFFC0CB, ["purple"] = 0x800080, ["brown"] = 0xA52A2A, ["gray"] = 0x808080, ["grey"] = 0x808080,
        ["gold"] = 0xFFD700, ["cyan"] = 0x00FFFF, ["magenta"] = 0xFF00FF, ["navy"] = 0x000080, ["teal"] = 0x008080, ["lime"] = 0x00FF00,
        ["maroon"] = 0x800000, ["olive"] = 0x808000, ["silver"] = 0xC0C0C0, ["skyblue"] = 0x87CEEB, ["hotpink"] = 0xFF69B4,
        ["salmon"] = 0xFA8072, ["coral"] = 0xFF7F50, ["tomato"] = 0xFF6347, ["wheat"] = 0xF5DEB3, ["beige"] = 0xF5F5DC,
        ["ivory"] = 0xFFFFF0, ["lightblue"] = 0xADD8E6, ["lightgreen"] = 0x90EE90, ["lightpink"] = 0xFFB6C1, ["darkblue"] = 0x00008B,
        ["darkgreen"] = 0x006400, ["darkred"] = 0x8B0000, ["crimson"] = 0xDC143C, ["violet"] = 0xEE82EE, ["indigo"] = 0x4B0082,
        ["tan"] = 0xD2B48C, ["chocolate"] = 0xD2691E, ["peachpuff"] = 0xFFDAB9, ["lavender"] = 0xE6E6FA, ["khaki"] = 0xF0E68C,
        ["lightgray"] = 0xD3D3D3, ["lightgrey"] = 0xD3D3D3, ["darkgray"] = 0xA9A9A9, ["darkgrey"] = 0xA9A9A9, ["orangered"] = 0xFF4500,
        ["deeppink"] = 0xFF1493, ["deepskyblue"] = 0x00BFFF, ["dodgerblue"] = 0x1E90FF, ["royalblue"] = 0x4169E1,
        ["limegreen"] = 0x32CD32, ["forestgreen"] = 0x228B22, ["sienna"] = 0xA0522D, ["saddlebrown"] = 0x8B4513,
        ["lightyellow"] = 0xFFFFE0, ["mintcream"] = 0xF5FFFA, ["aqua"] = 0x00FFFF, ["fuchsia"] = 0xFF00FF,
    };

    public static Color? ParseColor(string v)
    {
        var t = v.Trim().ToLowerInvariant();
        static Color Rgb(long x, float a = 1) =>
            Color.FromArgb((int)Math.Round(Math.Clamp(a, 0, 1) * 255), (int)((x >> 16) & 0xFF), (int)((x >> 8) & 0xFF), (int)(x & 0xFF));
        if (t.StartsWith('#'))
        {
            var hex = t[1..];
            if (hex.Length is 3 or 4) hex = string.Concat(hex.Select(ch => $"{ch}{ch}"));
            if (!long.TryParse(hex, NumberStyles.HexNumber, CultureInfo.InvariantCulture, out var x)) return null;
            if (hex.Length == 8) return Rgb(x >> 8, (x & 0xFF) / 255f);
            return hex.Length == 6 ? Rgb(x) : null;
        }
        if (t.StartsWith("rgb", StringComparison.Ordinal))
        {
            int open = t.IndexOf('('), close = t.IndexOf(')');
            if (open < 0) return null;
            var inner = close > open ? t[(open + 1)..close] : t[(open + 1)..];
            var parts = inner.Split(new[] { ',', ' ', '/' }, StringSplitOptions.RemoveEmptyEntries);
            if (parts.Length < 3) return null;
            static float Ch(string s) => s.EndsWith('%')
                ? (TryFloat(s[..^1], out var p) ? p / 100 : 0)
                : (TryFloat(s, out var n) ? n / 255 : 0);
            float alpha = 1;
            if (parts.Length > 3)
            {
                var ap = parts[3].Replace("%", "");
                alpha = TryFloat(ap, out var av) ? av : 1;
            }
            int C(float f) => (int)Math.Round(Math.Clamp(f, 0, 1) * 255);
            return Color.FromArgb(C(Math.Min(alpha, 1)), C(Ch(parts[0])), C(Ch(parts[1])), C(Ch(parts[2])));
        }
        if (t == "currentcolor") return Color.Black;
        return Named.TryGetValue(t, out var nv) ? Rgb(nv) : null;
    }

    private static Color? Average(List<Color> cs)
    {
        if (cs.Count == 0) return null;
        return Color.FromArgb((int)cs.Average(c => c.A), (int)cs.Average(c => c.R), (int)cs.Average(c => c.G), (int)cs.Average(c => c.B));
    }

    /// transform="translate(10 20) rotate(15 50 50) scale(2) matrix(...) skewX(10)"
    private static Affine ParseTransform(string s)
    {
        var total = Affine.Identity;
        int pos = 0;
        while (true)
        {
            int open = s.IndexOf('(', pos);
            if (open < 0) break;
            int close = s.IndexOf(')', open);
            if (close < 0) break;
            var name = s[pos..open].Trim(' ', ',', '\n', '\t', '\r');
            var v = Numbers(s[(open + 1)..close]);
            float F(int i, float def) => v.Count > i ? v[i] : def;
            var t = Affine.Identity;
            switch (name)
            {
                case "translate": t = new Affine(1, 0, 0, 1, F(0, 0), F(1, 0)); break;
                case "scale": t = new Affine(F(0, 1), 0, 0, F(1, F(0, 1)), 0, 0); break;
                case "rotate":
                {
                    float a = F(0, 0) * MathF.PI / 180;
                    var rot = new Affine(MathF.Cos(a), MathF.Sin(a), -MathF.Sin(a), MathF.Cos(a), 0, 0);
                    t = v.Count >= 3
                        ? new Affine(1, 0, 0, 1, -v[1], -v[2]).Then(rot).Then(new Affine(1, 0, 0, 1, v[1], v[2]))
                        : rot;
                    break;
                }
                case "matrix" when v.Count == 6: t = new Affine(v[0], v[1], v[2], v[3], v[4], v[5]); break;
                case "skewX": t = new Affine(1, 0, MathF.Tan(F(0, 0) * MathF.PI / 180), 1, 0, 0); break;
                case "skewY": t = new Affine(1, MathF.Tan(F(0, 0) * MathF.PI / 180), 0, 1, 0, 0); break;
            }
            // 列表从左到右是外到内：点先经过右边的变换
            total = t.Then(total);
            pos = close + 1;
        }
        return total;
    }

    // MARK: 数字扫描（和 Swift 的 NumberScanner 一致）

    private sealed class NumberScanner
    {
        private readonly string b;
        public int I;
        public NumberScanner(string s) { b = s; }

        public void SkipSeparators()
        {
            while (I < b.Length && (b[I] == ' ' || b[I] == ',' || b[I] == '\t' || b[I] == '\n' || b[I] == '\r')) I++;
        }

        /// 读一个数：支持 "-1.5e-3"、".5.5"（两个数）、"10-5"（两个数）
        public float? Next()
        {
            SkipSeparators();
            if (I >= b.Length) return null;
            int start = I;
            if (b[I] == '+' || b[I] == '-') I++;
            bool digits = false, dot = false;
            while (I < b.Length)
            {
                char c = b[I];
                if (c >= '0' && c <= '9') { digits = true; I++; }
                else if (c == '.' && !dot) { dot = true; I++; }
                else break;
            }
            if (digits && I < b.Length && (b[I] == 'e' || b[I] == 'E'))
            {
                int j = I + 1;
                if (j < b.Length && (b[j] == '+' || b[j] == '-')) j++;
                if (j < b.Length && b[j] >= '0' && b[j] <= '9')
                {
                    I = j;
                    while (I < b.Length && b[I] >= '0' && b[I] <= '9') I++;
                }
            }
            if (!digits || !float.TryParse(b.AsSpan(start, I - start), NumberStyles.Float, CultureInfo.InvariantCulture, out var v))
            {
                I = start;
                return null;
            }
            return v;
        }

        /// 弧线的 large-arc / sweep 标志可以不带分隔符写在一起（"0 01 ..."）
        public bool? Flag()
        {
            SkipSeparators();
            if (I >= b.Length || (b[I] != '0' && b[I] != '1')) return null;
            return b[I++] == '1';
        }

        public char? Command()
        {
            SkipSeparators();
            if (I >= b.Length) return null;
            char c = b[I];
            if (((c >= 'A' && c <= 'Z') || (c >= 'a' && c <= 'z')) && c != 'e' && c != 'E') { I++; return c; }
            return null;
        }

        public bool AtEnd { get { SkipSeparators(); return I >= b.Length; } }
    }

    // MARK: path 的 d 属性

    private static class PathParser
    {
        public static void Build(string d, GraphicsPath p)
        {
            var s = new NumberScanner(d);
            var cur = PointF.Empty;
            var start = PointF.Empty;
            PointF? lastCtrl = null, lastQuad = null;
            char cmd = '\0';
            int guard = 0;
            bool hasPoint = false;

            void Line(PointF q)
            {
                if (!hasPoint) { p.StartFigure(); hasPoint = true; }
                p.AddLine(cur, q);
                cur = q;
            }
            void Cubic(PointF c1, PointF c2, PointF q)
            {
                if (!hasPoint) { p.StartFigure(); hasPoint = true; }
                p.AddBezier(cur, c1, c2, q);
                cur = q;
            }
            void Quad(PointF c, PointF q) =>
                Cubic(new PointF(cur.X + 2f / 3 * (c.X - cur.X), cur.Y + 2f / 3 * (c.Y - cur.Y)),
                    new PointF(q.X + 2f / 3 * (c.X - q.X), q.Y + 2f / 3 * (c.Y - q.Y)), q);

            while (!s.AtEnd && guard < 20000)
            {
                guard++;
                if (s.Command() is { } c) cmd = c;
                else if (cmd == '\0') return;
                bool rel = char.IsLower(cmd);
                PointF? Pt()
                {
                    if (s.Next() is not { } x || s.Next() is not { } y) return null;
                    return rel ? new PointF(cur.X + x, cur.Y + y) : new PointF(x, y);
                }
                PointF? ctrl = null, quad = null;
                switch (char.ToLowerInvariant(cmd))
                {
                    case 'm':
                    {
                        if (Pt() is not { } q) return;
                        p.StartFigure();
                        hasPoint = true;
                        cur = q; start = q;
                        cmd = rel ? 'l' : 'L';   // 后面跟的坐标当 L
                        break;
                    }
                    case 'l':
                    {
                        if (Pt() is not { } q) return;
                        Line(q);
                        break;
                    }
                    case 'h':
                    {
                        if (s.Next() is not { } x) return;
                        Line(new PointF(rel ? cur.X + x : x, cur.Y));
                        break;
                    }
                    case 'v':
                    {
                        if (s.Next() is not { } y) return;
                        Line(new PointF(cur.X, rel ? cur.Y + y : y));
                        break;
                    }
                    case 'c':
                    {
                        if (Pt() is not { } c1 || Pt() is not { } c2 || Pt() is not { } q) return;
                        Cubic(c1, c2, q);
                        ctrl = c2;
                        break;
                    }
                    case 's':
                    {
                        if (Pt() is not { } c2 || Pt() is not { } q) return;
                        var c1 = lastCtrl is { } lc ? new PointF(2 * cur.X - lc.X, 2 * cur.Y - lc.Y) : cur;
                        Cubic(c1, c2, q);
                        ctrl = c2;
                        break;
                    }
                    case 'q':
                    {
                        if (Pt() is not { } c1 || Pt() is not { } q) return;
                        Quad(c1, q);
                        quad = c1;
                        break;
                    }
                    case 't':
                    {
                        if (Pt() is not { } q) return;
                        var c1 = lastQuad is { } lq ? new PointF(2 * cur.X - lq.X, 2 * cur.Y - lq.Y) : cur;
                        Quad(c1, q);
                        quad = c1;
                        break;
                    }
                    case 'a':
                    {
                        if (s.Next() is not { } rx || s.Next() is not { } ry || s.Next() is not { } rot
                            || s.Flag() is not { } large || s.Flag() is not { } sweep || Pt() is not { } q) return;
                        Arc(cur, q, rx, ry, rot, large, sweep, Line, Cubic);
                        cur = q;
                        break;
                    }
                    case 'z':
                        p.CloseFigure();
                        hasPoint = false;
                        cur = start;
                        break;
                    default:
                        return;
                }
                lastCtrl = ctrl;
                lastQuad = quad;
            }
        }

        /// SVG 弧线（端点参数）→ 几段三次贝塞尔
        private static void Arc(PointF p0, PointF p1, float rx0, float ry0, float rotation, bool large, bool sweep,
            Action<PointF> line, Action<PointF, PointF, PointF> cubic)
        {
            if (p0 == p1) return;
            double rx = Math.Abs(rx0), ry = Math.Abs(ry0);
            if (rx == 0 || ry == 0) { line(p1); return; }
            double phi = rotation * Math.PI / 180;
            double cosP = Math.Cos(phi), sinP = Math.Sin(phi);
            double dx = (p0.X - p1.X) / 2.0, dy = (p0.Y - p1.Y) / 2.0;
            double x1 = cosP * dx + sinP * dy;
            double y1 = -sinP * dx + cosP * dy;
            double lambda = x1 * x1 / (rx * rx) + y1 * y1 / (ry * ry);
            if (lambda > 1) { rx *= Math.Sqrt(lambda); ry *= Math.Sqrt(lambda); }
            double num = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1;
            double den = rx * rx * y1 * y1 + ry * ry * x1 * x1;
            double coef = den == 0 ? 0 : Math.Sqrt(Math.Max(0, num / den));
            if (large == sweep) coef = -coef;
            double cxp = coef * rx * y1 / ry;
            double cyp = -coef * ry * x1 / rx;
            double cx = cosP * cxp - sinP * cyp + (p0.X + p1.X) / 2.0;
            double cy = sinP * cxp + cosP * cyp + (p0.Y + p1.Y) / 2.0;
            static double Angle(double ux, double uy, double vx, double vy) => Math.Atan2(ux * vy - uy * vx, ux * vx + uy * vy);
            double theta1 = Angle(1, 0, (x1 - cxp) / rx, (y1 - cyp) / ry);
            double dTheta = Angle((x1 - cxp) / rx, (y1 - cyp) / ry, (-x1 - cxp) / rx, (-y1 - cyp) / ry);
            if (!sweep && dTheta > 0) dTheta -= 2 * Math.PI;
            if (sweep && dTheta < 0) dTheta += 2 * Math.PI;
            int segments = Math.Max(1, (int)Math.Ceiling(Math.Abs(dTheta) / (Math.PI / 2)));
            double delta = dTheta / segments;
            double t = 4.0 / 3 * Math.Tan(delta / 4);
            PointF Point(double a)
            {
                double x = rx * Math.Cos(a), y = ry * Math.Sin(a);
                return new PointF((float)(cosP * x - sinP * y + cx), (float)(sinP * x + cosP * y + cy));
            }
            (double X, double Y) Deriv(double a)
            {
                double x = -rx * Math.Sin(a), y = ry * Math.Cos(a);
                return (cosP * x - sinP * y, sinP * x + cosP * y);
            }
            double th = theta1;
            for (int i = 0; i < segments; i++)
            {
                double a0 = th, a1 = th + delta;
                var s0 = Point(a0);
                var e = Point(a1);
                var d0 = Deriv(a0);
                var d1 = Deriv(a1);
                cubic(new PointF((float)(s0.X + t * d0.X), (float)(s0.Y + t * d0.Y)),
                    new PointF((float)(e.X - t * d1.X), (float)(e.Y - t * d1.Y)), e);
                th = a1;
            }
        }
    }
}
