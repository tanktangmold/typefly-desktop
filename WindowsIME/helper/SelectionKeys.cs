using System.Diagnostics;
using System.Runtime.InteropServices;

namespace Typefly;

/// 0.7.8（用户：在任何 App 里框选一段字，按语言键就译成那种语言）：全局键盘钩子，不在输入法按键的路上。
/// 1. 按下语言键（设置 › 输入语言 每行后面的键）：先拦下，问输入法接不接（正在打字、输入框里选中的字、刚上屏的一段）；
///    输入法接了就交给它。不接：在后台读选中的字（先 UI 自动化，读不了再模拟一次复制、读完把剪贴板还原）。
///    读到了就翻译：能改的地方直接换成译文，只读的（网页正文、PDF、聊天记录）在选区旁边弹出译文（带「复制」）。
///    0.8.8（用户：「框选之后按下快捷键，弹出翻译就可以了」）：判断不了能不能改的一律弹框，不硬贴；
///    弹框和回译浮条是同一张卡片（Bubble：一边收一边显示、字能选、能滚动、不抢焦点）；再按同一个键收起；
///    选中的已经是那种语言：卡片里说一句「已经是X」，不原样返回。
///    没选中：把键原样补发回去（打上记号，自己不再拦），Office、资源管理器的 Alt+数字 照常用。
///    0.8.14（用户：Ctrl+1、2、3 被浏览器占了）：翻译键默认改成 Alt+数字。拦下 Alt+数字 时马上补一个没人用的键（0xE8），
///    免得程序看到「Alt 单按又松开」去激活菜单栏（Chrome 的 ⋮、记事本的菜单、Office 的按键提示）。
/// 2. 选中一段字再双击 Ctrl：一样，译成常用语言（键号最小、不是这段字的语言）；读到选区才在 150 毫秒内告诉向导「接手了」。
/// 不记录、不保存选中的字：日志只写哪个程序、多少字、走的哪条路
internal static class SelectionKeys
{
    private const int WH_KEYBOARD_LL = 13;
    private const int WM_KEYDOWN = 0x0100, WM_KEYUP = 0x0101, WM_SYSKEYDOWN = 0x0104, WM_SYSKEYUP = 0x0105;
    private const uint LLKHF_INJECTED = 0x10;
    private const int WM_TYPEFLY_HOTKEY = 0x8000 + 0x33;   // WM_APP + 0x33，和输入法 tsf/Helper.h 一样
    private static readonly UIntPtr Mark = (UIntPtr)0x54594659;   // 自己补发的键（"TYFY"）：钩子不再拦

    [StructLayout(LayoutKind.Sequential)]
    private struct KBDLLHOOKSTRUCT { public uint vkCode, scanCode, flags, time; public UIntPtr extra; }

    private static Thread? thread;
    private static IntPtr hook;
    private static NativeMethods.LowLevelProc? proc;   // 留着引用，免得被回收
    private static volatile Entry[] keys = Array.Empty<Entry>();
    private static System.Threading.Timer? refresh;
    private static readonly HashSet<uint> swallowed = new();   // 拦下了按下的键：它松开也拦（补发时自己发一对）
    private static IntPtr lastFg;
    private static volatile bool lastFgSkip;
    private static System.Threading.Timer? fgWatch;
    private static int seen;   // 钩子收到的键数（只数个数，看钩子还在不在）
    private static long lastKeyAt;   // 钩子最后一次收到按下的键（TickCount64；0.8.15 自检用，不记是哪个键）

    /// 0.8.15 自检：钩子装上没有
    public static bool Installed => hook != IntPtr.Zero;

    /// 0.8.15 自检：最近一个因为「它是管理员身份、我们不是」拦不到的前台程序（只记程序名）
    public static (string Name, DateTime At)? LastElevatedSkip { get; private set; }

    /// 输入法刚说有人在打字：钩子 3 秒内一个键都没收到，前台也不是该跳过的程序 → 钩子没在收键
    /// （前台是管理员程序时钩子本来就收不到，记成 LastElevatedSkip，不算钩子坏了）
    public static bool MissedRecentKey()
    {
        if (hook == IntPtr.Zero || Environment.TickCount64 - Interlocked.Read(ref lastKeyAt) <= 3000) return false;
        var why = SkipWhy(NativeMethods.GetForegroundWindow(), out var name);
        if (why == "elevated") LastElevatedSkip = (name, DateTime.Now);
        return why == null;
    }

