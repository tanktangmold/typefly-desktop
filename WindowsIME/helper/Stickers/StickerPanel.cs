using System.Diagnostics;
using System.Drawing.Drawing2D;

namespace Typefly;

/// 表情包面板（和 Mac 的 StickerPanel 一样）：光标下面，两排，每排 5 张；不抢焦点，可以点。
/// 全部自己画：标题、状态 / 出错、表情格子（带 1–9、0 编号，选中的有底色）、最下面的按键说明。
/// 动图在格子里会动。右上角「AI 画一张」（Mac 上是 ⇧Tab）。
internal sealed class StickerPanel : Form
{
    internal sealed record Cell(Bitmap[] Frames, int[] DelaysMs);

    private const int CellSize = 92, Gap = 8, Pad = 12, Cols = 5;

    private List<Cell> cells = new();
    private int highlight;
    private string title = "", hint = "";
    private string? status;
    private bool isError, canDraw;
    private Rectangle caret;
    private Action<int>? onPick;
    private Action? onDraw;

    private readonly System.Windows.Forms.Timer timer = new() { Interval = 30 };
    private readonly Stopwatch clock = Stopwatch.StartNew();
    private int[] shown = Array.Empty<int>();

    // 布局（设备像素）
    private Rectangle titleRect, statusRect, hintRect, drawRect;
    private Rectangle[] cellRects = Array.Empty<Rectangle>();

    private static readonly Color Purple = Color.FromArgb(175, 82, 222);
    private static readonly Color Label = Color.FromArgb(28, 28, 30);
    private static readonly Color Secondary = Color.FromArgb(110, 110, 118);
    private static readonly Color Red = Color.FromArgb(215, 38, 38);
    private static readonly Color Border = Color.FromArgb(210, 210, 214);

