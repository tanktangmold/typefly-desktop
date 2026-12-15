using System.Drawing.Drawing2D;
using System.Drawing.Text;

namespace Typefly;

/// 设置面板用的几样控件，照 macOS / iOS 设置的样子画：浅灰底、白色圆角分组、细分隔线、开关、分段选择、点开的菜单
internal static class Ui
{
    public static readonly Color Page = Color.FromArgb(242, 242, 247);
    public static readonly Color Card = Color.White;
    public static readonly Color Text = Color.FromArgb(28, 28, 30);
    public static readonly Color Secondary = Color.FromArgb(138, 138, 142);
    public static readonly Color Separator = Color.FromArgb(226, 226, 230);
    public static readonly Color Accent = Color.FromArgb(0, 122, 255);
    public static readonly Color Green = Color.FromArgb(52, 199, 89);
    public static readonly Color Red = Color.FromArgb(255, 59, 48);
    public static readonly Color Fill = Color.FromArgb(118, 118, 128, 30);

#if BUBBLE_TEST
    /// 设置面板闪的测试（--settings-flicker-test）：建了几行、画了几次、整页排了几遍
    public static int Created, Paints, StackLayouts;
#endif

    [System.Runtime.InteropServices.DllImport("user32.dll")]
    private static extern IntPtr SendMessage(IntPtr h, int msg, IntPtr w, IntPtr l);
    [System.Runtime.InteropServices.DllImport("user32.dll")]
    private static extern bool RedrawWindow(IntPtr h, IntPtr rect, IntPtr rgn, uint flags);

    /// 0.9.1：一大块内容重排时先不画，排好后一次画出来（不再一行一行闪）
    public static IDisposable Freeze(Control c)
    {
        if (!c.IsHandleCreated || frozen.Contains(c)) return new Nothing();
        frozen.Add(c);
        SendMessage(c.Handle, 0x000B, IntPtr.Zero, IntPtr.Zero);   // WM_SETREDRAW 关
        return new Thaw(c);
    }

    private static readonly HashSet<Control> frozen = new();
    private sealed class Nothing : IDisposable { public void Dispose() { } }
    private sealed class Thaw : IDisposable
    {
        private Control? c;
        public Thaw(Control c) => this.c = c;
        public void Dispose()
        {
            if (c == null) return;
            frozen.Remove(c);
            if (c.IsHandleCreated && !c.IsDisposed)
            {
                SendMessage(c.Handle, 0x000B, (IntPtr)1, IntPtr.Zero);   // WM_SETREDRAW 开
                RedrawWindow(c.Handle, IntPtr.Zero, IntPtr.Zero, 0x0001 | 0x0004 | 0x0080 | 0x0400);   // INVALIDATE | ERASE | ALLCHILDREN | FRAME
            }
            c = null;
        }
    }

    public const string FontName = "Microsoft YaHei UI";
    public static Font Body(float scale = 1f) => new(FontName, 9.75f * scale);
    public static Font Small() => new(FontName, 8.25f);
    public static Font Bold(float size) => new(FontName, size, FontStyle.Bold);

    public static GraphicsPath Round(RectangleF r, float radius)
    {
        var p = new GraphicsPath();
        float d = radius * 2;
        if (d <= 0) { p.AddRectangle(r); return p; }
        p.AddArc(r.X, r.Y, d, d, 180, 90);
        p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
        p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
        p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
        p.CloseFigure();
        return p;
    }

    public static void Smooth(Graphics g)
    {
        g.SmoothingMode = SmoothingMode.AntiAlias;
        g.TextRenderingHint = TextRenderingHint.ClearTypeGridFit;
        g.PixelOffsetMode = PixelOffsetMode.HighQuality;
    }

    /// 96 dpi 下的长度换成这个控件现在的像素
    public static int Px(this Control c, float v) => (int)Math.Round(v * c.DeviceDpi / 96f);

    /// 现在开着几个弹出菜单（开着菜单时点菜单不算「点了面板外面」）
    public static int OpenMenus;

    /// 苹果式的弹出菜单（点一行，在它下面弹出可选项）
    public static ContextMenuStrip Menu()
    {
        var m = new ContextMenuStrip { ShowImageMargin = false, ShowCheckMargin = true, Font = Body(), RenderMode = ToolStripRenderMode.Professional };
        m.Renderer = new MenuRenderer();
        m.Opened += (_, _) => OpenMenus++;
        m.Closed += (_, _) => OpenMenus = Math.Max(0, OpenMenus - 1);
        return m;
    }

