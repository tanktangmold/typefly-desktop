namespace Typefly;

/// 0.8.3：点任务栏右下角的「中」（或「英」「あ」…）弹出的菜单，和 Mac 菜单栏的输入法菜单一样：
/// 上面是打开了的输入语言（勾着的是现在打的，右边写着它的翻译键），点一个就换；下面是「设置…」。
/// 以前点「中」直接开设置、托盘里另有一个紫色图标，两个入口重复，用户找不到在哪换语言。
/// 换语言只写注册表 InputMode（和右键菜单、候选条上的语言按钮一样）：菜单收起、回到原来的程序时输入法跟着换。
internal static class LanguageMenu
{
    private static Form? host;
    private static ContextMenuStrip? menu;
    private static long closedAt;

    public static void ToggleAt(Point? at)
    {
        // 菜单开着时再点一下图标：菜单先因为失去焦点收起了，这一下不要又打开
        if (menu is { Visible: true } || Environment.TickCount64 - closedAt < 300) { menu?.Close(); return; }
        ShowAt(at ?? Cursor.Position);
    }

    private static void ShowAt(Point at)
    {
        menu?.Dispose();
        menu = Build(at);
        // 后台程序弹的菜单要先有一个拿着焦点的窗口：点别处时它失去焦点，菜单才会收起（托盘图标也是这样做的）
        host ??= new Form
        {
            FormBorderStyle = FormBorderStyle.None, ShowInTaskbar = false, StartPosition = FormStartPosition.Manual,
            Size = new Size(1, 1), Opacity = 0, TopMost = true,
        };
        host.Location = at;
        host.Show();
        host.Activate();
        menu.Closed += (_, _) => { closedAt = Environment.TickCount64; host?.Hide(); };
        // 从图标上方弹出（任务栏在下面）
        menu.Show(at, ToolStripDropDownDirection.AboveLeft);
        Log.Write($"语言菜单：打开（{menu.Items.Count} 项）");
    }

    private static ContextMenuStrip Build(Point at)
    {
        var m = Ui.Menu();
        var on = ImePrefs.InputModes;
        var current = ImePrefs.CurrentInputMode;
        foreach (var mode in InputLanguages.All.Where(x => on.Contains(x.Tag)))
        {
            var key = ImePrefs.HotkeyText(ImePrefs.LangKey(mode.Tag));
            var item = new ToolStripMenuItem(L.T(mode.Label)) { Checked = mode.Tag == current, ShortcutKeyDisplayString = key };
            var tag = mode.Tag;
            item.Click += (_, _) =>
            {
                ImePrefs.CurrentInputMode = tag;
                Log.Write($"语言菜单：换成 {tag}");
            };
            m.Items.Add(item);
        }
        m.Items.Add(new ToolStripSeparator());
        // 0.9.3 截图（和 Mac 输入法菜单里的「截图 ⌃⌥A」一样）：菜单收起后再开始，不把菜单拍进去
        var shotKey = ImePrefs.ScreenshotKey;
        m.Items.Add(new ToolStripMenuItem(L.T("截图"), null, (_, _) => Program.Ui.BeginInvoke(async () => { await Task.Delay(250); Screenshot.Start(); }))
            { ShortcutKeyDisplayString = shotKey.Vk == 0 ? "" : ImePrefs.HotkeyText(shotKey) });
        // 0.9.5 语音输入（用户 12-15：设置里没找到）：菜单里直达
        m.Items.Add(new ToolStripMenuItem(L.T("语音输入…"), null, (_, _) => SettingsPanel.ShowPageAt(at, "voice"))
            { ShortcutKeyDisplayString = ImePrefs.VoiceOn ? L.F("按住{0}", Voice.KeyLabel(ImePrefs.VoiceKey)) : L.T("关") });
        m.Items.Add(L.T("iPhone 版（App Store）…"), null, (_, _) => PhoneApp.Open("菜单"));   // 0.9.4 和 Mac 1.0.80 一样
        m.Items.Add(L.T("设置（AI 服务、说话风格、快捷键）…"), null, (_, _) => SettingsPanel.ShowAt(at));
        m.Items.Add(new ToolStripMenuItem($"自由输入法 Typefly {Tray.Version}") { Enabled = false });
        return m;
    }
}
