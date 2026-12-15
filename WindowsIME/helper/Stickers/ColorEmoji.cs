using System.Drawing.Drawing2D;
using System.Drawing.Imaging;

namespace Typefly;

/// 彩色 emoji：GDI+ 的 DrawString / TextRenderer 画 Segoe UI Emoji 只有黑白轮廓，
/// 所以读字体里的彩色层（EmojiFont），每层是一个字形轮廓 + 调色板颜色，用 GraphicsPath 一层层填色。
/// COLR v0（纯色层）优先；只有 v1 的字形按 v1 的 paint 树画（纯色、线性 / 径向渐变、变换；扫描渐变按平均色，混合模式按普通叠加）。
/// 字体读不到时退回黑白轮廓。结果按字号缓存。
internal static class ColorEmoji
{
    private static readonly object Gate = new();
    private static EmojiFont? font;
    private static bool loaded;
    private static readonly Dictionary<int, GraphicsPath> glyphPaths = new();
    private static readonly Dictionary<(string, int), Bitmap> cache = new();

    private static EmojiFont? Font
    {
        get
        {
            if (loaded) return font;
            loaded = true;
            var dir = Environment.GetFolderPath(Environment.SpecialFolder.Fonts);
            if (string.IsNullOrEmpty(dir)) dir = Path.Combine(Environment.GetEnvironmentVariable("WINDIR") ?? @"C:\Windows", "Fonts");
            font = EmojiFont.Load(Path.Combine(dir, "seguiemj.ttf"));
            if (font is { HasColor: false }) font = null;
            if (font == null) Log.Write("读不到彩色 emoji 字体，表情包里的 emoji 用黑白");
            return font;
        }
    }

    /// emoji 画成一张裁到墨迹的小图（预乘 ARGB），1 个像素 = 1/emPx 个字号。不要释放返回的图（缓存着）
    public static Bitmap Render(string text, int emPx)
    {
        emPx = Math.Clamp(emPx, 8, 1024);
        lock (Gate)
        {
            if (cache.TryGetValue((text, emPx), out var hit)) return hit;
            if (cache.Count > 48)
            {
                foreach (var b in cache.Values) b.Dispose();
                cache.Clear();
            }
            Bitmap? made = null;
            try { made = RenderColor(text, emPx); }
            catch (Exception e) { Log.Write($"画 emoji 出错：{e.GetType().Name}"); }
            made ??= RenderMono(text, emPx);
            cache[(text, emPx)] = made;
            return made;
        }
    }

    // MARK: 彩色

    private sealed class PathSink : EmojiFont.IOutlineSink
    {
        public readonly GraphicsPath Path = new(FillMode.Winding);
        private PointF cur;
        public void MoveTo(float x, float y) { Path.StartFigure(); cur = new PointF(x, y); }
        public void LineTo(float x, float y) { var p = new PointF(x, y); Path.AddLine(cur, p); cur = p; }
        public void QuadTo(float cx, float cy, float x, float y)
        {
            var p = new PointF(x, y);
            var c1 = new PointF(cur.X + 2f / 3 * (cx - cur.X), cur.Y + 2f / 3 * (cy - cur.Y));
            var c2 = new PointF(x + 2f / 3 * (cx - x), y + 2f / 3 * (cy - y));
            Path.AddBezier(cur, c1, c2, p);
            cur = p;
        }
        public void Close() => Path.CloseFigure();
    }

    private static GraphicsPath GlyphPath(EmojiFont f, int gid)
    {
        if (glyphPaths.TryGetValue(gid, out var p)) return p;
        if (glyphPaths.Count > 6000)
        {
            foreach (var old in glyphPaths.Values) old.Dispose();
            glyphPaths.Clear();
        }
        var sink = new PathSink();
        f.Outline(gid, sink);
        glyphPaths[gid] = sink.Path;
        return sink.Path;
    }

    private sealed class Ctx
    {
        public required Graphics G;
        public required EmojiFont F;
        public required RectangleF Canvas;
    }