    private sealed class MenuRenderer : ToolStripProfessionalRenderer
    {
        public MenuRenderer() : base(new MenuColors()) { RoundedEdges = true; }
    }

    private sealed class MenuColors : ProfessionalColorTable
    {
        public override Color MenuItemSelected => Color.FromArgb(230, 240, 255);
        public override Color MenuItemBorder => Color.FromArgb(230, 240, 255);
        public override Color MenuBorder => Color.FromArgb(210, 210, 214);
        public override Color ToolStripDropDownBackground => Color.White;
        public override Color ImageMarginGradientBegin => Color.White;
        public override Color ImageMarginGradientMiddle => Color.White;
        public override Color ImageMarginGradientEnd => Color.White;
        public override Color CheckBackground => Color.White;
        public override Color CheckSelectedBackground => Color.FromArgb(230, 240, 255);
        public override Color CheckPressedBackground => Color.FromArgb(230, 240, 255);
    }
}

/// 白色圆角的一组：里面一行一行往下排，行之间画细线（左边留空，和 iOS 一样）
internal sealed class Card : Control
{
    private readonly List<Control> rows = new();

    public Card()
    {
#if BUBBLE_TEST
        Ui.Created++;
#endif
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.UserPaint | ControlStyles.ResizeRedraw, true);
        BackColor = Ui.Page;
    }

    public T Add<T>(T row) where T : Control
    {
        rows.Add(row);
        row.BackColor = Ui.Card;
        Controls.Add(row);
        row.VisibleChanged += RowVisibleChanged;
        row.SizeChanged += RowSizeChanged;
        Relayout();
        return row;
    }

    private void RowVisibleChanged(object? sender, EventArgs e) => Relayout();
    private void RowSizeChanged(object? sender, EventArgs e) { if (!laying) Relayout(); }

    /// keep 里的行只拿下来、不销毁（之后还要再放回去的行）
    public void Clear(params Control[] keep)
    {
        foreach (var r in rows)
        {
            Controls.Remove(r);
            r.VisibleChanged -= RowVisibleChanged;
            r.SizeChanged -= RowSizeChanged;
            if (Array.IndexOf(keep, r) < 0) r.Dispose();
        }
        rows.Clear();
        Relayout();
    }

    /// 0.9.1（用户：改快捷键时设置页一闪一闪）：一次加很多行时先别排，最后排一遍、整页只跟着排一遍
    /// 原来每加一行就整页重排一次（改一个键要排 133 遍）
    private int batch;
    public IDisposable Batch()
    {
        batch++;
        SuspendLayout();
        return new Done(() => { batch--; ResumeLayout(false); if (batch == 0) Relayout(); });
    }

    private sealed class Done : IDisposable
    {
        private Action? a;
        public Done(Action a) => this.a = a;
        public void Dispose() { a?.Invoke(); a = null; }
    }

    private bool laying;
    private int Inset => this.Px(5);

    public void Relayout()
    {
        if (laying || batch > 0) return;
        laying = true;
        int oldHeight = Height;
        int y = Inset, w = Width - Inset * 2;
        bool first = true;
        foreach (var r in rows)
        {
            if (!r.Visible) continue;
            if (r is Row row) row.TopLine = !first;
            first = false;
            r.SetBounds(Inset, y, w, r.Height);
            if (r is IFitWidth f) f.FitWidth(w);
            y += r.Height;
        }
        Height = y + Inset;
        laying = false;
        Invalidate();
        if (Height != oldHeight) Parent?.PerformLayout();   // 高度没变：整页不用重排
    }

    protected override void OnSizeChanged(EventArgs e)
    {
        base.OnSizeChanged(e);
        if (!laying) Relayout();
    }

    protected override void OnPaint(PaintEventArgs e)
    {
#if BUBBLE_TEST
        Ui.Paints++;
#endif
        var g = e.Graphics;
        Ui.Smooth(g);
        g.Clear(Ui.Page);
        using (var path = Ui.Round(new RectangleF(0, 0, Width - 1, Height - 1), this.Px(10)))
        using (var b = new SolidBrush(Ui.Card))
            g.FillPath(b, path);
    }
}

/// 宽度跟着组变的行（里面的字要按宽度换行）
internal interface IFitWidth
{
    void FitWidth(int width);
}

