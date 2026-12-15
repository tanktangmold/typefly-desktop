using System.Runtime.InteropServices;

namespace Typefly;

/// 看外文：选中外文连按两下 Ctrl+C，在鼠标旁弹出中文意思（和 Mac 版 ClipboardWatcher 一致）。
/// 后台程序一直在看剪贴板（网页、PDF 没有输入框也行）。
/// 单按一下 Ctrl+C 就是普通的拷贝：不弹，但会记下对方的语言和原话（15 分钟内按 翻译键 照对方的话写成回复，3 小时内当参考）
internal static class ClipboardWatcher
{
    private static string? partnerText;
    private static DateTime partnerAt = DateTime.MinValue;
    private static uint ignoreSequence;
    private static CancellationTokenSource? cts;

    // 连按两下：两次拷贝相隔 0.06～0.8 秒。同一次拷贝里程序分几次写剪贴板（几毫秒内连着来）只算一次
    private static long copyStartedAt;    // 这一次拷贝的第一条通知
    private static long lastNotifyAt;
    private static long previousCopyAt;   // 上一次拷贝
    private const int SameCopyMs = 40, DoubleMinMs = 60, DoubleMaxMs = 800;

    /// 对方刚发来的那段外文（翻译回复、润色时当上下文），3 小时后不用
    public static string? RecentPartnerText =>
        DateTime.Now - partnerAt < (ImePrefs.PartnerFromSelection ? TimeSpan.FromMinutes(15) : TimeSpan.FromHours(3)) ? partnerText : null;

    /// 选中回复：选中了对方的话（拖着选、双击选）。只放在内存里，不写日志、不存盘
    public static void SetSelectedPartner(string text, string lang)
    {
        // 刚选过客人的一大段话，又选 / 拷贝了一个短词（ターコイズ 之类，拿去回复里用）：不顶掉那一大段
        if (KeepsLongerContext(text)) return;
        ImePrefs.SetSelectedPartner(lang);
        partnerText = text;
        partnerAt = DateTime.Now;
    }

    private static bool KeepsLongerContext(string text) =>
        text.Length < 15 && FreshPartnerText is { } old && old.Length > text.Length;

    /// 15 分钟内选中 / 拷贝的对方的话：按它写客服回复（商务、敬语，用上对方的关键词）
    public static string? FreshPartnerText => DateTime.Now - partnerAt < TimeSpan.FromMinutes(15) ? partnerText : null;

    public static void Start(Control host)
    {
        if (!Native.AddClipboardFormatListener(host.Handle)) Log.Write("监听剪贴板失败");
    }

    /// 自己拷贝的（表情包）：不当成对方发来的。在写剪贴板之后调
    public static void IgnoreCurrentChange() => ignoreSequence = Native.GetClipboardSequenceNumber();

    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    private static extern uint RegisterClipboardFormat(string name);
    [DllImport("user32.dll")]
    private static extern bool IsClipboardFormatAvailable(uint format);

    private static readonly uint excludeFormat = RegisterClipboardFormat("ExcludeClipboardContentFromMonitorProcessing");
    private static readonly uint historyFormat = RegisterClipboardFormat("CanIncludeInClipboardHistory");
    private static readonly uint viewerIgnoreFormat = RegisterClipboardFormat("Clipboard Viewer Ignore");

    [DllImport("user32.dll", SetLastError = true)] private static extern bool OpenClipboard(IntPtr owner);
    [DllImport("user32.dll")] private static extern bool CloseClipboard();
    [DllImport("user32.dll")] private static extern IntPtr GetClipboardData(uint format);
    [DllImport("kernel32.dll")] private static extern IntPtr GlobalLock(IntPtr h);
    [DllImport("kernel32.dll")] private static extern bool GlobalUnlock(IntPtr h);
    [DllImport("kernel32.dll")] private static extern UIntPtr GlobalSize(IntPtr h);

    /// 密码管理器等标了「别让剪贴板工具看」的内容
    private static bool Concealed()
    {
        if (IsClipboardFormatAvailable(excludeFormat) || IsClipboardFormatAvailable(viewerIgnoreFormat)) return true;
        if (!IsClipboardFormatAvailable(historyFormat)) return false;
        // CanIncludeInClipboardHistory = 0：不进剪贴板历史（多半是密码）。直接读那 4 个字节（.NET 的 GetData 读不了这种格式）
        for (int i = 0; i < 3; i++)
        {
            if (!OpenClipboard(IntPtr.Zero)) { Thread.Sleep(20); continue; }
            try
            {
                var h = GetClipboardData(historyFormat);
                if (h == IntPtr.Zero || GlobalSize(h).ToUInt64() < 4) return false;
                var p = GlobalLock(h);
                if (p == IntPtr.Zero) return false;
                try { return Marshal.ReadInt32(p) == 0; }
                finally { GlobalUnlock(h); }
            }
            finally { CloseClipboard(); }
        }
        return false;   // 读不到这个标记：当普通拷贝
    }

