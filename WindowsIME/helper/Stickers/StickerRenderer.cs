using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Runtime.InteropServices;

namespace Typefly;

/// 在电脑上画表情包（和 Shared/Stickers.swift 的 StickerRenderer 一样的版式）：
/// 4 种静态样式（贴纸白边、3D 立体字、圆形徽章、漫画爆炸框）、6 种动图、AI 用 SVG 画的图。
/// 输出 480×480 透明底；坐标都按 360 画再整体放大。
/// Core Graphics 的「阴影 + 透明层」在 GDI+ 里没有：用同样大小的透明图层自己做（图层 → 模糊的 alpha → 阴影 → 再叠上图层）。
internal static class StickerRenderer
{
    public const int Pixels = 480;
    private const float Unit = 360f;
    private const float K = Pixels / Unit;

    /// GDI+ 对象不能多线程同时用：所有画图都排队
    private static readonly object Gate = new();

    private sealed record Palette(Color Fill, Color Dark, Color Light);

    private static Color Rgb(double r, double g, double b, double a = 1) =>
        Color.FromArgb((int)Math.Round(a * 255), (int)Math.Round(r * 255), (int)Math.Round(g * 255), (int)Math.Round(b * 255));

    /// 和 Translator.StickerColors 顺序一致：pink, violet, teal, orange, blue
    private static readonly Palette[] Palettes =
    {
        new(Rgb(1.00, 0.36, 0.54), Rgb(0.54, 0.11, 0.26), Rgb(1.00, 0.88, 0.92)),
        new(Rgb(0.48, 0.36, 1.00), Rgb(0.18, 0.11, 0.50), Rgb(0.91, 0.89, 1.00)),
        new(Rgb(0.09, 0.72, 0.65), Rgb(0.02, 0.32, 0.29), Rgb(0.85, 0.97, 0.94)),
        new(Rgb(1.00, 0.55, 0.12), Rgb(0.48, 0.23, 0.00), Rgb(1.00, 0.93, 0.82)),
        new(Rgb(0.24, 0.55, 1.00), Rgb(0.06, 0.24, 0.52), Rgb(0.88, 0.93, 1.00)),
    };

    private static Palette Pal(int colorIndex) => Palettes[Math.Abs(colorIndex) % Palettes.Length];

    /// 动图：六种，各自的帧时长（秒）
    public static readonly double[][] Motions =
    {
        Enumerable.Repeat(0.06, 10).ToArray(),                      // bounce 跳跳
        Enumerable.Repeat(0.05, 8).ToArray(),                       // shake 抖抖
        Enumerable.Repeat(0.08, 12).ToArray(),                      // heartbeat 心跳
        Enumerable.Repeat(0.12, 6).ToArray(),                       // flash 霓虹闪字
        Enumerable.Repeat(0.05, 9).Append(0.9).ToArray(),           // pop 气泡弹出
        Enumerable.Repeat(0.1, 6).ToArray(),                        // burst 光芒转转
    };

    /// 字的语言（选字体用）
    private static string lang = "en";

    public sealed record Static(Bitmap Preview, byte[] Png);

    public sealed class Animated : IDisposable
    {
        public required Bitmap[] Frames { get; init; }
        public required int[] DelaysMs { get; init; }
        public required byte[] Gif { get; init; }
        public required byte[] FirstPng { get; init; }
        public void Dispose() { foreach (var f in Frames) f.Dispose(); }
    }

    public const int PreviewSide = 192;

    // MARK: 对外

    /// 静态样式：style 是 dieCut / pop3D / badge / comic
    public static Static Render(StickerIdea idea, string style, int colorIndex, string language)
    {
        lock (Gate)
        {
            lang = language;
            var p = Pal(colorIndex);
            using var bmp = Canvas(g =>
            {
                switch (style)
                {
                    case "pop3D": Pop3D(g, idea, p); break;
                    case "badge": Badge(g, idea, p); break;
                    case "comic": Comic(g, idea, p); break;
                    default: DieCut(g, idea, p); break;
                }
            });
            return new Static(Downscale(bmp, PreviewSide, PixelFormat.Format32bppPArgb), Png(bmp));
        }
    }

    /// AI 用代码画的图（SVG）+ 白色贴纸描边 + 对方语言的字
    public static Static RenderSketch(SvgDrawing sketch, string caption, int colorIndex, string language)
    {
        lock (Gate)
        {
            lang = language;
            var p = Pal(colorIndex);
            const int artSide = 400;
            using var art = new Bitmap(artSide, artSide, PixelFormat.Format32bppPArgb);
            using (var ga = Graphics.FromImage(art))
            {
                Setup(ga);
                sketch.Draw(ga, new RectangleF(0, 0, artSide, artSide));
            }
            using var bmp = Canvas(g =>
            {
                var artRect = new RectangleF(60, 4, 240, 240);
                SoftShadow(g, gg => DrawWithOutline(gg, art, artRect, 7));
                if (caption.Length > 0)
                    SoftShadow(g, gg => Caption(gg, caption, new RectangleF(14, 240, 332, 112), 58, p.Fill,
                        new[] { (Color.White, 34f), (p.Dark, 10f) }, -0.05f));
            });
            return new Static(Downscale(bmp, PreviewSide, PixelFormat.Format32bppPArgb), Png(bmp));
        }
    }

    /// AI 画图接口返回的 PNG：缩到 512 再用（和 Mac 一样）
    public static Static FromImage(byte[] png)
    {
        lock (Gate)
        {
            using var ms = new MemoryStream(png);
            using var src = new Bitmap(ms);
            float k = Math.Min(1f, 512f / Math.Max(src.Width, src.Height));
            int w = Math.Max(1, (int)Math.Round(src.Width * k)), h = Math.Max(1, (int)Math.Round(src.Height * k));
            using var small = Resize(src, w, h, PixelFormat.Format32bppArgb);
            float pk = (float)PreviewSide / Math.Max(w, h);
            var preview = Resize(small, Math.Max(1, (int)(w * pk)), Math.Max(1, (int)(h * pk)), PixelFormat.Format32bppPArgb);
            return new Static(preview, Png(small));
        }
    }

