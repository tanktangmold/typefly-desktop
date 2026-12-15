using System.Drawing.Imaging;
using System.Runtime.InteropServices;

namespace Typefly;

/// 0.9.3 截图（和 Mac 1.0.79 一样，像微信截图）：按 Ctrl+Shift+A（设置里能改）→ 拍下所有屏幕定住 →
/// 鼠标停在窗口上框出窗口、点一下选它，或拖一块 → 画框、圈、箭头、画笔、文字、马赛克 → 拷贝、保存、钉在屏幕上、提取文字、翻译。
/// 放在后台程序里（不是扩展），全部免费；日志只写像素大小、字数，不写图、认出的字、译文
internal static class Screenshot
{
    private const int HotkeyId = 0x5459;   // "TY"
    private static (int Mods, int Vk) registered;
    /// 截图键被别的程序占着（RegisterHotKey 失败）：自检里提示换一个
    public static bool KeyBusy { get; private set; }
    private static ScreenshotForm? open;

    [DllImport("user32.dll")] private static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] private static extern bool RegisterHotKey(IntPtr hWnd, int id, uint mods, uint vk);
    [DllImport("user32.dll")] private static extern bool UnregisterHotKey(IntPtr hWnd, int id);

    /// 按设置里的键注册（启动时、改键后、一键修复后）
    public static void Register()
    {
        if (Program.Ui == null || !Program.Ui.IsHandleCreated) return;
        if (Program.Ui.InvokeRequired) { Program.Ui.BeginInvoke(Register); return; }
        var key = ImePrefs.ScreenshotKey;
        if (registered.Vk != 0) UnregisterHotKey(Program.Ui.Handle, HotkeyId);
        registered = (0, 0);
        KeyBusy = false;
        if (!ImePrefs.ScreenshotOn) { Log.Write("截图：快捷键关了（菜单里照样能截）"); return; }
        if (key.Vk == 0) { Log.Write("截图键：不用"); return; }
        uint mods = (uint)(((key.Mods & 4) != 0 ? 1 : 0) | ((key.Mods & 2) != 0 ? 2 : 0) | ((key.Mods & 1) != 0 ? 4 : 0)) | 0x4000;   // MOD_NOREPEAT
        if (RegisterHotKey(Program.Ui.Handle, HotkeyId, mods, (uint)key.Vk))
        {
            registered = key;
            Log.Write($"截图键：{ImePrefs.HotkeyText(key)}");
        }
        else
        {
            KeyBusy = true;
            Log.Write($"截图键 {ImePrefs.HotkeyText(key)} 被别的程序占用了（{Marshal.GetLastWin32Error()}）");
        }
    }

    public static void OnHotkey(int id) { if (id == HotkeyId) Start(); }

    /// 开始截图（快捷键、菜单里的「截图」）
    public static void Start()
    {
        if (open is { IsDisposed: false }) { open.Activate(); return; }
        try
        {
            var prev = GetForegroundWindow();
            var windows = WindowRects();   // 盖上去之前先读窗口位置
            var vs = SystemInformation.VirtualScreen;
            var shot = Capture(vs);
            Log.Write($"截图：开始 {vs.Width}×{vs.Height}，{windows.Count} 个窗口");
            open = new ScreenshotForm(shot, vs, windows, prev);
            open.FormClosed += (_, _) => open = null;
            open.Show();
            open.Activate();
            Native.SetForegroundWindow(open.Handle);
        }
        catch (Exception e)
        {
            Log.Write($"截图：截不了屏幕（{e.GetType().Name}{(e is System.ComponentModel.Win32Exception w ? $" {w.NativeErrorCode}" : "")}）");
            Bubble.Show(L.T("截图"), CaptureError(e), new Rectangle(Cursor.Position, new Size(1, 22)), 6, exact: true);
        }
    }

    /// 拍屏失败时说清原因（不出整屏图了事）
    internal static string CaptureError(Exception e) => e switch
    {
        System.ComponentModel.Win32Exception { NativeErrorCode: 6 or 5 } => L.T("截不了屏幕：电脑锁着或在切换用户，解锁后再按一次"),
        OutOfMemoryException or ArgumentException => L.T("截不了屏幕：屏幕太大、内存不够，关掉几个程序再试"),
        _ => L.F("截不了屏幕：{0}", e.Message),
    };

    /// 整个虚拟屏幕（所有显示器，原分辨率，不带鼠标）。
    /// 0.9.8 修：以前用 Graphics.CopyFromScreen(SourceCopy | CaptureBlt)，.NET 把两个值合起来当成无效参数，每次都报
    /// InvalidEnumArgumentException，按快捷键根本出不来框选那一层。现在直接用 GDI 的 BitBlt（SRCCOPY | CAPTUREBLT，分层窗口也拍进去）
    public static Bitmap Capture(Rectangle vs)
    {
        IntPtr screen = GetDC(IntPtr.Zero);
        if (screen == IntPtr.Zero) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
        IntPtr mem = IntPtr.Zero, hbmp = IntPtr.Zero, old = IntPtr.Zero;
        try
        {
            mem = CreateCompatibleDC(screen);
            hbmp = CreateCompatibleBitmap(screen, vs.Width, vs.Height);
            if (mem == IntPtr.Zero || hbmp == IntPtr.Zero) throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
            old = SelectObject(mem, hbmp);
            if (!BitBlt(mem, 0, 0, vs.Width, vs.Height, screen, vs.Left, vs.Top, SRCCOPY | CAPTUREBLT))
                throw new System.ComponentModel.Win32Exception(Marshal.GetLastWin32Error());
            SelectObject(mem, old);
            old = IntPtr.Zero;
            using var raw = Image.FromHbitmap(hbmp);
            var bmp = new Bitmap(vs.Width, vs.Height, PixelFormat.Format32bppPArgb);
            using (var g = Graphics.FromImage(bmp)) { g.CompositingMode = System.Drawing.Drawing2D.CompositingMode.SourceCopy; g.DrawImageUnscaled(raw, 0, 0); }
            return bmp;
        }
        finally
        {
            if (old != IntPtr.Zero) SelectObject(mem, old);
            if (hbmp != IntPtr.Zero) DeleteObject(hbmp);
            if (mem != IntPtr.Zero) DeleteDC(mem);
            ReleaseDC(IntPtr.Zero, screen);
        }
    }

    private const int SRCCOPY = 0x00CC0020, CAPTUREBLT = 0x40000000;
    [DllImport("user32.dll", SetLastError = true)] private static extern IntPtr GetDC(IntPtr hWnd);
    [DllImport("user32.dll")] private static extern int ReleaseDC(IntPtr hWnd, IntPtr hdc);
    [DllImport("gdi32.dll", SetLastError = true)] private static extern IntPtr CreateCompatibleDC(IntPtr hdc);
    [DllImport("gdi32.dll", SetLastError = true)] private static extern IntPtr CreateCompatibleBitmap(IntPtr hdc, int w, int h);
    [DllImport("gdi32.dll")] private static extern IntPtr SelectObject(IntPtr hdc, IntPtr obj);
    [DllImport("gdi32.dll", SetLastError = true)] private static extern bool BitBlt(IntPtr dst, int x, int y, int w, int h, IntPtr src, int sx, int sy, int rop);
    [DllImport("gdi32.dll")] private static extern bool DeleteObject(IntPtr obj);
    [DllImport("gdi32.dll")] private static extern bool DeleteDC(IntPtr hdc);

    // MARK: 窗口位置（鼠标停在上面时框出来）

    [DllImport("user32.dll")] private static extern bool EnumWindows(EnumProc proc, IntPtr lParam);
    private delegate bool EnumProc(IntPtr hWnd, IntPtr lParam);
    [DllImport("user32.dll")] private static extern bool IsWindowVisible(IntPtr hWnd);
    [DllImport("user32.dll")] private static extern bool IsIconic(IntPtr hWnd);
    [DllImport("user32.dll")] private static extern int GetWindowLong(IntPtr hWnd, int index);
    [DllImport("user32.dll")] private static extern bool GetWindowRect(IntPtr hWnd, out RECT r);
    [DllImport("user32.dll")] private static extern uint GetWindowThreadProcessId(IntPtr hWnd, out uint pid);
    [DllImport("dwmapi.dll")] private static extern int DwmGetWindowAttribute(IntPtr hwnd, int attr, out RECT value, int size);
    [DllImport("dwmapi.dll")] private static extern int DwmGetWindowAttribute(IntPtr hwnd, int attr, out int value, int size);
    [StructLayout(LayoutKind.Sequential)] private struct RECT { public int Left, Top, Right, Bottom; }

    /// 从最上面往下：看得见、没最小化、没被系统藏起来的窗口（屏幕坐标）。最后加上每块屏幕（点在桌面上 = 选整块屏）
    public static List<Rectangle> WindowRects()
    {
        var list = new List<Rectangle>();
        uint me = (uint)Environment.ProcessId;
        EnumWindows((h, _) =>
        {
            if (!IsWindowVisible(h) || IsIconic(h)) return true;
            if (DwmGetWindowAttribute(h, 14 /* DWMWA_CLOAKED */, out int cloaked, 4) == 0 && cloaked != 0) return true;
            GetWindowThreadProcessId(h, out var pid);
            if (pid == me) return true;
            int ex = GetWindowLong(h, -20);
            if ((ex & 0x20) != 0) return true;   // WS_EX_TRANSPARENT：点不到的那种
            RECT r;
            if (DwmGetWindowAttribute(h, 9 /* DWMWA_EXTENDED_FRAME_BOUNDS */, out r, Marshal.SizeOf<RECT>()) != 0 && !GetWindowRect(h, out r)) return true;
            var rect = Rectangle.FromLTRB(r.Left, r.Top, r.Right, r.Bottom);
            if (rect.Width < 40 || rect.Height < 24) return true;
            list.Add(rect);
            return true;
        }, IntPtr.Zero);
        foreach (var s in Screen.AllScreens) list.Add(s.Bounds);
        return list;
    }

    // MARK: 拷贝、保存

    /// 拷贝：PNG（保留透明、清晰）+ 普通位图（老程序认这个）
    public static void Copy(Bitmap img)
    {
        var data = new DataObject();
        using var png = new MemoryStream();
        img.Save(png, ImageFormat.Png);
        data.SetData("PNG", false, new MemoryStream(png.ToArray()));
        data.SetImage(img);
        Clipboard.SetDataObject(data, true, 5, 60);
    }

    /// 存到设置里选的文件夹（默认桌面）：截图 yyyy-MM-dd HH.mm.ss.png，同名加 2、3…
    public static string Save(Bitmap img, DateTime? at = null)
    {
        var dir = ImePrefs.ScreenshotFolder;
        Directory.CreateDirectory(dir);
        var name = L.T("截图") + " " + (at ?? DateTime.Now).ToString("yyyy-MM-dd HH.mm.ss");
        var path = Path.Combine(dir, name + ".png");
        for (int i = 2; File.Exists(path); i++) path = Path.Combine(dir, $"{name} {i}.png");
        img.Save(path, ImageFormat.Png);
        return path;
    }

    public static void ShowSaved(string path, Point near) =>
        Bubble.Show(L.T("已保存"), path, new Rectangle(near, new Size(1, 22)), 5, exact: true);

    public static void ShowSaveError(Exception e, Point near) =>
        Bubble.Show(L.T("保存不了"), e.Message, new Rectangle(near, new Size(1, 22)), 6, exact: true);
}