/// 一行：左边标题（可带灰色小字），右边放一个控件或一段灰字
internal class Row : Control, IFitWidth
{
    public string Title = "";
    public string? Detail;
    public string? Value;               // 右边的灰字
    public Color TitleColor = Ui.Text;
    public bool Chevron;                // 右边画「›」
    public Control? Accessory;          // 右边的控件（开关、输入框）
    public bool CenterTitle;            // 按钮行：字居中
    public bool TopLine;                // 上面画一条细分隔线（组里第二行起）
    public bool ValueAsKey;             // 0.8.8：右边的值画成一个能点的小按钮（快捷键），鼠标移上去变色
    protected bool KeyActive;           // 小按钮正在等新的键：蓝边
    private bool hover;
    private readonly Font body = Ui.Body(), small = Ui.Small();

    public Row(string title)
    {
#if BUBBLE_TEST
        Ui.Created++;
#endif
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.UserPaint | ControlStyles.ResizeRedraw, true);
        Title = title;
        Height = this.Px(40);
        Cursor = Cursors.Default;
    }

    public void SetAccessory(Control c)
    {
        Accessory = c;
        Controls.Add(c);
        FitWidth(Width);
    }

    protected int Pad => this.Px(12);

    public virtual void FitWidth(int width)
    {
        int h = this.Px(Detail == null ? 40 : 50);
        if (Detail != null)
        {
            using var g = CreateGraphics();
            int textW = width - Pad * 2 - (Accessory?.Width ?? 0) - (Value != null ? this.Px(90) : 0);
            var sz = TextRenderer.MeasureText(g, Detail, small, new Size(Math.Max(40, textW), 0), TextFormatFlags.WordBreak);
            h = Math.Max(h, this.Px(30) + sz.Height);
        }
        if (Height != h) Height = h;
        if (Accessory != null)
            Accessory.Location = new Point(width - Pad - Accessory.Width, (Height - Accessory.Height) / 2);
        Invalidate();
    }

    protected override void OnPaint(PaintEventArgs e)
    {
#if BUBBLE_TEST
        Ui.Paints++;
#endif
        var g = e.Graphics;
        Ui.Smooth(g);
        g.Clear(BackColor);
        if (TopLine)
        {
            using var pen = new Pen(Ui.Separator);
            g.DrawLine(pen, Pad, 0, Width, 0);
        }
        int right = Width - Pad - (Accessory != null ? Accessory.Width + this.Px(8) : 0);
        if (Chevron)
        {
            TextRenderer.DrawText(g, "›", Ui.Bold(12f), new Rectangle(Width - Pad - this.Px(10), 0, this.Px(12), Height), Ui.Secondary,
                                  TextFormatFlags.VerticalCenter | TextFormatFlags.HorizontalCenter);
            right -= this.Px(16);
        }
        if (CenterTitle)
        {
            TextRenderer.DrawText(g, Title, body, new Rectangle(0, 0, Width, Height), TitleColor,
                                  TextFormatFlags.VerticalCenter | TextFormatFlags.HorizontalCenter | TextFormatFlags.NoPrefix);
            return;
        }
        if (Value != null && ValueAsKey)
        {
            // 快捷键画成键帽样的小按钮：浅灰底、细边，鼠标移上去底色变深、边变蓝，看得出能点
            var vs = TextRenderer.MeasureText(g, Value, body);
            int padX = this.Px(10), kh = this.Px(26);
            int kw = Math.Min(vs.Width + padX * 2, (right - Pad) * 2 / 3);
            var rect = new Rectangle(right - kw, (Math.Min(Height, Detail == null ? Height : this.Px(30)) - kh) / 2, kw, kh);
            using (var path = Ui.Round(rect, this.Px(6)))
            {
                using var fill = new SolidBrush(hover || KeyActive ? Color.FromArgb(229, 229, 234) : Color.FromArgb(242, 242, 247));
                g.FillPath(fill, path);
                using var pen = new Pen(KeyActive || hover ? Ui.Accent : Color.FromArgb(209, 209, 214), KeyActive ? 1.5f : 1f);
                g.DrawPath(pen, path);
            }
            TextRenderer.DrawText(g, Value, body, rect, (KeyActive ? Ui.Accent : Ui.Text),
                                  TextFormatFlags.VerticalCenter | TextFormatFlags.HorizontalCenter | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix);
            right -= kw + this.Px(8);
        }
        else if (Value != null)
        {
            var vs = TextRenderer.MeasureText(g, Value, body);
            int vw = Math.Min(vs.Width, (right - Pad) * 2 / 3);
            TextRenderer.DrawText(g, Value, body, new Rectangle(right - vw, 0, vw, Detail == null ? Height : this.Px(30)), Ui.Secondary,
                                  TextFormatFlags.VerticalCenter | TextFormatFlags.Right | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix);
            right -= vw + this.Px(8);
        }
        if (Detail == null)
        {
            TextRenderer.DrawText(g, Title, body, new Rectangle(Pad, 0, right - Pad, Height), TitleColor,
                                  TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix);
        }
        else
        {
            TextRenderer.DrawText(g, Title, body, new Rectangle(Pad, this.Px(6), right - Pad, this.Px(22)), TitleColor,
                                  TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix);
            TextRenderer.DrawText(g, Detail, small, new Rectangle(Pad, this.Px(28), Width - Pad * 2 - (Accessory?.Width ?? 0), Height - this.Px(30)),
                                  Ui.Secondary, TextFormatFlags.WordBreak | TextFormatFlags.NoPrefix);
        }
    }

    protected override void OnMouseEnter(EventArgs e) { base.OnMouseEnter(e); hover = true; if (Clickable) { BackColor = Color.FromArgb(246, 246, 248); Invalidate(); } }
    protected override void OnMouseLeave(EventArgs e) { base.OnMouseLeave(e); hover = false; BackColor = Ui.Card; Invalidate(); }

    /// 整行能点（按钮行、点开菜单的行）
    public bool Clickable;
}