    /// 逐帧画好：GIF 用 320 像素（聊天里够看、文件小），面板里预览用 160 像素
    public static Animated? RenderAnimated(StickerIdea idea, int motion, int colorIndex, string language)
    {
        lock (Gate)
        {
            lang = language;
            var delays = Motions[motion];
            var p = Pal(colorIndex);
            var gifFrames = new List<byte[]>();
            var previews = new List<Bitmap>();
            byte[]? firstPng = null;
            try
            {
                for (int i = 0; i < delays.Length; i++)
                {
                    float t = (float)i / delays.Length;
                    int index = i;
                    using var frame = Canvas(g =>
                    {
                        switch (motion)
                        {
                            case 0: BounceFrame(g, idea, p, t); break;
                            case 1: ShakeFrame(g, idea, p, t, index); break;
                            case 2: HeartbeatFrame(g, idea, p, t, index); break;
                            case 3: NeonFrame(g, idea, index); break;
                            case 4: BubbleFrame(g, idea, p, index); break;
                            default: RaysFrame(g, idea, p, index); break;
                        }
                    });
                    using var big = Downscale(frame, 320, PixelFormat.Format32bppArgb);
                    gifFrames.Add(Bytes(big));
                    if (i == 0) firstPng = Png(big);
                    previews.Add(Downscale(frame, 160, PixelFormat.Format32bppPArgb));
                }
                var gif = GifEncoder.Encode(320, 320, gifFrames, delays.Select(d => (int)Math.Round(d * 100)).ToArray());
                return new Animated
                {
                    Frames = previews.ToArray(),
                    DelaysMs = delays.Select(d => (int)Math.Round(d * 1000)).ToArray(),
                    Gif = gif,
                    FirstPng = firstPng!,
                };
            }
            catch (Exception e)
            {
                Log.Write($"画动图出错：{e.GetType().Name}");
                foreach (var b in previews) b.Dispose();
                return null;
            }
        }
    }

    // MARK: 画布、图层

    private static void Setup(Graphics g)
    {
        g.SmoothingMode = SmoothingMode.AntiAlias;
        g.InterpolationMode = InterpolationMode.HighQualityBicubic;
        g.PixelOffsetMode = PixelOffsetMode.HighQuality;
        g.CompositingQuality = CompositingQuality.HighQuality;
        g.TextRenderingHint = System.Drawing.Text.TextRenderingHint.AntiAlias;
    }

    private static Bitmap Canvas(Action<Graphics> draw)
    {
        var bmp = new Bitmap(Pixels, Pixels, PixelFormat.Format32bppPArgb);
        using var g = Graphics.FromImage(bmp);
        Setup(g);
        g.ScaleTransform(K, K);
        draw(g);
        return bmp;
    }

    /// 和 g 同样坐标的透明图层（Core Graphics 的 transparency layer）
    private static Bitmap Layer(Graphics g, Action<Graphics> draw)
    {
        var layer = new Bitmap(Pixels, Pixels, PixelFormat.Format32bppPArgb);
        using var lg = Graphics.FromImage(layer);
        Setup(lg);
        using (var m = g.Transform) lg.Transform = m;
        draw(lg);
        return layer;
    }

    /// 把整张图层按 1:1 贴回去（设备坐标，可带偏移和整体透明度）
    private static void Composite(Graphics g, Bitmap layer, float dx = 0, float dy = 0, float alpha = 1)
    {
        var state = g.Save();
        g.ResetTransform();
        g.InterpolationMode = InterpolationMode.NearestNeighbor;
        g.PixelOffsetMode = PixelOffsetMode.Half;
        if (alpha >= 0.999f) g.DrawImage(layer, dx, dy, layer.Width, layer.Height);
        else
        {
            using var attrs = new ImageAttributes();
            attrs.SetColorMatrix(new ColorMatrix { Matrix33 = alpha });
            g.DrawImage(layer, new Rectangle((int)dx, (int)dy, layer.Width, layer.Height), 0, 0, layer.Width, layer.Height, GraphicsUnit.Pixel, attrs);
        }
        g.Restore(state);
    }

    /// 柔和的投影：向下 3 像素、模糊 6（和 Mac 的 setShadow(offset: 0,3, blur: 6, 黑 28%) 一样）
    private static void SoftShadow(Graphics g, Action<Graphics> draw)
    {
        using var layer = Layer(g, draw);
        using var shadow = Halo(layer, 6, Color.Black, 0.28f);
        Composite(g, shadow, 0, 3);
        Composite(g, layer);
    }

    /// 发光（霓虹灯）：同色、不偏移、模糊 blur 设备像素
    private static void Glow(Graphics g, Color color, float blur, Action<Graphics> draw)
    {
        using var layer = Layer(g, draw);
        using var glow = Halo(layer, blur, color, color.A / 255f);
        Composite(g, glow);
        Composite(g, layer);
    }

    /// 整组半透明（Core Graphics 的 setAlpha + 透明层）
    private static void WithAlpha(Graphics g, float alpha, Action<Graphics> draw)
    {
        using var layer = Layer(g, draw);
        Composite(g, layer, 0, 0, Math.Clamp(alpha, 0, 1));
    }

