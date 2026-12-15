using System.Diagnostics;
using System.Net.Http.Headers;
using System.Runtime.InteropServices;
using System.Text.Json.Nodes;

namespace Typefly;

/// 设置面板：点任务栏上自由输入法的图标，从图标上方弹出（像 Mac 菜单栏、Win11 快速设置）。
/// 没有标题栏和关闭按钮，不占任务栏；点别处就收起，改了马上存，收起不影响输入法。内容和 Mac 版 SettingsWindow 一致
internal sealed class SettingsPanel : Form
{
    private static SettingsPanel? current;
    private static Point? lastAnchor;

    /// 开发检查用：在屏幕外画一份面板存成图片（不弹到前面、不抢焦点）
    /// 每一页画一张（typefly-panel-lang.png、-translate.png…）；一页放不下的往下滚着再画（-lang-2.png…）。不改用户停在哪一页
    public static void Snapshot(string path)
    {
        var p = new SettingsPanel { snapshot = true, Location = new Point(-32000, -32000) };
        p.Rebuild();
        p.Show();
        p.Size = new Size(p.PanelWidth, p.Px(660));
        string stem = Path.ChangeExtension(path, null);
        foreach (var id in ImePrefs.SettingsPages)
        {
            p.page = id;
            p.Rebuild();
            p.PerformLayout();
            p.stack.PerformLayout();
            for (int i = 0; i < 4; i++) { Application.DoEvents(); Thread.Sleep(10); }
            int view = Math.Max(1, p.stack.ClientSize.Height - p.Px(40));
            for (int part = 0; part < 6; part++)
            {
                p.stack.AutoScrollPosition = new Point(0, part * view);
                Application.DoEvents();
                using var bmp = new Bitmap(p.Width, p.Height);
                p.DrawToBitmap(bmp, new Rectangle(Point.Empty, p.Size));
                bmp.Save($"{stem}-{id}{(part == 0 ? "" : $"-{part + 1}")}.png", System.Drawing.Imaging.ImageFormat.Png);
                if (part * view >= p.stack.ContentHeight - p.stack.ClientSize.Height) break;   // 这一张已经到底
            }
        }
        p.Close();
        p.Dispose();
    }

    private bool snapshot;
    protected override bool ShowWithoutActivation => snapshot;

#if BUBBLE_TEST
    /// 0.9.5 --voice-settings-test：语音输入这一节（测试用注册表键，屏幕外的面板）：位置、总开关、两种识别方式、
    /// 按键查重、不能用的键、没准备好时的提示（只剩本机模型）；截一张图
    public static void VoiceTest(string outDir)
    {
        Directory.CreateDirectory(outDir);
        var log = new System.Text.StringBuilder();
        int fails = 0;
        void Check(string name, bool ok, string got = "") { log.AppendLine($"{(ok ? "PASS" : "FAIL")} {name}{(got.Length > 0 ? "  · " + got : "")}"); if (!ok) fails++; }
        const string testKey = @"Software\TypeflyTestVoice";
        Microsoft.Win32.Registry.CurrentUser.DeleteSubKeyTree(testKey, false);
        ImePrefs.UseKeyForTest(testKey);
        using (var k = Microsoft.Win32.Registry.CurrentUser.CreateSubKey(testKey))
            k.SetValue("InputModes", "hans,ja,en");
        var p = new SettingsPanel { snapshot = true, Location = new Point(-32000, -32000) };
        p.Rebuild();
        p.Show();
        p.Size = new Size(p.PanelWidth, p.Px(660));
        p.PerformLayout();
        Pump();
        // 0. 左右分栏：左边六类（和 Mac 叫法一致），默认第一页；换页记住；iPhone 卡片在左栏最下面
        var names = p.nav.Items.Select(x => x.Text).ToArray();
        Check("six categories", string.Join("/", names) == string.Join("/", new[] { L.T("输入语言"), L.T("翻译与润色"), L.T("语音输入"), L.T("截图"), L.T("AI 服务"), L.T("帮助与修复") }), string.Join("/", names));
        Check("first open = 输入语言", p.page == "lang" && p.nav.Selected == "lang");
        Check("phone card at the bottom of the left column", p.phone.Parent == p.side && p.phone.Bottom > p.side.Height - p.Px(40) && p.phone.Top > p.nav.Bottom, $"phone {p.phone.Bounds} nav bottom {p.nav.Bottom} side h {p.side.Height}");
        Check("right side shows only this page", !p.stack.Controls.OfType<Caption>().Any(c => c.Text == L.T("语音输入") || c.Text == L.T("截图")));
        foreach (var id in ImePrefs.SettingsPages)
        {
            p.ShowPage(id);
            Pump();
            Check($"page {id}: has content", p.stack.Controls.Count > 2, $"content height {p.stack.ContentHeight}, one screen {p.stack.ClientSize.Height}{(p.stack.ContentHeight <= p.stack.ClientSize.Height ? " (fits)" : " (scrolls)")}");
        }
        p.ShowPage("shot");
        Pump();
        var shotRows = p.stack.Controls.OfType<Card>().SelectMany(c => c.Controls.OfType<Row>()).ToList();
        Check("screenshot page: switch, key, folder, take now", shotRows.Any(r => r.Title == L.T("用快捷键截图") && r.Accessory is Toggle) && shotRows.Any(r => r is HotkeyRow && r.Title == L.T("截图快捷键"))
              && shotRows.Any(r => r.Title == L.T("保存到")) && shotRows.Any(r => r.Title == L.T("现在截图")), string.Join(" / ", shotRows.Select(r => r.Title)));
        var shotToggle = (Toggle)shotRows.First(r => r.Title == L.T("用快捷键截图")).Accessory!;
        shotToggle.Value = false; shotToggle.RaiseChanged();
        Check("screenshot switch off", !ImePrefs.ScreenshotOn);
        shotToggle.Value = true; shotToggle.RaiseChanged();
        Check("screenshot switch on", ImePrefs.ScreenshotOn);
        p.ShowPage("voice");
        Pump();
        Check("page remembered", ImePrefs.SettingsPage == "voice");
        var p2 = new SettingsPanel { snapshot = true, Location = new Point(-32000, -32000) };
        p2.Rebuild();
        Check("reopened panel starts on remembered page", p2.page == "voice" && p2.voiceCard != null);
        p2.Dispose();
        // 自检的问题：哪一页都在右边最上面
        if (Health.Check().Count > 0)
            foreach (var id in ImePrefs.SettingsPages)
            {
                p.ShowPage(id);
                Check($"alerts on top of page {id}", p.stack.Controls[0] is Caption c0 && c0.Text == L.T("自检发现问题") && p.nav.Dot == "help");
            }
        NoAlertsForTest = true;
        p.page = "";
        p.ShowPage("voice");
        Pump();
        // 1. 语音输入页：卡片在最上面（不用往下拖）
        Check("voice card at the top of its page", p.voiceCard != null && p.voiceCard.Top < p.Px(120), $"top={p.voiceCard?.Top}");
        var rows = p.voiceCard!.Controls.OfType<Row>().ToList();
        Check("master switch row", rows.Count > 0 && rows[0].Title == L.T("语音输入") && rows[0].Accessory is Toggle, rows.FirstOrDefault()?.Title ?? "");
        Check("local engine by default: model row + download", rows.Contains(p.voiceModelRow) && rows.Contains(p.voiceModelAction), string.Join(" / ", rows.Select(r => r.Title)));
        Check("polish switch, says it uses AI once more", rows.Any(r => r.Title == L.T("说完让 AI 整理一遍") && r.Detail != null && r.Detail.Contains("AI")));
        Check("polish default on (local)", ImePrefs.VoicePolish);
        Shot("voice-local.png");
        // 2. 没下载模型时按住说话：说清楚去哪里下载，不拿别的识别凑合
        var msg = Voice.TestNotReady();
        Check("not ready: says download the model", Asr.Downloaded || (msg != null && msg.Contains(L.T("语音输入还没准备好"))), msg ?? "(no message)" + (Asr.Downloaded ? "（这台电脑已有模型，跳过）" : ""));
        // 3. 0.9.10：识别方式两种，默认本机模型；没有老的「Windows 自带识别」
        rows = p.voiceCard!.Controls.OfType<Row>().ToList();
        Check("engine picker: local model or Windows online (trial), default local", rows.Any(r => r.Title == L.T("识别方式")) && !ImePrefs.VoiceOnline && rows.Contains(p.voiceModelRow) && !p.voiceCaption.Text.Contains("自带识别"), string.Join(" / ", rows.Select(r => r.Title)));
        // 4. 换成 Windows 联网识别：模型行换成检查行，检查有结果（不开麦克风）
        ImePrefs.VoiceOnline = true;
        p.onlineChecked = false;
        p.BuildVoice();
        var until = Environment.TickCount64 + 20000;
        while (p.onlineRow.Value == L.T("正在检查…") && Environment.TickCount64 < until) Pump();
        rows = p.voiceCard!.Controls.OfType<Row>().ToList();
        Check("online: check row, no model rows", rows.Contains(p.onlineRow) && !rows.Contains(p.voiceModelRow), string.Join(" / ", rows.Select(r => r.Title)));
        Check("online: check finished", p.onlineRow.Value is { } v && v != L.T("正在检查…"), $"{p.onlineRow.Value} · {p.onlineProblem}");
        Check("online: says audio goes to Microsoft via Windows", p.voiceCaption.Text.Contains("微软") || p.voiceCaption.Text.Contains("Microsoft"), p.voiceCaption.Text);
        Shot("voice-online.png");
        ImePrefs.VoiceOnline = false;
        p.BuildVoice();
        Pump();
        p.Rebuild();
        Pump();
        rows = p.voiceCard!.Controls.OfType<Row>().ToList();
        Check("whole-page rebuild keeps model rows usable", !p.voiceModelRow.IsDisposed && p.voiceModelRow.Height > 0 && p.voiceModelAction.Height > 0 && p.voiceModelRow.Parent == p.voiceCard, $"h={p.voiceModelRow.Height}");
        // 5. 改按住说话的键：不能用的键说原因；能用的改上；和翻译键查重
        var keyRow = p.voiceKeyRow!;
        keyRow.Got(0x77);   // F8
        Check("F8 refused with reason", ImePrefs.VoiceKey == 0xA5 && keyRow.Detail != null, keyRow.Detail ?? "");
        p.voiceKeyRow!.Got(0xA3);
        Check("right ctrl accepted", ImePrefs.VoiceKey == 0xA3);
        p.voiceKeyRow!.Got(0x08);
        Check("backspace = back to right alt", ImePrefs.VoiceKey == 0xA5);
        ImePrefs.SetLangKey("ja", (4, 0x74));   // Alt+F5 译成日文
        ImePrefs.SetVoiceKey(0x74);
        Check("voice key F5 → translate key Alt+F5 cleared", ImePrefs.VoiceKey == 0x74 && !ImePrefs.LangKeyList().Any(x => x.Key.Vk == 0x74));
        ImePrefs.SetLangKey("ja", (4, 0x74));
        Check("translate key Alt+F5 again → voice key back to right alt", ImePrefs.VoiceKey == 0xA5 && ImePrefs.LangKeyList().Any(x => x.Key == (4, 0x74)));
        ImePrefs.SetVoiceKey(0x7B);
        ImePrefs.SetScreenshotKey((3, 0x7B));
        Check("screenshot Ctrl+Shift+F12 → voice key back to right alt", ImePrefs.VoiceKey == 0xA5);
        ImePrefs.SetVoiceKey(0x7B);
        Check("voice F12 → screenshot key cleared", ImePrefs.ScreenshotKey.Vk == 0);
        ImePrefs.ResetKeys();
        Check("reset keys → right alt, Ctrl+Shift+A", ImePrefs.VoiceKey == 0xA5 && ImePrefs.ScreenshotKey == (3, 'A'));
        // 6. 总开关
        var master = (Toggle)p.voiceCard!.Controls.OfType<Row>().First().Accessory!;
        master.Value = false; master.RaiseChanged();
        Check("master switch off", !ImePrefs.VoiceOn);
        master.Value = true; master.RaiseChanged();
        Check("master switch on", ImePrefs.VoiceOn);
        log.AppendLine(fails == 0 ? "ALL PASS" : $"{fails} FAIL");
        File.WriteAllText(Path.Combine(outDir, "voice-settings.txt"), log.ToString());
        p.Close();
        p.Dispose();
        Microsoft.Win32.Registry.CurrentUser.DeleteSubKeyTree(testKey, false);

        void Shot(string name)
        {
            Pump();
            int y = p.voiceCard!.Top - p.stack.AutoScrollPosition.Y - p.Px(40);
            p.stack.AutoScrollPosition = new Point(0, Math.Max(0, y));
            Pump();
            using var bmp = new Bitmap(p.Width, p.Height);
            p.DrawToBitmap(bmp, new Rectangle(Point.Empty, p.Size));
            bmp.Save(Path.Combine(outDir, name), System.Drawing.Imaging.ImageFormat.Png);
        }
        static void Pump() { for (int i = 0; i < 6; i++) { Application.DoEvents(); Thread.Sleep(15); } }
    }

