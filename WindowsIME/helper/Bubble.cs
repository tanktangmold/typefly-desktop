namespace Typefly;

/// 光标旁的提示卡片（拷贝外文时显示意思、选中只读的字按语言键的译文、译成外文后的母语意思、使用方法）：不抢焦点。
/// 0.8.8：回译浮条和选中翻译的小框是同一个卡片（和 Mac 一样只做一套）：字能用鼠标选、带「复制」、长文能滚动、不跑出屏幕。
/// 右上角 ✕、Esc、点卡片外面都能关；closeOnSwitch 的换了窗口也关；到时间自动关（正在生成时不算时间，鼠标停在卡片上也不算）。
/// 点卡片里面不关（要选字）。不靠焦点、不靠主人窗口：每 0.1 秒自己看一次键盘和鼠标，所以不会关不掉
/// 0.8.13（和 Mac 1.0.69 一样，用户：「窗口请增加可以拖动」）：按住标题或空白处能拖，不抢输入框的焦点；
/// 意思、选中译文的卡片拖过以后都出在拖到的地方（记在 BubblePlace，相对那块屏），双击标题或空白处回到默认位置
internal sealed class Bubble : Form
{
    private static Bubble? current;
    private readonly System.Windows.Forms.Timer poll = new() { Interval = 100 };
    private readonly Label titleLabel = new PassLabel(), closeLabel = new();
    private readonly TextBox body = new();
    private readonly FlowLayoutPanel stack;
    private Rectangle anchor;          // 这张卡默认放在它下面（刚上屏的整段 / 选中的字 / 光标）
    private bool dragging, dragMoved;
    private Point dragFromCursor, dragFromLocation;

    /// 标题、空白处：鼠标穿过去交给卡片本身（好拖），字和「复制」「✕」照常
    private sealed class PassLabel : Label
    {
        protected override void WndProc(ref Message m)
        {
            base.WndProc(ref m);
            if (m.Msg == 0x0084 /* WM_NCHITTEST */) m.Result = (IntPtr)(-1) /* HTTRANSPARENT */;
        }
    }
    private sealed class PassPanel : FlowLayoutPanel
    {
        protected override void WndProc(ref Message m)
        {
            base.WndProc(ref m);
            if (m.Msg == 0x0084) m.Result = (IntPtr)(-1);
        }
    }

    /// 记住拖到的位置的卡：回译的意思、选中只读的字的译文、连按两下 Ctrl+C 的意思
    private static bool Follows(string? tag) => tag != null && (tag == "meaning" || tag == "copy" || tag.StartsWith("sel:"));
    private double remainingMs;
    private bool streaming;
    private long lastPresentAt, lastTickAt;
    private bool escWasDown, mouseWasDown;
    private string? tag;
    private bool closeOnSwitch;
    private IntPtr foregroundAtShow;

    /// exact：就显示 seconds 秒（不按字数加长）。streaming：正在一边生成一边显示，不倒计时（生成完再 Show 一次）
    /// copy：卡片下面出「复制」，点了把这段字（选了一部分就是那部分）放进剪贴板
    /// tag：这张卡是谁的（"sel:1" 选中翻译按的第几个键、"meaning" 回译），别处用它判断、收起；closeOnSwitch：换了前台窗口就收
    public static void Show(string title, string text, Rectangle caret, double seconds, bool exact = false, bool streaming = false, string? copy = null,
                            string? tag = null, bool closeOnSwitch = false)
    {
        current ??= new Bubble();
        current.copyText = copy;
        current.copyLabel.Text = L.T("复制");
        current.copyLabel.Visible = copy != null;
        current.Present(title, text, Caret.OrMouse(caret), seconds, exact, streaming, tag, closeOnSwitch);
    }

    private string? copyText;
    private readonly Label copyLabel = new();

    public static void HideNow() => current?.Close2();

    /// 现在显示着的卡是谁的（没显示 = null）
    public static string? ShownTag => current is { Visible: true } c ? c.tag : null;

    /// 只收起这个人的卡
    public static void HideTag(string t) { if (current is { Visible: true } c && c.tag == t) c.Close2(); }

    /// 用户关掉过几次（✕、Esc、点外面、换窗口）：正在生成的意思看到它变了就不再弹出来
    public static int ClosedCount { get; private set; }