    private static Bitmap? RenderColor(string text, int emPx)
    {
        var f = Font;
        if (f == null) return null;
        var glyphs = f.Shape(text);
        if (glyphs.Count == 0) return null;
        float scale = (float)emPx / f.UnitsPerEm;
        float width = glyphs.Sum(gl => f.Advance(gl)) * scale + emPx;
        int w = (int)Math.Ceiling(width), h = emPx * 2;
        float baseline = emPx * 1.35f;
        using var canvas = new Bitmap(w, h, PixelFormat.Format32bppPArgb);
        using (var g = Graphics.FromImage(canvas))
        {
            g.SmoothingMode = SmoothingMode.AntiAlias;
            g.PixelOffsetMode = PixelOffsetMode.HighQuality;
            g.CompositingQuality = CompositingQuality.HighQuality;
            var ctx = new Ctx { G = g, F = f, Canvas = new RectangleF(0, 0, w, h) };
            float pen = emPx / 2f;
            foreach (var gid in glyphs)
            {
                using var m = new Matrix(scale, 0, 0, -scale, pen, baseline);
                if (f.TryLayersV0(gid, out var layers))
                {
                    g.Transform = m;
                    foreach (var (lg, pal) in layers)
                    {
                        using var brush = new SolidBrush(Argb(f.Color(pal), 1));
                        g.FillPath(brush, GlyphPath(f, lg));
                    }
                }
                else if (f.TryPaintV1(gid, out var paint))
                {
                    var state = g.Save();
                    g.ResetTransform();
                    Paint(ctx, paint, m, 0);
                    g.Restore(state);
                }
                else
                {
                    g.Transform = m;
                    using var brush = new SolidBrush(Color.FromArgb(60, 60, 60));
                    g.FillPath(brush, GlyphPath(f, gid));
                }
                pen += f.Advance(gid) * scale;
            }
        }
        return Crop(canvas);
    }

    private static Color Argb(uint c, float alpha)
    {
        int a = (int)Math.Round(((c >> 24) & 0xFF) * Math.Clamp(alpha, 0, 1));
        return Color.FromArgb(a, (int)((c >> 16) & 0xFF), (int)((c >> 8) & 0xFF), (int)(c & 0xFF));
    }

    // MARK: COLR v1

    private static void Paint(Ctx c, int o, Matrix m, int depth)
    {
        var f = c.F;
        if (depth > 48 || o <= 0 || o >= f.DataLength) return;
        int fmt = f.U8(o);
        switch (fmt)
        {
            case 1:   // PaintColrLayers
            {
                int n = f.U8(o + 1), first = (int)f.U32(o + 2);
                for (int i = 0; i < n && first + i < f.LayerCount; i++) Paint(c, f.LayerPaint(first + i), m, depth + 1);
                break;
            }
            case 2: case 3:   // PaintSolid
                FillClip(c, Argb(f.Color(f.U16(o + 1)), f.F2Dot14(o + 3)));
                break;
            case 4: case 5:
                Linear(c, o, fmt == 5, m);
                break;
            case 6: case 7:
                Radial(c, o, fmt == 7, m);
                break;
            case 8: case 9:   // 扫描渐变：用平均色
            {
                var stops = ColorLine(f, o + f.U24(o + 1), fmt == 9);
                if (stops.Count > 0) FillClip(c, Average(stops));
                break;
            }
            case 10:   // PaintGlyph：字形轮廓当裁剪区
            {
                int child = o + f.U24(o + 1), gid = f.U16(o + 4);
                var state = c.G.Save();
                c.G.Transform = m;
                c.G.SetClip(GlyphPath(f, gid), CombineMode.Intersect);
                c.G.ResetTransform();
                Paint(c, child, m, depth + 1);
                c.G.Restore(state);
                break;
            }
            case 11:   // PaintColrGlyph
                if (f.TryPaintV1(f.U16(o + 1), out var p)) Paint(c, p, m, depth + 1);
                break;
            case 12: case 13:   // PaintTransform
            {
                int t = o + f.U24(o + 4);
                using var op = new Matrix(f.Fixed(t), f.Fixed(t + 4), f.Fixed(t + 8), f.Fixed(t + 12), f.Fixed(t + 16), f.Fixed(t + 20));
                Child(c, o, m, op, null, depth);
                break;
            }
            case 14: case 15:
            {
                using var op = new Matrix(1, 0, 0, 1, f.I16(o + 4), f.I16(o + 6));
                Child(c, o, m, op, null, depth);
                break;
            }
            case 16: case 17:
            {
                using var op = new Matrix(f.F2Dot14(o + 4), 0, 0, f.F2Dot14(o + 6), 0, 0);
                Child(c, o, m, op, null, depth);
                break;
            }
            case 18: case 19:
            {
                using var op = new Matrix(f.F2Dot14(o + 4), 0, 0, f.F2Dot14(o + 6), 0, 0);
                Child(c, o, m, op, new PointF(f.I16(o + 8), f.I16(o + 10)), depth);
                break;
            }
            case 20: case 21:
            {
                float s = f.F2Dot14(o + 4);
                using var op = new Matrix(s, 0, 0, s, 0, 0);
                Child(c, o, m, op, null, depth);
                break;
            }
            case 22: case 23:
            {
                float s = f.F2Dot14(o + 4);
                using var op = new Matrix(s, 0, 0, s, 0, 0);
                Child(c, o, m, op, new PointF(f.I16(o + 6), f.I16(o + 8)), depth);
                break;
            }
            case 24: case 25:
            {
                using var op = Rotation(f.F2Dot14(o + 4));
                Child(c, o, m, op, null, depth);
                break;
            }
            case 26: case 27:
            {
                using var op = Rotation(f.F2Dot14(o + 4));
                Child(c, o, m, op, new PointF(f.I16(o + 6), f.I16(o + 8)), depth);
                break;
            }
            case 28: case 29:
            {
                using var op = Skew(f.F2Dot14(o + 4), f.F2Dot14(o + 6));
                Child(c, o, m, op, null, depth);
                break;
            }
            case 30: case 31:
            {
                using var op = Skew(f.F2Dot14(o + 4), f.F2Dot14(o + 6));
                Child(c, o, m, op, new PointF(f.I16(o + 8), f.I16(o + 10)), depth);
                break;
            }
            case 32:   // PaintComposite：先画底，再画上面（混合模式按普通叠加）
                Paint(c, o + f.U24(o + 5), m, depth + 1);
                Paint(c, o + f.U24(o + 1), m, depth + 1);
                break;
        }
    }