    /// 用户：改快捷键时设置页一闪一闪。在测试用的注册表键上，屏幕外开一个面板，照用户的操作改一次，
    /// 数这一下新建了几行、画了几次、整页排了几遍、窗口挪 / 变了几次大小、花了多久
    public static void FlickerTest(string outFile)
    {
        var log = new System.Text.StringBuilder();
        const string testKey = @"Software\TypeflyTestFlicker";
        Microsoft.Win32.Registry.CurrentUser.DeleteSubKeyTree(testKey, false);
        ImePrefs.UseKeyForTest(testKey);
        using (var k = Microsoft.Win32.Registry.CurrentUser.CreateSubKey(testKey))
            k.SetValue("InputModes", "hans,ja,en");
        var p = new SettingsPanel { snapshot = true, Location = new Point(200, 200) };
        p.Rebuild();
        p.Show();
        p.parked = false;
        p.placedAt = new Point(900, 1000);
        p.stack.PerformLayout();
        p.Place(p.placedAt);
        Pump();
        int moves = 0;
        p.Move += (_, _) => moves++;
        p.Resize += (_, _) => moves++;
        void Run(string name, Action act)
        {
            Pump();
            Ui.Created = Ui.Paints = Ui.StackLayouts = 0; moves = 0;
            var sw = System.Diagnostics.Stopwatch.StartNew();
            act();
            Pump();
            log.AppendLine($"{name}: created={Ui.Created} paints={Ui.Paints} pageLayouts={Ui.StackLayouts} moves={moves} ms={sw.ElapsedMilliseconds}");
        }
        HotkeyRow Lang(int i) => p.hotkeyCard.Controls.OfType<HotkeyRow>().ElementAt(i);
        int ja = InputLanguages.All.ToList().FindIndex(m => m.Tag == "ja");
        string before = Lang(ja).Value ?? "";
        Run("change a translate key", () => Lang(ja).AssignForTest(Keys.Alt | Keys.D7));
        log.AppendLine($"  row now shows: {Lang(ja).Value} (want Alt+7)");
        Run("change it back", () => Lang(ja).AssignForTest(Keys.Alt | Keys.D2));
        log.AppendLine($"  row now shows: {Lang(ja).Value} (was {before})");
        var t = p.hotkeyCard.Controls.OfType<HotkeyRow>().Select(r => r.Accessory).OfType<Toggle>().ToList();
        int off = InputLanguages.All.ToList().FindIndex(m => !InputLanguages.IsOn(m));
        Run("turn a language on", () => { t[off].Value = true; t[off].RaiseChanged(); });
        log.AppendLine($"  turned-on row: {Lang(off).Value} key-button={Lang(off).ValueAsKey}");
        t = p.hotkeyCard.Controls.OfType<HotkeyRow>().Select(r => r.Accessory).OfType<Toggle>().ToList();
        Run("turn it off again", () => { t[off].Value = false; t[off].RaiseChanged(); });
        log.AppendLine($"  turned-off row: {Lang(off).Value} key-button={Lang(off).ValueAsKey}");
        Run("switch page → 翻译与润色", () => p.ShowPage("translate"));
        Run("polish key", () => p.polishRow!.AssignForTest(Keys.Alt | Keys.Oemtilde));
        Run("switch page → 语音输入", () => p.ShowPage("voice"));
        Run("voice key pick (voice card only)", () => p.voiceKeyRow!.Got(0xA3));
        Run("voice engine → Windows online (voice card only)", () => { ImePrefs.VoiceOnline = true; p.onlineChecked = true; p.BuildVoice(); });
        Run("voice engine → local (voice card only)", () => { ImePrefs.VoiceOnline = false; p.BuildVoice(); });
        Run("whole page rebuild", () => p.Rebuild());
        using (var bmp = new Bitmap(p.Width, p.Height)) { p.DrawToBitmap(bmp, new Rectangle(Point.Empty, p.Size)); bmp.Save(Path.ChangeExtension(outFile, ".png")); }
        p.Close();
        Microsoft.Win32.Registry.CurrentUser.DeleteSubKeyTree(testKey, false);
        File.WriteAllText(outFile, log.ToString());

        static void Pump() { for (int i = 0; i < 6; i++) { Application.DoEvents(); Thread.Sleep(15); } }
    }
#endif

    /// 0.7.6（用户：点图标出设置特别慢）：后台程序启动几秒后先在屏幕外把面板建好、画一次（不抢焦点），
    /// 第一次点图标时就不用再建几百个控件、编译界面代码
    public static void Prewarm()
    {
        if (current != null && !current.IsDisposed) return;
        var sw = Stopwatch.StartNew();
        try
        {
            var p = new SettingsPanel { snapshot = true, Location = Away };
            p.Rebuild();
            p.Fit(lastAnchor);
            p.Show();   // 0.7.9：一直开着、停在屏幕外（不抢焦点）；点图标时挪回来就行，不用重新显示、重画
            p.stack.PerformLayout();
            using (var bmp = new Bitmap(Math.Max(1, p.Width), Math.Max(1, p.Height))) p.DrawToBitmap(bmp, new Rectangle(Point.Empty, p.Size));
            p.snapshot = false;
            p.parked = true;
            p.built = Environment.TickCount64;
            current = p;
            Log.Write($"设置面板：预先建好 {sw.ElapsedMilliseconds} ms");
        }
        catch (Exception e) { Log.Write($"设置面板：预先建不了（{e.Message}）"); }
    }

    private long built;

    /// anchor：点图标时鼠标的位置（屏幕坐标）；没有就放在右下角。clickAt：输入法收到点击的时间（TickCount64，量多慢用）
    public static void ShowAt(Point? anchor, long clickAt = 0)
    {
        var sw = Stopwatch.StartNew();
        long received = clickAt > 0 ? Environment.TickCount64 - clickAt : -1;
        if (anchor != null) lastAnchor = anchor;
        // 先把窗口拿出来（已经建好的内容），再在下一轮刷新内容：点击后马上看到面板
        bool fresh = current == null || current.IsDisposed;
        if (fresh)
        {
            current = new SettingsPanel();
            current.Rebuild();
            current.built = Environment.TickCount64;
        }
        long buildMs = sw.ElapsedMilliseconds;
        current.placedAt = anchor ?? lastAnchor;
        bool wasParked = current.parked && current.Visible;
        current.parked = false;
        if (wasParked)
        {
            // 0.7.9（0.7.8 实测：收起后再显示要 0.9 秒，都花在重新显示、重画上）：停在屏幕外的面板挪回来
            current.Place(current.placedAt);
        }
        else
        {
            if (!current.Visible) { current.Opacity = 0; current.Show(); }
            current.stack.PerformLayout();
            current.Place(current.placedAt);
            current.Opacity = 1;
        }
        long placeMs = sw.ElapsedMilliseconds;
        current.Activate();
        Native.SetForegroundWindow(current.Handle);
        current.UpdateStatus();
        current.Update();
        current.shownAt = Environment.TickCount64;
        current.outside.Start();
        Log.Write($"设置面板：点击到收到 {received} ms，建 {buildMs} ms，摆好 {placeMs} ms，出窗口 {sw.ElapsedMilliseconds} ms" +
                  (fresh ? "（新建）" : wasParked ? "（从屏幕外挪回）" : "（重新显示）"));
    }

    /// 0.9.5 菜单「语音输入…」「截图」设置等：打开设置，直接到那一页
    public static void ShowPageAt(Point? anchor, string id)
    {
        ShowAt(anchor);
        current?.ShowPage(id);
    }