/// 能点的一行：按钮（蓝字 / 红字居中）或者点开菜单（右边灰字 + ›）
internal sealed class ActionRow : Row
{
    public ActionRow(string title, Action onClick, Color? color = null, bool center = false) : base(title)
    {
        TitleColor = color ?? Ui.Accent;
        CenterTitle = center;
        Clickable = true;
        Cursor = Cursors.Hand;
        Click += (_, _) => onClick();
    }
}

/// 点开一个菜单选值：「模型   GPT-6.2-Sol ›」
internal sealed class PickRow : Row
{
    private readonly ContextMenuStrip menu = Ui.Menu();

    public PickRow(string title, IList<string> items, int selected, Action<int> onPick) : base(title)
    {
        Clickable = true;
        Chevron = true;
        Cursor = Cursors.Hand;
        SetItems(items, selected, onPick);
        Click += (_, _) => menu.Show(this, new Point(Width - menu.PreferredSize.Width - Pad, Height));
    }

    public void SetItems(IList<string> items, int selected, Action<int> onPick)
    {
        menu.Items.Clear();
        for (int i = 0; i < items.Count; i++)
        {
            int index = i;
            var item = new ToolStripMenuItem(items[i]) { Checked = i == selected };
            item.Click += (_, _) =>
            {
                foreach (ToolStripMenuItem m in menu.Items) m.Checked = m == item;
                Value = item.Text;
                Invalidate();
                onPick(index);
            };
            menu.Items.Add(item);
        }
        Value = selected >= 0 && selected < items.Count ? items[selected] : null;
        Invalidate();
    }
}

/// 点开一个可以多选的菜单（勾了不关）：「Tab 译成   英语、日语 ›」
internal sealed class MultiPickRow : Row
{
    private readonly ContextMenuStrip menu = Ui.Menu();

    public MultiPickRow(string title, IList<(string Code, string Label)> items, Func<string, bool> isOn, Func<string, bool, bool> toggle) : base(title)
    {
        Clickable = true;
        Chevron = true;
        Cursor = Cursors.Hand;
        foreach (var (code, label) in items)
        {
            var item = new ToolStripMenuItem(label) { Checked = isOn(code) };
            item.Click += (_, _) =>
            {
                if (toggle(code, !item.Checked)) item.Checked = !item.Checked;
                Summarize(items, isOn);
            };
            menu.Items.Add(item);
        }
        // 勾选时菜单不关，可以连着勾几个
        menu.Closing += (_, e) => { if (e.CloseReason == ToolStripDropDownCloseReason.ItemClicked) e.Cancel = true; };
        Summarize(items, isOn);
        Click += (_, _) => menu.Show(this, new Point(Width - menu.PreferredSize.Width - Pad, Height));
    }

    private void Summarize(IList<(string Code, string Label)> items, Func<string, bool> isOn)
    {
        Value = string.Join(L.T("、"), items.Where(i => isOn(i.Code)).Select(i => i.Label));
        Invalidate();
    }
}

/// 快捷键一行：「英文   [Alt+1]」，键画成能点的小按钮。点一下再按新的组合键（要带 Ctrl 或 Alt）；Esc 不改，退格 = 不用这个键
/// 0.9.5 设置面板左栏（用户 12-15：设置太长，要能更快找到）：一列固定的分类，点一个右边只显示这一类。
/// 选中的一行蓝底白字；有自检问题时「帮助与修复」后面一个红点
internal sealed class SideNav : Control
{
    private readonly List<(string Id, string Text)> items = new();
    private readonly Font font = Ui.Body();
    private int hover = -1;
    public string Selected { get; private set; } = "";
    public string? Dot;
    public event Action<string>? Picked;