    private Bubble()
    {
        FormBorderStyle = FormBorderStyle.None;
        ShowInTaskbar = false;
        TopMost = true;
        StartPosition = FormStartPosition.Manual;
        BackColor = Color.White;
        AutoScaleMode = AutoScaleMode.Dpi;
        MaximizeBox = false;
        MinimizeBox = false;
        titleLabel.AutoSize = true;
        titleLabel.ForeColor = Color.FromArgb(110, 110, 118);
        titleLabel.Font = new Font("Microsoft YaHei UI", 9f);
        titleLabel.UseMnemonic = false;
        // 正文用只读的文本框：能用鼠标选一部分、右键复制；太长时出滚动条
        body.ReadOnly = true;
        body.Multiline = true;
        body.WordWrap = true;
        body.BorderStyle = BorderStyle.None;
        body.BackColor = Color.White;
        body.ForeColor = Color.FromArgb(28, 28, 30);
        body.Font = new Font("Microsoft YaHei UI", 11.5f);
        body.TabStop = false;
        body.Margin = Padding.Empty;
        titleLabel.Padding = Padding.Empty;
        // 卡片里选了字按 Ctrl+C：自己拷（不让「连按两下 Ctrl+C 看意思」把自己的字当成对方的话）；Ctrl+A 全选
        body.KeyDown += (_, e) =>
        {
            if (e.Control && e.KeyCode == Keys.C)
            {
                e.SuppressKeyPress = true;
                var pick = body.SelectionLength > 0 ? body.SelectedText : body.Text;
                try { ClipboardWatcher.SuppressFor(1500); Clipboard.SetText(pick); } catch { }
                Log.Write($"卡片：Ctrl+C 拷了{(body.SelectionLength > 0 ? "选中的一部分" : "全部")}");
                remainingMs = Math.Max(remainingMs, 1500);
            }
            else if (e.Control && e.KeyCode == Keys.A) { e.SuppressKeyPress = true; body.SelectAll(); }
        };
        var stack = new PassPanel { FlowDirection = FlowDirection.TopDown, AutoSize = true, WrapContents = false, Dock = DockStyle.Fill, BackColor = Color.White };
        stack.Controls.Add(titleLabel);
        stack.Controls.Add(body);
        copyLabel.AutoSize = true;
        copyLabel.ForeColor = Ui.Accent;
        copyLabel.Font = new Font("Microsoft YaHei UI", 9.5f);
        copyLabel.Cursor = Cursors.Hand;
        copyLabel.Visible = false;
        copyLabel.UseMnemonic = false;
        copyLabel.Click += (_, _) =>
        {
            if (copyText == null) return;
            var pick = body.SelectionLength > 0 ? body.SelectedText : copyText;
            try { ClipboardWatcher.SuppressFor(1500); Clipboard.SetText(pick); } catch { }
            Log.Write($"卡片：点了复制（{(body.SelectionLength > 0 ? "选中的一部分" : "全部")}）");
            copyLabel.Text = L.T("已复制");
            copyLabel.Left = closeLabel.Left - LogicalToDeviceUnits(4) - copyLabel.PreferredWidth;
            remainingMs = Math.Max(remainingMs, 1500);
        };
        Controls.Add(stack);
        Controls.Add(copyLabel);   // 0.8.13：「复制」和 ✕ 一起放在标题那一行（同一条中线）
        // 右上角的 ✕：28×28，鼠标是手形，移上去有灰底
        closeLabel.Text = "✕";
        closeLabel.AutoSize = false;
        closeLabel.TextAlign = ContentAlignment.MiddleCenter;
        closeLabel.Font = new Font("Segoe UI Symbol", 10f);
        closeLabel.ForeColor = Color.FromArgb(110, 110, 118);
        closeLabel.BackColor = Color.White;
        closeLabel.Cursor = Cursors.Hand;
        closeLabel.Click += (_, _) => Close2();
        closeLabel.MouseEnter += (_, _) => { closeLabel.BackColor = Color.FromArgb(232, 232, 237); closeLabel.ForeColor = Color.FromArgb(28, 28, 30); };
        closeLabel.MouseLeave += (_, _) => { closeLabel.BackColor = Color.White; closeLabel.ForeColor = Color.FromArgb(110, 110, 118); };
        Controls.Add(closeLabel);
        closeLabel.BringToFront();
        copyLabel.BringToFront();
        // 大小自己算（不用 AutoSize：✕ 放在右上角会把卡片越撑越宽）
        AutoSize = false;
        this.stack = stack;
        poll.Tick += (_, _) => Tick();
    }

