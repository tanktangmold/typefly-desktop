using System.Runtime.InteropServices;

namespace Typefly;

/// 选中回复：在任何程序、网页里用鼠标选中别人的话（拖一下、双击、三击），记下来，接着去输入框打回复的意思时第一个按钮就是「回复对方」。
/// 0.8.9 起不再在鼠标旁出「译成中文」按钮（和 Mac 1.0.55 一样删掉）：选中后按 翻译键（默认 Alt+数字） 在旁边弹译文。
/// 选中的字先用 UI 自动化读（不碰剪贴板）；程序不支持时才模拟 Ctrl+C，读完把剪贴板原样放回去。
/// 诊断记录只写长度、语言和读法，绝不写字的内容
internal static class SelectionWatcher
{
    private static Thread? hookThread;
    private static IntPtr mouseHook;
    private static NativeMethods.LowLevelProc? mouseProc;   // 留着引用，免得被回收

    // 鼠标状态（钩子线程写，别处读）
    private static int downX, downY, clicks;
    private static long downAt, lastDownAt;
    public static uint LastMouseEventAt;   // 最近一次鼠标事件（GetTickCount 的值），用来判断之后有没有按键

    private static long inFieldAt;
    /// 在正在打字的输入框里选中了字：不是对方的话
    public static void SelectedInField() => inFieldAt = Environment.TickCount64;

    private static int logged;

    public static void Start()
    {
        hookThread = new Thread(HookLoop) { IsBackground = true, Name = "Typefly mouse" };
        hookThread.SetApartmentState(ApartmentState.STA);
        hookThread.Start();
    }

    private static void HookLoop()
    {
        mouseProc = MouseProc;
        mouseHook = NativeMethods.SetWindowsHookEx(NativeMethods.WH_MOUSE_LL, mouseProc, NativeMethods.GetModuleHandle(null), 0);
        if (mouseHook == IntPtr.Zero) { Log.Write("划词：装不上鼠标钩子"); return; }
        while (NativeMethods.GetMessage(out var msg, IntPtr.Zero, 0, 0) > 0)
        {
            NativeMethods.TranslateMessage(ref msg);
            NativeMethods.DispatchMessage(ref msg);
        }
    }

    /// 钩子里只记位置和时间，马上返回（慢了会拖慢整个系统的鼠标）
    private static IntPtr MouseProc(int code, IntPtr wParam, IntPtr lParam)
    {
        if (code >= 0)
        {
            var info = Marshal.PtrToStructure<NativeMethods.MSLLHOOKSTRUCT>(lParam);
            LastMouseEventAt = info.time;
            int msg = wParam.ToInt32();
            if (msg == NativeMethods.WM_LBUTTONDOWN)
            {
                long now = Environment.TickCount64;
                bool near = Math.Abs(info.pt.x - downX) <= 4 && Math.Abs(info.pt.y - downY) <= 4;
                clicks = near && now - lastDownAt <= NativeMethods.GetDoubleClickTime() ? clicks + 1 : 1;
                lastDownAt = now;
                downAt = now;
                downX = info.pt.x;
                downY = info.pt.y;
            }
            else if (msg == NativeMethods.WM_LBUTTONUP)
            {
                bool drag = Math.Abs(info.pt.x - downX) > 5 || Math.Abs(info.pt.y - downY) > 5;
                if ((drag || clicks >= 2) && ImePrefs.SelectionReply)
                {
                    var down = new Point(downX, downY);
                    var up = new Point(info.pt.x, info.pt.y);
                    long at = Environment.TickCount64;
                    Task.Run(() => CheckAsync(down, up, at));
                }
            }
        }
        return NativeMethods.CallNextHookEx(mouseHook, code, wParam, lParam);
    }

    private static void Trace(string what)
    {
        if (logged >= 40) return;
        logged++;
        Log.Write("划词：" + what);
    }