    public StickerPanel()
    {
        FormBorderStyle = FormBorderStyle.None;
        ShowInTaskbar = false;
        TopMost = true;
        StartPosition = FormStartPosition.Manual;
        BackColor = Color.White;
        DoubleBuffered = true;
        AutoScaleMode = AutoScaleMode.None;
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.UserPaint, true);
        timer.Tick += (_, _) => Animate();
    }

    protected override bool ShowWithoutActivation => true;

    protected override CreateParams CreateParams
    {
        get
        {
            var cp = base.CreateParams;
            cp.ExStyle |= Native.WS_EX_NOACTIVATE | Native.WS_EX_TOOLWINDOW | Native.WS_EX_TOPMOST;
            cp.ClassStyle |= 0x20000; // CS_DROPSHADOW
            return cp;
        }
    }

    protected override void OnHandleCreated(EventArgs e)
    {
        base.OnHandleCreated(e);
        Native.RoundCorners(Handle);
    }

    /// 点面板也不激活它：打字的程序一直保持焦点
    protected override void WndProc(ref Message m)
    {
        const int WM_MOUSEACTIVATE = 0x21, MA_NOACTIVATE = 3;
        if (m.Msg == WM_MOUSEACTIVATE) { m.Result = (IntPtr)MA_NOACTIVATE; return; }
        base.WndProc(ref m);
    }

    public void Present(List<Cell> items, int highlight, string title, string? status, bool isError, string hint,
        bool canDraw, Rectangle caret, Action<int> onPick, Action onDraw)
    {
        cells = items;
        this.highlight = highlight;
        this.title = title;
        this.status = status;
        this.isError = isError;
        this.hint = hint;
        this.canDraw = canDraw;
        this.caret = Caret.OrMouse(caret);
        this.onPick = onPick;
        this.onDraw = onDraw;
        if (shown.Length != cells.Count) shown = new int[cells.Count];
        LayoutAndPlace();
        if (!Visible) Show();
        Invalidate();
        bool animated = cells.Any(c => c.Frames.Length > 1);
        if (animated && !timer.Enabled) timer.Start();
        if (!animated) timer.Stop();
    }

    public void HideNow()
    {
        timer.Stop();
        cells = new();
        shown = Array.Empty<int>();
        onPick = null;
        onDraw = null;
        Hide();
    }

    protected override void OnDpiChanged(DpiChangedEventArgs e)
    {
        base.OnDpiChanged(e);
        if (Visible) { LayoutAndPlace(); Invalidate(); }
    }

    // MARK: 布局

    private int S(float v) => (int)Math.Round(v * DeviceDpi / 96f);

    private Font TitleFont => new("Microsoft YaHei UI", S(12), FontStyle.Bold, GraphicsUnit.Pixel);
    private Font StatusFont => new("Microsoft YaHei UI", S(13), FontStyle.Regular, GraphicsUnit.Pixel);
    private Font SmallFont => new("Microsoft YaHei UI", S(11), FontStyle.Regular, GraphicsUnit.Pixel);
    private Font NumberFont => new("Microsoft YaHei UI", S(11), FontStyle.Bold, GraphicsUnit.Pixel);

    private string DrawLabel => L.T("AI 画一张");

    private void LayoutAndPlace()
    {
        int rows = cells.Count == 0 ? 0 : (cells.Count + Cols - 1) / Cols;
        int width = S(Pad * 2 + Cols * CellSize + (Cols - 1) * Gap);
        int inner = width - S(Pad * 2);
        int statusH = 0;
        if (status != null)
        {
            using var f = StatusFont;
            statusH = TextRenderer.MeasureText(status, f, new Size(inner, int.MaxValue),
                TextFormatFlags.WordBreak | TextFormatFlags.NoPadding).Height + S(6);
        }
        int gridH = rows == 0 ? 0 : rows * S(CellSize + 16) + (rows - 1) * S(Gap);
        int height = S(Pad + 18) + statusH + gridH + (rows == 0 ? 0 : S(8)) + S(16 + Pad);

        int drawW = 0;
        if (canDraw)
        {
            using var f = TitleFont;
            drawW = TextRenderer.MeasureText(DrawLabel, f, Size.Empty, TextFormatFlags.NoPadding).Width + S(12);
        }
        titleRect = new Rectangle(S(Pad), S(Pad), inner - (drawW > 0 ? drawW + S(8) : 0), S(16));
        drawRect = drawW > 0 ? new Rectangle(width - S(Pad) - drawW, S(Pad) - S(3), drawW, S(22)) : Rectangle.Empty;
        int y = S(Pad + 20);
        statusRect = status != null ? new Rectangle(S(Pad), y + S(4), inner, statusH - S(4)) : Rectangle.Empty;
        int gridTop = y + S(4) + statusH;
        cellRects = new Rectangle[cells.Count];
        for (int i = 0; i < cells.Count; i++)
        {
            int r = i / Cols, c = i % Cols;
            cellRects[i] = new Rectangle(S(Pad) + c * S(CellSize + Gap), gridTop + r * S(CellSize + 16 + Gap), S(CellSize), S(CellSize + 16));
        }
        hintRect = new Rectangle(S(Pad), height - S(Pad) - S(12), inner, S(14));

        // 放在光标下面；下面放不下就放上面
        var screen = Screen.FromRectangle(caret).WorkingArea;
        int x = caret.Left, top = caret.Bottom + S(6);
        if (top + height > screen.Bottom) top = caret.Top - S(6) - height;
        x = Math.Max(screen.Left + S(4), Math.Min(x, screen.Right - width - S(4)));
        top = Math.Max(screen.Top, top);
        SetBounds(x, top, width, height);
    }

    // MARK: 画

    protected override void OnPaint(PaintEventArgs e)
    {
        var g = e.Graphics;
        g.Clear(Color.White);
        using (var pen = new Pen(Border)) g.DrawRectangle(pen, 0, 0, Width - 1, Height - 1);
        const TextFormatFlags line = TextFormatFlags.NoPadding | TextFormatFlags.EndEllipsis | TextFormatFlags.SingleLine
                                     | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPrefix;
        using (var f = TitleFont) TextRenderer.DrawText(g, title, f, titleRect, Purple, line);
        if (canDraw && !drawRect.IsEmpty)
        {
            g.SmoothingMode = SmoothingMode.AntiAlias;
            using (var path = Rounded(drawRect, S(6)))
            using (var b = new SolidBrush(Color.FromArgb(28, Purple))) g.FillPath(b, path);
            using var f = TitleFont;
            TextRenderer.DrawText(g, DrawLabel, f, drawRect, Purple,
                TextFormatFlags.NoPadding | TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter | TextFormatFlags.NoPrefix);
        }
        if (status != null)
            using (var f = StatusFont)
                TextRenderer.DrawText(g, status, f, statusRect, isError ? Red : Label,
                    TextFormatFlags.WordBreak | TextFormatFlags.NoPadding | TextFormatFlags.NoPrefix);

        g.SmoothingMode = SmoothingMode.AntiAlias;
        g.InterpolationMode = InterpolationMode.HighQualityBicubic;
        g.PixelOffsetMode = PixelOffsetMode.HighQuality;
        using var numberFont = NumberFont;
        for (int i = 0; i < cells.Count && i < cellRects.Length; i++)
        {
            var r = cellRects[i];
            bool selected = i == highlight;
            if (selected)
            {
                using var path = Rounded(r, S(10));
                using var b = new SolidBrush(Color.FromArgb(64, SystemColors.Highlight));
                g.FillPath(b, path);
            }
            var cell = cells[i];
            int frame = i < shown.Length ? Math.Min(shown[i], cell.Frames.Length - 1) : 0;
            if (cell.Frames.Length > 0)
            {
                var img = cell.Frames[Math.Max(0, frame)];
                var box = new Rectangle(r.X + S(4), r.Y + S(4), r.Width - S(8), r.Height - S(22));
                float k = Math.Min((float)box.Width / img.Width, (float)box.Height / img.Height);
                float w = img.Width * k, h = img.Height * k;
                g.DrawImage(img, box.X + (box.Width - w) / 2, box.Y + (box.Height - h) / 2, w, h);
            }
            if (i < 10)
            {
                var number = i == 9 ? "0" : (i + 1).ToString();
                var nr = new Rectangle(r.X, r.Bottom - S(16), r.Width, S(14));
                TextRenderer.DrawText(g, number, numberFont, nr, selected ? SystemColors.Highlight : Secondary,
                    TextFormatFlags.NoPadding | TextFormatFlags.HorizontalCenter | TextFormatFlags.VerticalCenter);
            }
        }
        using (var f = SmallFont) TextRenderer.DrawText(g, hint, f, hintRect, Secondary, line);
    }

    private static GraphicsPath Rounded(Rectangle r, int radius)
    {
        var p = new GraphicsPath();
        int d = radius * 2;
        p.AddArc(r.X, r.Y, d, d, 180, 90);
        p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
        p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
        p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
        p.CloseFigure();
        return p;
    }

    /// 动图：按各自的帧时长换帧，变了才重画那一格
    private void Animate()
    {
        long now = clock.ElapsedMilliseconds;
        for (int i = 0; i < cells.Count && i < shown.Length && i < cellRects.Length; i++)
        {
            var c = cells[i];
            if (c.Frames.Length < 2) continue;
            int total = c.DelaysMs.Sum();
            if (total <= 0) continue;
            long t = now % total;
            int f = 0;
            while (f < c.DelaysMs.Length - 1 && t >= c.DelaysMs[f]) { t -= c.DelaysMs[f]; f++; }
            if (f != shown[i]) { shown[i] = f; Invalidate(cellRects[i]); }
        }
    }

    // MARK: 鼠标

    protected override void OnMouseMove(MouseEventArgs e)
    {
        base.OnMouseMove(e);
        bool hot = (canDraw && drawRect.Contains(e.Location)) || cellRects.Any(r => r.Contains(e.Location));
        Cursor = hot ? Cursors.Hand : Cursors.Default;
    }

    protected override void OnMouseDown(MouseEventArgs e)
    {
        base.OnMouseDown(e);
        if (e.Button != MouseButtons.Left) return;
        if (canDraw && drawRect.Contains(e.Location)) { onDraw?.Invoke(); return; }
        for (int i = 0; i < cellRects.Length; i++)
            if (cellRects[i].Contains(e.Location)) { onPick?.Invoke(i); return; }
    }

    protected override void Dispose(bool disposing)
    {
        if (disposing) timer.Dispose();
        base.Dispose(disposing);
    }
}