    /// 子 paint 在 op 变换下画；center 不为空时绕这个点变换
    private static void Child(Ctx c, int o, Matrix m, Matrix op, PointF? center, int depth)
    {
        using var mm = m.Clone();
        if (center is { } ce) mm.Translate(ce.X, ce.Y);
        mm.Multiply(op);
        if (center is { } ce2) mm.Translate(-ce2.X, -ce2.Y);
        Paint(c, o + c.F.U24(o + 1), mm, depth + 1);
    }

    private static Matrix Rotation(float halfTurns)
    {
        double a = halfTurns * Math.PI;
        float cos = (float)Math.Cos(a), sin = (float)Math.Sin(a);
        return new Matrix(cos, sin, -sin, cos, 0, 0);
    }

    private static Matrix Skew(float xHalfTurns, float yHalfTurns) =>
        new(1, (float)Math.Tan(yHalfTurns * Math.PI), (float)-Math.Tan(xHalfTurns * Math.PI), 1, 0, 0);

    private static List<(float Offset, Color Color)> ColorLine(EmojiFont f, int cl, bool isVar)
    {
        int n = f.U16(cl + 1), stride = isVar ? 10 : 6;
        var stops = new List<(float, Color)>();
        for (int i = 0; i < n; i++)
        {
            int s = cl + 3 + i * stride;
            stops.Add((f.F2Dot14(s), Argb(f.Color(f.U16(s + 2)), f.F2Dot14(s + 4))));
        }
        stops.Sort((a, b) => a.Item1.CompareTo(b.Item1));
        return stops;
    }

    private static Color ColorAt(List<(float Offset, Color Color)> stops, float t)
    {
        if (t <= stops[0].Offset) return stops[0].Color;
        if (t >= stops[^1].Offset) return stops[^1].Color;
        for (int i = 1; i < stops.Count; i++)
        {
            if (t > stops[i].Offset) continue;
            var (o0, c0) = stops[i - 1];
            var (o1, c1) = stops[i];
            float k = o1 - o0 <= 1e-6f ? 1 : (t - o0) / (o1 - o0);
            int L(int a, int b) => (int)Math.Round(a + (b - a) * k);
            return Color.FromArgb(L(c0.A, c1.A), L(c0.R, c1.R), L(c0.G, c1.G), L(c0.B, c1.B));
        }
        return stops[^1].Color;
    }