    /// 在线程池（MTA）里跑：UI 自动化读别的程序可能慢，不能卡界面线程
    private static async Task CheckAsync(Point down, Point up, long at)
    {
        try
        {
            await Task.Delay(120);   // 等程序把选中的范围更新好
            if (lastDownAt > at) return;   // 又点了一下：作废
            var hwnd = NativeMethods.WindowFromPoint(new NativeMethods.POINT { x = down.X, y = down.Y });
            var top = NativeMethods.GetAncestor(hwnd, NativeMethods.GA_ROOT);
            if (top == IntPtr.Zero) return;
            NativeMethods.GetWindowThreadProcessId(top, out uint pid);
            if (pid == Environment.ProcessId) return;
            string proc;
            try { proc = System.Diagnostics.Process.GetProcessById((int)pid).ProcessName.ToLowerInvariant(); }
            catch { return; }
            // 桌面、任务栏、文件夹（拖的是文件）不管
            if (proc is "explorer" or "searchhost" or "startmenuexperiencehost" or "shellexperiencehost" or "lockapp") return;
            // 按在标题栏、滚动条上拖：是在挪窗口、滚动，不是选字
            if (NativeMethods.SendMessageTimeout(hwnd, NativeMethods.WM_NCHITTEST, IntPtr.Zero, (IntPtr)((down.Y << 16) | (down.X & 0xFFFF)),
                                                 NativeMethods.SMTO_ABORTIFHUNG, 150, out var hit) != IntPtr.Zero && hit.ToInt64() != 1)
                return;

            // 在正在打字的输入框里选的：是自己的字，不是对方的话
            if (Environment.TickCount64 - inFieldAt < 1500) return;
            string how = "uia";
            string? text = UiaSelection.Read(up);
            if (text == null)
            {
                // 这个程序不支持 UI 自动化读选中的字：模拟一下 Ctrl+C（命令行窗口里 Ctrl+C 是中断，不能按）
                if (proc is "windowsterminal" or "cmd" or "powershell" or "pwsh" or "conhost" or "openconsole" or "wsl" or "mintty" or "putty") return;
                if (NativeMethods.GetAsyncKeyState(NativeMethods.VK_CONTROL) < 0 || NativeMethods.GetAsyncKeyState(NativeMethods.VK_SHIFT) < 0 ||
                    NativeMethods.GetAsyncKeyState(NativeMethods.VK_MENU) < 0)
                    return;
                if (NativeMethods.GetForegroundWindow() != top) return;
                how = "copy";
                text = await CopySelectionAsync();
            }
            text = text?.Trim();
            if (string.IsNullOrEmpty(text) || text.Length < 2 || text.Length > 4000) return;
            if (lastDownAt > at) return;
            var lang = Language.Detect(text);
            if (lang == null) return;
            ClipboardWatcher.SetSelectedPartner(text, lang);
            Trace($"{text.Length} 字，语言 {lang}（{how}），记下要回复的话（15 分钟）");
        }
        catch (Exception e) { Trace("出错 " + e.GetType().Name); }
    }

    /// 模拟 Ctrl+C 拿选中的字，再把剪贴板原来的东西放回去
    private static async Task<string?> CopySelectionAsync()
    {
        uint before = NativeMethods.GetClipboardSequenceNumber();
        IDataObject? saved = null;
        Program.Ui.Invoke(() => saved = SnapshotClipboard());
        ClipboardWatcher.SuppressFor(1500);
        NativeMethods.SendCtrlC();
        for (int i = 0; i < 15 && NativeMethods.GetClipboardSequenceNumber() == before; i++) await Task.Delay(20);
        if (NativeMethods.GetClipboardSequenceNumber() == before) return null;   // 什么也没拷到（没选中字）
        await Task.Delay(30);
        string? text = null;
        Program.Ui.Invoke(() =>
        {
            try { text = Clipboard.ContainsText() ? Clipboard.GetText() : null; } catch { }
            ClipboardWatcher.SuppressFor(1000);
            try
            {
                if (saved != null) Clipboard.SetDataObject(saved, true);
                else Clipboard.Clear();
            }
            catch { }
        });
        return text;
    }

    /// 把剪贴板现在的内容复制一份（能读的格式都留下）
    internal static IDataObject? SnapshotClipboard()
    {
        try
        {
            var src = Clipboard.GetDataObject();
            if (src == null) return null;
            var copy = new DataObject();
            int n = 0;
            foreach (var f in src.GetFormats(false))
            {
                try
                {
                    var d = src.GetData(f, false);
                    if (d != null) { copy.SetData(f, false, d); n++; }
                }
                catch { }
            }
            return n > 0 ? copy : null;
        }
        catch { return null; }
    }
}

/// 用 UI 自动化（Windows 自带，读屏软件也用它）读「当前选中的字」
internal static class UiaSelection
{
    private const int UIA_TextPatternId = 10014;