    /// 图层的形状模糊后染成 color（阴影、发光用）
    private static Bitmap Halo(Bitmap layer, float blur, Color color, float opacity)
    {
        int w = layer.Width, h = layer.Height;
        var a = new float[w * h];
        var data = layer.LockBits(new Rectangle(0, 0, w, h), ImageLockMode.ReadOnly, PixelFormat.Format32bppPArgb);
        var px = new byte[data.Stride * h];
        Marshal.Copy(data.Scan0, px, 0, px.Length);
        int stride = data.Stride;
        layer.UnlockBits(data);
        for (int y = 0; y < h; y++)
            for (int x = 0; x < w; x++)
                a[y * w + x] = px[y * stride + x * 4 + 3];
        // 三次方框模糊 ≈ 高斯（sigma ≈ blur / 2）
        int r = Math.Max(1, (int)Math.Round(blur / 2 - 0.5, MidpointRounding.AwayFromZero));
        var tmp = new float[w * h];
        for (int pass = 0; pass < 3; pass++)
        {
            BoxH(a, tmp, w, h, r);
            BoxV(tmp, a, w, h, r);
        }
        var outp = new byte[w * h * 4];
        for (int i = 0; i < w * h; i++)
        {
            float al = Math.Clamp(a[i] * opacity, 0, 255);
            outp[i * 4 + 3] = (byte)al;
            outp[i * 4 + 2] = (byte)(color.R * al / 255);
            outp[i * 4 + 1] = (byte)(color.G * al / 255);
            outp[i * 4] = (byte)(color.B * al / 255);
        }
        return FromBytes(outp, w, h, PixelFormat.Format32bppPArgb);
    }

    private static void BoxH(float[] src, float[] dst, int w, int h, int r)
    {
        float inv = 1f / (2 * r + 1);
        for (int y = 0; y < h; y++)
        {
            int row = y * w;
            float sum = 0;
            for (int x = -r; x <= r; x++) sum += src[row + Math.Clamp(x, 0, w - 1)];
            for (int x = 0; x < w; x++)
            {
                dst[row + x] = sum * inv;
                sum += src[row + Math.Min(x + r + 1, w - 1)] - src[row + Math.Max(x - r, 0)];
            }
        }
    }

    private static void BoxV(float[] src, float[] dst, int w, int h, int r)
    {
        float inv = 1f / (2 * r + 1);
        for (int x = 0; x < w; x++)
        {
            float sum = 0;
            for (int y = -r; y <= r; y++) sum += src[Math.Clamp(y, 0, h - 1) * w + x];
            for (int y = 0; y < h; y++)
            {
                dst[y * w + x] = sum * inv;
                sum += src[Math.Min(y + r + 1, h - 1) * w + x] - src[Math.Max(y - r, 0) * w + x];
            }
        }
    }

    /// 白边：图的剪影染成白色，从 16 个方向各偏移一次（Mac 用白色、不模糊的阴影做），再画图本身
    private static void DrawWithOutline(Graphics g, Bitmap img, RectangleF dest, float outline)
    {
        var src = new RectangleF(0, 0, img.Width, img.Height);
        var pts = new[] { dest.Location, new PointF(dest.Right, dest.Top), new PointF(dest.Left, dest.Bottom) };
        if (outline > 0)
        {
            using var white = new ImageAttributes();
            white.SetColorMatrix(new ColorMatrix(new[]
            {
                new float[] { 0, 0, 0, 0, 0 },
                new float[] { 0, 0, 0, 0, 0 },
                new float[] { 0, 0, 0, 0, 0 },
                new float[] { 0, 0, 0, 1, 0 },
                new float[] { 1, 1, 1, 0, 1 },
            }));
            white.SetWrapMode(WrapMode.TileFlipXY);
            for (int i = 0; i < 16; i++)
            {
                double a = i / 16.0 * Math.PI * 2;
                var state = g.Save();
                // 偏移按设备像素算（阴影偏移不跟着缩放）
                g.TranslateTransform((float)(Math.Cos(a) * outline * K), (float)(Math.Sin(a) * outline * K), MatrixOrder.Append);
                g.DrawImage(img, pts, src, GraphicsUnit.Pixel, white);
                g.Restore(state);
            }
        }
        using var plain = new ImageAttributes();
        plain.SetWrapMode(WrapMode.TileFlipXY);
        g.DrawImage(img, pts, src, GraphicsUnit.Pixel, plain);
    }

    private static void Rotated(Graphics g, PointF center, float angle, Action<Graphics> draw)
    {
        var state = g.Save();
        g.TranslateTransform(center.X, center.Y);
        g.RotateTransform(angle * 180f / MathF.PI);
        g.TranslateTransform(-center.X, -center.Y);
        draw(g);
        g.Restore(state);
    }

    private static float DeviceScale(Graphics g)
    {
        using var m = g.Transform;
        var e = m.Elements;
        return MathF.Sqrt(MathF.Abs(e[0] * e[3] - e[1] * e[2]));
    }

    // MARK: 图片小工具

    private static Bitmap Resize(Bitmap src, int w, int h, PixelFormat format)
    {
        var dst = new Bitmap(w, h, format);
        using var g = Graphics.FromImage(dst);
        g.CompositingMode = CompositingMode.SourceCopy;
        g.InterpolationMode = InterpolationMode.HighQualityBicubic;
        g.PixelOffsetMode = PixelOffsetMode.HighQuality;
        g.SmoothingMode = SmoothingMode.HighQuality;
        using var attrs = new ImageAttributes();
        attrs.SetWrapMode(WrapMode.TileFlipXY);
        g.DrawImage(src, new Rectangle(0, 0, w, h), 0, 0, src.Width, src.Height, GraphicsUnit.Pixel, attrs);
        return dst;
    }

    private static Bitmap Downscale(Bitmap src, int side, PixelFormat format) => Resize(src, side, side, format);

    /// 不预乘的 BGRA 字节
    private static byte[] Bytes(Bitmap bmp)
    {
        int w = bmp.Width, h = bmp.Height;
        var data = bmp.LockBits(new Rectangle(0, 0, w, h), ImageLockMode.ReadOnly, PixelFormat.Format32bppArgb);
        var outp = new byte[w * h * 4];
        for (int y = 0; y < h; y++) Marshal.Copy(data.Scan0 + y * data.Stride, outp, y * w * 4, w * 4);
        bmp.UnlockBits(data);
        return outp;
    }