    private sealed record Entry(int Index, string Code, int Mods, int Vk);

    public static void Start()
    {
        Refresh();
        refresh = new System.Threading.Timer(_ => Refresh(), null, 2000, 2000);   // 设置里改了键、开关了语言
        // 0.8.0：前台程序该不该拦（管理员程序、命令行…）在后台算好，钩子里只看结果（钩子里查进程太慢）
        fgWatch = new System.Threading.Timer(_ => { try { WatchForeground(); } catch { } }, null, 0, 150);
        // 0.8.0（0.7.9 实测：钩子装上后一个键都没收到）：钩子一次处理太久，Windows 会不声不响把它摘掉。
        // 钩子里用到的方法先编译好，钩子里不查进程、不分配；另外每 30 秒重装一次，被摘了也能自己回来
        foreach (var name in new[] { nameof(Proc), nameof(Match), nameof(Mods), nameof(WatchDoubleCtrl), nameof(MaskAlt) })
            try { System.Runtime.CompilerServices.RuntimeHelpers.PrepareMethod(typeof(SelectionKeys).GetMethod(name, System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.Static)!.MethodHandle); } catch { }
        foreach (var name in new[] { nameof(Voice.OnKey) })
            try { System.Runtime.CompilerServices.RuntimeHelpers.PrepareMethod(typeof(Voice).GetMethod(name, System.Reflection.BindingFlags.NonPublic | System.Reflection.BindingFlags.Public | System.Reflection.BindingFlags.Static)!.MethodHandle); } catch { }
        thread = new Thread(Loop) { IsBackground = true, Name = "selection-keys" };
        thread.Start();
    }

    private static void Refresh()
    {
        try
        {
            var list = ImePrefs.LangKeyList();
            keys = list.Select((x, i) => new Entry(i + 1, x.Code, x.Key.Mods, x.Key.Vk)).Where(e => e.Vk != 0).ToArray();
        }
        catch { }
    }

    private static void Loop()
    {
        proc = Proc;
        Thread.CurrentThread.Priority = ThreadPriority.AboveNormal;
        hook = SetWindowsHookEx(WH_KEYBOARD_LL, proc, NativeMethods.GetModuleHandle(null), 0);
        if (hook == IntPtr.Zero) { Log.Write($"选中翻译：键盘钩子装不上（{Marshal.GetLastWin32Error()}）"); return; }
        Log.Write("选中翻译：键盘钩子装好了");
        SetTimer(IntPtr.Zero, IntPtr.Zero, 30000, IntPtr.Zero);
        long lastReport = Environment.TickCount64;
        while (NativeMethods.GetMessage(out var msg, IntPtr.Zero, 0, 0) > 0)
        {
            if (msg.hwnd == IntPtr.Zero && msg.message == 0x0113 /* WM_TIMER */)
            {
                var fresh = SetWindowsHookEx(WH_KEYBOARD_LL, proc, NativeMethods.GetModuleHandle(null), 0);
                if (fresh != IntPtr.Zero) { var old = hook; hook = fresh; UnhookWindowsHookEx(old); }
                if (Environment.TickCount64 - lastReport >= 600_000)
                {
                    Log.Write($"选中翻译：钩子在，10 分钟收到 {Interlocked.Exchange(ref seen, 0)} 个键");
                    lastReport = Environment.TickCount64;
                }
                continue;
            }
            NativeMethods.TranslateMessage(ref msg);
            NativeMethods.DispatchMessage(ref msg);
        }
    }

    // MARK: 钩子（要快：不读注册表、不碰界面）