    private static Color Average(List<(float Offset, Color Color)> stops) => Color.FromArgb(
        (int)stops.Average(s => s.Color.A), (int)stops.Average(s => s.Color.R),
        (int)stops.Average(s => s.Color.G), (int)stops.Average(s => s.Color.B));

    /// 裁剪区在画布上的范围（设备坐标）
    private static RectangleF ClipRect(Ctx c)
    {
        var state = c.G.Save();
        c.G.ResetTransform();
        var r = c.G.ClipBounds;
        c.G.Restore(state);
        r.Intersect(c.Canvas);
        return r;
    }

    private static void FillClip(Ctx c, Color color)
    {
        var r = ClipRect(c);
        if (r.Width <= 0 || r.Height <= 0 || color.A == 0) return;
        using var b = new SolidBrush(color);
        c.G.FillRectangle(b, r);
    }

    private static void Linear(Ctx c, int o, bool isVar, Matrix m)
    {
        var f = c.F;
        var stops = ColorLine(f, o + f.U24(o + 1), isVar);
        if (stops.Count == 0) return;
        var p0 = new PointF(f.I16(o + 4), f.I16(o + 6));
        var p1 = new PointF(f.I16(o + 8), f.I16(o + 10));
        var p2 = new PointF(f.I16(o + 12), f.I16(o + 14));
        // 渐变方向：p0→p1 投影到和 p0→p2 垂直的方向上
        float nx = -(p2.Y - p0.Y), ny = p2.X - p0.X;
        float nn = nx * nx + ny * ny;
        PointF p3 = p1;
        if (nn > 1e-6f)
        {
            float k = ((p1.X - p0.X) * nx + (p1.Y - p0.Y) * ny) / nn;
            p3 = new PointF(p0.X + nx * k, p0.Y + ny * k);
        }
        float vx = p3.X - p0.X, vy = p3.Y - p0.Y, vv = vx * vx + vy * vy;
        var area = ClipRect(c);
        if (area.Width <= 0 || area.Height <= 0) return;
        if (vv < 1e-6f) { FillClip(c, stops[0].Color); return; }
        // 裁剪区四个角换回渐变坐标，求出要覆盖的 t 范围，两头按「延伸」补色
        float tlo = stops[0].Offset, thi = stops[^1].Offset;
        using (var inv = m.Clone())
        {
            if (!inv.IsInvertible) return;
            inv.Invert();
            var corners = new[] { new PointF(area.Left, area.Top), new PointF(area.Right, area.Top),
                                  new PointF(area.Left, area.Bottom), new PointF(area.Right, area.Bottom) };
            inv.TransformPoints(corners);
            foreach (var pt in corners)
            {
                float t = ((pt.X - p0.X) * vx + (pt.Y - p0.Y) * vy) / vv;
                tlo = Math.Min(tlo, t);
                thi = Math.Max(thi, t);
            }
        }
        if (thi - tlo < 1e-4f) { FillClip(c, stops[0].Color); return; }
        var a = new PointF(p0.X + vx * tlo, p0.Y + vy * tlo);
        var b = new PointF(p0.X + vx * thi, p0.Y + vy * thi);
        var blend = Blend(stops, tlo, thi);
        using var brush = new LinearGradientBrush(a, b, blend.Colors[0], blend.Colors[^1]) { InterpolationColors = blend, WrapMode = WrapMode.TileFlipX };
        brush.MultiplyTransform(m, MatrixOrder.Append);
        c.G.FillRectangle(brush, area);
    }

    /// 颜色线在 [tlo, thi] 上的取样，给 GDI+ 的 ColorBlend（位置 0–1）
    private static ColorBlend Blend(List<(float Offset, Color Color)> stops, float tlo, float thi)
    {
        var pos = new List<float> { 0 };
        var cols = new List<Color> { ColorAt(stops, tlo) };
        foreach (var (off, col) in stops)
        {
            float p = (off - tlo) / (thi - tlo);
            if (p <= pos[^1] || p >= 1) continue;
            pos.Add(p);
            cols.Add(col);
        }
        pos.Add(1);
        cols.Add(ColorAt(stops, thi));
        return new ColorBlend(pos.Count) { Positions = pos.ToArray(), Colors = cols.ToArray() };
    }