    /// 返回选中的字；读不了（程序不支持）返回 null；支持但没选中返回 ""
    public static string? Read(Point mouse)
    {
        IUIAutomation? uia = null;
        try
        {
            uia = (IUIAutomation)new CUIAutomation();
            string? r = null;
            if (uia.GetFocusedElement(out var focused) == 0 && focused != null) r = FromElement(focused);
            if (r == null && uia.ElementFromPoint(new NativeMethods.POINT { x = mouse.X, y = mouse.Y }, out var under) == 0 && under != null)
                r = FromElement(under);
            return r;
        }
        catch { return null; }
    }

    /// 0.7.8 选中翻译用：焦点上（读不到再看鼠标下）选中的字、那里能不能改、选区在屏幕上的位置。
    /// 读不了（程序不支持）返回 null；支持但没选中 Text = ""
    /// InputField：焦点是输入框（Edit、ComboBox、能改的 Document）。选区读出来是空的时候用：
    /// 输入框里读到空 = 真没选中；别的地方（比如微信聊天记录）读到空 = 程序没告诉我们，要靠复制读
    public sealed record Info(string Text, bool? Editable, Rectangle? Rect, bool InputField = false);

    public static Info? ReadInfo(Point mouse)
    {
        try
        {
            var uia = (IUIAutomation)new CUIAutomation();
            Info? r = null;
            if (uia.GetFocusedElement(out var focused) == 0 && focused != null) r = InfoFrom(focused);
            if ((r == null || r.Text == "") && uia.ElementFromPoint(new NativeMethods.POINT { x = mouse.X, y = mouse.Y }, out var under) == 0 && under != null)
                r = InfoFrom(under) is { Text.Length: > 0 } u ? u : r;
            return r;
        }
        catch { return null; }
    }

#if BUBBLE_TEST
    /// 只在测试版里：后台会话没有焦点，直接按窗口读（判断能不能改、选区位置和 ReadInfo 用同一段）
    public static Info? ReadInfoFromHandle(IntPtr hwnd)
    {
        try
        {
            var uia = (IUIAutomation)new CUIAutomation();
            return uia.ElementFromHandle(hwnd, out var el) == 0 && el != null ? InfoFrom(el) : null;
        }
        catch { return null; }
    }
#endif

    private static Info? InfoFrom(IUIAutomationElement el)
    {
        if (el.GetCurrentPattern(UIA_TextPatternId, out var obj) != 0 || obj == null) return null;
        if (obj is not IUIAutomationTextPattern tp) return null;
        if (tp.GetSelection(out var ranges) != 0 || ranges == null) return null;
        if (ranges.get_Length(out int n) != 0 || n < 1) return Empty(el);
        if (ranges.GetElement(0, out var range) != 0 || range == null) return Empty(el);
        string text = range.GetText(4001, out var s) == 0 ? s ?? "" : "";
        if (text.Trim().Length == 0) return Empty(el);
        bool? editable = null;
        try
        {
            // 选区是不是只读（网页正文、PDF、聊天记录是只读；输入框不是）
            if (range.GetAttributeValue(40015 /* UIA_IsReadOnlyAttributeId */, out var ro) == 0 && ro is bool b) editable = !b;
        }
        catch { }
        if (editable == null)
            try
            {
                if (el.GetCurrentPattern(10002 /* UIA_ValuePatternId */, out var vp) == 0 && vp is IUIAutomationValuePattern v &&
                    v.get_CurrentIsReadOnly(out int ro2) == 0)
                    editable = ro2 == 0;
            }
            catch { }
        Rectangle? rect = null;
        try
        {
            if (range.GetBoundingRectangles(out var rs) == 0 && rs != null && rs.Length >= 4)
            {
                double l = rs[0], t = rs[1], r2 = rs[0] + rs[2], b2 = rs[1] + rs[3];
                for (int i = 4; i + 3 < rs.Length; i += 4)
                {
                    l = Math.Min(l, rs[i]); t = Math.Min(t, rs[i + 1]);
                    r2 = Math.Max(r2, rs[i] + rs[i + 2]); b2 = Math.Max(b2, rs[i + 1] + rs[i + 3]);
                }
                if (r2 > l && b2 > t) rect = Rectangle.FromLTRB((int)l, (int)t, (int)r2, (int)b2);
            }
        }
        catch { }
        return new Info(text, editable, rect);
    }