    private static IntPtr Proc(int code, IntPtr wParam, IntPtr lParam)
    {
        try
        {
            if (code >= 0)
            {
                // KBDLLHOOKSTRUCT：vkCode 0、flags 8、time 12、dwExtraInfo 16
                uint vk = (uint)Marshal.ReadInt32(lParam, 0), scan = (uint)Marshal.ReadInt32(lParam, 4), flags = (uint)Marshal.ReadInt32(lParam, 8), time = (uint)Marshal.ReadInt32(lParam, 12);
                IntPtr extra = Marshal.ReadIntPtr(lParam, 16);
                int msg = (int)wParam;
                bool down = msg is WM_KEYDOWN or WM_SYSKEYDOWN, up = msg is WM_KEYUP or WM_SYSKEYUP;
                bool injected = (flags & LLKHF_INJECTED) != 0;
                if (down) { seen++; lastKeyAt = Environment.TickCount64; }
                if (extra != (IntPtr)(long)(ulong)Mark)
                {
                    // 0.9.0 按住说话（按住右 Alt）：只看用户真按的键；录音时的 Esc 拦下
                    if (!injected && (down || up) && Voice.OnKey(vk, scan, down)) return (IntPtr)1;
                    if (!injected) WatchDoubleCtrl(vk, down, time);
                    if (up && swallowed.Remove(vk)) return (IntPtr)1;
                    if (down && swallowed.Contains(vk)) return (IntPtr)1;   // 按着不放的自动重复
                    if (down && Match(vk) is { } e && !SkipCached())
                    {
                        swallowed.Add(vk);
                        int mods = Mods();
                        if ((mods & 4) != 0) MaskAlt();
                        ThreadPool.UnsafeQueueUserWorkItem(_ => _ = HotkeyAsync(e, (int)vk, mods, time), null);
                        return (IntPtr)1;
                    }
                }
            }
        }
        catch { }
        return NativeMethods.CallNextHookEx(hook, code, wParam, lParam);
    }

    private static int Mods() =>
        (NativeMethods.GetAsyncKeyState(NativeMethods.VK_SHIFT) < 0 ? 1 : 0) | (NativeMethods.GetAsyncKeyState(NativeMethods.VK_CONTROL) < 0 ? 2 : 0) |
        (NativeMethods.GetAsyncKeyState(NativeMethods.VK_MENU) < 0 ? 4 : 0) |
        (NativeMethods.GetAsyncKeyState(0x5B) < 0 || NativeMethods.GetAsyncKeyState(0x5C) < 0 ? 8 : 0);

    private static Entry? Match(uint vk)
    {
        if (vk is 0x10 or 0x11 or 0x12 or 0xA0 or 0xA1 or 0xA2 or 0xA3 or 0xA4 or 0xA5 or 0x5B or 0x5C) return null;
        var list = keys;
        if (list.Length == 0) return null;
        int mods = Mods();
        if (mods == 0) return null;   // 只认组合键
        foreach (var e in list)
            if (e.Vk == vk && e.Mods == mods) return e;
        return null;
    }

    /// 钩子里用：后台算好的结果。前台刚换、还没算（最多 150 毫秒）：先当可以拦，后台再查一遍
    private static bool SkipCached() => NativeMethods.GetForegroundWindow() == lastFg && lastFgSkip;

    private static void WatchForeground()
    {
        var fg = NativeMethods.GetForegroundWindow();
        if (fg == lastFg) return;
        var why = SkipWhy(fg, out var name);
        if (why == "elevated") LastElevatedSkip = (name, DateTime.Now);
        lastFgSkip = why != null;
        lastFg = fg;
    }

    private static bool SkipForeground() => SkipFor(NativeMethods.GetForegroundWindow());

    /// 前台是自己（设置里正在改键）、命令行窗口（复制 = 中断）、比自己权限高的管理员程序（补发的键送不进去）：不拦。
    /// 0.8.14：以前是「管理员程序都不拦」。用户的电脑关了用户账户控制（UAC），所有程序（Chrome、微信、资源管理器）都算管理员程序，
    /// 结果哪里都不拦，翻译键原样落到程序里（浏览器 Ctrl+1 换标签页）。现在只在对方是管理员、自己不是时才不拦
    private static bool SkipFor(IntPtr fg) => SkipWhy(fg, out _) != null;

    /// 不拦的原因：null = 拦；self / console / unknown / elevated（0.8.15 自检要分出 elevated，告诉用户是哪个程序）
    private static string? SkipWhy(IntPtr fg, out string name)
    {
        name = "";
        NativeMethods.GetWindowThreadProcessId(fg, out uint pid);
        if (pid == 0 || pid == Environment.ProcessId) return "self";
        try
        {
            name = Process.GetProcessById((int)pid).ProcessName;
            if (name.ToLowerInvariant() is "windowsterminal" or "cmd" or "powershell" or "pwsh" or "conhost" or "openconsole" or "wsl" or "mintty" or "putty" or "lockapp" or "consent")
                return "console";
        }
        catch { return "unknown"; }
        return !SelfElevated && Elevated(pid) ? "elevated" : null;
    }