    private static Bitmap FromBytes(byte[] px, int w, int h, PixelFormat format)
    {
        var bmp = new Bitmap(w, h, format);
        var data = bmp.LockBits(new Rectangle(0, 0, w, h), ImageLockMode.WriteOnly, format);
        for (int y = 0; y < h; y++) Marshal.Copy(px, y * w * 4, data.Scan0 + y * data.Stride, w * 4);
        bmp.UnlockBits(data);
        return bmp;
    }

    /// 透明底 PNG（先转成不预乘的 ARGB 再存）
    public static byte[] Png(Bitmap bmp)
    {
        using var argb = bmp.PixelFormat == PixelFormat.Format32bppArgb ? (Bitmap)bmp.Clone() : Resize(bmp, bmp.Width, bmp.Height, PixelFormat.Format32bppArgb);
        using var ms = new MemoryStream();
        argb.Save(ms, ImageFormat.Png);
        return ms.ToArray();
    }

    // MARK: 形状

    private static GraphicsPath RoundRect(RectangleF r, float radius) => RoundRect(r, radius, radius);

    private static GraphicsPath RoundRect(RectangleF r, float rx, float ry)
    {
        var p = new GraphicsPath(FillMode.Winding);
        rx = Math.Min(rx, r.Width / 2);
        ry = Math.Min(ry, r.Height / 2);
        if (rx <= 0 || ry <= 0) { p.AddRectangle(r); return p; }
        float dx = rx * 2, dy = ry * 2;
        p.AddArc(r.Left, r.Top, dx, dy, 180, 90);
        p.AddArc(r.Right - dx, r.Top, dx, dy, 270, 90);
        p.AddArc(r.Right - dx, r.Bottom - dy, dx, dy, 0, 90);
        p.AddArc(r.Left, r.Bottom - dy, dx, dy, 90, 90);
        p.CloseFigure();
        return p;
    }

    private static GraphicsPath Polygon(params PointF[] pts)
    {
        var p = new GraphicsPath(FillMode.Winding);
        p.AddPolygon(pts);
        return p;
    }

    private static RectangleF Inset(RectangleF r, float dx, float dy) => new(r.X + dx, r.Y + dy, r.Width - dx * 2, r.Height - dy * 2);
    private static RectangleF Offset(RectangleF r, float dx, float dy) => new(r.X + dx, r.Y + dy, r.Width, r.Height);

    private static void AddQuad(GraphicsPath p, PointF from, PointF c, PointF to) =>
        p.AddBezier(from, new PointF(from.X + 2f / 3 * (c.X - from.X), from.Y + 2f / 3 * (c.Y - from.Y)),
            new PointF(to.X + 2f / 3 * (c.X - to.X), to.Y + 2f / 3 * (c.Y - to.Y)), to);

    private static GraphicsPath HeartPath(PointF c, float s)
    {
        var p = new GraphicsPath(FillMode.Winding);
        var bottom = new PointF(c.X, c.Y + s * 0.45f);
        p.AddBezier(bottom, new PointF(c.X - s * 0.2f, c.Y + s * 0.25f), new PointF(c.X - s * 0.5f, c.Y + s * 0.15f),
            new PointF(c.X - s * 0.5f, c.Y - s * 0.1f));
        float r = s * 0.26f;
        p.AddArc(c.X - s * 0.25f - r, c.Y - s * 0.15f - r, r * 2, r * 2, 180, 180);
        p.AddArc(c.X + s * 0.25f - r, c.Y - s * 0.15f - r, r * 2, r * 2, 180, 180);
        p.AddBezier(new PointF(c.X + s * 0.25f + r, c.Y - s * 0.15f), new PointF(c.X + s * 0.5f, c.Y + s * 0.15f),
            new PointF(c.X + s * 0.2f, c.Y + s * 0.25f), bottom);
        p.CloseFigure();
        return p;
    }

    /// 白色粗边 + 深色细边 + 填充
    private static void StickerShape(Graphics g, GraphicsPath path, Color fill)
    {
        using (var white = new Pen(Color.White, 10) { LineJoin = LineJoin.Round }) g.DrawPath(white, path);
        using (var b = new SolidBrush(fill)) g.FillPath(b, path);
        using var dark = new Pen(Rgb(0.17, 0.17, 0.17), 3.5f) { LineJoin = LineJoin.Round };
        g.DrawPath(dark, path);
    }

    private static void Heart(Graphics g, PointF c, float s, Color fill)
    {
        using var p = HeartPath(c, s);
        StickerShape(g, p, fill);
    }

    /// 四角星
    private static void Sparkle(Graphics g, PointF c, float s)
    {
        using var p = new GraphicsPath(FillMode.Winding);
        float r = s, w = s * 0.28f;
        var top = new PointF(c.X, c.Y - r);
        var right = new PointF(c.X + r, c.Y);
        var bottom = new PointF(c.X, c.Y + r);
        var left = new PointF(c.X - r, c.Y);
        AddQuad(p, top, new PointF(c.X + w, c.Y - w), right);
        AddQuad(p, right, new PointF(c.X + w, c.Y + w), bottom);
        AddQuad(p, bottom, new PointF(c.X - w, c.Y + w), left);
        AddQuad(p, left, new PointF(c.X - w, c.Y - w), top);
        p.CloseFigure();
        StickerShape(g, p, Rgb(1, 0.83, 0.2));
    }

    // MARK: emoji

    /// emoji 本身是彩色字（ColorEmoji 读 Segoe UI Emoji 的彩色层画）；outline > 0 时加白色贴纸边
    private static void Emoji(Graphics g, string e, float size, PointF center, float outline)
    {
        if (string.IsNullOrEmpty(e)) return;
        int emPx = (int)Math.Ceiling(size * DeviceScale(g));
        var img = ColorEmoji.Render(e, emPx);
        float k = size / Math.Max(1, emPx);
        float w = img.Width * k, h = img.Height * k;
        DrawWithOutline(g, img, new RectangleF(center.X - w / 2, center.Y - h / 2, w, h), outline);
    }