    public SideNav()
    {
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.UserPaint | ControlStyles.ResizeRedraw, true);
        BackColor = Ui.Page;
        Cursor = Cursors.Hand;
    }

    public void SetItems(IEnumerable<(string Id, string Text)> list) { items.Clear(); items.AddRange(list); Height = ItemHeight * items.Count + this.Px(8); Invalidate(); }
    public IReadOnlyList<(string Id, string Text)> Items => items;
    public void Select(string id) { if (Selected == id) return; Selected = id; Invalidate(); }
    private int ItemHeight => this.Px(36);
    private Rectangle ItemRect(int i) => new(this.Px(10), this.Px(4) + i * ItemHeight, Width - this.Px(20), ItemHeight - this.Px(4));
    private int At(Point p) { for (int i = 0; i < items.Count; i++) if (ItemRect(i).Contains(p)) return i; return -1; }

    protected override void OnMouseMove(MouseEventArgs e) { base.OnMouseMove(e); int h = At(e.Location); if (h != hover) { hover = h; Invalidate(); } }
    protected override void OnMouseLeave(EventArgs e) { base.OnMouseLeave(e); hover = -1; Invalidate(); }
    protected override void OnMouseClick(MouseEventArgs e)
    {
        base.OnMouseClick(e);
        int i = At(e.Location);
        if (i >= 0) { Select(items[i].Id); Picked?.Invoke(items[i].Id); }
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        var g = e.Graphics;
        g.Clear(BackColor);
        g.SmoothingMode = SmoothingMode.AntiAlias;
        for (int i = 0; i < items.Count; i++)
        {
            var r = ItemRect(i);
            bool sel = items[i].Id == Selected;
            if (sel || i == hover)
            {
                using var path = Ui.Round(r, this.Px(7));
                using var b = new SolidBrush(sel ? Ui.Accent : Color.FromArgb(228, 228, 234));
                g.FillPath(b, path);
            }
            var tr = new Rectangle(r.X + this.Px(12), r.Y, r.Width - this.Px(24), r.Height);
            TextRenderer.DrawText(g, items[i].Text, font, tr, sel ? Color.White : Ui.Text,
                                  TextFormatFlags.VerticalCenter | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix);
            if (Dot == items[i].Id)
            {
                int d = this.Px(8);
                using var red = new SolidBrush(sel ? Color.White : Ui.Red);
                g.FillEllipse(red, r.Right - this.Px(14) - d / 2, r.Y + (r.Height - d) / 2, d, d);
            }
        }
    }

    protected override void Dispose(bool disposing) { if (disposing) font.Dispose(); base.Dispose(disposing); }
}

/// 0.9.5 按住说话的键：点一下，再按一个键（右 Alt、右 Ctrl、菜单键、F1～F5、F11、F12…）。键从键盘钩子拿，分得清左右
internal sealed class VoiceKeyRow : Row
{
    private readonly Action<int> assign;
    private static readonly ToolTip tips = new() { InitialDelay = 400, ShowAlways = true };

    public VoiceKeyRow(string title, Action<int> assign) : base(title)
    {
        this.assign = assign;
        Clickable = true;
        ValueAsKey = true;
        Cursor = Cursors.Hand;
        Value = Voice.KeyLabel(ImePrefs.VoiceKey);
        tips.SetToolTip(this, L.T("点这里，再按一个键就改成它；Esc 不改，退格恢复右 Alt"));
        Click += (_, _) => Start();
        Disposed += (_, _) => { if (waiting) Voice.Capture(null); };
    }

    private bool waiting;

    private void Start()
    {
        waiting = true;
        KeyActive = true;
        Detail = null;
        Value = L.T("按一个键…");
        Invalidate();
        Voice.Capture(Got);
    }

    /// 钩子拿到的键（测试里直接喂）
    internal void Got(int vk)
    {
        waiting = false;
        KeyActive = false;
        if (vk == 0x1B) { Value = Voice.KeyLabel(ImePrefs.VoiceKey); Invalidate(); return; }
        if (vk == 0x08) vk = 0xA5;
        if (Voice.Refuse(vk) is { } why)
        {
            Value = Voice.KeyLabel(ImePrefs.VoiceKey);
            Detail = why;
            FitWidth(Width);
            Parent?.PerformLayout();
            if (Parent is Card c) c.Relayout();
            return;
        }
        Value = Voice.KeyLabel(vk);
        Invalidate();
        assign(vk);
    }
}