    private static readonly Point Away = new(-32000, -32000);
    private bool parked;
    /// 用户看得到（停在屏幕外不算）
    private bool IsOpen => Visible && !parked;

    /// 收起 = 停到屏幕外（窗口一直开着、画好了），顺手把内容刷新好，下次点开直接挪回来
    private void ParkOffscreen()
    {
        if (IsDisposed) return;
        parked = true;
        if (!Visible) { snapshot = true; Location = Away; Show(); snapshot = false; }   // 不抢焦点
        else Location = Away;
        BeginInvoke(() =>
        {
            if (IsDisposed || !parked) return;
            var t = Stopwatch.StartNew();
            Rebuild();   // 别处改过的设置（默认输入法、AI 账号状态…）
            stack.PerformLayout();
            Fit(placedAt ?? lastAnchor);
            built = Environment.TickCount64;
            Log.Write($"设置面板：收起后在屏幕外刷新内容 {t.ElapsedMilliseconds} ms");
        });
    }

    /// 点同一个图标第二下：开着就收起
    public static void ToggleAt(Point? anchor, long clickAt = 0)
    {
        if (current is { IsDisposed: false, IsOpen: true } && Environment.TickCount64 - current.hiddenAt > 500) { current.HidePanel(); return; }
        if (current != null && Environment.TickCount64 - current.hiddenAt < 500) return;   // 刚因为点图标失去焦点收起：这一下就是想关
        ShowAt(anchor, clickAt);
    }

    private static AppSettings S => AppSettings.Shared;

    private readonly Stack stack = new();
    private readonly Panel header = new();
    // 0.9.5 左栏：分类 + 最下面的 iPhone 版小卡片
    private readonly Panel side = new();
    private readonly SideNav nav = new();
    private readonly PhoneCard phone = new();
    private string page = ImePrefs.SettingsPage;
    private readonly Label subtitle = new();
    private long hiddenAt, shownAt;
    private readonly System.Windows.Forms.Timer outside = new() { Interval = 60 };

    [DllImport("user32.dll")]
    private static extern short GetAsyncKeyState(int key);
    private Point? placedAt;
    private bool loading;

    // AI 服务
    private readonly Card providerCard = new();
    private readonly Caption statusCaption = new("", false);
    private readonly Caption errorCaption = new("", false) { ForeColor = Ui.Red };
    private static List<(string Id, string Name)> chatgptModels = new();
    private static List<string> presetModels = new();
    private static CancellationTokenSource? signIn;
    private readonly Caption signInCaption = new("", false);
    // 用量
    private int usagePeriod = 1;   // 0 今天 1 本月 2 全部
    private readonly Card usageCard = new();
    // 试一下
    private readonly Caption testCaption = new("", false);

    private SettingsPanel()
    {
        FormBorderStyle = FormBorderStyle.None;
        ShowInTaskbar = false;
        TopMost = true;
        StartPosition = FormStartPosition.Manual;
        AutoScaleMode = AutoScaleMode.None;
        BackColor = Ui.Page;
        Font = Ui.Body();
        KeyPreview = true;
        Text = L.T("自由输入法 Typefly · 设置");
        try
        {
            using var s = typeof(SettingsPanel).Assembly.GetManifestResourceStream("Typefly.ico");
            if (s != null) Icon = new Icon(s);
        }
        catch { }

        BuildHeader();
        BuildSide();
        stack.Dock = DockStyle.Fill;
        Controls.Add(stack);
        Controls.Add(side);
        Controls.Add(header);
        Size = new Size(PanelWidth, this.Px(660));

        Deactivate += (_, _) => { if (!loading) HidePanel(); };
        // 万一 Windows 没让面板拿到焦点（就收不到 Deactivate）：自己看鼠标有没有点在面板外面
        outside.Tick += (_, _) =>
        {
            if (!IsOpen || snapshot) { outside.Stop(); return; }
            bool down = (GetAsyncKeyState(0x01) & 0x8000) != 0 || (GetAsyncKeyState(0x02) & 0x8000) != 0;
            if (down && Ui.OpenMenus == 0 && Environment.TickCount64 - shownAt > 400 && !Bounds.Contains(Cursor.Position)) HidePanel();
        };
        KeyDown += (_, e) => { if (e.KeyCode == Keys.Escape && HotkeyRow.Active == null) HidePanel(); };
        AIUsage.Changed += OnUsageChanged;
        FormClosed += (_, _) => AIUsage.Changed -= OnUsageChanged;
    }

    private void HidePanel()
    {
        if (!IsOpen) return;
        hiddenAt = Environment.TickCount64;
        outside.Stop();
        if (ActiveForm == this)
        {
            // 面板还拿着焦点（按 Esc、点了「使用方法」）：真的收起，把焦点还给原来的程序；再在后台停到屏幕外
            Hide();
            BeginInvoke(ParkOffscreen);
        }
        else ParkOffscreen();
    }

    protected override CreateParams CreateParams
    {
        get
        {
            var cp = base.CreateParams;
            cp.ClassStyle |= 0x20000;      // CS_DROPSHADOW
            cp.ExStyle |= 0x80;            // WS_EX_TOOLWINDOW：不进 Alt+Tab
            return cp;
        }
    }

    [DllImport("dwmapi.dll")]
    private static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);

    protected override void OnHandleCreated(EventArgs e)
    {
        base.OnHandleCreated(e);
        try
        {
            int round = 2;   // DWMWCP_ROUND：Win11 圆角（加系统阴影）
            DwmSetWindowAttribute(Handle, 33, ref round, sizeof(int));
        }
        catch { }
    }

    private void OnUsageChanged()
    {
        if (IsHandleCreated && !IsDisposed) BeginInvoke(RefreshUsage);
    }

    // MARK: 左栏

    private int PanelWidth => this.Px(640);

    private void BuildSide()
    {
        side.Dock = DockStyle.Left;
        side.Width = this.Px(184);
        side.BackColor = Ui.Page;
        nav.Dock = DockStyle.Top;
        nav.SetItems(PageNames());
        nav.Select(page);
        nav.Picked += ShowPage;
        var line = new Panel { Dock = DockStyle.Right, Width = 1, BackColor = Ui.Separator };
        side.Controls.Add(phone);
        side.Controls.Add(nav);
        side.Controls.Add(line);
        side.Layout += (_, _) =>
        {
            int w = side.Width - 1 - this.Px(24);
            int h = phone.Want(w);
            phone.SetBounds(this.Px(12), Math.Max(nav.Bottom + this.Px(8), side.Height - h - this.Px(12)), w, h);
        };
    }

    // MARK: 位置和大小

    /// 只定大小（停在屏幕外时先定好，挪回来时就不用再改大小、重排）
    private void Fit(Point? anchor)
    {
        var screen = anchor is { } a ? Screen.FromPoint(a) : Screen.PrimaryScreen ?? Screen.AllScreens[0];
        var wa = screen.WorkingArea;
        // 0.9.5 左右分栏：大小固定（换页不跳），一页放不下时右边自己滚
        var size = new Size(PanelWidth, Math.Min(this.Px(660), wa.Height * 85 / 100));
        if (Size != size) Size = size;
    }

    private void Place(Point? anchor)
    {
        var screen = anchor is { } a ? Screen.FromPoint(a) : Screen.PrimaryScreen ?? Screen.AllScreens[0];
        var wa = screen.WorkingArea;
        int gap = this.Px(10);
        Fit(anchor);
        int w = Width, h = Height;
        int x, y;
        if (anchor is { } p)
        {
            x = Math.Clamp(p.X - w / 2, wa.Left + gap, wa.Right - w - gap);
            // 任务栏在下面：从图标上方弹出；在上面：从下方弹出
            y = p.Y >= wa.Bottom ? wa.Bottom - h - gap : p.Y <= wa.Top ? wa.Top + gap : Math.Clamp(p.Y - h - gap, wa.Top + gap, wa.Bottom - h - gap);
            if (p.X <= wa.Left) x = wa.Left + gap;
            if (p.X >= wa.Right) x = wa.Right - w - gap;
        }
        else
        {
            x = wa.Right - w - gap;
            y = wa.Bottom - h - gap;
        }
        Location = new Point(x, y);
    }

    // MARK: 顶上

    private void BuildHeader()
    {
        header.Dock = DockStyle.Top;
        header.Height = this.Px(66);
        header.BackColor = Ui.Page;
        var icon = new PictureBox { SizeMode = PictureBoxSizeMode.Zoom, Size = new Size(this.Px(34), this.Px(34)), Location = new Point(this.Px(18), this.Px(17)) };
        try
        {
            using var s = typeof(SettingsPanel).Assembly.GetManifestResourceStream("Typefly.ico");
            if (s != null) icon.Image = new Icon(s, 64, 64).ToBitmap();
        }
        catch { }
        var title = new Label
        {
            Text = L.T("自由输入法 Typefly"), Font = Ui.Bold(12.5f), ForeColor = Ui.Text, AutoSize = true, UseMnemonic = false,
            Location = new Point(this.Px(60), this.Px(14)),
        };
        subtitle.Font = Ui.Small();
        subtitle.ForeColor = Ui.Secondary;
        subtitle.AutoSize = true;
        subtitle.UseMnemonic = false;
        subtitle.Location = new Point(this.Px(61), this.Px(39));
        // 版本号（装好后核对用）：标题右边的灰字
        var v = typeof(SettingsPanel).Assembly.GetName().Version;
        var version = new Label
        {
            Text = v == null ? "" : $"{v.Major}.{v.Minor}.{v.Build}", Font = Ui.Small(), ForeColor = Ui.Secondary, AutoSize = true, UseMnemonic = false,
        };
        version.Location = new Point(title.Left + title.PreferredWidth + this.Px(4), this.Px(20));
        header.Controls.Add(icon);
        header.Controls.Add(title);
        header.Controls.Add(version);
        header.Controls.Add(subtitle);
    }

    // MARK: 内容（每次打开都按现在的设置重新排一遍）

    private void Rebuild()
    {
        using var freeze = Ui.Freeze(stack);   // 0.9.1：整页排好再一次画出来
        loading = true;
        stack.SuspendLayout();
        HotkeyRow.Active?.Stop();
        voiceCard?.Clear(voiceModelRow, voiceModelAction, onlineRow);   // 反复用的行先拿下来，旧卡片销毁时不带走它们
        voiceCard = null;
        stack.Clear(new HashSet<Control> { providerCard, styleCard, hotkeyCard, usageCard, statusCaption, errorCaption, signInCaption, testCaption, voiceCaption });
        UpdateStatus();
        nav.SetItems(PageNames());
        nav.Select(page);

        AddAlerts();
        switch (page)
        {
            case "translate": PageTranslate(); break;
            case "voice": PageVoice(); break;
            case "shot": PageShot(); break;
            case "ai": PageAI(); break;
            case "help": PageHelp(); break;
            default: PageLang(); break;
        }
        stack.AddSpacer(this.Px(16));

        stack.ResumeLayout();
        stack.AutoScrollPosition = Point.Empty;
        stack.PerformLayout();
        loading = false;
        if (IsOpen) Place(placedAt);
    }

    /// 左栏的分类（Mac 也用这一套叫法）
    private static IEnumerable<(string, string)> PageNames() => new[]
    {
        ("lang", L.T("输入语言")), ("translate", L.T("翻译与润色")), ("voice", L.T("语音输入")),
        ("shot", L.T("截图")), ("ai", L.T("AI 服务")), ("help", L.T("帮助与修复")),
    };

    /// 换到左栏的某一类：右边只排这一类，记住停在哪一页
    private void ShowPage(string id)
    {
        if (Array.IndexOf(ImePrefs.SettingsPages, id) < 0) id = "lang";
        if (id == page && stack.Controls.Count > 0) return;
        page = id;
        ImePrefs.SettingsPage = id;
        Log.Write($"设置面板：换到 {id}");
        Rebuild();
    }

    /// 0.8.15 装完自检、还没加进键盘：放在右边最上面，哪一页都看得到