    // MARK: 四种样式

    private static void DieCut(Graphics g, StickerIdea idea, Palette p)
    {
        SoftShadow(g, gg => Emoji(gg, idea.Emoji, 170, new PointF(180, 128), 9));
        SoftShadow(g, gg => Caption(gg, idea.Caption, new RectangleF(16, 226, 328, 120), 60, p.Fill,
            new[] { (Color.White, 34f), (p.Dark, 10f) }, -0.06f));
    }

    private static void Pop3D(Graphics g, StickerIdea idea, Palette p)
    {
        SoftShadow(g, gg => Rotated(gg, new PointF(180, 112), 0.12f, g2 => Emoji(g2, idea.Emoji, 150, new PointF(180, 112), 7)));
        // 立体字：先一层层画深色「厚度」，再在最上面画亮色正面
        var rect = new RectangleF(14, 200, 320, 140);
        for (int i = 12; i >= 1; i--)
        {
            float d = i * 0.9f;
            Caption(g, idea.Caption, Offset(rect, d, d), 64, p.Dark, new[] { (p.Dark, 22f) }, 0);
        }
        Caption(g, idea.Caption, rect, 64, p.Fill, new[] { (Color.White, 9f) }, 0);
        // 高光
        WithAlpha(g, 0.35f, gg => Caption(gg, idea.Caption, Offset(rect, -1.5f, -2), 64, Color.White,
            Array.Empty<(Color, float)>(), 0, clipTopHalf: true));
    }

    private static void Badge(Graphics g, StickerIdea idea, Palette p)
    {
        var circle = new RectangleF(40, 18, 280, 280);
        SoftShadow(g, gg =>
        {
            using (var b = new SolidBrush(Color.White)) gg.FillEllipse(b, Inset(circle, -10, -10));
            using (var b = new SolidBrush(p.Light)) gg.FillEllipse(b, circle);
            using var pen = new Pen(p.Fill, 6);
            gg.DrawEllipse(pen, Inset(circle, 10, 10));
        });
        Emoji(g, idea.Emoji, 150, new PointF(180, 140), 0);
        SoftShadow(g, gg => Caption(gg, idea.Caption, new RectangleF(10, 236, 340, 110), 54, Color.White,
            new[] { (p.Dark, 30f), (p.Fill, 16f) }, 0));
    }

    private static void Comic(Graphics g, StickerIdea idea, Palette p)
    {
        // 爆炸框
        var c = new PointF(180, 180);
        const int spikes = 14;
        var pts = new PointF[spikes * 2];
        for (int i = 0; i < spikes * 2; i++)
        {
            double a = (double)i / (spikes * 2) * Math.PI * 2 - Math.PI / 2;
            float r = i % 2 == 0 ? 172 : 128;
            pts[i] = new PointF(c.X + (float)Math.Cos(a) * r, c.Y + (float)Math.Sin(a) * r * 0.9f);
        }
        using var path = Polygon(pts);
        SoftShadow(g, gg =>
        {
            using (var b = new SolidBrush(Rgb(1, 0.88, 0.2))) gg.FillPath(b, path);
            using var pen = new Pen(Color.Black, 6) { LineJoin = LineJoin.Round };
            gg.DrawPath(pen, path);
        });
        Rotated(g, new PointF(270, 78), 0.25f, gg => Emoji(gg, idea.Emoji, 96, new PointF(270, 78), 6));
        var rect = new RectangleF(40, 120, 280, 150);
        Caption(g, idea.Caption, Offset(rect, 6, 6), 66, Color.Black, new[] { (Color.Black, 26f) }, -0.08f);
        Caption(g, idea.Caption, rect, 66, p.Fill, new[] { (Color.Black, 26f), (Color.White, 8f) }, -0.08f);
    }

    // MARK: 动图的六种版式

    /// 跳跳：字在顶部彩条里，emoji 在下面蹦，落地压扁，地上影子跟着变大变小
    private static void BounceFrame(Graphics g, StickerIdea idea, Palette p, float t)
    {
        float h = MathF.Abs(MathF.Sin(t * MathF.PI * 2));
        float sw = 150 - h * 70;
        using (var b = new SolidBrush(Color.FromArgb((int)Math.Round((0.2 - h * 0.1) * 255), 0, 0, 0)))
            g.FillEllipse(b, 180 - sw / 2, 330, sw, 18);
        bool ground = h < 0.2f;
        var c = new PointF(180, 236 - h * 52 + (ground ? 6 : 0));
        SoftShadow(g, gg =>
        {
            var state = gg.Save();
            gg.TranslateTransform(c.X, c.Y);
            gg.ScaleTransform(ground ? 1.1f : 0.96f, ground ? 0.9f : 1.04f);
            Emoji(gg, idea.Emoji, 130, PointF.Empty, 8);
            gg.Restore(state);
        });
        using var pill = RoundRect(new RectangleF(22, 16, 316, 78), 39);
        Rotated(g, new PointF(180, 55), -0.04f, gg =>
        {
            SoftShadow(gg, g2 => StickerShape(g2, pill, p.Fill));
            Caption(gg, idea.Caption, new RectangleF(40, 22, 280, 66), 46, Color.White, new[] { (p.Dark, 14f) }, 0);
        });
    }

