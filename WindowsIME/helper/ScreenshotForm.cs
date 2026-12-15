using System.Drawing.Drawing2D;
using System.Drawing.Imaging;
using System.Drawing.Text;
using System.Runtime.InteropServices;

namespace Typefly;

internal enum ShotTool { None, Rect, Oval, Arrow, Pen, Text, Mosaic }

/// 一笔标注（坐标是盖住屏幕那个窗口里的像素）。矩形、椭圆、箭头用 Pts[0]、Pts[^1]
internal sealed class ShotMark
{
    public ShotTool Tool;
    public Color Color;
    public float Size;
    public readonly List<PointF> Pts = new();
    public string Text = "";

    public RectangleF Box()
    {
        var a = Pts[0]; var b = Pts[^1];
        return RectangleF.FromLTRB(Math.Min(a.X, b.X), Math.Min(a.Y, b.Y), Math.Max(a.X, b.X), Math.Max(a.Y, b.Y));
    }

    public bool Meaningful => Tool switch
    {
        ShotTool.Rect or ShotTool.Oval => Box().Width > 2 && Box().Height > 2,
        ShotTool.Arrow => Pts.Count > 1 && Math.Abs(Pts[^1].X - Pts[0].X) + Math.Abs(Pts[^1].Y - Pts[0].Y) > 4,
        ShotTool.Pen => Pts.Count > 1,
        ShotTool.Mosaic => Pts.Count > 0,
        ShotTool.Text => Text.Length > 0,
        _ => false,
    };
}

/// 盖住所有屏幕的截图窗口：显示拍下来的画面，选区、标注、工具条都自己画（不放子控件，只有打字框和结果面板是控件）
internal sealed class ScreenshotForm : Form
{
    private enum Phase { Choosing, Selected }
    private enum Drag { None, Create, Move, Resize, Draw }
    internal enum Item { Rect, Oval, Arrow, Pen, Text, Mosaic, Gap, Undo, Ocr, Translate, Pin, Save, Cancel, Done }

    private static readonly Item[] Items =
        { Item.Rect, Item.Oval, Item.Arrow, Item.Pen, Item.Text, Item.Mosaic, Item.Gap, Item.Undo, Item.Gap, Item.Ocr, Item.Translate, Item.Gap, Item.Pin, Item.Save, Item.Cancel, Item.Done };
    private static readonly Color[] Colors =
        { Color.FromArgb(255, 59, 48), Color.FromArgb(255, 204, 0), Color.FromArgb(52, 199, 89), Color.FromArgb(0, 122, 255), Color.White, Color.Black };
    private static readonly Color Green = Color.FromArgb(26, 173, 25);

    // 记住上次用的颜色、粗细（这次程序开着的时候）
    private static int colorIndex;
    private static readonly Dictionary<ShotTool, int> sizeIndex = new();

    private readonly Bitmap shot, dim;
    private Bitmap? pix;
    private readonly Point origin;                 // 窗口左上角在屏幕上的位置（虚拟屏幕左上）
    private readonly List<Rectangle> windows;      // 窗口坐标
    private readonly IntPtr previous;
    private Phase phase = Phase.Choosing;
    private Rectangle sel, hover;
    private ShotTool tool;
    private readonly List<ShotMark> marks = new();
    private ShotMark? drawing;
    private Drag drag;
    private Point down;
    private Rectangle selAtDown;
    private int handle = -1;
    private int hoverItem = -1;
    private readonly ToolTip tips = new() { InitialDelay = 400, ShowAlways = true };
    private TextBox? textBox;
    private PointF textAt;
    private ResultPanel? panel;
    private CancellationTokenSource? work;
    private string? ocrText;
    private float s = 1;   // 选区所在屏幕的缩放（工具条、拉手按它放大）