    private void Close2()
    {
        poll.Stop();
        streaming = false;
        ClosedCount++;
        if (Visible) Hide();
    }

    private void Tick()
    {
        try
        {
            if (!Visible) { poll.Stop(); return; }
            long now = Environment.TickCount64;
            long elapsed = now - lastTickAt;
            lastTickAt = now;
            // Esc（哪个程序在前面都行）
            bool escDown = Native.GetAsyncKeyState(0x1B) < 0;
            if (escDown && !escWasDown) { Close2(); return; }
            escWasDown = escDown;
            // 点了卡片外面（左键、右键刚按下）
            bool mouseDown = Native.GetAsyncKeyState(0x01) < 0 || Native.GetAsyncKeyState(0x02) < 0;
            bool inside = Bounds.Contains(Cursor.Position);
            if (mouseDown && !mouseWasDown && !inside) { Close2(); return; }
            mouseWasDown = mouseDown;
            // 换了窗口（Alt+Tab、点了任务栏…）
            // 点进卡片里选字时前台换成了卡片自己（同一个程序）：不算换窗口（Mac 1.0.69 踩过的坑）
            if (closeOnSwitch && !dragging)
            {
                var fg = NativeMethods.GetForegroundWindow();
                if (fg != foregroundAtShow && !OwnWindow(fg)) { Close2(); return; }
            }
            // 生成了一分钟还没完（网络断了之类）：照常倒计时，不会一直挂着
            if (streaming && now - lastPresentAt > 60_000) streaming = false;
            if (streaming || inside || dragging) return;
            remainingMs -= elapsed;
            if (remainingMs <= 0) Close2();
        }
        catch { Close2(); }
    }

    private static bool OwnWindow(IntPtr hwnd)
    {
        if (hwnd == IntPtr.Zero) return false;
        NativeMethods.GetWindowThreadProcessId(hwnd, out uint pid);
        return pid == (uint)Environment.ProcessId;
    }

    // MARK: 拖动（自己跟着鼠标挪，不进系统的移动窗口循环，所以不激活、不抢输入框的焦点）

    protected override void OnMouseDown(MouseEventArgs e)
    {
        base.OnMouseDown(e);
        if (e.Button != MouseButtons.Left) return;
        if (e.Clicks >= 2) { BackToDefault(); return; }
        dragging = true;
        dragMoved = false;
        dragFromCursor = Cursor.Position;
        dragFromLocation = Location;
        Capture = true;
    }

    protected override void OnMouseMove(MouseEventArgs e)
    {
        base.OnMouseMove(e);
        if (!dragging) return;
        var p = Cursor.Position;
        int dx = p.X - dragFromCursor.X, dy = p.Y - dragFromCursor.Y;
        if (!dragMoved && Math.Abs(dx) < SystemInformation.DragSize.Width && Math.Abs(dy) < SystemInformation.DragSize.Height) return;
        dragMoved = true;
        var work = Screen.FromPoint(p).WorkingArea;
        int x = Math.Max(work.Left, Math.Min(dragFromLocation.X + dx, work.Right - Width));
        int y = Math.Max(work.Top, Math.Min(dragFromLocation.Y + dy, work.Bottom - Height));
        Location = new Point(x, y);
    }

    protected override void OnMouseUp(MouseEventArgs e)
    {
        base.OnMouseUp(e);
        if (!dragging) return;
        dragging = false;
        Capture = false;
        if (!dragMoved) return;
        if (Follows(tag)) Place.Save(Bounds);
        Log.Write($"卡片：拖到别处{(Follows(tag) ? "（以后的意思、译文卡片都出在这里）" : "")}");
    }

    /// 双击标题或空白处：忘掉拖到的位置，回到默认（刚上屏的字下面）
    private void BackToDefault()
    {
        dragging = false;
        Capture = false;
        if (Follows(tag)) Place.Clear();
        Location = DefaultLocation(anchor, Size);
        Log.Write("卡片：双击回到默认位置");
    }

