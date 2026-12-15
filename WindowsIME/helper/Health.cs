namespace Typefly;

/// 0.8.15 装完自检（0.8.13 那次快捷键全不灵，其实是钩子把所有程序都当成管理员程序跳过了，要能早发现）。
/// 只在有问题时显示在设置面板最上面，每条是用户能照做的一句话；能靠「一键修复」解决的旁边就是按钮。
/// 查：后台程序是不是这次装的版本、键盘钩子在不在 / 收不收得到按键、前台程序是不是拦不到（管理员身份开的）、
/// 有没有程序里还是旧版输入法。日志只写查出了哪几类问题和程序名，不写按键、文字
internal static class Health
{
    internal sealed record Problem(string Code, string Text, bool Fixable);

    private static string imeVersion = "";
    private static DateTime imeAt = DateTime.MinValue;
    private static int missed;   // 输入法说「有人在打字」时，钩子却好几秒没收到键：连着几次

    /// 启动 20 秒后自检一次，写日志（之后每次打开设置面板时再查，显示在最上面）
    public static void Start()
    {
        var timer = new System.Windows.Forms.Timer { Interval = 20000 };
        timer.Tick += (_, _) =>
        {
            timer.Stop();
            timer.Dispose();
            var list = Check();
            Log.Write(list.Count == 0 ? "自检：没问题" : $"自检：{list.Count} 个问题（{string.Join("、", list.Select(p => p.Code))}）");
        };
        timer.Start();
    }

    /// 输入法打字时报来（每 2 秒最多一次）：它的版本。顺便看钩子有没有收到同一批键
    public static void ImeKey(string version)
    {
        imeVersion = version;
        imeAt = DateTime.Now;
        missed = SelectionKeys.MissedRecentKey() ? missed + 1 : 0;
        if (missed == 3) Log.Write("自检：输入法在打字，键盘钩子却没收到按键");
    }

    public static List<Problem> Check()
    {
        var list = new List<Problem>();
        // 1. 后台程序是不是这次装的版本（装好的版本写在安装文件夹的 current.txt：「0.8.15-日期」）
        try
        {
            var current = Path.Combine(Upgrades.InstallDir, "current.txt");
            if (File.Exists(current))
            {
                var installed = File.ReadAllText(current).Trim().Split('-')[0];
                if (installed.Length > 0 && installed != Tray.Version)
                    list.Add(new("version", L.F("后台程序还是 {0}，新装的是 {1}：点「一键修复」重启它", Tray.Version, installed), true));
            }
        }
        catch { }
        // 2. 键盘钩子（翻译键、选中翻译、双击 Ctrl 都靠它）
        if (!SelectionKeys.Installed)
            list.Add(new("hook", L.T("翻译键的键盘钩子没装上：点「一键修复」重启后台程序；还不行就重启电脑"), true));
        else if (missed >= 3)
            list.Add(new("hook-silent", L.T("键盘钩子收不到按键，翻译键拦不到：点「一键修复」重启后台程序；还不行就重启电脑"), true));
        // 3. 前台程序拦不到（它用管理员身份开着、后台程序不是）
        if (SelectionKeys.LastElevatedSkip is { } skip && DateTime.Now - skip.At < TimeSpan.FromMinutes(30))
            list.Add(skip.Name.Equals("explorer", StringComparison.OrdinalIgnoreCase)
                ? new("elevated", L.T("Windows 桌面用管理员身份在跑，翻译键在各个程序里都拦不到：请重启电脑"), false)
                : new("elevated", L.F("「{0}」用管理员身份开着，翻译键在里面拦不到：关掉它再正常打开（不要选「以管理员身份运行」）", skip.Name), false));
        // 0.9.0 右 Alt 是 AltGr（这台电脑的键盘布局拿它打特殊字母）：按住说话换个键
        if (Voice.AltGrSeen && ImePrefs.VoiceOn && ImePrefs.VoiceKey == 0xA5)
            list.Add(new("altgr", L.T("这台电脑的键盘布局里右 Alt 用来打特殊字母（AltGr），按住说话用不了它：在设置 › 语音输入 里把按住说话的键换成别的键（比如右 Ctrl）"), false));
        // 0.9.3 截图键被别的程序占着（RegisterHotKey 没成）
        if (Screenshot.KeyBusy && ImePrefs.ScreenshotOn)
            list.Add(new("shotkey", L.F("截图键 {0} 被别的程序占用了：在设置 › 截图 里换一个键", ImePrefs.HotkeyText(ImePrefs.ScreenshotKey)), false));
        // 4. 有程序里还是旧版输入法（装新版前就开着、还没切换过窗口）
        if (imeVersion.Length > 0 && imeVersion != Tray.Version && DateTime.Now - imeAt < TimeSpan.FromMinutes(30))
            list.Add(new("old-ime", L.F("刚才打字的程序里还是旧版输入法 {0}：切到别的窗口再切回来就换成新版", imeVersion), false));
        return list;
    }

#if BUBBLE_TEST
    internal static void FakeImeForTest(string version) { imeVersion = version; imeAt = DateTime.Now; missed = 3; }
#endif
}