    /// 读到的选区是空的：记下焦点是不是输入框
    private static Info Empty(IUIAutomationElement el)
    {
        int type = 0;
        bool? editable = null;
        try { el.get_CurrentControlType(out type); } catch { }
        try
        {
            if (el.GetCurrentPattern(10002 /* UIA_ValuePatternId */, out var vp) == 0 && vp is IUIAutomationValuePattern v &&
                v.get_CurrentIsReadOnly(out int ro) == 0)
                editable = ro == 0;
        }
        catch { }
        return new Info("", editable, null, IsInputField(type, editable));
    }

    /// 50004 Edit、50003 ComboBox 是输入框；50030 Document 只有明说能改才算（网页正文、PDF 也是 Document）
    internal static bool IsInputField(int controlType, bool? editable) =>
        controlType is 50004 or 50003 || (controlType == 50030 && editable == true);

    private static string? FromElement(IUIAutomationElement el)
    {
        if (el.GetCurrentPattern(UIA_TextPatternId, out var obj) != 0 || obj == null) return null;
        if (obj is not IUIAutomationTextPattern tp) return null;
        if (tp.GetSelection(out var ranges) != 0 || ranges == null) return null;
        if (ranges.get_Length(out int n) != 0 || n < 1) return "";
        if (ranges.GetElement(0, out var range) != 0 || range == null) return "";
        return range.GetText(4001, out var s) == 0 ? s ?? "" : "";
    }

    [ComImport, Guid("ff48dba4-60ef-4201-aa87-54103eef594e")]
    private class CUIAutomation { }