    /// 抖抖：黄黑大字占上半张，整段字乱抖；emoji 缩在右下角左右摇，旁边有抖动线
    private static void ShakeFrame(Graphics g, StickerIdea idea, Palette p, float t, int i)
    {
        float[] jx = { 0, -7, 6, -5, 7, -6, 4, -3 };
        float[] jy = { 0, 4, -3, 5, -4, 2, -5, 3 };
        var c = new PointF(258, 262);
        Rotated(g, c, MathF.Sin(t * MathF.PI * 4) * 0.2f, gg => SoftShadow(gg, g2 => Emoji(g2, idea.Emoji, 100, c, 7)));
        using (var pen = new Pen(Color.Black, 6) { StartCap = LineCap.Round, EndCap = LineCap.Round })
        {
            float d = MathF.Sin(t * MathF.PI * 8) * 4;
            foreach (var (x, dir) in new[] { (176f, -1f), (340f, 1f) })
                for (int k = 0; k < 3; k++)
                {
                    float y = 236 + k * 28;
                    g.DrawLine(pen, x + d, y, x + d + dir * 16, y - 8 + k * 8);
                }
        }
        var rect = Offset(new RectangleF(10, 14, 316, 186), jx[i % 8], jy[i % 8]);
        var yellow = Rgb(1, 0.86, 0.16);
        Caption(g, idea.Caption, Offset(rect, 7, 7), 86, p.Fill, new[] { (p.Fill, 24f) }, -0.1f);
        Caption(g, idea.Caption, rect, 86, yellow, new[] { (Color.White, 30f), (Color.Black, 20f) }, -0.1f);
    }

    /// 心跳：emoji 装进一颗大爱心里，「扑通、扑通」跳两下再停一会儿，小爱心往上飘
    private static void HeartbeatFrame(Graphics g, StickerIdea idea, Palette p, float t, int i)
    {
        float[] beat = { 1, 1.1f, 1.02f, 1.07f, 1, 1, 1, 1, 1, 1, 1, 1 };
        var c = new PointF(180, 148);
        var state = g.Save();
        g.TranslateTransform(c.X, c.Y);
        g.ScaleTransform(beat[i % beat.Length], beat[i % beat.Length]);
        g.TranslateTransform(-c.X, -c.Y);
        using var outer = HeartPath(c, 250);
        SoftShadow(g, gg =>
        {
            using (var white = new Pen(Color.White, 18) { LineJoin = LineJoin.Round }) gg.DrawPath(white, outer);
            using var b = new SolidBrush(p.Fill);
            gg.FillPath(b, outer);
        });
        using (var inner = HeartPath(new PointF(c.X, c.Y + 2), 222))
        {
            var clip = g.Save();
            g.SetClip(inner, CombineMode.Intersect);
            using (var b = new SolidBrush(p.Light)) g.FillRectangle(b, inner.GetBounds());
            Emoji(g, idea.Emoji, 120, new PointF(c.X, c.Y + 6), 0);
            g.Restore(clip);
        }
        using (var dark = new Pen(p.Dark, 4) { LineJoin = LineJoin.Round }) g.DrawPath(dark, outer);
        g.Restore(state);
        float[] xs = { 34, 330, 300 };
        for (int k = 0; k < xs.Length; k++)
        {
            float phase = (t + k / 3f) % 1;
            float x = xs[k];
            int kk = k;
            WithAlpha(g, 1 - phase * 0.8f, gg =>
                Heart(gg, new PointF(x + MathF.Sin(phase * MathF.PI * 2) * 6, 250 - phase * 200), 24 + kk * 5, p.Fill));
        }
        SoftShadow(g, gg => Caption(gg, idea.Caption, new RectangleF(16, 262, 328, 92), 54, Color.White,
            new[] { (Color.White, 30f), (p.Fill, 16f) }, 0));
    }

    /// 闪字：深色霓虹灯牌，灯管颜色每帧换、偶尔闪暗一下；emoji 从灯牌上面探出头
    private static void NeonFrame(Graphics g, StickerIdea idea, int i)
    {
        Color[] neons = { Rgb(1, 0.3, 0.75), Rgb(0.3, 0.95, 1), Rgb(1, 0.9, 0.25), Rgb(0.45, 1, 0.45) };
        var neon = neons[i % neons.Length];
        bool dim = i % 3 == 2;
        var board = new RectangleF(16, 128, 328, 200);
        SoftShadow(g, gg =>
        {
            using (var outerPath = RoundRect(Inset(board, -8, -8), 40))
            using (var b = new SolidBrush(Color.White)) gg.FillPath(b, outerPath);
            using var boardPath = RoundRect(board, 34);
            using var dark = new SolidBrush(Rgb(0.1, 0.07, 0.2));
            gg.FillPath(dark, boardPath);
        });
        void Tube(Graphics gg)
        {
            using var tube = RoundRect(Inset(board, 14, 14), 22);
            using var pen = new Pen(Color.FromArgb(dim ? 102 : 255, neon), 5);
            gg.DrawPath(pen, tube);
        }
        if (dim) Tube(g); else Glow(g, neon, 12 * K, Tube);
        SoftShadow(g, gg => Emoji(gg, idea.Emoji, 116, new PointF(180, 88), 8));
        void Text(Graphics gg) => Caption(gg, idea.Caption, new RectangleF(44, 184, 272, 124), 58,
            dim ? Color.FromArgb(115, neon) : Color.White, new[] { (Color.FromArgb(dim ? 115 : 255, neon), 12f) }, 0);
        if (dim) Text(g); else Glow(g, neon, 16 * K, Text);
        if (!dim)
        {
            var spots = new[] { new PointF(40, 120), new PointF(324, 336) };
            for (int n = 0; n < spots.Length; n++)
                if ((n + i) % 2 == 0) Sparkle(g, spots[n], 22);
        }
    }