    private static void Radial(Ctx c, int o, bool isVar, Matrix m)
    {
        var f = c.F;
        var stops = ColorLine(f, o + f.U24(o + 1), isVar);
        if (stops.Count == 0) return;
        var c0 = new PointF(f.I16(o + 4), f.I16(o + 6));
        float r0 = f.U16(o + 8);
        var c1 = new PointF(f.I16(o + 10), f.I16(o + 12));
        float r1 = f.U16(o + 14);
        // 近似：外圈是大圆，焦点在小圆圆心；圆外按外圈颜色铺满
        bool flip = r0 > r1;
        var (cIn, rIn, tIn, cOut, rOut, tOut) = flip ? (c1, r1, 1f, c0, r0, 0f) : (c0, r0, 0f, c1, r1, 1f);
        FillClip(c, ColorAt(stops, tOut));
        if (rOut < 1 || Math.Abs(rOut - rIn) < 1e-3f) return;
        const int samples = 24;
        var pos = new float[samples + 1];
        var cols = new Color[samples + 1];
        for (int i = 0; i <= samples; i++)
        {
            float pp = (float)i / samples;      // 0 = 外圈，1 = 中心
            float radius = (1 - pp) * rOut;
            float t = radius <= rIn ? tIn : tIn + (radius - rIn) / (rOut - rIn) * (tOut - tIn);
            pos[i] = pp;
            cols[i] = ColorAt(stops, t);
        }
        using var path = new GraphicsPath();
        path.AddEllipse(cOut.X - rOut, cOut.Y - rOut, rOut * 2, rOut * 2);
        path.Transform(m);
        var center = new[] { cIn };
        m.TransformPoints(center);
        try
        {
            using var brush = new PathGradientBrush(path)
            {
                CenterPoint = center[0],
                InterpolationColors = new ColorBlend(samples + 1) { Positions = pos, Colors = cols },
            };
            c.G.FillPath(brush, path);
        }
        catch (Exception) { }   // 太小的圆 GDI+ 会报错：保留底色
    }

    // MARK: 黑白（读不到彩色字体）

    private static Bitmap RenderMono(string text, int emPx)
    {
        using var canvas = new Bitmap(emPx * Math.Max(1, text.Length) + emPx, emPx * 2, PixelFormat.Format32bppPArgb);
        using (var g = Graphics.FromImage(canvas))
        using (var path = new GraphicsPath(FillMode.Winding))
        {
            g.SmoothingMode = SmoothingMode.AntiAlias;
            FontFamily family;
            try { family = new FontFamily("Segoe UI Emoji"); }
            catch (ArgumentException) { family = new FontFamily(System.Drawing.Text.GenericFontFamilies.SansSerif); }
            using (family)
                path.AddString(text, family, (int)FontStyle.Regular, emPx, new PointF(emPx / 2f, emPx / 2f), StringFormat.GenericTypographic);
            using var brush = new SolidBrush(Color.FromArgb(60, 60, 60));
            g.FillPath(brush, path);
        }
        return Crop(canvas) ?? new Bitmap(1, 1, PixelFormat.Format32bppPArgb);
    }

    /// 裁到有颜色的范围（留 1 像素边）；全透明返回 null
    private static Bitmap? Crop(Bitmap src)
    {
        int w = src.Width, h = src.Height;
        var data = src.LockBits(new Rectangle(0, 0, w, h), ImageLockMode.ReadOnly, PixelFormat.Format32bppPArgb);
        var px = new byte[data.Stride * h];
        System.Runtime.InteropServices.Marshal.Copy(data.Scan0, px, 0, px.Length);
        int stride = data.Stride;
        src.UnlockBits(data);
        int x0 = w, y0 = h, x1 = -1, y1 = -1;
        for (int y = 0; y < h; y++)
        {
            int row = y * stride;
            for (int x = 0; x < w; x++)
            {
                if (px[row + x * 4 + 3] == 0) continue;
                if (x < x0) x0 = x;
                if (x > x1) x1 = x;
                if (y < y0) y0 = y;
                if (y > y1) y1 = y;
            }
        }
        if (x1 < 0) return null;
        x0 = Math.Max(0, x0 - 1); y0 = Math.Max(0, y0 - 1);
        x1 = Math.Min(w - 1, x1 + 1); y1 = Math.Min(h - 1, y1 + 1);
        return src.Clone(new Rectangle(x0, y0, x1 - x0 + 1, y1 - y0 + 1), PixelFormat.Format32bppPArgb);
    }
}
