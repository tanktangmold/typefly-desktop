namespace Typefly;

/// 0.9.0 按住说话的小条：光标旁，不抢焦点。听的时候 Typefly 图标 + 跟着音量跳的波浪 +「正在听 · 中文」「松开结束 · Esc 取消」；
/// 松开后「正在识别…」「正在整理…」（波浪换成慢慢走的点）；出错、没听到时一句话，几秒后自己收起
internal sealed class VoiceBar : Form
{
    private static VoiceBar? bar;
    private const int Bars = 18;
    private readonly float[] levels = new float[Bars];
    private readonly System.Windows.Forms.Timer tick = new() { Interval = 33 };
    private Func<float>? level;
    private string heading = "", hint = "";
    private bool working;
    private int phase;
    private long hideAt;
    private readonly Bitmap? icon;
    private readonly Font headFont = new(Ui.FontName, 9.75f, FontStyle.Bold), hintFont = Ui.Small();

    private VoiceBar()
    {
        FormBorderStyle = FormBorderStyle.None;
        ShowInTaskbar = false;
        StartPosition = FormStartPosition.Manual;
        BackColor = Color.White;
        DoubleBuffered = true;
        AutoScaleMode = AutoScaleMode.Dpi;
        try
        {
            using var s = typeof(VoiceBar).Assembly.GetManifestResourceStream("Typefly.ico");
            if (s != null) icon = new Icon(s, 64, 64).ToBitmap();
        }
        catch { }
        tick.Tick += (_, _) => Step();
    }

    protected override bool ShowWithoutActivation => true;

    protected override CreateParams CreateParams
    {
        get
        {
            var cp = base.CreateParams;
            cp.ExStyle |= Native.WS_EX_NOACTIVATE | Native.WS_EX_TOOLWINDOW | Native.WS_EX_TOPMOST;
            cp.ClassStyle |= 0x20000;   // CS_DROPSHADOW
            return cp;
        }
    }

    protected override void OnHandleCreated(EventArgs e)
    {
        base.OnHandleCreated(e);
        Native.RoundCorners(Handle);
    }

    private static VoiceBar Get() => bar is { IsDisposed: false } ? bar : bar = new VoiceBar();

    public static void Listen(string heading, string hint, Rectangle caret, Func<float> level)
    {
        var b = Get();
        b.level = level;
        b.working = false;
        Array.Clear(b.levels);
        b.Present(heading, hint, caret, 0);
    }

    /// 识别、整理中（位置不动）
    public static void Working(string heading)
    {
        var b = Get();
        b.level = null;
        b.working = true;
        b.heading = heading;
        b.hint = L.T("Esc 取消");
        b.Invalidate();
    }

#if BUBBLE_TEST
    public static string? LastMessage;
#endif
    public static void Message(string heading, string hint, Rectangle caret, double seconds)
    {
#if BUBBLE_TEST
        LastMessage = heading + " | " + hint;
#endif
        var b = Get();
        b.level = null;
        b.working = false;
        Array.Clear(b.levels);
        b.Present(heading, hint, caret, seconds);
    }

    public static new void Hide()
    {
        if (bar is not { IsDisposed: false }) return;
        bar.tick.Stop();
        bar.level = null;
        ((Form)bar).Hide();
    }

    private void Present(string heading, string hint, Rectangle caret, double seconds)
    {
        this.heading = heading;
        this.hint = hint;
        hideAt = seconds > 0 ? Environment.TickCount64 + (long)(seconds * 1000) : 0;
        int pad = LogicalToDeviceUnits(12), iconSize = LogicalToDeviceUnits(22), waveW = LogicalToDeviceUnits(Bars * 4);
        int textW = Math.Max(TextRenderer.MeasureText(heading, headFont).Width, hint.Length == 0 ? 0 : TextRenderer.MeasureText(hint, hintFont).Width);
        int w = pad + iconSize + LogicalToDeviceUnits(10) + waveW + LogicalToDeviceUnits(12) + textW + pad;
        int h = LogicalToDeviceUnits(hint.Length == 0 ? 40 : 50);
        Size = new Size(w, h);
        Location = Place(caret, Size);
        if (!Visible) Show();
        tick.Start();
        Invalidate();
    }