    /// 弹出：emoji 在左下角，对话气泡从右上「啵」地弹出来
    private static void BubbleFrame(Graphics g, StickerIdea idea, Palette p, int i)
    {
        float[] scales = { 0.2f, 0.5f, 0.85f, 1.08f, 1.1f, 1.04f, 0.97f, 1.01f, 1, 1 };
        float s = scales[Math.Min(i, scales.Length - 1)];
        var fc = new PointF(96, 262);
        Rotated(g, fc, -0.08f, gg => SoftShadow(gg, g2 => Emoji(g2, idea.Emoji, 118, fc, 8)));
        var anchor = new PointF(150, 214);
        var box = new RectangleF(122, 30, 212, 152);
        using var bubble = RoundRect(box, 44);
        bubble.AddPolygon(new[] { new PointF(166, 172), anchor, new PointF(206, 176) });
        var state = g.Save();
        g.TranslateTransform(anchor.X, anchor.Y);
        g.ScaleTransform(s, s);
        g.TranslateTransform(-anchor.X, -anchor.Y);
        SoftShadow(g, gg =>
        {
            using (var b = new SolidBrush(Color.White)) gg.FillPath(b, bubble);
            using var pen = new Pen(p.Fill, 6) { LineJoin = LineJoin.Round };
            gg.DrawPath(pen, bubble);
        });
        Caption(g, idea.Caption, Inset(box, 18, 16), 54, p.Fill, new[] { (p.Dark, 8f) }, 0);
        g.Restore(state);
        if (s > 1.03f)
        {
            using var pen = new Pen(p.Dark, 5) { StartCap = LineCap.Round, EndCap = LineCap.Round };
            g.DrawLine(pen, 112, 30, 96, 18);
            g.DrawLine(pen, 106, 70, 86, 68);
            g.DrawLine(pen, 330, 200, 342, 214);
        }
    }

    /// 转转：身后一圈光芒一直转、颜色跟着换，字在底部的绸带上
    private static void RaysFrame(Graphics g, StickerIdea idea, Palette p, int i)
    {
        var c = new PointF(180, 146);
        const float r = 140;
        int baseIndex = Array.FindIndex(Palettes, x => x.Fill == p.Fill);
        var other = Palettes[(Math.Max(0, baseIndex) + 2) % Palettes.Length];
        var rayColor = i % 6 < 3 ? p.Fill : other.Fill;
        SoftShadow(g, gg =>
        {
            using var b = new SolidBrush(Color.White);
            gg.FillEllipse(b, c.X - r - 9, c.Y - r - 9, (r + 9) * 2, (r + 9) * 2);
        });
        var state = g.Save();
        using (var circle = new GraphicsPath())
        {
            circle.AddEllipse(c.X - r, c.Y - r, r * 2, r * 2);
            g.SetClip(circle, CombineMode.Intersect);
        }
        using (var b = new SolidBrush(p.Light)) g.FillRectangle(b, c.X - r, c.Y - r, r * 2, r * 2);
        const int n = 12;
        float turn = i * (MathF.PI * 2 / n) / 6;
        using (var rays = new GraphicsPath(FillMode.Winding))
        {
            for (int k = 0; k < n; k++)
            {
                float a0 = (float)k / n * MathF.PI * 2 + turn;
                float a1 = a0 + MathF.PI / n;
                rays.AddPolygon(new[]
                {
                    c,
                    new PointF(c.X + MathF.Cos(a0) * r * 1.5f, c.Y + MathF.Sin(a0) * r * 1.5f),
                    new PointF(c.X + MathF.Cos(a1) * r * 1.5f, c.Y + MathF.Sin(a1) * r * 1.5f),
                });
            }
            using var rb = new SolidBrush(rayColor);
            g.FillPath(rb, rays);
        }
        g.Restore(state);
        SoftShadow(g, gg => Emoji(gg, idea.Emoji, 122, new PointF(c.X, c.Y - 6), 8));
        // 绸带：两头剪成燕尾
        using var band = Polygon(new PointF(6, 262), new PointF(354, 262), new PointF(336, 300),
            new PointF(354, 338), new PointF(6, 338), new PointF(24, 300));
        Rotated(g, new PointF(180, 300), -0.05f, gg =>
        {
            SoftShadow(gg, g2 => StickerShape(g2, band, p.Dark));
            Caption(gg, idea.Caption, new RectangleF(36, 266, 288, 68), 48, Color.White, new[] { (p.Fill, 12f) }, 0);
        });
    }

    // MARK: 字

    private static (FontFamily Family, FontStyle Style)? captionFont;
    private static string captionFontLang = "";

    /// 中文 微软雅黑、繁体 微软正黑、日文 Yu Gothic UI、韩文 Malgun Gothic、泰文 Leelawadee UI，都用粗体；
    /// 拉丁字母和西里尔字母用 Segoe UI Black（最粗，接近 Mac 的 .black 圆体）
    private static (FontFamily Family, FontStyle Style) CaptionFont()
    {
        if (captionFont is { } cached && captionFontLang == lang) return cached;
        captionFont?.Family.Dispose();
        var choices = lang switch
        {
            "ja" => new[] { ("Yu Gothic UI", FontStyle.Bold), ("Meiryo UI", FontStyle.Bold) },
            "ko" => new[] { ("Malgun Gothic", FontStyle.Bold) },
            "th" => new[] { ("Leelawadee UI", FontStyle.Bold), ("Tahoma", FontStyle.Bold) },
            "zh-Hant" => new[] { ("Microsoft JhengHei UI", FontStyle.Bold), ("Microsoft YaHei UI", FontStyle.Bold) },
            "zh" => new[] { ("Microsoft YaHei UI", FontStyle.Bold) },
            _ => new[] { ("Segoe UI Black", FontStyle.Regular), ("Microsoft YaHei UI", FontStyle.Bold) },
        };
        foreach (var (name, style) in choices.Append(("Microsoft YaHei UI", FontStyle.Bold)))
        {
            try
            {
                var f = new FontFamily(name);
                if (f.IsStyleAvailable(style)) { captionFont = (f, style); captionFontLang = lang; return captionFont.Value; }
                if (f.IsStyleAvailable(FontStyle.Regular)) { captionFont = (f, FontStyle.Regular); captionFontLang = lang; return captionFont.Value; }
                f.Dispose();
            }
            catch (ArgumentException) { }
        }
        captionFont = (new FontFamily(System.Drawing.Text.GenericFontFamilies.SansSerif), FontStyle.Bold);
        captionFontLang = lang;
        return captionFont.Value;
    }