    /// 默认：放在那段字下面，横向从第一个字起；下面放不下放上面；都放不下贴着屏幕底边。左右不出屏
    private Point DefaultLocation(Rectangle at, Size size)
    {
        var screen = Screen.FromRectangle(at).WorkingArea;
        int x = at.Left, y = at.Bottom + LogicalToDeviceUnits(6);
        if (y + size.Height > screen.Bottom) y = at.Top - LogicalToDeviceUnits(6) - size.Height;
        if (y < screen.Top) y = screen.Bottom - size.Height;
        x = Math.Max(screen.Left, Math.Min(x, screen.Right - size.Width));
        y = Math.Max(screen.Top, y);
        return new Point(x, y);
    }

    /// 拖到的位置：记哪块屏（名字 + 大小）和在那块屏里的左上角。屏没了、分辨率变了、出界 → 不用（回默认）
    internal static class Place
    {
        public static void Save(Rectangle card)
        {
            var sc = Screen.FromRectangle(card);
            var b = sc.Bounds;
            ImePrefs.BubblePlace = $"{sc.DeviceName}|{b.X},{b.Y},{b.Width},{b.Height}|{card.X - b.X},{card.Y - b.Y}";
        }

        public static void Clear() => ImePrefs.BubblePlace = null;

        /// 卡片（这么大）该放的左上角；没记过或用不了 = null
        public static Point? For(Size size)
        {
            try
            {
                var v = ImePrefs.BubblePlace;
                if (string.IsNullOrEmpty(v)) return null;
                var parts = v.Split('|');
                if (parts.Length != 3) return null;
                var n = parts[1].Split(',').Select(int.Parse).ToArray();
                var o = parts[2].Split(',').Select(int.Parse).ToArray();
                if (n.Length != 4 || o.Length != 2) return null;
                var bounds = new Rectangle(n[0], n[1], n[2], n[3]);
                var sc = Screen.AllScreens.FirstOrDefault(s => s.DeviceName == parts[0] && s.Bounds == bounds);
                if (sc == null) return null;
                var work = sc.WorkingArea;
                var p = new Point(bounds.X + o[0], bounds.Y + o[1]);
                if (!work.Contains(p)) return null;
                // 这张比拖的那张大：往里挪，不出屏
                return new Point(Math.Max(work.Left, Math.Min(p.X, work.Right - size.Width)), Math.Max(work.Top, Math.Min(p.Y, work.Bottom - size.Height)));
            }
            catch { return null; }
        }
    }

#if BUBBLE_TEST
    public static void RenderTest(string dir)
    {
        ApplicationConfiguration.Initialize();
        var at = new Rectangle(200, 200, 1, 22);
        var log = new System.Text.StringBuilder();
        var longText = string.Concat(Enumerable.Repeat("明天的会议从三点开始，请大家准时参加。会议室在三楼，带上电脑。", 40));
        string[] steps = { "正在翻译…", "明天的会议", "明天的会议从三点开始 …", "明天的会议从三点开始，请大家准时参加。会议室在三楼，带上电脑。", longText };
        for (int i = 0; i < steps.Length; i++)
        {
            Show("日文的意思", steps[i], at, 20, exact: true, streaming: i < steps.Length - 2, copy: i >= 3 ? steps[i] : null, tag: "sel:1");
            Application.DoEvents();
            var b = current!;
            var screen = Screen.FromRectangle(at).WorkingArea;
            log.AppendLine($"{i} size={b.Width}x{b.Height} body={b.body.Bounds} scroll={b.body.ScrollBars} inScreen={screen.Contains(b.Bounds)} tag={ShownTag}");
            using var bmp = new Bitmap(b.Width, b.Height);
            b.DrawToBitmap(bmp, new Rectangle(0, 0, b.Width, b.Height));
            bmp.Save(Path.Combine(dir, $"bubble{i}.png"));
        }
        // 屏幕右下角：不跑出去
        Show("日文的意思", longText, new Rectangle(Screen.PrimaryScreen!.WorkingArea.Right - 5, Screen.PrimaryScreen.WorkingArea.Bottom - 5, 1, 22), 20, exact: true);
        Application.DoEvents();
        log.AppendLine($"corner: bounds={current!.Bounds} work={Screen.PrimaryScreen.WorkingArea} inScreen={Screen.PrimaryScreen.WorkingArea.Contains(current.Bounds)}");
        HideTag("other");
        log.AppendLine($"hide other tag: visible={current.Visible}");
        Show("x", "y", at, 5, tag: "meaning");
        HideTag("meaning");
        log.AppendLine($"hide meaning: visible={current.Visible} shown={ShownTag ?? "null"}");
        // 0.8.13：排版（标题和正文左边对齐、中间 6、✕「复制」和标题同一条中线）、默认位置、记住拖到的位置、双击回默认
        var saved = ImePrefs.BubblePlace;   // 测完放回去（测试和用户是同一个账号）
        try
        {
            Place.Clear();
            var block = new Rectangle(300, 300, 420, 66);   // 刚上屏的三行译文：第一个字在 (300,300)，光标在第三行
            Show("这句日文的意思", "明天下午三点在三楼会议室开会，请带上电脑。", block, 20, exact: true, copy: "x", tag: "meaning");
            Application.DoEvents();
            var b = current!;
            log.AppendLine($"default: bounds={b.Bounds} belowBlock={b.Top >= block.Bottom} leftAtFirstChar={b.Left == block.Left}");
            using (var bmp = new Bitmap(b.Width, b.Height))
            {
                b.DrawToBitmap(bmp, new Rectangle(0, 0, b.Width, b.Height));
                // DrawToBitmap 画重叠的子控件是倒着的（文档写明）：屏幕上「复制」在最上面，这里补画一次
                if (b.copyLabel.Visible) b.copyLabel.DrawToBitmap(bmp, b.copyLabel.Bounds);
                log.AppendLine($"copy: visible={b.copyLabel.Visible} bounds={b.copyLabel.Bounds} topmost={b.Controls.GetChildIndex(b.copyLabel) < b.Controls.GetChildIndex(b.stack)}");
                bmp.Save(Path.Combine(dir, "bubble-layout.png"));
                int Ink(Rectangle r)
                {
                    for (int x = r.Left; x < r.Right; x++)
                        for (int y = r.Top; y < r.Bottom; y++)
                        {
                            var c = bmp.GetPixel(x, y);
                            if (c.R + c.G + c.B < 450) return x;
                        }
                    return -1;
                }
                var t = b.titleLabel.Bounds; t.Offset(b.stack.Location);
                var bd = b.body.Bounds; bd.Offset(b.stack.Location);
                log.AppendLine($"title={t} body={bd} gap={bd.Top - t.Bottom} padTop={t.Top} padBottom={b.Height - bd.Bottom} want gap={b.LogicalToDeviceUnits(6)} pad={b.LogicalToDeviceUnits(12)}");
                log.AppendLine($"inkLeft title={Ink(new Rectangle(0, t.Top, b.Width / 2, t.Height))} body={Ink(new Rectangle(0, bd.Top, b.Width / 2, b.body.Font.Height))}");
                int mid = t.Top + t.Height / 2;
                log.AppendLine($"midline title={mid} close={b.closeLabel.Top + b.closeLabel.Height / 2} copy={b.copyLabel.Top + b.copyLabel.Height / 2} copyRight={b.copyLabel.Right} closeLeft={b.closeLabel.Left}");
            }
            // 拖到 (900, 120)：记下来，下一张（选中译文）也出在那里
            b.Location = new Point(500, 120);
            Place.Save(b.Bounds);
            log.AppendLine($"saved={ImePrefs.BubblePlace}");
            Show("译成日文", "明日の会議は三時からです。", new Rectangle(100, 600, 200, 22), 20, exact: true, copy: "y", tag: "sel:2");
            Application.DoEvents();
            log.AppendLine($"next card follows: at={current!.Location} ok={current.Location == new Point(500, 120)}");
            Show("自由输入法 Typefly · Windows", "help", new Rectangle(100, 600, 1, 22), 5);
            Application.DoEvents();
            log.AppendLine($"help card not following: at={current!.Location} ok={current.Location != new Point(500, 120)}");
            // 记的那块屏变了（分辨率不同）→ 默认
            ImePrefs.BubblePlace = $"{Screen.PrimaryScreen!.DeviceName}|0,0,1,1|900,120";
            log.AppendLine($"screen changed -> default: {Place.For(new Size(100, 100)) == null}");
            ImePrefs.BubblePlace = $"\\\\.\\NOPE|0,0,1920,1080|900,120";
            log.AppendLine($"screen gone -> default: {Place.For(new Size(100, 100)) == null}");
            var pb = Screen.PrimaryScreen.Bounds;
            ImePrefs.BubblePlace = $"{Screen.PrimaryScreen.DeviceName}|{pb.X},{pb.Y},{pb.Width},{pb.Height}|{pb.Width + 50},10";
            log.AppendLine($"out of bounds -> default: {Place.For(new Size(100, 100)) == null}");
            // 双击回默认
            Place.Save(new Rectangle(900, 120, 100, 100));
            Show("这句日文的意思", "明天见", block, 20, exact: true, tag: "meaning");
            Application.DoEvents();
            current!.BackToDefault();
            log.AppendLine($"double-click: at={current.Location} default={current.Location == current.DefaultLocation(block, current.Size)} remembered={ImePrefs.BubblePlace ?? "null"}");
            // 选字时前台换成卡片自己：不算换窗口
            log.AppendLine($"own window counts as same: {OwnWindow(current.Handle)} other: {OwnWindow(NativeMethods.GetForegroundWindow())}");
        }
        finally { ImePrefs.BubblePlace = saved; }
        File.WriteAllText(Path.Combine(dir, "bubble.txt"), log.ToString());
    }
#endif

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