/// 钉在屏幕上的截图：拖动移动、滚轮缩放（0.2～5 倍）、双击或 Esc 关闭、右键拷贝 / 保存 / 关闭
internal sealed class PinForm : Form
{
    private readonly Bitmap image;
    private double zoom = 1;
    private Point? dragFrom;
    private Point formFrom;

    public PinForm(Bitmap image, Point at)
    {
        this.image = image;
        FormBorderStyle = FormBorderStyle.None;
        ShowInTaskbar = false;
        TopMost = true;
        StartPosition = FormStartPosition.Manual;
        AutoScaleMode = AutoScaleMode.None;
        DoubleBuffered = true;
        KeyPreview = true;
        Bounds = new Rectangle(at, image.Size);
        BackColor = Color.White;
        var tips = new ToolTip { InitialDelay = 600 };
        tips.SetToolTip(this, L.T("拖动移动 · 滚轮缩放 · 双击或 Esc 关闭 · 右键拷贝、保存"));
        var menu = Ui.Menu();
        menu.Items.Add(L.T("拷贝"), null, (_, _) => { Screenshot.Copy(image); });
        menu.Items.Add(L.T("保存"), null, (_, _) =>
        {
            try { Screenshot.ShowSaved(Screenshot.Save(image), Location); }
            catch (Exception e) { Screenshot.ShowSaveError(e, Location); }
        });
        menu.Items.Add(L.T("关闭"), null, (_, _) => Close());
        ContextMenuStrip = menu;
        MouseDown += (_, e) => { if (e.Button == MouseButtons.Left) { dragFrom = Cursor.Position; formFrom = Location; } };
        MouseMove += (_, _) => { if (dragFrom is { } d) Location = new Point(formFrom.X + Cursor.Position.X - d.X, formFrom.Y + Cursor.Position.Y - d.Y); };
        MouseUp += (_, _) => dragFrom = null;
        DoubleClick += (_, _) => Close();
        KeyDown += (_, e) => { if (e.KeyCode == Keys.Escape) Close(); };
        MouseWheel += (_, e) => Zoom(e.Delta > 0 ? 1.1 : 1 / 1.1, Cursor.Position);
        FormClosed += (_, _) => image.Dispose();
    }