#if BUBBLE_TEST
    internal static bool NoAlertsForTest;   // --render-settings-clean：后台测试环境自己的「问题」（版本、钩子）不画进给用户看的图
#endif
    private void AddAlerts()
    {
#if BUBBLE_TEST
        if (NoAlertsForTest) { nav.Dot = null; return; }
#endif
        var problems = Health.Check();
        nav.Dot = problems.Count > 0 ? "help" : null;
        if (problems.Count > 0)
        {
            stack.Add(new Caption(L.T("自检发现问题"), true));
            foreach (var p in problems) stack.Add(new Caption("· " + p.Text, false) { ForeColor = Ui.Red });
            if (problems.Any(p => p.Fixable))
            {
                var fix = new Card();
                stack.Add(fix);
                fix.Add(new ActionRow(L.T("一键修复"), AskRepair));
            }
        }
        // 0.7.5（和 Mac 一样）：从开始菜单点开设置、但输入法还没加进键盘：先告诉怎么加
        if (!DefaultIme.IsAdded())
        {
            stack.Add(new Caption(L.T("还没把自由输入法 Typefly 加进键盘"), true));
            var add = new Card();
            stack.Add(add);
            add.Add(new Row(L.T("1. 打开 设置 › 时间和语言 › 语言和区域")));
            add.Add(new Row(L.T("2. 中文(简体，中国) 右边的「…」› 语言选项")));
            add.Add(new Row(L.T("3. 键盘 › 添加键盘 › 自由输入法 Typefly")));
            add.Add(new ActionRow(L.T("打开语言和区域设置"), () =>
            {
                Log.Write("打开 语言和区域 设置（还没加键盘）");
                try { Process.Start(new ProcessStartInfo("ms-settings:regionlanguage") { UseShellExecute = true }); } catch { }
            }));
            stack.Add(new Caption(L.T("加好后按 Win + 空格，选「自由输入法 Typefly」就能用。"), false));
        }
    }

    // MARK: 输入语言

    private void PageLang()
    {
        // 0.7.7（用户：快捷键直接写在语言后面）：每行 语言名 · 翻译快捷键 · 开关。开关打开 = 能打这种字，也能译成它
        stack.Add(new Caption(L.T("输入语言"), true));
        stack.Add(new Caption(L.F("内置 {0} 种输入语言。打开开关就是添加这种输入法，打字时单按 Shift 按下面的顺序轮流切换。右边的键是「译成这种语言」的快捷键，点它再按新的组合键就能改；关着的语言打开开关就能用，会自动分到一个空着的键。", InputLanguages.All.Length), false));
        stack.Add(hotkeyCard);
        BuildHotkeys();
        stack.Add(new Caption(L.T("改键时按退格 = 不用这个键。在任何 App 里选中一段字也能按语言键：能改的地方直接换成译文，只读的在旁边弹出译文。"), false));
        stack.AddSpacer(this.Px(10));
        var typing = new Card();
        stack.Add(typing);
        AddToggle(typing, L.T("英文单词联想和纠错"), L.T("打英文时下面出单词，空格上屏，拼错了帮你改。关掉后字母直接打出去，和系统英文键盘一样。数字、@、点后面的字母（账号、邮箱）总是原样打，密码框里不出联想"),
                  ImePrefs.EnglishWords, v => ImePrefs.EnglishWords = v);
        AddToggle(typing, L.T("中文标点"), L.T("Ctrl+. 随时切换。数字、字母后面的点保持半角：3.14、example.com"), ImePrefs.ChinesePunctuation, v => ImePrefs.ChinesePunctuation = v);
        stack.Add(new Caption(L.T("俄文、韩文、泰文按这种语言的标准键位打（俄文 ЙЦУКЕН、韩文两班式、泰文 Kedmanee），越南文用 Telex（aa = â，s = 声调），葡萄牙文和 Windows 的美式国际键盘一样用死键（' a = á，~ a = ã，' c = ç，' 空格 = '）。打的词下面有候选，空格上屏，拼错了会帮你改。"), false));

        // 候选条：默认小、一行（照系统输入法）
        stack.Add(new Caption(L.T("候选条"), true));
        var bar = new Card();
        stack.Add(bar);
        bar.Add(new PickRow(L.T("大小"), new[] { L.T("小"), L.T("中"), L.T("大") }, ImePrefs.BarSize, i => ImePrefs.BarSize = i));
        AddToggle(bar, L.T("显示语言按钮"), null, ImePrefs.BarModes, v => ImePrefs.BarModes = v);
        AddToggle(bar, L.T("显示翻译按钮"), L.T("打字时候选条上、刚打完一句时出「译」「润」按钮。不开也能用快捷键"),
                  ImePrefs.BarActions, v => ImePrefs.BarActions = v);
        AddToggle(bar, L.T("按钮上写快捷键"), null, ImePrefs.BarKeys, v => ImePrefs.BarKeys = v);
        AddToggle(bar, L.T("候选里出表情（打「哈哈」有 😄）"), null, ImePrefs.Emoji, v => ImePrefs.Emoji = v);
    }

    // MARK: 翻译与润色

    private void PageTranslate()
    {
        stack.Add(new Caption(L.T("翻译"), true));
        var tr = new Card();
        stack.Add(tr);
        var meanings = new[] { "zh", "zh-Hant" };
        tr.Add(new PickRow(L.T("选中外文译成"), new[] { L.T("中文（简体）"), L.T("中文（繁体）") },
                           Math.Max(0, Array.IndexOf(meanings, ImePrefs.MeaningLanguage)), i => ImePrefs.MeaningLanguage = meanings[i]));
        AddToggle(tr, L.T("译成外文后，在旁边显示它的母语意思"), L.T("把 AI 写好的外文再翻回母语给你看（不上屏），发之前一眼看出它说了什么、语气对不对。每次多用一次 AI"),
                  ImePrefs.ShowMeaning, v => ImePrefs.ShowMeaning = v);
        AddToggle(tr, L.T("选中回复"), L.F("在聊天窗口里选中对方的话，再到输入框打你想回的意思，按 {0}：照对方的话写成回复，语言看你按的键（点「回复」就用对方的语言）。15 分钟内有效，再晚就照常翻译，对方的话只当参考", ImePrefs.TranslateKeysText),
                  ImePrefs.SelectionReply, v => ImePrefs.SelectionReply = v);
        AddToggle(tr, L.T("选中外文连按两下 Ctrl+C，在鼠标旁显示中文意思"), null, ImePrefs.ClipboardMeaning, v => ImePrefs.ClipboardMeaning = v);
        tr.Add(new ActionRow(L.T("试一下"), () => _ = TestAsync()));
        stack.Add(testCaption);

        // 0.8.1 说话风格（和 Mac 1.0.37 一样）：看同一句原话改出来的例子挑一种
        stack.Add(new Caption(L.T("说话风格（翻译、润色都按它）"), true));
        stack.Add(new Caption(L.F("原话：{0}", WritingStyle.ExampleBefore), false));
        stack.Add(styleCard);
        BuildStyles();
        stack.Add(new Caption(L.T("看例子挑一种口气。润色时如果刚选中、拷贝过对方的话，会一起看，按场合写：闲聊就轻松，客户催货就先客气安抚、再把问的每一点答到，没有的信息用【】留给你填"), false));
        var pk = new Card();
        stack.Add(pk);
        polishRow = pk.Add(new HotkeyRow(L.T("润色（按上面的说话风格）"), () => ImePrefs.HotkeyText(ImePrefs.Hotkeys[9]), k => SetHotkey(9, k)));
    }

    // MARK: 语音输入（0.9.5 用户 12-15：设置里没看到入口）

    private void PageVoice()
    {
        stack.Add(new Caption(L.T("语音输入"), true));
        voiceCard = new Card();
        stack.Add(voiceCard);
        stack.Add(voiceCaption);
        BuildVoice();
    }

    // MARK: 截图（0.9.3 和 Mac 1.0.79 一样；0.9.5 加开关和「现在截图」）

    private void PageShot()
    {
        stack.Add(new Caption(L.T("截图"), true));
        var shot = new Card();
        stack.Add(shot);
        AddToggle(shot, L.T("用快捷键截图"), L.T("关掉后这个键还给别的程序；任务栏「中」的菜单里、下面的「现在截图」照样能截"), ImePrefs.ScreenshotOn, v =>
        {
            ImePrefs.ScreenshotOn = v;
            Log.Write($"截图快捷键：{(v ? "开" : "关")}");
            Screenshot.Register();
        });
        var shotRow = shot.Add(new HotkeyRow(L.T("截图快捷键"), () => ImePrefs.HotkeyText(ImePrefs.ScreenshotKey), k =>
        {
            ImePrefs.SetScreenshotKey(ImePrefs.KeyOf(k));
            Log.Write($"截图键改成 {ImePrefs.HotkeyText(ImePrefs.ScreenshotKey)}");
            BeginInvoke(() =>
            {
                RefreshHotkeys();
                foreach (var r in shot.Controls.OfType<HotkeyRow>()) r.Refresh2();
                if (Screenshot.KeyBusy && ImePrefs.ScreenshotOn)
                    Bubble.Show(L.T("截图"), L.F("截图键 {0} 被别的程序占用了：在设置 › 截图 里换一个键", ImePrefs.HotkeyText(ImePrefs.ScreenshotKey)),
                                new Rectangle(Cursor.Position, new Size(1, 22)), 6, exact: true);
            });
        }));
        shotRow.SetTip(L.T("点这里，再按新的组合键（要带 Ctrl 或 Alt）就改成它；按退格不用这个键"));
        var folderRow = new Row(L.T("保存到")) { Value = Path.GetFileName(ImePrefs.ScreenshotFolder.TrimEnd('\\')) is { Length: > 0 } fn ? fn : ImePrefs.ScreenshotFolder, Clickable = true, Cursor = Cursors.Hand };
        folderRow.Click += (_, _) =>
        {
            loading = true;   // 选文件夹的窗口拿走焦点时面板别收起
            try
            {
                using var dlg = new FolderBrowserDialog { SelectedPath = ImePrefs.ScreenshotFolder, UseDescriptionForTitle = true, Description = L.T("截图保存到") };
                if (dlg.ShowDialog(this) == DialogResult.OK && Directory.Exists(dlg.SelectedPath))
                {
                    ImePrefs.ScreenshotFolder = dlg.SelectedPath;
                    folderRow.Value = Path.GetFileName(dlg.SelectedPath.TrimEnd('\\')) is { Length: > 0 } n ? n : dlg.SelectedPath;
                    folderRow.Invalidate();
                    Log.Write("截图保存位置改了");
                }
            }
            finally { loading = false; Activate(); }
        };
        shot.Add(folderRow);
        shot.Add(new ActionRow(L.T("现在截图"), () =>
        {
            HidePanel();
            Log.Write("截图：设置里点了「现在截图」");
            Program.Ui.BeginInvoke(async () => { await Task.Delay(250); Screenshot.Start(); });   // 面板收起后再开始，不把它拍进去
        }));
        stack.Add(new Caption(L.F("按 {0} 或点「现在截图」：点一下选窗口，或拖出一块。能画框、箭头、马赛克、写字，提取文字、翻译、钉在屏幕上。Enter 拷贝，Ctrl+S 保存，Esc 退出。",
            ImePrefs.ScreenshotKey.Vk == 0 ? L.T("截图快捷键") : ImePrefs.HotkeyText(ImePrefs.ScreenshotKey)), false));
    }

    // MARK: AI 服务

    private void PageAI()
    {
        stack.Add(new Caption(L.T("翻译、润色、表情包用哪个 AI"), true));
        providerCard.Clear();
        stack.Add(providerCard);
        stack.Add(errorCaption);
        stack.Add(signInCaption);
        BuildProvider();

        stack.AddSpacer(this.Px(12));
        var consent = new Card();
        stack.Add(consent);
        AddToggle(consent, L.T("同意发送"), L.T("同意把要翻译、润色的文字发给所选的 AI 服务"), S.AIConsent, v => { S.AIConsent = v; S.Save(); UpdateStatus(); });
        stack.Add(new Caption(L.T("只在你按回车翻译、选润色风格、做表情包、拷贝外文时发送。Key 用你的 Windows 账号加密，存在这台电脑上。"), false));

        stack.Add(new Caption(L.T("AI 用量和成本估算"), true));
        usageCard.Clear();
        stack.Add(usageCard);
        stack.Add(new Caption(L.T("按每次调用返回的 tokens 记账，Claude 按官方价估算，其他服务商按你填的单价。ChatGPT 订阅走套餐额度，不另外收费。实际以服务商账单为准。"), false));
        RefreshUsage();
    }

    // MARK: 帮助与修复

    private void PageHelp()
    {
        stack.Add(new Caption(L.T("帮助"), true));
        var help = new Card();
        stack.Add(help);
        help.Add(new ActionRow(L.T("使用方法"), () => { HidePanel(); Help.Show(); }));
        help.Add(new ActionRow(L.T("找不到在哪？（屏幕向导）"), () => { HidePanel(); Extensions.OpenGuide(); }));
        help.Add(new ActionRow(L.T("一键修复"), AskRepair));
        stack.Add(new Caption(L.T("快捷键不灵、卡片位置不对、升级后有奇怪的问题时用：快捷键回到默认（Alt+数字、Alt+`），删掉旧版本留下的设置，重启后台程序。不动常用词、AI 设置和 Key、输入语言开关、用量记录。"), false));

        stack.Add(new Caption(L.T("通用"), true));
        var input = new Card();
        stack.Add(input);
        // 默认输入法：不是自由输入法时，打字就看不到「译成日文」按钮（任务栏上的「中」可能是微信输入法的）
        var imeRow = new Row(L.T("默认输入法")) { Value = DefaultIme.CurrentName() };
        if (DefaultIme.CurrentClsid() != null && !DefaultIme.IsOurs)
        {
            imeRow.Detail = L.T("打中文时不是用自由输入法 Typefly，看不到「译成日文」按钮。点这里改成自由输入法 Typefly");
            imeRow.TitleColor = Ui.Red;
            imeRow.Clickable = true;
            imeRow.Cursor = Cursors.Hand;
            imeRow.Click += async (_, _) =>
            {
                imeRow.Value = L.T("正在设置…");
                imeRow.Invalidate();
                bool ok = await DefaultIme.MakeOursAsync();
                Log.Write(ok ? "默认输入法改成了自由输入法 Typefly" : "默认输入法没改成");
                Rebuild(); stack.PerformLayout(); Place(placedAt);
                if (ok) Bubble.Show(L.T("已设成默认输入法"), L.T("以后新打开的程序都用自由输入法 Typefly。已经开着的程序按 Win + 空格，选「自由输入法 Typefly」。"),
                                    new Rectangle(Cursor.Position, new Size(1, 22)), 10, exact: true);
            };
        }
        input.Add(imeRow);
        // 按 5 次 Shift 弹出粘滞键：Windows 的设置，只有用户自己点了才关（只关这个快捷方式，粘滞键本身不动）
        if (StickyKeys.HotkeyOn)
        {
            var sticky = new Row(L.T("关掉“按 5 次 Shift 弹出粘滞键”"))
            {
                Detail = L.T("Windows 连按 5 次 Shift 会弹出「你想启用粘滞键吗？」。点这里只关掉这个快捷方式（Windows 设置 › 辅助功能 › 键盘 › 粘滞键的键盘快捷方式），粘滞键本身和其他设置都不变，以后可以在那里再打开。"),
                Clickable = true,
                Cursor = Cursors.Hand,
                TitleColor = Ui.Accent,
            };
            sticky.Click += (_, _) =>
            {
                bool ok = StickyKeys.TurnOffHotkey();
                Log.Write(ok ? "关掉了按 5 次 Shift 弹出粘滞键" : "关粘滞键快捷方式没成功");
                Rebuild(); stack.PerformLayout(); Place(placedAt);
            };
            input.Add(sticky);
        }
        var uiCodes = new[] { "auto", "zh-Hans", "zh-Hant", "en", "ja" };
        input.Add(new PickRow(L.T("界面语言"), new[] { L.T("跟随系统"), "简体中文", "繁體中文", "English", "日本語" },
                              Math.Max(0, Array.IndexOf(uiCodes, ImePrefs.UiLanguage)), i =>
                              {
                                  ImePrefs.UiLanguage = uiCodes[i];
                                  BeginInvoke(() => { Rebuild(); stack.PerformLayout(); Place(placedAt); });   // 换了语言：整个重排
                              }));

        // 快捷键一览（0.8.14：键跟着实际设的写）
        stack.Add(new Caption(L.T("快捷键"), true));
        stack.Add(new Caption(L.F("{0}：译成输入语言列表里写着这个键的语言（15 分钟内选过对方的话就写成回复）· {1}：润色（打字时、刚打完一句、选中一段都行）· 选中一段连按两下 Ctrl：译成键号最小、不是这段字的语言\nTab：有候选时选下一个（⇧Tab 上一个），没在打字时照常给程序 · `：把这句做成表情包\n选中外文连按两下 Ctrl+C：看中文意思\nShift：轮流换打开的输入语言 · Esc：清掉正在打的、翻译途中取消\n按住{2}：语音输入 · {3}：截图",
            ImePrefs.TranslateKeysText, ImePrefs.PolishKeyLabel, Voice.KeyLabel(ImePrefs.VoiceKey),
            ImePrefs.ScreenshotKey.Vk == 0 ? L.T("截图快捷键") : ImePrefs.HotkeyText(ImePrefs.ScreenshotKey)), false));
        stack.Add(new Caption(L.T("词库来源"), true));
        foreach (var g in Credits.Groups) stack.Add(new LinkCaption(Credits.Parts(g)));
        stack.Add(new Caption(L.T("许可全文在安装文件夹里（*_LICENSE.txt）。"), false));
    }

    // MARK: 语音输入

    private Card? voiceCard;
    private readonly Caption voiceCaption = new("", false);
    private VoiceKeyRow? voiceKeyRow;

    /// 只重排语音这一张卡片（改键、下载进度时整页不动）
    private void BuildVoice()
    {
        var voice = voiceCard;
        if (voice == null) return;
        using var freeze = Ui.Freeze(stack);
        using var batch = voice.Batch();
        voice.Clear(voiceModelRow, voiceModelAction, onlineRow);
        bool online = ImePrefs.VoiceOnline;
        AddToggle(voice, L.T("语音输入"), L.F("按住{0} 说话，松开就上屏到光标处。按住时按别的键、或按 Esc 取消；短按照常用", Voice.KeyLabel(ImePrefs.VoiceKey)),
                  ImePrefs.VoiceOn, v => { ImePrefs.VoiceOn = v; Log.Write($"语音输入：{(v ? "开" : "关")}"); });
        voiceKeyRow = voice.Add(new VoiceKeyRow(L.T("按住说话的键"), vk =>
        {
            ImePrefs.SetVoiceKey(vk);
            Log.Write($"按住说话的键改成 {Voice.KeyLabel(vk)}");
            RefreshHotkeys();
            BuildVoice();
        }));
        // 0.9.10：本机模型（默认）或 Windows 联网识别（试用；老的离线 Windows 识别 0.9.9 删了）
        voice.Add(new PickRow(L.T("识别方式"), new[] { L.T("本机语音模型"), L.T("Windows 联网识别（试用）") }, online ? 1 : 0, i =>
        {
            ImePrefs.VoiceOnline = i == 1;
            Log.Write($"语音识别方式：{(i == 1 ? "Windows 联网识别" : "本机模型")}");
            if (i == 1) onlineChecked = false;
            BeginInvoke(BuildVoice);
        }));
        if (online)
        {
            onlineRow.Detail = onlineProblem ?? L.T("和 Win+H 同一类：声音由 Windows 发给微软识别，要联网，要打开 Windows 设置 › 隐私和安全性 › 语音 › 联机语音识别");
            voice.Add(onlineRow);
            UpdateOnlineRow();
        }
        else
        {
            voiceModelRow.Detail = L.F("在这台电脑上认、不联网。先下载一次（约 {0} MB），下载后也能删掉", Asr.Current.Bytes / 1_000_000);
            voice.Add(voiceModelRow);
            voice.Add(voiceModelAction);
            UpdateVoiceModel();
        }
        AddToggle(voice, L.T("说完让 AI 整理一遍"), L.T("去掉嗯、呃、重复和说错改口的地方，改掉明显听错的字，不改意思。会多用一次 AI（用上面选的 AI 服务）；没填 AI 时原样上屏"),
                  ImePrefs.VoicePolish, v => ImePrefs.VoicePolish = v);
        voiceCaption.Text = (online ? L.T("联网识别的声音由 Windows 交给微软，Typefly 自己不存、不上传。") : L.F("本机识别（{0}），录音不存文件、不上传。", Asr.Current.Name))
            + L.F("说完按 {0} 译成外文、{1} 润色。Windows 自带的 Win + H 也照常能用。", ImePrefs.TranslateKeysText, ImePrefs.PolishKeyLabel);
    }

    private readonly Row onlineRow = new(L.T("Windows 联网识别"));
    private string? onlineProblem;
    private bool onlineChecked;

    /// Windows 联网识别能不能用：建一次识别器、编译听写（不开麦克风），结果写在这一行
    private void UpdateOnlineRow()
    {
        if (!onlineChecked)
        {
            onlineChecked = true;
            onlineProblem = null;
            onlineRow.Value = L.T("正在检查…");
            var mode = ImePrefs.CurrentInputMode;
            ThreadPool.QueueUserWorkItem(_ =>
            {
                var problem = OnlineAsr.Check(mode);
                Log.Write($"Windows 联网识别：{(problem == null ? "能用" : "用不了")}（{mode}）");
                try { BeginInvoke(() => { onlineProblem = problem; if (ImePrefs.VoiceOnline) BuildVoice(); }); } catch { }
            });
            return;
        }
        onlineRow.Value = onlineProblem == null ? L.T("可以用") : L.T("用不了");
        onlineRow.Invalidate();
    }

    // MARK: 语音模型

    private readonly Row voiceModelRow = new(L.T("语音模型"));
    private readonly ActionRow voiceModelAction = new("", () => { });
    private bool voiceHooked;

    private void UpdateVoiceModel()
    {
        if (!voiceHooked)
        {
            voiceHooked = true;
            Asr.Changed += () => { try { BeginInvoke(UpdateVoiceModel); } catch { } };
            voiceModelAction.Click += (_, _) => VoiceModelClicked();
        }
        long mb = Asr.Current.Bytes / 1_000_000;
        if (Asr.Downloading)
        {
            voiceModelRow.Value = L.F("正在下载 {0}%", (int)(Math.Max(0, Asr.Progress) * 100));
            voiceModelAction.Title = L.T("取消下载");
        }
        else if (Asr.Downloaded)
        {
            voiceModelRow.Value = L.F("已下载 · {0} MB", mb);
            voiceModelAction.Title = L.T("删除语音模型");
        }
        else
        {
            voiceModelRow.Value = Asr.LastError ?? L.F("没下载（约 {0} MB）", mb);
            voiceModelAction.Title = L.T("下载语音模型");
        }
        voiceModelRow.Invalidate();
        voiceModelAction.Invalidate();
    }

    private void VoiceModelClicked()
    {
        if (Asr.Downloading) { Asr.CancelDownload(); return; }
        if (Asr.Downloaded)
        {
            HidePanel();
            if (MessageBox.Show(L.T("删掉语音模型？按住说话要再下载才能用"), L.T("语音模型"), MessageBoxButtons.YesNo, MessageBoxIcon.Question,
                                MessageBoxDefaultButton.Button2, MessageBoxOptions.DefaultDesktopOnly) == DialogResult.Yes)
                Asr.Delete();
            return;
        }
        Log.Write("语音模型：开始下载");
        _ = Asr.DownloadAsync();
    }

    /// 0.8.15 一键修复：先说清楚改什么、不动什么，用户点「是」才做
    private void AskRepair()
    {
        HidePanel();
        Log.Write("一键修复：弹出确认");
        var r = MessageBox.Show(Upgrades.RepairText, L.T("一键修复"), MessageBoxButtons.YesNo, MessageBoxIcon.Question, MessageBoxDefaultButton.Button1,
                                MessageBoxOptions.DefaultDesktopOnly);
        if (r != DialogResult.Yes) { Log.Write("一键修复：取消"); return; }
        Upgrades.Repair();
    }

    private readonly Card hotkeyCard = new();
    private readonly Card styleCard = new();
    private bool showMine;

    /// 说话风格：每种一行（名字、说明、例子，右边圆圈打勾）；「自定义」点了展开贴自己的话的框
    private void BuildStyles()
    {
        using var freeze = Ui.Freeze(stack);
        using var batch = styleCard.Batch();
        styleCard.SuspendLayout();
        styleCard.Clear();
        var current = ImePrefs.Writing;
        var checks = new List<(WritingStyle Style, CheckMark Mark)>();
        void Refresh() { var now = ImePrefs.Writing; foreach (var c in checks) c.Mark.On = c.Style == now; }
        foreach (var style in WritingStyle.All)
        {
            string detail = style.Summary;
            if (style.ExampleAfter is { } after)
            {
                var lang = style.ExampleLanguage is { } code && code != L.Language ? L.F("译成{0}", Language.Find(code)?.Label ?? code) + "：" : "";
                detail += "\n→ " + lang + after;
            }
            var row = new Row(style == WritingStyle.Mine ? L.T("自定义：我的风格") : style.Name) { Detail = detail, Clickable = true };
            var mark = new CheckMark(style == current);
            row.SetAccessory(mark);
            checks.Add((style, mark));
            void Pick()
            {
                if (style == WritingStyle.Mine)
                {
                    showMine = true;
                    if (ImePrefs.MyStyleSamples.Count > 0) ImePrefs.Writing = style;
                    BeginInvoke(BuildStyles);
                    return;
                }
                ImePrefs.Writing = style;
                Log.Write($"说话风格：选了 {style.Id}");
                Refresh();
            }
            row.Click += (_, _) => Pick();
            mark.Click += (_, _) => Pick();
            styleCard.Add(row);
        }
        if (showMine || current == WritingStyle.Mine)
        {
            styleCard.Add(new Row(L.T("贴几段你自己写的话")) { Detail = L.T("贴 3–5 段你自己写过的话（聊天、邮件都行），空一行隔开。只存在这台电脑上，润色、翻译时照着学口气，不学内容；输入法不会记你打过的字") });
            var box = new NoteBox(string.Join("\r\n\r\n", ImePrefs.MyStyleSamples), this.Px(120));
            box.Changed += t => ImePrefs.MyStyleSamples = t.Replace("\r\n", "\n").Split("\n\n").ToList();
            styleCard.Add(box);
            styleCard.Add(new ActionRow(L.T("用我的风格"), () =>
            {
                if (ImePrefs.MyStyleSamples.Count == 0) return;
                ImePrefs.Writing = WritingStyle.Mine;
                Log.Write($"说话风格：用我的风格（{ImePrefs.MyStyleSamples.Count} 段）");
                Refresh();
            }));
        }
        styleCard.ResumeLayout();
    }

    private static string TargetLabel(Language l) =>
        l.Code == "zh" ? L.T("中文简体") : l.Code == "zh-Hant" ? L.T("中文繁体") : l.Label;

    /// 「译成英文  Alt+1」…「润色  Alt+`」：勾的语言变了就重排
    /// 输入语言列表：每行 语言名 · 翻译键 · 开关（关着的那一格是「—」）；最下面一行润色键
    private readonly List<(InputLanguages.Mode Mode, HotkeyRow Row, Toggle Toggle)> hotkeyRows = new();
    private HotkeyRow? polishRow;

    private static string HotkeyTip(bool on) => on
        ? L.T("点这里，再按新的组合键（要带 Ctrl 或 Alt）就改成它；按退格不用这个键")
        : L.T("点一下打开这种语言：能用它打字（Shift 轮流时会轮到它），也能按它的键译成它");

    /// 0.9.1（用户：改了快捷键，设置页一闪一闪像卡了）：改键、开关语言只改这几行上的字，不再把整个列表拆了重建
    private void RefreshHotkeys()
    {
        if (IsDisposed) return;
        foreach (var (m, row, t) in hotkeyRows)
        {
            bool on = InputLanguages.IsOn(m);
            t.Value = on;
            if (row.ValueAsKey != on) { row.ValueAsKey = on; row.SetTip(HotkeyTip(on)); }
            row.Refresh2();
        }
        if (polishRow is { IsDisposed: false }) polishRow.Refresh2();
    }

    private void BuildHotkeys()
    {
        using var freeze = Ui.Freeze(stack);
        using var batch = hotkeyCard.Batch();
        HotkeyRow.Active = null;
        hotkeyCard.Clear();
        hotkeyRows.Clear();
        foreach (var mode in InputLanguages.All)
        {
            var m = mode;
            HotkeyRow? row = null;
            var t = new Toggle(InputLanguages.IsOn(m));
            void Set(bool on)
            {
                ImePrefs.FixLangKeys();   // 先把现在的键记下来：别的语言的号不变
                bool ok = InputLanguages.Set(m, on);
                if (ok) ImePrefs.FixLangKeys(on ? null : m.Tag);   // 打开的拿下一个空着的号，关掉的把号让出来
                Log.Write($"输入语言 {m.Tag} {(on ? "打开" : "关掉")}：{(ok ? "好了" : "没成")}");
                t.Value = InputLanguages.IsOn(m);
                if (!ok) Bubble.Show(L.T("至少要留一种"), L.T("最后一种输入语言关不掉。"),
                                     new Rectangle(Cursor.Position, new Size(1, 22)), 6, exact: true);
                BeginInvoke(RefreshHotkeys);
            }
            // 关着的语言（和 Mac 1.0.55 一样）：名字不变灰，键那一格写「打开后自动分键」（不再画成第二个按钮，开关就是打开它的地方）
            bool on = InputLanguages.IsOn(m);
            row = new HotkeyRow(L.T(m.Label), () => InputLanguages.IsOn(m) ? ImePrefs.HotkeyText(ImePrefs.LangKey(m.Tag)) : L.T("打开后自动分键"), k =>
            {
                ImePrefs.SetLangKey(m.Tag, ImePrefs.KeyOf(k));
                Log.Write($"翻译键 {m.Tag} 改成 {ImePrefs.HotkeyText(ImePrefs.LangKey(m.Tag))}");
                BeginInvoke(RefreshHotkeys);
            })
            {
                BeforeStart = () => { if (InputLanguages.IsOn(m)) return true; t.Value = true; Set(true); return false; },
                ValueAsKey = on,
            };
            row.SetTip(HotkeyTip(on));
            t.Changed += Set;
            row.SetAccessory(t);
            hotkeyCard.Add(row);
            hotkeyRows.Add((m, row, t));
        }
    }

    private void SetHotkey(int slot, Keys keyData)
    {
        var keys = ImePrefs.Hotkeys;
        var k = ImePrefs.KeyOf(keyData);
        if (k.Vk != 0)   // 0.7.7：语言用了同一个键的改成不用
            foreach (var x in ImePrefs.LangKeyList().Where(x => x.Key == k)) ImePrefs.SetLangKey(x.Tag, (0, 0));
        // 同一个键别处已经用了：那里改成不用（一个键只做一件事）
        if (k.Vk != 0)
            for (int i = 0; i < keys.Length; i++)
                if (i != slot && keys[i] == k) keys[i] = (0, 0);
        keys[slot] = k;
        ImePrefs.Hotkeys = keys;
        if (k.Vk != 0 && ImePrefs.ScreenshotKey == k) ImePrefs.SetScreenshotKey((0, 0));
        ImePrefs.VoiceKeyYield(k);
        Log.Write($"快捷键 {slot} 改成 {ImePrefs.HotkeyText(k)}");
        RefreshHotkeys();
    }

    private void AddToggle(Card card, string title, string? detail, bool value, Action<bool> set)
    {
        var row = new Row(title) { Detail = detail };
        var t = new Toggle(value);
        t.Changed += set;
        row.SetAccessory(t);
        row.Click += (_, _) => { t.Value = !t.Value; set(t.Value); };
        card.Add(row);
    }

    private void UpdateStatus()
    {
        subtitle.Text = !S.AIConfigured ? L.T("这个 AI 服务还没填好：翻译、润色、表情包要先填好")
            : !S.AIConsent ? L.T("请在下面打开「同意发送」")
            : L.F("现在用 {0}", S.ModelTitle);
        subtitle.ForeColor = S.AIConfigured && S.AIConsent ? Ui.Secondary : Ui.Red;
        statusCaption.Text = subtitle.Text;
    }

    // MARK: 服务商

    private void BuildProvider()
    {
        bool was = loading;
        loading = true;
        using var freeze = Ui.Freeze(stack);
        using var batch = providerCard.Batch();
        providerCard.SuspendLayout();
        providerCard.Clear();
        errorCaption.Text = "";
        var providers = new[] { Provider.Claude, Provider.ChatGPT, Provider.OpenAICompatible };
        var seg = new Segmented(new[] { "Claude", L.T("ChatGPT 订阅"), L.T("其他服务商") }, Array.IndexOf(providers, S.Provider));
        seg.Changed += i =>
        {
            S.Provider = providers[i];
            S.Save();
            BeginInvoke(() => { BuildProvider(); RefreshUsage(); });
        };
        providerCard.Add(seg);
        switch (S.Provider)
        {
            case Provider.Claude:
                FieldRow("API Key", S.ClaudeKey, "sk-ant-…", true, v => { S.ClaudeKey = v; S.Save(); UpdateStatus(); });
                var claude = AppSettings.ClaudeModels;
                providerCard.Add(new PickRow(L.T("模型"), claude.Select(m => $"{m.Name}（{L.T(m.Note)}）").ToList(),
                                             Math.Max(0, Array.FindIndex(claude, m => m.Id == S.ClaudeModel)),
                                             i => { S.ClaudeModel = claude[i].Id; S.Save(); UpdateStatus(); }));
                providerCard.Add(new ActionRow(L.T("在 console.anthropic.com 获取 Key ›"), () => Open("https://console.anthropic.com/settings/keys")));
                break;
            case Provider.ChatGPT:
                BuildChatGPT();
                break;
            default:
            {
                var presets = ProviderPreset.All;
                providerCard.Add(new PickRow(L.T("服务商"), presets.Select(p => p.DisplayName).ToList(),
                                             Math.Max(0, Array.FindIndex(presets, p => p.Id == S.PresetId)), i =>
                                             {
                                                 S.PresetId = presets[i].Id;
                                                 S.Save();
                                                 presetModels.Clear();
                                                 BeginInvoke(() => { BuildProvider(); RefreshUsage(); });
                                             }));
                var p0 = S.Preset;
                if (p0.IsCustom)
                    FieldRow(L.T("Base URL（…/v1）"), S.CustomBaseUrl, "https://…/v1", false, v => { S.CustomBaseUrl = v.Trim(); S.Save(); UpdateStatus(); });
                FieldRow("API Key", S.KeyFor(p0), "API Key", true, v => { S.SetKey(p0, v); S.Save(); UpdateStatus(); });
                var model = FieldRow(L.T("模型"), S.ModelFor(p0), L.T("模型"), false, v => { S.SetModel(p0, v); S.Save(); UpdateStatus(); });
                var menu = Ui.Menu();
                ActionRow? fetch = null;
                fetch = new ActionRow(L.T("获取模型列表"), async () =>
                {
                    errorCaption.Text = "";
                    try
                    {
                        presetModels = await FetchModelsAsync(S.OpenAIBaseUrl, S.KeyFor(p0));
                        menu.Items.Clear();
                        foreach (var m in presetModels)
                        {
                            var item = new ToolStripMenuItem(m) { Checked = m == model.Text };
                            item.Click += (_, _) => model.Text = m;
                            menu.Items.Add(item);
                        }
                        if (fetch != null && !fetch.IsDisposed) menu.Show(fetch, new Point(fetch.Width - menu.PreferredSize.Width - this.Px(12), fetch.Height));
                    }
                    catch (Exception e) { errorCaption.Text = e.Message; }
                });
                providerCard.Add(fetch);
                if (p0.KeyUrl.Length > 0) providerCard.Add(new ActionRow(L.F("获取 {0} 的 Key ›", p0.ShortName), () => Open(p0.KeyUrl)));
                // 单价（算成本用）
                var price = AIUsage.CustomPrice(S.PresetId);
                var currencies = new[] { "¥", "$" };
                var cur = price?.Currency ?? (S.PresetId is "openai" or "xai" or "mistral" or "groq" or "openrouter" or "gemini" ? "$" : "¥");
                providerCard.Add(new PickRow(L.F("{0} 单价（每百万 tokens）", p0.ShortName), currencies, Array.IndexOf(currencies, cur), i =>
                {
                    S.PriceCurrency[S.PresetId] = currencies[i];
                    S.Save();
                    RefreshUsage();
                }));
                double[] now = { price?.Input ?? 0, price?.Output ?? 0 };
                void SavePrice(int index, string text)
                {
                    double.TryParse(text, out var v);
                    now[index] = v;
                    S.Prices[S.PresetId] = new[] { now[0], now[1] };
                    if (!S.PriceCurrency.ContainsKey(S.PresetId)) S.PriceCurrency[S.PresetId] = cur;
                    S.Save();
                    RefreshUsage();
                }
                FieldRow(L.T("输入"), price != null ? Num(price.Input) : "", "0", false, v => SavePrice(0, v));
                FieldRow(L.T("输出"), price != null ? Num(price.Output) : "", "0", false, v => SavePrice(1, v));
                break;
            }
        }
        providerCard.ResumeLayout();
        providerCard.Relayout();
        UpdateStatus();
        loading = was;
    }

    private Field FieldRow(string title, string value, string placeholder, bool secret, Action<string> changed)
    {
        var row = new Row(title);
        var f = new Field(value, placeholder, secret, this.Px(220));
        f.TextChanged += (_, _) => { if (!loading) changed(f.Text); };
        row.SetAccessory(f);
        row.Click += (_, _) => f.Focus();
        providerCard.Add(row);
        return f;
    }

    private static string Num(double v) => v == Math.Round(v) ? ((long)v).ToString() : v.ToString();

    private static void Open(string url)
    {
        try { Process.Start(new ProcessStartInfo(url) { UseShellExecute = true }); } catch { }
    }

    private void BuildChatGPT()
    {
        if (ChatGPTAuth.IsConnected)
        {
            providerCard.Add(new Row(L.T("已连接")) { Value = ChatGPTAuth.Email ?? L.T("ChatGPT 账号") });
            PickRow? model = null;
            void Fill()
            {
                if (model == null) return;
                var names = chatgptModels.Count == 0
                    ? new List<string> { S.ChatGPTModel.Length == 0 ? L.T("正在读取…") : S.ChatGPTModel }
                    : chatgptModels.Select(m => m.Name).ToList();
                model.SetItems(names, chatgptModels.Count == 0 ? 0 : Math.Max(0, chatgptModels.FindIndex(m => m.Id == S.ChatGPTModel)), i =>
                {
                    if (chatgptModels.Count == 0) return;
                    S.ChatGPTModel = chatgptModels[i].Id;
                    S.Save();
                    UpdateStatus();
                });
            }
            model = new PickRow(L.T("模型"), new List<string>(), -1, _ => { });
            Fill();
            providerCard.Add(model);
            providerCard.Add(new ActionRow(L.T("断开 ChatGPT"), async () =>
            {
                await ChatGPTAuth.DisconnectAsync();
                chatgptModels.Clear();
                BuildProvider();
            }, Ui.Red));
            if (chatgptModels.Count == 0) _ = LoadChatGPTModelsAsync(Fill);
        }
        else
        {
            providerCard.Add(new Row(L.T("ChatGPT 订阅")) { Detail = L.T("用你的 ChatGPT Plus / Pro 订阅额度翻译，不用另外买 API。") });
            if (signIn == null) providerCard.Add(new ActionRow(L.T("用 ChatGPT 账号登录"), () => _ = ConnectChatGPTAsync()));
            else
            {
                providerCard.Add(new Row(L.T("等待登录…")) { TitleColor = Ui.Secondary });
                providerCard.Add(new ActionRow(L.T("取消"), () => { ChatGPTAuth.CancelSignIn(); signIn?.Cancel(); }, Ui.Red));
            }
        }
    }

    private async Task ConnectChatGPTAsync()
    {
        if (signIn != null) return;
        signIn = new CancellationTokenSource();
        signInCaption.Text = L.T("已在浏览器打开 ChatGPT 登录页，登录并允许后回到这里…");
        BuildProvider();
        try
        {
            await ChatGPTAuth.ConnectAsync(msg => BeginInvoke(() => signInCaption.Text = msg), signIn.Token);
            signInCaption.Text = "";
        }
        catch (OperationCanceledException) { signInCaption.Text = ""; }
        catch (Exception e) { signInCaption.Text = e.Message; }
        finally
        {
            signIn = null;
            if (!IsDisposed)
            {
                BuildProvider();
                if (ChatGPTAuth.IsConnected) ShowAt(lastAnchor);   // 登录好了：把面板叫回来
            }
        }
    }

    private async Task LoadChatGPTModelsAsync(Action refill)
    {
        try
        {
            chatgptModels = await ChatGPTClient.ModelsAsync(CancellationToken.None);
            if (!chatgptModels.Any(m => m.Id == S.ChatGPTModel) && chatgptModels.Count > 0)
            {
                S.ChatGPTModel = chatgptModels[0].Id;
                S.Save();
            }
            if (!IsDisposed) { refill(); UpdateStatus(); }
        }
        catch (Exception e) { if (!IsDisposed) errorCaption.Text = e.Message; }
    }

    /// 服务商的模型列表：GET {base}/models
    private static async Task<List<string>> FetchModelsAsync(string baseUrl, string key)
    {
        if (key.Length == 0) throw new TranslateException(L.T("先填 API Key"));
        if (!Uri.TryCreate(baseUrl.Trim().TrimEnd('/') + "/models", UriKind.Absolute, out var url))
            throw new TranslateException(L.T("Base URL 格式不对"));
        var json = await Translator.SendAsync(() =>
        {
            var req = new HttpRequestMessage(HttpMethod.Get, url);
            req.Headers.Authorization = new AuthenticationHeaderValue("Bearer", key);
            return req;
        }, CancellationToken.None);
        var list = (json["data"] as JsonArray ?? new JsonArray()).OfType<JsonObject>()
            .Select(o => (o["id"] as JsonValue)?.ToString() ?? "").Where(s => s.Length > 0).OrderBy(s => s).ToList();
        if (list.Count == 0) throw new TranslateException(L.T("没有拿到模型列表，请手动填模型名"));
        return list;
    }

    // MARK: 用量

    private long confirmResetUntil;

    private void RefreshUsage()
    {
        using var freeze = Ui.Freeze(stack);
        using var batch = usageCard.Batch();
        usageCard.SuspendLayout();
        usageCard.Clear();
        var seg = new Segmented(new[] { L.T("今天"), L.T("本月"), L.T("全部") }, usagePeriod);
        seg.Changed += i => { usagePeriod = i; BeginInvoke(RefreshUsage); };
        usageCard.Add(seg);
        DateTime? since = usagePeriod == 0 ? DateTime.Today : usagePeriod == 1 ? new DateTime(DateTime.Today.Year, DateTime.Today.Month, 1) : null;
        var rows = AIUsage.Rows(since);
        if (rows.Count == 0) usageCard.Add(new Row(L.T("还没有用过 AI 服务")) { TitleColor = Ui.Secondary });
        foreach (var r in rows)
            usageCard.Add(new Row($"{AIUsage.ServiceName(r.Service)} · {r.Model}")
            {
                Detail = L.F("{0} 次 · 输入 {1} · 输出 {2} tokens", r.Requests, Tokens(r.Input), Tokens(r.Output)),
                Value = CostText(r),
            });
        if (rows.Count > 0) usageCard.Add(new Row(L.T("估算费用合计")) { Value = TotalCost(rows) });
        ActionRow? reset = null;
        reset = new ActionRow(L.T("清空用量记录"), () =>
        {
            // 点两下才清空（不弹对话框）
            if (Environment.TickCount64 > confirmResetUntil)
            {
                confirmResetUntil = Environment.TickCount64 + 4000;
                if (reset != null) { reset.Title = L.T("清空所有用量记录？"); reset.Invalidate(); }
                return;
            }
            confirmResetUntil = 0;
            AIUsage.Reset();
        }, Ui.Red, true);
        usageCard.Add(reset);
        usageCard.ResumeLayout();
        usageCard.Relayout();
    }

    private static string CostText(AIUsage.Row r)
    {
        if (r.Service == "chatgpt") return L.T("订阅内");
        return AIUsage.PriceFor(r) is { } p && AIUsage.Cost(r) is { } c ? Money(c, p.Currency) : L.T("未填单价");
    }

    /// 每种货币一个合计：「$0.0123 + ¥0.45」
    private static string TotalCost(List<AIUsage.Row> rows)
    {
        if (rows.Count > 0 && rows.All(r => r.Service == "chatgpt")) return L.T("0（ChatGPT 订阅额度内）");
        var sums = new SortedDictionary<string, double>();
        bool unknown = false;
        foreach (var r in rows)
        {
            if (r.Service == "chatgpt") continue;
            if (AIUsage.PriceFor(r) is not { } p || AIUsage.Cost(r) is not { } c) { unknown = true; continue; }
            sums[p.Currency] = (sums.TryGetValue(p.Currency, out var v) ? v : 0) + c;
        }
        var text = string.Join(" + ", sums.Select(kv => Money(kv.Value, kv.Key)));
        return (text.Length == 0 ? "—" : L.F("约 {0}", text)) + (unknown ? L.T("（有的服务没填单价，没算进去）") : "");
    }

    private static string Money(double v, string currency) =>
        v == 0 ? currency + "0" : v < 0.01 ? currency + v.ToString("0.0000") : currency + v.ToString("0.00");

    private static string Tokens(long n) =>
        n >= 1_000_000 ? $"{n / 1_000_000.0:0.00}M" : n >= 10_000 ? $"{n / 1000.0:0.0}K" : n.ToString("N0");

    // MARK: 试一下

    private async Task TestAsync()
    {
        var sample = L.T("明天下午三点见，不见不散");
        testCaption.ForeColor = Ui.Secondary;
        testCaption.Text = L.F("正在翻译「{0}」…", sample);
        var order = ImePrefs.Targets;
        var partner = ImePrefs.PartnerLanguage;
        var code = partner != null && !Language.SameLanguage(partner, Language.Native) ? partner
                 : order.FirstOrDefault(c => !Language.SameLanguage(c, Language.Native)) ?? "en";
        try
        {
            var outText = await Translator.TranslateAsync(sample, Language.Find(code) ?? Language.All[0]);
            testCaption.ForeColor = Ui.Text;
            testCaption.Text = $"{S.ModelTitle}：{outText}";
        }
        catch (Exception e)
        {
            testCaption.ForeColor = Ui.Red;
            testCaption.Text = e.Message;
        }
    }
}