    private static readonly Bitmap measureBitmap = new(1, 1);
    private static readonly Graphics measure = MakeMeasure();
    private static Graphics MakeMeasure()
    {
        var g = Graphics.FromImage(measureBitmap);
        g.PageUnit = GraphicsUnit.Pixel;
        g.TextRenderingHint = System.Drawing.Text.TextRenderingHint.AntiAlias;
        return g;
    }

    private static readonly StringFormat Typographic = MakeFormat();
    private static StringFormat MakeFormat()
    {
        var f = (StringFormat)StringFormat.GenericTypographic.Clone();
        f.FormatFlags |= StringFormatFlags.MeasureTrailingSpaces | StringFormatFlags.NoWrap;
        return f;
    }

    private static float Width(string s, float size)
    {
        if (s.Length == 0) return 0;
        var (family, style) = CaptionFont();
        using var font = new Font(family, size, style, GraphicsUnit.Pixel);
        return measure.MeasureString(s, font, PointF.Empty, Typographic).Width;
    }

    /// 只按空格和换行折行（中日文不拆开：太长就缩小字号，和 Mac 一样）
    private static List<string> Wrap(string text, float size, float width)
    {
        var lines = new List<string>();
        foreach (var para in text.Split('\n'))
        {
            var words = para.Split(' ', StringSplitOptions.RemoveEmptyEntries);
            var line = "";
            foreach (var w in words)
            {
                var tryLine = line.Length == 0 ? w : line + " " + w;
                if (line.Length > 0 && Width(tryLine, size) > width) { lines.Add(line); line = w; }
                else line = tryLine;
            }
            lines.Add(line);
        }
        return lines;
    }

    /// 字号从 maxSize 往下缩，直到整段（最多换几行）放进框里；长的英文单词不会被拆开
    private static float FittedSize(string text, SizeF box, float maxSize)
    {
        var words = text.Split(new[] { ' ', '\n' }, StringSplitOptions.RemoveEmptyEntries);
        for (float size = maxSize; size > 18; size -= 2)
        {
            float longest = words.Length == 0 ? 0 : words.Max(w => Width(w, size));
            float h = Wrap(text, size, box.Width).Count * size * 1.2f;
            if (h <= box.Height && longest <= box.Width) return size;
        }
        return 18;
    }

    private sealed record CaptionShape(GraphicsPath Path, float Size, RectangleF Ink);
    private static readonly Dictionary<(string, float, float, float, string), CaptionShape> captionCache = new();

    /// 字的轮廓（相对框的左上角）：水平按行居中，竖直按墨迹居中
    private static CaptionShape Shape(string text, SizeF box, float maxSize)
    {
        var key = (text, box.Width, box.Height, maxSize, lang);
        if (captionCache.TryGetValue(key, out var hit)) return hit;
        if (captionCache.Count > 64)
        {
            foreach (var v in captionCache.Values) v.Path.Dispose();
            captionCache.Clear();
        }
        float size = FittedSize(text, box, maxSize);
        var (family, style) = CaptionFont();
        var path = new GraphicsPath(FillMode.Winding);
        var lines = Wrap(text, size, box.Width);
        float advance = size * 1.08f;   // Mac：行高再收紧 12%
        for (int i = 0; i < lines.Count; i++)
        {
            if (lines[i].Length == 0) continue;
            float w = Width(lines[i], size);
            path.AddString(lines[i], family, (int)style, size, new PointF((box.Width - w) / 2, i * advance), Typographic);
        }
        var ink = path.GetBounds();
        if (ink.Height > 0)
        {
            using var m = new Matrix(1, 0, 0, 1, 0, box.Height / 2 - (ink.Y + ink.Height / 2));
            path.Transform(m);
            ink = path.GetBounds();
        }
        var shape = new CaptionShape(path, size, new RectangleF(0, ink.Y, box.Width, ink.Height));
        captionCache[key] = shape;
        return shape;
    }

    /// 去掉字里的 emoji（中日韩字体里没有，画出来是方块）
    private static string Clean(string text)
    {
        var sb = new System.Text.StringBuilder();
        foreach (var r in text.EnumerateRunes())
        {
            int v = r.Value;
            bool keep = v is 0x2605 or 0x2606 or 0x2661 or 0x2665 or 0x266A or 0x266B or 0x266C;   // ★☆♡♥♪♫♬：中日韩字体里有
            bool emoji = !keep && (v >= 0x1F000 || v is >= 0x2600 and <= 0x27BF or >= 0x2B00 and <= 0x2BFF or 0x200D or >= 0xFE00 and <= 0xFE0F);
            if (!emoji) sb.Append(r.ToString());
        }
        return sb.ToString().Trim();
    }

    /// layers：从下往上的描边（颜色、描边宽度占字号的百分比），最后画填充色
    private static void Caption(Graphics g, string text, RectangleF rect, float maxSize, Color fill,
        (Color Color, float Width)[] layers, float rotate, bool clipTopHalf = false)
    {
        text = Clean(text);
        if (text.Length == 0) return;
        var shape = Shape(text, rect.Size, maxSize);
        var box = new RectangleF(rect.X, rect.Y + shape.Ink.Y, rect.Width, shape.Ink.Height);
        Rotated(g, new PointF(box.X + box.Width / 2, box.Y + box.Height / 2), rotate, gg =>
        {
            var state = gg.Save();
            if (clipTopHalf) gg.SetClip(new RectangleF(box.X, box.Y, box.Width, box.Height * 0.45f), CombineMode.Intersect);
            gg.TranslateTransform(rect.X, rect.Y);
            foreach (var (color, width) in layers)
            {
                using var pen = new Pen(color, width / 100f * shape.Size) { LineJoin = LineJoin.Round };
                gg.DrawPath(pen, shape.Path);
            }
            using (var b = new SolidBrush(fill)) gg.FillPath(b, shape.Path);
            gg.Restore(state);
        });
    }
}