    protected override CreateParams CreateParams
    {
        get
        {
            var cp = base.CreateParams;
            cp.ClassStyle |= 0x20000;   // 阴影
            cp.ExStyle |= 0x80;         // 不进 Alt+Tab
            return cp;
        }
    }

    protected override void WndProc(ref Message m)
    {
        if (m.Msg == 0x02E0) return;   // WM_DPICHANGED：拖到别的屏幕不要自动缩放
        base.WndProc(ref m);
    }

    /// 以鼠标为中心缩放
    public void Zoom(double factor, Point around)
    {
        double z = Math.Clamp(zoom * factor, 0.2, 5);
        if (Math.Abs(z - zoom) < 1e-6) return;
        double fx = (around.X - Left) / (double)Width, fy = (around.Y - Top) / (double)Height;
        zoom = z;
        int w = Math.Max(8, (int)(image.Width * zoom)), h = Math.Max(8, (int)(image.Height * zoom));
        Bounds = new Rectangle((int)(around.X - fx * w), (int)(around.Y - fy * h), w, h);
        Invalidate();
    }

    public double Scale => zoom;

    protected override void OnPaint(PaintEventArgs e)
    {
        e.Graphics.InterpolationMode = zoom >= 1 ? System.Drawing.Drawing2D.InterpolationMode.NearestNeighbor : System.Drawing.Drawing2D.InterpolationMode.HighQualityBicubic;
        e.Graphics.PixelOffsetMode = System.Drawing.Drawing2D.PixelOffsetMode.Half;
        e.Graphics.DrawImage(image, ClientRectangle);
        using var pen = new Pen(Color.FromArgb(200, 26, 173, 25), 1);
        e.Graphics.DrawRectangle(pen, 0, 0, Width - 1, Height - 1);
    }
}