internal sealed class HotkeyRow : Row
{
    public static HotkeyRow? Active;
    private static readonly ToolTip tips = new() { InitialDelay = 400, ShowAlways = true };
    private readonly Func<string> current;
    private readonly Action<Keys> assign;

    /// 鼠标停在这一行上的说明（点了会怎样）
    public void SetTip(string text) => tips.SetToolTip(this, text);

    public HotkeyRow(string title, Func<string> current, Action<Keys> assign) : base(title)
    {
        this.current = current;
        this.assign = assign;
        Clickable = true;
        Chevron = false;
        ValueAsKey = true;
        Cursor = Cursors.Hand;
        SetStyle(ControlStyles.Selectable, true);
        TabStop = false;
        Value = current();
        Click += (_, _) => Start();
    }

    /// 返回 false 就不开始改键（比如这种语言关着：点一下先打开）
    public Func<bool>? BeforeStart;

    private void Start()
    {
        if (BeforeStart != null && !BeforeStart()) return;
        Active?.Stop();
        Active = this;
        KeyActive = true;
        Value = L.T("按新的快捷键…");
        Invalidate();
        Focus();
    }

    public void Stop()
    {
        if (Active == this) Active = null;
        KeyActive = false;
        Value = current();
        Invalidate();
    }

    public void Refresh2() { if (Active != this) { Value = current(); Invalidate(); } }
#if BUBBLE_TEST
    public void AssignForTest(Keys k) => assign(k);
#endif

    protected override void OnLostFocus(EventArgs e) { base.OnLostFocus(e); if (Active == this) Stop(); }
    protected override bool IsInputKey(Keys keyData) => Active == this || base.IsInputKey(keyData);

    protected override bool ProcessCmdKey(ref Message msg, Keys keyData)
    {
        if (Active != this) return base.ProcessCmdKey(ref msg, keyData);
        var code = keyData & Keys.KeyCode;
        var mods = keyData & Keys.Modifiers;
        if (code is Keys.ControlKey or Keys.ShiftKey or Keys.Menu or Keys.LWin or Keys.RWin or Keys.None) return true;
        if (code == Keys.Escape && mods == Keys.None) { Stop(); return true; }
        if ((code == Keys.Back || code == Keys.Delete) && mods == Keys.None) { assign(Keys.None); Stop(); return true; }
        if ((mods & (Keys.Control | Keys.Alt)) == 0)
        {
            Value = L.T("要和 Ctrl 或 Alt 一起按");
            Invalidate();
            return true;
        }
        assign(keyData);
        Stop();
        return true;
    }
}

/// iOS 样的开关
internal sealed class Toggle : Control
{
    private bool on;
    private float knob;   // 0 关 … 1 开（动画用）
    private readonly System.Windows.Forms.Timer anim = new() { Interval = 15 };
    public event Action<bool>? Changed;

    public Toggle(bool value)
    {
#if BUBBLE_TEST
        Ui.Created++;
#endif
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.UserPaint | ControlStyles.SupportsTransparentBackColor, true);
        on = value;
        knob = value ? 1 : 0;
        Size = new Size(this.Px(42), this.Px(25));
        Cursor = Cursors.Hand;
        anim.Tick += (_, _) =>
        {
            float target = on ? 1 : 0;
            knob += (target - knob) * 0.35f;
            if (Math.Abs(target - knob) < 0.02f) { knob = target; anim.Stop(); }
            Invalidate();
        };
    }

    [System.ComponentModel.DesignerSerializationVisibility(System.ComponentModel.DesignerSerializationVisibility.Hidden)]
    public bool Value
    {
        get => on;
        set { if (on == value) return; on = value; anim.Start(); }
    }

    protected override void OnClick(EventArgs e)
    {
        base.OnClick(e);
        Value = !on;
        Changed?.Invoke(on);
    }
#if BUBBLE_TEST
    public void RaiseChanged() => Changed?.Invoke(on);