    private static readonly bool SelfElevated = Elevated((uint)Environment.ProcessId);

    /// 测试用：这个程序拦不拦（说明前台程序的情况，不碰键盘）
    internal static string DescribeSkip(uint pid)
    {
        string name;
        try { name = Process.GetProcessById((int)pid).ProcessName; } catch { name = "?"; }
        bool console = name.ToLowerInvariant() is "windowsterminal" or "cmd" or "powershell" or "pwsh" or "conhost" or "openconsole" or "wsl" or "mintty" or "putty" or "lockapp" or "consent";
        return $"{name}: elevated={Elevated(pid)} self={SelfElevated} skip={console || (!SelfElevated && Elevated(pid))}";
    }

    private static bool Elevated(uint pid)
    {
        var h = OpenProcess(0x1000 /* PROCESS_QUERY_LIMITED_INFORMATION */, false, pid);
        if (h == IntPtr.Zero) return true;
        try
        {
            if (!OpenProcessToken(h, 0x0008 /* TOKEN_QUERY */, out var token)) return true;
            try { return GetTokenInformation(token, 20 /* TokenElevation */, out int elevated, 4, out _) && elevated != 0; }
            finally { CloseHandle(token); }
        }
        finally { CloseHandle(h); }
    }

    // 双击 Ctrl：每下按住不超过 300 毫秒、两下之间不超过 350 毫秒，中间没按别的键、没点鼠标（和输入法、向导一样）
    private static bool ctrlDown, clean, upValid, second;
    private static uint downAt, upAt;

    private static void WatchDoubleCtrl(uint vk, bool down, uint time)
    {
        bool ctrl = vk is 0x11 or 0xA2 or 0xA3;
        if (!ctrl)
        {
            if (down) { clean = false; upValid = false; }
            return;
        }
        if (down)
        {
            if (ctrlDown) return;   // 自动重复
            ctrlDown = true;
            if (upValid && clean && time - upAt <= 350)
            {
                upValid = false;
                second = true;
                _ = Task.Run(() => DoubleCtrlAsync(time));
                return;
            }
            downAt = time;
            clean = true;
            return;
        }
        if (!ctrlDown) return;
        ctrlDown = false;
        if (second) { second = false; clean = false; return; }
        bool mouse = NativeMethods.GetAsyncKeyState(0x01) < 0 || NativeMethods.GetAsyncKeyState(0x02) < 0 || NativeMethods.GetAsyncKeyState(0x04) < 0;
        upValid = clean && !mouse && time - downAt <= 300;
        upAt = time;
    }

    // MARK: 后台：问输入法、读选中的字、翻译

    /// 前台程序里自由输入法的消息窗口（输入法在用时每个界面线程一个）：问它接不接这个键。回 true = 输入法接了
    private static bool AskIme(int slot, uint time, out IntPtr fg)
    {
        fg = NativeMethods.GetForegroundWindow();
        var target = ImeWindow(fg);
        if (target == IntPtr.Zero) return false;
        return NativeMethods.SendMessageTimeout(target, WM_TYPEFLY_HOTKEY, (IntPtr)slot, (IntPtr)time, NativeMethods.SMTO_ABORTIFHUNG, 150, out var r) != IntPtr.Zero
               && r == (IntPtr)1;
    }

    /// 前台窗口（正在输入的那个界面线程）里自由输入法的消息窗口；没在用自由输入法回 0
    internal static IntPtr ImeWindow(IntPtr fg)
    {
        uint tid = NativeMethods.GetWindowThreadProcessId(fg, out _);
        var info = new GUITHREADINFO { cbSize = Marshal.SizeOf<GUITHREADINFO>() };
        if (GetGUIThreadInfo(tid, ref info) && info.hwndFocus != IntPtr.Zero)
            tid = NativeMethods.GetWindowThreadProcessId(info.hwndFocus, out _);
        IntPtr target = IntPtr.Zero;
        EnumThreadWindows(tid, (h, _) =>
        {
            var sb = new System.Text.StringBuilder(64);
            GetClassName(h, sb, sb.Capacity);
            if (sb.ToString() == "TypeflyServiceWindow") { target = h; return false; }
            return true;
        }, IntPtr.Zero);
        return target;
    }