/// 竖着排的一列（会滚动）：每样东西占满宽度，组的左右留边
internal sealed class Stack : Panel
{
    private readonly List<Control> items = new();

    public Stack()
    {
        AutoScroll = true;
        BackColor = Ui.Page;
    }

    private readonly HashSet<Control> hooked = new();

    public void Add(Control c)
    {
        items.Add(c);
        Controls.Add(c);
        // 0.9.1：留着反复用的那几块每次打开都会再加进来，只挂一次（原来越挂越多，一变高就整页排好几遍）
        if (hooked.Add(c))
        {
            c.SizeChanged += (_, _) => { if (!laying) PerformLayout(); };
            c.Disposed += (_, _) => hooked.Remove(c);
        }
    }

    public void AddSpacer(int height) => Add(new Panel { Height = height, BackColor = Ui.Page });

    /// keep：面板一直留着反复用的那几块；其他的拆下来就释放（原来不释放，每次打开设置都多占一些内存）
    public void Clear(ISet<Control>? keep = null)
    {
        foreach (var c in items)
        {
            Controls.Remove(c);
            if (keep == null || !keep.Contains(c)) c.Dispose();
        }
        items.Clear();
    }

    public int ContentHeight { get; private set; }
    public event Action? ContentChanged;
    private bool laying;

    protected override void OnLayout(LayoutEventArgs e)
    {
        if (laying) return;
#if BUBBLE_TEST
        Ui.StackLayouts++;
#endif
        laying = true;
        int margin = this.Px(14);
        int w = ClientSize.Width - margin * 2;
        int y = AutoScrollPosition.Y;
        foreach (var c in items)
        {
            if (!c.Visible) continue;
            if (c is Caption cap)
            {
                if (cap.Text.Length == 0) { cap.Height = 0; continue; }
                cap.FitWidth(w + margin * 2 - this.Px(8));
                cap.Location = new Point(this.Px(4), y);
            }
            else
            {
                c.Width = w;
                if (c is IFitWidth f) f.FitWidth(w);
                c.Location = new Point(margin, y);
            }
            y += c.Height;
        }
        int old = ContentHeight;
        ContentHeight = y - AutoScrollPosition.Y;
        AutoScrollMinSize = new Size(0, ContentHeight);
        laying = false;
        if (old != ContentHeight && IsHandleCreated) BeginInvoke(() => ContentChanged?.Invoke());
        base.OnLayout(e);
    }
}