    /// 光标下面（下面放不下放上面）；读不到光标就放在前台窗口下方正中
    private static Point Place(Rectangle caret, Size size)
    {
        if (caret == Rectangle.Empty)
        {
            var fg = NativeMethods.GetForegroundWindow();
            var area = Screen.FromHandle(fg).WorkingArea;
            return new Point(area.Left + (area.Width - size.Width) / 2, area.Bottom - size.Height - 80);
        }
        var screen = Screen.FromRectangle(caret).WorkingArea;
        int x = Math.Clamp(caret.Left, screen.Left + 4, screen.Right - size.Width - 4);
        int y = caret.Bottom + 8;
        if (y + size.Height > screen.Bottom) y = caret.Top - size.Height - 8;
        return new Point(x, Math.Max(screen.Top + 4, y));
    }

    private void Step()
    {
        if (hideAt > 0 && Environment.TickCount64 > hideAt) { Hide(); return; }
        phase++;
        if (level != null)
        {
            Array.Copy(levels, 1, levels, 0, Bars - 1);
            float v = level();
            levels[Bars - 1] = (float)Math.Min(1, Math.Sqrt(v) * 1.2);   // 小声也看得见
        }
        Invalidate();
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        var g = e.Graphics;
        g.SmoothingMode = System.Drawing.Drawing2D.SmoothingMode.AntiAlias;
        using (var pen = new Pen(Color.FromArgb(210, 210, 214))) g.DrawRectangle(pen, 0, 0, Width - 1, Height - 1);
        int pad = LogicalToDeviceUnits(12), iconSize = LogicalToDeviceUnits(22);
        int cy = Height / 2;
        if (icon != null) g.DrawImage(icon, pad, cy - iconSize / 2, iconSize, iconSize);
        int x0 = pad + iconSize + LogicalToDeviceUnits(10);
        int step = LogicalToDeviceUnits(4), barW = Math.Max(2, LogicalToDeviceUnits(2)), maxH = Height - LogicalToDeviceUnits(18);
        using (var brush = new SolidBrush(Ui.Accent))
        using (var dim = new SolidBrush(Color.FromArgb(70, Ui.Accent)))
        {
            for (int i = 0; i < Bars; i++)
            {
                float v;
                if (working) v = 0.18f + 0.5f * (float)Math.Max(0, Math.Sin((phase * 0.25) - i * 0.45));   // 识别中：慢慢走
                else if (level != null) v = Math.Max(0.08f, levels[i]);
                else v = 0.08f;
                int h = Math.Max(barW, (int)(maxH * v));
                var r = new Rectangle(x0 + i * step, cy - h / 2, barW, h);
                g.FillRectangle(level != null || working ? brush : dim, r);
            }
        }
        int tx = x0 + Bars * step + LogicalToDeviceUnits(12);
        if (hint.Length == 0)
            TextRenderer.DrawText(g, heading, headFont, new Point(tx, cy - headFont.Height / 2), Ui.Text, TextFormatFlags.NoPrefix);
        else
        {
            TextRenderer.DrawText(g, heading, headFont, new Point(tx, cy - headFont.Height), Ui.Text, TextFormatFlags.NoPrefix);
            TextRenderer.DrawText(g, hint, hintFont, new Point(tx, cy + LogicalToDeviceUnits(1)), Ui.Secondary, TextFormatFlags.NoPrefix);
        }
    }

#if BUBBLE_TEST
    /// 测试用：画三种样子存成图（听、整理、提示），不碰麦克风
    public static void Snapshot(string dir)
    {
        Directory.CreateDirectory(dir);
        var at = new Rectangle(200, 200, 2, 20);
        float t = 0;
        Listen(L.F("正在听 · {0}", "中文"), L.T("松开结束 · Esc 取消"), at, () => { t += 0.37f; return (float)(0.15 + 0.12 * Math.Sin(t) + 0.1 * Math.Sin(t * 2.3)) ; });
        for (int i = 0; i < Bars + 4; i++) bar!.Step();
        Save(Path.Combine(dir, "voice-listen.png"));
        Working(L.T("正在整理…"));
        bar!.Step();
        Save(Path.Combine(dir, "voice-working.png"));
        Message(L.T("先在设置里下载语音模型"), L.T("设置 › 语音输入 › 下载语音模型"), at, 3);
        Save(Path.Combine(dir, "voice-message.png"));
        Hide();
    }

    private static void Save(string file)
    {
        using var bmp = new Bitmap(bar!.Width, bar.Height);
        bar.DrawToBitmap(bmp, new Rectangle(Point.Empty, bar.Size));
        bmp.Save(file);
    }
#endif
}