    protected override void OnPaint(PaintEventArgs e)
    {
        base.OnPaint(e);
        using var pen = new Pen(Color.FromArgb(210, 210, 214));
        e.Graphics.DrawRectangle(pen, 0, 0, Width - 1, Height - 1);
    }

    [System.Runtime.InteropServices.DllImport("user32.dll")]
    private static extern IntPtr SendMessage(IntPtr hwnd, int msg, IntPtr w, IntPtr l);

    private Size MeasureBody(string text, int width) =>
        TextRenderer.MeasureText(text.Length == 0 ? " " : text, body.Font, new Size(width, int.MaxValue),
                                 TextFormatFlags.WordBreak | TextFormatFlags.TextBoxControl | TextFormatFlags.NoPrefix);

    private void Present(string title, string text, Rectangle caret, double seconds, bool exact, bool streaming, string? tag, bool closeOnSwitch)
    {
        var screen = Screen.FromRectangle(caret).WorkingArea;
        titleLabel.Text = title;
        bool hasTitle = title.Length > 0, hasCopy = copyText != null;   // 卡片还没显示时 Visible 都是 false，不能拿它算
        titleLabel.Visible = hasTitle;
        text = text.Replace("\r\n", "\n").Replace("\n", "\r\n");
        int closeSize = LogicalToDeviceUnits(28), edge = LogicalToDeviceUnits(6);
        closeLabel.Size = new Size(closeSize, closeSize);
        // 0.8.13：上下各 12、标题和正文之间 6（和 Mac 一样）；标题和正文左边对齐；右边留出 ✕
        int padV = LogicalToDeviceUnits(12), gap = LogicalToDeviceUnits(6);
        Padding = new Padding(LogicalToDeviceUnits(14), padV, closeSize + edge + LogicalToDeviceUnits(6), padV);
        titleLabel.Margin = new Padding(0, 0, 0, hasTitle ? gap : 0);
        body.Margin = new Padding(LogicalToDeviceUnits(2), 0, 0, 0);   // 标签的字自带 2 点左边距：正文也让 2 点，两行字左边对齐
        // 先按 460 宽排；太高就加宽（最宽 760、不超过屏幕的 90%）；还太高就固定高度、出滚动条
        int widest = Math.Min(LogicalToDeviceUnits(760), screen.Width * 9 / 10);
        int maxWidth = Math.Min(LogicalToDeviceUnits(460), widest);
        int maxBodyH = screen.Height * 45 / 100;
        Size measured;
        for (;;)
        {
            measured = MeasureBody(text, maxWidth);
            if (measured.Height <= maxBodyH || maxWidth >= widest) break;
            maxWidth = Math.Min(widest, maxWidth + LogicalToDeviceUnits(150));
        }
        // 文本框自己折行（和量出来的差一点）：先给宽度、放字，再问它实际几行，按行数定高度；太高就固定高度出滚动条
        _ = body.Handle;
        SendMessage(body.Handle, 0x00D3 /* EM_SETMARGINS */, (IntPtr)3 /* 左右 */, IntPtr.Zero);   // 不留内边距：和量的宽度一样
        body.ScrollBars = ScrollBars.None;
        body.Width = Math.Max(measured.Width, LogicalToDeviceUnits(80)) + LogicalToDeviceUnits(8);
        if (body.Text != text) body.Text = text;
        int lines = Math.Max(1, (int)SendMessage(body.Handle, 0x00BA /* EM_GETLINECOUNT */, IntPtr.Zero, IntPtr.Zero));
        int height = lines * body.Font.Height + LogicalToDeviceUnits(4);
        bool scroll = height > maxBodyH;
        if (scroll)
        {
            body.ScrollBars = ScrollBars.Vertical;
            body.Width += SystemInformation.VerticalScrollBarWidth;
            height = Math.Max(1, (maxBodyH - LogicalToDeviceUnits(4)) / body.Font.Height) * body.Font.Height + LogicalToDeviceUnits(4);   // 整行，不露半行
        }
        body.Height = height;
        // 一边生成一边显示、又长到要滚动：跟着最新的字
        if (streaming && scroll) { body.SelectionStart = body.TextLength; body.ScrollToCaret(); }
        else if (!streaming) body.Select(0, 0);
        // 「复制」在标题那一行、✕ 左边：标题别伸到它下面
        int copyW = hasCopy ? copyLabel.PreferredWidth : 0, copyGap = hasCopy ? LogicalToDeviceUnits(10) : 0;
        titleLabel.MaximumSize = new Size(Math.Max(LogicalToDeviceUnits(60), body.Width - copyW - copyGap), 0);
        stack.PerformLayout();
        var inner = stack.GetPreferredSize(Size.Empty);
        var size = new Size(inner.Width + Padding.Horizontal, inner.Height + Padding.Vertical);
        if (hasTitle) size.Width = Math.Max(size.Width, Padding.Left + titleLabel.PreferredWidth + copyGap + copyW + Padding.Right);
        size.Height = Math.Max(size.Height, closeSize + LogicalToDeviceUnits(12));
        size.Width = Math.Min(size.Width, screen.Width);
        size.Height = Math.Min(size.Height, screen.Height);
        // 字多就多显示一会儿（每 10 个字 1 秒，最多 60 秒）
        if (!exact) seconds = Math.Min(60, Math.Max(seconds, 3 + text.Length / 10.0));
        // 默认放在那段字（刚上屏的整段 / 选中的字 / 光标）下面；意思、译文卡片拖过就放在拖到的地方；正在拖的不动
        anchor = caret;
        Point at = dragging ? Location : (Follows(tag) ? Place.For(size) : null) ?? DefaultLocation(caret, size);
        Bounds = new Rectangle(at, size);
        bool fresh = !Visible || tag != this.tag;
        if (!Visible) Show();
        // ✕、「复制」和标题在同一条中线上（没有标题就对正文第一行）
        int rowH = hasTitle ? titleLabel.Height : body.Font.Height;
        int mid = Padding.Top + rowH / 2;
        closeLabel.Location = new Point(Width - closeSize - edge, Math.Max(2, mid - closeSize / 2));
        if (hasCopy) copyLabel.Location = new Point(closeLabel.Left - LogicalToDeviceUnits(4) - copyW, mid - copyLabel.Height / 2);
        closeLabel.BringToFront();
        copyLabel.BringToFront();
        Invalidate(true);
        this.streaming = streaming;
        this.tag = tag;
        this.closeOnSwitch = closeOnSwitch;
        remainingMs = seconds * 1000;
        lastPresentAt = lastTickAt = Environment.TickCount64;
        if (fresh)
        {
            foregroundAtShow = NativeMethods.GetForegroundWindow();
            // 刚弹出来时已经按着的键、鼠标不算
            escWasDown = Native.GetAsyncKeyState(0x1B) < 0;
            mouseWasDown = Native.GetAsyncKeyState(0x01) < 0 || Native.GetAsyncKeyState(0x02) < 0;
        }
        poll.Start();
    }
}