    /// 0.9.0 按住说话：光标所在的位置（屏幕坐标）。读不到回 Empty
    internal static Rectangle FocusCaret(IntPtr fg)
    {
        uint tid = NativeMethods.GetWindowThreadProcessId(fg, out _);
        var info = new GUITHREADINFO { cbSize = Marshal.SizeOf<GUITHREADINFO>() };
        if (!GetGUIThreadInfo(tid, ref info) || info.hwndCaret == IntPtr.Zero) return Rectangle.Empty;
        var r = info.rcCaret;
        var pt = new Point(r.Left, r.Top);
        if (!ClientToScreen(info.hwndCaret, ref pt)) return Rectangle.Empty;
        return new Rectangle(pt.X, pt.Y, Math.Max(1, r.Right - r.Left), Math.Max(1, r.Bottom - r.Top));
    }

    /// 0.9.0：按住说话的键开始录音时补一个没人用的键，松开 Alt 时程序不去开菜单栏
    internal static void MaskAltNow() => MaskAlt();

    /// 0.9.0：没在用自由输入法的地方，把识别好的字直接打进去（Unicode 按键，带记号，自己的钩子不拦）
    internal static void TypeText(string text)
    {
        var list = new List<INPUT>(text.Length * 2);
        foreach (char c in text)
        {
            if (c == '\r') continue;
            if (c == '\n') { list.Add(Key(0x0D, false)); list.Add(Key(0x0D, true)); continue; }
            list.Add(new INPUT { type = 1, ki = new KEYBDINPUT { scan = c, flags = 4u, extra = Mark } });
            list.Add(new INPUT { type = 1, ki = new KEYBDINPUT { scan = c, flags = 4u | 2u, extra = Mark } });
        }
        if (list.Count > 0) SendInput((uint)list.Count, list.ToArray(), Marshal.SizeOf<INPUT>());
    }

    private static async Task HotkeyAsync(Entry e, int vk, int mods, uint time)
    {
        try
        {
            var sw = Stopwatch.StartNew();
            if (SkipForeground()) { Reinject(vk, mods); Log.Write("选中翻译：前台程序不拦（刚换过来），键原样补发"); return; }
            // 这个键弹出的卡片还开着：再按一次就收起（不再译一遍）
            var tag = "sel:" + e.Index;
            bool open = false;
            Program.Ui.Invoke(() => open = Bubble.ShownTag == tag);
            if (open) { Program.Ui.Invoke(() => Bubble.HideTag(tag)); Log.Write("选中翻译：再按一次，收起卡片"); return; }
            if (AskIme(e.Index, time, out var fg)) { Log.Write($"选中翻译：{ProcName(fg)}，输入法接了（{sw.ElapsedMilliseconds} ms）"); return; }
            var sel = await ReadAsync(fg, allowCopy: true, budgetMs: 150);
            if (sel == null || sel.Text.Trim().Length == 0)
            {
                Reinject(vk, mods);
                Log.Write($"选中翻译：{ProcName(fg)}，没选中（{sel?.How ?? "读不了"}），键原样补发（{sw.ElapsedMilliseconds} ms）");
                return;
            }
            var lang = Language.Detect(sel.Text);
            if (lang != null && Language.SameLanguage(lang, e.Code))
            {
                // 和 Mac 一样：说一句「已经是X」（不原样返回、不补发键）
                var label = (Language.Find(e.Code) ?? Language.All[0]).Label;
                var at = Where(sel);
                Program.Ui.BeginInvoke(() => Bubble.Show(L.F("译成{0}", label), L.F("已经是{0}", label), at, 1.2, exact: true, tag: tag, closeOnSwitch: true));
                Log.Write($"选中翻译：{ProcName(fg)}，{sel.Text.Length} 字（{sel.How}），已经是 {e.Code}，提示一下");
                return;
            }
            await TranslateAsync(sel, e.Code, fg, sw, tag);
        }
        catch (Exception ex) { Log.Write($"选中翻译出错：{ex.GetType().Name}"); }
    }