    [ComImport, Guid("30cbe57d-d9d0-452a-ab13-7ac5ac4825ee"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IUIAutomation
    {
        void CompareElements();
        void CompareRuntimeIds();
        void GetRootElement();
        [PreserveSig] int ElementFromHandle(IntPtr hwnd, out IUIAutomationElement el);
        [PreserveSig] int ElementFromPoint(NativeMethods.POINT pt, out IUIAutomationElement el);
        [PreserveSig] int GetFocusedElement(out IUIAutomationElement el);
    }

    [ComImport, Guid("d22108aa-8ac5-49a5-837b-37bbb3d7591e"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IUIAutomationElement
    {
        void SetFocus();
        void GetRuntimeId();
        void FindFirst();
        void FindAll();
        void FindFirstBuildCache();
        void FindAllBuildCache();
        void BuildUpdatedCache();
        void GetCurrentPropertyValue();
        void GetCurrentPropertyValueEx();
        void GetCachedPropertyValue();
        void GetCachedPropertyValueEx();
        void GetCurrentPatternAs();
        void GetCachedPatternAs();
        [PreserveSig] int GetCurrentPattern(int patternId, [MarshalAs(UnmanagedType.IUnknown)] out object pattern);
        void GetCachedPattern();
        void GetCachedParent();
        void GetCachedChildren();
        void get_CurrentProcessId();
        [PreserveSig] int get_CurrentControlType(out int type);
    }

    [ComImport, Guid("32eba289-3583-42c9-9c59-3b6d9a1e9b6a"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IUIAutomationTextPattern
    {
        void RangeFromPoint();
        void RangeFromChild();
        [PreserveSig] int GetSelection(out IUIAutomationTextRangeArray ranges);
    }

    [ComImport, Guid("a94cd8b1-0844-4cd6-9d2d-640537ab39e9"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IUIAutomationValuePattern
    {
        void SetValue();
        void get_CurrentValue();
        [PreserveSig] int get_CurrentIsReadOnly(out int readOnly);
    }

    [ComImport, Guid("ce4ae76a-e717-4c98-81ea-47371d028eb6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IUIAutomationTextRangeArray
    {
        [PreserveSig] int get_Length(out int length);
        [PreserveSig] int GetElement(int index, out IUIAutomationTextRange range);
    }

    [ComImport, Guid("a543cc6a-f4ae-494b-8239-c814481187a8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    private interface IUIAutomationTextRange
    {
        void Clone();
        void Compare();
        void CompareEndpoints();
        void ExpandToEnclosingUnit();
        void FindAttribute();
        void FindText();
        [PreserveSig] int GetAttributeValue(int attr, [MarshalAs(UnmanagedType.Struct)] out object value);
        [PreserveSig] int GetBoundingRectangles([MarshalAs(UnmanagedType.SafeArray, SafeArraySubType = VarEnum.VT_R8)] out double[] rects);
        void GetEnclosingElement();
        [PreserveSig] int GetText(int maxLength, [MarshalAs(UnmanagedType.BStr)] out string text);
    }
}

internal static class NativeMethods
{
    public const int WH_MOUSE_LL = 14;
    public const int WM_LBUTTONDOWN = 0x0201, WM_LBUTTONUP = 0x0202, WM_RBUTTONDOWN = 0x0204, WM_MBUTTONDOWN = 0x0207;
    public const int WM_MOUSEWHEEL = 0x020A, WM_MOUSEHWHEEL = 0x020E, WM_NCHITTEST = 0x0084;
    public const uint GA_ROOT = 2, SMTO_ABORTIFHUNG = 0x0002;
    public const int VK_CONTROL = 0x11, VK_SHIFT = 0x10, VK_MENU = 0x12;

    public delegate IntPtr LowLevelProc(int code, IntPtr wParam, IntPtr lParam);

    [StructLayout(LayoutKind.Sequential)] public struct POINT { public int x, y; }
    [StructLayout(LayoutKind.Sequential)]
    public struct MSLLHOOKSTRUCT { public POINT pt; public uint mouseData, flags, time; public UIntPtr extra; }
    [StructLayout(LayoutKind.Sequential)]
    public struct MSG { public IntPtr hwnd; public uint message; public IntPtr wParam, lParam; public uint time; public POINT pt; }
    [StructLayout(LayoutKind.Sequential)] public struct LASTINPUTINFO { public uint cbSize, dwTime; }

    [DllImport("user32.dll", SetLastError = true)] public static extern IntPtr SetWindowsHookEx(int id, LowLevelProc proc, IntPtr mod, uint thread);
    [DllImport("user32.dll")] public static extern IntPtr CallNextHookEx(IntPtr hook, int code, IntPtr wParam, IntPtr lParam);
    [DllImport("kernel32.dll", CharSet = CharSet.Unicode)] public static extern IntPtr GetModuleHandle(string? name);
    [DllImport("user32.dll")] public static extern int GetMessage(out MSG msg, IntPtr hwnd, uint min, uint max);
    [DllImport("user32.dll")] public static extern bool TranslateMessage(ref MSG msg);
    [DllImport("user32.dll")] public static extern IntPtr DispatchMessage(ref MSG msg);
    [DllImport("user32.dll")] public static extern uint GetDoubleClickTime();
    [DllImport("user32.dll")] public static extern IntPtr WindowFromPoint(POINT pt);
    [DllImport("user32.dll")] public static extern IntPtr GetAncestor(IntPtr hwnd, uint flags);
    [DllImport("user32.dll")] public static extern uint GetWindowThreadProcessId(IntPtr hwnd, out uint pid);
    [DllImport("user32.dll")] public static extern IntPtr GetForegroundWindow();
    [DllImport("user32.dll")] public static extern short GetAsyncKeyState(int vk);
    [DllImport("user32.dll")] public static extern uint GetClipboardSequenceNumber();
    [DllImport("user32.dll")] public static extern bool GetLastInputInfo(ref LASTINPUTINFO info);
    [DllImport("user32.dll", SetLastError = true)]
    public static extern IntPtr SendMessageTimeout(IntPtr hwnd, int msg, IntPtr wParam, IntPtr lParam, uint flags, uint timeout, out IntPtr result);
    [DllImport("dwmapi.dll")] public static extern int DwmSetWindowAttribute(IntPtr hwnd, int attr, ref int value, int size);

    [StructLayout(LayoutKind.Sequential)]
    private struct INPUT { public uint type; public KEYBDINPUT ki; private ulong pad; }   // 40 字节，和 Windows 一样
    [StructLayout(LayoutKind.Sequential)]
    private struct KEYBDINPUT { public ushort vk, scan; public uint flags, time; public UIntPtr extra; }
    [DllImport("user32.dll", SetLastError = true)] private static extern uint SendInput(uint n, INPUT[] inputs, int size);

    public static void SendCtrlC()
    {
        INPUT Key(ushort vk, bool up) => new() { type = 1, ki = new KEYBDINPUT { vk = vk, flags = up ? 2u : 0u } };
        var inputs = new[] { Key(VK_CONTROL, false), Key((ushort)'C', false), Key((ushort)'C', true), Key(VK_CONTROL, true) };
        SendInput((uint)inputs.Length, inputs, Marshal.SizeOf<INPUT>());
    }
}