#endif

    protected override void OnPaint(PaintEventArgs e)
    {
#if BUBBLE_TEST
        Ui.Paints++;
#endif
        var g = e.Graphics;
        Ui.Smooth(g);
        g.Clear(Parent?.BackColor ?? Ui.Card);
        var r = new RectangleF(0.5f, 0.5f, Width - 1.5f, Height - 1.5f);
        Color off = Color.FromArgb(226, 226, 232);
        Color c = Color.FromArgb(
            (int)(off.R + (Ui.Green.R - off.R) * knob), (int)(off.G + (Ui.Green.G - off.G) * knob), (int)(off.B + (Ui.Green.B - off.B) * knob));
        using (var path = Ui.Round(r, r.Height / 2))
        using (var b = new SolidBrush(c))
            g.FillPath(b, path);
        float d = r.Height - this.Px(4);
        float x = r.X + this.Px(2) + (r.Width - d - this.Px(4)) * knob;
        using (var shadow = new SolidBrush(Color.FromArgb(40, 0, 0, 0)))
            g.FillEllipse(shadow, x, r.Y + this.Px(2) + 1, d, d);
        g.FillEllipse(Brushes.White, x, r.Y + this.Px(2), d, d);
    }
}

/// 分段选择（「Claude | ChatGPT 订阅 | 其他」）
internal sealed class Segmented : Control, IFitWidth
{
    private readonly string[] items;
    private int selected;
    public event Action<int>? Changed;
    private readonly Font font = Ui.Body(0.92f);

    public Segmented(string[] items, int selected)
    {
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.UserPaint | ControlStyles.ResizeRedraw, true);
        this.items = items;
        this.selected = selected;
        Height = this.Px(44);
        Cursor = Cursors.Hand;
    }

    public void FitWidth(int width) => Invalidate();

    public int Selected => selected;

    private RectangleF Track => new(this.Px(10), this.Px(7), Width - this.Px(20), Height - this.Px(14));

    protected override void OnMouseClick(MouseEventArgs e)
    {
        base.OnMouseClick(e);
        var t = Track;
        if (!t.Contains(e.Location)) return;
        int i = Math.Clamp((int)((e.X - t.X) / (t.Width / items.Length)), 0, items.Length - 1);
        if (i == selected) return;
        selected = i;
        Invalidate();
        Changed?.Invoke(i);
    }

    protected override void OnPaint(PaintEventArgs e)
    {
#if BUBBLE_TEST
        Ui.Paints++;
#endif
        var g = e.Graphics;
        Ui.Smooth(g);
        g.Clear(BackColor);
        var t = Track;
        using (var path = Ui.Round(t, this.Px(8)))
        using (var b = new SolidBrush(Color.FromArgb(238, 238, 240)))
            g.FillPath(b, path);
        float w = t.Width / items.Length;
        var sel = new RectangleF(t.X + w * selected + this.Px(2), t.Y + this.Px(2), w - this.Px(4), t.Height - this.Px(4));
        using (var shadow = Ui.Round(new RectangleF(sel.X, sel.Y + 1, sel.Width, sel.Height), this.Px(6)))
        using (var sb = new SolidBrush(Color.FromArgb(25, 0, 0, 0)))
            g.FillPath(sb, shadow);
        using (var path = Ui.Round(sel, this.Px(6)))
            g.FillPath(Brushes.White, path);
        using var pen = new Pen(Color.FromArgb(214, 214, 218));
        for (int i = 1; i < items.Length; i++)
            if (i != selected && i != selected + 1)
                g.DrawLine(pen, t.X + w * i, t.Y + this.Px(8), t.X + w * i, t.Bottom - this.Px(8));
        for (int i = 0; i < items.Length; i++)
        {
            var rc = Rectangle.Round(new RectangleF(t.X + w * i, t.Y, w, t.Height));
            TextRenderer.DrawText(g, items[i], i == selected ? new Font(font, FontStyle.Bold) : font, rc, Ui.Text,
                                  TextFormatFlags.VerticalCenter | TextFormatFlags.HorizontalCenter | TextFormatFlags.EndEllipsis | TextFormatFlags.NoPrefix);
        }
    }
}

/// 没有边框的输入框（放在行的右边）
internal sealed class Field : TextBox
{
    public Field(string text, string placeholder, bool secret, int width)
    {
        BorderStyle = BorderStyle.None;
        Font = Ui.Body();
        Text = text;
        PlaceholderText = placeholder;
        UseSystemPasswordChar = secret;
        TextAlign = HorizontalAlignment.Right;
        Width = width;
        BackColor = Ui.Card;
        ForeColor = Ui.Text;
    }
}