    private static async Task DoubleCtrlAsync(uint time)
    {
        try
        {
            var sw = Stopwatch.StartNew();
            if (AskIme(0, time, out var fg)) { Log.Write($"选中翻译：{ProcName(fg)}，双击 Ctrl 输入法接了"); return; }
            if (SkipForeground()) return;
            int budget = 150 - (int)unchecked((uint)Environment.TickCount - time);
            if (budget < 30) { Log.Write("选中翻译：双击 Ctrl 来不及读选中的字"); return; }
            var sel = await ReadAsync(fg, allowCopy: false, budgetMs: budget - 10);   // 复制来不及：向导 150 毫秒后就打开
            if (sel == null || sel.Text.Trim().Length == 0) return;   // 没选中：照旧打开向导
            using (var ev = new EventWaitHandle(false, EventResetMode.ManualReset, @"Local\Typefly.DoubleCtrl.Claimed")) ev.Set();
            var lang = Language.Detect(sel.Text) ?? "";
            var target = ImePrefs.FavoriteFor(lang);
            if (target == "" || Language.SameLanguage(lang, target)) { Log.Write("选中翻译：双击 Ctrl，没有别的语言可译"); return; }
            await TranslateAsync(sel, target, fg, sw, "sel:0");
        }
        catch (Exception ex) { Log.Write($"选中翻译出错：{ex.GetType().Name}"); }
    }

    private sealed record Selection(string Text, bool Editable, Rectangle? Rect, string How);

    /// 先 UI 自动化（限时）；程序不支持再模拟一次 Ctrl+C（读完把剪贴板还原）。
    /// 0.8.8：只有 UI 自动化明说「能改」才算能改；说不清（读不到、只能靠复制读）一律当只读，弹框，不硬贴。
    /// 0.8.10：不是输入框、UI 自动化读到空选区，也复制一下再读
    private static async Task<Selection?> ReadAsync(IntPtr fg, bool allowCopy, int budgetMs)
    {
        var mouse = Cursor.Position;
        var uiaTask = Task.Run(() => UiaSelection.ReadInfo(mouse));
        var done = await Task.WhenAny(uiaTask, Task.Delay(Math.Max(20, budgetMs)));
        UiaSelection.Info? info = done == uiaTask ? uiaTask.Result : null;
        if (!NeedsCopy(info)) return new Selection(info!.Text, info.Editable == true, info.Rect, "uia");
        // 0.8.10（和 Mac 1.0.61 一样）：焦点不是输入框、又读到空选区（微信聊天记录这类不告诉输入法选了什么的地方），
        // 和读不了一样，替用户按一下 Ctrl+C 读（补发的键带 Mark，自己的钩子不当成别的键），读完还原剪贴板；复制到空的就是真没选中
        bool uiaEmpty = info != null;
        if (!allowCopy || NativeMethods.GetForegroundWindow() != fg) return uiaEmpty ? new Selection("", false, null, "uia") : null;
        var text = await CopyAsync();
        string how = uiaEmpty ? "uia-empty+copy" : "copy";
        return text == null ? new Selection("", false, null, how) : new Selection(text, false, null, how);
    }

    /// 要不要靠复制读：UI 自动化读不了，或者不是输入框又读到空选区
    internal static bool NeedsCopy(UiaSelection.Info? info) => info == null || (info.Text.Trim().Length == 0 && !info.InputField);

    /// 卡片放在选区下面（读不到选区的位置：鼠标那里）
    private static Rectangle Where(Selection sel) =>
        sel.Rect is { } r ? new Rectangle(r.Left, r.Top, Math.Max(1, r.Width), Math.Max(1, r.Height)) : new Rectangle(Cursor.Position, new Size(1, 22));

    private static async Task<string?> CopyAsync()
    {
        uint before = NativeMethods.GetClipboardSequenceNumber();
        IDataObject? saved = null;
        Program.Ui.Invoke(() => saved = SelectionWatcher.SnapshotClipboard());
        ClipboardWatcher.SuppressFor(1500);
        Chord('C');
        for (int i = 0; i < 10 && NativeMethods.GetClipboardSequenceNumber() == before; i++) await Task.Delay(15);
        if (NativeMethods.GetClipboardSequenceNumber() == before) return null;   // 没拷到：没选中
        await Task.Delay(20);
        string? text = null;
        Program.Ui.Invoke(() =>
        {
            try { text = Clipboard.ContainsText() ? Clipboard.GetText() : null; } catch { }
            Restore(saved);
        });
        return text;
    }

    private static void Restore(IDataObject? saved)
    {
        ClipboardWatcher.SuppressFor(1000);
        try
        {
            if (saved != null) Clipboard.SetDataObject(saved, true);
            else Clipboard.Clear();
        }
        catch { }
    }