    // 诊断（不记内容）：开头 30 次拷贝都记一行，之后只记连按两下的
    private static int logged;
    private static void Trace(bool twice, string what)
    {
        if (!twice && logged >= 30) return;
        logged++;
        Log.Write($"剪贴板：{(twice ? "连按两下" : "拷贝一下")}，{what}");
    }

    private static long suppressUntil;
    /// 划词时模拟的 Ctrl+C、放回原来的剪贴板：这段时间里的变化不算拷贝
    public static void SuppressFor(int ms) => suppressUntil = Math.Max(suppressUntil, Environment.TickCount64 + ms);

    public static async void OnChanged()
    {
        try
        {
            long now = Environment.TickCount64;
            if (now < suppressUntil) { lastNotifyAt = now; return; }
            bool sameCopy = now - lastNotifyAt < SameCopyMs;
            lastNotifyAt = now;
            if (sameCopy) return;
            if (Native.GetClipboardSequenceNumber() == ignoreSequence) return;
            bool twice = now - previousCopyAt is >= DoubleMinMs and <= DoubleMaxMs;
            previousCopyAt = twice ? 0 : now;   // 第三下重新算
            copyStartedAt = now;
            // 等程序写完（几毫秒），再读。
            // 不再看「输入法在不在用」：Windows 上这个状态靠各个程序里的 DLL 报，切窗口、没重开的旧程序都会报错（0.3.1 实测连按两下被挡掉）。
            // 后台程序在跑就说明装着自由输入法；连按两下 Ctrl+C 是有意的动作，设置里能关
            await Task.Delay(SameCopyMs);
            if (copyStartedAt != now) return;
            if (Concealed()) { Trace(twice, "标了不让剪贴板工具看（密码之类），不管"); return; }
            string? text = null;
            for (int i = 0; i < 4 && text == null; i++)
            {
                try { text = Clipboard.ContainsText() ? Clipboard.GetText() : ""; }
                catch { await Task.Delay(60); }   // 别的程序正在写剪贴板
            }
            text = text?.Trim();
            if (string.IsNullOrEmpty(text) || text.Length < 2 || text.Length > 4000) { Trace(twice, $"不是文字或长度不合适（{text?.Length ?? -1} 字）"); return; }
            var lang = Language.Detect(text);
            var native = Language.Native;
            if (lang == null || Language.SameLanguage(lang, native)) { Trace(twice, $"{text.Length} 字，语言 {lang ?? "认不出"}，不是外文"); return; }
            Trace(twice, $"{text.Length} 字，语言 {lang}" + (twice ? (ImePrefs.ClipboardMeaning ? "，显示意思" : "，设置里关了显示意思") : "，记下对方的语言"));
            // 每次拷贝外文都记下：回复时照对方的话写（短词不顶掉刚选的一大段）
            if (KeepsLongerContext(text)) { Trace(twice, "短词，留着刚才那段对方的话"); return; }
            ImePrefs.PartnerLanguage = lang;
            partnerText = text;
            partnerAt = DateTime.Now;
            if (twice && ImePrefs.ClipboardMeaning) await ShowMeaningAsync(text, lang, ImePrefs.MeaningLanguage, Cursor.Position);
        }
        catch (Exception e) { Log.Write($"剪贴板出错：{e.Message}"); }
    }

    private static async Task ShowMeaningAsync(string text, string lang, string native, Point mouse)
    {
        var label = Language.Find(lang)?.Label ?? lang;
        var title = L.F("{0}的意思", label);
        // 鼠标正下方（避开指针）
        var at = new Rectangle(mouse, new Size(1, 22));
        cts?.Cancel();
        cts = new CancellationTokenSource();
        var token = cts.Token;
        Bubble.Show(title, L.T("正在翻译…"), at, 20, exact: true, streaming: true, tag: "copy");
        int closed = Bubble.ClosedCount;   // 用户关了：后面生成的不再弹出来
        long lastShown = 0;
        string latest = "";
        void Progress(string soFar)
        {
            latest = soFar;
            long t = Environment.TickCount64;
            if (t - lastShown < 100) return;
            lastShown = t;
            Program.Ui.BeginInvoke(() => { if (!token.IsCancellationRequested && latest.Length > 0 && Bubble.ClosedCount == closed) Bubble.Show(title, latest + " …", at, 20, exact: true, streaming: true, tag: "copy"); });
        }
        try
        {
            var meaning = await Translator.TranslateAsync(text, Language.Find(native) ?? Language.All[3], null, token, Progress);
            if (token.IsCancellationRequested || Bubble.ClosedCount != closed) return;
            Bubble.Show(title, meaning, at, 20, exact: true, tag: "copy");   // 译完 20 秒后自动关（鼠标停在上面不算）
        }
        catch (TranslateException e)
        {
            if (!token.IsCancellationRequested && Bubble.ClosedCount == closed) Bubble.Show(L.F("看不懂这段{0}", label), e.Message, at, 12, exact: true, tag: "copy");
        }
        catch (OperationCanceledException) { }
    }
}