    public ScreenshotForm(Bitmap shot, Rectangle virtualScreen, List<Rectangle> windowRects, IntPtr previous)
    {
        this.shot = shot;
        this.previous = previous;
        origin = virtualScreen.Location;
        windows = windowRects.Select(r => { r.Offset(-origin.X, -origin.Y); return r; }).ToList();
        dim = new Bitmap(shot.Width, shot.Height, PixelFormat.Format32bppPArgb);
        using (var g = Graphics.FromImage(dim))
        {
            g.DrawImageUnscaled(shot, 0, 0);
            using var b = new SolidBrush(Color.FromArgb(110, 0, 0, 0));
            g.FillRectangle(b, 0, 0, dim.Width, dim.Height);
        }
        FormBorderStyle = FormBorderStyle.None;
        ShowInTaskbar = false;
        TopMost = true;
        StartPosition = FormStartPosition.Manual;
        AutoScaleMode = AutoScaleMode.None;
        KeyPreview = true;
        Bounds = virtualScreen;
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.UserPaint | ControlStyles.Opaque, true);
        Cursor = Cursors.Cross;
        s = ScaleAt(Cursor.Position);
        UpdateHover(PointToClientFast(Cursor.Position));
    }

    protected override CreateParams CreateParams
    {
        get
        {
            var cp = base.CreateParams;
            cp.ExStyle |= 0x80;   // 不进 Alt+Tab
            return cp;
        }
    }

    protected override void WndProc(ref Message m)
    {
        if (m.Msg == 0x02E0) return;   // WM_DPICHANGED：盖住几块不同缩放的屏幕，不要自动缩放
        base.WndProc(ref m);
    }

    private Point PointToClientFast(Point screen) => new(screen.X - origin.X, screen.Y - origin.Y);
    private Rectangle ToScreen(Rectangle r) { r.Offset(origin); return r; }

    [DllImport("user32.dll")] private static extern IntPtr MonitorFromPoint(Point pt, int flags);
    [DllImport("shcore.dll")] private static extern int GetDpiForMonitor(IntPtr monitor, int type, out uint x, out uint y);

    private static float ScaleAt(Point screen)
    {
        try { return GetDpiForMonitor(MonitorFromPoint(screen, 2), 0, out var x, out _) == 0 ? x / 96f : 1; }
        catch { return 1; }
    }

    private Rectangle ScreenOf(Rectangle clientRect)
    {
#if BUBBLE_TEST
        if (TestScreen is { } t) return t;
#endif
        var sc = Screen.FromRectangle(ToScreen(clientRect)).Bounds;
        sc.Offset(-origin.X, -origin.Y);
        return sc;
    }

    private int Px(float v) => (int)Math.Round(v * s);

    // MARK: 画

    protected override void OnPaint(PaintEventArgs e)
    {
        var g = e.Graphics;
        var clip = e.ClipRectangle;
        g.CompositingMode = CompositingMode.SourceCopy;
        g.InterpolationMode = InterpolationMode.NearestNeighbor;
        g.PixelOffsetMode = PixelOffsetMode.Half;
        g.DrawImage(dim, clip, clip, GraphicsUnit.Pixel);
        var bright = phase == Phase.Choosing ? hover : sel;
        var inner = Rectangle.Intersect(bright, clip);
        if (inner.Width > 0 && inner.Height > 0) g.DrawImage(shot, inner, inner, GraphicsUnit.Pixel);
        g.CompositingMode = CompositingMode.SourceOver;
        g.PixelOffsetMode = PixelOffsetMode.Default;
        if (phase == Phase.Choosing)
        {
            if (!hover.IsEmpty)
            {
                using var pen = new Pen(Green, Px(3));
                g.DrawRectangle(pen, Rectangle.Inflate(hover, -Px(1.5f), -Px(1.5f)));
            }
            return;
        }
        var state = g.Save();
        g.SetClip(sel);
        g.SmoothingMode = SmoothingMode.AntiAlias;
        DrawMarks(g, marks.Concat(drawing != null ? new[] { drawing } : Array.Empty<ShotMark>()), Point.Empty);
        g.Restore(state);
        using (var pen = new Pen(Green, 1)) g.DrawRectangle(pen, sel.X - 1, sel.Y - 1, sel.Width + 1, sel.Height + 1);
        if (tool == ShotTool.None && drag != Drag.Draw)
            foreach (var h in Handles())
            {
                g.FillRectangle(Brushes.White, h);
                using var pen = new Pen(Green, 1);
                g.DrawRectangle(pen, h);
            }
        DrawSizeLabel(g);
        DrawToolbar(g);
    }

    private void DrawSizeLabel(Graphics g)
    {
        var text = $"{sel.Width} × {sel.Height}";
        using var f = new Font(Ui.FontName, 9f * s / (DeviceDpi / 96f), GraphicsUnit.Point);
        var size = TextRenderer.MeasureText(text, f);
        var r = new Rectangle(sel.X, sel.Y - size.Height - Px(6), size.Width + Px(8), size.Height + Px(2));
        if (r.Y < ScreenOf(sel).Y) r.Y = sel.Y + Px(4);
        using var b = new SolidBrush(Color.FromArgb(170, 0, 0, 0));
        g.FillRectangle(b, r);
        TextRenderer.DrawText(g, text, f, r, Color.White, TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter);
    }

    /// 标注（截图窗口里画、合成图片时也用它）。offset：合成时把选区左上挪到 (0,0)
    private void DrawMarks(Graphics g, IEnumerable<ShotMark> list, Point offset)
    {
        var all = list.ToList();
        // 先画马赛克，再画别的（字、框盖在马赛克上面）
        foreach (var m in all.Where(m => m.Tool == ShotTool.Mosaic))
        {
            if (m.Pts.Count == 0) continue;
            using var path = Stroke(m.Pts, offset);
            using var widen = new Pen(Color.Black, m.Size) { StartCap = LineCap.Round, EndCap = LineCap.Round, LineJoin = LineJoin.Round };
            path.Widen(widen);
            var state = g.Save();
            g.SetClip(path, CombineMode.Intersect);
            g.InterpolationMode = InterpolationMode.NearestNeighbor;
            g.PixelOffsetMode = PixelOffsetMode.Half;
            var b = Rectangle.Ceiling(path.GetBounds());
            var src = b; src.Offset(-offset.X, -offset.Y);
            g.DrawImage(Pixelated(), b, src, GraphicsUnit.Pixel);
            g.Restore(state);
        }
        foreach (var m in all)
        {
            if (m.Tool == ShotTool.Mosaic || m.Pts.Count == 0) continue;
            var box = m.Box(); box.Offset(offset);
            switch (m.Tool)
            {
                case ShotTool.Rect:
                {
                    using var pen = new Pen(m.Color, m.Size) { LineJoin = LineJoin.Round };
                    g.DrawRectangle(pen, box.X, box.Y, box.Width, box.Height);
                    break;
                }
                case ShotTool.Oval:
                {
                    using var pen = new Pen(m.Color, m.Size);
                    g.DrawEllipse(pen, box);
                    break;
                }
                case ShotTool.Arrow:
                {
                    using var path = ArrowPath(Add(m.Pts[0], offset), Add(m.Pts[^1], offset), m.Size);
                    using var b = new SolidBrush(m.Color);
                    g.FillPath(b, path);
                    break;
                }
                case ShotTool.Pen:
                {
                    using var path = Stroke(m.Pts, offset);
                    using var pen = new Pen(m.Color, m.Size) { StartCap = LineCap.Round, EndCap = LineCap.Round, LineJoin = LineJoin.Round };
                    g.DrawPath(pen, path);
                    break;
                }
                case ShotTool.Text:
                {
                    using var f = new Font(Ui.FontName, m.Size, GraphicsUnit.Pixel);
                    using var b = new SolidBrush(m.Color);
                    g.TextRenderingHint = TextRenderingHint.AntiAliasGridFit;
                    g.DrawString(m.Text, f, b, Add(m.Pts[0], offset));
                    break;
                }
            }
        }
    }

    private static PointF Add(PointF p, Point o) => new(p.X + o.X, p.Y + o.Y);

    private static GraphicsPath Stroke(List<PointF> pts, Point offset)
    {
        var path = new GraphicsPath();
        var p = pts.Select(x => Add(x, offset)).ToArray();
        if (p.Length == 1) path.AddLine(p[0], new PointF(p[0].X + 0.1f, p[0].Y + 0.1f));
        else path.AddLines(p);
        return path;
    }

    /// 实心箭头：杆从细到粗，头是三角（和 Mac 一样）
    public static GraphicsPath ArrowPath(PointF a, PointF b, float w)
    {
        float dx = b.X - a.X, dy = b.Y - a.Y;
        float len = Math.Max(MathF.Sqrt(dx * dx + dy * dy), 0.01f);
        float ux = dx / len, uy = dy / len, nx = -uy, ny = ux;
        float head = Math.Min(len, Math.Max(14, w * 5)), headW = head * 0.42f, shaft = Math.Max(1.5f, w * 0.9f);
        var bs = new PointF(b.X - ux * head, b.Y - uy * head);
        var p = new GraphicsPath();
        p.AddPolygon(new[]
        {
            new PointF(a.X + nx * 0.5f, a.Y + ny * 0.5f),
            new PointF(bs.X + nx * shaft, bs.Y + ny * shaft),
            new PointF(bs.X + nx * headW, bs.Y + ny * headW),
            b,
            new PointF(bs.X - nx * headW, bs.Y - ny * headW),
            new PointF(bs.X - nx * shaft, bs.Y - ny * shaft),
            new PointF(a.X - nx * 0.5f, a.Y - ny * 0.5f),
        });
        return p;
    }

    /// 马赛克用的整屏小格子图（10 点一格，按屏幕缩放）
    private Bitmap Pixelated()
    {
        if (pix != null) return pix;
        int cell = Math.Max(6, Px(10));
        int w = Math.Max(1, shot.Width / cell), h = Math.Max(1, shot.Height / cell);
        using var small = new Bitmap(w, h, PixelFormat.Format32bppPArgb);
        using (var g = Graphics.FromImage(small))
        {
            g.InterpolationMode = InterpolationMode.HighQualityBilinear;
            g.DrawImage(shot, new Rectangle(0, 0, w, h));
        }
        pix = new Bitmap(shot.Width, shot.Height, PixelFormat.Format32bppPArgb);
        using (var g = Graphics.FromImage(pix))
        {
            g.InterpolationMode = InterpolationMode.NearestNeighbor;
            g.PixelOffsetMode = PixelOffsetMode.Half;
            g.DrawImage(small, new Rectangle(0, 0, w * cell, h * cell));
        }
        return pix;
    }

    // MARK: 拉手

    private Rectangle[] Handles()
    {
        int r = Px(4);
        int l = sel.Left, t = sel.Top, rr = sel.Right, b = sel.Bottom, cx = (l + rr) / 2, cy = (t + b) / 2;
        Point[] p = { new(l, t), new(cx, t), new(rr, t), new(rr, cy), new(rr, b), new(cx, b), new(l, b), new(l, cy) };
        return p.Select(x => new Rectangle(x.X - r, x.Y - r, r * 2, r * 2)).ToArray();
    }

    private int HandleAt(Point p)
    {
        var hs = Handles();
        for (int i = 0; i < hs.Length; i++) if (Rectangle.Inflate(hs[i], Px(4), Px(4)).Contains(p)) return i;
        return -1;
    }

    private static readonly Cursor[] HandleCursors =
        { Cursors.SizeNWSE, Cursors.SizeNS, Cursors.SizeNESW, Cursors.SizeWE, Cursors.SizeNWSE, Cursors.SizeNS, Cursors.SizeNESW, Cursors.SizeWE };

    // MARK: 工具条

    private int Button => Px(32);
    private int GapW => Px(9);
    private int Pad => Px(5);

    private Size BarSize => new(Items.Sum(i => i == Item.Gap ? GapW : Button) + Pad * 2, Button + Pad * 2);

    /// 工具条：选区下面靠右；下面放不下放上面；再不行放在选区里
    internal Rectangle BarRect()
    {
        var size = BarSize;
        var screen = ScreenOf(sel);
        int x = Math.Clamp(sel.Right - size.Width, screen.Left + Px(4), Math.Max(screen.Left + Px(4), screen.Right - size.Width - Px(4)));
        int below = sel.Bottom + Px(8), above = sel.Top - Px(8) - size.Height - (SubBarShown ? SubSize.Height + Px(6) : 0);
        int y;
        if (below + size.Height + (SubBarShown ? SubSize.Height + Px(6) : 0) <= screen.Bottom) y = below;
        else if (above >= screen.Top) y = sel.Top - Px(8) - size.Height;
        else y = sel.Bottom - size.Height - Px(8) - (SubBarShown ? SubSize.Height + Px(6) : 0);
        return new Rectangle(new Point(x, y), size);
    }

    internal bool BarAbove => BarRect().Bottom <= sel.Top;

    private bool SubBarShown => tool != ShotTool.None;
    private Size SubSize => new(Px(28) * 3 + (tool == ShotTool.Mosaic ? 0 : Px(8) + Px(26) * Colors.Length) + Pad * 2, Px(28) + Pad * 2);

    private Rectangle SubRect()
    {
        var bar = BarRect();
        var size = SubSize;
        int x = bar.Left;
        int y = BarAbove ? bar.Top - Px(6) - size.Height : bar.Bottom + Px(6);
        return new Rectangle(new Point(x, y), size);
    }

    internal List<(Item It, Rectangle R)> ItemRects()
    {
        var bar = BarRect();
        int x = bar.Left + Pad;
        var list = new List<(Item, Rectangle)>();
        foreach (var it in Items)
        {
            int w = it == Item.Gap ? GapW : Button;
            list.Add((it, new Rectangle(x, bar.Top + Pad, w, Button)));
            x += w;
        }
        return list;
    }

    private List<(int Size, int Color, Rectangle R)> SubRects()
    {
        var r = SubRect();
        var list = new List<(int, int, Rectangle)>();
        int x = r.Left + Pad;
        for (int i = 0; i < 3; i++) { list.Add((i, -1, new Rectangle(x, r.Top + Pad, Px(28), Px(28)))); x += Px(28); }
        if (tool != ShotTool.Mosaic)
        {
            x += Px(8);
            for (int i = 0; i < Colors.Length; i++) { list.Add((-1, i, new Rectangle(x + Px(2), r.Top + Pad + Px(3), Px(22), Px(22)))); x += Px(26); }
        }
        return list;
    }

    private static ShotTool ToolOf(Item it) => it switch
    {
        Item.Rect => ShotTool.Rect, Item.Oval => ShotTool.Oval, Item.Arrow => ShotTool.Arrow, Item.Pen => ShotTool.Pen,
        Item.Text => ShotTool.Text, Item.Mosaic => ShotTool.Mosaic, _ => ShotTool.None,
    };

    private static float[] Sizes(ShotTool t) => t switch
    {
        ShotTool.Text => new[] { 16f, 22f, 32f },
        ShotTool.Mosaic => new[] { 14f, 26f, 44f },
        _ => new[] { 2f, 4f, 7f },
    };

    private float CurrentSize => Sizes(tool)[sizeIndex.GetValueOrDefault(tool, 1)] * s;

    private static string Tip(Item it) => it switch
    {
        Item.Rect => L.T("矩形"), Item.Oval => L.T("椭圆"), Item.Arrow => L.T("箭头"), Item.Pen => L.T("画笔"),
        Item.Text => L.T("文字"), Item.Mosaic => L.T("马赛克"), Item.Undo => L.T("撤销 Ctrl+Z"), Item.Ocr => L.T("提取文字"),
        Item.Translate => L.T("翻译"), Item.Pin => L.T("钉在屏幕上"), Item.Save => L.T("保存 Ctrl+S"), Item.Cancel => L.T("取消 Esc"),
        Item.Done => L.T("完成：拷贝到剪贴板 Enter"), _ => "",
    };

    private void DrawToolbar(Graphics g)
    {
        if (drag == Drag.Create) return;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        var bar = BarRect();
        using (var path = Ui.Round(bar, Px(8)))
        using (var b = new SolidBrush(Color.FromArgb(250, 250, 250)))
        using (var pen = new Pen(Color.FromArgb(40, 0, 0, 0)))
        {
            g.FillPath(b, path);
            g.DrawPath(pen, path);
        }
        var rects = ItemRects();
        for (int i = 0; i < rects.Count; i++)
        {
            var (it, r) = rects[i];
            if (it == Item.Gap)
            {
                using var sep = new SolidBrush(Color.FromArgb(38, 0, 0, 0));
                g.FillRectangle(sep, r.X + r.Width / 2, r.Y + Px(7), Math.Max(1, Px(1)), r.Height - Px(14));
                continue;
            }
            bool selected = ToolOf(it) != ShotTool.None && ToolOf(it) == tool;
            if (selected || hoverItem == i)
            {
                using var path = Ui.Round(Rectangle.Inflate(r, -Px(1), -Px(1)), Px(6));
                using var b = new SolidBrush(selected ? Color.FromArgb(50, 52, 199, 89) : Color.FromArgb(16, 0, 0, 0));
                g.FillPath(b, path);
            }
            var tint = Color.FromArgb(41, 41, 41);
            if (selected || it == Item.Done) tint = Green;
            if (it == Item.Cancel) tint = Ui.Red;
            if (it == Item.Undo && marks.Count == 0) tint = Color.FromArgb(77, 41, 41, 41);
            DrawIcon(g, it, r, tint);
        }
        if (!SubBarShown) return;
        var sub = SubRect();
        using (var path = Ui.Round(sub, Px(8)))
        using (var b = new SolidBrush(Color.FromArgb(250, 250, 250)))
        using (var pen = new Pen(Color.FromArgb(40, 0, 0, 0)))
        {
            g.FillPath(b, path);
            g.DrawPath(pen, path);
        }
        int si = sizeIndex.GetValueOrDefault(tool, 1);
        foreach (var (size, color, r) in SubRects())
        {
            if (size >= 0)
            {
                float d = new[] { Px(5), Px(9), Px(14) }[size];
                using var b = new SolidBrush(size == si ? Green : Color.FromArgb(120, 0, 0, 0));
                g.FillEllipse(b, r.X + (r.Width - d) / 2, r.Y + (r.Height - d) / 2, d, d);
            }
            else
            {
                using var b = new SolidBrush(Colors[color]);
                g.FillRectangle(b, r);
                using var pen = new Pen(color == colorIndex ? Green : Color.FromArgb(60, 0, 0, 0), color == colorIndex ? Px(2.5f) : 1);
                g.DrawRectangle(pen, r);
            }
        }
    }

    private void DrawIcon(Graphics g, Item it, Rectangle r, Color c)
    {
        using var pen = new Pen(c, Math.Max(1.4f, 1.6f * s)) { LineJoin = LineJoin.Round, StartCap = LineCap.Round, EndCap = LineCap.Round };
        using var brush = new SolidBrush(c);
        float cx = r.X + r.Width / 2f, cy = r.Y + r.Height / 2f, u = s;
        switch (it)
        {
            case Item.Rect: g.DrawRectangle(pen, cx - 8 * u, cy - 6 * u, 16 * u, 12 * u); break;
            case Item.Oval: g.DrawEllipse(pen, cx - 8 * u, cy - 7 * u, 16 * u, 14 * u); break;
            case Item.Arrow:
            {
                using var p = ArrowPath(new PointF(cx - 7 * u, cy + 7 * u), new PointF(cx + 7 * u, cy - 7 * u), 1.6f * u);
                g.FillPath(brush, p);
                break;
            }
            case Item.Pen:
                g.DrawBezier(pen, cx - 8 * u, cy + 5 * u, cx - 3 * u, cy - 12 * u, cx + 2 * u, cy + 12 * u, cx + 8 * u, cy - 5 * u);
                break;
            case Item.Text:
            {
                using var f = new Font("Segoe UI", 12.5f * u, FontStyle.Bold, GraphicsUnit.Pixel);
                using var f2 = new Font("Segoe UI", 17f * u, FontStyle.Bold, GraphicsUnit.Pixel);
                var sf = new StringFormat { Alignment = StringAlignment.Center, LineAlignment = StringAlignment.Center };
                g.DrawString("A", f2, brush, new RectangleF(r.X, r.Y, r.Width, r.Height), sf);
                break;
            }
            case Item.Mosaic:
                for (int i = 0; i < 4; i++)
                    for (int j = 0; j < 4; j++)
                        if ((i + j) % 2 == 0) g.FillRectangle(brush, cx - 8 * u + i * 4 * u, cy - 8 * u + j * 4 * u, 4 * u, 4 * u);
                g.DrawRectangle(pen, cx - 8 * u, cy - 8 * u, 16 * u, 16 * u);
                break;
            case Item.Ocr:
            {
                float a = 8 * u, k = 4 * u;
                g.DrawLines(pen, new[] { new PointF(cx - a, cy - a + k), new PointF(cx - a, cy - a), new PointF(cx - a + k, cy - a) });
                g.DrawLines(pen, new[] { new PointF(cx + a - k, cy - a), new PointF(cx + a, cy - a), new PointF(cx + a, cy - a + k) });
                g.DrawLines(pen, new[] { new PointF(cx + a, cy + a - k), new PointF(cx + a, cy + a), new PointF(cx + a - k, cy + a) });
                g.DrawLines(pen, new[] { new PointF(cx - a + k, cy + a), new PointF(cx - a, cy + a), new PointF(cx - a, cy + a - k) });
                g.DrawLine(pen, cx - 4 * u, cy - 4 * u, cx + 4 * u, cy - 4 * u);
                g.DrawLine(pen, cx, cy - 4 * u, cx, cy + 5 * u);
                break;
            }
            case Item.Translate:
            {
                using var f = new Font(Ui.FontName, 15f * u, FontStyle.Bold, GraphicsUnit.Pixel);
                var sf = new StringFormat { Alignment = StringAlignment.Center, LineAlignment = StringAlignment.Center };
                g.TextRenderingHint = TextRenderingHint.AntiAliasGridFit;
                g.DrawString(L.T("译"), f, brush, new RectangleF(r.X, r.Y + u, r.Width, r.Height), sf);
                break;
            }
            default:
            {
                // Windows 自带的图标字体（Win10 / Win11 都有）
                string glyph = it switch { Item.Undo => "", Item.Pin => "", Item.Save => "", Item.Cancel => "", Item.Done => "", _ => "" };
                using var f = new Font("Segoe MDL2 Assets", (it == Item.Done ? 17f : 15f) * u, it == Item.Done ? FontStyle.Bold : FontStyle.Regular, GraphicsUnit.Pixel);
                var sf = new StringFormat { Alignment = StringAlignment.Center, LineAlignment = StringAlignment.Center };
                g.TextRenderingHint = TextRenderingHint.AntiAliasGridFit;
                g.DrawString(glyph, f, brush, new RectangleF(r.X, r.Y + u, r.Width, r.Height), sf);
                break;
            }
        }
    }

    // MARK: 鼠标

    protected override void OnMouseDown(MouseEventArgs e) { base.OnMouseDown(e); Down(e.Location, e.Button); }
    protected override void OnMouseMove(MouseEventArgs e) { base.OnMouseMove(e); MoveTo(e.Location, e.Button == MouseButtons.Left); }
    protected override void OnMouseUp(MouseEventArgs e) { base.OnMouseUp(e); if (e.Button == MouseButtons.Left) Up(e.Location); }
    protected override void OnMouseDoubleClick(MouseEventArgs e) { base.OnMouseDoubleClick(e); if (e.Button == MouseButtons.Left) DoubleAt(e.Location); }

    internal void Down(Point p, MouseButtons button)
    {
        if (button == MouseButtons.Right)
        {
            if (phase == Phase.Selected && marks.Count == 0 && textBox == null) Reselect();
            else Cancel();
            return;
        }
        if (button != MouseButtons.Left) return;
        if (phase == Phase.Selected)
        {
            var it = ItemRects().FirstOrDefault(x => x.It != Item.Gap && x.R.Contains(p));
            if (it.R.Width > 0) { Perform(it.It); return; }
            if (SubBarShown)
            {
                var sr = SubRects().FirstOrDefault(x => x.R.Contains(p));
                if (sr.R.Width > 0)
                {
                    if (sr.Size >= 0) sizeIndex[tool] = sr.Size; else colorIndex = sr.Color;
                    Invalidate(Rectangle.Inflate(SubRect(), 2, 2));
                    return;
                }
                if (SubRect().Contains(p)) return;
            }
            if (panel != null && panel.Bounds.Contains(p)) return;
            EndText(true);
            if (tool != ShotTool.None && sel.Contains(p))
            {
                if (tool == ShotTool.Text) { BeginText(p); return; }
                drawing = new ShotMark { Tool = tool, Color = Colors[colorIndex], Size = CurrentSize };
                drawing.Pts.Add(p);
                drag = Drag.Draw;
                down = p;
                return;
            }
            int h = tool == ShotTool.None ? HandleAt(p) : -1;
            if (h >= 0) { drag = Drag.Resize; handle = h; down = p; selAtDown = sel; return; }
            if (tool == ShotTool.None && sel.Contains(p)) { drag = Drag.Move; down = p; selAtDown = sel; return; }
            return;
        }
        drag = Drag.Create;
        down = p;
    }

    internal void MoveTo(Point p, bool pressed)
    {
        switch (drag)
        {
            case Drag.Create when pressed:
            {
                if (Math.Abs(p.X - down.X) + Math.Abs(p.Y - down.Y) < 4) return;
                var old = phase == Phase.Choosing ? hover : sel;
                phase = Phase.Selected;
                sel = Clamp(Rectangle.FromLTRB(Math.Min(down.X, p.X), Math.Min(down.Y, p.Y), Math.Max(down.X, p.X) + 1, Math.Max(down.Y, p.Y) + 1));
                hover = Rectangle.Empty;
                InvalidateAround(old);
                InvalidateAround(sel);
                return;
            }
            case Drag.Move when pressed:
            {
                var old = sel;
                var r = selAtDown;
                r.Offset(p.X - down.X, p.Y - down.Y);
                var screen = ScreenOf(selAtDown);
                r.X = Math.Clamp(r.X, screen.Left, Math.Max(screen.Left, screen.Right - r.Width));
                r.Y = Math.Clamp(r.Y, screen.Top, Math.Max(screen.Top, screen.Bottom - r.Height));
                sel = r;
                InvalidateAround(old); InvalidateAround(sel);
                return;
            }
            case Drag.Resize when pressed:
            {
                var old = sel;
                int l = selAtDown.Left, t = selAtDown.Top, rr = selAtDown.Right, b = selAtDown.Bottom;
                int dx = p.X - down.X, dy = p.Y - down.Y;
                if (handle is 0 or 6 or 7) l += dx;
                if (handle is 2 or 3 or 4) rr += dx;
                if (handle is 0 or 1 or 2) t += dy;
                if (handle is 4 or 5 or 6) b += dy;
                sel = Clamp(Rectangle.FromLTRB(Math.Min(l, rr - 1), Math.Min(t, b - 1), Math.Max(rr, l + 1), Math.Max(b, t + 1)));
                InvalidateAround(old); InvalidateAround(sel);
                return;
            }
            case Drag.Draw when pressed && drawing != null:
            {
                var q = new Point(Math.Clamp(p.X, sel.Left, sel.Right), Math.Clamp(p.Y, sel.Top, sel.Bottom));
                if (drawing.Tool is ShotTool.Pen or ShotTool.Mosaic) drawing.Pts.Add(q);
                else if (drawing.Pts.Count == 1) drawing.Pts.Add(q); else drawing.Pts[^1] = q;
                Invalidate(sel);
                return;
            }
        }
        if (phase == Phase.Choosing) { UpdateHover(p); return; }
        // 鼠标样子、工具条上的提示
        var items = ItemRects();
        int hi = items.FindIndex(x => x.It != Item.Gap && x.R.Contains(p));
        if (hi != hoverItem)
        {
            hoverItem = hi;
            Invalidate(Rectangle.Inflate(BarRect(), 2, 2));
            if (hi >= 0 && IsHandleCreated) tips.Show(Tip(items[hi].It), this, items[hi].R.Left, items[hi].R.Bottom + Px(6), 2500);
            else tips.Hide(this);
        }
        if (hi >= 0 || (SubBarShown && SubRect().Contains(p))) Cursor = Cursors.Hand;
        else if (tool == ShotTool.Text && sel.Contains(p)) Cursor = Cursors.IBeam;
        else if (tool != ShotTool.None) Cursor = sel.Contains(p) ? Cursors.Cross : Cursors.Default;
        else if (HandleAt(p) is var h && h >= 0) Cursor = HandleCursors[h];
        else Cursor = sel.Contains(p) ? Cursors.SizeAll : Cursors.Default;
    }

    internal void Up(Point p)
    {
        var was = drag;
        drag = Drag.None;
        switch (was)
        {
            case Drag.Create:
                if (phase == Phase.Choosing)
                {
                    // 点一下：选鼠标下的窗口（或整块屏）
                    UpdateHover(p);
                    if (hover.IsEmpty) return;
                    phase = Phase.Selected;
                    sel = Clamp(hover);
                    hover = Rectangle.Empty;
                }
                s = ScaleAt(ToScreen(sel).Location);
                Log.Write($"截图：选了 {sel.Width}×{sel.Height}");
                Invalidate();
                break;
            case Drag.Draw:
                if (drawing != null && drawing.Meaningful) marks.Add(drawing);
                drawing = null;
                Invalidate();
                break;
            case Drag.Move:
            case Drag.Resize:
                Invalidate();
                break;
        }
    }

    internal void DoubleAt(Point p)
    {
        if (phase == Phase.Selected && tool == ShotTool.None && sel.Contains(p)) Done();
    }

    private Rectangle Clamp(Rectangle r) => Rectangle.Intersect(r, new Rectangle(Point.Empty, shot.Size));   // 拍下的图 = 整个虚拟屏幕

    private void InvalidateAround(Rectangle r)
    {
        if (r.IsEmpty) return;
        int m = Px(60);
        var big = Rectangle.Inflate(r, m, m);
        // 尺寸标签在上面、工具条在下面（或上面）
        big = Rectangle.Union(big, Rectangle.Inflate(new Rectangle(r.X, r.Y - Px(40), r.Width, r.Height + Px(40) + BarSize.Height * 2 + Px(80)), m, m));
        big.Width = Math.Max(big.Width, BarSize.Width + m * 2);
        big.X = Math.Min(big.X, r.Right - BarSize.Width - m);
        Invalidate(big);
    }

    private void UpdateHover(Point p)
    {
        var h = windows.FirstOrDefault(r => r.Contains(p));
        h = Clamp(h);
        if (h == hover) return;
        var old = hover;
        hover = h;
        if (!old.IsEmpty) Invalidate(Rectangle.Inflate(old, Px(4), Px(4)));
        if (!hover.IsEmpty) Invalidate(Rectangle.Inflate(hover, Px(4), Px(4)));
    }

    private void Reselect()
    {
        phase = Phase.Choosing;
        sel = Rectangle.Empty;
        tool = ShotTool.None;
        ClosePanel();
        UpdateHover(PointToClientFast(Cursor.Position));
        Cursor = Cursors.Cross;
        Invalidate();
    }

    // MARK: 键

    protected override bool ProcessCmdKey(ref Message msg, Keys keyData)
    {
        if (textBox != null && textBox.Focused)
        {
            if (keyData == Keys.Escape) { EndText(false); return true; }
            if (keyData == Keys.Enter) { EndText(true); return true; }
            return base.ProcessCmdKey(ref msg, keyData);
        }
        if (panel != null && panel.ContainsFocus && keyData == (Keys.Control | Keys.C)) return base.ProcessCmdKey(ref msg, keyData);
        if (Key(keyData)) return true;
        return base.ProcessCmdKey(ref msg, keyData);
    }

    internal bool Key(Keys keyData)
    {
        switch (keyData)
        {
            case Keys.Escape: Cancel(); return true;
            case Keys.Enter: if (phase == Phase.Selected) Done(); return true;
            case Keys.Control | Keys.C: if (phase == Phase.Selected) Done(); return true;
            case Keys.Control | Keys.S: if (phase == Phase.Selected) Save(); return true;
            case Keys.Control | Keys.Z: Undo(); return true;
        }
        return false;
    }

    // MARK: 工具条上的事

    internal void Perform(Item it)
    {
        switch (it)
        {
            case Item.Rect: case Item.Oval: case Item.Arrow: case Item.Pen: case Item.Text: case Item.Mosaic:
                EndText(true);
                tool = tool == ToolOf(it) ? ShotTool.None : ToolOf(it);
                Invalidate();
                break;
            case Item.Undo: Undo(); break;
            case Item.Ocr: _ = ExtractText(false); break;
            case Item.Translate: _ = ExtractText(true); break;
            case Item.Pin: Pin(); break;
            case Item.Save: Save(); break;
            case Item.Cancel: Cancel(); break;
            case Item.Done: Done(); break;
        }
    }

    internal void Undo()
    {
        if (textBox != null) { EndText(false); return; }
        if (marks.Count == 0) return;
        marks.RemoveAt(marks.Count - 1);
        Invalidate();
    }