    private static async Task TranslateAsync(Selection sel, string code, IntPtr fg, Stopwatch sw, string tag)
    {
        var text = sel.Text.Trim();
        if (text.Length > 4000) { Log.Write($"选中翻译：{text.Length} 字，太长不译"); return; }
        var target = Language.Find(code) ?? Language.All[0];
        var title = L.F("译成{0}", target.Label);
        var at = Where(sel);
        Log.Write($"选中翻译：{ProcName(fg)}，{text.Length} 字（{sel.How}），译成 {code}，{(sel.Editable ? "换掉" : "旁边弹出")}（读到用了 {sw.ElapsedMilliseconds} ms）");
        int closed = 0;
        Program.Ui.Invoke(() => { Bubble.Show(title, L.T("正在翻译…"), at, 20, exact: true, streaming: true, tag: tag, closeOnSwitch: true); closed = Bubble.ClosedCount; });
        long lastShown = 0;
        void Progress(string soFar)
        {
            if (sel.Editable) return;
            long t = Environment.TickCount64;
            if (t - lastShown < 100 || soFar.Length == 0) return;
            lastShown = t;
            Program.Ui.BeginInvoke(() => { if (Bubble.ClosedCount == closed) Bubble.Show(title, soFar + " …", at, 20, exact: true, streaming: true, tag: tag, closeOnSwitch: true); });
        }
        string result;
        try { result = await Translator.TranslateAsync(text, target, null, default, Progress); }
        catch (TranslateException ex)
        {
            Program.Ui.BeginInvoke(() => { if (Bubble.ClosedCount == closed) Bubble.Show(L.T("翻译没成"), ex.Message, at, 12, exact: true, tag: tag, closeOnSwitch: true); });
            Log.Write("选中翻译：没译成");
            return;
        }
        bool userClosed = false;
        Program.Ui.Invoke(() => userClosed = Bubble.ClosedCount != closed);
        if (sel.Editable && !userClosed && NativeMethods.GetForegroundWindow() == fg)
        {
            Program.Ui.Invoke(Bubble.HideNow);
            await PasteAsync(result);
            Log.Write($"选中翻译：换好了（{sw.ElapsedMilliseconds} ms）");
            return;
        }
        if (userClosed) { Log.Write("选中翻译：卡片被关了，不再弹"); return; }
        Program.Ui.BeginInvoke(() => Bubble.Show(title, result, at, 30, exact: true, copy: result, tag: tag, closeOnSwitch: true));
        Log.Write($"选中翻译：弹出译文（{sw.ElapsedMilliseconds} ms）");
    }

    /// 选中的字还在：把译文放进剪贴板粘贴过去（换掉选中的字），再把剪贴板还原
    private static async Task PasteAsync(string text)
    {
        IDataObject? saved = null;
        Program.Ui.Invoke(() =>
        {
            saved = SelectionWatcher.SnapshotClipboard();
            ClipboardWatcher.SuppressFor(1500);
            try { Clipboard.SetText(text); } catch { }
        });
        Chord('V');
        await Task.Delay(400);
        Program.Ui.Invoke(() => Restore(saved));
    }

    // MARK: 补发按键（带记号，自己的钩子不拦）

    [StructLayout(LayoutKind.Sequential)]
    private struct INPUT { public uint type; public KEYBDINPUT ki; private ulong pad; }
    [StructLayout(LayoutKind.Sequential)]
    private struct KEYBDINPUT { public ushort vk, scan; public uint flags, time; public UIntPtr extra; }

    private static INPUT Key(int vk, bool up) => new() { type = 1, ki = new KEYBDINPUT { vk = (ushort)vk, flags = up ? 2u : 0u, extra = Mark } };

    /// Ctrl + 某个键：用户还按着 Ctrl 就不再按（也不松开，免得程序以为 Ctrl 松了）
    private static void Chord(char key)
    {
        bool ctrl = NativeMethods.GetAsyncKeyState(NativeMethods.VK_CONTROL) < 0;
        var list = new List<INPUT>();
        // 用户按着的 Shift、Alt 先松开（不然变成 Ctrl+Shift+V 之类），完了再按回去
        bool shift = NativeMethods.GetAsyncKeyState(NativeMethods.VK_SHIFT) < 0, alt = NativeMethods.GetAsyncKeyState(NativeMethods.VK_MENU) < 0;
        if (shift) list.Add(Key(NativeMethods.VK_SHIFT, true));
        if (alt) list.Add(Key(NativeMethods.VK_MENU, true));
        if (!ctrl) list.Add(Key(NativeMethods.VK_CONTROL, false));
        list.Add(Key(key, false));
        list.Add(Key(key, true));
        if (!ctrl) list.Add(Key(NativeMethods.VK_CONTROL, true));
        if (alt) list.Add(Key(NativeMethods.VK_MENU, false));
        if (shift) list.Add(Key(NativeMethods.VK_SHIFT, false));
        if (alt) { list.Add(Key(MaskVk, false)); list.Add(Key(MaskVk, true)); }   // 按回去的 Alt 后面也垫一个键，用户松开 Alt 时不激活菜单
        SendInput((uint)list.Count, list.ToArray(), Marshal.SizeOf<INPUT>());
    }