/// 一段灰字（分组上面的标题、下面的说明），宽度跟着面板
/// 带链接的说明文字（词库来源）：点链接用浏览器打开
internal sealed class LinkCaption : LinkLabel, IFitWidth
{
    public LinkCaption(IEnumerable<(string Text, string? Url)> parts)
    {
        AutoSize = false;
        UseMnemonic = false;
        ForeColor = Ui.Secondary;
        LinkColor = ActiveLinkColor = VisitedLinkColor = Ui.Accent;
        LinkBehavior = LinkBehavior.HoverUnderline;
        Font = Ui.Small();
        BackColor = Ui.Page;
        Padding = new Padding(this.Px(14), this.Px(5), this.Px(14), 0);
        var text = new System.Text.StringBuilder();
        var links = new List<(int Start, int Length, string Url)>();
        foreach (var (t, url) in parts)
        {
            if (url != null) links.Add((text.Length, t.Length, url));
            text.Append(t);
        }
        Text = text.ToString();
        Links.Clear();
        foreach (var (start, length, url) in links) Links.Add(start, length, url);
        LinkClicked += (_, e) =>
        {
            if (e.Link?.LinkData is string url)
                try { System.Diagnostics.Process.Start(new System.Diagnostics.ProcessStartInfo(url) { UseShellExecute = true }); } catch { }
        };
    }

    public void FitWidth(int width)
    {
        Width = width;
        var sz = TextRenderer.MeasureText(Text, Font, new Size(width - Padding.Horizontal, 0), TextFormatFlags.WordBreak);
        Height = sz.Height + Padding.Vertical;
    }
}

internal sealed class Caption : Label, IFitWidth
{
    public Caption(string text, bool header)
    {
        Text = text;
        AutoSize = false;
        UseMnemonic = false;
        ForeColor = header ? Ui.Secondary : Ui.Secondary;
        Font = header ? new Font(Ui.FontName, 8.25f) : Ui.Small();
        BackColor = Ui.Page;
        Padding = new Padding(this.Px(14), header ? this.Px(14) : this.Px(5), this.Px(14), header ? this.Px(5) : 0);
    }

    public void FitWidth(int width)
    {
        Width = width;
        var sz = TextRenderer.MeasureText(Text, Font, new Size(width - Padding.Horizontal, 0), TextFormatFlags.WordBreak);
        Height = sz.Height + Padding.Vertical;
    }

    protected override void OnTextChanged(EventArgs e)
    {
        base.OnTextChanged(e);
        if (Width > 0) FitWidth(Width);
    }
}

/// 选中标记：选中是蓝底白勾的圆，没选是灰圈（说话风格列表）
internal sealed class CheckMark : Control
{
    private bool on;
    public CheckMark(bool value)
    {
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.UserPaint | ControlStyles.SupportsTransparentBackColor, true);
        on = value;
        Size = new Size(this.Px(22), this.Px(22));
        Cursor = Cursors.Hand;
    }

    [System.ComponentModel.DesignerSerializationVisibility(System.ComponentModel.DesignerSerializationVisibility.Hidden)]
    public bool On { get => on; set { if (on != value) { on = value; Invalidate(); } } }

    protected override void OnPaint(PaintEventArgs e)
    {
#if BUBBLE_TEST
        Ui.Paints++;
#endif
        var g = e.Graphics;
        Ui.Smooth(g);
        g.Clear(Parent?.BackColor ?? Ui.Card);
        var r = new RectangleF(1, 1, Width - 3, Height - 3);
        if (!on)
        {
            using var pen = new Pen(Color.FromArgb(199, 199, 204), this.Px(1.5f));
            g.DrawEllipse(pen, r);
            return;
        }
        using (var b = new SolidBrush(Ui.Accent)) g.FillEllipse(b, r);
        using var white = new Pen(Color.White, this.Px(2f)) { StartCap = System.Drawing.Drawing2D.LineCap.Round, EndCap = System.Drawing.Drawing2D.LineCap.Round };
        float w = r.Width;
        g.DrawLines(white, new[] { new PointF(r.X + w * 0.28f, r.Y + w * 0.52f), new PointF(r.X + w * 0.44f, r.Y + w * 0.68f), new PointF(r.X + w * 0.74f, r.Y + w * 0.36f) });
    }
}

/// 多行输入框（贴自己写的话）：占满组的宽度，四周留边
internal sealed class NoteBox : Panel
{
    private readonly TextBox box;
    public event Action<string>? Changed;

    public NoteBox(string text, int height)
    {
        Height = height;
        Padding = new Padding(this.Px(12), this.Px(6), this.Px(12), this.Px(6));
        box = new TextBox
        {
            Multiline = true, ScrollBars = ScrollBars.Vertical, AcceptsReturn = true, BorderStyle = BorderStyle.FixedSingle,
            Font = Ui.Body(), Text = text, Dock = DockStyle.Fill, BackColor = Color.White, ForeColor = Ui.Text,
        };
        box.TextChanged += (_, _) => Changed?.Invoke(box.Text);
        Controls.Add(box);
    }
}