/// 0.8.6 译成外文后显示母语意思（回译浮条）。0.8.8 起输入法只送位置和译文，这里翻回母语、用同一张卡片一边收一边显示。
/// 原文、译文、意思都不写日志：只写多少字、显示几秒
internal static class MeaningCard
{
    private const string Tag = "meaning";
    private static int latest, hidden;

    public static async Task RunAsync(int seq, Rectangle at, Language native, string text, Language? from)
    {
        if (seq <= hidden) return;   // 收起比显示先到了
        latest = seq;
        bool Live() => latest == seq && seq > hidden;
        var title = from != null ? L.F("这句{0}的意思", from.Label) : L.T("这句的意思");
        Program.Ui.BeginInvoke(() => { if (Live()) Bubble.Show(title, L.T("正在核对意思…"), at, 20, exact: true, streaming: true, tag: Tag, closeOnSwitch: true); });
        long lastShown = 0;
        void Progress(string soFar)
        {
            long t = Environment.TickCount64;
            if (t - lastShown < 100 || soFar.Trim().Length == 0) return;
            lastShown = t;
            Program.Ui.BeginInvoke(() => { if (Live() && Bubble.ShownTag == Tag) Bubble.Show(title, soFar.Trim() + " …", at, 20, exact: true, streaming: true, tag: Tag, closeOnSwitch: true); });
        }
        try
        {
            var meaning = (await Translator.BackTranslateAsync(text, native, from, default, Progress)).Trim();
            if (meaning.Length == 0) throw new TranslateException("");
            double seconds = Math.Min(20, 8 + meaning.Length / 10.0);   // 和 Mac 一样：8 秒 + 每 10 个字 1 秒，最多 20 秒
            Program.Ui.BeginInvoke(() => { if (Live() && Bubble.ShownTag == Tag) Bubble.Show(title, meaning, at, seconds, exact: true, tag: Tag, closeOnSwitch: true); });
            Log.Write($"回译：{meaning.Length} 字，显示 {seconds:0} 秒");
        }
        catch (Exception e)
        {
            Program.Ui.BeginInvoke(() => { if (Live() && Bubble.ShownTag == Tag) Bubble.Show(title, L.T("没能核对意思"), at, 3, exact: true, tag: Tag, closeOnSwitch: true); });
            Log.Write($"回译：没成（{e.GetType().Name}）");
        }
    }