#if BUBBLE_TEST
    internal Rectangle? TestScreen;
    internal void SetScaleForTest(float v) { s = v; }
    internal void RenderForTest(Graphics g) => OnPaint(new PaintEventArgs(g, new Rectangle(Point.Empty, shot.Size)));
#endif
    internal ShotTool CurrentTool => tool;
    internal void Choose(ShotTool t) { tool = t; Invalidate(); }
    internal int MarkCount => marks.Count;
    internal Rectangle Selection => sel;
    internal Rectangle Hover => hover;
    internal bool Choosing => phase == Phase.Choosing;
    internal ResultPanel? Panel => panel;
    internal string? OcrText => ocrText;
    internal TextBox? TextInput => textBox;

    /// 合成：选区里的原图 + 标注（原分辨率）
    internal Bitmap Compose()
    {
        EndText(true);
        var img = new Bitmap(sel.Width, sel.Height, PixelFormat.Format32bppArgb);
        using var g = Graphics.FromImage(img);
        g.DrawImage(shot, new Rectangle(0, 0, sel.Width, sel.Height), sel, GraphicsUnit.Pixel);
        g.SmoothingMode = SmoothingMode.AntiAlias;
        DrawMarks(g, marks, new Point(-sel.X, -sel.Y));
        return img;
    }

    internal void Done()
    {
        if (phase != Phase.Selected) return;
        using var img = Compose();
        try { Screenshot.Copy(img); Log.Write($"截图：拷贝 {img.Width}×{img.Height}，{marks.Count} 处标注"); }
        catch (Exception e) { Log.Write($"截图：拷贝不了（{e.GetType().Name}）"); }
        Finish();
    }

    internal void Save()
    {
        if (phase != Phase.Selected) return;
        using var img = Compose();
        var at = ToScreen(sel).Location;
        try
        {
            var path = Screenshot.Save(img);
            Log.Write($"截图：保存 {img.Width}×{img.Height}");
            Finish();
            Screenshot.ShowSaved(path, at);
        }
        catch (Exception e) { Finish(); Screenshot.ShowSaveError(e, at); }
    }

    internal void Pin()
    {
        if (phase != Phase.Selected) return;
        var img = Compose();
        var at = ToScreen(sel).Location;
        Log.Write($"截图：钉住 {img.Width}×{img.Height}");
        Finish(restoreFocus: false);
        new PinForm(img, at).Show();
    }

    internal void Cancel()
    {
        Log.Write("截图：取消");
        Finish();
    }

    private void Finish(bool restoreFocus = true)
    {
        work?.Cancel();
        Close();
        if (restoreFocus && previous != IntPtr.Zero) Native.SetForegroundWindow(previous);
    }

    protected override void OnFormClosed(FormClosedEventArgs e)
    {
        base.OnFormClosed(e);
        tips.Dispose();
        shot.Dispose();
        dim.Dispose();
        pix?.Dispose();
    }

    // MARK: 文字工具

    private void BeginText(Point p)
    {
        EndText(true);
        float size = CurrentSize;
        textAt = p;
        textBox = new TextBox
        {
            BorderStyle = BorderStyle.FixedSingle,
            Font = new Font(Ui.FontName, size, GraphicsUnit.Pixel),
            ForeColor = Colors[colorIndex] == Color.White ? Color.Black : Colors[colorIndex],
            BackColor = Colors[colorIndex] == Color.White ? Color.FromArgb(90, 90, 90) : Color.White,
            Location = p,
            Width = Px(160),
            PlaceholderText = L.T("输入文字，回车完成"),
        };
        if (Colors[colorIndex] == Color.White) textBox.ForeColor = Color.White;
        textBox.TextChanged += (_, _) =>
        {
            if (textBox == null) return;
            var w = TextRenderer.MeasureText(textBox.Text + "  ", textBox.Font).Width;
            textBox.Width = Math.Clamp(w, Px(160), Math.Max(Px(160), sel.Right - textBox.Left));
        };
        Controls.Add(textBox);
        textBox.Focus();
    }

    internal void EndText(bool commit)
    {
        if (textBox == null) return;
        var tb = textBox;
        textBox = null;
        if (commit && tb.Text.Trim().Length > 0)
        {
            var m = new ShotMark { Tool = ShotTool.Text, Color = Colors[colorIndex], Size = tb.Font.Size, Text = tb.Text };
            m.Pts.Add(new PointF(textAt.X + 1, textAt.Y + 1));
            marks.Add(m);
        }
        Controls.Remove(tb);
        tb.Dispose();
        Focus();
        Invalidate(sel);
    }

    // MARK: 提取文字、翻译

    internal async Task ExtractText(bool translate)
    {
        if (phase != Phase.Selected) return;
        EndText(true);
        work?.Cancel();
        var cts = work = new CancellationTokenSource();
        var native = Language.Find(ImePrefs.MeaningLanguage) ?? Language.All[0];
        ShowPanel(translate ? L.F("译成{0}", native.Label) : L.T("提取文字"), L.T("正在识别…"), canTranslate: false);
        try
        {
            if (ocrText == null)
            {
                using var img = Compose();
                var modes = InputLanguages.All.Where(InputLanguages.IsOn).Select(m => m.Tag)
                    .OrderBy(t => t == ImePrefs.CurrentInputMode ? 0 : 1).ToList();
                var sw = System.Diagnostics.Stopwatch.StartNew();
                var copy = (Bitmap)img.Clone();
                ocrText = await Task.Run(() => { using (copy) return Ocr.Recognize(copy, modes); });
                Log.Write($"截图：认出 {ocrText.Length} 字，{sw.ElapsedMilliseconds} ms");
            }
            if (cts.IsCancellationRequested || IsDisposed) return;
            if (ocrText.Trim().Length == 0) { panel?.Show2(L.T("提取文字"), L.T("没认出文字"), false, null); return; }
            if (!translate) { panel?.Show2(L.T("提取文字"), ocrText, true, null); return; }
            panel?.Show2(L.F("译成{0}", native.Label), L.T("正在翻译…"), false, ocrText);
            var sw2 = System.Diagnostics.Stopwatch.StartNew();
            var result = await Translator.TranslateAsync(ocrText, native, null, cts.Token,
                partial => BeginInvoke(() => { if (!cts.IsCancellationRequested && partial.Length > 0) panel?.SetText(partial); }));
            if (cts.IsCancellationRequested || IsDisposed) return;
            Log.Write($"截图：翻译 {ocrText.Length} → {result.Length} 字，{sw2.ElapsedMilliseconds} ms");
            panel?.Show2(L.F("译成{0}", native.Label), result, false, ocrText);
        }
        catch (Exception e) when (!cts.IsCancellationRequested && !IsDisposed)
        {
            Log.Write($"截图：{(translate ? "翻译" : "认字")}没成（{e.GetType().Name}）");
            panel?.Show2(translate ? L.T("翻译不了") : L.T("提取文字"), e is TranslateException ? e.Message : L.T("没认出文字") + "\n" + e.Message, false, null);
        }
        catch { }
    }

    private void ShowPanel(string title, string text, bool canTranslate)
    {
        if (panel == null)
        {
            panel = new ResultPanel(s);
            panel.TranslateClicked += () => _ = ExtractText(true);
            panel.CloseClicked += ClosePanel;
            Controls.Add(panel);
        }
        panel.Show2(title, text, canTranslate, null);
        PlacePanel();
    }

    /// 结果面板放在选区右边；右边放不下放左边；都不行放在选区里
    private void PlacePanel()
    {
        if (panel == null) return;
        var screen = ScreenOf(sel);
        var size = panel.Size;
        int x = sel.Right + Px(10);
        if (x + size.Width > screen.Right) x = sel.Left - Px(10) - size.Width;
        if (x < screen.Left) x = Math.Max(screen.Left + Px(4), sel.Right - size.Width - Px(8));
        int y = Math.Clamp(sel.Top, screen.Top + Px(4), Math.Max(screen.Top + Px(4), screen.Bottom - size.Height - Px(4)));
        panel.Location = new Point(x, y);
        panel.BringToFront();
    }

    private void ClosePanel()
    {
        work?.Cancel();
        if (panel == null) return;
        Controls.Remove(panel);
        panel.Dispose();
        panel = null;
        Invalidate();
    }
}