    /// 0.8.14：没人用的虚拟键（AutoHotkey 也用它）：Alt 按下和松开之间有了别的键，程序就不把它当成单按 Alt 去开菜单
    private const int MaskVk = 0xE8;

    private static void MaskAlt()
    {
        var list = new[] { Key(MaskVk, false), Key(MaskVk, true) };
        SendInput((uint)list.Length, list, Marshal.SizeOf<INPUT>());
    }

    /// 没选中：把拦下的键原样补发（按下 + 松开）；按的时候带着的 Ctrl 等已经松了就补上
    private static void Reinject(int vk, int mods)
    {
        var now = Mods();
        var list = new List<INPUT>();
        var extra = new List<int>();
        void Need(int bit, int modVk) { if ((mods & bit) != 0 && (now & bit) == 0) { list.Add(Key(modVk, false)); extra.Add(modVk); } }
        Need(2, NativeMethods.VK_CONTROL);
        Need(1, NativeMethods.VK_SHIFT);
        Need(4, NativeMethods.VK_MENU);
        list.Add(Key(vk, false));
        list.Add(Key(vk, true));
        foreach (var m in extra) list.Add(Key(m, true));
        SendInput((uint)list.Count, list.ToArray(), Marshal.SizeOf<INPUT>());
    }

    private static string ProcName(IntPtr hwnd)
    {
        try
        {
            NativeMethods.GetWindowThreadProcessId(hwnd, out uint pid);
            return Process.GetProcessById((int)pid).ProcessName;
        }
        catch { return "?"; }
    }

    // MARK: Win32

    [StructLayout(LayoutKind.Sequential)]
    private struct RECT { public int Left, Top, Right, Bottom; }
    [StructLayout(LayoutKind.Sequential)]
    private struct GUITHREADINFO
    {
        public int cbSize, flags;
        public IntPtr hwndActive, hwndFocus, hwndCapture, hwndMenuOwner, hwndMoveSize, hwndCaret;
        public RECT rcCaret;
    }

    private delegate bool EnumProc(IntPtr hwnd, IntPtr l);
    [DllImport("user32.dll", SetLastError = true)] private static extern IntPtr SetWindowsHookEx(int id, NativeMethods.LowLevelProc proc, IntPtr mod, uint thread);
    [DllImport("user32.dll")] private static extern bool UnhookWindowsHookEx(IntPtr hook);
    [DllImport("user32.dll")] private static extern IntPtr SetTimer(IntPtr hwnd, IntPtr id, uint ms, IntPtr proc);
    [DllImport("user32.dll")] private static extern bool GetGUIThreadInfo(uint tid, ref GUITHREADINFO info);
    [DllImport("user32.dll")] private static extern bool ClientToScreen(IntPtr hwnd, ref Point pt);
    [DllImport("user32.dll")] private static extern bool EnumThreadWindows(uint tid, EnumProc proc, IntPtr l);
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] private static extern int GetClassName(IntPtr hwnd, System.Text.StringBuilder sb, int max);
    [DllImport("user32.dll", SetLastError = true)] private static extern uint SendInput(uint n, INPUT[] inputs, int size);
    [DllImport("kernel32.dll")] private static extern IntPtr OpenProcess(uint access, bool inherit, uint pid);
    [DllImport("kernel32.dll")] private static extern bool CloseHandle(IntPtr h);
    [DllImport("advapi32.dll")] private static extern bool OpenProcessToken(IntPtr process, uint access, out IntPtr token);
    [DllImport("advapi32.dll")] private static extern bool GetTokenInformation(IntPtr token, int cls, out int info, int len, out int ret);
}