    /// 接着打字、回车、换输入框：输入法叫收起
    public static void Hide(int seq)
    {
        hidden = Math.Max(hidden, seq);
        Program.Ui.BeginInvoke(() => Bubble.HideTag(Tag));
    }
}

internal static class Help
{
    /// 0.8.14：键跟着设置里实际的键写（默认 Alt+数字、Alt+`），不写死
    public static void Show() => Bubble.Show(L.T("自由输入法 Typefly · Windows"), L.F("打拼音，空格或数字选词，单按 Shift 轮流换输入语言。\n看外文：在网页、聊天里选中外文，连按两下 Ctrl+C，鼠标旁就弹出中文意思。\n要发外文：打完中文按 {0} 马上译成那种语言上屏（设置 › 输入语言 里每种语言后面写着它的键），{1} 润色。刚上屏的一句紧接着按也能拿回来译。\n回复客人：先选中客人的话，再在回复框里用中文打你要回的要点，按 {0}（或点「回复」），会照客人的话写成回复，用你按的那种语言，直接上屏。\n选中输入框里的一段：按 {0} 直接换成外文，{1} 润色这段。\n润色：打完一句按 {1}，照设置里选的说话风格改好，回车上屏。\n语音：按住{2} 说话，松开就整理好上屏到光标处（第一次先在 设置 › 语音输入 里下载语音模型）；说完按 {0} 译成外文，或 {1} 润色。Windows 自带的 Win + H 也能用。\n截图：按 {3}（像微信截图），能画框、箭头、马赛克，提取文字、翻译、钉在屏幕上、保存。\n表情包：打一句心情按 ` 键，按数字拷贝，再 Ctrl + V 发出去。\nTab 和平常的输入法一样：有候选时选下一个，没在打字时照常给程序。\nAI 服务（Claude、ChatGPT 订阅等）、设置：右键任务栏上的「中」（或「英」）› 设置…", ImePrefs.TranslateKeysText, ImePrefs.PolishKeyLabel, Voice.KeyLabel(ImePrefs.VoiceKey), ImePrefs.ScreenshotKey.Vk == 0 ? L.T("截图快捷键") : ImePrefs.HotkeyText(ImePrefs.ScreenshotKey)), Caret.Last, 20);
}