/// 截图旁边的结果面板：认出的字、译文（能选字、拷贝；翻译时能看原文）
internal sealed class ResultPanel : Panel
{
    private readonly Label title = new() { AutoSize = false, Font = Ui.Bold(9.5f), ForeColor = Ui.Text, UseMnemonic = false };
    private readonly TextBox box = new() { Multiline = true, ReadOnly = true, ScrollBars = ScrollBars.Vertical, BorderStyle = BorderStyle.None, BackColor = Color.White, Font = Ui.Body() };
    private readonly LinkLabel copy = new() { AutoSize = true, LinkColor = Ui.Accent, ActiveLinkColor = Ui.Accent };
    private readonly LinkLabel translate = new() { AutoSize = true, LinkColor = Ui.Accent, ActiveLinkColor = Ui.Accent };
    private readonly LinkLabel original = new() { AutoSize = true, LinkColor = Ui.Accent, ActiveLinkColor = Ui.Accent };
    private readonly LinkLabel close = new() { AutoSize = true, LinkColor = Ui.Secondary, ActiveLinkColor = Ui.Secondary };
    private string? source, result;
    private bool showingSource;
    public event Action? TranslateClicked, CloseClicked;

    public ResultPanel(float s)
    {
        int P(float v) => (int)Math.Round(v * s);
        Size = new Size(P(320), P(230));
        BackColor = Color.White;
        BorderStyle = BorderStyle.FixedSingle;
        title.SetBounds(P(10), P(8), P(300), P(22));
        box.SetBounds(P(10), P(34), P(300), P(156));
        copy.Text = L.T("拷贝");
        translate.Text = L.T("翻译");
        original.Text = L.T("原文");
        close.Text = L.T("关闭");
        copy.Location = new Point(P(10), P(200));
        translate.Location = new Point(P(70), P(200));
        original.Location = new Point(P(70), P(200));
        close.Location = new Point(P(270), P(200));
        copy.LinkClicked += (_, _) =>
        {
            var t = box.SelectionLength > 0 ? box.SelectedText : box.Text;
            if (t.Length == 0) return;
            try { Clipboard.SetText(t); copy.Text = L.T("已拷贝"); } catch { }
        };
        translate.LinkClicked += (_, _) => TranslateClicked?.Invoke();
        original.LinkClicked += (_, _) =>
        {
            showingSource = !showingSource;
            box.Text = (showingSource ? source : result)?.Replace("\n", "\r\n") ?? "";
            original.Text = showingSource ? L.T("译文") : L.T("原文");
        };
        close.LinkClicked += (_, _) => CloseClicked?.Invoke();
        Controls.AddRange(new Control[] { title, box, copy, translate, original, close });
    }

    public string Title => title.Text;
    public string Body => box.Text.Replace("\r\n", "\n");

    /// canTranslate：认字结果旁边出「翻译」；sourceText：译文时能切到「原文」
    public void Show2(string heading, string text, bool canTranslate, string? sourceText)
    {
        title.Text = heading;
        box.Text = text.Replace("\n", "\r\n");
        copy.Text = L.T("拷贝");
        translate.Visible = canTranslate;
        source = sourceText;
        result = text;
        showingSource = false;
        original.Text = L.T("原文");
        original.Visible = sourceText != null;
    }

    public void SetText(string text) { box.Text = text.Replace("\n", "\r\n"); result = text; }
}
